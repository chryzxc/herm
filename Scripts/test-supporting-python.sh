#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
for suite in Scripts/test-simulator-{agent,bridge,devices,install,diagnostics}.py \
    Scripts/test-watch-task-source.py Sources/Herm/Resources/HermesPlugins/herm-simulator/test_plugin.py; do
    echo "$suite"
    output=$(python3 -B "$suite" 2>&1) || { printf '%s\n' "$output"; exit 1; }
    printf '%s\n' "$output"
    grep -Eq '^Ran [1-9][0-9]* tests? in ' <<< "$output" || exit 1
done
python3 -B Sources/Herm/Resources/HermesPlugins/herm/test_plugin.py | grep -x ok
