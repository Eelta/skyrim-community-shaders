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
	// Third person, held equipment and near arms. Uses the unshifted actor
	// centre even when the user translates the effect centre.
	float h = delta.z + 90.0;
	float d = length(float3(delta.xy, max(abs(delta.z) - 85.0, 0.0)));
	float radius = lerp(31.0, 51.0, smoothstep(8, 36, h));
	return (1.0 - smoothstep(radius, radius + 23.0, d)) * smoothstep(1.5, 5.0, h);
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
	float ankles = smoothstep(1.5, 5.0, bodyDelta.z + 90.0);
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
float SurfaceGuard(float2 uv, float3 bodyDelta, float3 normal)
{
	// A tangent plane passing through the foot point belongs to the floor,
	// including on slopes. Allow raised treads beyond the boots. Keep
	// vertical silhouettes protected even when they are close to the floor.
	float3 foot = bodyDelta + float3(0, 0, 90);
	float radius = length(foot.xy);
	float planeDistance = abs(dot(normal, foot));
	float walkable = smoothstep(0.53, 0.77, normal.z);
	float ramp = 1.0 - smoothstep(2.8, 8.0, planeDistance);
	float tread = smoothstep(24, 40, radius) * (1.0 - smoothstep(17, 30, abs(foot.z)));
	// At grazing angles a shoe can have the same normal as a slope. Distinguish
	// a continuous plane from a small rounded surface at ankle height.
	float level = smoothstep(0.976, 0.993, normal.z) * (1.0 - smoothstep(6, 13, abs(foot.z)));
	float boot = (1.0 - smoothstep(22, 30, radius)) * smoothstep(-6, -2.0, foot.z) * (1.0 - smoothstep(13, 20, foot.z));
	float plane = 0;
	[branch] if (boot > 0 && level < 1 && walkable > 0 && planeDistance < 6)
	{
		float3 rel = bodyDelta - (CamPos.xyz - TintWarm.xyz);
		int2 p = Pixel(uv);
		int span = int(clamp(round(4.0 * ResTime.y / (max(CamUp.w, 0.1) * max(40.0, dot(rel, CamFwd.xyz)))), 2, 22));
		float support = 0;
		[unroll] for (int i = 0; i < 4; ++i)
		{
			int2 dir = i == 0 ? int2(1, 0) : (i == 1 ? int2(-1, 0) : (i == 2 ? int2(0, 1) : int2(0, -1)));
			float3 d = PositionAt(p + dir * span) - rel;
			support += 1.0 - smoothstep(0.55, 1.65, abs(dot(normal, d)));
		}
		plane = smoothstep(2.25, 3.0, support) * walkable;
	}
	float floorCoverage = max(max(level, plane), walkable * max(ramp, tread));
	return max(boot * (1.0 - max(level, plane)), PlayerGuard(uv, bodyDelta) * (1.0 - floorCoverage));
}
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
	float player = PlayerGuard(uv, rel + (CamPos.xyz - TintWarm.xyz));
	return (1.0 - player) * nearGuard;
}
float Visible(float2 uv, float objectZ, float margin)
{
	float raw = Depth.Load(int3(Pixel(uv), 0));
	float3 rel = Reconstruct(uv, raw);
	float z = raw < 0.999999 ? dot(rel, CamFwd.xyz) : 1000000.0;
	float3 body = rel + (CamPos.xyz - TintWarm.xyz);
	float guard = 1.0 - PlayerGuard(uv, body);
	[branch] if (abs(body.z + 90) < 32 && dot(body.xy, body.xy) < 4900)
		guard = 1.0 - SurfaceGuard(uv, body, SurfaceNormal(Pixel(uv), rel));
	return guard * smoothstep(36, 72, z) * smoothstep(-0.25, margin, z - objectZ);
}
#endif
#endif
