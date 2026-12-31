// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "CSRenderHost.h"
#include <array>
#include <atomic>
#include <cstring>
#include <d3d11_1.h>
#include <mutex>
#include <wrl/client.h>

namespace csrh
{
	using Microsoft::WRL::ComPtr;
	inline constexpr size_t Capacity = 12;
	struct Tags
	{
		uint32_t value[Capacity]{};
	};
	inline constexpr GUID key{ 0xe929c594, 0x49f0, 0x4a06, { 0xb8, 0xec, 0x2b, 0x49, 0x20, 0x6a, 0x2d, 0x12 } };
	struct Client
	{
		Extension api{};
		bool ready = false;
		bool drawing = false;
	};
	struct Registry
	{
		std::array<Client, Capacity> plugins{};
		std::mutex lock;
		bool closed = false;
		size_t count = 0;
		bool attach(const Extension* ext) noexcept
		{
			if (!ext || ext->size < sizeof(Extension) || ext->version != Version ||
				ext->reserved || !ext->name || !*ext->name || !ext->initialize || !ext->composite ||
				!ext->reset || (ext->required & ~(Required | WorldGeometry)) ||
				(ext->vertex && (!ext->begin || !ext->match)))
				return false;
			std::scoped_lock guard(lock);
			if (closed || count == Capacity)
				return false;
			for (size_t i = 0; i < count; i++)
				if (!std::strcmp(plugins[i].api.name, ext->name))
					return false;
			plugins[count++].api = *ext;
			return true;
		}
		void seal() noexcept
		{
			std::scoped_lock guard(lock);
			closed = true;
		}
		void tag(ID3D11VertexShader* vs, const void* bytes, size_t len) const noexcept
		{
			if (!vs || !bytes || !len)
				return;
			Tags matches{};
			bool any = false;
			for (size_t i = 0; i < count; i++) {
				const auto match = plugins[i].api.match;
				if (match && (matches.value[i] = match(bytes, len)) != 0)
					any = true;
			}
			if (any)
				vs->SetPrivateData(key, sizeof(matches), &matches);
		}
		void initialize(ID3D11Device* d, uint32_t caps) noexcept
		{
			for (size_t i = 0; i < count; i++) {
				auto& p = plugins[i];
				p.ready = (caps & p.api.required) == p.api.required && p.api.initialize(d, caps);
				p.drawing = false;
			}
		}
		bool begin(const Frame& f) noexcept
		{
			bool active = false;
			for (size_t i = 0; i < count; i++) {
				auto& p = plugins[i];
				p.drawing = p.ready && p.api.begin && p.api.begin(&f);
				active |= p.drawing;
			}
			return active;
		}
		void composite(const Frame& f) noexcept
		{
			for (size_t i = 0; i < count; i++) {
				auto& p = plugins[i];
				p.drawing = false;
				if (p.ready)
					p.api.composite(&f);
			}
		}
		void reset() noexcept
		{
			for (size_t i = 0; i < count; i++) {
				auto& p = plugins[i];
				p.drawing = false;
				if (p.ready)
					p.api.reset();
			}
		}
	};

	// The host owns restoration, even if a different extension declines a draw.
	struct ScopedVertex
	{
		ID3D11DeviceContext* context = nullptr;
		ComPtr<ID3D11VertexShader> old;
		ComPtr<ID3D11Buffer> buffers[2];
		ComPtr<ID3D11DeviceContext1> ranged;
		UINT start[2]{}, length[2]{};
		ComPtr<ID3D11ShaderResourceView> resources[2];
		ComPtr<ID3D11SamplerState> sample;
		bool bind(ID3D11DeviceContext* c, const Registry& registry, Draw draw) noexcept
		{
			if (!c || context)
				return false;
			ComPtr<ID3D11VertexShader> current;
			c->VSGetShader(&current, nullptr, nullptr);
			Tags tags{};
			UINT size = sizeof(tags);
			if (!current || FAILED(current->GetPrivateData(key, &size, &tags)) || size != sizeof(tags))
				return false;
			for (size_t i = 0; i < registry.count; i++) {
				auto& p = registry.plugins[i];
				if (!p.drawing || !p.api.vertex || !tags.value[i])
					continue;
				draw.tag = tags.value[i];
				Vertex replacement{};
				if (!p.api.vertex(&draw, &replacement) || !replacement.shader)
					continue;
				ID3D11Buffer* b[2]{};
				ID3D11ShaderResourceView* r[2]{};
				if (SUCCEEDED(c->QueryInterface(IID_PPV_ARGS(&ranged))))
					ranged->VSGetConstantBuffers1(7, 2, b, start, length);
				else
					c->VSGetConstantBuffers(7, 2, b);
				c->VSGetShaderResources(32, 2, r);
				c->VSGetSamplers(11, 1, &sample);
				for (int j = 0; j < 2; j++) {
					buffers[j].Attach(b[j]);
					resources[j].Attach(r[j]);
				}
				old = std::move(current);
				context = c;
				c->VSSetConstantBuffers(7, 2, replacement.constants);
				c->VSSetShaderResources(32, 2, replacement.volumes);
				c->VSSetSamplers(11, 1, &replacement.sampler);
				c->VSSetShader(replacement.shader, nullptr, 0);
				return true;
			}
			return false;
		}
		void restore() noexcept
		{
			if (!context)
				return;
			ID3D11Buffer* b[] = { buffers[0].Get(), buffers[1].Get() };
			ID3D11ShaderResourceView* r[] = { resources[0].Get(), resources[1].Get() };
			context->VSSetShader(old.Get(), nullptr, 0);
			if (ranged) {
				for (UINT i = 0; i < 2; ++i) {
					if (b[i] && length[i])
						ranged->VSSetConstantBuffers1(7 + i, 1, &b[i], &start[i], &length[i]);
					else
						context->VSSetConstantBuffers(7 + i, 1, &b[i]);
				}
				ranged.Reset();
			} else
				context->VSSetConstantBuffers(7, 2, b);
			context->VSSetShaderResources(32, 2, r);
			context->VSSetSamplers(11, 1, sample.GetAddressOf());
			old.Reset();
			sample.Reset();
			for (int i = 0; i < 2; i++) {
				buffers[i].Reset();
				resources[i].Reset();
			}
			context = nullptr;
		}
	};
}
