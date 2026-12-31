// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "Log.h"
#include <array>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <span>
#include <stdexcept>
#include <string>
#include <vector>

namespace qfx
{
	using Data = std::vector<uint8_t>;
	using Bytes = std::span<const uint8_t>;
	// Detect incomplete local installs. Only the add-on's own files have checksums.
	inline uint32_t checksum(Bytes bytes)
	{
		static constexpr auto table = [] {
			std::array<uint32_t, 256> t{};
			for (uint32_t i = 0; i < 256; ++i) {
				auto x = i;
				for (int j = 0; j < 8; ++j) x = (x >> 1) ^ (0xedb88320u & (0u - (x & 1u)));
				t[i] = x;
			}
			return t;
		}();
		uint32_t c = ~0u;
		for (auto b : bytes) c = table[(b ^ c) & 255] ^ (c >> 8);
		return ~c;
	}
	struct Files
	{
		std::filesystem::path root;
		Data read(const char* name) const
		{
			std::ifstream manifest(root / "checksums.txt");
			std::string key;
			size_t length = 0;
			uint32_t sum = 0;
			bool found = false;
			while (manifest >> key >> length >> sum) {
				if (key == name) {
					found = true;
					break;
				}
			}
			if (!found || length < 4 || length > 64u * 1024u * 1024u)
				throw std::runtime_error(name);
			std::ifstream stream(root / name, std::ios::binary | std::ios::ate);
			if (!stream || stream.tellg() != std::streamoff(length))
				throw std::runtime_error(name);
			stream.seekg(0);
			Data content(length);
			if (!stream.read(reinterpret_cast<char*>(content.data()), length) || checksum(content) != sum)
				throw std::runtime_error(name);
			return content;
		}
	};
	inline uint32_t word(const uint8_t* p) noexcept
	{
		uint32_t w = 0;
		std::memcpy(&w, p, 4);
		return w;
	}
	inline bool starts(Bytes b, const char* tag) noexcept
	{
		return b.size() >= 4 && !std::memcmp(b.data(), tag, 4);
	}
	struct Program
	{
		Bytes input, output, body;
		static Program parse(Bytes bytes) noexcept
		{
			Program p{};
			if (bytes.size() < 36 || !starts(bytes, "DXBC") || word(bytes.data() + 24) != bytes.size())
				return {};
			uint32_t n = word(bytes.data() + 28);
			if (!n || n > 64 || 32 + 4 * n > bytes.size())
				return {};
			for (uint32_t i = 0; i < n; ++i) {
				const size_t offset = word(bytes.data() + 32 + 4 * i);
				if (offset < 32 + 4 * n || offset > bytes.size() - 8)
					return {};
				const size_t len = word(bytes.data() + offset + 4);
				if (len > bytes.size() - offset - 8)
					return {};
				auto block = bytes.subspan(offset, len + 8);
				if (starts(block, "ISGN"))
					p.input = block;
				if (starts(block, "OSGN"))
					p.output = block;
				if (starts(block, "SHEX"))
					p.body = block;
			}
			return p;
		}
		bool vertex() const noexcept
		{
			return input.size() >= 16 && output.size() >= 16 && body.size() >= 16 && word(body.data() + 8) == 0x10050;
		}
		bool equal(Bytes key, bool code) const noexcept
		{
			for (auto part : { input, output, code ? body : Bytes{} }) {
				if (part.empty())
					continue;
				if (key.size() < part.size() || std::memcmp(part.data(), key.data(), part.size()))
					return false;
				key = key.subspan(part.size());
			}
			return code ? key.empty() : starts(key, "SHEX");
		}
	};
	struct Variants
	{
		struct Entry
		{
			uint32_t family;
			Bytes key, binary;
		};
		Data storage;
		std::vector<Entry> entries;
		bool load(const Files& files)
		{
			entries.clear();
			storage = files.read("bindings.qsv");
			const Bytes raw(storage);
			if (raw.size() < 8 || !starts(raw, "QSV1"))
				return false;
			const auto count = word(raw.data() + 4);
			if (count == 0 || count > 4096)
				return false;
			auto remain = raw.subspan(8);
			std::vector<Entry> parsed;
			for (unsigned i = 0; i < count; ++i) {
				if (remain.size() < 12)
					return false;
				const auto pass = word(remain.data());
				const size_t k = word(remain.data() + 4), s = word(remain.data() + 8);
				if ((pass != 1 && pass != 2) || k < 48 || s < 48 || k + s > remain.size() - 12)
					return false;
				Entry entry{ pass, remain.subspan(12, k), remain.subspan(12 + k, s) };
				auto vs = Program::parse(entry.binary);
				if (!vs.vertex() || !vs.equal(entry.key, false))
					return false;
				parsed.push_back(entry);
				remain = remain.subspan(12 + k + s);
			}
			if (!remain.empty())
				return false;
			entries.swap(parsed);
			return true;
		}
		// Compare executable instructions and both signatures, excluding paths,
		// debug info, compiler strings and the order of nonexecutable sections.
		uint32_t match(const void* bytecode, size_t size) const noexcept
		{
			if (!bytecode || size < 36 || size > 16u * 1024u * 1024u || entries.empty())
				return 0;
			const auto vs = Program::parse(Bytes(static_cast<const uint8_t*>(bytecode), size));
			if (!vs.vertex())
				return 0;
			const auto len = vs.input.size() + vs.output.size() + vs.body.size();
			for (size_t i = 0; i < entries.size(); ++i)
				if (entries[i].key.size() == len && vs.equal(entries[i].key, true))
					return static_cast<uint32_t>(i) + 1;
			return 0;
		}
	};
}
