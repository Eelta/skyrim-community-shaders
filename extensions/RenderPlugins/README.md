# Companion render plugins

This directory contains a standalone SKSE render host and one optional extension for Skyrim SE 1.5.97. It lives outside the Community Shaders build and uses the existing game render sequence. Installing the companion leaves the core DLL, feature registry, shader tree and settings intact.

## Runtime contract

Install both modules in the same optional mod. The host exports `CSRenderHost_GetAPI`. An extension obtains ABI 1 and calls `API::attach` during SKSE PostLoad. Registration closes at PostPostLoad. Each module must stay loaded for the process lifetime. All pointers in [the interface](include/CSRenderHost.h) are borrowed. Matching can run concurrently on compiler threads and must only read immutable program data. GPU callbacks use the immediate render context.

The host looks for a loaded Community Shaders module, checks the game call destinations, reflects the required fields of the winning HLSL constant buffers and validates the bound scene, depth and HDR views. It uses game Address Library IDs on SE. It never reads the internal layout of the Community Shaders module. Changes to unrelated features and version numbers do not affect the contract. A changed call chain, missing pre-upscale phase, incompatible camera or exposure binding, unsupported device or missing required data prevents processing. Geometry support is optional. The original post-processing call still runs once per invocation.

The host checks the game calls at PostPostLoad, before frame generation and occlusion plugins can add their own wrappers. Each early callback forwards to its predecessor without drawing until DataLoaded has verified the renderer. Matching shadow, depth prepass and world boundaries are required to displace geometry. A missing boundary leaves geometry unchanged.

The geometry observer compares executable DXBC instructions and both vertex signatures. A match attaches immutable metadata to the original shader object. A qualifying world draw can temporarily substitute a paired shader and its resources. The host restores the previous shader, b7 and b8 (including subranges), t32, t33 and s11. It skips skinned geometry and objects under player roots. Geometry requires both Lighting and Utility matches, a verified prior scene frame and compatible hooks. Unrecognized programs keep their original bindings. Grass retains its own instance pipeline. Visible surfaces including grass receive the facet contribution from scene depth.

## Building locally

Use a Windows x64 MSVC developer prompt with a recent Windows SDK, Python 3.11 or newer, and a consistent build of CommonLibSSE-NG, fmt and spdlog. Set the following environment variables.

* `DEPS` points to the folder containing CommonLibSSE-NG, directxtk, directxmath, rapidcsv, xbyak, fmt and spdlog with the include layout in [build.cmd](build.cmd).
* `LIBS` contains CommonLibSSE.lib, fmt/fmt.lib and spdlog/spdlog.lib for the same x64 release runtime. Use a library built with SE, AE and Xbyak support as specified in the command file.
* `OUT` is a new build directory outside the game. `FXC` is the SDK fxc executable. `SHADERS` is the read-only merged shader directory that will be active in game.
* `IMAGES` is a separate directory with compatible, locally supplied image data. The build does not acquire any game assets.

```bat
call build.cmd
python compile_effect.py --fxc "%FXC%" --out "%OUT%\shaders"
python compile_variants.py --fxc "%FXC%" --shaders "%SHADERS%" --work "%OUT%\variants"
python package_inputs.py --images "%IMAGES%" --shaders "%OUT%\shaders" --variants "%OUT%\variants" --out "%OUT%\QuantumShatterFX"
```

Install the resulting CSRenderHost.dll and QuantumShatterFX.dll under SKSE/Plugins. Put the complete generated QuantumShatterFX directory next to the DLLs. Keep symbols and intermediate objects outside the game. Rebuild the local variant table after relevant shader changes. The compiler generates pairs in a separate build directory for the native, linear and ACEScg working spaces. It never edits a game shader.

### Local data

The renderer expects a controller publishing the [v4 protocol](effect/QuantumShatterBridgeShared.h). A missing, stale, torn, suspended or incompatible publication leaves the effect inactive. The renderer never starts a gameplay session itself. A fresh transition to inactive allows only a 0.4 second closing scan.

| Local input | Representation |
| --- | --- |
| qs_facets.rgba | 2048 square sRGB RGBA8 including 12 mip levels |
| qs_wave.rgba | 32 cubed signed RGBA16F curl field |
| qs_source.bc | BC3 noise volume, BC1 blink and BC1 sprite atlas using [these pitches](effect/QuantumShatterResources.h) |
| qs_optics.rgba | 1024 square RGBA8 optical samples, packed scalar curves and facets for [the particle passes](effect/Shaders/edge_particles.hlsl) |

The generated package contains these files, the private program table, ten shader objects and checksums. Binary content, controller builds and user settings are excluded from this source directory. Rendering defaults live in [Options.h](effect/Options.h). The optional SKSE Menu Framework panel saves them to the Rendering section of SKSE/Plugins/QuantumShatterFX.ini.

### Surface breakup

The surface pass projects the local wave and facet texture onto visible geometry. A depth gap on the far side of a supported surface exposes nearby background in small patches. A transient RGBA8 target carries the emission weight, coverage and outward direction to the particle pass. Newly detached dust and flakes take their colour from the intact surface and move in world space. A negative initial diameter marks this population. The size curve uses the absolute value. Existing record dimensions, the glass populations and the vertex interface stay unchanged.

The surface pass orients the depth normal toward the eye and checks local height and tangent continuity around the feet. A surface needs evidence of an actual silhouette to interrupt colour or facets on the ground. The blue component of a non-emitting fracture texel carries silhouette coverage. Glass, debris and the final grade all read the same value. The displacement and refraction guards still stabilise the footing. Depth alone can only approximate the player's outline at occluding edges.

The camera basis comes from the current perspective matrix and its paired inverse. For steep views the wave volume uses an exponential response, with a maximum half-life of 92 ms. A valid previous frame supplies the pitch. Teleports, discontinuities and new casts clear the history. Ordinary viewing angles keep the original response. Occasional non-blocking reads of the packed constants report accepted steep views and invalid camera samples in QuantumShatterFX.log.

### Validation

Check CSRenderHost.log for registration, capabilities and a verified frame. QuantumShatterFX.log reports loaded programs, successful scene submissions, geometry matches and a closing scan when observed. A submission is distinct from visual verification. Without matching vertex programs, the optical pass can still operate. Missing geometry support is logged separately. The surface normal comes from neighboring visible depths. Hidden surfaces and out-of-view particle births cannot be recovered from the depth buffer.

## Credits and licensing

Based on the public rendering sequence and shader interfaces of Community Shaders, copyright Community Shaders contributors. The companion code is licensed under GNU GPL version 3 with the repository's additional permissions. See [COPYING.txt](../../COPYING.txt) and [EXCEPTIONS.md](../../EXCEPTIONS.md). Original shader notices and third-party licenses continue to apply. Locally supplied material and converted assets remain subject to their own rights.
