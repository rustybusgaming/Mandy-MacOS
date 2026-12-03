#!/bin/bash
# usage: tools/setup.sh --package DIR --exe FILE [options]
# Builds everything the native Metal route needs from your own copy of the game, in dependency order, and writes the
# config tools/play.sh reads (build/setup/config.sh). Resumable: a finished stage is recorded in build/setup/done/
# and skipped next time, and the tools behind the long stages resume where they stopped.
#   --package DIR   the game's Xbox Series package folder (read only; never copied)
#   --exe FILE      the game's executable (read only)
#   --data DIR      put the large outputs (about 32 GiB) on DIR: build/ moves to DIR/build and becomes a link
#   --lists DIR     recipe lists (tools/setup/export_lists.sh): the shaders each overlay rebuilds and the world
#                   pipeline list. Without them the overlays that need names and the pipeline tier are skipped.
#                   The overlays, tiers and the fmix32 rebuild are the ones d3d12_metal/tools/default_overlays.txt
#                   names (the list the game reads at start); the last stage checks that each one exists.
#   --tier-from DIR build the pipeline tier from a run's archive directory (its pcache-manifest.txt) instead
#   --jobs N|auto   compile jobs (default auto: up to the cores for the shader store, held under --max-ram by a
#                   governor; the other stages as many as --max-ram holds at 1.5 GiB a job; tools/setup/jobs.sh)
#   --max-ram GIB   memory setup's processes may use together (default a third of the Mac's, at least 4 GiB);
#                   SETUP_RAM_GOVERNOR=0 turns the governor off
#   --only A,B      run only these stages, even if done; --from A: A and every later stage
#   --redo          run the selected stages even if done
#   --dry-run       print each stage, its state, its measured time and disk cost here, and its commands
#   --sample N      every stage on N shaders (plus one from each list) into this checkout's build/, to prove the
#                   commands; refuses when build/ holds outputs it did not make (use a fresh clone)
#   --stages        list the stages
set -u
here="$(cd "$(dirname "$0")" && pwd)"
port="$(cd "$here/.." && pwd)"
state="$port/build/setup"
T="$port/shaders_vk/translator/tools"
S="$port/shaderc_msl/tools"
D="$port/d3d12_metal/tools"
# shellcheck source=setup/jobs.sh
. "$here/setup/jobs.sh"
# shellcheck source=setup/drives.sh
. "$here/setup/drives.sh"

STAGES="preflight binaries corpus bcpack store-pairs store-fit store-batch store-routes ov-mspeed ov-rectvs ov-mop ov-tmem ov-mcc ov-overrides ov-uintps ov-psni ov-csov ov-sstruct ov-a64 ov-ednk ov-edni catalog tier compute-tier rehash defaults-check config"

# stage|time measured or inferred on the M4 Pro 24 GB this was written on|disk|basis
COSTS='preflight|under 1 s|0|M
binaries|1-3 min (play binary 63 s at -j4 from clean, pipeline tools about 1 min)|0.5 GiB|M (clean clone, 2026-11-27)
corpus|about 3 h at 3 jobs (carve 8 s, unpack 16 s, disassembly 4.8 min and translation 81 min at 6 jobs, sub-parts 12 min)|22 GiB|M parts, I total at 3 jobs
bcpack|several minutes|60 KiB|I (generator header)
store-pairs|about 1 min|10 MiB|I
store-fit|a few minutes|20 MiB|I
store-batch|about 5 h at 3-4 jobs (70,500 job-seconds measured for the corpus)|5.4 GiB|M job-seconds, I wall time
store-routes|30-60 min (pipeline probes, meshlet split variants)|0.3 GiB|I
ov-mspeed|10 min at 2 jobs (5.1 + 4.9 min measured)|0.2 GiB|M
ov-rectvs|1-2 min|3 MiB|M disk, I time
ov-mop|under 1 min|6 MiB|M disk, I time
ov-tmem|2-5 min|1.4 MiB|M disk, I time
ov-mcc|10-20 min at 2 jobs|0.25 GiB|M disk, I time
ov-overrides|5-10 min|23 MiB|M disk, I time
ov-uintps|18 min at 2 jobs (2,159 job-seconds)|0.25 GiB|M
ov-psni|about 35 min at 2 jobs (3,913 job-seconds)|1.0 GiB|M job-seconds, I wall time
ov-csov|about 1.5 h at 3 jobs (15,660 job-seconds)|0.55 GiB|M job-seconds, I wall time
ov-sstruct|10-20 min (19 mesh shaders through the translator fork, two flag sets)|0.1 GiB|M disk, I time
ov-a64|1-2 min|1 MiB|I
ov-ednk|5-10 min at 2 jobs|60 MiB|M disk, I time
ov-edni|1-3 min at 3 jobs (163 job-seconds)|50 MiB|M
catalog|seconds|70 MiB|M
tier|1.5-3 h cold at 3 jobs (2,121 world pipelines took 70 min)|3.1 GiB|M part, I total
compute-tier|45 min-1.5 h at 8 jobs (every library compute kernel, about 2,700, about 6 s each cold)|about 1 GiB|I
rehash|about 1 h 40 min at 3 jobs (libraries 49 min + pipelines 52 min, estimated from a measured sample)|3-5 GiB|M sample, I total
defaults-check|under 1 s|0|M
config|under 1 s|0|M'

# For the progress lines and the plan: stage|seconds|the job count those seconds are for (0: they do not scale)|the
# job count this run gives the stage. From COSTS above (middle of each range); rough, and from an M4 Pro.
ESTIMATES='preflight|1|0|-
binaries|120|0|-
corpus|10800|3|cjobs
bcpack|300|0|-
store-pairs|60|0|-
store-fit|180|3|sjobs
store-batch|70500|1|jobs
store-routes|2700|2|side
ov-mspeed|600|2|side
ov-rectvs|90|0|-
ov-mop|60|0|-
ov-tmem|210|0|-
ov-mcc|900|2|side
ov-overrides|450|2|side
ov-uintps|2159|1|side
ov-psni|3913|1|side
ov-csov|15660|1|sjobs
ov-sstruct|900|0|-
ov-a64|90|0|-
ov-ednk|450|2|side
ov-edni|163|1|sjobs
catalog|10|0|-
tier|8100|3|pjobs
compute-tier|16000|1|pjobs
rehash|6000|3|sjobs
defaults-check|1|0|-
config|1|0|-'

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-64}"; }

package=""; exe=""; data=""; lists=""; tier_from=""; jobs=auto; only=""; from=""; redo=0; dry=0; sample=0
while [ $# -gt 0 ]; do
    case "$1" in
        --package) package="$2"; shift ;;
        --exe) exe="$2"; shift ;;
        --data) data="$2"; shift ;;
        --lists) lists="$2"; shift ;;
        --tier-from) tier_from="$2"; shift ;;
        --jobs) jobs="$2"; shift ;;
        --max-ram) export SETUP_MAX_RAM_GIB="$2"; shift ;;
        --only) only="$2"; shift ;;
        --from) from="$2"; shift ;;
        --redo) redo=1 ;;
        --dry-run) dry=1 ;;
        --sample) sample="$2"; shift ;;
        --stages) echo "$STAGES" | tr ' ' '\n'; exit 0 ;;
        -h|--help) usage 0 ;;
        *) echo "setup.sh: unknown option $1" >&2; usage ;;
    esac
    shift
done
case "${SETUP_MAX_RAM_GIB:-4}" in ''|*[!0-9]*|0) echo "setup.sh: --max-ram takes whole GiB, 1 or more" >&2; exit 64 ;; esac
budget_gib=$(setup_ram_budget_gib)
if [ "$jobs" = auto ]; then
    jobs=$(setup_auto_jobs)
    setup_auto_jobs >/dev/null  # again in this shell, for SETUP_AUTO_WHY
    sjobs=$(setup_static_jobs "$jobs")
    jobs_how="auto: $SETUP_AUTO_WHY; $sjobs for the other stages at ${SETUP_JOB_GIB:-1.5} GiB a job in $budget_gib GiB"
