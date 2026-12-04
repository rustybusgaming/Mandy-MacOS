#!/bin/bash
# usage: tools/play.sh [--vulkan] [--dry-run] [--force] [--upscaler MODE] [--fps 30|60|unlocked] [--run-dir DIR]
#        [--import-saves DIR] [-- extra gta6rt options]
# Starts the game in a window with sound, the overlay and keyboard/controller input. Quit with Cmd+Q.
# Paths come from build/setup/config.sh (written by tools/setup.sh), or PLAY_CONFIG=FILE, and can be overridden with
# PLAY_EXE, PLAY_PACKAGE, PLAY_METAL_BIN (never rebuilt) and PLAY_RUN_DIR.
# Default: the native Metal path, with the guards every Metal test run uses:
#   - a memory footprint cap of 60% of the machine's memory (54% while a compiler or shader build runs);
#   - a GPU command buffer running over 2 s ends the run; the first GPU error ends the run;
#   - the machine's wired memory is checked 4 times a second and the run is ended at 40% of the memory (start refused
#     at 33%), or when wired plus compressed memory passes 62.5%: wired memory cannot be paged out, and running out of
#     it has hung this kind of Mac.
#   These fractions are the values used on a 24 GB Mac (14,848 / 13,312 / 9,728 / 8,192 / 15,360 MiB), scaled.
# --vulkan: the Vulkan path (build/macos/gta6rt from the README build; needs GTA6RT_VK_DRIVER = an x86_64 MoltenVK
#   dylib and LEONIDA_SHADERS = a translated corpus for Apple Vulkan drivers). It does not draw the world.
# --upscaler MODE (or PLAY_UPSCALER): temporal (MetalFX temporal, the default), spatial (MetalFX, no history: no
#   ghosting in motion), bilinear (a plain stretch: the least GPU time, the softest), fsr4 (the game's own FSR4 on
#   the GPU, 29 compute passes). In the game Fn+F3 steps through temporal, spatial and bilinear (not under fsr4).
#   Ray tracing is off on the Metal path: it reports no ray tracing to the game, and drops the few builds asked for.
# --fps 30|60|unlocked (or PLAY_FPS): the frame pacing. 30 is the game's own (it asks for 33,333 us frames); 60
#   paces at 16,667 us (LEONIDA_FRAME_INTERVAL_US); unlocked hands frame events out at once and presents without
#   waiting for the display (LEONIDA_PRESENT_UNCAP: the intro movie's frames then go out unevenly). Only where the
#   Mac keeps up: menus and loading screens; the world runs well below 30 today.
# --pop-in (or PLAY_POP_IN=1): a draw whose pipeline is still compiling is skipped instead of waited for
#   (GTA6RT_METAL_DRAW_WAIT=0): the world keeps moving and things appear once their pipeline is ready, instead of
#   freezing. Compute passes still wait. Experimental: skipping both broke world entry in 5 of 5 developer runs
#   (d3d12_metal/STATUS.md, round 16); skipping draws alone was not measured. Off by default.
# --compile-threads N (or PLAY_COMPILE_THREADS; 1..8): pipelines compiled at once while the game plays (default 3,
#   GTA6RT_METAL_COMPILE_THREADS). More finishes a new area's compute pipelines sooner while the world waits for
#   them, but each compile in flight is a Metal compiler process with its own memory. Not measured.
# --game-mode (or PLAY_GAME_MODE=1): the game runs from a copy of the binary inside run/play/VIa.app, whose
#   Info.plist marks it a game (LSApplicationCategoryType games, GCSupportsGameMode), so macOS gives it Game Mode
#   when its window is full screen (Fn+F11 or Ctrl+Cmd+F): the game gets the CPU and GPU first, and background tasks
#   and Bluetooth latency are cut. The copy is refreshed when the binary is rebuilt. Metal path only.
# --release-cache S (or PLAY_RELEASE_CACHE): S seconds into the world the pipeline cache is released from memory
#   (GTA6RT_METAL_ARCHIVE_RELEASE_S). Opened, it costs about its size in memory (1.6 GB of cache: about 2 GB),
#   which pushes a 24 GB Mac to the memory stop; by then the world's opening pipelines came from it. Recorded
#   pipelines first used later compile again (a pause). 60 is a fair start. Not measured.
# --quit-apps (or PLAY_QUIT_APPS=ask|yes): before the start, lists the apps from /Applications holding the most
#   memory (a browser's helpers counted with it) and quits them (asks first unless =yes; each app can still ask
#   to save). Their memory counts in the wired + compressed stop that ends most runs.
# --run-dir DIR: writable state (saves, settings, pipeline archive, logs); default run/play in this checkout.
# --import-saves DIR: import a save set first (host/tools/s3_import_saves.py) into the run dir.
# --force: start on a Mac with less than 24 GB of memory (untested; likely to end on the guards).
# PLAY_METAL_POOL=0: the title pool off (no world geometry, about 2 GiB less wired memory).
# MacBook Air mode (on by itself on a MacBook Air; PLAY_AIR=1 / PLAY_AIR=0 forces it on / off): the Series S console
#   profile (less game memory, lower render resolution), and a command-buffer limit scaled to the GPU's cores (an
#   Air's GPU takes longer for the same work than the 20-core M4 Pro the 2 s limit was set on).
# The game's own 30 s hang watchdog is kept quiet (pipelines compiling in the world stall its main loop longer than
#   that until a world tier exists); PLAY_TITLE_WATCHDOG=on keeps it armed.
# Every run: the Mac's thermal state (macOS's own: nominal, fair, serious, critical) every 10 s, changes in the log and,
#   from serious on, here: a hot Mac slows itself down. The drives the game and setup's files are on must be connected.
# Exit codes: 3 GPU error, 4 footprint cap, 5 command buffer over the limit, 6 the Mac's wired + compressed memory over
#   the limit (other apps' memory counts: the launcher names the largest), 137 stopped by a guard here.
here="$(cd "$(dirname "$0")" && pwd)"
port="$(cd "$here/.." && pwd)"

