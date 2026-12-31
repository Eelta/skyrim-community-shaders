// SPDX-License-Identifier: GPL-3.0-only
#ifndef QS_POST_SHARED_HLSLI
#define QS_POST_SHARED_HLSLI
// b1 shared by the colour, simulation, glass and sprite passes (480 B).
cbuffer QSPostCB : register(b1)
{
	row_major float4x4 InvViewProj;
	float4 CamPos, ResTime, Params0, Params1, Center, Params2, Params3, Params4;
	float4 TintDemo, TintShadow, TintWarm, CamRight, CamUp, CamFwd, Exposure, Params5, WorldScales;
	row_major float4x4 ViewProj;
	float4 GeoParams0, GeoParams1, ParticleParams0, ParticleParams1, ParticleParams2;
};

static const float TAU = 6.28318530718;
static const float3 LUMA = float3(0.30, 0.59, 0.11);
static const float CM = 0.70;

#if defined(EP_ANCHOR_PASS)
Texture2D<float> Depth : register(t0);
Texture2D<float4> OldPosition : register(t1);
Texture2D<float4> OldVelocity : register(t2);
Texture2D<float4> OldAppearance : register(t3);
Texture2D<float4> Optics : register(t6);
Texture2D<float4> SceneColor : register(t7);
#elif defined(QS_PARTICLE_VS) || defined(QS_GLASS_VS)
#	define QS_INSTANCE_STAGE
Texture2D<float4> Positions : register(t0);
Texture2D<float4> Velocities : register(t1);
Texture2D<float4> Appearances : register(t2);
Texture2D<float4> Optics : register(t3);
#else
Texture2D<float4> SceneColor : register(t0);
Texture2D<float> Depth : register(t1);
Texture2D<float4> SubUV : register(t2);
Texture2D<float4> Optics : register(t3);
#endif
Texture3D<float4> Wave : register(t4);
Texture3D<float4> Flow : register(t5);
SamplerState FlowSampler : register(s1);
SamplerState LinearClamp : register(s2);

float PackedFloat(uint row, uint idx)
{
	uint4 b = uint4(round(Optics.Load(int3(512u + idx, 512u + row, 0)).rgba * 255.0));
	return asfloat(b.x | (b.y << 8) | (b.z << 16) | (b.w << 24));
}
float Lookup(uint row, uint count, float u)
{
	float t = saturate(u) * float(count - 1u);
	uint i = min((uint)t, count - 2u);
	return lerp(PackedFloat(row, i), PackedFloat(row, i + 1u), t - float(i));
}
float3 Unit(float3 v)
{
	return v * rsqrt(max(1e-12, dot(v, v)));
}
float3 FieldAt(float3 delta)
{
	float3 q = delta / max(WorldScales.x, 1.0) + 0.5;
	return Wave.SampleLevel(LinearClamp, saturate(q), 0).rgb * GeoParams0.w;
}
float3 CurlAt(float3 uvw)
{
	return Flow.SampleLevel(FlowSampler, frac(uvw), 0).rgb;
}
float3 WaveDir()
{
	float sn, cs;
	sincos(TAU * ResTime.z * ParticleParams2.w, sn, cs);
	return 0.5 * float3(cs - sn, cs + sn, 1.0);
}
float BodyMask(float3 delta)
{
	// The volume only bounds the search for a silhouette. It never identifies
	// a visible pixel as clothing or a shoe by proximity to the actor alone.
	float h = delta.z + 90.0;
	float d = length(float3(delta.xy, max(delta.z - 85.0, 0.0)));
	float radius = lerp(31.0, 51.0, smoothstep(8, 36, h));
	return (1.0 - smoothstep(radius, radius + 23.0, d)) * smoothstep(-42.0, -34.0, h);
}
float Exclusion(float2 uv)
{
	if (ParticleParams1.z <= 0.0)
		return 0;
	float2 q = (uv - ParticleParams1.xy) * float2(CamRight.w, 1) / max(ParticleParams1.zw, 0.005);
	return 1.0 - smoothstep(1.0, 1.38, dot(q, q));
}
float PlayerGuard(float2 uv, float3 bodyDelta)
{
	// Restrict the screen-space backup to the player's own depth band.
	// Sky, ground and walls seen between equipment keep the scene grade.
	float z = abs(dot(bodyDelta, CamFwd.xyz));
	float band = 1.0 - smoothstep(46.0, 95.0, z);
	float ankles = smoothstep(-42.0, -34.0, bodyDelta.z + 90.0);
	return max(BodyMask(bodyDelta), Exclusion(uv) * band * ankles);
}
float2 ClipUV(float4 proj)
{
	return proj.xy / max(proj.w, 0.00001) * float2(0.5, -0.5) + 0.5;
}
#ifndef QS_INSTANCE_STAGE
int2 Pixel(float2 uv)
{
	return clamp(int2(saturate(uv) * ResTime.xy), 0, int2(ResTime.xy) - 1);
}
float3 Reconstruct(float2 uv, float raw)
{
	float4 v = mul(InvViewProj, float4(uv * float2(2, -2) + float2(-1, 1), raw, 1.0));
	return v.xyz / max(v.w, 1e-7);
}
float3 PositionAt(int2 p)
{
	p = clamp(p, 0, int2(ResTime.xy) - 1);
	return Reconstruct((float2(p) + .5) / ResTime.xy, Depth.Load(int3(p, 0)));
}
float3 Neighbor(float3 a, float3 b)
{
	return dot(a, a) < dot(b, b) ? a : b;
}
float3 SurfaceNormal(int2 p, float3 rel)
{
	float3 x = Neighbor(PositionAt(p + int2(1, 0)) - rel, rel - PositionAt(p - int2(1, 0)));
	float3 y = Neighbor(PositionAt(p + int2(0, 1)) - rel, rel - PositionAt(p - int2(0, 1)));
	return Unit(cross(x, y));
}
// Project normals toward the camera before classifying the visible surface.
// Camera matrices of opposite handedness give opposite signs for cross(dx,dy).
// A walkable plane must be independent of the actor pivot and of screen winding.
float SurfaceGuard(float2 uv, float3 bodyDelta, float3 normal)
{
	float bound = PlayerGuard(uv, bodyDelta);
	float3 foot = bodyDelta + float3(0, 0, 90);
	[branch] if (bound > 0 && foot.z <= 88)
	{
		float3 rel = bodyDelta - (CamPos.xyz - TintWarm.xyz);
		float3 n = dot(normal, rel) > 0 ? -normal : normal;
		float upright = 1.0 - smoothstep(0.71, 0.78, n.z);
		float upper = smoothstep(39.0, 48.0, abs(dot(n, foot))) * smoothstep(47.0, 58.0, foot.z);
		[branch] if (max(upright, upper) < 1.0)
		{
			// Distinguish an upward-facing toe from sloping ground. Look for
			// a raised surface that falls away below its own local tangent.
			int2 p = Pixel(uv);
			int span = int(clamp(round(5.0 * ResTime.y / (max(CamUp.w, 0.1) * max(40.0, dot(rel, CamFwd.xyz)))), 2, 100));
			float drop = 0.0;
			float support = 0.0;
			float relief = 0.0;
			float nearDrop = 0.0;
			float crown = 0.0;
			[unroll] for (int i = 0; i < 4; ++i)
			{
				int2 axis = i == 0 ? int2(1, 0) : i == 1 ? int2(-1, 0) :
				                              i == 2     ? int2(0, 1) :
				                                           int2(0, -1);
				float3 d = rel - PositionAt(p + axis * span);
				drop = max(drop, min(d.z, dot(n, d)));
				float3 s = rel - PositionAt(p + axis * max(int(round(float(span) * 0.60)), 1));
				float sep = dot(n, s);
				support += 1.0 - smoothstep(0.40, 0.95, abs(sep));
				nearDrop = max(nearDrop, min(s.z, sep));
				float3 wide = rel - PositionAt(p + axis * (2 * span));
				crown = max(crown, min(wide.z, dot(n, wide)));
				relief = max(relief, abs(s.z));
			}
			// An isolated change at a tile joint does not enclose a toe.
			float cap = max(smoothstep(4.2, 5.7, max(drop, nearDrop)), smoothstep(5.1, 7.0, crown));
			float toe = smoothstep(7.0, 13.0, relief) * (1 - smoothstep(0.89, 0.98, n.z)) *
			            smoothstep(3.0, 4.25, max(crown, drop));
			float raised = max(cap, toe) * (1 - smoothstep(1.00, 2.70, support));
			bound *= max(max(upright, upper), raised);
		}
	}
	return bound;
}

