// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "CSRenderHost.h"
#include "Files.h"
#include "QuantumShatterResources.h"
#include <d3d11_1.h>
#include <memory>
#include <wrl/client.h>

namespace qfx
{
	using Microsoft::WRL::ComPtr;
	using Context = ID3D11DeviceContext;
	using Buffer = ComPtr<ID3D11Buffer>;
	using SRV = ComPtr<ID3D11ShaderResourceView>;
	using RTV = ComPtr<ID3D11RenderTargetView>;
	using UAV = ComPtr<ID3D11UnorderedAccessView>;
	using Sample = ComPtr<ID3D11SamplerState>;
	using VS = ComPtr<ID3D11VertexShader>;
	using PS = ComPtr<ID3D11PixelShader>;
	using CS = ComPtr<ID3D11ComputeShader>;
	struct V4
	{
		float x{}, y{}, z{}, w{};
	};
	struct Wpo
	{
		V4 time, center, shape, magic, previousTime, previousCenter, previousShape;
	};
	struct Material
	{
		V4 time, scale, center, look, fx, magic;
	};
	struct Post
	{
		V4 inv[4], cam, time, p0, p1, center, p2, p3, p4, t0, t1, t2, right, up, forward, exposure, p5, world;
		V4 vp[4], geo0, geo1, particles, player, limits;
	};
	static_assert(sizeof(Post) == 480 && offsetof(Post, vp) == 336 && sizeof(Material) == 96 && sizeof(Wpo) == 112);
	inline void check(HRESULT hr)
	{
		if (FAILED(hr)) {
			char text[48];
			std::snprintf(text, sizeof(text), "D3D11 error 0x%08x", unsigned(hr));
			throw std::runtime_error(text);
		}
	}
	struct Plane
	{
		ComPtr<ID3D11Texture2D> texture;
		SRV srv;
		RTV rtv;
		void create(ID3D11Device* d, UINT width, UINT height, DXGI_FORMAT format)
		{
			D3D11_TEXTURE2D_DESC t{};
			t.Width = width;
			t.Height = height;
			t.Format = format;
			t.MipLevels = t.ArraySize = t.SampleDesc.Count = 1;
			t.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
			check(d->CreateTexture2D(&t, nullptr, &texture));
			check(d->CreateShaderResourceView(texture.Get(), nullptr, &srv));
			check(d->CreateRenderTargetView(texture.Get(), nullptr, &rtv));
		}
	};
	struct Volume
	{
		SRV srv;
		UAV uav;
		void create(ID3D11Device* d)
		{
			D3D11_TEXTURE3D_DESC t{};
			t.Width = t.Height = t.Depth = 64;
			t.MipLevels = 1;
			t.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;
			t.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS;
			ComPtr<ID3D11Texture3D> image;
			check(d->CreateTexture3D(&t, nullptr, &image));
			check(d->CreateShaderResourceView(image.Get(), nullptr, &srv));
			check(d->CreateUnorderedAccessView(image.Get(), nullptr, &uav));
		}
	};
	struct Screen
	{
		UINT width{}, height{};
		DXGI_FORMAT format{};
		Plane lit, mixed, fracture;
		void resize(const csrh::Frame& f)
		{
			D3D11_TEXTURE2D_DESC d{};
			D3D11_SHADER_RESOURCE_VIEW_DESC s{};
			f.color->GetDesc(&d);
			f.scene->GetDesc(&s);
			if (d.Width == width && d.Height == height && s.Format == format)
				return;
			Screen next{ d.Width, d.Height, s.Format };
			next.lit.create(f.device, d.Width, d.Height, s.Format);
			next.mixed.create(f.device, d.Width, d.Height, s.Format);
			next.fracture.create(f.device, d.Width, d.Height, DXGI_FORMAT_R8G8B8A8_UNORM);
			*this = std::move(next);
		}
	};
	struct Isolate
	{
		ID3D11DeviceContext1* c;
		ComPtr<ID3DDeviceContextState> old;
		Isolate(ID3D11DeviceContext1* context, ID3DDeviceContextState* state) : c(context)
		{
			c->SwapDeviceContextState(state, &old);
			if (!old)
				throw std::runtime_error("no previous context state");
		}
		~Isolate()
		{
			c->ClearState();
			c->SwapDeviceContextState(old.Get(), nullptr);
		}
		Isolate(const Isolate&) = delete;
		Isolate& operator=(const Isolate&) = delete;
	};
	struct Gpu
	{
		ID3D11Device* device = nullptr;
		ComPtr<ID3D11DeviceContext1> ctx;
		ComPtr<ID3DDeviceContextState> blank;
		ComPtr<ID3D11RasterizerState> raster;
		ComPtr<ID3D11DepthStencilState> noDepth;
		ComPtr<ID3D11BlendState> blend;
		Sample wrap, clamp;
		Buffer wpo, draw, material, basis, frame, packed;
		UAV output;
		VS full, spriteVS, glassVS;
		PS surface, anchor, post, spritePS, glassPS;
		CS field, pack;
		SRV facets, curl, noise, blink, flake, optics;
		Volume wave[2];
		Plane records[2][3];
		Screen screen;
		std::vector<VS> replacements;
		UINT front{}, bank{};
		// Only sample constants, never the image. The map is non-blocking,
		// runs several frames after the copy and is optional on busy devices.
		Buffer sample;
		unsigned ticks = 0, inspected = 0, invalid = 0, overhead = 0;
		void reportFrame()
		{
			if (!sample || ++ticks % 7 != 0)
				return;
			if (ticks > 7) {
				D3D11_MAPPED_SUBRESOURCE data{};
				auto hr = ctx->Map(sample.Get(), 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, &data);
				if (hr == DXGI_ERROR_WAS_STILL_DRAWING)
					return;
				if (FAILED(hr)) {
					sample.Reset();
					return;
				}
				Post values{};
				std::memcpy(&values, data.pData, sizeof(values));
				ctx->Unmap(sample.Get(), 0);
				++inspected;
				bool rejected = values.exposure.w > 0;
				bool pitched = !rejected && values.forward.z < -0.8f;
				if (rejected)
					++invalid;
				if (pitched)
					++overhead;
				if (inspected == 1 || (rejected && invalid == 1) || (pitched && overhead == 1) || inspected % 180 == 0)
					trace::message("camera samples: total=%u steep=%u rejected=%u forwardZ=%.3f", inspected, overhead, invalid, values.forward.z);
			}
			ctx->CopyResource(sample.Get(), frame.Get());
		}
		void allocate(Buffer& buffer, UINT n, const void* data = nullptr)
		{
			D3D11_BUFFER_DESC desc{};
			desc.ByteWidth = n;
			desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
			D3D11_SUBRESOURCE_DATA initial{ data, 0, 0 };
			check(device->CreateBuffer(&desc, data ? &initial : nullptr, &buffer));
		}
		void createPipeline()
		{
			ComPtr<ID3D11Device1> d;
			check(device->QueryInterface(IID_PPV_ARGS(&d)));
			d->GetImmediateContext1(&ctx);
			D3D_FEATURE_LEVEL level = device->GetFeatureLevel();
			check(d->CreateDeviceContextState(0, &level, 1, D3D11_SDK_VERSION, __uuidof(ID3D11Device), nullptr, &blank));
			D3D11_RASTERIZER_DESC r{};
			r.FillMode = D3D11_FILL_SOLID;
			r.CullMode = D3D11_CULL_NONE;
			r.DepthClipEnable = TRUE;
			check(device->CreateRasterizerState(&r, &raster));
			D3D11_DEPTH_STENCIL_DESC z{};
			z.DepthFunc = D3D11_COMPARISON_ALWAYS;
			check(device->CreateDepthStencilState(&z, &noDepth));
			D3D11_BLEND_DESC b{};
			b.RenderTarget[0] = { TRUE, D3D11_BLEND_ONE, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_OP_ADD,
				D3D11_BLEND_ONE, D3D11_BLEND_ZERO, D3D11_BLEND_OP_ADD, 7 };
			check(device->CreateBlendState(&b, &blend));
			D3D11_SAMPLER_DESC s{};
			s.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
			s.MaxLOD = D3D11_FLOAT32_MAX;
			s.ComparisonFunc = D3D11_COMPARISON_NEVER;
			s.MaxAnisotropy = 1;
			s.AddressU = s.AddressV = s.AddressW = D3D11_TEXTURE_ADDRESS_WRAP;
			check(device->CreateSamplerState(&s, &wrap));
			s.AddressU = s.AddressV = s.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
			check(device->CreateSamplerState(&s, &clamp));
			V4 zero{};
			allocate(wpo, sizeof(Wpo));
			allocate(draw, sizeof(V4), &zero);
			allocate(material, sizeof(Material));
			allocate(frame, sizeof(Post));
			allocate(basis, sizeof(Post));
			D3D11_BUFFER_DESC staging{};
			staging.ByteWidth = sizeof(Post);
			staging.Usage = D3D11_USAGE_STAGING;
			staging.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
			device->CreateBuffer(&staging, nullptr, &sample);
			D3D11_BUFFER_DESC p{};
			p.BindFlags = D3D11_BIND_UNORDERED_ACCESS;
			p.ByteWidth = sizeof(Post);
			p.MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED;
			p.StructureByteStride = sizeof(V4);
			check(device->CreateBuffer(&p, nullptr, &packed));
			D3D11_UNORDERED_ACCESS_VIEW_DESC u{};
			u.ViewDimension = D3D11_UAV_DIMENSION_BUFFER;
			u.Buffer.NumElements = sizeof(Post) / sizeof(V4);
			check(device->CreateUnorderedAccessView(packed.Get(), &u, &output));
			for (auto& vol : wave) vol.create(device);
			for (auto& group : records)
				for (auto& plane : group) plane.create(device, 512, 202, DXGI_FORMAT_R32G32B32A32_FLOAT);
		}
		void createImages(const Files& files)
		{
			auto tile = files.read("qs_facets.rgba");
			ComPtr<ID3D11Texture2D> img;
			check(QuantumShatterResources::CreateFacets(device, tile, &img));
			check(device->CreateShaderResourceView(img.Get(), nullptr, &facets));
			auto flow = files.read("qs_wave.rgba");
			auto images = files.read("qs_source.bc");
			check(QuantumShatterResources::CreateImages(device, flow, images, &curl, &noise, &blink, &flake));
			auto tex = files.read("qs_optics.rgba");
			if (tex.size() != 1024 * 1024 * 4)
				throw std::runtime_error("qs_optics.rgba");
			D3D11_TEXTURE2D_DESC t{};
			t.Width = t.Height = 1024;
			t.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
			t.ArraySize = t.MipLevels = t.SampleDesc.Count = 1;
			t.Usage = D3D11_USAGE_IMMUTABLE;
			t.BindFlags = D3D11_BIND_SHADER_RESOURCE;
			D3D11_SUBRESOURCE_DATA init{ tex.data(), 4096, 0 };
			check(device->CreateTexture2D(&t, &init, &img));
			check(device->CreateShaderResourceView(img.Get(), nullptr, &optics));
		}
		void initialize(ID3D11Device* d, const Files& files, const Variants* variants)
		{
			device = d;
			createPipeline();
			createImages(files);
			auto vs = [&](const char* name, VS& v) {auto code=files.read(name);check(d->CreateVertexShader(code.data(),code.size(),nullptr,&v)); };
			auto ps = [&](const char* name, PS& p) {auto code=files.read(name);check(d->CreatePixelShader(code.data(),code.size(),nullptr,&p)); };
			auto cs = [&](const char* name, CS& c) {auto code=files.read(name);check(d->CreateComputeShader(code.data(),code.size(),nullptr,&c)); };
			vs("full.cso", full);
			vs("particle_vs.cso", spriteVS);
			vs("glass_vs.cso", glassVS);
			ps("surface.cso", surface);
			ps("anchor.cso", anchor);
			ps("post.cso", post);
			ps("glass_ps.cso", glassPS);
			ps("particle_ps.cso", spritePS);
			cs("volume.cso", field);
			cs("frame.cso", pack);
			if (!variants)
				return;
			replacements.resize(variants->entries.size());
			for (size_t i = 0; i < replacements.size(); ++i) {
				auto code = variants->entries[i].binary;
				if (FAILED(d->CreateVertexShader(code.data(), code.size(), nullptr, &replacements[i]))) {
					replacements.clear();
					trace::message("vertex creation declined, preserving scene geometry");
					break;
				}
			}
		}