gpu=metal; dry=0; force=0; run_dir="${PLAY_RUN_DIR:-}"; import=""; pass=(); upscaler="${PLAY_UPSCALER:-}"; fps="${PLAY_FPS:-}"; pop_in="${PLAY_POP_IN:-0}"; compile_threads="${PLAY_COMPILE_THREADS:-}"; game_mode="${PLAY_GAME_MODE:-0}"; release_cache="${PLAY_RELEASE_CACHE:-}"; quit_apps="${PLAY_QUIT_APPS:-}"
while [ $# -gt 0 ]; do
    case "$1" in
        --vulkan) gpu=vulkan ;;
        --metal) gpu=metal ;;
        --dry-run) dry=1 ;;
        --force) force=1 ;;
        --run-dir) run_dir="$2"; shift ;;
        --import-saves) import="$2"; shift ;;
        --upscaler) upscaler="$2"; shift ;;
        --fps) fps="$2"; shift ;;
        --pop-in) pop_in=1 ;;
        --compile-threads) compile_threads="$2"; shift ;;
        --game-mode) game_mode=1 ;;
        --release-cache) release_cache="$2"; shift ;;
        --quit-apps) quit_apps=ask ;;
        -h|--help) sed -n '2,54p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        --) shift; pass+=("$@"); break ;;
        *) pass+=("$1") ;;
    esac
    shift
done

fail() { echo "play.sh: $1" >&2; exit "${2:-1}"; }
warn() { echo "play.sh: warning: $1" >&2; }
# shellcheck source=setup/drives.sh
. "$here/setup/drives.sh"

# setup --data puts build/ on another drive (build/ is then a link): unplugged, the config below cannot be read.
setup_check_drives "setup's build folder=$port/build" "the run folder=$run_dir" || exit 1
config="${PLAY_CONFIG:-$port/build/setup/config.sh}"
SETUP_PACKAGE=""; SETUP_EXE=""; SETUP_BIN=""; GTA6RT_SOURCE_ROOT_CFG=""; SPIRV_CFG=""; HISTORY_CFG=""
if [ -f "$config" ]; then
    while IFS='=' read -r k v; do
        case "$k" in ''|\#*) continue ;; esac
        v="$(eval "printf '%s' $v")"
        case "$k" in
            SETUP_PACKAGE) SETUP_PACKAGE="$v" ;;
            SETUP_EXE) SETUP_EXE="$v" ;;
            SETUP_BIN) SETUP_BIN="$v" ;;
            GTA6RT_SOURCE_ROOT) GTA6RT_SOURCE_ROOT_CFG="$v" ;;
            GTA6RT_METAL_SPIRV) SPIRV_CFG="$v" ;;
            LEONIDA_DSTORAGE_HISTORY) HISTORY_CFG="$v" ;;
        esac
    done <"$config"
