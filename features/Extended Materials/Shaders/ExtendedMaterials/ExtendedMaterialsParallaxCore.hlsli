#ifndef EXTENDED_MATERIALS_PARALLAX_CORE_HLSLI
#define EXTENDED_MATERIALS_PARALLAX_CORE_HLSLI

// Parallax occlusion mapping and parallax soft shadows for meshes and landscape, both traced
// through the height pyramid (ExtendedMaterialsHeightTrace.hlsli).
//
// View ray: it enters the height field at normalized height 1, at UV coords + V * minHeight,
// and leaves at height 0, maxHeight further along -V, where V is the tangent-space view
// direction with its slope softened (z * 0.7 + 0.3) to bound grazing offsets.
//
// EM_PARALLAX_CUSTOM_HEIGHT swaps the mesh height texture for a function the includer defines:
//   float  EMParallaxCustomHeight(float2 uv, float mip)
//       Raw height at uv, in the texture channel's units (AdjustDisplacementNormalized follows).
//   float2 EMParallaxCustomHeightBounds(float2 uv, float2 textureBounds)
//       Conservative raw (min, max) of EMParallaxCustomHeight over the pyramid cell at uv,
//       given textureBounds, the same range of the material's height texture there. A height
//       that only carves the texture (footprints in snow) keeps the texture's maximum, so the
//       trace still skips empty space as fast; the minimum only gates the shadow's early-out.
#if defined(LANDSCAPE) && defined(EM_PARALLAX_CUSTOM_HEIGHT)
#	error EM_PARALLAX_CUSTOM_HEIGHT has no landscape path
#endif

#if !defined(LANDSCAPE)

// -----------------------------------------------------------------------------
// Eelta fork parallax compatibility fix (2026-12-30)
// -----------------------------------------------------------------------------
// CS 2.1.x replaced the original mesh POM in this file with a height-pyramid
// ray tracer.  On unrelated third-party meshes with curved/smooth normals and
// non-square parallax height maps (e.g. TomatoRim PBR landscape rock meshes)
// that tracer shifts UVs far enough to produce glass-like UV stretching.
// The same meshes render correctly with CS 2.0.8's POM march, so the mesh
// view-ray march and mesh soft shadow are restored to that algorithm here.
// The landscape path (below, #else) and the height-pyramid resources used by
// TruePBR / terrain features are intentionally left unchanged.
// -----------------------------------------------------------------------------

inline uint EM_LegacyShadowTapCount(float quality)
{
	uint taps = 1;
	if (quality > 0.25)
		taps++;
	if (quality > 0.5)
		taps++;
	if (quality > 0.75)
		taps++;
	return taps;
}

