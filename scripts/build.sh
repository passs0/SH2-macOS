#!/bin/bash
#
# Builds the port from YOUR copy of SILENT HILL 2 (2024, the Windows release from GOG). Nothing from the game is
# stored in this repository: everything is generated locally from your install, and the app reads the game data from
# your install at run time.
#
# Usage: scripts/build.sh [path/to/SILENT HILL 2 | path/to/setup_silent_hill_2_*.exe]
#
# Progress lines start with "==> [n/6]" so an installer can follow along.

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> [$1/6] $2"; }

EXE_REL="SHProto/Binaries/Win64/SHProto-Win64-Shipping.exe"
TBB_REL="SHProto/Binaries/Win64/tbb.dll"
find_game() {
    local c b
    for c in "$HOME/Games/Heroic/SILENT HILL 2" \
             "$HOME/Games/SILENT HILL 2"; do
        [[ -f "$c/$EXE_REL" ]] && { echo "$c"; return; }
    done
    for b in "$HOME/Library/Application Support/CrossOver/Bottles/"*/drive_c \
             "$HOME/Library/Containers/com.isaacmarovitz.Whisky/Bottles/"*/drive_c; do
        for c in "$b/GOG Games/SILENT HILL 2" \
                 "$b/Program Files (x86)/GOG Galaxy/Games/SILENT HILL 2" \
                 "$b/Program Files/GOG Galaxy/Games/SILENT HILL 2"; do
            [[ -f "$c/$EXE_REL" ]] && { echo "$c"; return; }
        done
    done
}
GAME="${1:-$(find_game || true)}"
[[ -n "$GAME" ]] || die "the game was not found. Pass the extracted folder or the GOG setup_*.exe installer"

# If passed a GOG installer .exe (or a folder containing one), extract it into ~/Games/SILENT HILL 2.
SETUP_EXE=""
if [[ -f "$GAME" && "$GAME" == *.exe ]]; then
    SETUP_EXE="$GAME"
elif [[ -d "$GAME" && ! -f "$GAME/$EXE_REL" ]]; then
    SETUP_EXE="$(find "$GAME" -maxdepth 1 -name 'setup_silent_hill_2*.exe' ! -name '*deluxe*' | head -n 1 || true)"
fi
if [[ -n "$SETUP_EXE" ]]; then
    EXTRACTED="$HOME/Games/SILENT HILL 2"
    if [[ ! -f "$EXTRACTED/$EXE_REL" ]]; then
        if ! command -v innoextract >/dev/null 2>&1; then
            if command -v brew >/dev/null 2>&1; then
                echo "==> Installing innoextract via Homebrew"
                brew install innoextract
            else
                die "'innoextract' is required to extract $(basename "$SETUP_EXE"). Install Homebrew and run: brew install innoextract"
            fi
        fi
        echo "==> Extracting GOG installer to $EXTRACTED (this takes a few minutes)"
        TMP_EXTRACT="$HOME/Games/.sh2_extract_tmp"
        rm -rf "$TMP_EXTRACT"
        mkdir -p "$TMP_EXTRACT"
        innoextract -s -d "$TMP_EXTRACT" "$SETUP_EXE"
        if [[ -d "$TMP_EXTRACT/app" && -f "$TMP_EXTRACT/app/$EXE_REL" ]]; then
            rm -rf "$EXTRACTED"
            mv "$TMP_EXTRACT/app" "$EXTRACTED"
        elif [[ -f "$TMP_EXTRACT/$EXE_REL" ]]; then
            rm -rf "$EXTRACTED"
            mv "$TMP_EXTRACT" "$EXTRACTED"
        else
            rm -rf "$TMP_EXTRACT"
            die "extracted GOG installer did not contain $EXE_REL"
        fi
        rm -rf "$TMP_EXTRACT"
    fi
    GAME="$EXTRACTED"
fi

# GOG 1.0.10 (build 79785) release hashes (the Makefile checks the exe's hash again before translating).
SHA_EXE=0ed4160d735a0f5ec44530e0a5979eee8c1c1bc12f447eb9bf1b20e2db6daf2c
SHA_TBB=6fbb72516c91fd1085e0e9df6988c53b3e75cff5e42214920493356d8ba8745f

step 1 "Checking requirements"
for t in clang make python3 codesign ar; do
    command -v "$t" >/dev/null 2>&1 || die "'$t' was not found. Install Apple's Command Line Tools: xcode-select --install"
