// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#include <cstdint>

// Shared, process-local control block published by the SKSE plugin and read by the
// QuantumShatterFX. Both are DLLs inside the same
// game process, so a page-file mapping gives a reliable, allocation-free bridge without
// any exported C++ ABI dependency.
namespace qsfxbridge
{
	inline constexpr wchar_t kMappingName[] = L"Local\\QuantumShatteringRenderBridge";
	inline constexpr std::uint32_t kMagic = 0x51535231u;  // QSR1
	inline constexpr std::uint32_t kVersion = 4u;

	struct alignas(64) Shared
	{
		volatile std::uint32_t seq;  // seqlock: writer increments before/after
		std::uint32_t magic;
		std::uint32_t version;
		std::uint32_t flags;
		volatile std::int64_t heartbeatNs;  // QPC/steady_clock ns; stale when game update stops
		volatile float active;              // 0..1 master envelope (0 when effect off)
		volatile float envelope;            // same as active, explicit
		volatile float intensity;           // 1.0
		volatile float waveClock;           // continuous animation clock (seconds)
		volatile float seed;                // 0..1 per-trigger seed
		volatile float manual;              // 1 when the dominant source is manual
		volatile float progress;            // 0..1 transient progress
		volatile float center[4];           // effect center xyz (absolute world), radius
		// Written only by the render extension after it consumed the state for a real
		// draw.  ackSeq is informational; ackNs (same process-wide steady_clock time base as
		// heartbeatNs) records a completed frame for diagnostics.
		volatile std::uint32_t ackSeq;
		volatile std::uint32_t ackPad;
		volatile std::int64_t ackNs;
		// Protocol 4. Keep the older control fields for wire compatibility.
		// The renderer evaluates both scan directions from elapsedSeconds.
		volatile float postControl;
		volatile float postWeight;
		volatile float elapsedSeconds;
		volatile float pad;
	};
	static_assert(sizeof(Shared) <= 256, "bridge control block grew unexpectedly");
}