fi
exe="${PLAY_EXE:-$SETUP_EXE}"
package="${PLAY_PACKAGE:-$SETUP_PACKAGE}"
setup_check_drives "the game package=$package" "the game executable=$exe" "the game binary=${PLAY_METAL_BIN:-$SETUP_BIN}" \
    "the translated shaders=$SPIRV_CFG" "the streaming history=$HISTORY_CFG" || exit 1
[ -n "$exe" ] && [ -n "$package" ] || fail "no game paths: run tools/setup.sh --package DIR --exe FILE first, or set PLAY_EXE and PLAY_PACKAGE"
[ -f "$exe" ] || fail "the executable $exe does not exist"
[ -d "$package" ] || fail "the package folder $package does not exist"
source_root="${GTA6RT_SOURCE_ROOT:-${GTA6RT_SOURCE_ROOT_CFG:-$port}}"
run_dir="${run_dir:-$port/run/play}"

if [ "$gpu" = metal ]; then
    bin="${PLAY_METAL_BIN:-${SETUP_BIN:-$port/build/metal-play-x86_64/bin/gta6rt}}"
    log="$run_dir/logs/play-metal.log"
else
    bin="${PLAY_VULKAN_BIN:-$port/build/macos/gta6rt}"
    log="$run_dir/logs/play-vulkan.log"
fi

# ---- preflight ----
[ "$(uname -s)" = Darwin ] || fail "this runs on macOS only"
[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || fail "this Mac does not have Apple silicon; only Apple silicon is supported (Metal mesh shaders, unified memory)"
/usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null || fail "Rosetta 2 is not installed (the game's code runs through it): softwareupdate --install-rosetta"
ram_bytes=$(sysctl -n hw.memsize)
ram_mib=$((ram_bytes / 1048576))
if [ "$ram_mib" -lt 24576 ]; then
    if [ "$force" = 1 ]; then
        warn "this Mac has $((ram_mib / 1024)) GB of memory. Only a 24 GB Mac has run this; the game uses 12-13.5 GB and about 6.7 GB of it wired. Expect the memory guards to end the run, or the machine to stall."
    else
        fail "this Mac has $((ram_mib / 1024)) GB of memory; 24 GB is the least that has been run (the game needs 12-13.5 GB, about 6.7 GB of it wired). --force starts anyway, untested."
    fi
fi
[ -x "$bin" ] || fail "no binary at $bin; build it: $( [ "$gpu" = metal ] && echo "d3d12_metal/tools/build_play.sh" || echo "see README.md, Build")"
minos=$(otool -l "$bin" 2>/dev/null | awk '/LC_BUILD_VERSION/ {b = 1} b && $1 == "minos" {print $2; exit}')
os=$(sw_vers -productVersion)
ver_lt() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$1" ] && [ "$1" != "$2" ]; }
if [ -n "$minos" ] && ver_lt "$os" "$minos"; then
    fail "this binary needs macOS $minos or later; this Mac runs $os"
fi
if [ "$gpu" = metal ]; then
    [ -f "$source_root/build/shaderc_msl/runs/main/manifest.tsv" ] || fail "no shader store at $source_root/build/shaderc_msl: run tools/setup.sh"
    # The Metal path creates every pipeline through the translator's index (portable/src/shader_library.h), which it
    # reads from LEONIDA_SHADERS. The host's own default is a developer folder setup never makes
    # (build/shaders_vk/apple/spirv), so without this every pipeline is refused, nothing is drawn and the window stays
    # black while the game runs behind it.
    shaders="${LEONIDA_SHADERS:-${SPIRV_CFG:-$source_root/build/shaders_vk/apple/spirv}}"
    [ -f "$shaders/index.json" ] || fail "no translated shaders at $shaders (no index.json): every pipeline would be refused and the window would stay black. Run tools/setup.sh (its corpus stage), or set LEONIDA_SHADERS to <work>/shaders/spirv"
    [ -f "$shaders/native_hashes.txt" ] || warn "no native_hashes.txt in $shaders: the game's native pipelines are refused and parts of the frame stay empty; tools/setup.sh --only corpus writes it"
    [ -d "$source_root/build/pc7/arch-world" ] || warn "no pipeline tier ($source_root/build/pc7/arch-world): the world stays dark while its pipelines compile, a minute or more"
else
    [ -n "${GTA6RT_VK_DRIVER:-}" ] || fail "--vulkan needs GTA6RT_VK_DRIVER (an x86_64 MoltenVK libMoltenVK.dylib)"
    [ -n "${LEONIDA_SHADERS:-}" ] || warn "LEONIDA_SHADERS is not set: every pipeline with a shader fails on the Vulkan path"
fi

# ---- MacBook Air mode ----
model=$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': ' '/Model Name/ {print $2; exit}')
gpu_cores=$(ioreg -rc AGXAccelerator 2>/dev/null | awk -F'= ' '/"gpu-core-count"/ {print $2 + 0; exit}')
air=0
case "$model" in *"MacBook Air"*) air=1 ;; esac
case "${PLAY_AIR:-}" in 0|1) air=$PLAY_AIR ;; esac
[ "$gpu" = metal ] || air=0
air_args=(); cb_default=2000; air_note=""
if [ "$air" = 1 ]; then
    case " ${pass[*]} " in
        *" --console-profile "*) ;;
        *) [ -z "${LEONIDA_CONSOLE_PROFILE:-}" ] && air_args=(--console-profile series-s) ;;
    esac
    if [ "${gpu_cores:-0}" -gt 0 ] 2>/dev/null; then
        cb_default=$((2000 * 20 / gpu_cores))
        [ "$cb_default" -lt 2000 ] && cb_default=2000
        [ "$cb_default" -gt 4000 ] && cb_default=4000
    else
        cb_default=3000
    fi
    air_note="MacBook Air mode (${model:-PLAY_AIR=1}, ${gpu_cores:-?} GPU cores): $([ ${#air_args[@]} -gt 0 ] && echo "Series S profile, ")command buffers up to $cb_default ms; PLAY_AIR=0 turns it off"