/// Parallax-displaced UV of a mesh, using the original CS 2.0.8 POM march.
float2 GetParallaxCoords(float distance, float2 coords, float mipLevel, float3 viewDir, float3x3 tbn, float noise, Texture2D<float4> tex, SamplerState texSampler, uint channel, uint heightSource, DisplacementParams params, bool applyMeshTV, StochasticOffsets meshOffset, out float2 surfaceHeight)
{
	surfaceHeight = float2(0.5, 0.0);

	float3 viewDirTS = normalize(mul(tbn, viewDir));
	viewDirTS.xy /= viewDirTS.z * 0.7 + 0.3 + params.FlattenAmount;

	const float scale = params.HeightScale;
	const float maxHeight = 0.1 * scale;
	const float minHeight = maxHeight * 0.5;

	float2 resultCoords = coords;
	[branch] if (maxHeight > 1e-5)
	{
		const float maxSteps = 16.0;
		uint numSteps = uint(maxSteps + 0.5);
		numSteps = clamp(numSteps, 4u, max(4u, uint(scale * maxSteps)));
		numSteps = (numSteps + 2u) & ~3u;

		float stepSize = rcp((float)numSteps);
		float2 offsetPerStep = viewDirTS.xy * maxHeight * stepSize;
		float2 prevOffset = viewDirTS.xy * minHeight + coords;

		float prevBound = 1.0;
		float prevHeight = 1.0;
		float2 pt1 = 0;
		float2 pt2 = 0;

		uint numStepsTemp = numSteps;
		bool contactRefinement = false;

		[loop] while (numSteps > 0)
		{
			float4 currentOffset[2];
			currentOffset[0] = prevOffset.xyxy - float4(1, 1, 2, 2) * offsetPerStep.xyxy;
			currentOffset[1] = prevOffset.xyxy - float4(3, 3, 4, 4) * offsetPerStep.xyxy;
			float4 currentBound = prevBound.xxxx - float4(1, 2, 3, 4) * stepSize;

			float4 currHeight;
#	if defined(EM_PARALLAX_CUSTOM_HEIGHT)
			// The includer defines EM_PARALLAX_CUSTOM_HEIGHT and EMParallaxCustomHeight(uv, mip).
			currHeight.x = EMParallaxCustomHeight(currentOffset[0].xy, mipLevel);
			currHeight.y = EMParallaxCustomHeight(currentOffset[0].zw, mipLevel);
			currHeight.z = EMParallaxCustomHeight(currentOffset[1].xy, mipLevel);
			currHeight.w = EMParallaxCustomHeight(currentOffset[1].zw, mipLevel);
#	else
#		if defined(TERRAIN_VARIATION)
			[branch] if (applyMeshTV)
			{
				currHeight.x = StochasticHeightChannel(tex, texSampler, currentOffset[0].xy, mipLevel, channel, meshOffset);
				currHeight.y = StochasticHeightChannel(tex, texSampler, currentOffset[0].zw, mipLevel, channel, meshOffset);
				currHeight.z = StochasticHeightChannel(tex, texSampler, currentOffset[1].xy, mipLevel, channel, meshOffset);
				currHeight.w = StochasticHeightChannel(tex, texSampler, currentOffset[1].zw, mipLevel, channel, meshOffset);
			}
			else
#		endif
			{
				currHeight.x = tex.SampleLevel(texSampler, currentOffset[0].xy, mipLevel)[channel];
				currHeight.y = tex.SampleLevel(texSampler, currentOffset[0].zw, mipLevel)[channel];
				currHeight.z = tex.SampleLevel(texSampler, currentOffset[1].xy, mipLevel)[channel];
				currHeight.w = tex.SampleLevel(texSampler, currentOffset[1].zw, mipLevel)[channel];
			}
#	endif
			currHeight = AdjustDisplacementNormalized(currHeight, params);

			bool4 testResult = currHeight >= currentBound;
			[branch] if (any(testResult))
			{
				float2 outOffset = 0;
				[flatten] if (testResult.w)
				{
					outOffset = currentOffset[1].xy;
					pt1 = float2(currentBound.w, currHeight.w);
					pt2 = float2(currentBound.z, currHeight.z);
				}
				[flatten] if (testResult.z)
				{
					outOffset = currentOffset[0].zw;
					pt1 = float2(currentBound.z, currHeight.z);
					pt2 = float2(currentBound.y, currHeight.y);
				}
				[flatten] if (testResult.y)
				{
					outOffset = currentOffset[0].xy;
					pt1 = float2(currentBound.y, currHeight.y);
					pt2 = float2(currentBound.x, currHeight.x);
				}
				[flatten] if (testResult.x)
				{
					outOffset = prevOffset;
					pt1 = float2(currentBound.x, currHeight.x);
					pt2 = float2(prevBound, prevHeight);
				}
				if (contactRefinement)
				{
					break;
				}
				else
				{
					contactRefinement = true;
					prevOffset = outOffset;
					prevBound = pt2.x;
					prevHeight = pt2.y;
					numSteps = numStepsTemp;
					stepSize /= (float)numSteps;
					offsetPerStep /= (float)numSteps;
					continue;
				}
			}

			prevOffset = currentOffset[1].zw;
			prevBound = currentBound.w;
			prevHeight = currHeight.w;
			numSteps -= 4u;
		}

		float delta2 = pt2.x - pt2.y;
		float delta1 = pt1.x - pt1.y;
		float denominator = delta2 - delta1;

		float parallaxAmount = 0.0;
		[flatten] if (denominator == 0.0)
		{
			parallaxAmount = 0.0;
		}
		else
		{
			parallaxAmount = (pt1.x * delta2 - pt2.x * delta1) / denominator;
		}

		float offset = (1.0 - parallaxAmount) * -maxHeight + minHeight;
		surfaceHeight = float2(saturate(parallaxAmount), contactRefinement ? smoothstep(0.0, 0.01, scale) : 0.0);
		resultCoords = viewDirTS.xy * offset + coords;
	}
	return resultCoords;
}

