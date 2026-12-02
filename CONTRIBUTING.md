# Contributing to Herm

Herm is a native macOS Swift package. Hermes remains the
authoritative owner of agent/runtime state; local repository, terminal, and
integration features must preserve that boundary.

## Prerequisites

- macOS 14 or newer
- Xcode with Swift 6 and the `swift-format` tool (`xcrun --find swift-format`)
- A working Hermes installation for manual runtime checks

## Local loop

Run the complete required check from the repository root:

```sh
make check
```

Start iteration with `make guard`. It runs strict Swift syntax/style lint, the
button sizing contract, the product naming contract, the color contract and its self-tests, the performance contract (`make perf-contract`: no unbudgeted perpetual motion, per-call formatters, tolerance-free repeating timers or growth in god-model observation), and Git's conflict-marker/whitespace check.
It needs no model calls, network, app launch, or Swift build. Fix its file/line
diagnostics before asking for AI review; reserve review for behavior, ownership,
concurrency, and UI decisions. These checks do not replace focused tests.

The shared `.swift-format` configuration uses four-space indentation and a
120-column line length. `make format` fixes mechanical formatting; remaining
lint findings need source changes. Lint warnings fail locally and in CI; there
is no legacy lint baseline to grow.

Individual commands are available when iterating:

```sh
make test          # unit/model/transport tests
make build-release # production compilation
make guard         # strict lint + color contract + conflict/whitespace checks
make lint          # strict formatter check, no edits
make format        # explicitly rewrite Swift formatting
make smoke-contract # launcher syntax + UI accessibility contract
make run           # build/sign/launch the debug app bundle
make package       # produce dist/Herm.dmg
```

The debug launcher is `Scripts/run-debug-app.sh`. Do not use `swift run` for
manual menu-bar focus testing. `make package VERSION=1.2.3` creates the
versioned release DMG.

## CI and releases

CI (`.github/workflows/ci.yml`) runs on every pull request and push to `main`.
`guard` (`make guard` and launcher syntax) and one `test` job run in parallel on every
run. The test job builds once, then runs three shards as separate serial steps.
Each shard checks the Swift Testing completion summary so a native window closing
the test host early fails CI.
See the `Build tests` and `Test shard` step timings in Actions; runner queue delay
is separate from those timings. Pushes to `main` also run `release-build`. PRs skip the release build, so
run `make build-release` locally for changes that may fail only under
optimization. The `verify` job passes only when every job that ran passed, and
it is the required check on `main`.
A newer push to a pull request cancels its older run. Every `main` commit keeps
its own run so releases can use the check for the exact tagged commit.

`.github/workflows/release-dmg.yml` publishes two channels:

- **Nightly**: each green CI run on `main` replaces `Herm.dmg` on the rolling
  `nightly` pre-release. Use it to test the latest `main`. Herm's updater
  checks this tag only from installed nightly builds; stable builds stay on stable.
- **Stable**: `.github/workflows/release-please.yml` keeps a
  `chore: release X.Y.Z` pull request open after each green CI run on `main`.
  It picks the version from Conventional Commits (`fix:` patch, `feat:` minor)
  and writes `CHANGELOG.md`. Merging that PR tags `vX.Y.Z`, creates the release,
  and attaches `Herm.dmg`. To release by hand instead, push a tag
  (`git tag v1.2.3 && git push origin v1.2.3`) or run the DMG workflow with a
  version. Either way it packages only a commit whose CI already passed.

On `main`, `release-build` stages the unsigned app, including SwiftPM resources
and App Intents metadata, as the `herm-release-app` artifact. Packaging downloads
it from the passing CI run for the exact source commit, adds the Desktop plugin
host, then stamps, signs, and verifies the DMG. Older commits or expired artifacts
fall back to compiling from source. To recover a release after changing the
workflow, start a new dispatch from `main` with the existing version and tag as
`source_ref`. Rerunning the old workflow retains its old job settings.

Both channels publish `Herm.dmg.sig`, an Ed25519 signature over the complete DMG.
`HERM_UPDATE_PRIVATE_KEY` is an Actions secret; its public key is pinned as
`HermUpdatePublicKey` in `Sources/Herm/Info.plist`. Releases fail before publishing
if the secret is missing or does not match that key. The private key is also stored
in the maintainer's login Keychain under `io.github.chryzxc.Herm.update-signing`.
Keep that Keychain safe: losing the signing key requires a manual bootstrap for
ad-hoc users. Never put private keys in source, shell arguments or logs.

To configure the secret from the original signing Mac, run
`swift Scripts/sign-update.swift setup chryzxc/herm` after `gh auth login`.
The script reuses the Keychain key, refuses to replace the secret with a different
key, and prints only the public key. CI runs `swift Scripts/sign-update.swift sign
dist/Herm.dmg` after packaging. Developer ID signing can be added separately through
the packaging script's existing `HERM_CODESIGN_IDENTITY`; installed Developer ID
builds continue to enforce their Apple publisher even if an archive signature exists.

## Before opening a PR

1. Add or update focused tests for behavior changes.
2. Run `make check` and record any environment-only limitation.
3. Perform a manual wide/narrow popover check for UI changes.
4. Verify pending, unavailable, stale, failure, and confirmation states.
5. Update `README.md` and `DESIGN.md` when user-visible behavior changes.
6. Keep privacy, persistence, capability, and architecture changes in separate
   reviewable commits.

For parity surfaces, document the source of truth and lifecycle explicitly:
Hermes owns agent/runtime state; local Git/GitHub and Apple integrations own only
their declared projections. Every mutation must state whether it is confirmed,
whether it affects the active session or only subsequent sessions, and what the
user sees when the capability is unavailable, denied, malformed, or stale.
Inventories do not imply mutation authority. Skills, plugins, MCP server
management, provider setup, and third-party MCP invocation remain unavailable
unless the installed Hermes contract is verified. An update requires an explicit
confirmation and a Hermes restart for new sessions; recovery guidance is
copy-only unless a named action is implemented.

Never add a second durable store for Hermes sessions, agents, Kanban records,
external issues, repository state, or terminal output. Provider mutations must
be capability-gated, typed, explicitly confirmed, and covered by tests.

## Test selection

Use Swift Testing or XCTest filters during iteration, for example:

```sh
swift test --disable-automatic-resolution --filter RepositoryCodeWorkspaceTests
swift test --disable-automatic-resolution --filter HermesCapabilityServiceTests
```

For a full local run, use `make test`; `make check` also runs the full suite.
The full suite is required before merge. Network and live third-party accounts
must not be required by tests; use deterministic fixtures and test doubles.

## Manual smoke check

After `make run`, verify launch, global shortcut, session restoration, prompt
streaming, clarification/approval actions, repository Changes, capability
refresh, and the narrow-screen Ask/Control transition. For terminal or
integration work, additionally verify that session/project switches cannot
route an action to the previous context and that unavailable providers fail
closed.

Button layout changes follow [the sizing contract](docs/button-sizing.md).
`make button-contract` catches label overrides; `DockButtonSizingTests` compares
rendered heights and writes theme reference images. Review those images rather
than relying on build success as evidence of visual consistency.
