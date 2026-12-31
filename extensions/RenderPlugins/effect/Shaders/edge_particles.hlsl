// SPDX-License-Identifier: GPL-3.0-only
// World-space simulation of dust, fragments and two glass populations.
#include "Shared.hlsli"

static const uint WIDTH = 512u, GLASS_ROW = 194u;
static const uint DUST_LIMIT = 75000u;
uint RandomBits(uint x)
{
	x ^= x >> 16;
	x *= 0x7feb352du;
	x ^= x >> 15;
	x *= 0x846ca68bu;
	return x ^ (x >> 16);
}
float R(uint id, uint lane)
{
	return float(RandomBits(id ^ (lane * 0x9e3779b9u)) >> 8) * (1.0 / 16777216.0);
}
uint Stream(uint index)
{
	return RandomBits(index + uint(ResTime.w * 16777216.0));
}
float3 Sphere(float u, float v)
{
	float az = v * TAU;
	float z = u * 2.0 - 1.0;
	return float3(float2(cos(az), sin(az)) * sqrt(saturate(1.0 - z * z)), z);
}
float2 Corner(uint v)
{
	uint i = v == 5u ? 3u : (v < 3u ? v : 5u - v);
	return float2(float(i & 1u), float(i >> 1u));
}

#if defined(EP_ANCHOR_PASS)
struct Record
{
	float4 pos: SV_Target0;  // xyz position, w signed generation
	float4 vel: SV_Target1;  // xyz velocity, w initial diameter or mesh scale
	float4 dye: SV_Target2;  // rgb birth radiance, w fractional age
};

// Niagara's force is an acceleration. Use semi-implicit Euler with the
// recovered 48-sample drag evaluated at each substep. Cap the substep at
// roughly 1/60 s so a single slow frame cannot launch a fragment.
void Integrate(inout Record o, uint id, bool dust, float life, float age, float dt)
{
	float frequency = dust ? 1.25 : 1.875;
	float3 offset = R(id, 37) * float3(2662.4, 512.0, 1515.52);
	int steps = clamp((int)ceil(dt * 60.0 - 0.0001), 1, 14);
	float h = dt / float(steps);
	[loop] for (int j = 0; j < steps; ++j)
	{
		float a = age - h * float(steps - 1 - j) / life;
		float drag = 2.0 * Lookup(3u, 48u, a);
		float3 p = ((o.pos.xyz / CM + offset) * frequency + float3(500, 500, 0)) / 1000.0;
		float3 acc = CurlAt(p) * (1000.0 * CM);
		o.vel.xyz = (o.vel.xyz + h * acc) / (1.0 + h * drag);
		o.pos.xyz += h * o.vel.xyz;
	}
	o.dye.w = age;
}

// Approximate Niagara's MoveToNearestSurface in the portion of the level
// that is present in scene depth. Search in world distance, not UV or eye Z.
// Only used for new births. Existing particles never consult this search.
void Consider(float2 uv, float3 seed, inout float best, inout float2 pivot, inout float3 contact)
{
	if (any(uv <= 0.0) || any(uv >= 1.0))
		return;
	int2 ip = Pixel(uv);
	float raw = Depth.Load(int3(ip, 0));
	if (raw <= 0.0 || raw >= 0.999999)
		return;
	uv = (float2(ip) + 0.5) / ResTime.xy;
	float3 rel = Reconstruct(uv, raw);
	float z = dot(rel, CamFwd.xyz);
	float3 d = rel - seed;
	float sq = dot(d, d);
	if (sq >= best || z < ParticleParams2.x || z > ParticleParams2.y)
		return;
	if (PlayerGuard(uv, (CamPos.xyz - TintWarm.xyz) + rel) > 0.0)
		return;
	best = sq;
	pivot = uv;
	contact = rel;
}

