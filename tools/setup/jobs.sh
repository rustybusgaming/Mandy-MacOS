#!/bin/bash
# Sourced by tools/setup.sh: how many compile jobs this Mac can run, and a governor that lowers the number while memory
# is short. Defines functions only.
#
# setup_cores           performance cores + half the efficiency cores (Apple silicon), else the online CPUs
# setup_mem_gib         physical memory, GiB
# setup_auto_jobs       the job count for --jobs auto (at least 3, as before; at most the cores); sets SETUP_AUTO_WHY
# setup_mem_free_pct    the system's free-memory percentage (what `memory_pressure` prints; macOS counts reclaimable
#                       file cache and purgeable memory as free), from kern.memorystatus_level, else vm_stat / meminfo
# setup_ram_governor F MAX LOG   (background) keeps the number of jobs allowed now in file F, 1..MAX: lower when the
#                       free percentage is low, back up one at a time when it recovers. Tools that re-read a jobs file
#                       (shaderc_msl/tools/batch.py --jobs-file) start no new job above it; running jobs finish.
#
# The memory budget (measured, shaderc_msl/STATUS.md): a `metal -c` job peaks at 82 MB median, 930 MB p99 and 5.9 GB
# for the largest compute kernel; batch.py runs at most one shader of 6 MB SPIR-V or more at a time. So: 1.5 GiB a job
# (p99 plus the Python worker), and a reserve of 6 GiB for macOS and the desktop plus 6 GiB for one huge kernel.
# SETUP_JOB_GIB and SETUP_RESERVE_GIB override them; SETUP_MAX_JOBS (default 16) caps the result.

setup_sysctl() { sysctl -n "$1" 2>/dev/null; }

setup_cores() {
    local p e n
    p=$(setup_sysctl hw.perflevel0.physicalcpu)
    e=$(setup_sysctl hw.perflevel1.physicalcpu)
    if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null; then
        echo $((p + ${e:-0} / 2))
        return
    fi
    n=$(setup_sysctl hw.physicalcpu)
    [ -z "$n" ] && n=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
    echo "${n:-2}"
}

setup_mem_gib() {
    local b
    b=$(setup_sysctl hw.memsize)
    if [ -n "$b" ] && [ "$b" -gt 0 ] 2>/dev/null; then
        echo $((b / 1073741824))
        return
    fi
    awk '/^MemTotal:/ {print int($2 / 1048576); found = 1} END {if (!found) print 8}' /proc/meminfo 2>/dev/null || echo 8
}

# Integer GiB arithmetic in tenths, so 1.5 GiB a job works without bc.
setup_tenths() { awk -v v="$1" 'BEGIN {printf "%d", v * 10 + 0.5}'; }

setup_auto_jobs() {
    local cores mem job_t reserve_t cap by_mem n
    cores=$(setup_cores)
    mem=$(setup_mem_gib)
    job_t=$(setup_tenths "${SETUP_JOB_GIB:-1.5}")
    reserve_t=$(setup_tenths "${SETUP_RESERVE_GIB:-12}")
    cap="${SETUP_MAX_JOBS:-16}"
    [ "$job_t" -gt 0 ] || job_t=15
    by_mem=$(( (mem * 10 - reserve_t) / job_t ))
    [ "$by_mem" -lt 0 ] && by_mem=0
    n=$cores
    [ "$by_mem" -lt "$n" ] && n=$by_mem
    [ "$cap" -lt "$n" ] && n=$cap
    # Never fewer than the 3 every earlier setup ran (the governor lowers it while memory is short), nor more than cores.
    [ "$n" -lt 3 ] && n=3
    [ "$n" -gt "$cores" ] && n=$cores
    [ "$n" -lt 1 ] && n=1
    SETUP_AUTO_WHY="$cores cores to use, $mem GiB of memory -> $by_mem jobs at ${SETUP_JOB_GIB:-1.5} GiB a job after a ${SETUP_RESERVE_GIB:-12} GiB reserve, cap $cap"
    echo "$n"
}

setup_mem_free_pct() {
    local v
    v=$(setup_sysctl kern.memorystatus_level)
    if [ -n "$v" ] && [ "$v" -ge 0 ] 2>/dev/null; then
        echo "$v"
        return 0
    fi
    if command -v vm_stat >/dev/null 2>&1; then
        local total
        total=$(setup_sysctl hw.memsize)
        [ -n "$total" ] || return 1
        vm_stat | awk -v total="$total" '
            /page size of/ {for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+$/) page = $i}
            /^Pages (free|inactive|speculative|purgeable):/ {gsub(/\./, "", $NF); n += $NF}
            END {if (!page || !total) exit 1; printf "%d\n", n * page * 100 / total}'
        return
    fi
    awk '/^MemTotal:/ {t = $2} /^MemAvailable:/ {a = $2} END {if (!t) exit 1; printf "%d\n", a * 100 / t}' /proc/meminfo
}

setup_ram_governor() {
    local file="$1" max="$2" log="$3" now="$2" pct t=0 last=-100 want
    local low="${SETUP_RAM_LOW_PCT:-8}" tight="${SETUP_RAM_TIGHT_PCT:-15}" ok="${SETUP_RAM_OK_PCT:-30}"
    local every="${SETUP_RAM_EVERY_S:-3}"
    while :; do
        sleep "$every"
        t=$((t + every))
        pct=$(setup_mem_free_pct) || continue
        want=$now
        if [ "$pct" -lt "$low" ]; then
            want=1
        elif [ "$pct" -lt "$tight" ] && [ $((t - last)) -ge 9 ]; then
            want=$((now * 2 / 3))
        elif [ "$pct" -ge "$ok" ] && [ "$now" -lt "$max" ] && [ $((t - last)) -ge 15 ]; then
            want=$((now + 1))
        fi
        [ "$want" -lt 1 ] && want=1
        [ "$want" = "$now" ] && continue
        now=$want
        last=$t
        echo "$now" >"$file.tmp" && mv -f "$file.tmp" "$file"
        echo "  [ram] $(date +%T) memory ${pct}% free: $now of $max jobs" | tee -a "$log" >&2
    done
}