/// Parallax soft shadow of a mesh toward tangent-space light L, original CS 2.0.8 taps.
float GetParallaxSoftShadowMultiplier(float2 coords, float mipLevel, float3 L, float sh0, Texture2D<float4> tex, SamplerState texSampler, uint channel, uint heightSource, float quality, float noise, DisplacementParams params, bool applyMeshTV, StochasticOffsets meshOffset)
{
	// One return: fxc reports an early return under [branch] here as an uninitialized variable (X4000).
	float shadow = 1.0;
	[branch] if (quality > 0.0)
	{
		sh0 = AdjustDisplacementNormalized(sh0, params);
		const uint tapCount = EM_LegacyShadowTapCount(quality);
		const float shadowStrength = 2.0 * (4.0 / (float)tapCount);
		const float2 rayDir = L.xy * 0.1 * params.HeightScale;
		const float4 multipliers = rcp((float4(1, 2, 3, 4) + noise));
		float4 sh = sh0.xxxx;
#	if defined(EM_PARALLAX_CUSTOM_HEIGHT)
		sh.x = AdjustDisplacementNormalized(EMParallaxCustomHeight(coords + rayDir * multipliers.x, mipLevel), params);
		if (quality > 0.25)
			sh.y = AdjustDisplacementNormalized(EMParallaxCustomHeight(coords + rayDir * multipliers.y, mipLevel), params);
		if (quality > 0.5)
			sh.z = AdjustDisplacementNormalized(EMParallaxCustomHeight(coords + rayDir * multipliers.z, mipLevel), params);
		if (quality > 0.75)
			sh.w = AdjustDisplacementNormalized(EMParallaxCustomHeight(coords + rayDir * multipliers.w, mipLevel), params);
#	else
#		if defined(TERRAIN_VARIATION)
		[branch] if (applyMeshTV)
		{
			sh.x = AdjustDisplacementNormalized(StochasticHeightChannel(tex, texSampler, coords + rayDir * multipliers.x, mipLevel, channel, meshOffset), params);
			if (quality > 0.25)
				sh.y = AdjustDisplacementNormalized(StochasticHeightChannel(tex, texSampler, coords + rayDir * multipliers.y, mipLevel, channel, meshOffset), params);
			if (quality > 0.5)
				sh.z = AdjustDisplacementNormalized(StochasticHeightChannel(tex, texSampler, coords + rayDir * multipliers.z, mipLevel, channel, meshOffset), params);
			if (quality > 0.75)
				sh.w = AdjustDisplacementNormalized(StochasticHeightChannel(tex, texSampler, coords + rayDir * multipliers.w, mipLevel, channel, meshOffset), params);
		}
		else
#		endif
		{
			sh.x = AdjustDisplacementNormalized(tex.SampleLevel(texSampler, coords + rayDir * multipliers.x, mipLevel)[channel], params);
			if (quality > 0.25)
				sh.y = AdjustDisplacementNormalized(tex.SampleLevel(texSampler, coords + rayDir * multipliers.y, mipLevel)[channel], params);
			if (quality > 0.5)
				sh.z = AdjustDisplacementNormalized(tex.SampleLevel(texSampler, coords + rayDir * multipliers.z, mipLevel)[channel], params);
			if (quality > 0.75)
				sh.w = AdjustDisplacementNormalized(tex.SampleLevel(texSampler, coords + rayDir * multipliers.w, mipLevel)[channel], params);
		}
#	endif
		shadow = 1.0 - saturate(dot(max(0, sh - sh0), shadowStrength));
	}
	return shadow;
}

