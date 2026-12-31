// SPDX-License-Identifier: GPL-3.0-only
// Surface pass including opaque lighting and visible grass. The two periodic
// projections only modulate emission. There is no synthetic albedo wash.
#ifndef QUANTUM_SHATTER_FACET_MATERIAL_HLSLI
#define QUANTUM_SHATTER_FACET_MATERIAL_HLSLI
#if defined(PSHADER) && !defined(VSHADER)
#	include "QuantumWaveField.hlsli"
Texture2D<float4> QsFacetTex : register(t21);

#	if defined(FACEGEN) || defined(FACEGEN_RGB_TINT) || defined(SKINNED) || defined(SKIN) || defined(HAIR) || defined(EYE) || defined(LOD) || defined(LODOBJECTS) || defined(LODOBJECTSHD) || defined(LODLANDSCAPE) || defined(LODLANDNOISE) || defined(WORLD_MAP) || defined(EM_VT_BAKE)
#		define QS_DISABLED_PERMUTATION 1
#	endif

namespace QuantumShatter
{
	struct SurfaceResult
	{
		float3 worldNormal;
		float3 baseColor;
		float3 emission;
		float3 wave;
		float roughness;
		float glossiness;
		float mask;
	};

	float Tile03(float2 p, float2 dx, float2 dy)
	{
		return QsFacetTex.SampleGrad(SampColorSampler, frac(p), dx, dy).x;
	}

	SurfaceResult EvaluateSurface(float3 worldPosAbs, float3 worldNormal, float3 baseColor,
		float roughness, float glossiness, float inWorld, float inReflection, float drawSuppress)
	{
		SurfaceResult o = (SurfaceResult)0;
		o.worldNormal = worldNormal;
		o.baseColor = baseColor;
		o.roughness = roughness;
		o.glossiness = glossiness;
		o.mask = 0;
		o.emission = 0;
#	ifndef QS_DISABLED_PERMUTATION
		float4 timing = SharedData::quantumShatterSettings.TimeParams;
		float4 scale = SharedData::quantumShatterSettings.ScaleParams;
		float4 center = SharedData::quantumShatterSettings.Center;
		float4 look = SharedData::quantumShatterSettings.LookParams;
		if (SharedData::quantumShatterSettings.Magic.x != 20819.0 || timing.x <= 0.0001 ||
			timing.y <= 0 || look.w < 0.5 || drawSuppress > 0.5 || inWorld < 0.5 || inReflection > 0.5)
			return o;
		// Derivatives taken before the spatial early outs keep the MIP footprint continuous.
		float3 dx = ddx(worldPosAbs), dy = ddy(worldPosAbs);
		float3 delta = (worldPosAbs - center.xyz) / max(scale.x, 1.0);
		float r = length(delta);
		if (r >= 0.46)
			return o;
		float3 wave = QSWave::Read(delta + 0.5, false).xyz;
		o.wave = wave;
		if (max(wave.r, wave.b) < 1.0e-6)
			return o;

		float3 n = saturate(abs(worldNormal) * rsqrt(max(dot(worldNormal, worldNormal), 1.0e-10)));
		float2 tiling = rcp(max(scale.yz, 1.0));
		float3 shift = float3(0, 0, timing.z * scale.w);
		float3 a = worldPosAbs * tiling.x + shift;
		float3 b = worldPosAbs * tiling.y + shift;
		// Nested linear blends and the constant horizontal term are shared by
		// M_Ruins, M_Ground_Grass and M_Vegetation, including the Z drift.
		float av = lerp(lerp(Tile03(a.yz, dx.yz * tiling.x, dy.yz * tiling.x),
							Tile03(a.xy, dx.xy * tiling.x, dy.xy * tiling.x), n.z),
			Tile03(a.xz, dx.xz * tiling.x, dy.xz * tiling.x), n.y);
		float bv = lerp(lerp(Tile03(b.yz, dx.yz * tiling.y, dy.yz * tiling.y), 0.45, n.z),
			Tile03(b.xz, dx.xz * tiling.y, dy.xz * tiling.y), n.y);
		float edge = 1.0 - smoothstep(0.46 - clamp(center.w, 0.02, 0.44) * 0.42, 0.46, r);
		o.mask = edge * saturate(timing.x) * timing.y;
		float3 light = max(wave.r * QSWave::kColorA, wave.b * QSWave::kColorB);
		o.emission = light * (sqrt(max(0, av)) * bv * bv * o.mask * look.z);
#	endif
		return o;
	}
}
#endif
#endif
