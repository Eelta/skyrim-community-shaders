// SPDX-License-Identifier: GPL-3.0-only
// Game-side extension points corresponding to the rendering sequence documented by
// Community Shaders contributors. No address or object layout inside the CS DLL is used.
// CommonLib must precede platform headers.
#include <RE/Skyrim.h>
#include <SKSE/SKSE.h>

#include "Capabilities.h"
#include "Log.h"
#include <RE/B/BSRenderPass.h>
#include <RE/R/Renderer.h>
#include <Windows.h>

namespace
{
	using namespace csrh;
	constexpr char credit[] = "CS Render Host. Based on Community Shaders, (C) Community Shaders contributors (GPL-3.0).";
	Registry plugins;
	const API api{ sizeof(API), Version, Required | WorldGeometry, 0, [](const Extension* e) noexcept {
					  return plugins.attach(e);
				  } };
	HMODULE core = nullptr;
	std::atomic<bool> linked{ false };
	std::atomic<bool> resetRequested{ false };
	ID3D11Device* observed = nullptr;
	ID3D11DeviceContext* context = nullptr;
	ID3D11Buffer** perFrame = nullptr;
	ComPtr<ID3D11Buffer> shared;
	uint32_t caps = 0, index = 0;
	bool prepared = false, drawing = false, worldSeen = false;
	bool firstPost = true, awaitingBuffers = false, lastFrameValid = false;
	using PostFn = void (*)(RE::ImageSpaceManager*, uint32_t, RE::RENDER_TARGET, void*, bool);
	using WorldFn = void (*)(bool);
	using DepthFn = void (*)(bool, bool);
	using InitFn = void (*)();
	using SetupFn = void (*)(RE::BSShader*, RE::BSRenderPass*, uint32_t);
	using CreateFn = HRESULT(STDMETHODCALLTYPE*)(ID3D11Device*, const void*, SIZE_T, ID3D11ClassLinkage*, ID3D11VertexShader**);
	PostFn postNext = nullptr;
	WorldFn worldNext = nullptr;
	DepthFn depthNext = nullptr;
	InitFn shadowNext = nullptr, initNext = nullptr;
	CreateFn createNext = nullptr;
	struct Region
	{
		MEMORY_BASIC_INFORMATION info{};
		bool read = false, execute = false;
		explicit Region(uintptr_t address, size_t length = 1)
		{
			if (!address || !VirtualQuery(reinterpret_cast<const void*>(address), &info, sizeof(info)) ||
				info.State != MEM_COMMIT || (info.Protect & (PAGE_NOACCESS | PAGE_GUARD)) ||
				length > info.RegionSize || address - reinterpret_cast<uintptr_t>(info.BaseAddress) > info.RegionSize - length)
				return;
			read = (info.Protect & (PAGE_READONLY | PAGE_READWRITE | PAGE_WRITECOPY | PAGE_EXECUTE_READ |
									   PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY)) != 0;
			execute = read && (info.Protect & (PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY)) != 0;
		}
	};
	// Accept a direct call or the documented SKSE trampoline form. Never follow a foreign chain.
	bool pointsToCS(uintptr_t site)
	{
		const Region game(site, 5);
		if (!core || !game.execute || game.info.AllocationBase != GetModuleHandleW(nullptr))
			return false;
		auto* p = reinterpret_cast<const uint8_t*>(site);
		if (p[0] != 0xe8)
			return false;
		int32_t distance{};
		std::memcpy(&distance, p + 1, 4);
		auto target = site + 5 + distance;
		const Region dest(target, 6);
		if (!dest.execute)
			return false;
		if (dest.info.AllocationBase == core)
			return true;
		p = reinterpret_cast<const uint8_t*>(target);
		if (p[0] != 0xff || p[1] != 0x25)
			return false;
		std::memcpy(&distance, p + 2, 4);
		auto slot = target + 6 + distance;
		if (!Region(slot, sizeof(target)).read)
			return false;
		std::memcpy(&target, reinterpret_cast<void*>(slot), sizeof(target));
		const Region jump(target);
		return jump.execute && jump.info.AllocationBase == core;
	}
	template <class Fn>
	bool chain(uintptr_t site, Fn callback, Fn& previous)
	{
		if (!pointsToCS(site))
			return false;
		previous = reinterpret_cast<Fn>(SKSE::GetTrampoline().write_call<5>(site, callback));
		return previous != nullptr;
	}
	HRESULT STDMETHODCALLTYPE createVS(ID3D11Device* d, const void* data, SIZE_T n, ID3D11ClassLinkage* linkage, ID3D11VertexShader** dst)
	{
		const HRESULT hr = createNext(d, data, n, linkage, dst);
		if (SUCCEEDED(hr) && dst && *dst && d == observed && !linkage)
			plugins.tag(*dst, data, n);
		return hr;
	}
	void init()
	{
		// The device exists at the game's InitD3D call. Observe successful VS creation
		// before CS starts populating the cache. Leave each original object intact.
		if (!createNext) {
			auto* renderer = RE::BSGraphics::Renderer::GetSingleton();
			auto* d = renderer ? reinterpret_cast<ID3D11Device*>(renderer->GetRuntimeData().forwarder) : nullptr;
			if (d) {
				auto* table = *reinterpret_cast<uintptr_t**>(d);
				auto previous = table[12];
				if (Region(previous).execute && previous != reinterpret_cast<uintptr_t>(&createVS)) {
					observed = d;
					createNext = reinterpret_cast<CreateFn>(previous);
					const auto replacement = reinterpret_cast<uintptr_t>(&createVS);
					if (!REL::safe_write(reinterpret_cast<uintptr_t>(table + 12), &replacement, sizeof(replacement), &previous, sizeof(previous))) {
						observed = nullptr;
						createNext = nullptr;
					}
				}
			}
		}
		initNext();
		trace::message("device observer %s", observed ? "ready" : "unavailable");
	}
	bool suspended()
	{
		auto* ui = RE::UI::GetSingleton();
		return !ui || ui->GameIsPaused() || ui->IsMenuOpen(RE::Console::MENU_NAME) ||
		       ui->IsMenuOpen("Main Menu") || ui->IsMenuOpen("Loading Menu") || ui->IsMenuOpen("MapMenu");
	}
	Frame getFrame(bool block)
	{
		Frame f{};
		f.size = sizeof(f);
		f.index = index;
		f.capabilities = caps;
		f.blocked = block;
		auto* renderer = RE::BSGraphics::Renderer::GetSingleton();
		if (!renderer) {
			f.blocked = 1;
			return f;
		}
		auto& rd = renderer->GetRuntimeData();
		f.device = reinterpret_cast<ID3D11Device*>(rd.forwarder);
		f.context = reinterpret_cast<ID3D11DeviceContext*>(rd.context);
		if (!f.context || f.context != context || !f.device) {
			f.blocked = 1;
			return f;
		}
		auto& color = rd.renderTargets[RE::RENDER_TARGETS::kMAIN];
		auto& depth = renderer->GetDepthStencilData().depthStencils[RE::RENDER_TARGETS_DEPTHSTENCIL::kPOST_ZPREPASS_COPY];
		f.color = reinterpret_cast<ID3D11Texture2D*>(color.texture);
		f.scene = reinterpret_cast<ID3D11ShaderResourceView*>(color.SRV);
		f.target = reinterpret_cast<ID3D11RenderTargetView*>(color.RTV);
		f.depth = reinterpret_cast<ID3D11ShaderResourceView*>(depth.depthSRV);
		f.camera = perFrame ? *perFrame : nullptr;
		f.shared = shared.Get();
		return f;
	}
	void findShared()
	{
		// The core rebinds its shared buffer on PS/CS and on selected VS passes.
		// Do not assume unrelated buffers still occupying b5 are compatible.
		ComPtr<ID3D11Buffer> b;
		context->PSGetConstantBuffers(5, 1, &b);
		if (!constant(b.Get(), 704))
			context->CSGetConstantBuffers(5, 1, &b);
		if (!constant(b.Get(), 704))
			context->VSGetConstantBuffers(5, 1, &b);
		if (constant(b.Get(), 704))
			shared = std::move(b);
	}
	struct Scope
	{
		bool enabled = false;
		ScopedVertex change;
	};
	thread_local Scope local;
	thread_local bool withinWorld = false;
	struct Geometry
	{
		SetupFn setupNext{}, restoreNext{};
		uintptr_t table{};
		template <class TableID>
		bool validate(TableID id)
		{
			table = id.address();
			if (!Region(table, 8 * sizeof(uintptr_t)).read)
				return false;
			auto* slots = reinterpret_cast<uintptr_t*>(table);
			return Region(slots[6]).execute && Region(slots[7]).execute;
		}
		void apply(SetupFn setup, SetupFn restore)
		{
			REL::Relocation<uintptr_t> vtable{ table };
			restoreNext = reinterpret_cast<SetupFn>(vtable.write_vfunc(7, restore));
			setupNext = reinterpret_cast<SetupFn>(vtable.write_vfunc(6, setup));
		}
	};
	Geometry geometry[2];
	static bool localPlayer(RE::BSGeometry* g)
	{
		auto* player = RE::PlayerCharacter::GetSingleton();
		if (!player)
			return true;
		auto* first = player->Get3D(true);
		auto* third = player->Get3D(false);
		auto* node = static_cast<RE::NiAVObject*>(g);
		for (int i = 0; node && i < 128; ++i, node = node->parent)
			if (node == first || node == third)
				return true;
		return node != nullptr;
	}
	template <uint32_t i>
	void setup(RE::BSShader* shader, RE::BSRenderPass* pass, uint32_t flags)
	{
		if (withinWorld && local.enabled) {
			local.change.restore();
			local.enabled = false;
		}
		geometry[i].setupNext(shader, pass, flags);
		if (!withinWorld || !drawing || !pass || !pass->geometry)
			return;
		auto* g = pass->geometry;
		if (g->GetGeometryRuntimeData().skinInstance || localPlayer(g))
			return;
		const auto& b = g->worldBound;
		Draw draw{ sizeof(Draw), i + 1, 0, 0, { b.center.x, b.center.y, b.center.z, b.radius } };
		local.enabled = local.change.bind(context, plugins, draw);
	}
	template <uint32_t i>
	void restore(RE::BSShader* shader, RE::BSRenderPass* pass, uint32_t flags)
	{
		if (local.enabled) {
			local.change.restore();
			local.enabled = false;
		}
		geometry[i].restoreNext(shader, pass, flags);
	}