fi

set_env=()
setenv() { export "$1=$2"; set_env+=("$1"); }
setenv GTA6RT_SOURCE_ROOT "$source_root"
setenv GTA6RT_AUDIO "${GTA6RT_AUDIO:-on}"
setenv LEONIDA_SAVE_DIR "$run_dir/saves"
# Frame pacing (d3d12_vulkan/shims/xbox_present.cpp, both paths): the game asks for 30 frames a second.
case "${fps:-}" in
    ''|30) ;;
    60) setenv LEONIDA_FRAME_INTERVAL_US 16667 ;;
    unlocked|uncapped|max) setenv LEONIDA_PRESENT_UNCAP 1 ;;
    *) fail "--fps is 30, 60 or unlocked, not $fps" ;;
esac
[ -n "$SPIRV_CFG" ] && [ -z "${GTA6RT_METAL_SPIRV:-}" ] && setenv GTA6RT_METAL_SPIRV "$SPIRV_CFG"
[ "$gpu" = metal ] && [ -z "${LEONIDA_SHADERS:-}" ] && setenv LEONIDA_SHADERS "$shaders"
[ -n "$HISTORY_CFG" ] && [ -f "$HISTORY_CFG" ] && [ -z "${LEONIDA_DSTORAGE_HISTORY:-}" ] && setenv LEONIDA_DSTORAGE_HISTORY "$HISTORY_CFG"
# Game Mode: macOS gives it to the frontmost full-screen app its Info.plist marks a game. A program started from an
# app bundle's Contents/MacOS is that app, so the binary runs from a copy inside one (the copy keeps the Metal path's
# behaviour: the binary looks beside itself only for the Vulkan driver guard).
if [ "$game_mode" = 1 ] && [ "$gpu" = metal ]; then
    app="$run_dir/VIa.app"
    app_bin="$app/Contents/MacOS/VIa"
    if [ "$dry" = 1 ]; then
        echo "game mode: runs a copy of $bin as $app_bin (games category; Game Mode in full screen: Fn+F11)"
    else
        mkdir -p "$app/Contents/MacOS" || fail "cannot create $app"
        if [ ! -x "$app_bin" ] || ! cmp -s "$bin" "$app_bin"; then
            cp -f "$bin" "$app_bin.tmp" && chmod 755 "$app_bin.tmp" && mv -f "$app_bin.tmp" "$app_bin" ||
                fail "cannot copy the binary into $app"
        fi
        cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>VIa</string>
  <key>CFBundleDisplayName</key><string>VIa</string>
  <key>CFBundleIdentifier</key><string>org.via.play</string>
  <key>CFBundleExecutable</key><string>VIa</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.action-games</string>
  <key>GCSupportsGameMode</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
        bin="$app_bin"
    fi
