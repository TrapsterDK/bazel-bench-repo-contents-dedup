# Benchmark for devhusdk/bazel#51

[devhusdk/bazel#51](https://github.com/devhusdk/bazel/pull/51) makes the idle garbage collection of
the repo contents cache share the contents of identical read-only entries
(`--experimental_repo_contents_cache_read_only`). A fetch doesn't hash anything; the GC hashes only
entries whose file count and total size match another entry. This repository measures whether
fetches get slower and what the GC costs, on GitHub-hosted `ubuntu-latest` runners.

## Binaries

Both are built from source by the `build` job with `-c opt`, cached by SHA.

| | commit | contents |
|---|---|---|
| A | `b005aaf824` | `dx-9.4.0-dx29`, the base of #51 |
| B | `6f9a4d8540` | the head of #51 |

## Workloads

A repo rule extracts a local, uncompressed archive of random bytes:

- `large`: 20 files of 24 MiB (480 MiB), like a CUDA redistributable;
- `small`: 20,000 files of 16 KiB in 200 directories (320 MiB), like a source tree.

## Steps

Everything runs on a tmpfs, so the page cache and disk writeback don't hide the CPU cost. Each run
uses a fresh server, output user root, repo contents cache and repository cache:

- `first`: fetch the repo into the empty cache;
- `edit1`-`edit5`: append a comment to the rule's .bzl file and fetch again; each edit re-keys the
  repo, so each fetch stores another identical entry;
- `gc` (B only): one more fetch with `--repo_contents_cache_gc_idle_delay=0s`, then the time until
  the idle GC has linked all 6 entries to one shared copy and deleted the other copies (polled
  every 50 ms).

Every round runs each workload once per binary, alternating which binary goes first. The summary
reports the median per binary and the median of the per-round differences B - A. Raw results and
logs are uploaded as artifacts.

## Wait of the next command during an idle GC

`wait.sh` (dispatch with `bench: wait`) compares the previous head of #51 (A, `6f9a4d8540`), whose
GC can't be interrupted while it hashes and deletes, with the head (B, `f738d5cdfa`). Each run fills
a read-only cache with 6 identical entries of a workload and snapshots it. For each delay, it
restores the snapshot into a fresh server, runs a fetch with
`--repo_contents_cache_gc_idle_delay=0s` so that the idle GC starts sharing as the fetch ends, waits
for the delay, and times `bazel query //:BUILD.bazel`, which the server runs only once the idle GC
stops. `no GC running` times the same command without a GC. The summary reports the medians per
binary, the median of the per-round differences B - A, and the range of the 1-minute load average.
