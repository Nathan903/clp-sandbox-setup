#!/usr/bin/env bash
# bench-clp-build.sh — Run CLP build tasks and report peak RAM usage per task.
#
# Measures peak RSS (resident set size), peak swap, and wall-clock duration
# for each major CLP build task, so you can decide how much RAM a dev server
# needs. Uses GNU time (not the shell builtin) to get per-process peak memory,
# and polls /proc/meminfo during the run to capture system-wide swap usage.
#
# Usage:
#   ./bench-clp-build.sh [task task ...]
#   # no args = run the default set of major build tasks
#
# Requirements:
#   - Run from the CLP repo root.
#   - task, docker (for package tasks) must be on PATH.
#   - /usr/bin/time installed (apt install gnu-time if missing).

set -u

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------
# Tasks to run when no args are given. Ordered from cheapest to most expensive
# so you see incremental results rather than the long pole first.
DEFAULT_TASKS=(
    "deps:core"
    "core"
    "rust"
    "webui"
    "package"
    "clp-text-pkg-tar"
    "clp-json-pkg-tar"
)

# Where to stash per-run logs.
LOG_DIR="/tmp/clp-bench-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$LOG_DIR"
# NOTE: deliberately do NOT rm -rf $LOG_DIR on exit — the user needs the logs
# to diagnose failures.

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
have_gnu_time() {
    command -v /usr/bin/time >/dev/null 2>&1 && return 0
    command -v gtime   >/dev/null 2>&1 && return 0
    return 1
}

# Resolve the GNU time binary path. On Ubuntu it's /usr/bin/time (from the
# `time` package); on macOS it's `gtime` (from brew coreutils).
TIME_BIN=""
if command -v /usr/bin/time >/dev/null 2>&1; then
    TIME_BIN="/usr/bin/time"
elif command -v gtime >/dev/null 2>&1; then
    TIME_BIN="gtime"
else
    echo "ERROR: GNU time not found." >&2
    echo "On Ubuntu: sudo apt-get install -y time" >&2
    exit 1
fi

# Poll /proc/meminfo once and print MemAvailable + SwapTotal/SwapFree.
# Returns "available_MiB swap_used_MiB".
sample_mem() {
    awk '/^MemAvailable:/  {avail=$2}
         /^SwapTotal:/     {stot=$2}
         /^SwapFree:/      {sfree=$2}
         END {
            a_MiB = int(avail/1024)
            sw_MiB = int((stot - sfree)/1024)
            print a_MiB, sw_MiB
         }' /proc/meminfo
}

