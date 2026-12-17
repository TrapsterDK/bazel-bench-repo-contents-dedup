#!/usr/bin/env bash
# Times repo fetches into a read-only repo contents cache with Bazel binaries A and B
# (see README.md) on one runner.
#
# Usage: bench.sh BINDIR OUTDIR SHARD ROUNDS
#   BINDIR  contains A/bazel and B/bazel
#   OUTDIR  receives results.tsv and logs
#   SHARD   index of this job, used to alternate the binary order
#   ROUNDS  rounds to run; a round runs every workload once per binary
#
# Everything lives on the tmpfs BENCH_ROOT. Each run starts a fresh server on a fresh output user
# root, repo contents cache and repository cache, then:
#   first   fetches the repo into the empty cache
#   edit    appends a comment to the repo rule's .bzl file and fetches again, 5 times: each edit
#           re-keys the repo, so each fetch stores a new, identical entry
#   gc      (B only) runs one more fetch with --repo_contents_cache_gc_idle_delay=0s and times
#           until the idle GC has made all 6 entries share one copy and deleted the others
set -u

BINDIR=$1 OUT=$2 SHARD=$3 ROUNDS=$4
ROOT=${BENCH_ROOT:-/mnt/bench}
HERE=$(cd "$(dirname "$0")" && pwd)
VARIANTS=(A B)
WORKLOADS=(large small)
mkdir -p "$OUT/logs"
RES=$OUT/results.tsv
[[ -f "$RES" ]] || printf 'shard\tround\tworkload\tvariant\tstep\trc\twall_s\tcache_bytes\n' > "$RES"

# The archives: "large" has 20 files of 24 MiB, like a CUDA redistributable; "small" has 20,000
# files of 16 KiB in 200 directories, like a source tree. Random bytes, so that nothing compresses
# or deduplicates below the cache.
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

record() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$SHARD" "$@" >> "$RES"; }

# run ROUND WORKLOAD VARIANT
run() {
  local r=$1 w=$2 v=$3
  local R="$ROOT/run" ws="$ROOT/ws-$w" log="$OUT/logs/${SHARD}_${r}_${w}_${v}.log"
  rm -rf "$R" && mkdir -p "$R"
  cp "$ws/big.bzl.base" "$ws/big.bzl"
  local flags=(--repo_contents_cache="$R/rcc" --repository_cache="$R/rc"
    --experimental_repo_contents_cache_read_only --lockfile_mode=off --color=no --curses=no)
  local bz=("$BINDIR/$v/bazel" --ignore_all_rc_files --output_user_root="$R/our")
  cd "$ws"
  "${bz[@]}" version >> "$log" 2>&1
  local t0 t1 rc
  t0=$(now); "${bz[@]}" fetch "${flags[@]}" --repo=@big >> "$log" 2>&1; rc=$?; t1=$(now)
  record "$r" "$w" "$v" first "$rc" "$(elapsed "$t0" "$t1")" "$(du -sb "$R/rcc" | cut -f1)"
  for i in 1 2 3 4 5; do
    echo "# edit $i" >> big.bzl
    t0=$(now); "${bz[@]}" fetch "${flags[@]}" --repo=@big >> "$log" 2>&1; rc=$?; t1=$(now)
    record "$r" "$w" "$v" "edit$i" "$rc" "$(elapsed "$t0" "$t1")" "$(du -sb "$R/rcc" | cut -f1)"
  done
  if [[ $v == B ]]; then
    "${bz[@]}" fetch "${flags[@]}" --repo=@big --repo_contents_cache_gc_idle_delay=0s >> "$log" 2>&1
    t0=$(now); rc=1
    for _ in $(seq 2400); do
      if [[ $(find "$R/rcc/_shared" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l) == 1 &&
            $(find "$R/rcc" -mindepth 3 -maxdepth 3 -type l | wc -l) == 6 &&
            -z $(find "$R/rcc/v2/_trash" -mindepth 1 -maxdepth 1 2>/dev/null) ]]; then
        rc=0; break
      fi
      sleep 0.05
    done
    t1=$(now)
    record "$r" "$w" "$v" gc "$rc" "$(elapsed "$t0" "$t1")" "$(du -sb "$R/rcc" | cut -f1)"
  fi
  "${bz[@]}" shutdown >> "$log" 2>&1
  find "$R/rcc" "$R/our" -type d -exec chmod u+w {} + 2>/dev/null
  rm -rf "$R"
  cd "$HERE"
}

for w in "${WORKLOADS[@]}"; do make_workload "$w"; done
for ((r = 0; r < ROUNDS; r++)); do
  if (((SHARD + r) % 2)); then order=(B A); else order=(A B); fi
  for w in "${WORKLOADS[@]}"; do
    for v in "${order[@]}"; do run "$r" "$w" "$v"; done
  done
done