done
[[ "$(uname -m)" == "arm64" ]] || die "this build targets Apple Silicon Macs"
if [[ ! -d "$ROOT/framework/runtime" ]]; then
    echo "==> Initializing Recomp-Framework submodule"
    git -C "$ROOT" submodule update --init --recursive
fi
if [[ -f "$ROOT/patches/framework-macos.patch" ]] && git -C "$ROOT/framework" apply --check "$ROOT/patches/framework-macos.patch" 2>/dev/null; then
    echo "==> Applying macOS Recomp-Framework fixes"
    git -C "$ROOT/framework" apply "$ROOT/patches/framework-macos.patch"
fi

MSC_DIR="${MSC:-$([[ -d "$ROOT/prebuilt/metal-shaderconverter/include" ]] && echo "$ROOT/prebuilt/metal-shaderconverter" || echo "/usr/local")}"
[[ -f "$MSC_DIR/include/metal_irconverter/metal_irconverter.h" ]] || die "Metal Shader Converter was not found in $MSC_DIR (install from https://developer.apple.com/metal/shader-converter/ or set MSC=<prefix>)"

find_dxc() {
    local d
    for d in "${DXC:-}" "$ROOT/prebuilt/dxc" "/usr/local" "$HOME"/VulkanSDK/*/macOS; do
        [[ -n "$d" && -f "$d/include/dxc/dxcapi.h" && -f "$d/lib/libdxcompiler.dylib" ]] && { echo "$d"; return; }
    done
}
DXC_DIR="$(find_dxc || true)"
if [[ -z "$DXC_DIR" ]]; then
    echo "==> Downloading DirectX Shader Compiler (LunarG Vulkan SDK)"
    DXC_CACHE="$ROOT/build/dxc-cache"
    rm -rf "$DXC_CACHE"
    mkdir -p "$DXC_CACHE"
    VULKAN_VER=$(curl -fsSL "https://vulkan.lunarg.com/sdk/latest/mac.txt" 2>/dev/null | tr -d '[:space:]' || true)
    VULKAN_VER="${VULKAN_VER:-1.4.363.1}"
    VULKAN_ZIP="$DXC_CACHE/vulkansdk-macos-$VULKAN_VER.zip"
    curl -fL "https://sdk.lunarg.com/sdk/download/$VULKAN_VER/mac/vulkansdk-macos-$VULKAN_VER.zip" -o "$VULKAN_ZIP"
    ditto -x -k "$VULKAN_ZIP" "$DXC_CACHE/unpacked"
    VULKAN_APP=$(find "$DXC_CACHE/unpacked" -maxdepth 2 -iname "vulkansdk-macos*.app" -type d | head -n 1 || true)
    [[ -n "$VULKAN_APP" ]] || die "failed to unpack LunarG Vulkan SDK installer"
    VULKAN_BIN=$(find "$VULKAN_APP/Contents/MacOS" -maxdepth 1 -type f -perm +111 | head -n 1 || true)
    [[ -n "$VULKAN_BIN" ]] || die "LunarG Vulkan SDK installer binary not found"
    "$VULKAN_BIN" --root "$DXC_CACHE/sdk" --accept-licenses --default-answer --confirm-command install
    [[ -f "$DXC_CACHE/sdk/macOS/include/dxc/dxcapi.h" && -f "$DXC_CACHE/sdk/macOS/lib/libdxcompiler.dylib" ]] \
        || die "DirectX Shader Compiler was not found in downloaded Vulkan SDK"
    mkdir -p "$ROOT/prebuilt/dxc/include" "$ROOT/prebuilt/dxc/lib"
    cp -R "$DXC_CACHE/sdk/macOS/include/dxc" "$ROOT/prebuilt/dxc/include/"
    cp -f "$DXC_CACHE/sdk/macOS/lib/libdxcompiler.dylib" "$ROOT/prebuilt/dxc/lib/libdxcompiler.dylib"
    codesign --force --sign - "$ROOT/prebuilt/dxc/lib/libdxcompiler.dylib" >/dev/null 2>&1 || true
    rm -rf "$DXC_CACHE"
    DXC_DIR="$ROOT/prebuilt/dxc"
fi
export DXC="$DXC_DIR"

step 2 "Verifying your copy of the game"
sha_of() { shasum -a 256 "$GAME/$1" | awk '{print $1}'; }
for pair in "$EXE_REL:$SHA_EXE" "$TBB_REL:$SHA_TBB"; do
    f="${pair%%:*}"; want="${pair##*:}"
    [[ -f "$GAME/$f" ]] || die "$f was not found in: $GAME"
    sha="$(sha_of "$f")"
    if [[ -n "$want" ]]; then
        [[ "$sha" == "$want" ]] || die "$f is not from the supported GOG release (SHA-256 $sha). Make sure the game is fully updated and not modified."
    else
        echo "warning: $f SHA-256 not pinned yet (got $sha); remap addresses in tools/ and src/render/ before translating" >&2
        [[ "${SKIP_EXE_CHECK:-0}" == "1" ]] || die "GOG binary hashes/addresses are not configured yet (pass SKIP_EXE_CHECK=1 only when testing remapping)"
    fi
done

step 3 "Preparing the translator"
[[ -x "$ROOT/.venv/bin/python" ]] || python3 -m venv "$ROOT/.venv"
"$ROOT/.venv/bin/python" -m pip install --quiet --disable-pip-version-check "capstone>=5.0.6" "lief>=0.16.6"

cd "$ROOT"
ln -sf "$GAME/$EXE_REL" orig.exe
ln -sf "$GAME/$TBB_REL" orig_tbb.dll
for w in AkCompressor AkConvolutionReverb AkDelay AkFlanger AkGuitarDistortion AkHarmonizer AkMatrixReverb AkMotion AkParametricEQ AkPeakLimiter AkPitchShifter AkReflect AkRoomVerb AkSilenceGenerator AkSineTone AkStereoDelay AkTremolo MasteringSuite; do
    f="$GAME/SHProto/Plugins/Wwise/ThirdParty/x64_vc170/Release/bin/$w.dll"
    [[ -f "$f" ]] && ln -sf "$f" "orig_wwise_$w.dll"
done

step 4 "Translating the game's code to C (about 3 minutes, 2.4 GB)"
make -s gen
make -s -j"$(sysctl -n hw.ncpu)" gen-dll

step 5 "Compiling (about 15 minutes on a 10-core Mac)"
make -s -j"$(sysctl -n hw.ncpu)" boot
mkdir -p "$HOME/Library/Application Support/sh2-recomp"
printf '%s\n' "$GAME" > "$HOME/Library/Application Support/sh2-recomp/game-dir.txt"

step 6 "Packaging the app"
make -s app
make -s pack-image

# Bundle pikandchute/fsr4-native-macos (libfsr4hook.dylib + runtime assets) into the app bundle
# so macOS 26+ uses native FSR 4 automatically, while macOS 15-25 falls back to stock MetalFX.
APP_OUT="$ROOT/build/SILENT HILL 2.app"
FSR4_CACHE="$ROOT/build/fsr4-cache"
if [[ "${SH2_BUNDLE_FSR4:-1}" == "1" ]]; then
    FSR4_HOOK_LOCAL="$HOME/Library/Application Support/fsr4-native-macos/dist/crossover/D3DMetal.framework/Versions/A/libfsr4hook.dylib"
    FSR4_ASSETS_LOCAL="$HOME/Library/Application Support/fsr4-native-macos/BottleRuntime"
    FSR4_ANR_LOCAL="$HOME/Library/Application Support/fsr4-native-macos/ANR"
    if [[ ( ! -f "$FSR4_HOOK_LOCAL" || ! -d "$FSR4_ASSETS_LOCAL" ) && -d "/Applications/FSR4Mac.app" ]]; then
        FSR4_HOOK_LOCAL="/Applications/FSR4Mac.app/Contents/Resources/CrossOver/libfsr4hook.dylib"
        FSR4_ASSETS_LOCAL="/Applications/FSR4Mac.app/Contents/Resources/NativeRuntime"
        [[ -d "$FSR4_ANR_LOCAL" || ! -d "/Applications/FSR4Mac.app/Contents/Resources/ANR" ]] || FSR4_ANR_LOCAL="/Applications/FSR4Mac.app/Contents/Resources/ANR"
    fi
    if [[ ! -f "$FSR4_HOOK_LOCAL" || ! -d "$FSR4_ASSETS_LOCAL" ]]; then
        mkdir -p "$FSR4_CACHE"
        FSR4_URL=$(curl -fsSL "https://api.github.com/repos/pikandchute/fsr4-native-macos/releases/latest" \
            | python3 -c 'import sys,json; a=json.load(sys.stdin).get("assets",[]); print(next((x["browser_download_url"] for x in a if x["name"].startswith("FSR4-Mac-") and x["name"].endswith(".zip")), ""))' 2>/dev/null || true)
        if [[ -n "$FSR4_URL" ]]; then
            curl -fsSL "$FSR4_URL" -o "$FSR4_CACHE/fsr4.zip" && ditto -x -k "$FSR4_CACHE/fsr4.zip" "$FSR4_CACHE/unpacked" || true
            FSR4_APP=$(find "$FSR4_CACHE/unpacked" -maxdepth 2 -name "FSR4Mac.app" -type d | head -n 1 || true)
            if [[ -n "$FSR4_APP" ]]; then
                FSR4_HOOK_LOCAL="$FSR4_APP/Contents/Resources/CrossOver/libfsr4hook.dylib"
                FSR4_ASSETS_LOCAL="$FSR4_APP/Contents/Resources/NativeRuntime"
                [[ -d "$FSR4_ANR_LOCAL" || ! -d "$FSR4_APP/Contents/Resources/ANR" ]] || FSR4_ANR_LOCAL="$FSR4_APP/Contents/Resources/ANR"
            fi
        fi
    fi
    [[ -d "$FSR4_ANR_LOCAL" || ! -d "/Applications/FSR4Mac.app/Contents/Resources/ANR" ]] || FSR4_ANR_LOCAL="/Applications/FSR4Mac.app/Contents/Resources/ANR"
    if [[ -f "$FSR4_HOOK_LOCAL" && -d "$FSR4_ASSETS_LOCAL" ]]; then
        mkdir -p "$APP_OUT/Contents/Frameworks" "$APP_OUT/Contents/Resources/FSR4/BottleRuntime"
        cp -f "$FSR4_HOOK_LOCAL" "$APP_OUT/Contents/Frameworks/libfsr4hook.dylib"
        codesign --force --sign - "$APP_OUT/Contents/Frameworks/libfsr4hook.dylib" >/dev/null 2>&1 || true
        cp -R "$FSR4_ASSETS_LOCAL/." "$APP_OUT/Contents/Resources/FSR4/BottleRuntime/"
        if [[ "${SH2_BUNDLE_ANR:-1}" == "1" && -d "$FSR4_ANR_LOCAL" ]]; then
            mkdir -p "$APP_OUT/Contents/Resources/FSR4/ANR" "$APP_OUT/Contents/Resources/FSR4/dist/crossover"
            cp -R "$FSR4_ANR_LOCAL/." "$APP_OUT/Contents/Resources/FSR4/ANR/"
            printf 'schema=fsr4.fg.settings.v1\nmode=%s\n' "${SH2_ANR_MODE:-anr}" \
                > "$APP_OUT/Contents/Resources/FSR4/dist/crossover/fg-settings.conf"
        fi
    fi
fi
rm -rf "$FSR4_CACHE"
if [[ "${SH2_SELF_CONTAINED:-1}" == "1" ]]; then
    mkdir -p "$APP_OUT/Contents/Resources/game"
    cp -Rc "$GAME/." "$APP_OUT/Contents/Resources/game/" 2>/dev/null \
        || cp -R "$GAME/." "$APP_OUT/Contents/Resources/game/"
    find "$APP_OUT/Contents/Resources/game" -type f -iname '*.exe' -delete
    rm -f "$HOME/Library/Application Support/sh2-recomp/game-dir.txt"
fi
codesign --force --deep --sign - "$APP_OUT" >/dev/null 2>&1 || true
if [[ "${SH2_NO_INSTALL:-0}" != "1" ]]; then
    DEST="/Applications/SILENT HILL 2.app"
    rm -rf "$DEST"
    cp -Rc "$ROOT/build/SILENT HILL 2.app" "$DEST" 2>/dev/null \
        || cp -R "$ROOT/build/SILENT HILL 2.app" "$DEST"
    echo "Installed: $DEST"
else
    echo "Built: $ROOT/build/SILENT HILL 2.app"
fi
if [[ "${SH2_SELF_CONTAINED:-1}" == "1" && "${SH2_KEEP_GAMES_DIR:-0}" != "1" && -d "$HOME/Games/SILENT HILL 2" ]]; then
    rm -rf "$HOME/Games/SILENT HILL 2"
    rmdir "$HOME/Games" 2>/dev/null || true
fi
