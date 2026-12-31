// SPDX-License-Identifier: GPL-3.0-only
// CommonLib must precede platform headers.
#include <RE/Skyrim.h>
#include <SKSE/SKSE.h>

#include "Effect.h"
#include <Windows.h>

namespace
{
	qfx::Effect effect;
	bool registered = false;
	const csrh::Extension client{
		sizeof(csrh::Extension), csrh::Version, csrh::Required, 0, "QuantumShatterFX",
		[](const void* data, size_t bytes) noexcept { return effect.match(data, bytes); },
		[](ID3D11Device* d, uint32_t caps) noexcept { return effect.initialize(d, caps); },
		[](const csrh::Frame* f) noexcept { return effect.begin(f); },
		[](const csrh::Draw* draw, csrh::Vertex* out) noexcept { return effect.vertex(draw, out); },
		[](const csrh::Frame* f) noexcept {if(effect.complete(f))qfx::bridge::Acknowledge(); },
		[]() noexcept { effect.reset(); }
	};
	bool attach()
	{
		auto module = GetModuleHandleW(L"CSRenderHost.dll");
		if (!module)
			return false;
		auto get = reinterpret_cast<csrh::Request>(GetProcAddress(module, "CSRenderHost_GetAPI"));
		if (!get)
			return false;
		auto api = get(csrh::Version, sizeof(csrh::API), csrh::Required);
		if (!api || !csrh::Compatible(*api, csrh::Version, sizeof(csrh::API), csrh::Required) ||
			api->reserved || !api->attach)
			return false;
		qfx::config.load(L"Data/SKSE/Plugins/QuantumShatterFX.ini");
		effect.open(L"Data/SKSE/Plugins/QuantumShatterFX");
		return api->attach(&client);
	}
	void message(SKSE::MessagingInterface::Message* msg)
	{
		if (!msg)
			return;
		try {
			if (msg->type == SKSE::MessagingInterface::kPostLoad && !registered) {
				registered = attach();
				trace::message(registered ? "registered with CSRenderHost ABI 1" : "disabled: missing or incompatible host API");
			}
			if (registered && (msg->type == SKSE::MessagingInterface::kPostLoad ||
								  msg->type == SKSE::MessagingInterface::kDataLoaded))
				qfx::ui::attach();
		} catch (...) {
			trace::message("extension registration failed");
		}
	}
}
extern "C" __declspec(dllexport) bool SKSEAPI SKSEPlugin_Query(const SKSE::QueryInterface* skse, SKSE::PluginInfo* info)
{
	info->infoVersion = SKSE::PluginInfo::kVersion;
	info->name = "QuantumShatterFX";
	info->version = 700;
	return !skse->IsEditor() && skse->RuntimeVersion() == SKSE::RUNTIME_SSE_1_5_97;
}
extern "C" __declspec(dllexport) constinit auto SKSEPlugin_Version = []() {
	SKSE::PluginVersionData data;
	data.PluginVersion(REL::Version{ 7, 0, 0, 0 });
	data.PluginName("QuantumShatterFX");
	data.AuthorName("Eelta");
	data.UsesNoStructs();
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
			trace::open(*log, L"QuantumShatterFX.log");
		trace::message("Quantum Shatter FX 7.0.0, control protocol 4");
		auto* messaging = SKSE::GetMessagingInterface();
		if (!messaging || !messaging->RegisterListener("SKSE", message))
			trace::message("disabled: no SKSE messaging");
	} catch (...) {
		trace::message("initialization failure");
	}
	return true;
}