fi
cmd=("$bin" --exe "$exe" --package "$package" --run-dir "$run_dir" --trace=0 --hud "${GTA6RT_HUD:-min}" --memory-report 30 "${pass[@]}")
[ ${#air_args[@]} -gt 0 ] && cmd+=("${air_args[@]}")
# The game's own hang watchdog ends the process (a write to address 0 at exe+0x2215c35) when its main loop has not
# ticked for 30 s. Until a world tier exists, the world's pipelines compile at their first use and hold that loop
# longer than that: the first runs into the world ended there. So the host keeps it kicked (--title-watchdog off); the
# guards below still end a GPU or memory failure, and Cmd+Q quits a game that really hangs.
watchdog="${PLAY_TITLE_WATCHDOG:-off}"
case "$watchdog" in on|off) ;; *) fail "PLAY_TITLE_WATCHDOG is on or off, not $watchdog" ;; esac
case " ${pass[*]} " in *" --title-watchdog "*) ;; *) cmd+=(--title-watchdog "$watchdog") ;; esac

scale() { echo $((ram_mib * $1 / 24576)); }
wired_mib() { vm_stat | awk '/wired down/ {gsub(/\./,"",$4); print int($4*16384/1048576)}'; }
machine_mib() { vm_stat | awk '/wired down/ {gsub(/\./,"",$4); w=$4} /occupied by compressor/ {gsub(/\./,"",$5); c=$5} END {print int((w+c)*16384/1048576)}'; }
wired_stop=$(scale 9728); wired_start=$(scale 8192); machine_stop=$(scale 15360)
compressed_mib() { echo $(( $(machine_mib) - $(wired_mib) )); }
# The apps holding the most memory by macOS's own count (compressed pages included), "MiB<TAB>name" per line, largest
# first; the helper processes of one app (a browser's) are summed under the name top shows for them.
top_apps() {
    top -l 1 -o mem -n 40 -stats mem,command 2>/dev/null | awk '
        f && NF >= 2 {
            v = $1; sub(/[+-]$/, "", v); u = substr(v, length(v)); n = substr(v, 1, length(v) - 1) + 0
            mib = u == "G" ? n * 1024 : u == "M" ? n : u == "K" ? n / 1024 : u == "B" ? 0 : n / 1048576
            $1 = ""; name = substr($0, 2)
            if (name ~ /^(kernel_task|WindowServer|gta6rt|top)$/) next
            sum[name] += mib
        }
        $1 == "MEM" && $2 == "COMMAND" {f = 1}
        END {for (k in sum) if (sum[k] >= 300) printf "%d\t%s\n", sum[k], k}' | sort -rn | head -6
}
list_apps() { top_apps | while IFS=$'\t' read -r mib name; do printf '    %s: %s GB\n' "$name" "$(awk -v m="$mib" 'BEGIN {printf "%.1f", m / 1024}')"; done; }
# The machine guard (wired + compressed, here and the backend's GTA6RT_METAL_MACHINE_GUARD_MB) counts the whole Mac,
# and as the game loads macOS squeezes other apps' memory into the compressor: on a MacBook Air with 2.0-3.9 GB
# compressed before the start, wired + compressed reached 15 GB in the story load or the world's first minutes.
# The user's apps (bundles under /Applications or ~/Applications) by resident memory, "MiB<TAB>name", largest first;
# a process inside another app's bundle (a browser's helpers) counts for the outermost app. Terminal apps and this
# game's own bundle are left out.
user_apps() {
    ps -axo rss=,comm= 2>/dev/null | awk '
        {
            rss = $1; $1 = ""; path = substr($0, 2)
            if (path !~ "^(/Applications/|/Users/[^/]+/Applications/)") next
            if (!match(path, /\/[^\/]+\.app\//)) next
            name = substr(path, RSTART + 1, RLENGTH - 6)
            if (name ~ /^(Terminal|iTerm|iTerm2|Ghostty|Warp|Alacritty|kitty|WezTerm|VIa)$/) next
            sum[name] += rss
        }
        END {for (n in sum) if (sum[n] >= 200 * 1024) printf "%d\t%s\n", sum[n] / 1024, n}' | sort -rn | head -8
}
# --quit-apps: quit those apps (System Events' polite quit, so an app can still ask to save), asking first unless yes.
quit_user_apps() {
    local list name mib answer
    list=$(user_apps)
    [ -n "$list" ] || { echo "  no other app holds 200 MB or more"; return 0; }
    echo "  apps holding memory the game needs:"
    while IFS=$'\t' read -r mib name; do echo "    $name: $mib MB"; done <<<"$list"
    if [ "$quit_apps" != yes ]; then
        [ -t 0 ] || { echo "  (not asked: no terminal to answer in; PLAY_QUIT_APPS=yes quits without asking)"; return 0; }
        printf '  quit them now? [y/N] '
        read -r answer
        case "$answer" in y|Y|yes|YES) ;; *) return 0 ;; esac
    fi
    while IFS=$'\t' read -r mib name; do
        osascript -e "tell application \"$name\" to quit" >/dev/null 2>&1 && echo "  quit $name" || echo "  $name did not quit"
    done <<<"$list"
    sleep 3
}
memory_note() {
    local c
    c=$(compressed_mib)
    [ "$c" -ge "$(scale 1536)" ] || return 0
    warn "other apps' memory: $c MiB is compressed before the game starts. The run is ended when wired + compressed memory passes $machine_stop MiB (it protects the Mac from a hang), and as the game loads macOS compresses more of the other apps' memory. Quit the largest first for a longer run:"
    list_apps >&2
}
heavy=$(ps -axo comm= | grep -E "prepare_shaders|ninja|clang|swift-frontend|metal-objdump|cc1plus|metal$" | grep -v grep | head -1)
cap=$(scale 14848); [ -n "$heavy" ] && cap=$(scale 13312)
if [ "$gpu" = metal ]; then
    setenv GTA6RT_GPU metal
    setenv GTA6RT_METAL_FOOTPRINT_CAP_MB "${GTA6RT_METAL_FOOTPRINT_CAP_MB:-$cap}"
    setenv GTA6RT_METAL_CB_ABORT_MS "${GTA6RT_METAL_CB_ABORT_MS:-$cb_default}"
    setenv GTA6RT_METAL_ARCHIVE_DIR "${GTA6RT_METAL_ARCHIVE_DIR:-$run_dir/metal-archive}"
    # The upscaler (d3d12_metal/upscale: GTA6RT_UPSCALER); Fn+F3 in the game steps through the host's three modes.
    case "${upscaler:-}" in
        '') ;;
        temporal|metalfx-temporal) setenv GTA6RT_UPSCALER metalfx-temporal ;;
        spatial|metalfx-spatial) setenv GTA6RT_UPSCALER metalfx-spatial ;;
        bilinear|off|none) setenv GTA6RT_UPSCALER bilinear ;;
        fsr4) setenv GTA6RT_UPSCALER fsr4 ;;
        *) fail "--upscaler is temporal, spatial, bilinear or fsr4, not $upscaler" ;;
    esac
    [ "$pop_in" = 1 ] && setenv GTA6RT_METAL_DRAW_WAIT 0
    case "${release_cache:-}" in
        '') ;;
        *[!0-9]*) fail "--release-cache takes seconds (a number), not $release_cache" ;;
        *) setenv GTA6RT_METAL_ARCHIVE_RELEASE_S "$release_cache" ;;
    esac
    case "${compile_threads:-}" in
        '') ;;
        [1-8]) setenv GTA6RT_METAL_COMPILE_THREADS "$compile_threads" ;;
        *) fail "--compile-threads is 1..8, not $compile_threads" ;;
    esac
    unset GTA6RT_METAL_GPU_ERRORS
    [ "${PLAY_METAL_POOL:-1}" = 0 ] && setenv GTA6RT_METAL_TITLE_POOL 0