		void runVolume(const Wpo& w)
		{
			Isolate scope(ctx.Get(), blank.Get());
			ctx->UpdateSubresource(wpo.Get(), 0, nullptr, &w, 0, 0);
			ID3D11ShaderResourceView* src[] = { noise.Get(), blink.Get(), w.magic.z > .5f ? wave[front].srv.Get() : nullptr };
			front ^= 1;
			ctx->CSSetShader(field.Get(), nullptr, 0);
			ctx->CSSetConstantBuffers(0, 1, wpo.GetAddressOf());
			ctx->CSSetConstantBuffers(1, 1, frame.GetAddressOf());
			ctx->CSSetSamplers(0, 1, wrap.GetAddressOf());
			ctx->CSSetShaderResources(0, 3, src);
			ctx->CSSetUnorderedAccessViews(0, 1, wave[front].uav.GetAddressOf(), nullptr);
			ctx->Dispatch(16, 16, 16);
		}
		void parameters(const csrh::Frame& f, const Post& p, const Material& m)
		{
			ctx->UpdateSubresource(basis.Get(), 0, nullptr, &p, 0, 0);
			ctx->UpdateSubresource(material.Get(), 0, nullptr, &m, 0, 0);
			ctx->CSSetConstantBuffers(0, 1, basis.GetAddressOf());
			ctx->CSSetConstantBuffers(5, 1, &f.shared);
			ctx->CSSetConstantBuffers(12, 1, &f.camera);
			ctx->CSSetShader(pack.Get(), nullptr, 0);
			ctx->CSSetUnorderedAccessViews(0, 1, output.GetAddressOf(), nullptr);
			ctx->Dispatch(1, 1, 1);
			ID3D11UnorderedAccessView* unbind = nullptr;
			ctx->CSSetUnorderedAccessViews(0, 1, &unbind, nullptr);
			ctx->CopyResource(frame.Get(), packed.Get());
			ctx->CSSetShader(nullptr, nullptr, 0);
			ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
			ctx->OMSetDepthStencilState(noDepth.Get(), 0);
			ctx->RSSetState(raster.Get());
			ID3D11SamplerState* samplers[] = { wrap.Get(), wrap.Get(), clamp.Get() };
			ctx->VSSetSamplers(0, 3, samplers);
			ctx->PSSetSamplers(0, 3, samplers);
			ctx->VSSetConstantBuffers(1, 1, frame.GetAddressOf());
			ctx->PSSetConstantBuffers(1, 1, frame.GetAddressOf());
			ctx->PSSetConstantBuffers(2, 1, material.GetAddressOf());
		}
		void viewport(UINT width, UINT height)
		{
			D3D11_VIEWPORT view{ 0, 0, float(width), float(height), 0, 1 };
			ctx->RSSetViewports(1, &view);
		}
		void clearPass()
		{
			ID3D11ShaderResourceView* empty[10]{};
			ctx->OMSetRenderTargets(0, nullptr, nullptr);
			ctx->PSSetShaderResources(0, 10, empty);
			ctx->VSSetShaderResources(0, 6, empty);
		}
		void fullscreen(ID3D11PixelShader* ps)
		{
			ctx->VSSetShader(full.Get(), nullptr, 0);
			ctx->PSSetShader(ps, nullptr, 0);
			ctx->Draw(3, 0);
		}
		void applySurface(const csrh::Frame& f)
		{
			viewport(screen.width, screen.height);
			ID3D11RenderTargetView* targets[] = { screen.lit.rtv.Get(), screen.fracture.rtv.Get() };
			ctx->OMSetRenderTargets(2, targets, nullptr);
			ID3D11ShaderResourceView* source[] = { f.scene, f.depth };
			ctx->PSSetShaderResources(0, 2, source);
			ctx->PSSetShaderResources(21, 1, facets.GetAddressOf());
			ctx->PSSetShaderResources(32, 1, wave[front].srv.GetAddressOf());
			fullscreen(surface.Get());
			clearPass();
		}
		void advanceParticles(const csrh::Frame& f, bool reuse)
		{
			auto& next = records[bank ^ 1u];
			auto& old = records[bank];
			ID3D11RenderTargetView* outputViews[] = { next[0].rtv.Get(), next[1].rtv.Get(), next[2].rtv.Get() };
			ctx->OMSetRenderTargets(3, outputViews, nullptr);
			viewport(512, 202);
			ID3D11ShaderResourceView* source[] = { f.depth, reuse ? old[0].srv.Get() : nullptr,
				reuse ? old[1].srv.Get() : nullptr, reuse ? old[2].srv.Get() : nullptr,
				wave[front].srv.Get(), curl.Get(), optics.Get(), screen.lit.srv.Get(),
				screen.fracture.srv.Get(), f.scene };
			ctx->PSSetShaderResources(0, 10, source);
			fullscreen(anchor.Get());
			clearPass();
			bank ^= 1;
		}
		void sources(ID3D11ShaderResourceView* scene, ID3D11ShaderResourceView* depth)
		{
			ID3D11ShaderResourceView* src[] = { scene, depth, flake.Get(), optics.Get(), wave[front].srv.Get(), curl.Get() };
			ctx->PSSetShaderResources(0, 6, src);
			ctx->PSSetShaderResources(8, 1, screen.fracture.srv.GetAddressOf());
		}
		void instances(const csrh::Frame& f, bool glass, bool sprites)
		{
			ctx->CopyResource(screen.mixed.texture.Get(), screen.lit.texture.Get());
			ctx->OMSetRenderTargets(1, screen.mixed.rtv.GetAddressOf(), nullptr);
			viewport(screen.width, screen.height);
			sources(screen.lit.srv.Get(), f.depth);
			auto& now = records[bank];
			ID3D11ShaderResourceView* src[] = { now[0].srv.Get(), now[1].srv.Get(), now[2].srv.Get(),
				optics.Get(), wave[front].srv.Get(), curl.Get() };
			ctx->VSSetShaderResources(0, 6, src);
			ctx->OMSetBlendState(blend.Get(), nullptr, ~0u);
			if (glass) {
				ctx->VSSetShader(glassVS.Get(), nullptr, 0);
				ctx->PSSetShader(glassPS.Get(), nullptr, 0);
				ctx->DrawInstanced(12, 4020, 0, 0);
			}
			if (sprites) {
				ctx->VSSetShader(spriteVS.Get(), nullptr, 0);
				ctx->PSSetShader(spritePS.Get(), nullptr, 0);
				ctx->DrawInstanced(6, 99328, 0, 0);
			}
			clearPass();
			ctx->OMSetBlendState(nullptr, nullptr, ~0u);
		}
		bool composite(const csrh::Frame& f, Post p, const Material& m)
		{
			Isolate scope(ctx.Get(), blank.Get());
			screen.resize(f);
			p.time.x = float(screen.width);
			p.time.y = float(screen.height);
			parameters(f, p, m);
			reportFrame();
			applySurface(f);
			const bool glass = p.geo0.y > 0 && p.geo0.z > 0;
			const bool dust = p.p1.y > 0 && p.particles.y > 0;
			if (glass || dust) {
				advanceParticles(f, p.particles.x > .5f);
				instances(f, glass, dust);
			}
			viewport(screen.width, screen.height);
			ctx->OMSetRenderTargets(1, &f.target, nullptr);
			sources((glass || dust) ? screen.mixed.srv.Get() : screen.lit.srv.Get(), f.depth);
			fullscreen(post.Get());
			return glass || dust;
		}
	};
}