else
    case "$jobs" in ''|*[!0-9]*) echo "setup.sh: --jobs takes a number or auto" >&2; exit 64 ;; esac
    [ "$jobs" -ge 1 ] && [ "$jobs" -le 64 ] || { echo "setup.sh: --jobs must be 1-64 or auto" >&2; exit 64; }
    sjobs=$jobs
    jobs_how="--jobs $jobs"
fi
# jobs: the shader store (batch.py follows the governor). sjobs: the stages the governor cannot steer that hold the most
# memory. Per tool, from every core: the stages that ran 2 jobs (mesh compiles and probes) up to 6, pipeline prebuilds
# (prepare_shaders, Metal's compile service) up to 8.
# The translator (corpus) splits its work into one fixed shard a job: every core, but at most 6 under 32 GiB, the count
# measured on a 24 GB Mac (the RAM governor does not reach it). An explicit --jobs is taken as given.
cjobs=$sjobs
if [ "${jobs_how#auto}" != "$jobs_how" ]; then
    cjobs=$jobs
    [ "$(setup_mem_gib)" -lt 32 ] && [ "$cjobs" -gt 6 ] && cjobs=6
fi
pcores=$(setup_pcores)
side=$jobs; [ "$side" -gt 6 ] && side=6
pjobs=$jobs; [ "$pjobs" -gt 8 ] && pjobs=8
bjobs=$sjobs
abspath() { (cd "$(dirname "$1")" 2>/dev/null && echo "$(pwd)/$(basename "$1")") || echo "$1"; }
[ -n "$package" ] && package="$(abspath "$package")"
[ -n "$exe" ] && exe="$(abspath "$exe")"
[ -n "$lists" ] && lists="$(abspath "$lists")"
[ -n "$tier_from" ] && tier_from="$(abspath "$tier_from")"
if [ -f "$state/config.sh" ] && { [ -z "$package" ] || [ -z "$exe" ]; }; then
    [ -z "$package" ] && package="$(sed -n 's/^SETUP_PACKAGE=//p' "$state/config.sh" | tr -d "'")"
    [ -z "$exe" ] && exe="$(sed -n 's/^SETUP_EXE=//p' "$state/config.sh" | tr -d "'")"
fi
if [ -z "$data" ]; then
    [ -f "$state/data" ] && data="$(cat "$state/data")" || data="$port/build"
fi
# Before anything is written: every drive the paths name must be connected (tools/setup/drives.sh). Writing to
# /Volumes/NAME with the drive unplugged would make a folder of that name on this Mac's own disk.
setup_check_drives "setup's build folder=$port/build" "the game package=$package" "the game executable=$exe" \
    "setup's data folder=$data" "the --lists folder=$lists" "the --tier-from folder=$tier_from" || exit 1
[ "$dry" = 1 ] || mkdir -p "$data" 2>/dev/null
data="$(cd "$data" 2>/dev/null && pwd || echo "$data")"

corpus="$data/corpus"
work="$corpus/work"
spirv="$work/shaders/spirv"
store="$port/build/shaderc_msl"
bin="$port/build/metal-play-x86_64/bin/gta6rt"
prep="$port/build/setup-cache-x86_64/prepare_shaders"
OVERLAYS="mspeed-x86_64 expo-x86_64 gpass-x86_64 tmem-x86_64 mcc-x86_64 d3d12_metal-msl-overrides uintps-x86_64"
LINKED="shaderc_msl $OVERLAYS wired2-x86_64 sstruct-x86_64 speckle-x86_64 stencil-x86_64 edni-x86_64 rehash-fmix32 pc7 setup-tgpack"
defaults="$port/d3d12_metal/tools/default_overlays.txt"

find_py() {
    for c in python3.14 python3.13 python3.12 python3; do
        for d in /opt/homebrew/bin /usr/local/bin ""; do
            p="$d/$c"; [ -z "$d" ] && p="$(command -v "$c" 2>/dev/null)"
            [ -n "$p" ] && [ -x "$p" ] && "$p" -c 'import sys; sys.exit(sys.version_info < (3, 12))' 2>/dev/null && { echo "$p"; return; }
        done
    done
}
py="${PYTHON:-$(find_py)}"
llvm_mc="${LLVM_MC:-}"
[ -z "$llvm_mc" ] && for c in /opt/homebrew/opt/llvm/bin/llvm-mc /usr/local/opt/llvm/bin/llvm-mc "$(command -v llvm-mc 2>/dev/null)"; do
    [ -n "$c" ] && [ -x "$c" ] && { llvm_mc="$c"; break; }
done
spirv_cross="${SHADERC_SPIRV_CROSS:-$(command -v spirv-cross 2>/dev/null || echo /opt/homebrew/bin/spirv-cross)}"
spirv_bin="$(dirname "$spirv_cross")"
export LLVM_MC="$llvm_mc" SHADERC_SPIRV_CROSS="$spirv_cross"
export SHADERC_SPIRV_AS="${SHADERC_SPIRV_AS:-$spirv_bin/spirv-as}" SHADERC_SPIRV_DIS="${SHADERC_SPIRV_DIS:-$spirv_bin/spirv-dis}"
export SHADERC_SPIRV_VAL="${SHADERC_SPIRV_VAL:-$spirv_bin/spirv-val}"
export GTA6RT_METAL_SPIRV="$spirv" GTA6RT_SHADER_WORK="$work/shaders" GTA6RT_TRANSLATOR_TOOLS="$T" GTA6RT_MAKE_GAME_PYTHON="$py"
nicelvl="${SETUP_NICE:-10}"

say() { echo "$@"; }
die() { echo "setup.sh: $*" >&2; exit 1; }
q() { printf '%q ' "$@"; }
run() {
    if [ "$dry" = 1 ]; then echo "    $(q "$@")"; return 0; fi
    echo "  + $(q "$@")" >>"$state/setup.log"
    nice -n "$nicelvl" "$@" || die "failed ($?): $(q "$@")"
}
note() { [ "$dry" = 1 ] && echo "    # $*" || echo "  $*"; }
list() { [ -n "$lists" ] && [ -s "$lists/$1" ] && echo "$lists/$1"; }
cost() { echo "$COSTS" | awk -F'|' -v s="$1" '$1 == s {print "time " $2 "; disk " $3 " (" $4 ")"}'; }
# Seconds stage $1 should take with this run's job counts (ESTIMATES).
stage_estimate() {
    echo "$ESTIMATES" | awk -F'|' -v s="$1" -v j="$jobs" -v sj="$sjobs" -v cj="$cjobs" -v sd="$side" -v pj="$pjobs" \
        -v pc="${pcores:-0}" '
        $1 == s {
            n = $4 == "jobs" ? j : $4 == "sjobs" ? sj : $4 == "cjobs" ? cj : $4 == "side" ? sd : $4 == "pjobs" ? pj : 1
            # jobs past the performance cores run on efficiency cores: counted at half speed
            if (pc > 0 && n > pc) n = pc + (n - pc) / 2
            if (n < 1) n = 1
            printf "%d\n", ($3 > 0 ? $2 * $3 / n : $2); found = 1
        }
        END { if (!found) print 0 }'
}
fmt_dur() {
    local s="$1"
    if [ "$s" -ge 3600 ]; then printf '%dh %02dmin' $((s / 3600)) $((s % 3600 / 60))
    elif [ "$s" -ge 60 ]; then printf '%d min' $(((s + 30) / 60))
    else printf '%d s' "$s"; fi
}
clock_in() { date -v+"$1"S '+%H:%M' 2>/dev/null || date -d "+$1 seconds" '+%H:%M'; }
# A macOS notification (SETUP_NOTIFY=0: none).
notify() {
    [ "${SETUP_NOTIFY:-1}" = 0 ] && return 0
    command -v osascript >/dev/null 2>&1 || return 0
    osascript -e "display notification \"$2\" with title \"$1\" sound name \"Glass\"" >/dev/null 2>&1 || true
}
# The nearest existing directory at or above $1 (a dry run on a fresh clone has no build/ yet).
existing_dir() { local d="$1"; while [ ! -d "$d" ] && [ "$d" != / ] && [ -n "$d" ]; do d="$(dirname "$d")"; done; echo "${d:-/}"; }
free_gib() { df -k "$(existing_dir "$1")" | awk 'NR == 2 {print int($4 / 1048576)}'; }

