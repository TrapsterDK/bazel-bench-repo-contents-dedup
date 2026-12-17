"""Summarizes results.tsv files of wait.sh as Markdown."""

import collections
import csv
import statistics
import sys

waits = {}
loads = []
failed = []
for path in sys.argv[1:]:
    with open(path) as f:
        for row in csv.DictReader(f, delimiter="\t"):
            key = (row["workload"], row["delay"], row["shard"], row["round"], row["variant"])
            if row["rc"] != "0":
                failed.append(key)
            waits[key] = float(row["wall_s"])
            loads.append(float(row["load1"]))

print("| workload | `bazel query` issued | A median (s) | B median (s) | median of B - A per round (s) | B - A min / max (s) | rounds |")
print("|---|---|---|---|---|---|---|")
by_delay = collections.defaultdict(set)
for w, d, s, r, v in waits:
    by_delay[(w, d)].add((s, r))
for w in ("small", "large"):
    delays = sorted({d for (ww, d) in by_delay if ww == w}, key=lambda d: -1 if d == "idle" else float(d))
    for d in delays:
        rounds = sorted(sr for sr in by_delay[(w, d)] if (w, d) + sr + ("A",) in waits and (w, d) + sr + ("B",) in waits)
        a = [waits[(w, d) + sr + ("A",)] for sr in rounds]
        b = [waits[(w, d) + sr + ("B",)] for sr in rounds]
        diffs = [y - x for x, y in zip(a, b)]
        when = "no GC running" if d == "idle" else f"{d} s into the GC"
        print(
            f"| {w} | {when} | {statistics.median(a):.3f} | {statistics.median(b):.3f}"
            f" | {statistics.median(diffs):+.3f} | {min(diffs):+.3f} / {max(diffs):+.3f} | {len(rounds)} |"
        )

print()
print(f"1-minute load average during the runs: {min(loads):.2f}-{max(loads):.2f}")
if failed:
    print()
    print("Failed (workload, delay, shard, round, variant): " + ", ".join(map(str, failed)))