bool NearestVisible(float3 seed, uint id, out float3 contact)
{
	contact = 0.0;
	float4 clipSeed = mul(ViewProj, float4(seed, 1.0));
	if (clipSeed.w < ParticleParams2.x)
		return false;
	float2 uv = ClipUV(clipSeed);
	if (any(abs(uv - 0.5) > 0.86))
		return false;
	float2 scale = float2(1.0 / max(CamRight.w, 0.1), 1.0);
	float2 pivot = saturate(uv);
	float best = 490000.0;
	Consider(uv, seed, best, pivot, contact);
	float angle = R(id, 9) * TAU;
	float2 d = float2(cos(angle), sin(angle));
	// Approximate the footprint of a 4 m sphere at this depth.
	float extent = clamp((400.0 * CM) / (2.0 * CamUp.w * clipSeed.w), 0.105, 0.55);
	[loop] for (int j = 0; j < 16; ++j)
	{
		float r = (float(j) + 0.70) * (1.0 / 16.0);
		float2 loc = uv + d * (extent * r) * scale;
		Consider(loc, seed, best, pivot, contact);
		d = float2(-0.73736888 * d.x - 0.67549029 * d.y, 0.67549029 * d.x - 0.73736888 * d.y);
	}
	if (best >= 490000.0)
		return false;
	// Search along the surface towards the original probe. Stepping down
	// the footprint concentrates births on broken edges and pillar tops.
	float stepSize = extent * 0.23;
	[loop] for (int k = 0; k < 4; ++k)
	{
		float2 origin = pivot;
		float2 dx = stepSize * scale * float2(1, 0), dy = stepSize * scale * float2(0, 1);
		Consider(origin + dx, seed, best, pivot, contact);
		Consider(origin - dx, seed, best, pivot, contact);
		Consider(origin + dy, seed, best, pivot, contact);
		Consider(origin - dy, seed, best, pivot, contact);
		stepSize *= 0.43;
	}
	return true;
}

Texture2D<float4> Fracture : register(t8);
Texture2D<float4> Undamaged : register(t9);

// Select from the exact foreground surface that broke this frame. Probe only on
// birth. A failed edge birth stays inactive until its next generation.
Record Shed(Record o, uint id, bool dust, float epoch, float life, float age)
{
	int2 p = 0;
	float4 fragment = 0;
	[loop] for (uint j = 0u; j < (dust ? 10u : 4u); ++j)
	{
		float2 trial = float2(R(id, 65u + 3u * j), R(id, 66u + 3u * j));
		int2 q = Pixel(trial);
		float4 sample = Fracture.Load(int3(q, 0));
		if (sample.r > R(id, 67u + 3u * j)) {
			fragment = sample;
			p = q;
			break;
		}
	}
	if (fragment.r <= 0)
		return o;
	float2 uv = (p + 0.5) / ResTime.xy;
	float3 contact = Reconstruct(uv, Depth.Load(int3(p, 0)));
	float3 delta = contact + (CamPos.xyz - Center.xyz);
	if (length(delta) > min(1000.0 * CM, Center.w))
		return o;
	float3 field = FieldAt(delta);
	float2 outward = fragment.ba * 2 - 1;
	float3 tangent = CamRight.xyz * outward.x - CamUp.xyz * outward.y;
	float3 toward = Unit(-contact);
	float3 dir = WaveDir();
	// Sample the material before its background was exposed. Begin just in
	// front of the same surface so fine chips cannot be born behind the wall.
	float3 pigment = Undamaged.Load(int3(p, 0)).rgb / max(Exposure.x, 1e-6);
	float3 lit = Scene(uv);
	float3 rgb = lerp(pigment, lit, 1.0 - smoothstep(0.0, 0.18, fragment.g));
	o.pos = float4(contact + CamPos.xyz + toward * 1.75 + tangent * (0.5 + R(id, 9)), epoch);
	o.dye = float4(clamp(rgb, 0, 64), age);
	float speed = 0.5 * CM * (1000 * field.r + field.g);
	float k = lerp(0.7, 1.8, R(id, 28));
	float3 launch = tangent * 0.78 + dir * 0.68 + toward * 0.22;
	launch += toward * max(0.0, 0.12 - dot(launch, toward));
	o.vel.xyz = Unit(launch) * (k * clamp(speed, 38, 222));
	// A signed size distinguishes edge debris in the existing three targets.
	o.vel.w = -CM * (dust ? 2.32 : 1.13 * (15.0 + 35.0 * Lookup(1u, 94u, R(id, 27))));
	Integrate(o, id, dust, life, age, min(age * life, ParticleParams0.x > 0.5 ? ParticleParams2.z : 0.12));
	return o;
}

