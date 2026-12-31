// SPDX-License-Identifier: GPL-3.0-only
#pragma once

// Reader side of the process-local Quantum Shattering control bridge.  The state layout is
// owned by the SKSE plugin (QuantumShattering.dll) and copied verbatim into
// QuantumShatterBridgeShared.h; keep both files byte-identical when the protocol changes.
#include "QuantumShatterBridgeShared.h"

#include <Windows.h>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>

namespace QuantumShatterBridge
{
	struct State
	{
		bool fresh = false;
		float active = 0.0f;
		float waveClock = 0.0f;
		float seed = 0.0f;
		float intensity = 1.0f;
		float manual = 0.0f;
		float progress = 0.0f;
		float postControl = 0.0f;
		float postWeight = 1.0f;
		float elapsedSeconds = 0.0f;
		float center[4]{};
	};

	/// Optional diagnostic detail for a failed Read (filled even on failure).
	struct ReadDiag
	{
		int reason = 0;        // 0 ok, 1 OpenFileMapping, 2 MapViewOfFile, 3 magic, 4 version, 5 seqlock, 6 heartbeat, 7 inactive, 8 suspended, 9 invalid
		float active = 0.0f;   // last active envelope read (even when inactive/stale)
		long long ageNs = -1;  // now - heartbeat in ns (-1 unknown)
		std::uint32_t magic = 0;
		std::uint32_t version = 0;
	};

	inline qsfxbridge::Shared* MappingView(int& a_reason)
	{
		static HANDLE s_map = nullptr;
		static qsfxbridge::Shared* s_view = nullptr;
		if (s_view) {
			return s_view;
		}
		if (!s_map) {
			// Only the acknowledgement fields are writable by the consumer.
			s_map = ::OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, qsfxbridge::kMappingName);
			if (!s_map) {
				a_reason = 1;
				return nullptr;
			}
		}
		s_view = static_cast<qsfxbridge::Shared*>(::MapViewOfFile(s_map, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, sizeof(qsfxbridge::Shared)));
		if (!s_view) {
			a_reason = 2;
			return nullptr;
		}
		return s_view;
	}

	// Returns true only when a fresh, active state is available.  Opening the mapping is retried
	// until the SKSE plugin has published it; no allocation or locks are used after that.
	// Reading a valid scene does not acknowledge a draw.
	inline bool Read(State& a_out, ReadDiag* a_diag = nullptr)
	{
		a_out = State{};
		if (a_diag) {
			*a_diag = ReadDiag{};
		}
		int mapReason = 0;
		qsfxbridge::Shared* s_view = MappingView(mapReason);
		if (!s_view) {
			if (a_diag) {
				a_diag->reason = mapReason;
			}
			return false;
		}
		if (s_view->magic != qsfxbridge::kMagic) {
			if (a_diag) {
				a_diag->reason = 3;
				a_diag->magic = s_view->magic;
			}
			return false;
		}
		if (s_view->version != qsfxbridge::kVersion) {
			if (a_diag) {
				a_diag->reason = 4;
				a_diag->version = s_view->version;
			}
			return false;
		}

		std::uint32_t flags = 0;
		std::int64_t heartbeat = 0;
		float active = 0.0f, wave = 0.0f, seed = 0.0f, intensity = 0.0f, manual = 0.0f, progress = 0.0f;
		float postControl = 0.0f, postWeight = 1.0f, elapsed = 0.0f;
		float center[4]{};
		bool ok = false;
		for (int attempt = 0; attempt < 8; ++attempt) {
			const std::uint32_t s1 = s_view->seq;
			if (s1 & 1u) {
				continue;
			}
			std::atomic_thread_fence(std::memory_order_acquire);
			flags = s_view->flags;
			heartbeat = s_view->heartbeatNs;
			active = s_view->active;
			wave = s_view->waveClock;
			seed = s_view->seed;
			intensity = s_view->intensity;
			manual = s_view->manual;
			progress = s_view->progress;
			postControl = s_view->postControl;
			postWeight = s_view->postWeight;
			elapsed = s_view->elapsedSeconds;
			for (int k = 0; k < 4; ++k) {
				center[k] = s_view->center[k];
			}
			std::atomic_thread_fence(std::memory_order_acquire);
			const std::uint32_t s2 = s_view->seq;
			if (s1 == s2) {
				ok = true;
				break;
			}
		}
		if (!ok) {
			if (a_diag) {
				a_diag->reason = 5;
			}
			return false;
		}
		// If the game thread stops ticking (loading screen, pause, main menu) the heartbeat ages
		// and both CS passes become no-ops.
		const auto nowNs = std::chrono::steady_clock::now().time_since_epoch().count();
		const auto age = nowNs - heartbeat;
		if (a_diag) {
			a_diag->active = active;
			a_diag->ageNs = age;
		}
		if (heartbeat <= 0 || age < 0 || age > 300LL * 1000000LL) {
			if (a_diag) {
				a_diag->reason = 6;
			}
			return false;
		}
		if (flags != 0) {
			if (a_diag)
				a_diag->reason = 8;
			return false;
		}
		if (!(active >= 0 && active <= 1 && wave >= 0 && wave < 3602 && seed >= 0 && seed <= 1 &&
				intensity >= 0 && intensity <= 10 && (manual == 0 || manual == 1) &&
				progress >= 0 && progress <= 1 && postControl >= 0 && postControl <= 1 &&
				postWeight >= 0 && postWeight <= 1 && elapsed >= 0 && std::isfinite(elapsed) &&
				std::abs(center[0]) < 1.e8f && std::abs(center[1]) < 1.e8f && std::abs(center[2]) < 1.e8f &&
				center[3] >= 0 && center[3] < 1.e6f)) {
			if (a_diag)
				a_diag->reason = 9;
			return false;
		}
		if (!(active > 0.0005f)) {
			if (a_diag) {
				a_diag->reason = 7;
			}
			return false;
		}
		a_out.fresh = true;
		a_out.active = active;
		a_out.waveClock = wave;
		a_out.seed = seed;
		a_out.intensity = intensity;
		a_out.manual = manual;
		a_out.progress = progress;
		a_out.postControl = postControl;
		a_out.postWeight = postWeight;
		a_out.elapsedSeconds = elapsed;
		std::memcpy(a_out.center, center, sizeof(center));
		return true;
	}

	// Acknowledge only a submitted scene pass.
	inline void Acknowledge()
	{
		int mapReason = 0;
		qsfxbridge::Shared* s_view = MappingView(mapReason);
		if (!s_view || s_view->magic != qsfxbridge::kMagic || s_view->version != qsfxbridge::kVersion) {
			return;
		}
		const auto ackNow = std::chrono::steady_clock::now().time_since_epoch().count();
		s_view->ackSeq = s_view->ackSeq + 1;
		std::atomic_thread_fence(std::memory_order_release);
		s_view->ackNs = ackNow;
	}
}