#	ifdef PSHADER
// The surface pass can only sample the underlying scene during production.
float SceneGuard(float2 uv, float3 rel)
{
	float3 body = rel + (CamPos.xyz - TintWarm.xyz);
	float bound = PlayerGuard(uv, body);
	[branch] if (bound > 0 && body.z <= -2)
		bound = SurfaceGuard(uv, body, SurfaceNormal(Pixel(uv), rel));
	return bound;
}
#	else
// Non-shedding pixels reuse B of the fracture target for silhouette coverage.
// All consumers use an exact texel load, including off-centre refraction taps.
Texture2D<float4> Fracture : register(t8);
float SceneGuard(float2 uv, float3 rel)
{
	float4 value = Fracture.Load(int3(Pixel(uv), 0));
	return value.r > 0 ? 0 : value.b;
}
#	endif
float2 SceneUV(float2 uv)
{
	float2 h = 0.5 / max(ResTime.xy, 1.0);
	return clamp(uv, h, 1.0 - h) * Exposure.yz;
}
float3 Scene(float2 uv)
{
	return max(0.0, SceneColor.SampleLevel(LinearClamp, SceneUV(uv), 0).rgb) / max(Exposure.x, 1e-6);
}
// Depth-aware tap protection. Never pull the player's silhouette or near
// weapon into a displaced sample on the other side of a refracting face.
float TapSafety(float2 uv)
{
	int2 p = Pixel(uv);
	float raw = Depth.Load(int3(p, 0));
	float3 rel = Reconstruct((float2(p) + 0.5) / ResTime.xy, raw);
	float nearGuard = smoothstep(37, 68, dot(rel, CamFwd.xyz));
	float player = SceneGuard((float2(p) + 0.5) / ResTime.xy, rel);
	return (1.0 - player) * nearGuard;
}
float Visible(float2 uv, float objectZ, float margin)
{
	float raw = Depth.Load(int3(Pixel(uv), 0));
	float3 rel = Reconstruct(uv, raw);
	float z = raw < 0.999999 ? dot(rel, CamFwd.xyz) : 1000000.0;
	float guard = 1.0 - SceneGuard(uv, rel);
	return guard * smoothstep(36, 72, z) * smoothstep(-0.25, margin, z - objectZ);
}
#endif
#endif
