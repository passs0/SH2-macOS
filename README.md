<p align="center">
  <img src="docs/logo.png" width="200" alt="SILENT HILL 2 Logo" />
</p>

<h1 align="center">SH2-macOS</h1>

<p align="center">
  Native Apple Silicon macOS port of the GOG release of <em>SILENT HILL 2</em> (2024) via static arm64-to-Metal recompilation, with no Wine or Rosetta.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B%20%7C%20Apple%20Silicon-black?logo=apple" alt="macOS 15.0+ | Apple Silicon" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" /></a>
</p>

<p align="center">
  <img src="docs/screenshot.png" width="680" alt="SILENT HILL 2 running natively on Apple Silicon" />
</p>

---

## What it does

- **GOG `1.0.10` ready:** Remapped for the GOG Windows build (`79785`) with Steam checks removed, launching straight into an offline account without a sign-in prompt.
- **Native arm64 and Metal:** Unreal Engine 5.1 and the game code run natively on Apple Silicon with the game's own lighting, shadows and **true HDR10/EDR** (Rec. 2020 PQ output, without the washed-out colors typical of Wine HDR).
- **MetalFX & built-in FSR 4 upscaling + frame generation:** Apple's MetalFX temporal scaler stands in for DLSS, and MetalFX frame interpolation doubles the output frame rate on macOS 26+. `pikandchute/fsr4-native-macos` (`libfsr4hook.dylib` + runtime assets) is bundled directly inside `SILENT HILL 2.app` and activates automatically on macOS 26+, falling back silently to stock MetalFX on macOS 15+.
- **No white outlines on dark edges:** The game's sharpening filter takes pixels next to pure black below zero, and Metal turned the resulting NaN into white where D3D stores black. Pixel shaders are now guarded against it.
- **Caches that stay small:** Converted shaders and Metal pipelines are cached under `~/Library/Caches/sh2-recomp`, by version; the caches of older versions are removed at start-up.
- **Controller and audio fixes:** DualSense and DualShock touchpad clicks open the inventory, and a macOS audio start-up crash is fixed.
- **Built-in cheats:** Use the **Cheats** menu bar item or press `F5` (God Mode), `F6` (Unlimited Ammo), or `F7` (Low Mesh Detail).

## Performance (M2 Pro)

Measured at 1080p with MetalFX Balanced (the game renders `1130x636`), Epic preset, in an apartment room:

| Mode | Render rate | Output | GPU time per rendered frame |
| :--- | :--- | :--- | :--- |
| Frame generation off (apartment room) | ~37 FPS | ~37 FPS | ~27 ms |
| Frame generation on (apartment room) | ~29 FPS | ~57 FPS | ~35 ms |
| FSR 4 (`int8-lite`) + Frame generation (25 min town gameplay) | ~21 FPS avg (15–41 FPS) | ~42 FPS avg (up to ~80 FPS) | ~80 ms (~0.1 ms FSR 4 CPU encode) |

- **The GPU is the limit, not the port's CPU side.** The render thread needs about 19 ms of CPU per frame against 35 ms of GPU, and a profile-guided build of the translated code changed nothing measurable (19.2 to 18.8 ms).
- **Where the GPU time goes:** Lumen's screen probes, the volumetric fog pass (about 5 ms), and a full-resolution compute pass (about 3.4 ms). These are the game's own passes; an M2 Pro has a fraction of the power of the desktop GPUs it was tuned for.
- **First run:** every shader is converted when the game first asks for it (about 11,000 of them, a few minutes of stutter in the first levels); after that the cache is warm.

## Known limitations

- **Hitches while walking into new areas (100-800 ms, one every 5-10 s):** measured with `RT_RN_*` hitch logging, about 80% of each hitch is the engine's own translated CPU code and only about 15% is the Metal layer or pipeline creation, so there is no cheap fix in the renderer.
- **Occasional 1-3 s freezes on 16 GB Macs:** Metal allocations (~5 GB) combined with Unreal Engine 5's mapped and writable memory footprint can trigger macOS paging and asset-streaming stalls; closing background apps or lowering texture/shadow quality helps.
- **Delayed level streaming:** moving quickly into a new area can occasionally outpace background level streaming, briefly showing empty space with floating doors until the geometry finishes loading in.
- **Frame rate:** GPU-bound by the engine's Lumen, volumetric fog and compute passes.

## Install

Requires an Apple Silicon Mac (16 GB unified memory recommended), macOS 15.0+ (macOS 26.0+ for MetalFX frame generation), your own GOG Windows release of *SILENT HILL 2* (`1.0.10`, build `79785` — either the extracted folder or `setup_silent_hill_2_*.exe`), Apple Command Line Tools (`xcode-select --install`), Python 3, and [Metal Shader Converter](https://developer.apple.com/metal/shader-converter/) *(DirectX Shader Compiler is downloaded automatically if needed)*.

```zsh
git clone --recursive https://github.com/passs0/SH2-macOS.git && cd SH2-macOS
./MakeSH2App.command
```

Or pass the path to your extracted GOG folder or `setup_silent_hill_2_*.exe` directly:

```zsh
./MakeSH2App.command "/path/to/SILENT HILL 2"
./MakeSH2App.command "/path/to/setup_silent_hill_2_*.exe"
```

- `MakeSH2App.command` (via `scripts/build.sh`) extracts `setup_*.exe` if needed, verifies your GOG executable, translates the game and its audio/TBB DLLs (~3 min), compiles the arm64 app (~15 min on a 10-core Mac), bundles FSR 4 + game data, and installs `SILENT HILL 2.app` into `/Applications`.
- Saves live in `~/Library/Application Support/sh2-recomp`; logs are written to `~/Library/Logs/SH2-recomp.log`.
- For the cleanest 1080p image, set **MetalFX Preset** to **Quality**. If interactables show a white dot, switch **Settings > Gameplay / HUD > Interaction Icon** to **Button Prompts**.
- Debugging aids: `RT_RN_SHOT=<prefix>` saves the back buffer, `RT_RN_CVAR_FILE=<file>` sets console variables in a running game, `RT_RN_DUMP_PASSES=<folder>` with `RT_RN_DUMP_KEY=1` writes every render pass of one frame (hold `F9`).

*No game assets or binaries are included. Generated C files and converted Metal shaders are derived from your own copy of SILENT HILL 2 and must not be redistributed.*

## Credits

- Upstream [NightSightProductions/SH2-Recomp](https://github.com/NightSightProductions/SH2-Recomp) and [Recomp-Framework](https://github.com/NightSightProductions/Recomp-Framework).
- Built with [Google Antigravity](https://antigravity.google) — GOG adaptation, MetalFX temporal upscaling, the dark-edge shader fix, versioned caches, controller/audio fixes, and built-in cheats on top of upstream SH2-Recomp, steered and playtested by hand.

## License

[MIT](LICENSE)
