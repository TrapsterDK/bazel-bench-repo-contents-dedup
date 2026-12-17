#!/usr/bin/env bash
# Times how long the next command waits for the idle GC of the repo contents cache, with Bazel
# binaries A and B (see README.md) on one runner.
#
# Usage: wait.sh BINDIR OUTDIR SHARD ROUNDS
#
# Each run fills a fresh read-only repo contents cache with 6 identical entries of a workload (one
# fetch, then 5 edits to the rule's .bzl file), and snapshots it. Then, for each delay, it restores
# the snapshot, starts a fresh server with a fetch that sets --repo_contents_cache_gc_idle_delay=0s,
# so that the idle GC starts sharing the entries as the fetch ends, waits for the delay and times
# `bazel query //:BUILD.bazel`, which the server runs only once the idle task stops. `idle` times
# the same command while no GC runs.
set -u

BINDIR=$1 OUT=$2 SHARD=$3 ROUNDS=$4
ROOT=${BENCH_ROOT:-/mnt/bench}
HERE=$(cd "$(dirname "$0")" && pwd)
VARIANTS=(A B)
WORKLOADS=(small large)
DELAYS=(0.1 0.3 0.6 1.0 1.5 2.5)
mkdir -p "$OUT/logs"
RES=$OUT/results.tsv
[[ -f "$RES" ]] || printf 'shard\tround\tworkload\tvariant\tdelay\trc\twall_s\tload1\n' > "$RES"

make_workload() {
  local w=$1 dir="$ROOT/data/$w"
  [[ -f "$dir.tar" ]] && return
  rm -rf "$dir" && mkdir -p "$dir"
  case $w in
    large) for i in $(seq -w 1 20); do head -c $((24 << 20)) /dev/urandom > "$dir/lib$i.so"; done ;;
    small) for d in $(seq -w 1 200); do
             mkdir -p "$dir/src$d"
             head -c $((100 * 16384)) /dev/urandom | split -b 16384 -a 3 -d - "$dir/src$d/f"
           done ;;
  esac
  chmod -R a+rX,go-w "$dir"
  tar -C "$dir" -cf "$dir.tar" . && rm -rf "$dir"
  local ws="$ROOT/ws-$w"
  mkdir -p "$ws"
  printf 'big = use_repo_rule("//:big.bzl", "big")\nbig(name = "big", archive = "%s")\n' \
    "$dir.tar" > "$ws/MODULE.bazel"
  : > "$ws/BUILD.bazel"
  cp "$HERE/big.bzl" "$ws/big.bzl.base"
}

now() { echo "$EPOCHREALTIME"; }
elapsed() { python3 -c 'import sys; print(f"{float(sys.argv[2]) - float(sys.argv[1]):.3f}")' "$1" "$2"; }
record() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$SHARD" "$@" "$(cut -d' ' -f1 /proc/loadavg)" >> "$RES"; }
wipe() { [[ -e $1 ]] && find "$1" -type d -exec chmod u+w {} + 2>/dev/null; rm -rf "$1"; }

# run ROUND WORKLOAD VARIANT
run() {
  local r=$1 w=$2 v=$3
  local R="$ROOT/run" ws="$ROOT/ws-$w" log="$OUT/logs/${SHARD}_${r}_${w}_${v}.log"
  wipe "$R"; mkdir -p "$R"
  cp "$ws/big.bzl.base" "$ws/big.bzl"
  local flags=(--repo_contents_cache="$R/rcc" --repository_cache="$R/rc"
    --experimental_repo_contents_cache_read_only --lockfile_mode=off --color=no --curses=no)
  local bz=("$BINDIR/$v/bazel" --ignore_all_rc_files --output_user_root="$R/our")
  cd "$ws"
  "${bz[@]}" fetch "${flags[@]}" --repo=@big >> "$log" 2>&1
  for i in 1 2 3 4 5; do
    echo "# edit $i" >> big.bzl
    "${bz[@]}" fetch "${flags[@]}" --repo=@big >> "$log" 2>&1
  done
  "${bz[@]}" shutdown >> "$log" 2>&1
  cp -a "$R/rcc" "$R/snap"
  local t0 t1 rc
  "${bz[@]}" fetch "${flags[@]}" --repo=@big >> "$log" 2>&1
  t0=$(now); "${bz[@]}" query "${flags[@]}" //:BUILD.bazel >> "$log" 2>&1; rc=$?; t1=$(now)
  record "$r" "$w" "$v" idle "$rc" "$(elapsed "$t0" "$t1")"
  for d in "${DELAYS[@]}"; do
    "${bz[@]}" shutdown >> "$log" 2>&1
    wipe "$R/rcc"; cp -a "$R/snap" "$R/rcc"
    "${bz[@]}" fetch "${flags[@]}" --repo=@big --repo_contents_cache_gc_idle_delay=0s >> "$log" 2>&1
    sleep "$d"
    t0=$(now); "${bz[@]}" query "${flags[@]}" //:BUILD.bazel >> "$log" 2>&1; rc=$?; t1=$(now)
    record "$r" "$w" "$v" "$d" "$rc" "$(elapsed "$t0" "$t1")"
  done
  "${bz[@]}" shutdown >> "$log" 2>&1
  wipe "$R"
  cd "$HERE"
}

for w in "${WORKLOADS[@]}"; do make_workload "$w"; done
for ((r = 0; r < ROUNDS; r++)); do
  if (((SHARD + r) % 2)); then order=(B A); else order=(A B); fi
  for w in "${WORKLOADS[@]}"; do
    for v in "${order[@]}"; do run "$r" "$w" "$v"; done
  done
done
