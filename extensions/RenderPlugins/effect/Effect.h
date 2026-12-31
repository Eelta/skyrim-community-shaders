// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "Gpu.h"
#include "Options.h"
#include "QuantumShatterBridge.h"
#include "QuantumShatterTiming.h"
#include <atomic>

namespace qfx
{
	namespace timing = QuantumShatterTiming;
	namespace bridge = QuantumShatterBridge;
	inline double seconds()
	{
		return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
	}
	struct Effect
	{
		Files files;
		Variants variants;
		std::atomic<uint32_t> families{ 0 }, matches{ 0 };
		std::unique_ptr<Gpu> gpu;
		timing::ScanState transition{};
		bridge::State current{};
		Wpo w{};
		Material material{};
		Post post{};
		Options options{};
		uint32_t index = 0;
		bool queued = false, history = false, recorded = false, vertexReady = false, failed = false;
		bool loggedFrame = false, loggedGeometry = false, loggedOff = false, loggedLayers = false;
		unsigned vertexCount[2]{};
		int reason = -1;
		bool open(const std::filesystem::path& path) noexcept
		{
			try {
				files.root = path;
				if (variants.load(files)) {
					trace::message("vertex interface table: %zu programs", variants.entries.size());
					return true;
				}
			} catch (...) {}
			trace::message("no valid vertex table, retaining original geometry");
			return false;
		}
		uint32_t match(const void* code, size_t bytes) noexcept
		{
			auto tag = variants.match(code, bytes);
			if (tag) {
				families.fetch_or(variants.entries[tag - 1].family, std::memory_order_relaxed);
				matches.fetch_add(1, std::memory_order_relaxed);
			}
			return tag;
		}
		bool initialize(ID3D11Device* d, uint32_t caps) noexcept
		{
			if (!d || (caps & csrh::Required) != csrh::Required)
				return false;
			try {
				auto next = std::make_unique<Gpu>();
				next->initialize(d, files, caps & csrh::WorldGeometry ? &variants : nullptr);
				gpu = std::move(next);
				reset();
				trace::message("renderer ready: vertices=%zu matches=%u families=%u",
					gpu->replacements.size(), matches.load(), families.load());
				return true;
			} catch (const std::exception& ex) {
				trace::message("disabled: missing, damaged or unsupported render input %s", ex.what());
			} catch (...) {
				trace::message("disabled: initialization failure");
			}
			return false;
		}
		void reset() noexcept
		{
			transition = {};
			current = {};
			w = {};
			material = {};
			post = {};
			index = 0;
			queued = history = recorded = vertexReady = false;
			vertexCount[0] = vertexCount[1] = 0;
		}
		bool prepare(const csrh::Frame& f, const bridge::State& input, int why, double now, const Options& opts)
		{
			if (!gpu || failed || f.blocked || f.device != gpu->device || !f.context ||
				(f.capabilities & csrh::Required) != csrh::Required || f.size < sizeof(csrh::Frame)) {
				reset();
				return false;
			}
			if (reason != why) {
				reason = why;
				if (why && why != 7 && why != 8)
					trace::message("control unavailable: reason=%d", why);
			}
			if (!transition.Update(now, input.fresh, why == 7, false)) {
				reset();
				return false;
			}
			const bool closing = transition.closing;
			const float t = closing ? transition.duration : input.elapsedSeconds;
			const auto phase = timing::Evaluate(t, input.active, closing);
			const auto sq = [](float x) { return x * x; };
			const float d2 = sq(input.center[0] - current.center[0]) + sq(input.center[1] - current.center[1]) + sq(input.center[2] - current.center[2]);
			const bool continuous = history && !queued && index + 1 == f.index && input.fresh && current.fresh &&
			                        t >= current.elapsedSeconds && t - current.elapsedSeconds < timing::MaxStep && input.manual == current.manual &&
			                        timing::CanReuse(input.waveClock, current.waveClock, input.seed, current.seed, d2) && options == opts;
			const float step = continuous ? input.waveClock - current.waveClock : 0;
			if (input.fresh)
				current = input;
			options = opts;
			index = f.index;
			const float x = current.center[0], y = current.center[1], z = current.center[2];
			const float wave = current.waveClock, seed = current.seed;
			const float scene = phase.scene;
			vertexReady = scene > .0005f && opts.amplitude > 0 && (f.capabilities & csrh::WorldGeometry) &&
			              !gpu->replacements.empty() && families.load(std::memory_order_relaxed) == 3;
			const bool reuse = continuous && w.time.x > 0 && scene > 0 && vertexReady == (w.time.y > 0);
			const float amplitude = vertexReady ? opts.amplitude : 0.f;
			w = { { scene, amplitude, wave, seed * 64 }, { x, y, z, 2100 }, { .30f, .2f, 1, 1 },
				{ 20819, 3, reuse ? 1.f : 0, opts.speedLimit }, w.time, w.center, w.shape };
			if (!closing)
				gpu->runVolume(w);
			material = { { scene, current.intensity, wave, seed * 64 }, { 2100, 630, 2450, -.02f }, { x, y, z, .30f },
				{ 0, 0, opts.surface, scene > 0 ? 1.f : 0 }, { 0, 0, 0, t }, { 20819, 3, 0, 0 } };
			post = {};
			post.time = { 0, 0, wave, seed };
			post.p0 = { input.active, current.intensity, 0, 1 };
			post.p1 = { 1, scene > 0 ? opts.particles : 0.f, 0, 1 };
			post.center = { x, y, z, 1000 };
			post.p2 = { t, opts.refraction, phase.weight, 0 };
			post.p3 = { phase.blend, phase.scan, 2, .2f };
			post.p4 = { 2.6f, .005f, 0, closing ? 1.f : 0 };
			post.t0 = { .366667f, .823563f, 1, 0 };
			post.t1 = { .633333f, .176437f, 0, 0 };
			post.t2 = { x, y, z, scene };
			post.p5 = { 1, .66f, .011f, opts.bloom };
			post.world = { 2100, 630, 2450, 1 };
			post.geo0 = { amplitude / 160.f, scene > 0 ? opts.glass : 0.f, opts.glassDensity, closing ? 0.f : 1 };
			post.geo1 = { 1, opts.detail, opts.dispersion, .30f };
			post.particles = { continuous && recorded ? 1.f : 0, opts.density, 0, 0 };
			post.limits = { 55, 5200, step, .2f };
			queued = true;
			vertexCount[0] = vertexCount[1] = 0;
			return vertexReady;
		}
		bool begin(const csrh::Frame* f) noexcept
		{
			if (!f || f->blocked || failed) {
				reset();
				return false;
			}
			try {
				bridge::State input{};
				bridge::ReadDiag diag{};
				bridge::Read(input, &diag);
				return prepare(*f, input, diag.reason, seconds(), config.get());
			} catch (...) {
				reset();
				failed = true;
				trace::message("disabled: unable to prepare field");
				return false;
			}
		}
		bool vertex(const csrh::Draw* draw, csrh::Vertex* out) noexcept
		{
			if (!vertexReady || !queued || !draw || !out || draw->size < sizeof(*draw) || !draw->tag ||
				draw->tag > gpu->replacements.size() || draw->reserved)
				return false;
			const auto id = draw->tag - 1;
			if (variants.entries[id].family != draw->pass)
				return false;
			const auto* p = draw->sphere;
			const auto sq = [](float x) { return x * x; };
			if (!(p[3] >= 0 && p[3] < 1e7f && sq(p[0] - w.center.x) + sq(p[1] - w.center.y) + sq(p[2] - w.center.z) <= sq(1000.f + p[3])))
				return false;
			out->shader = gpu->replacements[id].Get();
			out->constants[0] = gpu->wpo.Get();
			out->constants[1] = gpu->draw.Get();
			out->volumes[0] = gpu->wave[gpu->front].srv.Get();
			out->volumes[1] = gpu->wave[gpu->front ^ (w.magic.z > .5f ? 1u : 0u)].srv.Get();
			out->sampler = gpu->clamp.Get();
			++vertexCount[draw->pass - 1];
			return true;
		}
		bool complete(const csrh::Frame* f) noexcept
		{
			if (!queued)
				return false;
			if (!f || f->size < sizeof(csrh::Frame) || f->blocked || f->index != index || !f->scene || !f->color ||
				!f->target || !f->camera || !f->shared || !f->depth || f->device != gpu->device || !f->context) {
				reset();
				return false;
			}
			try {
				if (!vertexCount[0])
					post.geo0.x = 0;
				recorded = gpu->composite(*f, post, material);
				history = !transition.closing;
				queued = false;
				if (!loggedFrame) {
					trace::message("first scene submitted: %ux%u, matches=%u families=%u",
						gpu->screen.width, gpu->screen.height, matches.load(), families.load());
					loggedFrame = true;
				}
				if (!loggedLayers && recorded) {
					trace::message("submitted layers: wave=64x64x64 records=512x202 glass=%d sprites=%d",
						post.geo0.y > 0 && post.geo0.z > 0, post.p1.y > 0 && post.particles.y > 0);
					loggedLayers = true;
				}
				if (!loggedGeometry && (vertexCount[0] && vertexCount[1])) {
					trace::message("verified geometry bindings: lighting=%u utility=%u", vertexCount[0], vertexCount[1]);
					loggedGeometry = true;
				}
				if (!loggedOff && transition.closing) {
					trace::message("closing scan submitted");
					loggedOff = true;
				}
				return true;
			} catch (const std::exception& ex) {
				trace::message("disabled: frame resource error %s", ex.what());
			} catch (...) {
				trace::message("disabled: frame resource error");
			}
			reset();
			failed = true;
			return false;
		}
	};
}
