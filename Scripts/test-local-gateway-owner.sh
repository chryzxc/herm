#!/bin/bash
# Exercise the already-built test bundle against a disposable stock gateway.
set -euo pipefail
if [[ $# == 2 && $1 == --runtime-bin && $2 == /* && -x $2/hermes && -x $2/python ]]; then
    runtime_bin=$2
    parent=${TMPDIR:-/tmp}
else
    [[ $# == 0 && ${GITHUB_ACTIONS:-} == true && ${RUNNER_OS:-} == macOS && -d ${RUNNER_TEMP:-} ]] || {
        echo 'Usage on macOS: bash Scripts/test-local-gateway-owner.sh --runtime-bin /path/to/venv/bin' >&2
        exit 1
    }
    runtime_bin=
    parent=$RUNNER_TEMP
fi
# A restored .build cache can hold stale bundles; the one just built is newest.
bundle=$(ls -td .build/debug/*.xctest 2>/dev/null | head -n 1)
[[ -n $bundle && -x $bundle/Contents/MacOS/$(basename "$bundle" .xctest) ]] || {
    echo 'Missing built test executable' >&2
    ls -ld .build/debug/*.xctest .build/debug/*.xctest/Contents/MacOS/* >&2 || :
    exit 1
}
umask 077
root=$(mktemp -d "${parent%/}/herm-owner.XXXXXXXX")
root=$(cd "$root" && pwd -P)
owner=
provider=
cleanup() {
    if [[ -n $owner ]]; then kill "$owner" 2>/dev/null || :; wait "$owner" 2>/dev/null || :; fi
    if [[ -n $provider ]]; then kill "$provider" 2>/dev/null || :; wait "$provider" 2>/dev/null || :; fi
    rm -rf -- "$root"
}
trap cleanup EXIT
mkdir "$root/home" "$root/home/.hermes"
if [[ -n $runtime_bin ]]; then
    bin=$runtime_bin
else
    # Hermes refuses wheel builds and pins its dependencies in uv.lock; install that.
    release=a6d60eda2aa6d0bf59189a79647ca8e35600a141
    git init -q "$root/src"
    git -C "$root/src" fetch -q --depth 1 https://github.com/NousResearch/hermes-agent.git "$release"
    git -C "$root/src" checkout -q FETCH_HEAD
    python3 -m pip install -q --disable-pip-version-check uv
    (cd "$root/src" && UV_PYTHON=$(command -v python3) python3 -m uv sync -q --frozen --extra web --extra messaging)
    bin=$root/src/.venv/bin
fi
"$bin/python" -B Tests/HermTests/Fixtures/local_gateway_provider.py "$root/provider-port" "$root/counts" &
provider=$!
# A fresh CI interpreter can take seconds on its first launch.
for ((i=0; i<600; i++)); do [[ -s $root/provider-port ]] && break; kill -0 "$provider"; sleep 0.1; done
port=$(<"$root/provider-port")
[[ $port =~ ^[0-9]+$ ]]
fixture=(env -i HOME="$root/home" HERMES_HOME="$root/home/.hermes" PATH="$bin:/usr/bin:/bin" PYTHONDONTWRITEBYTECODE=1 HERMES_DISABLE_LAZY_INSTALLS=1 OPENAI_BASE_URL="http://127.0.0.1:$port/v1" OPENAI_API_KEY=offline-fixture)
"${fixture[@]}" hermes profile create second --no-alias --no-skills
"${fixture[@]}" python - <<'PY'
import json, os
from pathlib import Path
from hermes_state import SessionDB
root = Path(os.environ['HERMES_HOME'])
for name, home in [('default', root), ('second', root/'profiles/second')]:
    (home/'config.yaml').write_text(json.dumps({
        'gateway': {'multiplex_profiles': True},
        'auxiliary': {'title_generation': {'enabled': False}},
        'approvals': {'mode': 'manual'},  # The fixture tests answering a card, not the guardian model.
        'model': {'provider': 'custom', 'default': 'fixture', 'base_url': os.environ['OPENAI_BASE_URL'],
                  'api_key': 'offline-fixture'},
    }))
    db = SessionDB(db_path=home/'state.db')
    sid = 'seed-' + name
    db.create_session(sid, 'cli')
    db.append_message(sid, 'user', 'fixture')
    db.close()
PY
"${fixture[@]}" python -m gateway.run >"$root/owner.log" 2>&1 &
owner=$!
ready=false
for ((i=0; i<120; i++)); do
    kill -0 "$owner" || { cat "$root/owner.log" >&2; exit 1; }
    if "${fixture[@]}" hermes -p default gateway attach --json --timeout 2 >/dev/null 2>&1; then ready=true; break; fi
    sleep 1
done
[[ $ready == true ]] || { cat "$root/owner.log" >&2; exit 1; }
export HERM_TEST_OWNER_ISOLATED=yes HERM_TEST_OWNER_ROOT="$root" HERM_TEST_OWNER_HOME="$root/home"
export HERM_TEST_OWNER_HERMES_HOME="$root/home/.hermes" HERM_TEST_OWNER_BIN="$bin" HERM_TEST_OWNER_PROFILE=default
export HERM_TEST_OWNER_EXPECTED_PROFILE_ID="$root/home/.hermes"
check_group() {
    local filter=$1 name
    shift
    swift test --skip-build --no-parallel --disable-automatic-resolution --filter "$filter" 2>&1 | tee "$root/test.log"
    for name in "$@"; do grep -Eq "${name}\\(\\) passed" "$root/test.log"; done
    if grep -Eiq 'skipped|no matching' "$root/test.log"; then return 1; fi
}
check_group 'GatewayConnectionTests/(localNativeOwnerAvoidsLegacyLaunch|ordinaryLocalMultiProfileWorkflow|nativeOwnerAbsentAllowsLegacyEntryFromHTTPAndRPC|nativeRefusalDoesNotFallback|nativeHistoryReadsUseFreshOwnerGrantsAndDoNotFallbackOnDenial)' \
    localNativeOwnerAvoidsLegacyLaunch ordinaryLocalMultiProfileWorkflow nativeOwnerAbsentAllowsLegacyEntryFromHTTPAndRPC nativeRefusalDoesNotFallback nativeHistoryReadsUseFreshOwnerGrantsAndDoNotFallbackOnDenial
check_group 'HermesControlTransportTests/(nativeAuthorizedHistoryProjection|archivedSessionsDoNotCountLivePinsTowardsTheArchiveTotal|artifactSessionIndexPagesPastSidebarLimitAcrossProfiles)|AllBotSessionsParsingTests' \
    nativeAuthorizedHistoryProjection archivedSessionsDoNotCountLivePinsTowardsTheArchiveTotal artifactSessionIndexPagesPastSidebarLimitAcrossProfiles
grep -Fq "Test Suite 'AllBotSessionsParsingTests' passed" "$root/test.log"
for test in testRowsKeepOwningProfileAndSkipFeedsAndDuplicates testFailedScanIsNotAnEmptyList; do
    grep -Eq "Test Case .*AllBotSessionsParsingTests[. ]${test}.* passed" "$root/test.log"
done
grep -Fxq '{"turns": 1, "answers": 1, "approvals": 1, "denials": 1, "dm_start": 1, "dm_finish": 1, "dm_child": 1}' "$root/counts"
check_group 'ConversationApprovalTests/(nativeDispatchReconcilesOnlyItsOriginAndExactHandle|nativeDispatchWithoutOriginProfileReadsOnlyTheAttachedScope|resolvedCardDoesNotLeakAcrossProfiles|controlApprovalWithoutRecordRejectsMalformedAcknowledgment)' \
    nativeDispatchReconcilesOnlyItsOriginAndExactHandle nativeDispatchWithoutOriginProfileReadsOnlyTheAttachedScope resolvedCardDoesNotLeakAcrossProfiles controlApprovalWithoutRecordRejectsMalformedAcknowledgment
kill -0 "$owner"