fi

if [ "$dry" = 1 ]; then
    echo "path: $gpu; binary $bin (needs macOS ${minos:-?}, this Mac $os, $((ram_mib / 1024)) GB)"
    echo "config: $([ -f "$config" ] && echo "$config" || echo none)"
    echo "run dir: $run_dir; log: $log"
    echo "mac: ${model:-?}, ${gpu_cores:-?} GPU cores; ${air_note:-MacBook Air mode off}"
    [ -n "$import" ] && echo "saves: import $import into $run_dir/saves first"
    if [ "$gpu" = metal ]; then
        echo "guards: footprint cap $GTA6RT_METAL_FOOTPRINT_CAP_MB MiB (heavy job now: ${heavy:-none}); command buffer > $GTA6RT_METAL_CB_ABORT_MS ms ends the run;"
        echo "        first GPU error ends the run; wired now $(wired_mib) MiB: start refused at $wired_start, run ended at $wired_stop (4 Hz),"
        echo "        or at wired + compressed $machine_stop MiB (now $(machine_mib))"
        memory_note
    fi
    echo "environment set:"
    for v in "${set_env[@]}"; do printf '  %s=%q\n' "$v" "${!v}"; done
    [ "$gpu" = metal ] && echo "  unset GTA6RT_METAL_GPU_ERRORS"
    printf 'command:'; printf ' %q' "${cmd[@]}"; printf ' >%q 2>&1\n' "$log"
    exit 0