link_out() { :; }

place_build() {
    [ "$data" = "$port/build" ] && return 0
    local real="$data/build"
    if [ -L "$port/build" ]; then
        [ "$(readlink "$port/build")" = "$real" ] || die "$port/build links to $(readlink "$port/build"), not $real"
        return 0
    fi
    mkdir -p "$data"
    if [ -d "$port/build" ]; then
        [ -e "$real" ] && die "both $port/build and $real exist; move one away"
        say "  moving $port/build to $real (build/ becomes a link; relative paths inside it stay valid)"
        mv "$port/build" "$real" || die "could not move $port/build to $real"
    else
        mkdir -p "$real"
    fi
    ln -s "$real" "$port/build" || die "could not link $port/build to $real"
}

sample_names() { echo "$state/sample.names"; }
sample_guard() {
    [ "$sample" -gt 0 ] || return 0
    [ "$dry" = 1 ] && return 0
    [ -f "$state/sample.mode" ] && return 0
    for n in $LINKED corpus; do
        [ -e "$port/build/$n" ] && die "--sample writes into $port/build and $port/build/$n already exists; use a fresh clone"
    done
    [ "$data" != "$port/build" ] && [ -n "$(ls -A "$data" 2>/dev/null)" ] && die "--sample needs an empty --data directory"
    return 0
}

need_game() {
    [ -n "$package" ] && [ -d "$package" ] || die "--package DIR (the game's package folder) is needed for this stage"
    [ -n "$exe" ] && [ -f "$exe" ] || die "--exe FILE (the game's executable) is needed for this stage"
}

# ---- stages ----

st_preflight() {
    local bad=0
    chk() { if eval "$2" >/dev/null 2>&1; then say "  ok    $1"; else say "  MISSING $1${3:+: $3}"; bad=1; fi; }
    chk "macOS on Apple silicon" '[ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]'
    chk "Rosetta 2" '/usr/bin/arch -x86_64 /usr/bin/true' "softwareupdate --install-rosetta"
    chk "Xcode with the Metal toolchain (xcrun metal, metallib)" 'xcrun -f metal && xcrun -f metallib' "install Xcode, then: xcodebuild -downloadComponent MetalToolchain"
    chk "cmake 3.24+ and ninja" 'command -v cmake && command -v ninja' "brew install cmake ninja"
    chk "Rust with the x86_64-apple-darwin target" '{ command -v cargo || [ -x "$HOME/.cargo/bin/cargo" ]; } && { rustup target list --installed 2>/dev/null || "$HOME/.cargo/bin/rustup" target list --installed; } | grep -q x86_64-apple-darwin' "rustup target add x86_64-apple-darwin"
    chk "Python 3.12+ ($py; the shader translator needs 3.12)" '[ -n "$py" ]' "brew install python"
    chk "llvm-mc ($llvm_mc)" '[ -x "$llvm_mc" ]' "brew install llvm"
    chk "spirv-cross ($spirv_cross)" '[ -x "$spirv_cross" ]' "brew install spirv-cross"
    chk "spirv-as, spirv-dis, spirv-val" '[ -x "$SHADERC_SPIRV_AS" ] && [ -x "$SHADERC_SPIRV_DIS" ] && [ -x "$SHADERC_SPIRV_VAL" ]' "brew install spirv-tools"
    chk "the game package ($package)" '[ -n "$package" ] && [ -f "$package/shaders.rpf" ]'
    chk "the game executable ($exe)" '[ -n "$exe" ] && [ -f "$exe" ]'
    chk "shaderc_msl/tools/soft_f64.metal (needed by the store build; gitignored in older checkouts)" '[ -f "$S/soft_f64.metal" ]'
    # A copy cut short (a drive unplugged or a copy stopped midway): .ttpf pools whose length differs from their own
    # chunk table. Not fatal: setup goes on (bcpack skips such a pool), but the game cannot stream what they hold.
    if [ -n "$package" ] && [ -d "$package" ] && [ -n "$py" ]; then
        local cg line
        if cg=$("$py" -I "$here/check_game_files.py" "$package" 2>&1); then
            say "  ok    the game's .ttpf pools are whole"
        else
            say "  WARNING game files cut short; copy them again from the original (tools/check_game_files.py):"
            while IFS= read -r line; do
                case "$line" in "  "*) say "      ${line#  }" ;; esac
            done <<<"$cg"
        fi
    fi
    local fg; fg=$(free_gib "$data")
    say "  free on $(df -k "$(existing_dir "$data")" | awk 'NR == 2 {print $NF}'): ${fg:-?} GiB (setup writes about 32 GiB; keep some free besides)"
    [ "${fg:-0}" -lt 40 ] && { say "  MISSING disk: under 40 GiB free"; bad=1; }
    if [ -n "$lists" ]; then
        say "  lists: $lists ($(ls "$lists"/*.names 2>/dev/null | wc -l | tr -d ' ') name lists$([ -f "$lists/world-tier.txt" ] && echo ', world tier list'))"
    else
        say "  lists: none (overlays that need names and the pipeline tier will be skipped; README.md, Setup)"
    fi
    [ "$dry" = 1 ] && return 0
    [ "$bad" = 0 ] || die "preflight failed (above)"
}

st_binaries() {
    run env BUILD_PLAY_JOBS="$bjobs" "$D/build_play.sh"
    run cmake -S "$port/d3d12_metal/cache" -B "$port/build/setup-cache-x86_64" -G Ninja -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo
    run ninja -C "$port/build/setup-cache-x86_64" -j "$bjobs" prepare_shaders
    run cmake -S "$port/shaderc_msl" -B "$port/build/setup-shaderc_msl-arm64" -G Ninja -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo -DGTA6RT_SHADERC_MSL_TESTS=OFF
    run ninja -C "$port/build/setup-shaderc_msl-arm64" shaderc_msl_probe shaderc_msl_mesh_run
    link_out shaderc_msl
    run mkdir -p "$store/bin2"
    run cp -p "$port/build/setup-shaderc_msl-arm64/shaderc_msl_probe" "$store/bin2/msl_probe"
    run cp -p "$port/build/setup-shaderc_msl-arm64/shaderc_msl_mesh_run" "$store/bin2/mesh_run"
}

pick_sample() {
    local f; f="$(sample_names)"
    [ "$dry" = 1 ] && { note "sample: up to $sample names from the carve index plus one main-part name from each list -> $f"; return 0; }
    "$py" -I - "$work/shaders/dxbc/index.json" "$sample" "$f" ${lists:+"$lists"} <<'EOF'
import json, os, re, sys
idx, n, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
lists = sys.argv[4] if len(sys.argv) > 4 else ""
carved = {e["file"][:-len(".dxbc")]: e["stage"] for e in json.load(open(idx))}
want = []
if lists:
    for f in sorted(os.listdir(lists)):
        p = os.path.join(lists, f)
        if f.endswith(".names"):
            for l in open(p):
                l = l.strip()
                if l in carved:
                    want.append(l)
                    break
    tier = os.path.join(lists, "world-tier.txt")
    if os.path.exists(tier):
        for l in open(tier):
            names = re.findall(r"\b(?:vs|ps|ms|cs)=([^@\s]+)@", l)
            if names and all(x in carved for x in names) and len(names) >= 2:
                want += names
                break
want = list(dict.fromkeys(want))
by = {}
for k, st in sorted(carved.items()):
    by.setdefault(st, []).append(k)
extra, i = [], 0
while len(extra) < max(n, 4) and i < max(len(v) for v in by.values()):
    for st in ("vs", "ps", "ms", "cs"):
        if i < len(by.get(st, [])) and by[st][i] not in want and len(extra) < max(n, 4):
            extra.append(by[st][i])
    i += 1
want += extra
open(out, "w").write("\n".join(want) + "\n")
print("sample: %d shaders -> %s" % (len(want), out))
EOF
}

