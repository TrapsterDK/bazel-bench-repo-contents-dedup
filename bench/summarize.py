"""Summarizes results.tsv files of bench.sh as Markdown."""

import collections
import csv
import statistics
import sys

runs = collections.defaultdict(dict)
failed = []
for path in sys.argv[1:]:
    with open(path) as f:
        for row in csv.DictReader(f, delimiter="\t"):
            key = (row["shard"], row["round"], row["workload"], row["variant"])
            if row["rc"] != "0":
                failed.append(key + (row["step"],))
            runs[key][row["step"]] = (float(row["wall_s"]), int(row["cache_bytes"]))


def edit(steps):
    return statistics.median(steps[f"edit{i}"][0] for i in range(1, 6))


print("| workload | step | A median (s) | B median (s) | median of B - A per round (s) | rounds |")
print("|---|---|---|---|---|---|")
for workload in ("large", "small"):
    rounds = sorted(
        (s, r) for (s, r, w, v) in runs if w == workload and v == "A" and (s, r, w, "B") in runs
    )
    for step, value in (("first fetch", lambda st: st["first"][0]), ("re-fetch after edit", edit)):
        a = [value(runs[(s, r, workload, "A")]) for s, r in rounds]
        b = [value(runs[(s, r, workload, "B")]) for s, r in rounds]
        diff = statistics.median(y - x for x, y in zip(a, b))
        print(
            f"| {workload} | {step} | {statistics.median(a):.3f} | {statistics.median(b):.3f}"
            f" | {diff:+.3f} | {len(rounds)} |"
        )

print()
print("| workload | A cache bytes after 6 fetches | B before GC | B after GC | B idle GC (s), median (min-max) |")
print("|---|---|---|---|---|")
for workload in ("large", "small"):
    a = [st for (s, r, w, v), st in runs.items() if w == workload and v == "A"]
    b = [st for (s, r, w, v), st in runs.items() if w == workload and v == "B" and "gc" in st]
    gc = [st["gc"][0] for st in b]
    print(
        f"| {workload} | {int(statistics.median(st['edit5'][1] for st in a)):,}"
        f" | {int(statistics.median(st['edit5'][1] for st in b)):,}"
        f" | {int(statistics.median(st['gc'][1] for st in b)):,}"
        f" | {statistics.median(gc):.2f} ({min(gc):.2f}-{max(gc):.2f}) |"
    )

if failed:
    print()
    print("Failed steps (shard, round, workload, variant, step): " + ", ".join(map(str, failed)))