fi

waited=0
while ps -axo comm= | grep -qE 'gta6rt|/VIa\.app/Contents/MacOS/VIa$'; do
    [ "$waited" = 0 ] && echo "another copy of the game is running; waiting for it to finish..."
    waited=1
    sleep 3
done
mkdir -p "$run_dir/logs" "$run_dir/saves" || fail "cannot create $run_dir"
if [ -n "$import" ]; then
    python3 -I "$port/host/tools/s3_import_saves.py" "$import" --saves "$run_dir/saves" \
        --storage "$run_dir/overlay/.gta6rt-persistent" >"$run_dir/logs/import-saves.log" 2>&1 ||
        fail "the save import failed; see $run_dir/logs/import-saves.log"
fi

if [ "$gpu" = vulkan ]; then
    echo "starting (Vulkan); the window stays black for 15-40 s while it boots. Log: $log"
    exec "${cmd[@]}" >"$log" 2>&1
fi

w=$(wired_mib)
[ "$w" -ge "$wired_start" ] && fail "the machine already has $w MiB of wired memory (the run is ended at $wired_stop MiB); close other heavy apps first"
case "${quit_apps:-}" in ask|yes) quit_user_apps ;; ''|no|0) ;; *) fail "PLAY_QUIT_APPS is ask or yes, not $quit_apps" ;; esac
memory_note
mkdir -p "$GTA6RT_METAL_ARCHIVE_DIR"
echo "starting on Metal (footprint cap $GTA6RT_METAL_FOOTPRINT_CAP_MB MiB, wired stop $wired_stop MiB). Log: $log"
echo "  The window stays black for 15-40 s while it boots, then the menus."
echo "  In the world: about 2 frames/s; parts of the frame are missing until every pipeline is ready."
echo "  Keyboard: W/A/S/D move, I/J/K/L camera, Space/Return = A, Backspace = B, Escape = pause; GTA6RT_MOUSE=on for the mouse."
# (no case inside $( ): macOS's bash 3.2 cannot parse its patterns' closing parentheses there)
case "${fps:-30}" in
    60) fps_note="paced at 60 (the game asks for 30)" ;;
    30) fps_note="30, the game's own (--fps 60 or unlocked)" ;;
    *) fps_note="unlocked" ;;
esac
echo "  Frame rate: $fps_note; the world runs below that today."
echo "  Upscaler: ${GTA6RT_UPSCALER:-metalfx-temporal}$([ "${GTA6RT_UPSCALER:-}" = fsr4 ] || echo "; Fn+F3 in the game: temporal, spatial, bilinear"). Ray tracing: off on the Metal path."
[ -n "$air_note" ] && echo "  $air_note"

# The Mac's thermal state (NSProcessInfo: 0 nominal, 1 fair, 2 serious, 3 critical) from a five-line helper built once
# into the run dir with the system's clang; nothing is watched if it cannot be built.
thermal_bin="$run_dir/tools/thermal_state"
if [ ! -x "$thermal_bin" ]; then
    mkdir -p "$run_dir/tools"
    printf '%s\n' '#include <stdio.h>' '#import <Foundation/Foundation.h>' \
        'int main(void) { printf("%ld\n", (long)NSProcessInfo.processInfo.thermalState); return 0; }' |
        clang -x objective-c -framework Foundation -o "$thermal_bin" - 2>/dev/null || thermal_bin=""