Record AnchorMain(float4 sv : SV_Position)
{
	uint2 at = uint2(sv.xy);
	uint slot = at.y * WIDTH + at.x;
	bool glass = at.y >= GLASS_ROW;
	uint meshId = slot - GLASS_ROW * WIDTH;
	bool freeGlass = glass && meshId < 20u;
	bool dust = slot < DUST_LIMIT;
	float life = freeGlass ? 2.0 : (dust || glass ? 0.5 : 0.4);
	uint key = Stream(slot);
	Record o = (Record)0;
#	ifdef QS_DYNAMIC
	if (Exposure.w > 0)
		return o;
#	endif
	// SystemUpdateScript has 5, 4000, 100000 and 40000 attempts/s.
	// Slots cover those rates times lifetime, with room for the menu gains.
	float density = glass ? GeoParams0.z : ParticleParams0.y;
	uint local = glass ? (freeGlass ? meshId : meshId - 20u) : (dust ? slot : slot - DUST_LIMIT);
	float nominal = glass ? (freeGlass ? 10.0 : 2000.0) : (dust ? 50000.0 : 16000.0);
	// Keep the original populations at the default density and use spare
	// slots for surface births. Respect both the user limit and the allocation.
	float count = round(nominal * (glass ? density : min(1.50, density * (dust ? 1.35 : 1.18))));
	bool edgeBirth = !glass && float(local) >= min(round(nominal * density), round(count * (dust ? 0.80 : 0.87)));
	if (float(local) >= count || (glass ? GeoParams0.y : Params1.y) <= 0.0)
		return o;
	// True activation age, independent of the material's continuously
	// running phase. No pre-warmed burst over the entire view on the first tick.
	float elapsed = max(Params2.x - 0.05, 0.0);
	float time = elapsed / life + (freeGlass ? 1.0 - (float(local) + 0.5) / max(1.0, round(nominal * density)) : R(key, 1));
	float epoch = floor(time);
	if (epoch < 1)
		return o;
	float age = frac(time);
	uint id = RandomBits(key ^ uint(epoch));
	o.pos.w = -epoch;
	[branch] if (ParticleParams0.x > 0.5)
	{
		float4 saved = OldPosition.Load(int3(at, 0));
		[branch] if (abs(saved.w) == epoch)
		{
			if (saved.w < 0)
				return o;
			o.pos = saved;
			o.vel = OldVelocity.Load(int3(at, 0));
			o.dye = OldAppearance.Load(int3(at, 0));
			if (!glass)
				Integrate(o, id, dust, life, age, min(ParticleParams2.z, age * life));
			o.dye.w = age;
			return o;
		}
	}
	[branch] if (edgeBirth) return Shed(o, id, dust, epoch, life, age);
	float3 sphere = Sphere(R(id, 3), R(id, 4)) * pow(R(id, 5), 1.0 / 3.0);
	float3 root = Center.xyz - float3(0, 0, 87.815 * CM);
	[branch] if (freeGlass)
	{
		float3 centre = root + sphere * (500.0 * CM);
		if (BodyMask(centre - TintWarm.xyz) > 0.0)
			return o;
		o.pos = float4(centre, epoch);
		o.vel.w = 1.4;
		o.dye = float4(1, 1, 1, age);
		return o;
	}
	float3 seed = root - CamPos.xyz + sphere * (1000.0 * CM);
	float3 contact;
	if (!NearestVisible(seed, id, contact))
		return o;
	float3 offset = contact + (CamPos.xyz - Center.xyz);
	if (length(offset) > min(1000.0 * CM, Center.w))
		return o;
	float3 dir = WaveDir();
	float previousMotion = Wave.SampleLevel(LinearClamp, saturate(offset / WorldScales.x + 0.5), 0).w;
	float above = offset.z + 90.0 - min(42.0, length(offset.xy) * 0.26);
	float perimeter = 1.0 - smoothstep(0.46 - clamp(GeoParams1.w, 0.02, 0.44) * 0.42, 0.46, length(offset) / WorldScales.x);
	float motion = saturate(smoothstep(7, 153, above) * smoothstep(40, 210, length(contact)) * TintWarm.w * perimeter * GeoParams0.x);
	float3 rest = offset - dir * (previousMotion * CM * motion);
	float3 field = FieldAt(rest);
	if (field.g * R(id, 12) < (glass ? 20.0 : (dust ? 10.0 : 15.0)))
		return o;

	// CS_1408..1410 sample colour AFTER adding G*direction. On a stabilised
	// surface the mesh has not travelled the full distance. Detach the new
	// fragment by the remaining amount without lifting the underlying floor.
	float3 born = contact + dir * (CM * (field.g * TintWarm.w - previousMotion * motion));
	float4 source = mul(ViewProj, float4(born, 1));
	if (source.w < ParticleParams2.x)
		return o;
	float2 uv = ClipUV(source);
	if (any(uv <= 0) || any(uv >= 1) || TapSafety(uv) < 0.99)
		return o;
	float3 rgb = Scene(uv);
	o.pos = float4(born + CamPos.xyz + Unit(-born) * 1.5, epoch);
	o.dye = float4(min(rgb, 64.0), age);
	if (glass) {
		o.vel.w = 0.25;
	} else {
		float k = lerp(0.7, 1.8, R(id, 28));
		o.vel.xyz = dir * (k * 0.5 * CM * (field.r * 1000.0 + field.g));
		o.vel.w = CM * (dust ? 2.0 : 15.0 + 35.0 * Lookup(1u, 94u, R(id, 27)));
		Integrate(o, id, dust, life, age, min(age * life, ParticleParams0.x > 0.5 ? ParticleParams2.z : 0.12));
	}
	return o;
}
#else

