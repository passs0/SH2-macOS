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
- **Native arm64 and Metal:** Unreal Engine 5.1 and the game code run natively on Apple Silicon, replacing the engine's D3D12 RHI directly with Metal (no Direct3D runs at runtime), with the game's own lighting, shadows, and **true HDR10/EDR** (Rec. 2020 PQ output, without the washed-out colors typical of Wine HDR).
- **MetalFX & built-in FSR 4 upscaling + ANR frame generation:** Apple's MetalFX temporal scaler stands in for DLSS, and ANR/MetalFX frame interpolation doubles the output frame rate on macOS 26+. `pikandchute/fsr4-native-macos` (`libfsr4hook.dylib` + runtime assets) is bundled directly inside `SILENT HILL 2.app` and activates automatically on macOS 26+, falling back cleanly to stock MetalFX on macOS 15+.
- **No dark-edge outlines or HDR NaN/Inf artifacts:** Pixel and compute shaders clamp negative `log`/`sqrt`/`rsqrt` domains, and both pixel `storeOutput` and compute `textureStore` zero `NaN` and `±Inf` (preventing bright white dark-edge outlines, cutscene HDR blowouts, and muzzle-flash streaks where Metal otherwise diverges from D3D).
- **Caches that stay small:** Converted shaders and sharded Metal pipelines are cached under `~/Library/Caches/sh2-recomp` by version, with older version caches cleared at startup.
- **Controller, audio, and display fixes:** DualSense and DualShock touchpad clicks open the inventory, controller haptics run off-thread to prevent macOS `gamecontrollerd` stalls and audio/GC freezes, a macOS audio startup crash is fixed, and the display stays awake during long cutscenes while the game is focused.
- **Built-in cheats:** Use the **Cheats** menu bar item or press `F5` (God Mode), `F6` (Unlimited Ammo), or `F7` (Low Mesh Detail).

## Performance (16 GB M2 Pro)

Measured at 1080p with **FSR 4.1.1 Balanced** (`1130x636` → `1920x1080`) and **ANR 2x Frame Generation** across a full playthrough (420,000+ rendered / 840,000+ displayed frames, High/Epic settings):

| Scene | Render rate | Displayed output | Median GPU time |
| :--- | :--- | :--- | :--- |
| Full playthrough gameplay (interiors, fog, combat, boss fights) | ~25 FPS avg / median | **~50 FPS** (47–56 FPS typical) | ~52 ms (~0.15 ms FSR 4 CPU) |
| Lighter indoor rooms (apartment) | ~29 FPS | **~57 FPS** | ~35 ms |
| Frame generation off (apartment) | ~37 FPS | ~37 FPS | ~27 ms |

- **Almost stutter-free pacing:** 0 gameplay freezes ≥ 500 ms across hours of continuous DualSense play (only brief level-unload transitions), ~6.5 GB avg / 6.9 GB peak Metal memory with a 2560 MB texture streaming pool.
- **GPU-limited, not CPU-limited:** Lumen's screen probes, volumetric fog, and compute passes dominate GPU time on an M2 Pro; render-thread CPU stays well ahead of the GPU.
- **First run:** Shaders are converted and cached as encountered (accelerated by parallel Metal/DXC compilation and a larger startup pipeline batch budget); subsequent launches load straight from the warm cache.

## Known limitations

- **Brief traversal and shader hitches:** Rare spikes under ~400 ms when entering brand-new areas or compiling newly encountered shaders.
- **Delayed level streaming:** Moving quickly into a new area can occasionally outpace background level streaming until geometry finishes loading.
- **Frame rate:** GPU-bound by the engine's Lumen, volumetric fog, and compute passes.

## Improvements over upstream

On top of [NightSightProductions/SH2-Recomp](https://github.com/NightSightProductions/SH2-Recomp) (`718fc0f`):

- **GOG `1.0.10` offline support:** Remapped for the GOG release with Steam checks removed.
- **Bundled FSR 4.1.1 + ANR 2× Frame Generation:** Automatic on macOS 26+ with clean MetalFX fallback on macOS 15+.
- **Cleaner HDR & lighting:** `log`/`sqrt`/`rsqrt` domain clamping plus `NaN`/`±Inf` guards on both pixel outputs and compute texture stores.
- **Smoother pacing & fewer stalls:** Off-thread controller haptics, streaming/GC hitch-smoothing CVars, runtime/Metal stall fixes, and main-thread AppKit deadlock fixes.
- **Faster first launch & leaner footprint:** Parallel shader/pipeline compilation, versioned auto-pruning caches, stripped binary symbols, and memory/thermal tuning.

## Install

Requires an Apple Silicon Mac (16 GB unified memory recommended), macOS 15.0+ (macOS 26.0+ for FSR 4 / frame generation), your own GOG Windows release of *SILENT HILL 2* (`1.0.10`, build `79785` — either the extracted folder or `setup_silent_hill_2_*.exe`), Apple Command Line Tools (`xcode-select --install`), Python 3, and [Metal Shader Converter](https://developer.apple.com/metal/shader-converter/) *(DirectX Shader Compiler is downloaded automatically if needed)*.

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
- To update an existing build quickly after pulling new commits: `cd SH2-macOS && git pull && ./MakeSH2App.command` only recompiles changed runtime and renderer files without re-translating the game.
- Saves live in `~/Library/Application Support/sh2-recomp`; logs are written to `~/Library/Logs/SH2-recomp.log`.
- For the cleanest 1080p image, set **MetalFX Preset** to **Quality**.
- Debugging aids: `RT_RN_SHOT=<prefix>` saves the back buffer, `RT_RN_CVAR_FILE=<file>` sets console variables in a running game, `RT_RN_DUMP_PASSES=<folder>` with `RT_RN_DUMP_KEY=1` writes every render pass of one frame (hold `F9`).

*No game assets or binaries are included. Generated C files and converted Metal shaders are derived from your own copy of SILENT HILL 2 and must not be redistributed.*

## Credits

- Upstream [NightSightProductions/SH2-Recomp](https://github.com/NightSightProductions/SH2-Recomp) and [Recomp-Framework](https://github.com/NightSightProductions/Recomp-Framework).
- [pikandchute/fsr4-native-macos](https://github.com/pikandchute/fsr4-native-macos) — native macOS FSR 4 upscaling and ANR frame generation runtime.
- Built with [Google Antigravity](https://antigravity.google) — GOG adaptation, MetalFX/FSR 4 + ANR integration, shader/cache/performance optimizations, controller/audio fixes, and built-in cheats on top of upstream SH2-Recomp, steered and playtested by hand.

## License

[MIT](LICENSE)
