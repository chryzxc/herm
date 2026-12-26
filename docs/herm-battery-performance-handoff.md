# Herm battery and animation performance handoff

**25 December 2026 · macOS 14+ · Swift 6 · [Verified main at 3f98b888](https://github.com/chryzxc/herm/commit/3f98b888b3271ad2c14d3783d597973c2b58e16b)**

## Objective

Make Herm fast and fluid on a MacBook while lowering idle and active energy use. **Keep visible animations working on battery and in Low Power Mode.** Prioritize eliminating redundant reads, wakeups, layout and main-thread work. Preserve scrolling, hover, transitions, panel expansion, working faces, rings, the notch, Office and the pet.

This handoff records the audit at `3f98b888`. The implementation sequence below describes the findings at that revision. Subsequent changes address worker clocks, resize motion, polling, attachment staging and transcript rendering. Use the pass criteria to check for regressions. The controlled Release comparison remains open.

## Before editing

- Confirm the current GitHub main revision and local working state. If main advanced, compare it with `3f98b888` and recheck affected findings. Preserve local edits.
- Follow `AGENTS.md`, `ARCHITECTURE.md`, `STANDARDS.md` and `CONTRIBUTING.md`. Query the local graph first when present. Read the relevant `DESIGN.md` sections before UI changes. Update design and README documentation for visible behavior changes.
- Work in the Herm client only. Hermes Agent owns runtime state. Keep transport and process launches in `HermesRuntime/`. Use transient caches scoped to the correct session, gateway and profile. Keep secrets, raw process arguments, real profile names and user content out of diagnostics and fixtures.
- Avoid relaunching Herm or interrupting live agents. No full suite, packaging, commit or push unless requested. Source paths below are relative to `Sources/Herm/`. Tests live in `Tests/HermTests/`.

## Preserve the recent improvements

The [five commits since the first audit](https://github.com/chryzxc/herm/compare/8450fe61...3f98b888) introduced equatable worker rows, recorded chat faces, scroll-aware worker updates, gateway compatibility and floating-chat fixes.

- Keep the shared 36-frame expression strips, authored 15 fps playback and bounded cache. Unnamed workers share a strip. Recorded faces currently lack pointer tracking. Preserve existing interactive faces elsewhere.
- Keep individual row invalidation, the two-second maximum hold for worker-only changes during scroll and immediate reply and tool updates. Minimized chat must stay minimized during an ongoing reply.
- Preserve ID-first worker matching, unique legacy assignment fallback, session-scoped gateway fallback, prompt delivery, final reply ordering, reconnect behavior and the independent socket heartbeat.
- Honor Reduce Motion and intentionally still skins. A visible window can be unfocused. Avoid global frame-rate cuts, removing effects or using focus alone to suppress rendering.

## Implementation sequence

### 1. Stop clocks for finished workers

**Reproduced.** `Conversation/DockModel+Agents.swift` normalizes cancelled, aborted and interrupted states to `interrupted`. `Conversation/DockModels.swift` still returns true from `HermesSubagent.isRunning` for that value. The card says “Stopped” while elapsed time and the shared lane can keep advancing.

First add a failing test with a known start and an end 20 seconds later. Align terminal-state classification across the model, `Conversation/TurnActivityVisuals.swift` and the folded worker list in `Conversation/ConversationComponents.swift`. Use a reported duration or actual timestamps. Leave elapsed time absent when unknown.

**Pass when** all three inputs settle at 20 seconds, the stopped card leaves live-only results, an active peer keeps moving and the group clock stops after the last peer finishes. Include missing timestamps and completed, failed and running controls.

### 2. Keep visible motion continuous while resizing

**Reproduced at the layer level.** `DesignSystem/DockWorkspaceSplit.swift` publishes the drag state. `Bots/BotExpressionLoop.swift` removes the animation and reinstalls it at a fixed phase. Power-mode changes preserved loop timing across all eight simulated power, focus and Low Power Mode combinations.

Keep fixed-size cached layers playing during a drag. Update geometry separately and preserve elapsed phase if replacement is necessary. Check `DesignSystem/DockLayerMotion.swift`, `Bots/BotStatusMotion.swift`, `Bots/BotAvatar.swift` and `Conversation/DockSupplementaryViews.swift` for similar pauses. Avoid building a missing strip for a hidden host or Reduce Motion. If cold rendering causes measurable hitches, show the existing still and prepare visible distinct faces in small main-actor batches.

**Pass when** a long drag, collapse, reveal and power switch cause no visible freeze or restart. Test a visible unfocused notch alongside an active workspace. Keep hidden-host and accessibility behavior intact.

### 3. Reduce quota discovery and subprocess waits

**Start here for idle energy.** An unchanged scheduled refresh can select nine readers. Trace `EdgeDock/EdgeDockController.swift`, `ControlCenter/ControlCenterModel+Providers.swift` and `Quota/AntigravityQuotaService.swift`. Reuse one ephemeral discovery result per refresh, coalesce equivalent concurrent reads and back off absent providers with bounded retries. Preserve explicit refresh, relevant post-turn checks, external usage detection, stale status and quota alerts.

Separately, `HermesRuntime/HermesLocalProcess.swift` can sleep 10 ms after productive 8 KiB reads. Drain both streams in bounded fair batches. Wait on readiness, exit, timeout or cancellation when idle. Retain output limits, EOF handling, cleanup and separate diagnostics.

**Pass when** duplicate discovery falls, idle processes do not spin and outputs match byte for byte. Cover empty, large and interleaved stdout/stderr, early exit, delayed EOF, timeout, cancellation and output limits.

### 4. Coordinate roster and sidebar work

The notch can request a 15-second refresh while the session rail asks for a 30-second minimum on battery or remote connections. An expanded sidebar can revisit every profile ten seconds after each pass. Inspect `Bots/BotService.swift`, `Conversation/DockModel+Agents.swift`, `Conversation/SessionNavQueue.swift`, `EdgeDock/EdgeDockController.swift` and `HermesRuntime/HermesControlTransport.swift`.

Enforce routine intervals at the shared owner. Invalidate targeted profiles on prompt revisions, relevant events and reconnects. Retain immediate user actions and bounded checks for silent gateways. A generic roster response cannot establish that a profile has no pending approvals.

**Pass when** one- and ten-profile replays show fewer requests with no delayed, missed, duplicate or cross-profile approvals. Include local, remote and event-silent gateways.

### 5. Keep expensive work away from input and scrolling

| Area | Proposed change | Regression check |
| --- | --- | --- |
| Worker history | In `Conversation/DockModel+Presentation.swift`, skip building `displayedSubagents` only when no reported ID, goal, management action or matching stored spawn ID can link a worker. Check transcript eligibility before scheduling a worker hold in `Conversation/ConversationTranscriptSource.swift`. | Compare linked and unrelated calls, overlapping live and historical workers, ambiguous goals, stop/steer/continue and session switches. Measure both paths. |
| Attachments | In `Conversation/DockModel+Attachments.swift`, `Bots/GroupChat.swift` and `Conversation/SavedPromptLibrary.swift`, keep UI-owned capture on the main actor and move conversion, bounded reads and atomic staging off it. Retain existing PNG bytes. | Immediate Send awaits the same operation. Preserve fidelity, ordering, scoped access, destination checks and cleanup after cancellation, room switch or failure. |
| Plans | The rail and inventory cache both use two seconds. In `SessionWorkspace/SessionPullRequestRail.swift` and `Plans/PlanFileCache.swift`, share inventory by root using the watcher approach in `Repository/RepositoryWatchService.swift`. Retain slow reconciliation. | No repeated full walks between backstops on unchanged roots. Test a missing root appearing, atomic saves, rename, deletion and linked files outside the root. |

### 6. Measure hidden work before changing it

Count per-host callbacks for the retained notch and per-session presentation flushes in `Conversation/DockModel+Events.swift` and `Conversation/StreamingText.swift`. With four streaming chats, keep one visible and open a second viewer mid-reply. Defer layout only when no consumer needs it. Preserve final text, tool order, voice, notifications and split-reply behavior. Hide mid-code-block and complete before reveal.

Then profile Office music polling, opt-in simulator status, watched PRs, crowded Office scenes and terminal bursts separately. Preserve active playback, simulator sessions, review updates and terminal input. Apply changes only where traces show unnecessary work.

## Evidence and measurement limits

These are synthetic, isolated timings on AC. The alternatives were tested outside the repository. They do not establish whole-app FPS or battery savings.

| Workload | Observed | Interpretation |
| --- | --- | --- |
| 20 unrelated calls, 500 saved workers | 462.8 µs per lookup on updated main, 7.2 µs with early return | Same results across 120 synthetic cases. Verify the linked path separately. |
| Six distinct 26-point faces at 2× after priming | 3.43–6.45 ms to prepare, 0.0024–0.0040 ms for six cache hits | Debug renderer only. Excludes compositing and layout. |
| 256 KiB stdout, empty stderr | 1,171 ms vs 109.4 ms in the second comparison | Skipping sleeps after progress helped this case. Empty output was slightly slower. |
| 4K PNG encoding | 68.65 ms median | Conversion alone can block several frame intervals on the main actor. |
| Inventory of 1,000 empty Markdown files | 14.59 ms median per walk | Background filesystem work, excluding parsing and UI. |

## Verification and delivery

At the audited revision, `make guard` and 144 focused tests across 12 suites passed. Those checks predate any implementation. Add regression coverage for each change. Run the relevant filtered suites and `make guard` before review. The prior test host needed SwiftPM's native build system because the default shader build lacked the Metal toolchain.

```sh
swift test --build-system native --disable-automatic-resolution --jobs 2 --no-parallel \
  --filter 'LiveActivityRecordTests|TurnActivityVisualTests|ConversationTranscriptSourceTests|DockMotionPowerTests|DockLayerMotionTests|SidebarSplitLayoutTests'
make guard
```

For other changes select the relevant suites from `BatteryEfficiencyTests`, `GatewayInventoryRefreshTests`, `AntigravityQuotaServiceTests`, `HermesLocalProcessTests`, `StreamingPerformanceTests`, `AttachmentOwnershipTests`, `AttachmentPayloadTests` and `SessionPlansTests`.

**Release comparison still needed.** The prior test host had no usable display for a live trace. Compare matched Release builds on the same Mac, brightness, display rate, theme, gateway workload and thermal conditions. Alternate baseline and candidate at least three times each on AC, battery and battery with Low Power Mode. Use ten-minute idle runs to cover slow refreshes. Exclude builds and indexing.

1. Measure CPU time, wakeups, GPU activity, helpers, RPCs, disk access and energy impact. Separate Herm, WindowServer, browser helpers and Hermes Agent. Check total system impact too.
2. In a separate pass, measure animation hitches, p95/p99 frame and input latency, first visible text and approval latency. Use Herm's recorder for diagnosis only. Its display link affects idle measurements.
3. Report the revision, files changed, test results, before/after metrics, animation checks and remaining uncertainty. Keep changes that improve the intended metric beyond normal variation without visible motion loss or correctness regressions. Reserve battery-life claims for controlled unplugged measurements.

Local supporting reports are `docs/performance-audit-2026-12-25.md` and `docs/performance-audit-2026-12-25-3f98b888.md`. Both are Git-ignored. This handoff includes the essential findings for a fresh checkout. See also [chat performance notes](chat-performance.md).
