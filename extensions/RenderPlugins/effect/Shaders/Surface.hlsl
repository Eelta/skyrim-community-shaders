// SPDX-License-Identifier: GPL-3.0-only
// Opaque-scene contribution without changes to any core pixel program.
float4 FullVS(uint id : SV_VertexID) : SV_Position
{
	return float4(id == 2u ? 3.0 : -1.0, id == 1u ? 3.0 : -1.0, 0, 1);
}
#ifdef PSHADER
#	include "Shared.hlsli"
SamplerState SampColorSampler : register(s0);
namespace SharedData
{
	struct SurfaceMaterial
	{
		float4 TimeParams, ScaleParams, Center, LookParams, FX, Magic;
	};
	cbuffer Material : register(b2) { SurfaceMaterial quantumShatterSettings; }
}
#	include "FacetMaterial.hlsli"
// Export a single, transient description of the visible breaking surface.
// Emitting pixels use RG for probability and removed coverage, BA for direction.
// Protected pixels never emit. R stays zero and B carries the actor coverage.
// Particle births consume these exact pixels before post processing.
struct SurfaceOutput
{
	float4 color: SV_Target0;
	float4 fracture: SV_Target1;
};

struct Fracture
{
	float4 data;
	float3 background;
};
void BreakSurface(out Fracture result, int2 p, float3 rel, float3 n, float z, float3 wave, float amount)
{
	result = (Fracture)0;
	// G is distance in cm. R can still carry a travelling front between G peaks.
	float front = max(smoothstep(6, 106, wave.g), 0.52 * smoothstep(0.015, 0.24, wave.r));
	float activity = front * amount * saturate(Params1.y) * saturate(ParticleParams0.y * 4);
	[branch] if (activity < 0.028 || z < 55 || z > 2350) return;
	// The same faceted material at debris scale, anchored in world space.
	// Avoid propagating a background derivative across a depth discontinuity.
	float3 world = CamPos.xyz + rel;
	float2 tile = float2(world.x + 0.43 * world.y, world.z + 0.68 * world.y - 0.29 * world.x);
	float pixelsPerUnit = ResTime.y / (2.0 * max(CamUp.w, 0.1) * z);
	float level = clamp(log2(2048.0 / (114.0 * pixelsPerUnit)), 0, 10);
	float4 facets = QsFacetTex.SampleLevel(SampColorSampler, frac(tile / 114.0), level);
	float cell = 0.64 * facets.a + 0.36 * facets.r;
	int radius = int(clamp(round((4.5 + 7.0 * facets.r) * pixelsPerUnit * (0.5 + 0.5 * front)), 1, ResTime.y * 0.018));
	float separation = max(7.0, z * 0.014);
	float best = 0;
	int2 target = p;
	float2 direction = 0;
	float support = 0;
	// Only the foreground side may shed. The tangent test rejects foreshortened
	// flat ground and the bounds check prevents a strip along the viewport.
	[unroll] for (int i = 0; i < 4; ++i)
	{
		int2 axis = i == 0 ? int2(1, 0) : (i == 1 ? int2(-1, 0) : (i == 2 ? int2(0, 1) : int2(0, -1)));
		int2 q = p + axis * radius;
		float3 d = PositionAt(q) - rel;
		support += 1.0 - smoothstep(1.8, 5.8, abs(dot(d, n)));
		float gain = smoothstep(separation, 3.6 * separation, dot(d, CamFwd.xyz)) *
		             smoothstep(2.8, separation, abs(dot(d, n)));
		gain *= all(q >= 0) && all(q < int2(ResTime.xy)) ? 1.0 : 0.0;
		direction += gain * float2(axis);
		if (gain > best) {
			target = q;
			best = gain;
		}
	}
	[branch] if (best < 0.02) return;
	float2 tap = (target + 0.5) / ResTime.xy;
	float safe = TapSafety(tap);
	// Reduce breakup of sub-pixel leaves and isolated grass blades. A ledge
	// on a solid foreground object has supporting neighbours behind it.
	float mass = lerp(0.16, 1.0, smoothstep(0.8, 2.8, support));
	float erosion = activity * best * safe * mass;
	[branch] if (erosion < 0.015) return;
	result.background = SceneColor.Load(int3(target, 0)).rgb;
	float2 outward = dot(direction, direction) > 0.001 ? direction : float2(target - p);
	outward *= rsqrt(max(0.001, dot(outward, outward)));
	// Sweep a threshold through individual facets instead of tracing an outline.
	float cut = smoothstep(0.06, 0.30, erosion - 0.92 * cell) * smoothstep(0.06, 0.58, erosion);
	float shedding = erosion * lerp(0.18, 1.0, smoothstep(-0.23, 0.15, erosion - cell));
	result.data = float4(shedding, cut, 0.5 + 0.5 * outward);
}

SurfaceOutput SurfacePS(float4 sv : SV_Position)
{
	int2 p = int2(sv.xy);
	float4 original = SceneColor.Load(int3(p, 0));
	SurfaceOutput o;
	o.color = original;
	o.fracture = 0;
	if (Exposure.w > 0 || any(sv.xy >= ResTime.xy))
		return o;
	float raw = Depth.Load(int3(p, 0));
	float2 uv = sv.xy / ResTime.xy;
	float3 rel = Reconstruct(uv, raw);
	float3 delta = rel + (CamPos.xyz - TintWarm.xyz);
	float z = dot(rel, CamFwd.xyz);
	float3 normal = SurfaceNormal(p, rel);
	float guard = SurfaceGuard(uv, delta, normal);
	o.fracture.b = guard;
	if (GeoParams0.w < 0.5 || TintWarm.w <= 0)
		return o;
	float keep = (1 - guard) * smoothstep(37, 70, z);
	QuantumShatter::SurfaceResult face = QuantumShatter::EvaluateSurface(CamPos.xyz + rel, normal, original.rgb, 1, 0, 1, 0, 0);
	if (raw <= 0 || raw >= .999999 || keep <= 0 || face.mask <= 0)
		return o;
	Fracture part = (Fracture)0;
	[branch] if (guard <= 0)
	{
		BreakSurface(part, p, rel, normal, z, face.wave, keep * face.mask);
		o.fracture = part.data;
	}
	float3 lit = original.rgb + face.emission * (keep * Exposure.x);
	o.color.rgb = clamp(lerp(lit, part.background, o.fracture.g), 0, 64512);
	return o;
}
#endif