float4 ScreenPosition(float4 p)
{
#	ifdef QS_DYNAMIC
	p.xy = (p.xy + float2(1, -1) * p.w) * Exposure.yz - float2(1, -1) * p.w;
#	endif
	return p;
}
struct Sprite
{
	float4 position: SV_Position;
	float2 uv: TEXCOORD0;
	nointerpolation float4 tint: TEXCOORD1;
	nointerpolation float3 shape: TEXCOORD2;
};
struct Glass
{
	float4 position: SV_Position;
	float3 rel: TEXCOORD0;
	nointerpolation float3 normal: TEXCOORD1;
	nointerpolation float2 refraction: TEXCOORD2;
	float3 bary: TEXCOORD3;
};
#	if defined(QS_PARTICLE_VS)
Sprite ParticleVS(uint vertex : SV_VertexID, uint instance : SV_InstanceID)
{
	Sprite o = (Sprite)0;
	o.position = float4(2, 2, 0, 1);
	int3 at = int3(instance % WIDTH, instance / WIDTH, 0);
	float4 pos = Positions.Load(at);
	if (pos.w < 0.5)
		return o;
	uint id = RandomBits(Stream(instance) ^ uint(pos.w));
	float4 color = Appearances.Load(at);
	float3 rel = pos.xyz - CamPos.xyz;
	float z = dot(rel, CamFwd.xyz);
	if (z < 28.0)
		return o;
	float4 proj = mul(ViewProj, float4(rel, 1));
	if (proj.w <= 1e-4)
		return o;
	float fade = smoothstep(40.0, 122.0, z) * (1.0 - BodyMask(pos.xyz - TintWarm.xyz));
	fade *= 1.0 - smoothstep(0.80, 1.08, length(pos.xyz - Center.xyz) / max(Center.w, 1.0));
	float initial = Velocities.Load(at).w;
	bool edgeBirth = initial < 0;
	float size = abs(initial) * Lookup(2u, 53u, color.w);
	if (edgeBirth)
		fade *= 1.0 - smoothstep(0.59, 0.97, color.w);
	float diameter = size * ResTime.y / (2.0 * max(CamUp.w, 0.1) * z);
	if (diameter < 0.24 || fade <= 0.001)
		return o;
	bool dust = instance < DUST_LIMIT;
	float ceiling = edgeBirth ? (dust ? 0.008 : 0.069) : (dust ? 0.007 : 0.062);
	float extent = clamp(diameter, 1.0, ResTime.y * ceiling);
	float2 q = Corner(vertex);
	float2 p = q * 2.0 - 1.0;
	float sn, cs;
	sincos(TAU * R(id, 22), sn, cs);
	p = float2(p.x * cs - p.y * sn, p.x * sn + p.y * cs);
	proj.xy += p * (extent / ResTime.xy) * proj.w;
	o.position = ScreenPosition(proj);
	o.uv = q;
	o.tint = float4(color.rgb, fade * saturate(diameter));
	o.shape = float3(z, floor(R(id, 23) * 4.0), extent);
	return o;
}