	void finishFrame()
	{
		if (local.enabled) {
			local.change.restore();
			local.enabled = false;
		}
		shared.Reset();
		prepared = drawing = worldSeen = false;
	}
	void startFrame()
	{
		if (resetRequested.exchange(false)) {
			finishFrame();
			lastFrameValid = false;
			plugins.reset();
		}
		if (prepared)
			return;
		++index;
		prepared = true;
		auto f = getFrame(suspended());
		// Require a previously verified live frame before taking over any geometry.
		// After reset or a failed binding the scene remains entirely native until
		// color, depth, camera and CS shared constants have been observed again.
		if (!lastFrameValid || !f.target || !f.color || !f.depth || !f.scene || !constant(f.camera, 720, false))
			f.capabilities &= ~WorldGeometry;
		drawing = plugins.begin(f) && (f.capabilities & WorldGeometry);
	}
	struct WorldScope
	{
		bool previous = withinWorld;
		WorldScope() { withinWorld = true; }
		~WorldScope()
		{
			if (local.enabled) {
				local.change.restore();
				local.enabled = false;
			}
			withinWorld = previous;
		}
	};
	void shadow()
	{
		if (!linked.load(std::memory_order_acquire))
			return shadowNext();
		if (prepared) {
			finishFrame();
			lastFrameValid = false;
		}  // A loading screen can omit post-processing.
		startFrame();
		WorldScope scope;
		shadowNext();
	}
	void depth(bool a, bool b)
	{
		if (!linked.load(std::memory_order_acquire))
			return depthNext(a, b);
		startFrame();
		WorldScope scope;
		depthNext(a, b);
	}
	void world(bool flag)
	{
		if (!linked.load(std::memory_order_acquire))
			return worldNext(flag);
		if (worldSeen) {
			finishFrame();
			lastFrameValid = false;
		}
		startFrame();
		worldSeen = true;
		{
			WorldScope scope;
			worldNext(flag);
		}
		if (context)
			findShared();
	}
	void render()
	{
		startFrame();
		if (!shared && context)
			findShared();
		auto f = getFrame(suspended());
		if (!f.blocked) {
			f.blocked = !compatible(f);
			if (f.blocked && !awaitingBuffers) {
				trace::message("skipping: invalid frame bindings color=%d target=%d depth=%d b12=%d b5=%d",
					!!f.scene, !!f.target, !!f.depth, constant(f.camera, 720, false), constant(f.shared, 704));
			}
			awaitingBuffers = !!f.blocked;
			if (!f.blocked && firstPost) {
				trace::message("frame verified: pre-upscale scene, depth, b12 and b5");
				firstPost = false;
			}
		}
		lastFrameValid = !f.blocked;
		plugins.composite(f);
		finishFrame();
	}
	void post(RE::ImageSpaceManager* self, uint32_t a, RE::RENDER_TARGET target, void* p, bool flag)
	{
		if (!linked.load(std::memory_order_acquire))
			return postNext(self, a, target, p, flag);
		try {
			render();
		} catch (...) {
			lastFrameValid = false;
			finishFrame();
			plugins.reset();
			trace::message("skipping extension frame after an exception");
		}
		postNext(self, a, target, p, flag);
	}
	// CS installs these calls at PostPostLoad. Other renderers can wrap them
	// during device creation or DataLoaded. Attach while ownership is known and
	// leave later wrappers in place, even if a resource probe fails.
	void connectPhases()
	{
		const auto postSite = REL::ID(100430).address() + 0x1F0;
		if (!postNext && !chain(postSite, post, postNext))
			return;
		const auto view = REL::ID(35560).address();
		const auto shadows = view + 0x2ec, prepass = view + 0x395, scene = view + 0x831;
		if ((!worldNext && !pointsToCS(scene)) || (!shadowNext && !pointsToCS(shadows)) ||
			(!depthNext && !pointsToCS(prepass)))
			return;
		if (!shadowNext && !chain(shadows, shadow, shadowNext))
			return;
		if (!depthNext && !chain(prepass, depth, depthNext))
			return;
		if (!worldNext)
			chain(scene, world, worldNext);
	}
	bool install()
	{
		if (!core || core != GetModuleHandleW(L"CommunityShaders.dll") || !plugins.count)
			return false;
		if (!postNext || !worldNext)
			connectPhases();
		if (!postNext) {
			trace::message("disabled: no compatible pre-upscale call");
			return false;
		}
		if (!verify("Data/Shaders/Common")) {
			trace::message("disabled: incompatible shader interface");
			return false;
		}
		auto* renderer = RE::BSGraphics::Renderer::GetSingleton();
		if (!renderer)
			return false;
		const auto& rd = renderer->GetRuntimeData();
		context = reinterpret_cast<ID3D11DeviceContext*>(rd.context);
		auto* device = reinterpret_cast<ID3D11Device*>(rd.forwarder);
		perFrame = reinterpret_cast<ID3D11Buffer**>(REL::ID(524768).address());
		if (!Region(reinterpret_cast<uintptr_t>(perFrame), sizeof(void*)).read || !device || !context ||
			device->GetFeatureLevel() < D3D_FEATURE_LEVEL_11_0 || context->GetType() != D3D11_DEVICE_CONTEXT_IMMEDIATE)
			return false;
		const bool worldAvailable = worldNext && shadowNext && depthNext;
		bool vertices = observed == device && worldAvailable && geometry[0].validate(RE::VTABLE_BSLightingShader[0]) && geometry[1].validate(RE::VTABLE_BSUtilityShader[0]);
		caps = Required | (vertices ? WorldGeometry : 0u);
		plugins.initialize(device, caps);
		size_t ready = 0;
		bool geometryRequested = false;
		for (size_t i = 0; i < plugins.count; ++i) {
			const auto& client = plugins.plugins[i];
			trace::message("plugin %s: %s", client.api.name, client.ready ? "ready" : "disabled");
			if (client.ready) {
				++ready;
				geometryRequested |= client.api.vertex != nullptr;
			}
		}
		if (!ready)
			return false;
		if (vertices && geometryRequested) {
			geometry[0].apply(setup<0>, restore<0>);
			geometry[1].apply(setup<1>, restore<1>);
		} else {
			caps &= ~WorldGeometry;
			trace::message("geometry unavailable or unused, original shaders retained");
		}
		trace::message("active: %zu extensions, capabilities=%u", ready, caps);
		return true;
	}
	void message(SKSE::MessagingInterface::Message* msg)
	{
		using M = SKSE::MessagingInterface;
		if (!msg)
			return;
		try {
			switch (msg->type) {
			case M::kPostPostLoad:
				plugins.seal();
				core = GetModuleHandleW(L"CommunityShaders.dll");
				if (!core || !plugins.count) {
					trace::message("idle: core=%d clients=%zu", !!core, plugins.count);
					break;
				}
				SKSE::AllocTrampoline(128);
				connectPhases();
				trace::message("PostPostLoad CS links: post=%d shadow=%d depth=%d world=%d", !!postNext, !!shadowNext, !!depthNext, !!worldNext);
				if (!chain(REL::ID(75595).address() + 0x50, init, initNext))
					trace::message("no compatible device initialization hook, skipping geometry");
				break;
			case M::kDataLoaded:
				if (!linked.load(std::memory_order_acquire)) {
					if (install())
						linked.store(true, std::memory_order_release);
					else
						trace::message("inactive, core rendering unchanged");
				}
				break;
			case M::kPreLoadGame:
			case M::kNewGame:
			case M::kPostLoadGame:
				resetRequested = true;
				break;
			}
		} catch (...) {
			trace::message("host initialization interrupted");
		}
	}
}
extern "C" __declspec(dllexport) const csrh::API* CSRenderHost_GetAPI(
	uint32_t version, uint32_t minSize, uint32_t required) noexcept
{
	return csrh::Compatible(api, version, minSize, required) ? &api : nullptr;
}

