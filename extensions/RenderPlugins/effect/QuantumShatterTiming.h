// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#include <algorithm>
#include <cmath>

// The trigger bridge owns the gameplay duration. Only the closing optical
// scan can continue after a fresh inactive publication. Shared with the
// offline harness so it samples exactly the same transition keys.
namespace QuantumShatterTiming
{
	constexpr float OnScan = 0.30f;
	constexpr float OffScan = 0.40f;
	constexpr float SceneDelay = 0.05f;
	constexpr float MaxStep = 0.22f;

	inline float Smooth(float t)
	{
		t = std::clamp(t, 0.0f, 1.0f);
		return t * t * (3.0f - 2.0f * t);
	}

	inline float Blend(float t)
	{
		constexpr float a = 0.06979786f, b = 0.14432207f, c = 0.2013223f;
		t = std::clamp(t, 0.0f, c);
		if (t < a)
			return t / a;
		if (t < b)
			return 1.0f - (t - a) / (b - a);
		return (t - b) / (c - b);
	}

	struct Frame
	{
		float scene, scan, blend, weight;
	};

	inline Frame Evaluate(float elapsed, float envelope, bool closing = false)
	{
		if (!std::isfinite(elapsed) || !std::isfinite(envelope) || elapsed < 0)
			return {};
		if (closing)
			return { 0.0f, std::clamp(elapsed / OffScan, 0.0f, 1.0f), 0.0f, elapsed < OffScan ? 1.0f : 0.0f };
		if (envelope <= 0.0005f)
			return {};
		envelope = std::min(envelope, 1.0f);
		return { envelope * Smooth((elapsed - SceneDelay) * 30.0f),
			std::clamp(elapsed / OnScan, 0.0f, 1.0f), Blend(elapsed - SceneDelay),
			std::max(envelope, 1.0f - Smooth((elapsed - 0.10f) / 0.20f)) };
	}

	inline bool CanReuse(float now, float before, float nowSeed, float priorSeed, float distanceSquared)
	{
		return nowSeed == priorSeed && now >= before && now - before < MaxStep && distanceSquared < 240.0f * 240.0f;
	}

	struct ScanState
	{
		bool wasActive = false;
		bool closing = false;
		double last = 0;
		double since = 0;
		float duration = 0;

		bool Update(double now, bool live, bool inactive, bool blocked)
		{
			if (blocked || !(live || inactive) || !std::isfinite(now)) {
				*this = {};
				return false;
			}
			const bool continuous = now >= last && now - last < 0.12;
			last = now;
			if (live) {
				wasActive = true;
				closing = false;
				duration = 0;
				return true;
			}
			if (!continuous) {
				*this = {};
				return false;
			}
			if (wasActive) {
				wasActive = false;
				closing = true;
				since = now;
			}
			if (!closing)
				return false;
			duration = static_cast<float>(now - since);
			if (duration >= OffScan) {
				*this = {};
				return false;
			}
			return true;
		}
	};
}
