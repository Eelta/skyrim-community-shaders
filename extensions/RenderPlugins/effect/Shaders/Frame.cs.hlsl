// SPDX-License-Identifier: GPL-3.0-only
// Pack b1 on the GPU. Camera and exposure come from this render frame.
cbuffer Template : register(b0) { float4 Basis[30]; }
cbuffer Camera : register(b12) { float4 Engine[45]; }
cbuffer ExposureData : register(b5) { float4 Common[44]; }
RWStructuredBuffer<float4> Packed : register(u0);
[numthreads(1, 1, 1)] void main(uint3 id : SV_DispatchThreadID) {
	[unroll] for (uint k = 0; k < 30; ++k) Packed[k] = Basis[k];
	float2 size = Basis[5].xy;
	float2 dr = Engine[43].xy;
	float3 right = float3(Engine[28].x, Engine[29].x, Engine[30].x);
	float3 up = float3(Engine[28].y, Engine[29].y, Engine[30].y);
	float3 forward = float3(Engine[28].z, Engine[29].z, Engine[30].z);
	float3 lens = float3(dot(right, right), dot(up, up), dot(forward, forward));
	float exposure = Common[42].x;
	float fy = abs(Engine[21].y);
	bool valid = all(dr > 0.0) && all(dr <= 1.001) && all(round(size * dr) >= 8.0) &&
	             all(lens > 0.96) && all(lens < 1.04) && fy > 0.01 && fy < 100 && all(abs(Engine[40].xyz) < 1e8) &&
	             asuint(Common[36].y) == 0 && exposure > 1e-6 && exposure < 1e6;
	[unroll] for (uint i = 0; i < 4; ++i)
	{
		valid = valid && all(abs(Engine[32 + i]) < 1e8) && all(abs(Engine[8 + i]) < 1e8);
		Packed[i] = Engine[32 + i];
		Packed[21 + i] = Engine[8 + i];
	}
	// Disallow a zero matrix or a non-perspective view (map, UI, transition).
	valid = valid && dot(Engine[11].xyz, forward) > 0.9 && dot(Engine[11].xyz, forward) < 1.1 &&
	        dot(abs(Engine[35]), 1.0.xxxx) > 0.0000001;
	if (!valid) {
		Packed[5] = float4(size, 0, 0);
		Packed[18] = float4(1, 1, 1, 1);
		Packed[9] = 0;
		Packed[25] = 0;
		Packed[27] = 0;
		return;
	}
	float2 extent = min(size, round(size * dr));
	Packed[4] = float4(Engine[40].xyz, 0);
	Packed[5] = float4(extent, Basis[5].zw);
	Packed[15] = float4(right, extent.x / extent.y);
	Packed[16] = float4(up, rcp(fy));
	Packed[17] = float4(forward, 1);
	Packed[18] = float4(exposure, extent / size, 0);
	float4 delta = float4(Basis[14].xyz - Engine[40].xyz, 1);
	float depth = dot(Engine[11], delta);
	float4 body = float4(0.5, 0.5, 0, 0);
	if (depth > 80.0) {
		body.xy += float2(dot(Engine[8], delta), dot(Engine[9], delta)) * float2(.5, -.5) / depth;
		body.zw = min(float2(30.0, 90.0) * (.5 * fy / depth), float2(.11, .32));
	}
	Packed[28] = body;
}
