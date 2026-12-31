// SPDX-License-Identifier: GPL-3.0-only
// M_TimeBreak_Post adaptation. Logical frame coordinates remain in [0,1]
// when CS runs before upscaling. Keep the host's alpha and pre-exposure.
#include "Shared.hlsli"

float4 BlitPS(float4 sv : SV_POSITION) : SV_Target
{
	return SceneColor.Load(int3(int2(sv.xy), 0));
}

float3 ChannelTriplet(float2 uv, float2 delta, float3 center)
{
	float3 result = center;
	[branch] if (dot(abs(delta), ResTime.xy) >= 0.001)
	{
		float2 pos = uv + delta, neg = uv - delta;
		float r = lerp(center.r, Scene(pos).r, TapSafety(pos));
		float b = lerp(center.b, Scene(neg).b, TapSafety(neg));
		result = float3(r, center.g, b);
	}
	return result;
}

float3 Highlights(float2 uv)
{
	float3 rgb = Scene(uv);
	float y = dot(rgb, LUMA);
	return rgb * saturate((y - Params5.y) / max(y, 0.001));
}

float4 main(float4 sv : SV_POSITION) : SV_Target
{
	int2 p = int2(sv.xy);
	float4 original = SceneColor.Load(int3(p, 0));
	float2 uv = sv.xy / ResTime.xy;
#ifdef QS_DYNAMIC
	if (Exposure.w > 0 || any(uv >= 1.0))
		discard;
#endif
	[branch] if (any(uv >= 1.0)) return original;
	int debug = int(Params2.w + 0.5);
	if (debug == 2)
		return original;
	if (debug == 6 || debug == 9)
		return float4(0, 0, 0, original.a);
	float raw = Depth.Load(int3(p, 0));
	float3 rel = Reconstruct(uv, raw);
	float z = dot(rel, CamFwd.xyz);
	float3 delta = rel + (CamPos.xyz - Center.xyz);
	float3 bodyDelta = rel + (CamPos.xyz - TintWarm.xyz);
	bool valid = raw > 0.0 && raw < 0.999999 && z > 0.0;
	bool sky = raw >= 0.999999;
	float edge = 1.0 - smoothstep(Center.w * 0.76, Center.w, length(delta));
	float3 rt = 0.0;
	[branch] if (valid && edge > 0.0 && GeoParams0.w > 0.5)
		rt = FieldAt(delta);
	float3 normal = Unit(cross(ddx(rel), ddy(rel)));
	[branch] if (abs(bodyDelta.z + 90) < 34 && dot(bodyDelta.xy, bodyDelta.xy) < 6400)
		normal = SurfaceNormal(p, rel);
	float unmasked = 1.0 - SurfaceGuard(uv, bodyDelta, normal);
	float nearby = valid ? smoothstep(37.0, 70.0, z) : (sky ? 1.0 : 0.0);
	float protection = unmasked * nearby;
	// Keep the walkable patch below the player's feet stationary. It can
	// still light up with the rest of the ground.
	float floorGuard = (1.0 - smoothstep(18, 62, abs(bodyDelta.z + 90))) *
	                   (1.0 - smoothstep(65, 178, length(bodyDelta.xy)));
	float weight = saturate(Params2.z * Params0.y) * protection;
	if (debug == 1)
		return float4(valid ? float3(0.10, 0.74, 0.35) : float3(0.60, 0.12, 0.035), 1);
	if (debug == 3)
		return float4(weight, Params3.x, rt.b, 1);
	if (debug == 4)
		return float4(rt.r * 3.0, rt.g / 180.0, rt.b, 1);
	if (debug == 10)
		return float4(1.0 - protection, Exclusion(uv), floorGuard, 1);
	[branch] if (weight <= 0.00001 && debug == 0) return original;

	float S = max(Exposure.x, 1.0e-6);
	float3 base = max(original.rgb, 0.0) / S;
	// CA_TimeBreak is a clamped 256-texel row, sampled at UV rather than
	// an index in [0,255]. Retain the half-texel offset on the rising edge.
	float curve = Lookup(0u, 256u, (saturate(Params3.y) * 256.0 - 0.5) / 255.0);
	float2 dir = normalize(ResTime.yx);
	float2 split = dir * (rt.b * Params2.y * Params0.w * Params1.x * edge * (1.0 - floorGuard));
	float3 steady = lerp(base, ChannelTriplet(uv, split, base), Params5.x);
	// UE's luminance modulation is evaluated at the centre, independently
	// of the displaced R/B taps. Roll off very bright HDR light sources.
	float y = dot(base, LUMA) * WorldScales.w;
	float threshold = Params4.x;
	float t = max(y - threshold, 0.0);
	float response = threshold > 0.0 ? min(y, threshold) + t * rsqrt(1.0 + 0.25 * t * t) : y;
	steady *= TintDemo.rgb + response * TintShadow.rgb;
	steady = lerp(steady, dot(steady, LUMA).xxx, Params3.w);
	float3 scan = ChannelTriplet(uv, dir * (curve * Params4.y * Params0.w * (1.0 - floorGuard)), base);
	float3 combined = lerp(scan, steady, saturate(Params3.x)) * (1.0 + curve * (Params3.z - 1.0));
	float3 glow = 0;
	[branch] if (Params5.w > 0 && max(rt.r, rt.b) > 0.002 && Params3.x > 0)
	{
		float2 d = Params5.z * float2(1.0 / CamRight.w, 1.0);
		float3 taps = Highlights(uv + d) + Highlights(uv - d) + Highlights(uv + float2(d.x, -d.y)) + Highlights(uv + float2(-d.x, d.y));
		glow = taps * (0.25 * Params5.w * Params3.x * saturate(3.0 * rt.r + rt.b));
	}
	if (debug == 7)
		return float4(glow * S, original.a);
	if (debug == 8)
		return float4(combined * S, original.a);
	float3 result = lerp(original.rgb, (combined + glow) * S, weight);
	return float4(clamp(result, 0.0, 64512.0), original.a);
}
