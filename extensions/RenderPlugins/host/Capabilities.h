// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "Registry.h"
#include <algorithm>
#include <cctype>
#include <cmath>
#include <d3d11shader.h>
#include <d3dcompiler.h>
#include <filesystem>
#include <fstream>
#include <initializer_list>
#include <string>
#include <vector>

namespace csrh
{
	// Probe the small HLSL interfaces in the *winning* package, not the core DLL version.
	// Reject layout changes even when the total byte count is unchanged.
	struct Member
	{
		const char* name;
		UINT offset, size;
		D3D_SHADER_VARIABLE_CLASS kind;
		D3D_SHADER_VARIABLE_TYPE type;
	};
	inline bool layout(const std::filesystem::path& path, const char* name, UINT slot, UINT width,
		std::initializer_list<Member> fields)
	{
		std::ifstream stream(path, std::ios::binary);
		if (!stream)
			return false;
		std::string text((std::istreambuf_iterator<char>(stream)), {});
		auto first = text.find(std::string("cbuffer ") + name);
		if (first == text.npos)
			return false;
		auto last = text.find("}", first);
		if (last == text.npos || last - first > 16384)
			return false;
		auto declaration = text.substr(first, last + 1 - first) + ";";
		// No includes are resolved. Only a flat cbuffer declaration is accepted.
		if (declaration.find('#') != declaration.npos)
			return false;
		declaration += "\nfloat4 main(float4 p:SV_Position):SV_Target {return ";
		declaration += slot == 12 ? "mul(CameraViewProj,p);}\n" : "PreExposure.xxxx;}\n";
		ComPtr<ID3DBlob> code, err;
		if (FAILED(D3DCompile(declaration.data(), declaration.size(), nullptr, nullptr, nullptr, "main", "ps_5_0",
				D3DCOMPILE_ENABLE_STRICTNESS, 0, &code, &err)))
			return false;
		ComPtr<ID3D11ShaderReflection> r;
		if (FAILED(D3DReflect(code->GetBufferPointer(), code->GetBufferSize(), IID_PPV_ARGS(&r))))
			return false;
		D3D11_SHADER_INPUT_BIND_DESC resource{};
		if (FAILED(r->GetResourceBindingDescByName(name, &resource)) || resource.Type != D3D_SIT_CBUFFER || resource.BindPoint != slot)
			return false;
		auto* block = r->GetConstantBufferByName(name);
		D3D11_SHADER_BUFFER_DESC desc{};
		if (!block || FAILED(block->GetDesc(&desc)) || desc.Size < width)
			return false;
		for (const auto& check : fields) {
			auto* var = block->GetVariableByName(check.name);
			D3D11_SHADER_VARIABLE_DESC v{};
			D3D11_SHADER_TYPE_DESC t{};
			if (!var || FAILED(var->GetDesc(&v)) || v.StartOffset != check.offset || v.Size != check.size ||
				FAILED(var->GetType()->GetDesc(&t)) || t.Class != check.kind || t.Type != check.type)
				return false;
		}
		return true;
	}
	inline bool verify(const std::filesystem::path& dir)
	{
		constexpr auto rows = D3D_SVC_MATRIX_ROWS;
		constexpr auto vec = D3D_SVC_VECTOR;
		constexpr auto scalar = D3D_SVC_SCALAR;
		return layout(dir / "FrameBuffer.hlsli", "PerFrame", 12, 720, { { "CameraViewProj", 128, 64, rows, D3D_SVT_FLOAT }, { "CameraProjUnjittered", 320, 64, rows, D3D_SVT_FLOAT }, { "CameraViewInverse", 448, 64, rows, D3D_SVT_FLOAT }, { "CameraViewProjInverse", 512, 64, rows, D3D_SVT_FLOAT }, { "CameraPosAdjust", 640, 16, vec, D3D_SVT_FLOAT }, { "CameraPreviousPosAdjust", 656, 16, vec, D3D_SVT_FLOAT }, { "DynamicResolutionParams1", 688, 16, vec, D3D_SVT_FLOAT } }) && layout(dir / "SharedData.hlsli", "SharedData", 5, 704, { { "InMapMenu", 580, 4, scalar, D3D_SVT_BOOL }, { "PreExposure", 672, 4, scalar, D3D_SVT_FLOAT }, { "RcpPreExposure", 676, 4, scalar, D3D_SVT_FLOAT } });
	}
	inline bool constant(ID3D11Buffer* b, UINT required, bool exact = true) noexcept
	{
		if (!b)
			return false;
		D3D11_BUFFER_DESC d{};
		b->GetDesc(&d);
		return (d.BindFlags & D3D11_BIND_CONSTANT_BUFFER) && (exact ? d.ByteWidth == required : d.ByteWidth >= required);
	}
	inline bool compatible(const Frame& f) noexcept
	{
		if (f.size < sizeof(Frame) || (f.capabilities & Required) != Required || f.blocked || !f.context || !f.device ||
			!f.color || !f.scene || !f.depth || !f.target || !constant(f.camera, 720, false) || !constant(f.shared, 704, false))
			return false;
		D3D11_TEXTURE2D_DESC color{}, depth{};
		f.color->GetDesc(&color);
		if (color.SampleDesc.Count != 1 || color.ArraySize != 1 || color.MipLevels != 1 || color.Width < 16 || color.Height < 16 ||
			color.Width > 16384 || color.Height > 16384)
			return false;
		D3D11_SHADER_RESOURCE_VIEW_DESC sd{}, dd{};
		D3D11_RENDER_TARGET_VIEW_DESC rt{};
		f.scene->GetDesc(&sd);
		f.depth->GetDesc(&dd);
		f.target->GetDesc(&rt);
		if ((sd.Format != DXGI_FORMAT_R16G16B16A16_FLOAT && sd.Format != DXGI_FORMAT_R11G11B10_FLOAT &&
				sd.Format != DXGI_FORMAT_R32G32B32A32_FLOAT) ||
			sd.Format != rt.Format ||
			sd.ViewDimension != D3D11_SRV_DIMENSION_TEXTURE2D || rt.ViewDimension != D3D11_RTV_DIMENSION_TEXTURE2D ||
			dd.ViewDimension != D3D11_SRV_DIMENSION_TEXTURE2D || sd.Texture2D.MostDetailedMip || dd.Texture2D.MostDetailedMip ||
			rt.Texture2D.MipSlice)
			return false;
		if (dd.Format != DXGI_FORMAT_R32_FLOAT && dd.Format != DXGI_FORMAT_R16_UNORM &&
			dd.Format != DXGI_FORMAT_R24_UNORM_X8_TYPELESS && dd.Format != DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS)
			return false;
		ComPtr<ID3D11Resource> read, write, z;
		f.scene->GetResource(&read);
		f.target->GetResource(&write);
		f.depth->GetResource(&z);
		if (read.Get() != f.color || write.Get() != f.color || !z || z.Get() == f.color)
			return false;
		ComPtr<ID3D11Texture2D> tex;
		if (FAILED(z.As(&tex)))
			return false;
		tex->GetDesc(&depth);
		return depth.Width == color.Width && depth.Height == color.Height && depth.SampleDesc.Count == 1 && depth.ArraySize == 1;
	}
}