fi
"${cmd[@]}" >"$log" 2>&1 &
pid=$!
trap 'kill -9 $pid 2>/dev/null' INT TERM HUP
(
    seen=0
    tick=0; thermal_last=0
    thermal_names=(nominal fair serious critical)
    while kill -0 $pid 2>/dev/null; do
        tick=$((tick + 1))
        if [ -n "$thermal_bin" ] && [ $((tick % 40)) = 1 ]; then
            t=$("$thermal_bin" 2>/dev/null)
            case "$t" in [0-3])
                if [ "$t" != "$thermal_last" ]; then
                    echo "[play] thermal state ${thermal_names[$t]} at $(date +%T)" >>"$log"
                    [ "$t" -ge 2 ] && [ "$t" -gt "$thermal_last" ] &&
                        echo "the Mac is running hot (thermal state ${thermal_names[$t]}): macOS slows it down until it cools, so frame rates drop"
                    thermal_last=$t
                fi
                ;;
            esac
        fi
        w=$(wired_mib)
        m=$(machine_mib)
        if [ "$w" -ge "$wired_stop" ] || [ "$m" -gt "$machine_stop" ]; then
            echo "[play] machine wired $w MiB (stop $wired_stop), wired + compressed $m MiB (stop $machine_stop) at $(date +%T): run ended" >>"$log"
            echo "stopped: the machine's wired memory reached $w MiB (wired + compressed $m MiB); this protects the Mac from a hang"
            kill -9 $pid 2>/dev/null
            echo "  Other apps' memory counts in that; the largest now (quit them for a longer run):"
            list_apps
            break
        fi
        size=$(stat -f %z "$log" 2>/dev/null || echo 0)
        if [ "$size" -gt "$seen" ]; then
            if tail -c +$((seen + 1)) "$log" | head -c $((size - seen)) |
                grep -qE "^\[metal\].*(command buffer [0-9]+ failed|FAULTED|kIOGPUCommandBufferCallbackError)"; then
                echo "[play] GPU error at $(date +%T): run ended" >>"$log"
                echo "stopped: the GPU reported an error (see $log)"
                kill -9 $pid 2>/dev/null
                break
            fi
            seen=$((size > 400 ? size - 400 : 0))
        fi
        sleep 0.25
    done
) &
guard=$!
wait $pid 2>/dev/null  # a guard's kill -9 would print "Killed: 9" here; the guard says why itself
rc=$?
kill $guard 2>/dev/null
wait $guard 2>/dev/null
# The pipelines this session used are recorded in the archive dir; built into the world tier (tools/setup.sh --only
# tier), the next session prebuilds them while it boots instead of compiling them in the world.
manifest="$GTA6RT_METAL_ARCHIVE_DIR/pcache-manifest.txt"
tier="$source_root/build/pc7/arch-world/pcache-tier.txt"
if [ -s "$manifest" ] && { [ ! -f "$tier" ] || [ "$manifest" -nt "$tier" ]; }; then
    echo "next session starts faster (no dark world or stutter while pipelines compile) after this, minutes when the"
    echo "pipelines were compiled in a session, longer for the ones a session met but did not finish:"
    echo "  tools/setup.sh --only tier$([ "$run_dir" != "$port/run/play" ] && printf ' (with PLAY_RUN_DIR=%q)' "$run_dir")"
fi
# DirectStorage reads past the end of a file (E_DSTORAGE_END_OF_FILE): that copy is shorter than the game expects, and
# what it holds (terrain, on a MacBook Air: ttdb_terrain_4_7.ttpf) is never streamed in.
short=$(grep -a 'ds-request.*hr=89240007' "$log" 2>/dev/null | sed -n 's/.*file=\([^ ]*\).*/\1/p' |
    sed -e 's/^G:\\\.\\//' -e 's/^G:\\//' -e 's/\\/\//g' | sort -u | head -5)
if [ -n "$short" ]; then
    echo "the game read past the end of these files: your copy of them is cut short, so what they hold never loads:"
    printf '%s\n' "$short" | sed 's/^/  /'
    echo "  check every file with: python3 tools/check_game_files.py   (then copy the ones it names again from the original)"
fi
case $rc in
    0) ;;
    3) echo "stopped: GPU error (the run ends at the first one). Log: $log" ;;
    4) echo "stopped: the game's memory footprint passed $GTA6RT_METAL_FOOTPRINT_CAP_MB MiB. Log: $log" ;;
    5) echo "stopped: a GPU command buffer ran over $GTA6RT_METAL_CB_ABORT_MS ms. Log: $log" ;;
    6)
        echo "stopped: the Mac's wired + compressed memory passed ${GTA6RT_METAL_MACHINE_GUARD_MB:-15360} MiB, the limit that protects it from a hang. Log: $log"
        echo "  Other apps' memory counts in that, and the game makes macOS compress it as it loads. The largest now"
        echo "  (quit them and start again for a longer run):"
        list_apps
        ;;
    137) ;;
    *) echo "the game ended with code $rc. Log: $log" ;;
esac
exit $rc
