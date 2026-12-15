#!/bin/bash
#
# Double-click in Finder or run in Terminal to build and install SILENT HILL 2.app
# into /Applications from your GOG copy (extracted folder or setup_*.exe).
#
# Usage:
#   ./MakeSH2App.command
#   ./MakeSH2App.command "/path/to/SILENT HILL 2"
#   ./MakeSH2App.command "/path/to/setup_silent_hill_2_*.exe"

set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

GAME_ARG="${1:-}"
EXE_REL="SHProto/Binaries/Win64/SHProto-Win64-Shipping.exe"

has_auto_game() {
    local c b
    for c in "$HOME/Games/Heroic/SILENT HILL 2" "$HOME/Games/SILENT HILL 2"; do
        [[ -f "$c/$EXE_REL" ]] && return 0
    done
    for b in "$HOME/Library/Application Support/CrossOver/Bottles/"*/drive_c \
             "$HOME/Library/Containers/com.isaacmarovitz.Whisky/Bottles/"*/drive_c; do
        for c in "$b/GOG Games/SILENT HILL 2" \
                 "$b/Program Files (x86)/GOG Galaxy/Games/SILENT HILL 2" \
                 "$b/Program Files/GOG Galaxy/Games/SILENT HILL 2"; do
            [[ -f "$c/$EXE_REL" ]] && return 0
        done
    done
    return 1
}

if [[ -z "$GAME_ARG" ]] && ! has_auto_game; then
    echo "==> Select your GOG SILENT HILL 2 folder or setup_silent_hill_2_*.exe..."
    PICK=$(osascript <<'OSA' 2>/dev/null || true
set choice to button returned of (display dialog "Choose how you want to provide your GOG copy of SILENT HILL 2 (1.0.10, build 79785):" buttons {"Cancel", "Extracted Folder", "GOG setup_*.exe"} default button "GOG setup_*.exe" with title "SILENT HILL 2 Builder")
if choice is "GOG setup_*.exe" then
    POSIX path of (choose file with prompt "Select setup_silent_hill_2_*.exe (GOG Windows installer):")
else if choice is "Extracted Folder" then
    POSIX path of (choose folder with prompt "Select your extracted SILENT HILL 2 folder:")
end if
OSA
)
    GAME_ARG="${PICK%/}"
    [[ -n "$GAME_ARG" ]] || { echo "Cancelled."; exit 1; }
fi

if [[ -n "$GAME_ARG" ]]; then
    exec "$ROOT/scripts/build.sh" "$GAME_ARG"
else
    exec "$ROOT/scripts/build.sh"
fi
