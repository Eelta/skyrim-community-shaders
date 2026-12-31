// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "Log.h"
#include <Windows.h>
#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <cwchar>
#include <filesystem>
#include <mutex>

namespace qfx
{
	struct Options
	{
		float amplitude = 160, speedLimit = 7600, surface = 1, bloom = .055f, refraction = .07f,
			  density = 1, particles = 1, glassDensity = 1, glass = 1, dispersion = 1, detail = .12f;
		bool operator==(const Options&) const = default;
	};
	struct Option
	{
		const wchar_t* key;
		const char* label;
		float Options::* field;
		float hi;
	};
	constexpr Option items[] = {
		{ L"Displacement", "场景位移", &Options::amplitude, 240 },
		{ L"SpeedLimit", "位移限速（厘米/秒，0 关闭）", &Options::speedLimit, 12000 },
		{ L"Emission", "晶面亮度", &Options::surface, 3 },
		{ L"Glow", "辉光", &Options::bloom, .35f },
		{ L"Refraction", "持续折射", &Options::refraction, .14f },
		{ L"ParticleDensity", "粒子密度", &Options::density, 1.5f },
		{ L"ParticleStrength", "粒子强度", &Options::particles, 2 },
		{ L"GlassDensity", "玻璃密度", &Options::glassDensity, 2 },
		{ L"GlassStrength", "玻璃强度", &Options::glass, 2 },
		{ L"Dispersion", "玻璃色散", &Options::dispersion, 2 },
		{ L"Prism", "棱镜细节", &Options::detail, 1 }
	};
	struct Config
	{
		std::mutex mutex;
		Options value;
		std::wstring path;
		Options get()
		{
			std::scoped_lock lock(mutex);
			return value;
		}
		void set(Options opt)
		{
			std::scoped_lock lock(mutex);
			value = opt;
		}
		void load(const std::filesystem::path& file)
		{
			std::scoped_lock lock(mutex);
			path = std::filesystem::absolute(file).wstring();
			for (const auto& item : items) {
				wchar_t buf[80]{};
				auto n = GetPrivateProfileStringW(L"Rendering", item.key, L"", buf, 80, path.c_str());
				if (!n || n >= 79)
					continue;
				char ascii[80]{};
				for (unsigned i = 0; i < n; ++i) ascii[i] = buf[i] < 128 ? static_cast<char>(buf[i]) : 0;
				float num = 0;
				auto [ptr, ec] = std::from_chars(ascii, ascii + n, num);
				if (ec == std::errc{} && ptr == ascii + n && std::isfinite(num))
					value.*item.field = std::clamp(num, 0.f, item.hi);
			}
		}
		bool save()
		{
			std::scoped_lock lock(mutex);
			if (path.empty())
				return false;
			bool ok = true;
			for (const auto& item : items) {
				char buf[80]{};
				auto [ptr, ec] = std::to_chars(buf, buf + 79, value.*item.field, std::chars_format::general, 6);
				if (ec != std::errc{})
					return false;
				wchar_t out[80]{}, read[80]{};
				std::copy(buf, ptr, out);
				ok &= WritePrivateProfileStringW(L"Rendering", item.key, out, path.c_str()) != FALSE;
				GetPrivateProfileStringW(L"Rendering", item.key, L"", read, 80, path.c_str());
				ok &= std::wcscmp(read, out) == 0;
			}
			return ok;
		}
	};
	inline Config config;
	namespace ui
	{
		using Callback = void(__stdcall*)();
		inline void (*section)(const char*, Callback) = nullptr;
		inline bool (*slider)(const char*, float*, float, float, const char*, int) = nullptr;
		inline void (*text)(const char*, const char*) = nullptr;
		inline bool (*released)() = nullptr;
		inline bool registered = false;
		inline void __stdcall draw()
		{
			auto opt = config.get();
			static bool dirty = false, ok = true;
			text("在 MMCM 中设置开关、按键、暗角和时缓。", nullptr);
			for (const auto& item : items) {
				float& f = opt.*item.field;
				if (slider(item.label, &f, 0.f, item.hi, item.hi > 10 ? "%.0f" : "%.3f", 0)) {
					f = std::isfinite(f) ? std::clamp(f, 0.f, item.hi) : Options{}.*item.field;
					config.set(opt);
					dirty = true;
				}
				if (dirty && released()) {
					ok = config.save();
					dirty = false;
					if (!ok)
						trace::message("settings write failed");
				}
			}
			if (!ok)
				text("未能保存渲染设置。", nullptr);
		}
		inline bool attach()
		{
			if (registered)
				return true;
			const auto module = GetModuleHandleW(L"SKSEMenuFramework.dll");
			if (!module)
				return false;
			section = reinterpret_cast<decltype(section)>(GetProcAddress(module, "AddSectionItem"));
			slider = reinterpret_cast<decltype(slider)>(GetProcAddress(module, "igSliderFloat"));
			text = reinterpret_cast<decltype(text)>(GetProcAddress(module, "igTextUnformatted"));
			released = reinterpret_cast<decltype(released)>(GetProcAddress(module, "igIsItemDeactivatedAfterEdit"));
			if (!section || !slider || !text || !released)
				return false;
			section("Quantum Shatter/渲染设置", draw);
			registered = true;
			return true;
		}
	}
}
