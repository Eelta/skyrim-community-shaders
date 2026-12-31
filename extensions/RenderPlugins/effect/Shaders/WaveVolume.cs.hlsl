// SPDX-License-Identifier: GPL-3.0-only
// Rebuild the supplied 512 by 512 wave atlas as one 64^3 half-float volume.
// Each z plane corresponds to one tile. Centres in z in the producer and
// consumer intentionally differ by half a cell, just as in the sample.
// These coefficients are read through the material's preshader field map.
cbuffer InputClock : register(b0)
{
	float4 TimeParams;  // WpoCB first row, z is the continuous wave clock
	float4 Center, Shape, Magic, PreviousTimeParams;
};
Texture3D<float4> SourceNoise : register(t0);
Texture2D<float4> TileMap : register(t1);
Texture3D<float4> Previous : register(t2);
SamplerState LinearWrap : register(s0);
RWTexture3D<float4> Field : register(u0);

[numthreads(4, 4, 4)] void main(uint3 id : SV_DispatchThreadID) {
	const float t = TimeParams.z;
	float3 uvw = (float3(id) + float3(0.5, 0.5, 0.0)) / 64.0;
	float d = length(uvw - 0.5);
	if (d >= 0.45) {
		Field[id] = 0;
		return;
	}
	float shoulder = 1.0 - saturate((1 - 5 * d) * 1.005530);
	float core = saturate((1 - 2 * d) * 1.006036);
	float mask = shoulder * shoulder * core * core;
	precise float3 clock = -float3(0.2, 1, 1.5) * t;
	float3 phase = frac(mad(float3(2.5, 6, 11), d, clock));
	float3 s = max(sin(6.28318530718 * exp2(3.0 * log2(max(phase, 1.0e-12)))), 0.0);
	float3 ring = exp2(3.0 * log2(max(s, 1.0e-15))) * mask * saturate((1.0 - d * (1.0 / 0.45)) * 1.0e5);
	float3 x = frac((t + float3(0, 2, 1.5)) * float3(0.5, 0.7, 0.8));
	float3 a = abs(sin(6.28318530718 * float3(4, 7, 3) * pow(x, float3(0.6, 1.5, 1.1))));
	float3 window = a * pow(1.0 - x, float3(1.8, 1.5, 0.9));
	float noise = pow(saturate(SourceNoise.SampleGrad(LinearWrap, uvw * 2.5, float3(2.5 / 64, 0, 0), float3(0, 2.5 / 64, 0)).r), 0.6);
	// The original 1024-square BC1 sRGB image is used here. The
	// texture unit performs wrap and linearises all four taps before filtering.
	float blink = pow(saturate(TileMap.SampleLevel(LinearWrap, frac(0.75 * t).xx, 0).r), 0.7);
	float3 amp = lerp(float3(1800, 1500, 1300), float3(2700, 2300, 1600), blink);
	float3 move = window * amp * noise * ring;
	float3 gate = smoothstep(float3(70, 100, 1300), float3(400, 250, 1600), move);
	// Never saturate G. The source is RTF_RGBA16f. G is a distance in cm,
	// B is a smooth mask, R is the non-negative travelling light wave.
	float distanceCm = max(move.x, max(move.y, move.z));
	// Preserve all three source channels. Only the spare channel used for
	// Skyrim geometry may cap the speed of individual mesh vertices.
	// At t=4.000..4.0167 the source can jump over 275 cm in a single tick.
	float geometry = move.x * Shape.z + (distanceCm - move.x) * Shape.w;
	[branch] if (Magic.z > 0.5 && Magic.w > 0.0)
	{
		float old = Previous.Load(int4(id, 0)).w;
		float stepCm = Magic.w * max(TimeParams.z - PreviousTimeParams.z, 0.0);
		geometry = clamp(geometry, old - stepCm, old + stepCm);
	}
	Field[id] = float4(max(ring.x, max(ring.y, ring.z)), distanceCm,
		max(gate.x, max(gate.y, gate.z)), geometry);
}