st_corpus() {
    need_game
    link_out corpus
    run mkdir -p "$corpus/game" "$corpus/out" "$work"
    if [ "$dry" = 1 ]; then
        note "links every file of $package and the executable (as game_scarlett_master.exe) into $corpus/game"
    else
        (cd "$package" && find . -type d) | while read -r d; do mkdir -p "$corpus/game/$d"; done
        (cd "$package" && find . -type f) | while read -r f; do [ -e "$corpus/game/$f" ] || ln -s "$package/$f" "$corpus/game/$f"; done
        [ -e "$corpus/game/game_scarlett_master.exe" ] || ln -s "$exe" "$corpus/game/game_scarlett_master.exe"
    fi
    if [ "$sample" -gt 0 ]; then
        local dx="$work/shaders/dxbc"
        run mkdir -p "$dx"
        [ -f "$dx/index.json" ] || run "$py" -I "$T/shader_carve.py" "$corpus/game/shaders.rpf" "$dx"
        pick_sample
        if [ "$dry" = 0 ]; then
            "$py" -I -c 'import json,sys; n=set(l.strip() for l in open(sys.argv[2])); json.dump([e for e in json.load(open(sys.argv[1])) if e["file"][:-5] in n], open(sys.argv[3],"w"))' \
                "$dx/index.json" "$(sample_names)" "$state/sample-carve.json"
        fi
        run "$py" -I "$T/fssm_unpack.py" "$dx" --carve-index "$state/sample-carve.json"
        run "$py" -I "$T/shader_disasm.py" "$dx/fssm" --unpack-index "$dx/fssm_index.json" --out "$dx/disasm" --mcpu gfx1013 --jobs "$cjobs"
        run "$py" -I "$port/shaders_vk/tools/build_corpus.py" --work "$work" --out "$spirv" --parts main --names "$(sample_names)" --no-apple --jobs "$cjobs"
        if [ "$dry" = 0 ]; then
            "$py" -I -c 'import json,sys; i=json.load(open(sys.argv[1])); n=[l.strip() for l in open(sys.argv[2]) if l.strip() in i]; open(sys.argv[2],"w").write("\n".join(n)+"\n"); print("sample: %d shaders translated" % len(n))' \
                "$spirv/index.json" "$(sample_names)"
            local part
            for part in library exe fspx bvh; do
                [ -f "$spirv/$part/index.json" ] || { mkdir -p "$spirv/$part"; echo '{}' >"$spirv/$part/index.json"; }
            done
            note "sample: the sub-corpora (library, exe, fspx, bvh) are empty; the full stage translates them with make_game.py"
        fi
        return
    fi
    # make_game.py recognises the game by a version manifest (names and sizes of the package's files), which the
    # repository does not carry (game data): written from your package, gitignored (tools/setup/version_manifest.py).
    run "$py" -I "$here/setup/version_manifest.py" "$package" "$exe" "$port/shaders_vk/translator/game"
    run env LLVM_MC="$llvm_mc" "$py" -I "$port/shaders_vk/translator/make_game.py" --game "$corpus/game" --out "$corpus/out" \
        --work "$work" --stages check,shaders --jobs "$cjobs" --no-tui
}

st_bcpack() {
    need_game
    local tree="$state/bcpack-tree"
    note "the generator reads ../runtime/src/bcpack{,_stream}.h beside its tools folder; a copy with port/portable's headers"
    run rm -rf "$tree"
    run mkdir -p "$tree/runtime/src" "$data/bcpack"
    run cp -R "$T" "$tree/tools"
    run cp "$port/portable/src/bcpack.h" "$port/portable/src/bcpack_stream.h" "$tree/runtime/src/"
    # The game runs without this profile (a few BCPack-compressed textures then fail to load), so a failure here is a
    # warning: the stage is not marked done and runs again next time.
    if [ "$dry" = 1 ]; then
        run "$py" -I -B "$tree/tools/build_dstorage_history.py" "$package" --out "$data/bcpack/history.bcph" --if-needed
        return 0
    fi
    echo "  + $(q "$py" -I -B "$tree/tools/build_dstorage_history.py" "$package" --out "$data/bcpack/history.bcph" --if-needed)" >>"$state/setup.log"
    if ! nice -n "$nicelvl" "$py" -I -B "$tree/tools/build_dstorage_history.py" "$package" --out "$data/bcpack/history.bcph" \
            --if-needed; then
        skip "the DirectStorage texture profile could not be built (above); the game runs without it, with a few BCPack textures missing. Setup tries again next time"
    fi
}

st_store_pairs() {
    link_out shaderc_msl
    run "$py" -I "$S/pipelines.py" --rpf "$corpus/game/shaders.rpf" --dxbc-dir "$work/shaders/dxbc" --out "$store/pipelines"
    if [ "$sample" -gt 0 ]; then
        note "sample: pairs.json keeps only pipelines whose shaders are all in the sample"
        [ "$dry" = 1 ] || "$py" -I - "$store/pipelines/pairs.json" "$(sample_names)" <<'EOF'
import json, sys
p, names = sys.argv[1:]
keep = set(l.strip() for l in open(names))
d = json.load(open(p))
ok = lambda e: all(e[k] in keep for k in ("ps", "vs", "ms", "cs") if e.get(k))
d["graphics"] = [e for e in d["graphics"] if ok(e)]
d["compute"] = [e for e in d["compute"] if ok(e)]
json.dump(d, open(p, "w"))
print("sample pairs: %d graphics, %d compute" % (len(d["graphics"]), len(d["compute"])))
EOF
    fi
}

st_store_fit() {
    run "$py" -I "$S/mesh_fit.py" --spirv-dir "$spirv" --pairs "$store/pipelines/pairs.json" --out "$store/mesh" --jobs "$sjobs"
}

extra_dirs() {
    local out="" d
    for d in library exe fspx bvh; do [ -f "$spirv/$d/index.json" ] && out="$out${out:+,}$d"; done
    [ "$dry" = 1 ] && [ "$sample" = 0 ] && out="library,exe,fspx,bvh"
    echo "$out"
}

# The RAM governor (tools/setup/jobs.sh) for the stage that runs longest: batch.py re-reads the jobs file after every
# shader. Stopped when the stage ends or setup exits.
governor_pid=""
start_governor() {
    [ "$dry" = 1 ] && { note "RAM governor: $state/jobs-now, up to $jobs jobs while setup's processes use under $budget_gib GiB (SETUP_RAM_GOVERNOR=0: off)"; return 0; }
    if [ "${SETUP_RAM_GOVERNOR:-1}" = 0 ]; then
        echo "$sjobs" >"$state/jobs-now"
        return 0
    fi
    echo "$sjobs" >"$state/jobs-now"
    setup_ram_governor "$state/jobs-now" "$jobs" "$$" "$((budget_gib * 1024))" "$state/setup.log" &
    governor_pid=$!
    disown 2>/dev/null || true  # out of the job table: stopping it at exit prints no "Terminated: 15" line
}
stop_governor() {
    [ -n "$governor_pid" ] && kill "$governor_pid" 2>/dev/null
    governor_pid=""
}
# At exit: stop the governor; after a real run, a notification that setup finished or where it stopped.
setup_running=0; current_stage=""; setup_t0=$(date +%s)
on_exit() {
    local rc=$?
    stop_governor
    [ "$setup_running" = 1 ] || return 0
    local took=$(($(date +%s) - setup_t0))
    if [ "$rc" = 0 ]; then
        notify "VIa setup finished" "Done in $(fmt_dur "$took"). Start the game with tools/play.sh"
    else
        notify "VIa setup stopped" "Stopped at ${current_stage:-the start} after $(fmt_dur "$took"). See build/setup/setup.log"
    fi
}
trap on_exit EXIT

