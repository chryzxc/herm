#!/bin/bash
# Build tests or run one CI shard: Scripts/test-shard.sh --build-only | <index> <count> [--skip-build]
# Whole suites are assigned greedily by test count, so `.serialized` suites stay intact.
set -euo pipefail
usage() {
    echo "Usage: $0 --build-only | <index> <count> [--skip-build]" >&2
    exit 2
}

case $# in
    1) [ "$1" = --build-only ] || usage ;;
    2) ;;
    3) [ "$3" = --skip-build ] || usage ;;
    *) usage ;;
esac

cd "$(dirname "$0")/.."
if [ "$#" -ne 3 ]; then
    . Scripts/appintents.sh
    reset_stale_metal_cache
    swift build --build-tests --disable-automatic-resolution
fi
[ "$#" -ne 1 ] || exit 0
index=$1
count=$2

run_tests() {
    # A native event loop can end the SwiftPM process with status zero mid-suite.
    swift test --skip-build --no-parallel --disable-automatic-resolution --filter "$1" 2>&1 |
        awk '{
            print
            fflush()
            if (/Test run with [1-9][0-9]* tests? (in [0-9]+ suites? )?passed after /) passed = 1
        } END {
            if (!passed) {
                print "No completed, passing Swift Testing run for this filter." > "/dev/stderr"
                exit 1
            }
        }'
}

# Keep session ownership checks independent of suites that post native window events.
isolation_suite=SessionConversationIsolationTests
if [ "$index" -eq 0 ]; then
    run_tests "^HermTests\.$isolation_suite/"
fi

suites=$(swift test list --skip-build --disable-automatic-resolution |
    awk -F/ -v isolate="$isolation_suite" '/^HermTests\./ {
        sub(/^HermTests\./, "", $1)
        if ($1 != isolate) print $1
    }' | sort | uniq -c | sort -k1,1nr -k2 |
    awk -v n="$count" -v i="$index" '{
        best = 0
        for (s = 1; s < n; s++) if (load[s] < load[best]) best = s
        load[best] += $1
        if (best == i) { printf "%s%s", sep, $2; sep = "|" }
    }')

[ -n "$suites" ] || { echo "shard $index/$count: no suites"; exit 0; }
echo "shard $index/$count: ${suites//|/ }"
# Shards give the speedup; tests inside one stay serial so main-actor UI deadlines hold.
run_tests "^HermTests\.($suites)/"
