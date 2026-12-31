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
	// Use the perspective matrix and its paired inverse from this exact view.
	// Rebuilding a camera from forward x world-up is singular when looking
	// straight down. A second, separately updated inverse-view basis can also
	// disagree for one frame. The clip W row and inverse XY columns remain
	// well-defined at the pole and include the camera's own handedness.
	float3 right = float3(Engine[32].x, Engine[33].x, Engine[34].x);
	float3 up = float3(Engine[32].y, Engine[33].y, Engine[34].y);
	float3 forward = Engine[11].xyz;
	float3 lens = float3(dot(right, right), dot(up, up), dot(forward, forward));
	float exposure = Common[42].x;
	if (!(exposure > 1e-6 && exposure < 1e6) && Common[42].y > 1e-6 && Common[42].y < 1e6)
		exposure = rcp(Common[42].y);
	bool valid = all(dr > 0.0) && all(dr <= 1.001) && all(round(size * dr) >= 8.0) &&
	             all(lens.xy > 0.00001) && all(lens.xy < 10000.0) && lens.z > 0.90 && lens.z < 1.10 &&
	             all(abs(Engine[40].xyz) < 1e8) && asuint(Common[36].y) == 0 && exposure > 1e-6 && exposure < 1e6;
	[unroll] for (uint i = 0; i < 4; ++i)
	{
		valid = valid && all(abs(Engine[32 + i]) < 1e8) && all(abs(Engine[8 + i]) < 1e8);
		Packed[i] = Engine[32 + i];
		Packed[21 + i] = Engine[8 + i];
	}
	// Reject singular, orthographic or unrelated projection pairs.
	valid = valid && abs(dot(Engine[8].xyz, right) - 1) < 0.04 && abs(dot(Engine[9].xyz, up) - 1) < 0.04 &&
	        dot(abs(Engine[35]), 1.0.xxxx) > 0.0000001;
	float fy = rsqrt(max(lens.y, 0.00001));
	right *= rsqrt(max(lens.x, 0.00001));
	up *= fy;
	forward *= rsqrt(max(lens.z, 0.00001));
	valid = valid && abs(dot(right, up)) < 0.04 && abs(dot(forward, right)) < 0.04 && abs(dot(forward, up)) < 0.04;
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