st_store_batch() {
    local extra; extra="$(extra_dirs)"
    start_governor
    if [ "$sample" -gt 0 ]; then
        run "$py" -I "$S/batch.py" --spirv-dir "$spirv" --build "$store" --jobs "$jobs" --jobs-file "$state/jobs-now" \
            --extra-dirs "$extra" --names-file "$(sample_names)"
    else
        run "$py" -I "$S/batch.py" --spirv-dir "$spirv" --build "$store" --jobs "$jobs" --jobs-file "$state/jobs-now" \
            --extra-dirs "$extra" --fast-resume
    fi
    stop_governor
}

st_store_routes() {
    local extra; extra="$(extra_dirs)"
    run mkdir -p "$store/meshsplit" "$store/tmp/msc"
    run "$py" -I "$S/mesh_pso.py" --spirv-dir "$spirv" --build "$store" --jobs "$side"
    run "$py" -I "$S/mesh_route.py" build --build "$store" --jobs "$side"
    if [ "$dry" = 0 ]; then
        "$py" -I -c 'import json,sys; [print(r["stem"]) for r in map(json.loads, open(sys.argv[1])) if r.get("step") == 4]' \
            "$store/mesh/mesh_fit.jsonl" >"$state/msc.stems"
    fi
    if [ "$dry" = 1 ] || [ -s "$state/msc.stems" ]; then
        run "$py" -I "$S/mesh_msc.py" --stems "$state/msc.stems" --work "$store/tmp/msc" --build "$store" --out "$store/meshsplit/msc_setup.jsonl"
    else
        note "no mesh-as-compute shaders in this corpus"
    fi
    run "$py" -I "$S/mesh_route.py" objects --build "$store"
    run "$py" -I "$S/mesh_route.py" decide --build "$store"
    run "$py" -I "$S/batch.py" --spirv-dir "$spirv" --build "$store" --extra-dirs "$extra" --summary-only
}

names_for() {
    local f; f="$(list "$1")" || return 1
    if [ "$sample" -gt 0 ] && [ "$dry" = 0 ]; then
        grep -Fxf "$(sample_names)" "$f" >"$state/sample-$1" || true
        if [ ! -s "$state/sample-$1" ] && [ -n "${2:-}" ]; then
            awk -F'\t' -v st="$2" 'NR == FNR {w[$1] = 1; next} !/^#/ && ($1 in w) && $3 == st {print $1; exit}' \
                "$(sample_names)" "$store/runs/main/manifest.tsv" >"$state/sample-$1"
            [ -s "$state/sample-$1" ] && echo "  sample: no $1 name in the sample; using $(cat "$state/sample-$1") (stage $2)" >&2
        fi
        [ -s "$state/sample-$1" ] || head -1 "$f" >"$state/sample-$1"
        echo "$state/sample-$1"
    else
        echo "$f"
    fi
}

# A stage that skips itself is not marked done (the driver checks stage_skipped): it runs again once its inputs are
# there, such as the pipelines a play session recorded (tier) or name lists given later (--lists).
stage_skipped=0
skip() { stage_skipped=1; note "skipped: $*"; }

st_ov_mspeed() {
    local f; f="$(names_for mspeed.names ms)" || { skip "no mspeed.names in --lists"; return 0; }
    link_out mspeed-x86_64
    run mkdir -p "$port/build/mspeed-x86_64/ov"
    run "$py" -I "$S/mspeed_overlay.py" "$port/build/mspeed-x86_64/ov" --names-file "$f" --jobs "$side"
    run "$py" -I "$here/setup/overlay_root.py" "$port/build/mspeed-x86_64/ov/overlay.tsv" "$port/build/mspeed-x86_64/overlay.tsv"
}

st_ov_rectvs() {
    local f sel=()
    if f="$(names_for rectvs.names vs)"; then
        sel=(--names-file "$f")
    elif [ "$sample" -gt 0 ]; then
        skip "no rectvs.names in --lists"
        return 0
    else
        # Without the list, the vertex shaders of the families the round-12 overlay was made of (d3d12_metal/STATUS.md,
        # "Round 12, exposure / lighting worker"; rect_vs.py's REGEX arguments, which made the first 107 rows). Without
        # them every rect-list pipeline falls back to cpu_rewrite and every indirect rect-list draw is dropped:
        # TiledLighting (all 180 material classes) never runs, and the lit scene is whatever its memory held (black
        # blocks, white wash, non-finite texels: lighting that flickers from frame to frame).
        sel=('Tiled(Lighting|Weathering|HairBlur|Upscale)' 'TileGrid' 'screenTransform' 'VS_Blit_')
        note "no rectvs.names in --lists: the vertex shaders by family (TiledLighting, TileGrid, TiledWeathering, TiledHairBlur, TiledUpscale, screenTransform, VS_Blit)"
    fi
    link_out expo-x86_64
    run mkdir -p "$port/build/expo-x86_64/rectvs"
    run "$py" -I "$D/rect_vs.py" "$port/build/expo-x86_64/rectvs" "${sel[@]}"
}

st_ov_mop() {
    local f; f="$(names_for mop.names ms)" || { skip "no mop.names in --lists"; return 0; }
    link_out gpass-x86_64
    run mkdir -p "$port/build/gpass-x86_64/mop"
    run "$py" -I "$S/mesh_out_private.py" "$port/build/gpass-x86_64/mop" --force --list "$f" --jobs "$side"
}

st_ov_tmem() {
    local m l
    m="$(names_for tmem-merge.names cs)" || m=""
    l="$(names_for tmem-loopcap.names cs)" || l=""
    [ -n "$m$l" ] || { skip "no tmem-*.names in --lists"; return 0; }
    link_out tmem-x86_64
    run mkdir -p "$port/build/tmem-x86_64"
    local mj="" lj=""
    if [ "$dry" = 0 ]; then
        [ -n "$m" ] && mj="$(grep -v '^#' "$m" | paste -sd, -)"
        [ -n "$l" ] && lj="$(grep -v '^#' "$l" | paste -sd, -)"
    else
        mj="<tmem-merge.names, comma-separated>"; lj="<tmem-loopcap.names, comma-separated>"
    fi
    link_out pc7
    run mkdir -p "$port/build/pc7"
    note "tmem_overlay.py copies its catalog's root= line, so the catalog must sit beside build/tmem-x86_64"
    run "$py" -I "$port/d3d12_metal/cache/tools/catalog_merge.py" --base "$store/runs/main/manifest.tsv" --out "$port/build/pc7/catalog-base.tsv"
    run "$py" -I "$S/tmem_overlay.py" --catalog "$port/build/pc7/catalog-base.tsv" --out "$port/build/tmem-x86_64" \
        --corpus "$spirv" --merge "$mj" --loop-cap "$lj" --cap 16384
}

st_ov_mcc() {
    link_out mcc-x86_64
    run mkdir -p "$port/build/mcc-x86_64"
    local f
    if f="$(names_for mcc.names ms)"; then
        run "$py" -I "$S/mesh_out_private.py" "$port/build/mcc-x86_64" --list "$f" --jobs "$side"
    elif [ "$sample" -gt 0 ]; then
        run "$py" -I "$S/mesh_out_private.py" "$port/build/mcc-x86_64" --scan --jobs "$side"
    else
        run "$py" -I "$S/mesh_out_private.py" "$port/build/mcc-x86_64" --scan --jobs "$side"
    fi
}