#else  // LANDSCAPE

/// Parallax-displaced UV of the landscape, and the height-blend weights at it.
float2 GetParallaxCoords(PS_INPUT input, float distance, float2 coords, float mipLevels[EM_TERRAIN_LAYERS], float3 viewDir, float3x3 tbn, float noise, DisplacementParams params[EM_TERRAIN_LAYERS],
	StochasticOffsets sharedOffset,
	out float2 surfaceHeight,
	out float weights[EM_TERRAIN_LAYERS])
{
	surfaceHeight = float2(0.5, 0.0);
	weights[0] = input.LandBlendWeights1.x;
	weights[1] = input.LandBlendWeights1.y;
	weights[2] = input.LandBlendWeights1.z;
	weights[3] = input.LandBlendWeights1.w;
	weights[4] = input.LandBlendWeights2.x;
	weights[5] = input.LandBlendWeights2.y;
#	if defined(EM_VT_BAKE)
	weights[6] = input.LandBlendWeights2.z;
	weights[7] = input.LandBlendWeights2.w;
#	endif

	const float nearBlendToFar = smoothstep(1024.0 * 1024.0, 2048.0 * 2048.0, distance * distance);
	// One return: fxc reports an early return under [branch] here as an uninitialized variable (X4000).
	float2 result = coords;
	[branch] if (nearBlendToFar < 1.0)
	{
		float3 viewDirTS = normalize(mul(tbn, viewDir));
		viewDirTS.xy /= viewDirTS.z * 0.7 + 0.3 + params[0].FlattenAmount;

		const float blendFactor = SharedData::extendedMaterialSettings.EnableHeightBlending ? sqrt(saturate(1 - nearBlendToFar)) : 0;
		const float4 w1 = lerp(input.LandBlendWeights1, smoothstep(0, 1, input.LandBlendWeights1), blendFactor);
		const EM_TERRAIN_WEIGHTS2 w2 = lerp(input.LandBlendWeights2.EM_TERRAIN_WEIGHTS2_SWIZZLE, smoothstep(0, 1, input.LandBlendWeights2.EM_TERRAIN_WEIGHTS2_SWIZZLE), blendFactor);
		const TerrainHeightBlend blend = PrepareTerrainHeightBlend(blendFactor, w1, w2, params);
		const TerrainHeightUnits units = GetTerrainHeightUnits(w1, w2, params);

		const float2 start = coords + viewDirTS.xy * (0.5 * units.maxHeight);
		const float2 delta = -viewDirTS.xy * units.maxHeight;
		// The terrain virtual texture's height layer is the landscape height field. Without it the surface stays
		// flat: s = 0.5 lands on coords.
		bool hit = false;
		float s = 0.5;
		[branch] if (terrainParallax.valid)
		{
			s = TraceTerrainParallax(TerrainParallaxWorld(start), mul(terrainParallax.uvToWorld, delta), units.heightNorm, noise);
			hit = true;
		}

		const float fade = nearBlendToFar * nearBlendToFar;
		// The crossing is the surface height at the returned UV, so the shadows start from it.
		terrainParallax.viewHit = hit && fade <= 0.0;
		terrainParallax.viewHitRaw = (0.5 - s) * rcp(units.heightNorm);
		surfaceHeight = float2(saturate(1.0 - s), hit ? (1.0 - fade) * smoothstep(0.0, 0.01, units.scale) : 0.0);
		result = lerp(start + delta * s, coords, fade);
#	if !defined(EM_TERRAIN_VT_LAND)
		// Height-blend weights at the displaced point. The terrain virtual texture bakes the blend per page,
		// so its pixels keep the vertex weights.
		GetTerrainHeightPrepared(noise, input, result, mipLevels, params, blend, w1, w2, sharedOffset, weights);
#	endif
	}
	return result;
}

#endif  // LANDSCAPE

#endif  // EXTENDED_MATERIALS_PARALLAX_CORE_HLSLI