#	elif defined(QS_PARTICLE_PS)
float4 ParticlePS(Sprite input) : SV_Target
{
	float2 uv = input.position.xy / ResTime.xy;
#		ifdef QS_DYNAMIC
	if (any(uv >= 1.0) || Exposure.w > 0)
		discard;
#		endif
	float visibility = Visible(uv, input.shape.x, 1.0);
	uint sub = uint(input.shape.y);
	float2 corner = float2(float(sub & 1u), float(sub >> 1u));
	float lod = clamp(log2(256.0 / max(input.shape.z, 1.0)), 0.0, 6.0);
	float pad = min(0.24, 0.51 * exp2(ceil(lod)) / 256.0);
	float2 loc = (corner + clamp(input.uv, pad, 1.0 - pad)) * 0.5;
	float opacity = SubUV.SampleLevel(LinearClamp, loc, lod).r;
	// Original BC1 sRGB sub-UV, mip-filtered before the original coverage test.
	float w = clamp(0.45 * fwidth(opacity), 0.006, 0.22);
	float covered = smoothstep(0.3333 - w, 0.3333 + w, opacity);
	float strength = TintWarm.w * Params0.y * Params1.y;
	float alpha = saturate(covered * visibility * input.tint.a * min(strength, 1.0));
	clip(alpha - 0.001);
	float3 color = input.tint.rgb * max(strength, 1.0) * Exposure.x;
	if (int(Params2.w + 0.5) == 6)
		return float4(alpha.xxx, alpha);
	return float4(color * alpha, alpha);
}

#	elif defined(QS_GLASS_VS)
float3 MeshVertex(uint i)
{
	return float3(PackedFloat(5u, 3u * i), PackedFloat(5u, 3u * i + 1u), PackedFloat(5u, 3u * i + 2u));
}
float3 Rotate(float3 v, float3 axis, float rad)
{
	float c, s;
	sincos(rad, s, c);
	return c * v + s * cross(axis, v) + (1 - c) * dot(v, axis) * axis;
}
Glass GlassVS(uint vertex : SV_VertexID, uint instance : SV_InstanceID)
{
	Glass o = (Glass)0;
	o.position = float4(2, 2, 0, 1);
	int3 at = int3(instance % WIDTH, GLASS_ROW + instance / WIDTH, 0);
	float4 pos = Positions.Load(at);
	if (pos.w < 0.5)
		return o;
	bool large = instance < 20u;
	float age = Appearances.Load(at).w;
	float amount = (large ? 0.03 : 0.05) * Lookup(4u, 68u, age);
	float3 rel = pos.xyz - CamPos.xyz;
	float z = dot(rel, CamFwd.xyz);
	float fade = large ? smoothstep(144, 265, z) : smoothstep(60, 145, z);
	fade *= 1.0 - smoothstep(0.76, 1.02, length(pos.xyz - Center.xyz) / max(Center.w, 1.0));
	if (fade * amount < 0.00002)
		return o;
	uint id = RandomBits(Stream(GLASS_ROW * WIDTH + instance) ^ uint(pos.w));
	uint face = (vertex / 3u) * 3u;
	float3 a = MeshVertex(face), b = MeshVertex(face + 1u), c = MeshVertex(face + 2u);
	uint corner = vertex % 3u;
	float scale = CM * Velocities.Load(at).w;
	float3 localPoint = (corner == 0u ? a : (corner == 1u ? b : c)) * scale;
	float3 n = Unit(cross(c - a, b - a));
	float3 axis = Sphere(R(id, 42), R(id, 43));
	float angle = TAU * (R(id, 44) + 0.015 * age * (large ? 2.0 : 0.5));
	float3 twist = Sphere(R(id, 45), R(id, 46));
	float roll = TAU * R(id, 47);
	float3 worldN = Rotate(Rotate(n, twist, roll), axis, angle);
	float3 worldP = rel + Rotate(Rotate(localPoint, twist, roll), axis, angle);
	// Discard the far side of each tetrahedron once for all three vertices.
	// Always test against A. Tests using the three different corners
	// can disagree at grazing incidence due to rounding.
	float3 planePoint = rel + Rotate(Rotate(a * scale, twist, roll), axis, angle);
	if (dot(worldN, planePoint) >= 0.0)
		return o;
	o.rel = worldP;
	o.position = ScreenPosition(mul(ViewProj, float4(worldP, 1)));
	o.normal = worldN;
	o.refraction = float2(amount, fade);
	o.bary = float3(corner == 0u, corner == 1u, corner == 2u);
	return o;
}