st_ov_overrides() {
    link_out setup-tgpack
    link_out d3d12_metal-msl-overrides
    local tg="$port/build/setup-tgpack" p s
    run mkdir -p "$tg" "$port/build/d3d12_metal-msl-overrides"
    p="$(names_for overrides-pack.names ms)" || p=""
    s="$(names_for overrides-split.names)" || s=""
    if [ -z "$p$s" ]; then
        run "$py" -I "$D/mesh_tg_pack.py" "$tg" --scan --jobs "$side"
    else
        if [ -n "$s" ] && [ "$dry" = 0 ]; then
            awk -F'\t' 'NR == FNR {w[$1] = 1; next} !/^#/ && ($1 in w) {print $1 "\t" $11}' "$s" "$store/runs/main/manifest.tsv" >"$state/overrides-split.routes"
            awk -F'\t' '$2 == "split64" {print $1}' "$state/overrides-split.routes" >"$state/overrides-repack.names"
            awk -F'\t' '$2 != "split64" {print $1}' "$state/overrides-split.routes" >"$state/overrides-tosplit.names"
        fi
        local pack_names=() split_names=()
        if [ "$dry" = 0 ]; then
            [ -n "$p" ] && while read -r n; do [ -n "$n" ] && pack_names+=("$n"); done <"$p"
            [ -s "$state/overrides-repack.names" ] && while read -r n; do pack_names+=("$n"); done <"$state/overrides-repack.names"
            [ -s "$state/overrides-tosplit.names" ] && while read -r n; do split_names+=("$n"); done <"$state/overrides-tosplit.names"
        else
            pack_names=("<overrides-pack.names + overrides-split.names already split64 in the store>")
            split_names=("<overrides-split.names that are hw in the store>")
        fi
        [ "${#pack_names[@]}" -gt 0 ] && run "$py" -I "$D/mesh_tg_pack.py" "$tg" --force --jobs "$side" "${pack_names[@]}"
        [ "${#split_names[@]}" -gt 0 ] && run "$py" -I "$D/mesh_tg_pack.py" "$tg" --split --jobs "$side" "${split_names[@]}"
    fi
    run "$py" -I "$D/msl_overlay.py" "$tg/manifest.tsv" "$port/build/d3d12_metal-msl-overrides"
}

st_ov_uintps() {
    local f a
    f="$(names_for uintps.names ps)" || { skip "no uintps.names in --lists"; return 0; }
    a="$(names_for uintps-also.names cs)" || a=""
    link_out uintps-x86_64
    local u="$port/build/uintps-x86_64" tierlist=()
    run mkdir -p "$u"
    [ -n "$(list world-tier.txt)" ] && tierlist=(--lists "$lists/world-tier.txt")
    run "$py" -I "$S/output_variants.py" scan --spirv-dir "$spirv" --base "$store/runs/main/manifest.tsv" --out "$u" ${tierlist[@]+"${tierlist[@]}"}
    if [ -n "$a" ]; then
        run "$py" -I "$S/output_variants.py" build --spirv-dir "$spirv" --base "$store/runs/main/manifest.tsv" --out "$u" \
            --names "$f" --also "$a" --jobs "$side"
    else
        run "$py" -I "$S/output_variants.py" build --spirv-dir "$spirv" --base "$store/runs/main/manifest.tsv" --out "$u" \
            --names "$f" --jobs "$side"
    fi
}

