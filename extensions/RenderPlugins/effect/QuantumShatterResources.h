// SPDX-License-Identifier: GPL-3.0-only
#pragma once
// Private cooked image layouts. This header is shared with the headless
// D3D11 check so production and validation use identical subresource pitches.
#include <array>
#include <cstdint>
#include <d3d11.h>
#include <span>

namespace QuantumShatterResources
{
	using Bytes = std::span<const std::uint8_t>;
	constexpr UINT FacetBytes = 22369620;  // 2048 sRGB RGBA8, 12 mips
	constexpr UINT FlowBytes = 262144;     // 32^3 RGBA16F, signed XYZ
	constexpr UINT ImageBytes = 998696;    // BC3 3D, blink BC1, 2x2 SubUV BC1

	inline HRESULT CreateFacets(ID3D11Device* device, Bytes pixels, ID3D11Texture2D** target)
	{
		if (!device || !target || pixels.size() != FacetBytes)
			return E_INVALIDARG;
		std::array<D3D11_SUBRESOURCE_DATA, 12> mips{};
		UINT start = 0;
		UINT pitch = 2048 * 4;
		for (auto& sub : mips) {
			sub = { pixels.data() + start, pitch, 0 };
			start += pitch * (pitch / 4);
			pitch >>= 1;
		}
		if (start != FacetBytes)
			return E_INVALIDARG;
		D3D11_TEXTURE2D_DESC desc{};
		desc.Width = desc.Height = 2048;
		desc.MipLevels = 12;
		desc.ArraySize = desc.SampleDesc.Count = 1;
		desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
		desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
		desc.Usage = D3D11_USAGE_IMMUTABLE;
		return device->CreateTexture2D(&desc, mips.data(), target);
	}

	inline HRESULT CreateImages(ID3D11Device* device, Bytes flow, Bytes images,
		ID3D11ShaderResourceView** curl, ID3D11ShaderResourceView** noise,
		ID3D11ShaderResourceView** blink, ID3D11ShaderResourceView** particles)
	{
		if (!device || !curl || !noise || !blink || !particles || flow.size() != FlowBytes || images.size() != ImageBytes)
			return E_INVALIDARG;

		D3D11_TEXTURE3D_DESC d{};
		d.Width = d.Height = d.Depth = 32;
		d.MipLevels = 1;
		d.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
		d.Usage = D3D11_USAGE_IMMUTABLE;
		d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
		auto volume = [&](const D3D11_SUBRESOURCE_DATA* levels, ID3D11ShaderResourceView** out) {
			ID3D11Texture3D* texture{};
			HRESULT hr = device->CreateTexture3D(&d, levels, &texture);
			if (SUCCEEDED(hr)) {
				hr = device->CreateShaderResourceView(texture, nullptr, out);
				texture->Release();
			}
			return hr;
		};
		const D3D11_SUBRESOURCE_DATA field{ flow.data(), 32u * 8u, 32u * 32u * 8u };
		HRESULT hr = volume(&field, curl);
		if (FAILED(hr))
			return hr;

		d.Width = d.Height = d.Depth = 64;
		d.MipLevels = 7;
		d.Format = DXGI_FORMAT_BC3_UNORM;
		std::array<D3D11_SUBRESOURCE_DATA, 7> noiseMips{};
		UINT start = 0, dim = 64;
		for (auto& sub : noiseMips) {
			const UINT padded = dim > 4 ? dim : 4;
			sub = { images.data() + start, padded * 4, padded * padded };
			start += dim * padded * padded;
			dim >>= 1;
		}
		hr = volume(noiseMips.data(), noise);
		if (FAILED(hr))
			return hr;

		D3D11_TEXTURE2D_DESC tile{};
		tile.ArraySize = tile.SampleDesc.Count = 1;
		tile.Format = DXGI_FORMAT_BC1_UNORM_SRGB;
		tile.BindFlags = D3D11_BIND_SHADER_RESOURCE;
		tile.Usage = D3D11_USAGE_IMMUTABLE;
		auto image = [&](UINT side, UINT count, ID3D11ShaderResourceView** out) {
			std::array<D3D11_SUBRESOURCE_DATA, 10> levels{};
			tile.Width = tile.Height = side;
			tile.MipLevels = count;
			for (UINT i = 0; i < count; ++i) {
				const UINT padded = side > 4 ? side : 4;
				levels[i] = { images.data() + start, padded * 2, 0 };
				start += (padded * padded) / 2;
				side >>= 1;
			}
			ID3D11Texture2D* texture{};
			HRESULT h = device->CreateTexture2D(&tile, levels.data(), &texture);
			if (SUCCEEDED(h)) {
				h = device->CreateShaderResourceView(texture, nullptr, out);
				texture->Release();
			}
			return h;
		};
		hr = image(1024, 1, blink);
		if (FAILED(hr))
			return hr;
		hr = image(512, 10, particles);
		return start == ImageBytes ? hr : E_INVALIDARG;
	}
}