# ---------------------------------------------------------------------------
# Bench one task
# ---------------------------------------------------------------------------
# We wrap `task <name>` in GNU time to get the child-process peak RSS, and we
# also run a background sampler that polls /proc/meminfo every second to
# catch system-wide swap pressure (which GNU time's RSS doesn't see — RSS is
# per-process and a build spawns many short-lived children).
bench_one() {
    local task_name="$1"
    local log="$LOG_DIR/$(echo "$task_name" | tr ':/' '__').log"
    local memlog="$LOG_DIR/$(echo "$task_name" | tr ':/' '__').mem"

    echo
    printf '%s\n' "================================================================"
    printf 'TASK: %s\n' "$task_name"
    printf '%s\n' "================================================================"

    # Snapshot baseline (after the previous task freed memory, if any).
    local baseline baseline_avail baseline_swap
    baseline="$(sample_mem)"
    baseline_avail="$(awk '{print $1}' <<<"$baseline")"
    baseline_swap="$(awk '{print $2}' <<<"$baseline")"
    printf '  baseline mem:  available=%s MiB  swap_used=%s MiB\n' \
        "$baseline_avail" "$baseline_swap"

    # Background sampler: write "avail_MiB swap_used_MiB" every second.
    (
        while true; do
            sample_mem >> "$memlog"
            sleep 1
        done
    ) &
    local sampler_pid=$!

    local start_ts end_ts elapsed_s
    start_ts="$(date +%s)"

    # Run the task. GNU time gives us peak RSS of the whole process tree
    # (it tracks the maximum across all child processes via the %x format
    # when using -v, which reports "Maximum resident set size (kbytes)").
    # We use -v for the verbose output and parse it after.
    #
    # task is run with --no-status to keep the log clean. We capture stderr
    # to the log so failures are diagnosable.
    if ! $TIME_BIN -v -o "$log" task "$task_name" >"$log.stdout" 2>&1; then
        echo "  FAILED — last 15 lines of output:"
        tail -15 "$log.stdout" 2>/dev/null | sed 's/^/    /' || echo "    (no stdout captured)"
        echo "  GNU time log: $log"
        echo "  Task stdout:  $log.stdout"
        kill "$sampler_pid" 2>/dev/null || true
        wait "$sampler_pid" 2>/dev/null || true
        RESULTS+=("$task_name|FAIL|-|-|-|-|-")
        return 0
    fi

    end_ts="$(date +%s)"
    elapsed_s=$((end_ts - start_ts))

    kill "$sampler_pid" 2>/dev/null || true
    wait "$sampler_pid" 2>/dev/null || true

    # Parse peak RSS (KB) from GNU time verbose output.
    local peak_rss_kb
    peak_rss_kb="$(awk '/Maximum resident set size/ {print $NF}' "$log")"
    peak_rss_kb="${peak_rss_kb:-0}"
    local peak_rss_MiB
    peak_rss_MiB=$((peak_rss_kb / 1024))

    # Parse the memlog for the minimum available (peak memory pressure) and
    # the maximum swap used during this task.
    local min_avail_MiB max_swap_MiB
    min_avail_MiB="$(awk '{if (NR==1||$1<min) min=$1} END {print min+0}' "$memlog")"
    max_swap_MiB="$(awk '{if (NR==1||$2>max) max=$2} END {print max+0}' "$memlog")"

    # If we have a baseline swap, compute delta (swap that grew during task).
    local swap_delta_MiB
    swap_delta_MiB=$((max_swap_MiB > baseline_swap ? max_swap_MiB - baseline_swap : 0))

    printf '  duration:      %s s (%s min %s s)\n' \
        "$elapsed_s" "$((elapsed_s/60))" "$((elapsed_s%60))"
    printf '  peak RSS:       %s MiB  (single largest child process tree)\n' "$peak_rss_MiB"
    printf '  min available:  %s MiB  (lowest system free memory during run)\n' "$min_avail_MiB"
    printf '  max swap used:   %s MiB  (system-wide; delta from baseline %s MiB)\n' \
        "$max_swap_MiB" "$swap_delta_MiB"

    RESULTS+=("$task_name|OK|$elapsed_s|$peak_rss_MiB|$min_avail_MiB|$max_swap_MiB|$swap_delta_MiB")
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
tasks=("$@")
if [ ${#tasks[@]} -eq 0 ]; then
    tasks=("${DEFAULT_TASKS[@]}")
fi

echo "CLP build memory benchmark"
echo "Repo root:   $(pwd)"
echo "Tasks:        ${tasks[*]}"
echo "Log dir:      $LOG_DIR"
echo "Started:      $(date)"
echo "Machine:      $(uname -a)"
echo "Total RAM:    $(awk '/^MemTotal:/ {printf "%d MiB\n", $2/1024}' /proc/meminfo)"
echo "Swap total:   $(awk '/^SwapTotal:/ {printf "%d MiB\n", $2/1024}' /proc/meminfo)"
echo "CPU cores:    $(nproc)"

# Make sure we're in the CLP repo root.
if [ ! -f taskfile.yaml ] || [ ! -d components/core ]; then
    echo "ERROR: run this from the CLP repo root (must contain taskfile.yaml and components/)." >&2
    exit 1
fi

# Preflight: is `task` on PATH?
if ! command -v task >/dev/null 2>&1; then
    echo "ERROR: 'task' not found on PATH." >&2
    echo "Install go-task (the CLP deps script installs it via pipx to /usr/local/bin)." >&2
    exit 1
fi

echo "task version: $(task --version)"

RESULTS=()

for t in "${tasks[@]}"; do
    bench_one "$t"
done

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo
echo
printf '%s\n' "========================================================================"
printf '%s\n' "SUMMARY"
printf '%s\n' "========================================================================"
printf '%-22s %8s %12s %14s %14s %14s\n' \
    "TASK" "DUR(s)" "PEAK_RSS_MiB" "MIN_AVAIL_MiB" "MAX_SWAP_MiB" "SWAP_DELTA_MiB"
printf '%-22s %8s %12s %14s %14s %14s\n' \
    "----" "-----" "----------" "-------------" "-------------" "--------------"

for r in "${RESULTS[@]}"; do
    IFS='|' read -r name status dur rss avail swap sdelta <<<"$r"
    if [ "$status" != "OK" ]; then
        printf '%-22s %8s %12s %14s %14s %14s\n' "$name" "FAIL" "-" "-" "-" "-"
        continue
    fi
    printf '%-22s %8s %12s %14s %14s %14s\n' \
        "$name" "$dur" "$rss" "$avail" "$swap" "$sdelta"
done

echo
echo "How to read this:"
echo "  PEAK_RSS        — largest single process-tree memory footprint during the task."
echo "                    A task with high PEAK_RSS is the one that drives your RAM ceiling."
echo "  MIN_AVAIL       — lowest system available memory. If it drops near zero, you're"
echo "                    close to the edge for this workload."
echo "  MAX_SWAP        — highest swap usage during the task. Any non-zero SWAP_DELTA"
echo "                    means you ran out of RAM and the kernel swapped — that task"
echo "                    (and any running concurrently) would run faster with more RAM."
echo
echo "Recommendation:"
echo "  For a dev server, take the largest PEAK_RSS across all tasks and add headroom"
echo "  for the IDE/editor + OS (~4-8 GiB). If any SWAP_DELTA > 0, the build was"
echo "  memory-starved — buy at least enough RAM to cover the max PEAK_RSS with margin."
echo "  If you want developers to build multiple components at once (e.g. core + webui"
echo "  in parallel), sum the top two PEAK_RSS values."

echo
echo "Finished: $(date)"