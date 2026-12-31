// SPDX-License-Identifier: GPL-3.0-only
// Quantum Shatter - world-space vertex displacement (WPO equivalent) for world meshes and terrain.
//
// Included from the VSHADER section of Lighting.hlsl and Utility.hlsl when the feature define
// QUANTUM_SHATTER_MATERIAL is present. Lighting displaces the colour pass; Utility applies the exact
// same function to the depth prepass, shadow map, normal and base-texture passes, so all of them
// move together. The offset is evaluated from absolute world position + a camera-relative distance,
// never from model-space coordinates, so two passes drawing the same vertex compute the same result.
//
// The companion binds b7 and b8 only for the duration of a compatible world draw.
// Characters and first-person models keep their original shaders.
// Characters, foliage animations, LOD, the world map and the terrain virtual texture bake keep their
// original vertex positions: those permutations do not exist in both Lighting and Utility, so moving
// one of them would make the depth/shadow passes disagree with the colour pass.

#ifndef QUANTUM_SHATTER_WPO_MATERIAL_HLSLI
#define QUANTUM_SHATTER_WPO_MATERIAL_HLSLI

#if defined(QUANTUM_SHATTER_MATERIAL)

#	include "QuantumWaveField.hlsli"

namespace QuantumShatter
{
	// Matched by qfx::Wpo in Gpu.h, exactly 112 bytes.
	cbuffer QuantumShatterWpo : register(b7)
	{
		float4 TimeParams;  // x active envelope 0..1, y amplitude (Skyrim units), z waveClock (s), w seed
		float4 Center;      // xyz absolute world centre, w wave-box Scale (Skyrim units; demo 3000 cm * 0.7 = 2100)
		float4 Shape;       // x ZoneFade, y direction rotate speed (revolutions/s; demo 0.2), z ring gain (0..2), w fold gain (0..2)
		float4 Magic;       // x 20819, y v3, z previous sample valid, w speed limit cm/s
		float4 PreviousTimeParams;
		float4 PreviousCenter;
		float4 PreviousShape;
	};

	// Reserved per-draw suppression for auxiliary renderers.
	cbuffer QuantumShatterDraw : register(b8)
	{
		float4 DrawFlags;
	};

	static const float kMagic = 20819.0;

	float DrawSuppression()
	{
		return DrawFlags.x;
	}

	// Returns the world-space offset in Skyrim units for a vertex at absolute world position
	// worldPosAbs. camDist is length(camera-relative world position), used for the near fade.
	//
	// Both passes sample the same current and previous volumes. Flash and
	// dissolve thresholds are light responses. Do not turn their on/off gates
	// into metre-scale vertex travel within a single frame.
	float3 AtTime(float3 worldPosAbs, float camDist, float4 timeData, float4 centerData, float4 shapeData, bool previous)
	{
		// Local player draws (armour / weapons / first-person arms) stay completely untouched.
		if (DrawFlags.x > 0.5)
			return float3(0.0, 0.0, 0.0);
#	if defined(FACEGEN) || defined(FACEGEN_RGB_TINT) || defined(SKINNED) || defined(TREE_ANIM) || defined(SKIN) || defined(HAIR) || defined(EYE) || \
		defined(LOD) || defined(LOD_LANDSCAPE) || defined(LODLANDSCAPE) || defined(LODLANDNOISE) ||                                                  \
		defined(LODOBJECTS) || defined(LODOBJECTSHD) || defined(LOD_OBJECT) || defined(WORLD_MAP) ||                                                 \
		defined(EM_VT_BAKE) || defined(OPAQUE_EFFECT)
		// Compile-time skip: these permutations keep their vanilla vertex position.
		return float3(0.0, 0.0, 0.0);
#	else
		if (Magic.x != kMagic || Magic.y < 0.5)
			return 0.0;
		const float active = timeData.x;
		const float amplitude = timeData.y;
		if (!(active > 0.0001) || !(amplitude > 0.0))
			return float3(0.0, 0.0, 0.0);

		// Fade to zero before the edge of the scan volume.
		const precise float scale = max(centerData.w, 1.0);
		const precise float3 p0 = worldPosAbs - centerData.xyz;
		const precise float3 qc = p0 / scale;
		const precise float rN = length(qc);
		const precise float zoneFade = clamp(shapeData.x, 0.02, 0.44);
		const precise float zone = 1.0 - smoothstep(0.46 - zoneFade, 0.46, rN);
		if (zone <= 0.0)
			return float3(0.0, 0.0, 0.0);

		const precise float hAboveFeet = worldPosAbs.z - (centerData.z - 90.0);
		// Stabilise the walkable part of a ramp, not just an exactly level floor.
		// Keep the same world-space rule in the lighting and depth passes.
		const precise float rise = min(42.0, length(p0.xy) * 0.26);
		const precise float groundK = smoothstep(7.0, 153.0, hAboveFeet - rise);
		if (groundK <= 0.0)
			return float3(0.0, 0.0, 0.0);

		// Keep objects around the camera still so the first-person view is not pushed around.
		// v5b: lengthen the near fade (40..210 units = 0.6..3.0 m) so no visible ring appears at
		// the first metre in front of the camera.
		const precise float nearFade = smoothstep(40.0, 210.0, camDist);
		if (nearFade <= 0.0)
			return float3(0.0, 0.0, 0.0);

		// The logical G channel represents centimetres. The original vertex
		// direction turns at 0.2 revolutions/s and includes vertical lift.
		// Preserve the direction and source envelope without imposing the
		// earlier independent sinusoid on every wall at the same height.
		const precise float t = timeData.z;
		const precise float4 rt = QSWave::Read(qc + 0.5, previous);
		const precise float theta = 6.28318530718 * t * shapeData.y;
		const precise float cs = cos(theta), sn = sin(theta);
		const precise float3 dir = float3(0.5 * (cs - sn), 0.5 * (cs + sn), 0.5);
		// The shared compute pass applies the two crest gains and optional
		// speed ceiling once. Both VS passes read its displacement in cm.
		const precise float motion = rt.w;
		const precise float amount = (amplitude / 160.0) * (0.70 * active * groundK * nearFade);
		// Dampen only the perimeter of the volume; never create a visible cube.
		const precise float perimeter = 1.0 - smoothstep(0.46 - zoneFade * 0.42, 0.46, rN);
		return dir * (amount * perimeter * motion);
#	endif
	}

	float3 WpoDisplacement(float3 p, float distanceToEye)
	{
		return AtTime(p, distanceToEye, TimeParams, Center, Shape, false);
	}

	float3 PreviousDisplacement(float3 p, float distanceToEye, float3 current)
	{
#	if defined(FACEGEN) || defined(FACEGEN_RGB_TINT) || defined(SKINNED) || defined(TREE_ANIM) || defined(SKIN) || defined(HAIR) || defined(EYE) || defined(LOD) || defined(LOD_LANDSCAPE) || defined(LODLANDSCAPE) || defined(LODLANDNOISE) || defined(LODOBJECTS) || defined(LODOBJECTSHD) || defined(LOD_OBJECT) || defined(WORLD_MAP) || defined(EM_VT_BAKE) || defined(OPAQUE_EFFECT)
		return current;
#	else
		precise float3 result = current;
		[branch] if (Magic.y >= 2.5 && Magic.z >= 0.5)
			result = AtTime(p, distanceToEye, PreviousTimeParams, PreviousCenter, PreviousShape, true);
		return result;
#	endif
	}
}

#endif  // QUANTUM_SHATTER_MATERIAL

#endif  // QUANTUM_SHATTER_WPO_MATERIAL_HLSLI
