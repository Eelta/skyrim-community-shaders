// SPDX-License-Identifier: GPL-3.0-only
#ifndef QUANTUM_WAVE_FIELD
#define QUANTUM_WAVE_FIELD
// Shared by Lighting, Utility and the surface pass. PS and VS t32 are independent of
// compute t32 used by the cloud pass. Filtering a true texture3D at q gives
// the original 8x8 tiles' two bilinear samples with z0=floor(64*q.z-0.5).
Texture3D<float4> QsCurrentField : register(t32);
#if defined(VSHADER)
Texture3D<float4> QsPreviousField : register(t33);
SamplerState QsFieldSampler : register(s11);
#endif
namespace QSWave
{
	static const float3 kColorA = float3(0.677179, 2.5797, 3.0);
	static const float3 kColorB = float3(2.708716, 10.318798, 12.0);
	float4 Read(float3 q, bool previous)
	{
#if defined(VSHADER)
		[branch] if (previous) return QsPreviousField.SampleLevel(QsFieldSampler, saturate(q), 0);
		return QsCurrentField.SampleLevel(QsFieldSampler, saturate(q), 0);
#else
		return QsCurrentField.SampleLevel(SampColorSampler, saturate(q), 0);
#endif
	}
}
#endif
