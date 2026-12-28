#!/bin/sh
# Data layer timings (milliseconds) on 100, 1000 and 10000 synthetic records. Release build, this Mac.
# Each size runs in its own process so the memory figure is its own.
set -eu
cd "$(dirname "$0")/.."
scratch="${SCRATCH:-/tmp/fubiao-bench-build}"
run() { swift test -c release -Xswiftc -enable-testing --scratch-path "$scratch" --filter BenchmarkTests "$@"; }
swift build -c release -Xswiftc -enable-testing --scratch-path "$scratch" --build-tests >/dev/null
for count in ${1:-100 1000 10000}; do
    FUBIAO_BENCH=$count run --skip-build 2>&1 | grep -E '^BENCH|error' || { echo "benchmark $count failed" >&2; exit 1; }
done
