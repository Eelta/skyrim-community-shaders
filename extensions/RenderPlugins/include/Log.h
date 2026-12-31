// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <mutex>

namespace trace
{
	inline std::filesystem::path file;
	inline std::mutex gate;
	template <class... Args>
	void message(const char* fmt, Args... args) noexcept
	{
		try {
			if (file.empty())
				return;
			char buffer[1024]{};
			std::snprintf(buffer, sizeof(buffer), fmt, args...);
			std::scoped_lock lock(gate);
			std::ofstream stream(file, std::ios::app);
			const auto now = std::chrono::system_clock::now();
			stream << std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()).count()
			       << "  " << buffer << '\n';
		} catch (...) {}
	}
	inline void open(const std::filesystem::path& folder, const wchar_t* name) noexcept
	{
		try {
			file = folder / name;
			std::ofstream reset(file, std::ios::trunc);
		} catch (...) {}
	}
}
