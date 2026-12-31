// SPDX-License-Identifier: GPL-3.0-only
// Companion ABI for Community Shaders. All pointers are borrowed for the call.
// Extensions are process-lifetime SKSE modules. No STL, RTTI or game structures cross this ABI.
#pragma once
#include <cstdint>
#include <d3d11.h>
#include <type_traits>

namespace csrh
{
	inline constexpr uint32_t Version = 1;
	enum Capability : uint32_t
	{
		BeforeUpscale = 1,
		Camera = 2,
		Exposure = 4,
		WorldGeometry = 8
	};
	inline constexpr uint32_t Required = BeforeUpscale | Camera | Exposure;
	enum Pass : uint32_t
	{
		Lighting = 1,
		Utility = 2
	};
	struct Frame
	{
		uint32_t size, capabilities, index, blocked;
		ID3D11Device* device;
		ID3D11DeviceContext* context;
		// These resources are only guaranteed during composite.
		ID3D11Texture2D* color;
		ID3D11RenderTargetView* target;
		ID3D11ShaderResourceView* scene;
		ID3D11ShaderResourceView* depth;
		ID3D11Buffer* camera;  // Engine PerFrame b12
		ID3D11Buffer* shared;  // Community Shaders SharedData b5
	};
	struct Draw
	{
		uint32_t size, pass, tag, reserved;
		float sphere[4];  // world-space bounds
	};
	struct Vertex
	{
		ID3D11VertexShader* shader;
		ID3D11Buffer* constants[2];            // b7, b8
		ID3D11ShaderResourceView* volumes[2];  // t32, t33
		ID3D11SamplerState* sampler;           // s11
	};
	struct Extension
	{
		uint32_t size, version, required, reserved;
		const char* name;
		// Match is thread-safe and can run before initialization. 0 declines a shader.
		uint32_t (*match)(const void* bytecode, size_t bytes) noexcept;
		bool (*initialize)(ID3D11Device*, uint32_t offered) noexcept;
		// Return true only when interested in this frame's geometry.
		bool (*begin)(const Frame*) noexcept;
		bool (*vertex)(const Draw*, Vertex*) noexcept;
		void (*composite)(const Frame*) noexcept;
		void (*reset)() noexcept;
	};
	struct API
	{
		uint32_t size, version, potential, reserved;
		bool (*attach)(const Extension*) noexcept;
	};
	using Request = const API* (*)(uint32_t version, uint32_t minSize, uint32_t required) noexcept;
	constexpr bool Compatible(const API& api, uint32_t version, uint32_t size, uint32_t required) noexcept
	{
		return version == api.version && size >= sizeof(API) && size <= api.size &&
		       (required & api.potential) == required;
	}
	static_assert(std::is_standard_layout_v<Frame> && std::is_standard_layout_v<Extension>);
	static_assert(sizeof(void*) == 8 && sizeof(Frame) == 80 && sizeof(Extension) == 72 && sizeof(API) == 24);
}
