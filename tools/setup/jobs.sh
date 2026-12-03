#!/bin/bash
# Sourced by tools/setup.sh: how many compile jobs to run, and a governor that holds setup's own memory under a budget.
# Defines functions only.
#
# setup_cores            every core (performance + efficiency on Apple silicon), else the online CPUs: the job count
# setup_pcores           performance cores (Apple silicon), else every core: efficiency cores count half in estimates
# setup_mem_gib          physical memory, GiB
# setup_ram_budget_gib   the memory setup's processes may use together: SETUP_MAX_RAM_GIB (--max-ram), else a third
#                        of physical memory, at least 4 GiB
# setup_auto_jobs        the most jobs for the governed stage (the shader store): the cores, at most SETUP_MAX_JOBS
#                        (16); sets SETUP_AUTO_WHY
# setup_static_jobs N    the jobs for stages the governor cannot steer: what the budget holds at SETUP_JOB_GIB (1.5) a
#                        job, 2..N
# setup_tree_rss_mib PID resident memory of PID and all its descendants, MiB
# setup_mem_free_pct     the system's free-memory percentage (what `memory_pressure` prints), from
#                        kern.memorystatus_level, else vm_stat / meminfo
# setup_ram_governor F MAX ROOT BUDGET_MIB LOG   (background) keeps in file F (starting from its value) the number of
#                        jobs allowed now, 1..MAX:
#                        fewer while setup's processes (ROOT's tree) use more than the budget or the system is short of
#                        memory, more again while they use under 60% of it. Tools that re-read a jobs file
#                        (shaderc_msl/tools/batch.py --jobs-file) start no new job above it; running jobs finish.
#
# Measured (shaderc_msl/STATUS.md): a `metal -c` job peaks at 82 MB median, 930 MB p99 and 5.9 GB for the largest
# compute kernel; batch.py runs at most one shader of 6 MB SPIR-V or more at a time. So most of the time many jobs fit
# in a small budget, and the governor holds the others back while one of the few large shaders compiles.

setup_sysctl() { sysctl -n "$1" 2>/dev/null; }

setup_cores() {
    local p e n
    p=$(setup_sysctl hw.perflevel0.physicalcpu)
    e=$(setup_sysctl hw.perflevel1.physicalcpu)
    if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null; then
        echo $((p + ${e:-0}))
        return
    fi
    n=$(setup_sysctl hw.physicalcpu)
    [ -z "$n" ] && n=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
    echo "${n:-2}"
}

setup_pcores() {
    local p
    p=$(setup_sysctl hw.perflevel0.physicalcpu)
    if [ -n "$p" ] && [ "$p" -gt 0 ] 2>/dev/null; then echo "$p"; else setup_cores; fi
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

setup_ram_budget_gib() {
    local b="${SETUP_MAX_RAM_GIB:-}"
    if [ -z "$b" ]; then
        b=$(( $(setup_mem_gib) / 3 ))
        [ "$b" -lt 4 ] && b=4
    fi
    echo "$b"
}

setup_auto_jobs() {
    local cores cap n
    cores=$(setup_cores)
    cap="${SETUP_MAX_JOBS:-16}"
    n=$cores
    [ "$cap" -lt "$n" ] && n=$cap
    [ "$n" -lt 1 ] && n=1
    SETUP_AUTO_WHY="$cores cores to use, cap $cap"
    echo "$n"
}

setup_static_jobs() {
    local max="$1" job_t n
    job_t=$(awk -v v="${SETUP_JOB_GIB:-1.5}" 'BEGIN {printf "%d", v * 10 + 0.5}')
    [ "$job_t" -gt 0 ] || job_t=15
    n=$(( $(setup_ram_budget_gib) * 10 / job_t ))
    [ "$n" -lt 2 ] && n=2
    [ "$n" -gt "$max" ] && n=$max
    echo "$n"
}

setup_tree_rss_mib() {
    ps -A -o pid=,ppid=,rss= 2>/dev/null | awk -v root="$1" '
        {rss[$1] = $3; kids[$2] = kids[$2] " " $1}
        END {
            n = 1; q[1] = root; seen[root] = 1; total = 0
            for (i = 1; i <= n; i++) {
                p = q[i]; total += rss[p]
                m = split(kids[p], k, " ")
                for (j = 1; j <= m; j++) if (!(k[j] in seen)) { seen[k[j]] = 1; q[++n] = k[j] }
            }
            printf "%d\n", total / 1024
        }'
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
    local file="$1" max="$2" root="$3" budget="$4" log="$5" now used pct t=0 last=-100 want why
    now=$(cat "$file" 2>/dev/null)  # start where the caller left the file
    case "$now" in ''|*[!0-9]*) now=$max ;; esac
    [ "$now" -gt "$max" ] && now=$max
    local low="${SETUP_RAM_LOW_PCT:-8}" tight="${SETUP_RAM_TIGHT_PCT:-15}"
    local every="${SETUP_RAM_EVERY_S:-2}"
    while :; do
        sleep "$every"
        t=$((t + every))
        used=$(setup_tree_rss_mib "$root")
        pct=$(setup_mem_free_pct) || pct=100
        want=$now
        why=""
        if [ "$pct" -lt "$low" ]; then
            want=1
            why="the Mac is down to ${pct}% free"
        elif [ "$used" -gt $((budget * 5 / 4)) ] && [ $((t - last)) -ge 4 ]; then
            want=$((now / 2))
            why="setup uses $used MiB, budget $budget"
        elif { [ "$used" -gt "$budget" ] || [ "$pct" -lt "$tight" ]; } && [ $((t - last)) -ge 4 ]; then
            want=$((now * 2 / 3))
            why="setup uses $used MiB of $budget, the Mac ${pct}% free"
        elif [ "$used" -lt $((budget * 6 / 10)) ] && [ "$pct" -ge "$tight" ] && [ "$now" -lt "$max" ] &&
             [ $((t - last)) -ge 4 ]; then
            want=$((now + 1))
            why="setup uses $used MiB of $budget"
        fi
        [ "$want" -lt 1 ] && want=1
        [ "$want" = "$now" ] && continue
        now=$want
        last=$t
        echo "$now" >"$file.tmp" && mv -f "$file.tmp" "$file"
        echo "  [ram] $(date +%T) $now of $max jobs: $why" >>"$log"
    done
}