extern "C" __declspec(dllexport) bool SKSEAPI SKSEPlugin_Query(const SKSE::QueryInterface* skse, SKSE::PluginInfo* info)
{
	info->infoVersion = SKSE::PluginInfo::kVersion;
	info->name = "CSRenderHost";
	info->version = 101;
	return !skse->IsEditor() && skse->RuntimeVersion() == SKSE::RUNTIME_SSE_1_5_97;
}
extern "C" __declspec(dllexport) constinit auto SKSEPlugin_Version = []() {
	SKSE::PluginVersionData data;
	data.PluginVersion(REL::Version{ 1, 0, 1, 0 });
	data.PluginName("CSRenderHost");
	data.AuthorName("Eelta");
	data.UsesAddressLibrary();
	data.CompatibleVersions({ SKSE::RUNTIME_SSE_1_5_97 });
	return data;
}();
extern "C" __declspec(dllexport) bool SKSEAPI SKSEPlugin_Load(const SKSE::LoadInterface* skse)
{
	if (skse->RuntimeVersion() != SKSE::RUNTIME_SSE_1_5_97)
		return false;
	REL::Module::reset();
	SKSE::Init(skse);
	try {
		if (auto log = SKSE::log::log_directory())
			trace::open(*log, L"CSRenderHost.log");
		trace::message("%s ABI 1, host 1.0.1", credit);
		const auto* messaging = SKSE::GetMessagingInterface();
		if (!messaging || !messaging->RegisterListener("SKSE", message))
			trace::message("inactive: SKSE messaging unavailable");
	} catch (...) {
		trace::message("initialization failed");
	}
	return true;
}
