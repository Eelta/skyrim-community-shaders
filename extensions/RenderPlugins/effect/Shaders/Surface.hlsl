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
float3 PositionAt(int2 p)
{
	p = clamp(p, 0, int2(ResTime.xy) - 1);
	return Reconstruct((float2(p) + .5) / ResTime.xy, Depth.Load(int3(p, 0)));
}
float3 Neighbor(float3 a, float3 b)
{
	return dot(a, a) < dot(b, b) ? a : b;
}
float4 SurfacePS(float4 sv : SV_Position) : SV_Target
{
	int2 p = int2(sv.xy);
	float4 original = SceneColor.Load(int3(p, 0));
	if (Exposure.w > 0 || GeoParams0.w < 0.5 || TintWarm.w <= 0 || any(sv.xy >= ResTime.xy))
		return original;
	float raw = Depth.Load(int3(p, 0));
	float2 uv = sv.xy / ResTime.xy;
	float3 rel = Reconstruct(uv, raw);
	float3 delta = rel + (CamPos.xyz - TintWarm.xyz);
	float z = dot(rel, CamFwd.xyz);
	float keep = (1 - PlayerGuard(uv, delta)) * smoothstep(37, 70, z);
	// Use the shorter neighboring edge on each axis at a depth discontinuity.
	float3 x = Neighbor(PositionAt(p + int2(1, 0)) - rel, rel - PositionAt(p - int2(1, 0)));
	float3 y = Neighbor(PositionAt(p + int2(0, 1)) - rel, rel - PositionAt(p - int2(0, 1)));
	float3 normal = Unit(cross(x, y));
	float3 light = QuantumShatter::EvaluateSurface(CamPos.xyz + rel, normal, original.rgb, 1, 0, 1, 0, 0).emission;
	if (raw <= 0 || raw >= .999999 || keep <= 0 || !any(light > 0))
		return original;
	return float4(min(64512, original.rgb + light * (keep * Exposure.x)), original.a);
}
#endif