manifest_paths() {
    awk -v k="$1" '$1 == k && NF == 2 {print $2}' "$defaults" | while read -r o; do
        case "$o" in /*) echo "$o" ;; *) echo "$port/$o" ;; esac
    done
}

overlay_files() {
    local o
    manifest_paths overlay | tail -r | while read -r o; do
        if [ "$dry" = 1 ] || [ -f "$o" ]; then echo "$o"; fi
    done
}

# The overlays the stages before ov-psni build: what the code-size and fork overlays are resolved through (the
# workspace built them that way), as a defaults manifest of their own.
base_defaults() {
    local f="$state/base-overlays.txt" o
    [ "$dry" = 1 ] && { echo "$f"; return 0; }
    : >"$f"
    for o in mspeed-x86_64/overlay.tsv expo-x86_64/rectvs/manifest.tsv gpass-x86_64/mop/overlay.tsv tmem-x86_64/overlay.tsv \
             mcc-x86_64/overlay.tsv d3d12_metal-msl-overrides/manifest.tsv uintps-x86_64/overlay.tsv; do
        echo "overlay build/$o" >>"$f"
    done
    echo "$f"
}

names_args() {
    local n
    if [ "$dry" = 1 ]; then echo "<names of $1>"; return 0; fi
    while IFS= read -r n; do [ -n "$n" ] && printf '%s\n' "$n"; done <"$1"
}

st_ov_psni() {
    local f w="$port/build/wired2-x86_64/psni"
    f="$(names_for psni.names ps)" || { skip "no psni.names in --lists"; return 0; }
    link_out wired2-x86_64
    run mkdir -p "$w"
    run env GTA6RT_METAL_DEFAULTS="$(base_defaults)" "$py" -I "$S/overlay_names.py" resolve "$w" "$f" --stages ps
    run env WIRED2_PASSES=hash_noinline "$py" -I "$S/wired2_rebuild.py" build "$w" --jobs "$side"
    run env WIRED2_PASSES=hash_noinline "$py" -I "$S/wired2_rebuild.py" overlay "$w"
}

st_ov_csov() {
    local i m w="$port/build/wired2-x86_64"
    i="$(names_for csov-int.names cs)" || { skip "no csov-int.names in --lists"; return 0; }
    m="$(names_for csov-merge.names cs)" || m=""
    link_out wired2-x86_64
    run mkdir -p "$w/cs300" "$w/csov"
    run env GTA6RT_METAL_DEFAULTS="$(base_defaults)" "$py" -I "$S/overlay_names.py" resolve "$w/cs300" "$i" --stages cs
    run env WIRED2_PASSES=int_helpers_noinline "$py" -I "$S/wired2_rebuild.py" build "$w/cs300" --jobs "$sjobs"
    run env WIRED2_PASSES=int_helpers_noinline "$py" -I "$S/wired2_rebuild.py" overlay "$w/cs300"
    local parts=()
    if [ -n "$m" ]; then
        run mkdir -p "$w/cssc"
        run env GTA6RT_METAL_DEFAULTS="$(base_defaults)" "$py" -I "$S/overlay_names.py" resolve "$w/cssc" "$m" --stages cs
        run env WIRED2_PASSES=int_helpers_noinline WIRED2_RECIPE_OPTS=merge_typed_reads "$py" -I "$S/wired2_rebuild.py" build "$w/cssc" --jobs "$side"
        run env WIRED2_PASSES=int_helpers_noinline WIRED2_RECIPE_OPTS=merge_typed_reads "$py" -I "$S/wired2_rebuild.py" overlay "$w/cssc"
        parts+=("$w/cssc/overlay.tsv")
    fi
    run "$py" -I "$S/overlay_names.py" merge "$w/csov/overlay.tsv" ${parts[@]+"${parts[@]}"} "$w/cs300/overlay.tsv"
}

st_ov_sstruct() {
    local a b w="$port/build/sstruct-x86_64"
    a="$(names_for sstruct-fold.names ms)" || a=""
    b="$(names_for sstruct-ft.names ms)" || b=""
    [ -n "$a$b" ] || { skip "no sstruct-*.names in --lists"; return 0; }
    link_out sstruct-x86_64
    run mkdir -p "$w/mesh"
    local parts=()
    if [ -n "$b" ]; then
        run env GTA6RT_METAL_DEFAULTS="$(base_defaults)" "$py" -I "$S/sstruct.py" overlay "$w/ms-ft" --names-file "$b" --flags=--fold-waterfalls,--barrier-tail
        parts+=("$w/ms-ft/overlay.tsv")
    fi
    if [ -n "$a" ]; then
        run env GTA6RT_METAL_DEFAULTS="$(base_defaults)" "$py" -I "$S/sstruct.py" overlay "$w/ms-fold" --names-file "$a" --flags=--fold-waterfalls
        parts+=("$w/ms-fold/overlay.tsv")
    fi
    [ "${#parts[@]}" -gt 0 ] || { skip "no sstruct name lists"; return 0; }
    run "$py" -I "$S/overlay_names.py" merge "$w/mesh/overlay.tsv" "${parts[@]}"
}

st_ov_a64() {
    local f w="$port/build/speckle-x86_64" names=()
    f="$(names_for a64.names ps)" || { skip "no a64.names in --lists"; return 0; }
    link_out speckle-x86_64
    run mkdir -p "$w/a64"
    while IFS= read -r n; do names+=("$n"); done < <(names_args "$f")
    run "$py" -I "$S/sstruct.py" spv "$w/spv-a64" "${names[@]}" --flags=--image-atomic64
    run "$py" -I "$S/speckle_msl.py" rows "$w/a64" --spv "$w/spv-a64" --atomic64 --names-file "$f" --jobs "$side"
}

st_ov_ednk() {
    local f w="$port/build/stencil-x86_64"
    f="$(names_for ednk.names ps)" || { skip "no ednk.names in --lists"; return 0; }
    link_out stencil-x86_64
    run mkdir -p "$w/ednk"
    run "$py" -I "$S/speckle_msl.py" rows "$w/ednk" --early-depth --names-file "$f" --jobs "$side"
}

st_ov_edni() {
    local w="$port/build/edni-x86_64" parts=() o
    for o in "$port/build/speckle-x86_64/a64/overlay.tsv" "$port/build/stencil-x86_64/ednk/overlay.tsv"; do
        if [ "$dry" = 1 ] || [ -f "$o" ]; then parts+=("$o"); fi
    done
    [ "${#parts[@]}" -gt 0 ] || { skip "no a64 or ednk overlay"; return 0; }
    link_out edni-x86_64
    run mkdir -p "$w/ni"
    run "$py" -I "$S/overlay_names.py" stack "$w/ni" "${parts[@]}" --stages ps
    run env WIRED2_PASSES=hash_noinline "$py" -I "$S/wired2_rebuild.py" build "$w/ni" --jobs "$sjobs"
    run env WIRED2_PASSES=hash_noinline "$py" -I "$S/wired2_rebuild.py" overlay "$w/ni"
    run "$py" -I "$S/overlay_names.py" merge "$w/overlay.tsv" "$w/ni/overlay.tsv" "${parts[@]}"
}

st_catalog() {
    link_out pc7
    local args=() o
    while read -r o; do [ -n "$o" ] && args+=(--overlay "$o"); done < <(overlay_files)
    run mkdir -p "$port/build/pc7"
    run "$py" -I "$port/d3d12_metal/cache/tools/catalog_merge.py" --base "$store/runs/main/manifest.tsv" ${args[@]+"${args[@]}"} \
        --out "$port/build/pc7/catalog-setup.tsv"
}

st_tier() {
    link_out pc7
    local src=""
    if [ -n "$tier_from" ]; then
        src="$tier_from/pcache-manifest.txt"
        [ "$dry" = 1 ] || [ -f "$src" ] || die "--tier-from: no $src"
    elif [ -n "$(list world-tier.txt)" ]; then
        src="$lists/world-tier.txt"
    elif [ -s "${PLAY_RUN_DIR:-$port/run/play}/metal-archive/pcache-manifest.txt" ]; then
        # The pipelines your last play session used (tools/play.sh records them there).
        src="${PLAY_RUN_DIR:-$port/run/play}/metal-archive/pcache-manifest.txt"
        note "the world tier from your play session's recorded pipelines: $src"
    else
        skip "no pipelines recorded yet (and no world-tier.txt in --lists or --tier-from): the first session compiles the world's pipelines while it plays (dark world for a minute or more); after it, run setup again (or tools/setup.sh --only tier) and this stage builds them from what the session recorded"
        return 0
    fi
    local a="$port/build/pc7/arch-world" m="$src"
    run mkdir -p "$a"
    if [ "$sample" -gt 0 ] && [ "$dry" = 0 ]; then
        "$py" -I - "$src" "$(sample_names)" "$state/sample-tier.txt" <<'EOF'
import re, sys
src, names, out = sys.argv[1:]
keep = set(l.strip() for l in open(names))
lines = [l for l in open(src) if l.startswith("#") or
         (re.findall(r"\b(?:vs|ps|ms|cs|as)=([^@\s]+)@", l) and all(n in keep for n in re.findall(r"\b(?:vs|ps|ms|cs|as)=([^@\s]+)@", l)))]
open(out, "w").writelines(lines)
print("sample tier: %d pipelines" % sum(1 for l in lines if not l.startswith("#")))
EOF
        m="$state/sample-tier.txt"
    fi
    run "$prep" --manifest "$m" --catalog "$port/build/pc7/catalog-setup.tsv" --archive-dir "$a" --jobs "$pjobs" --title-jobs 1
    run cp "$m" "$a/pcache-tier.txt"
    note "the catalog has every overlay of the defaults manifest, so this tier holds the pipelines its other tier lines add in a workspace"
}

# Every compute kernel of the translator's pipeline library (library/lib_cs_*), built into the world tier's folder
# whether or not a session has used it yet: a compute pipeline is its kernel and threadgroup size only, so it needs no
# recorded state (tools/setup/compute_specs.py). These are the pipelines the world waits for on a first visit to a new
# area (a MacBook Air: 130 of them, up to a minute each, the world frozen for minutes). They go into archive shards
# only, not into pcache-tier.txt, so the game looks them up when it first needs one and never builds them ahead.
# With the game closed the compiles run at the user-initiated QoS, not the utility one background builds use while
# the game plays; prepare_shaders waits while a gta6rt runs. Resumable: a rerun finds what is built as archive hits.
st_compute_tier() {
    link_out pc7
    if [ "$sample" -gt 0 ]; then
        skip "a sample setup does not build every library kernel"
        return 0
    fi
    if [ "$dry" = 0 ] && [ ! -f "$spirv/library/index.json" ]; then
        skip "no translated pipeline library ($spirv/library/index.json): run the corpus stage first"
        return 0
    fi
    local a="$port/build/pc7/arch-world" list="$state/compute-specs.txt"
    run mkdir -p "$a"
    run "$py" -I "$here/setup/compute_specs.py" "$spirv" "$list"
    run env GTA6RT_METAL_COMPILE_QOS_BACKGROUND=user_initiated "$prep" --specs "$list" \
        --catalog "$port/build/pc7/catalog-setup.tsv" --archive-dir "$a" --jobs "$pjobs"
}

st_rehash() {
    local o
    o="$(manifest_paths fmix32-overlay | tail -1)"
    [ -n "$o" ] || { skip "the defaults manifest has no fmix32-overlay line"; return 0; }
    [ "$dry" = 1 ] || [ -f "$port/build/pc7/arch-world/pcache-tier.txt" ] || { skip "no world tier (stage tier) to take the shader names from"; return 0; }
    link_out "$(basename "$(dirname "$o")")"
    note "every library of the overlays above rebuilt with fnv1a_fmix32 lookups into $(dirname "$o"); its tier: $(manifest_paths fmix32-tier | tail -1)"
    run env REHASH_JOBS="$sjobs" REHASH_PREPARE_JOBS="$pjobs" REHASH_PREPARE="$prep" "$D/rehash_world.sh" "$(dirname "$o")"
}

# Every overlay of the defaults manifest and its first tier, checked. Those built from --lists (most overlays) or from
# a world tier list / --tier-from (the tier) are expected to be missing when setup did not get them: the game skips a
# path that does not exist, so that is a note, not a failure. A missing one setup should have built fails the stage.
st_defaults_check() {
    if [ "$dry" = 1 ]; then run "$py" -I "$S/overlay_names.py" check "$defaults"; return 0; fi
    local out rc=0 missing_overlay missing_tier
    out="$("$py" -I "$S/overlay_names.py" check "$defaults")" || rc=$?
    echo "$out"
    [ "$rc" = 0 ] && return 0
    missing_overlay=$(echo "$out" | grep -c "MISSING  overlay")
    missing_tier=$(echo "$out" | grep -c "MISSING  tier")
    if [ "$missing_overlay" -gt 0 ] && [ -n "$lists" ]; then
        die "overlays built from --lists are missing (above); run the ov-* stages again: tools/setup.sh --from ov-mspeed"
    fi
    if [ "$missing_tier" -gt 0 ] && { [ -n "$tier_from" ] || [ -n "$(list world-tier.txt)" ]; }; then
        die "the pipeline tier is missing (above); run its stage again: tools/setup.sh --only tier"
    fi
    note "the overlays and tier marked MISSING are built from --lists / a world tier list, which this setup did not get;"
    note "the game runs without them (it skips a path that does not exist): slower first runs, the world dark for a"
    note "minute or more while its pipelines compile. After a run: tools/setup.sh --only tier --tier-from run/play/metal-archive"
    return 0
}

st_config() {
    need_game
    run mkdir -p "$state"
    local c="$state/config.sh"
    if [ "$dry" = 1 ]; then note "writes $c (paths below; tools/play.sh reads it)"; fi
    local body
    body="$(cat <<EOF
# written by tools/setup.sh $(date '+%F %T'); read by tools/play.sh
SETUP_PACKAGE=$(printf '%q' "$package")
SETUP_EXE=$(printf '%q' "$exe")
SETUP_BIN=$(printf '%q' "$bin")
SETUP_DATA=$(printf '%q' "$data")
GTA6RT_SOURCE_ROOT=$(printf '%q' "$port")
GTA6RT_METAL_SPIRV=$(printf '%q' "$spirv")
LEONIDA_DSTORAGE_HISTORY=$(printf '%q' "$data/bcpack/history.bcph")
EOF
)"
    if [ "$dry" = 1 ]; then echo "$body" | sed 's/^/    | /'; else echo "$body" >"$c"; echo "$data" >"$state/data"; say "  wrote $c"; fi
}

# ---- driver ----

outputs_kib() {
    du -sk "$data/" 2>/dev/null | awk '{print $1 + 0}'
}

selected() {
    local s="$1"
    if [ -n "$only" ]; then case ",$only," in *",$s,"*) return 0 ;; *) return 1 ;; esac; fi
    if [ -n "$from" ]; then
        local hit=0 x
        for x in $STAGES; do [ "$x" = "$from" ] && hit=1; [ "$x" = "$s" ] && return $((1 - hit)); done
        return 1
    fi
    return 0
}
for x in ${only//,/ } $from; do case " $STAGES " in *" $x "*) ;; *) die "unknown stage $x (--stages lists them)" ;; esac; done

if [ "$dry" = 0 ]; then
    sample_guard
    place_build
    mkdir -p "$state/done"
    [ "$sample" -gt 0 ] && echo "$sample" >"$state/sample.mode"
fi
if [ "$dry" = 1 ]; then
    say "setup.sh --dry-run: $port"
    say "  package $package; executable $exe"
    say "  data $data$([ "$data" != "$port/build" ] && echo " (build/ moves to $data/build and becomes a link)"); lists ${lists:-none}$([ "$sample" -gt 0 ] && echo "; sample $sample")"
    say "  memory: setup's processes held under $budget_gib GiB (--max-ram) during the shader store; jobs $jobs ($jobs_how)"
    say "  per stage: shader store up to $jobs, corpus $cjobs, side overlays $side, pipeline prebuilds $pjobs, C++ builds $bjobs"
    say "  stage times below: measured on an M4 Pro, 24 GB, macOS 27.0.1 at 3 jobs (M = measured, I = inferred); total"
    say "  about 10-12 h and 32 GiB at 3 jobs. Compile stages scale with jobs (measured linear to 4, inferred beyond): at"
    say "  $jobs jobs ($pcores on performance cores, the rest at about half speed) the store's 70,500 job-seconds would take about $(fmt_dur "$(stage_estimate store-batch)") (5 h at 3), plus"
    say "  the time the governor holds jobs back while a large shader compiles"
fi
# The plan: the stages this run works on (selected and not done), which of them a dry pass shows will skip themselves
# (no --lists, nothing to do), and their estimated time at this run's job counts. Plain arrays: macOS runs this with
# bash 3.2.
plan_run=(); plan_est=(); plan_secs=0; plan_skip=0
for s in $STAGES; do
    selected "$s" || continue
    [ -f "$state/done/$s" ] && [ "$redo" = 0 ] && [ -z "$only" ] && [ "$dry" = 0 ] && continue
    e=0
    if [ "$s" != preflight ] && (dry=1; "st_${s//-/_}" 2>/dev/null) | grep -q "skipped:"; then
        plan_skip=$((plan_skip + 1))
    else
        e=$(stage_estimate "$s")
    fi
    plan_run+=("$s"); plan_est+=("$e"); plan_secs=$((plan_secs + e))
done
say "  plan: ${#plan_run[@]} stages ($plan_skip of them skip themselves: no --lists, or nothing to do); about $(fmt_dur "$plan_secs") at these job counts, done around $(clock_in "$plan_secs") if started now (rough: stage times from an M4 Pro)"
[ "$dry" = 0 ] && { setup_running=1; setup_t0=$(date +%s); }
k=0
for s in $STAGES; do
    selected "$s" || continue
    fn="st_${s//-/_}"
    if [ "$dry" = 1 ]; then
        st="todo"; [ -f "$state/done/$s" ] && st="done $(cat "$state/done/$s")"
        say ""
        say "[$s] $st; about $(fmt_dur "$(stage_estimate "$s")") at this run's job counts; $(cost "$s")"
        "$fn"
        continue
    fi
    if [ -f "$state/done/$s" ] && [ "$redo" = 0 ] && [ -z "$only" ]; then
        say "[$s] done $(cat "$state/done/$s"); skipped"
        continue
    fi
    current_stage="$s"
    left=0; i=$k
    while [ "$i" -lt "${#plan_est[@]}" ]; do left=$((left + plan_est[i])); i=$((i + 1)); done
    e="${plan_est[$k]:-0}"
    k=$((k + 1))
    say "[$k/${#plan_run[@]} $s] $(date '+%T') started; this stage about $(fmt_dur "$e"); setup about $(fmt_dur "$left") left, done around $(clock_in "$left"); $(cost "$s")"
    echo "[$s] $(date '+%F %T') started" >>"$state/setup.log"
    t0=$(date +%s)
    k0=$(outputs_kib)
    stage_skipped=0
    if ! "$fn"; then
        echo "[$s] failed; see above and $state/setup.log" >&2
        exit 1
    fi
    if [ "$stage_skipped" = 1 ]; then
        say "[$s] skipped; not marked done, so it runs when its inputs are there"
        echo "[$s] $(date '+%F %T') skipped" >>"$state/setup.log"
        continue
    fi
    t1=$(date +%s)
    k1=$(outputs_kib)
    echo "$(date '+%F %T') $((t1 - t0)) s, $(((k1 - k0) / 1024)) MiB" >"$state/done/$s"
    say "[$s] done in $((t1 - t0)) s, disk $(((k1 - k0) / 1024)) MiB"
    echo "[$s] $(date '+%F %T') done $((t1 - t0)) s $(((k1 - k0) / 1024)) MiB" >>"$state/setup.log"
done
[ "$dry" = 1 ] && exit 0
say "setup finished. Start with tools/play.sh (tools/play.sh --dry-run shows what it would do)."