#	elif defined(QS_GLASS_PS)
float4 GlassPS(Glass input) : SV_Target
{
	float2 uv = input.position.xy / ResTime.xy;
#		ifdef QS_DYNAMIC
	if (any(uv >= 1.0) || Exposure.w > 0)
		discard;
#		endif
	float depth = dot(input.rel, CamFwd.xyz);
	float visible = Visible(uv, depth, 3.0);
	float3 n = input.normal;
	float2 face = float2(dot(n, CamRight.xyz), -dot(n, CamUp.xyz));
	float edge = 1.0 - saturate(dot(n, Unit(-input.rel)));
	float2 st = input.bary.yz;
	float4 prism = Optics.SampleLevel(LinearClamp, float2(0.5, 0) + 0.5 * clamp(st, 0.004, 0.996), 0);
	float detail = GeoParams1.y;
	face += (prism.gb * 2.0 - 1.0) * (detail * 0.35);
	// M_TimeBreak_Refraction / PS_835. Reject subpixel offsets BEFORE
	// projection scaling. width * proj.xx == height / tan(fovY/2).
	float disp = input.refraction.x * GeoParams1.x;
	float2 offsetPixels = face * (disp * ResTime.xy);
	clip(max(abs(offsetPixels.x), abs(offsetPixels.y)) - 1.0);
	float2 off = offsetPixels * (0.00023 / max(0.1, CamUp.w)) * float2(1.0 / CamRight.w, 1.0);
	off *= 1.0 + 0.55 * detail * prism.r;
	float2 tap = uv + off;
	float raw = Depth.Load(int3(Pixel(tap), 0));
	float behind = dot(Reconstruct(tap, raw), CamFwd.xyz);
	// Both cooked uniform layouts specify zero refraction depth bias.
	// Fade over one source cm and retain Skyrim foreground protection.
	float zGuard = raw >= 0.999999 ? 1.0 : saturate((behind - depth) / CM);
	off *= zGuard;
	float2 displaced = uv + off;
	float spread = (0.07 + 0.22 * edge) * GeoParams1.z * Params0.w;
	float2 split = off * spread;
	float3 target = Scene(displaced);
	target.r = Scene(displaced + split).r;
	target.b = Scene(displaced - split).b;
	float valid = zGuard * min(TapSafety(displaced), min(TapSafety(displaced + split), TapSafety(displaced - split)));
	// Extra supplied prism assets only add fine colour on glancing faces.
	float3 mapped = Optics.SampleLevel(LinearClamp, 0.5 * clamp(st, 0.004, 0.996), 0).gba;
	float4 detailMap = Optics.SampleLevel(LinearClamp, float2(0, 0.5) + 0.5 * clamp(st, 0.004, 0.996), 0);
	float phase = dot(detailMap.gba, float3(0.40, 0.32, 0.28));
	float3 glint = mapped * prism.r + detailMap.r * (phase - 0.4) * detailMap.gba;
	target += detail * edge * disp * max(glint, 0.0);
	float alpha = saturate(TintWarm.w * Params0.y * GeoParams0.y * input.refraction.y * valid * visible);
	alpha *= smoothstep(0.0, 0.002, disp) * 0.92;
	clip(alpha - 0.001);
	int debug = int(Params2.w + 0.5);
	if (debug == 6)
		return float4(alpha.xxx, alpha);
	if (debug == 9)
		target = abs(target - Scene(uv));
	return float4(target * (alpha * Exposure.x), alpha);
}
#	endif
#endif
