# Herm — Repo Map

updated: 2026-10-17 · head: 938aeb6 (+ folder restructure)

## Entry points

- `HermApp` (`App/`) — @main SwiftUI Settings shell; all real UI lives in the menu-bar panel.
- `HermDelegate` (`App/`) — NSApplicationDelegate: owns `DockModel`, builds `DockPanelController`, installs the double-tap-Command shortcut, requests notifications.
- `DockPanelController` — menu-bar status item + popover; debug `--show-panel` launch flag peeks the notch.

## Modules

The chat transcript uses `ConversationTranscriptView` over a disposable
`ConversationTranscriptSnapshot`. `ConversationTranscriptSource` subscribes to specific
model publishers; Hermes-owned messages remain in `DockModel`.
The snapshot scopes bot steps to selected-session record identities and omits live
activity for unmounted streaming rows; canonical activity remains in `DockModel`.
`ConversationTranscriptCoordinator` owns the session-scoped mounted window, page
transaction, navigation generation, and deferred native scroll work. Geometry does
not publish transcript updates. Each mounted pane keeps its native scroll view
when its session changes. Row identity and accepted layout remain session-scoped.
Column focus swaps the header and active-only actions without changing the
mounted transcript or its composer. Live tool updates update indexed calls in
arrival order, without replaying the turn log on each event. Delegation reads
are driven by delegation tools, worker lifecycle events and turn boundaries,
with periodic reconciliation for older gateways.
Each pane keeps its open tabs' drafts independently of their live models.
A parked Chats or Bots layout keeps at most one ready, idle projection warm,
with reuse limited to the same gateway connection epoch and a 30-second window.
Bounds changes during landing do not affect reading state.
Bot activity and live steps are filtered to the selected session before they
can schedule a transcript snapshot. Snapshots look up only mounted dispatches
and active Bot records. Timeline reuses each session's Bot history between tool updates.
Bot DM progress reads yield to scrolling and foreground transcript loads.
Panes sharing a gateway coalesce identical reads and briefly reuse their results.
Open group rooms prepare member tool history off the main actor. A verified
row overlap allows a small tail read, and periodic full reads reconcile older changes.
Each visible room shares one foreground poll across its panes and windows.
Group previews reuse sidebar reads and retain up to 24 events per room across
eight rooms, with 128 KiB of string payload per room. They own no cursors,
images or member histories. Opening reads 100 log entries at a time.
The member history projection indexes the latest turn by reply prefix off the
main actor. Rows use the index for tool activity and require a full reply match
for attached files and edits. Sidebar avatars observe replying member IDs.
Split-tab badges reuse the sidebar's indexed session and status records. Each
tab strip receives only changes to the tabs it displays.
Rail badges index Bot ownership and prepare large counts off the main actor.
Each gateway refreshes its own badge contribution.
Profile ownership is indexed by session ID, including IDs shared by multiple
profiles. Events that only add text do not resolve sidebar ownership.
The live Bot status board uses a separate presentation source. Workspaces pass
its stable reference through the environment, so Bot status changes update the
badges and faces that read them without publishing through the workspace shell.
Roster polling sends its live-session map to that board without making the map
part of the published roster. Avatar thumbnails and recognition results have
separate count and byte budgets. Large raster uploads are downsampled before
entering the display cache.
Gateway replay retains a bounded recent set for idle sessions in each epoch.
The selected conversation, working sessions and in-flight recovery keep their
watermarks. A reopened idle conversation reads canonical history from Hermes.
The transcript reports the actual mounted row frames in document coordinates.
Moving the clip leaves those frames unchanged and does not resolve SwiftUI
anchors. Activity and reply content share one measured row, including zero-height
hidden rows.
Mounted native Markdown replies share clip notifications and batch geometry
changes. A partly visible reply skips viewport work while its full mount band
stays valid. New views mount within a short lookahead. Previously mounted
sections keep a wider retention band so reversing direction reuses them.
Small movements inside the lookahead reuse the previous mount plan, and
page readiness assembles cached section frames in bounded main-actor slices.
History and reply completion share that foreground preparation budget.
Cursor resets reuse TextKit's visible glyph range until local geometry or text
changes. The transcript's native reader phase also gates row hit-testing.
Completed replies reuse their current layout during an active resize
and solve the final width when the drag ends. The transcript indexes stored
rows in both directions so the outgoing cache gathers metadata for its 36
retained messages directly.
Live-only system notices can age out with a verified stored prefix without
making pending sends or unconfirmed replies eligible for eviction.
Notes discovered after a turn retain the Hermes row identity before compaction.
Reconstructible Bot overlay rows keep only their archive identities while
outside the loaded history. Earlier transcript pages restore those rows, and
scrollback pages older than the stored transcript read directly from the Bot archive.
`DockModel` buffers stored transcript history in 240-row pages by default.
The coordinator requests a refill before its mounted window reaches the oldest loaded rows.
For large disjoint prepends, the combined array is built off the main actor and
adopted only if the transcript revision, owner and cursor are still current.
On a foreground open with an empty session list, Herm requests the live list
and the first stored page concurrently after connecting. The profile and load
generation must still match before publication. Background refresh and pending
legacy pin migration keep their original read order.
The first recent-session publication starts a bounded warm-up for two chats.
Working sessions take priority over pins, known main chats and recents.
Sidebar refreshes can replace a cached tail when activity changes. Background
turn boundaries coalesce by owner for up to eight cached chats. Repeat reads
request 120 rows without inline images and reuse matching message IDs. Ongoing turns
are sampled at most once every five seconds while reported as running.
A replacement must still match the original cache entry when its read finishes. The all-profile scan can fill the remaining preview cache. A foreground
open can join the matching first-page read while it is in flight. New speculative
reads wait for foreground history reads. An exact, complete stored preload with a
current read boundary can paint before unread review.
Native all-profile backstops run at a separate cadence from recent-session refresh.
Native history ranks rows off the main actor. Older session pages are reconciled
on a falling archive count, manual refresh, or the periodic backstop.
All-profile archive scans advance a named cursor for each profile in turn.
Opening previews merge only a bounded recent slice of Bot records. The full
indexed overlay is prepared off the main actor and rebased if live rows change.
Message pins share a decoded archive, with a coalesced cold read and transcript
row lookups for loaded message previews.
Unread counts use compact transcript pages and stop when a visible prompt
proves the count. Older failure checks can advance on later badge polls.
Rich reply identities are registered when a rich interaction uses them.
The workspace shell observes the transcript tail and opening state. The composer
and its trays observe the input and session controls they display. The session rail
discovers references as history arrives and publishes changes for that session's cards.
Plan discovery reuses matches while their messages are still present. PR discovery
loads only missing cards and shares in-flight detail reads between rails.
Artifacts prepares both progress updates and the final revision index on a worker.
Running and Needs You share active-session reads per gateway profile. Approval
checks share the same concurrency budget and follow the prompt revision.
Quiet Kanban reads yield to transcript loading and reuse the board inventory
longer for chats without active cards or unresolved references.
Shell value publishers ignore identical refreshes and replayed state. GitHub pages,
session review previews, and file annotations observe updates where they render.
Timeline owns its older-page cursor and stores compact turns, not another chat
transcript. Large live history updates prepare on a worker, and appending turns
reuses the completed prefix of the trace projection. Large All activity
projections prepare on a worker and reuse the completed time offsets when the
last turn changes. Resource polls run on separate
gateway lifetimes, so adding or removing one source doesn't wake other sources.
Only the visible GitHub selection is projected back into workspace navigation.
The desktop shell, list/detail pages, and local review use the same sized pane
boundary. The split supplies exact geometry without measuring the pane's content
to decide its size. Divider input is coalesced on the owning window's display link.
The viewport reflows content on a slower shared clock during the gesture and
commits the exact bounds on release, preserving the transcript's reading anchor.
Split chats stagger their rich-content reflows on that shared tick grid.
The split keeps one inspector view mounted across the docked and floating positions.
The sidebar samples small width changes less often and suspends row hover and
title masks during the drag.
Each pane consumes its clock ticks even if its width stayed the same. Completed
Markdown uses rounded-down drag widths and returns to exact measurement on
release. The conversation defers new message-map history reads during the drag.
Room polls publish run and completion status only when their values change.
Large room updates prepare the indexed transcript off the main actor and reuse
unchanged thread selections. The view measures rows for tail-following and
reading-position adjustments.
Session column layout and inspector
selection observe separately, so changing a tab title does not rebuild the split.
An externally running turn's history watch belongs to the selected transcript
and streaming message. Views of the same session share in-flight reads and
one-second results with the same gateway and profile. A paginated one-row tail
check skips unchanged work. Bounded reconciliation merges stored row identities
into the local transcript without replacing older pages, changing their cursor,
or moving a reader to the tail. Tail merge preparation runs off the main actor,
and applies only if the turn, transcript, and row identities are still current.
Failed reads back off to 24 seconds without extending the idle deadline.
Switching sessions or shutting down cancels the watch.
`ConversationMessageWindow` sets 16-message preparation batches, a 12-message
default initial window, and a 36-row backstop with visible-row protection.
An opening tail can be shorter if its measured height covers two viewports.
The coordinator installs at most four prepared rows per layout and yields after each
anchor lands. A nearly exhausted viewport can land a smaller ready prefix.
Published transcript snapshots retain only mounted rows and the adjacent
Markdown preparation window. Hermes remains the history owner. Stored image
rows carry references and decode only when their tiles mount, through a shared
byte-budgeted thumbnail cache. A larger image is loaded only for an open preview.
Bot activity indexes record and process identities. Updates write only the
affected session files, with the legacy v1 archive as a read-only fallback.
The agent activity snapshot cap also applies in memory. Subagent journal
history prepares on a worker keyed by the selected worker and source revision.
Markdown section parsing is independent of AppKit;
adjacent-page prefetch runs off the main actor, while styling and exact measurement
remain on it. File-change summaries also prepare off the main actor, with a
bounded per-transcript cache keyed by immutable edit previews.
The shared completed-height cache retains numbers only. The native streaming
coordinator retains stable chunk sections and byte offsets, rebuilding only changed
suffixes and reading canonical text from `StreamingText`. Large restore and
stream batches prepare their bounded chunks on a cancellable worker, with new
deltas queued in order. Completion never waits for obsolete live chunks.
An interim event seals a transcript row through the same split as tool activity.
Completion consumes the final body even when an earlier split already committed
text, and only reuses an explicit interim row when Hermes confirms it.
Activity row inputs are
scoped by their tool-call identities before the equatable view boundary.
`DockModel` caches an immutable `MessageNavigatorSnapshot` at message/history
mutation boundaries. Long maps build their index on a worker and reuse stored
prompt previews across prepends. A result is accepted only for the current
session and revision. Known prompt appends and reply edits update their indexed
rows. Transcript equality compares the snapshot's identity. Ordinary Markdown
keeps a nil rich-document parse request;
only visual replies schedule parsing, keyed by source, stream completion, and reply identity.
Find matches immutable navigator items in a cancellable background task. Queries
show loaded matches first and share an in-flight read for the recent unloaded
history. The text cache retains up to 8 MiB. Older pages are read and matched
individually without retaining their bodies.
Older matches carry stored row IDs so selection can prepend through the requested
row. Deep jumps publish at complete turn boundaries, leaving already loaded
history intact if the next jump supersedes them. A turn spanning more than one
REST page is kept together so its tool results do not detach from the reply.
The wide message map requests its stored prompt timeline only while visible
and looks up viewport targets by row ID. Find's
`MessageNavigatorSearchState` scopes results and queued Return selection to the
query, session, and snapshot identity; views never rescan history on submission.

The workspace's unread projection shares one timer and three background read slots
across visible badges and bot counts. An opening unread review reads independently.
Plan rails and file previews share a bounded, revision-keyed memory cache. Rail
discovery reuses a short-lived folder inventory, and each rail keeps its own
transcript mention index. The gateway router indexes conversation subscribers by
their current runtime, storage, and dispatch IDs. Global observers still receive the
full stream, and worker events can match through subagent ownership.

`SessionTraceModel` owns Timeline’s focused execution subscriptions and coalesced
projection, caching completed request inputs by `DockModel.messagesRevision`.
Within the same history revision, Timeline updates the live turn and any
historical turns touched by changed tools or workers. Participant request IDs
deduplicate with sets, and one turn index attaches Bot appearances without
walking the full timeline for each appearance.
`SessionTraceRowViewport` adapts the native vertical clip view for both fixed-height
label and bar windows; it owns presentation geometry only. Clock bounds and visible
grid/ruler drawing keep time ticks independent of history length.

`SessionNavSidebarModel` publishes one navigation snapshot for the Chats list,
board, and split tabs. Coalesced activity projects immutable inputs on a utility
task. Session selection updates the affected status marks using the existing
inventory. Profile changes can replace a pending projection immediately.
Seen timestamps publish to their owning rows and coalesce local persistence
off the UI thread.
Bot activity indexes session contributions by owner and updates the affected
Bot on live events. Inventory changes reconcile against the shared roster.
The snapshot includes the Chats list's resolved status marks and pin presentations.
The workspace shell observes only the selected session's menu, title, and
project path fields. The rail and session picker observe the navigation snapshot
for inventory and activity. Control pages opt in to the live chat fields they
display instead of observing the entire conversation model.
Workspace navigation receives only the request, restore flag, and alert values
that it acts on.
Control Center keeps session and profile ownership when batching gateway events.
Global inventory can refresh independently of focused cockpit, budget, verification,
and process reads. Delegation uses the fast poll only for live workers.
The Talk stage owns microphone observations and its orb observes audio levels.

Chats Tiles prepares large board snapshots and search results on a worker and
publishes them together. Visible cards subscribe to tool activity by session ID
and share a bounded preview-read budget. The archive activity feed retains each
session's newest candidates by its Hermes revision and merges the global feed
off the main actor.
Sidebar search uses the same navigation snapshot and matches it off the main actor.
The right-hand session rail runs discovery and refresh only while visible.
Restoring a split layout loads the focused column first and queues the remaining
columns in order. Pull request chat keeps four idle projections for quick
reopening and protects open chats, running turns, and unsent work from eviction.
Calendar builds and filters an immutable date index in a cancellable background
task. Search and type changes reuse the full day buckets and conflict results.
Session Kanban polls share a short-lived archive index. Each consumer matches
session aliases and observed task IDs against the same parsed card summaries.
Board inventory refresh failures stay in the board projection.
Project detail, navigation, and membership share in-flight reads by profile and
project. A batch navigation refresh runs up to four project reads at once and
publishes one snapshot.
Workspace project attachment merges a returned session inventory into local
metadata in one pass. The store publishes the merged tasks and references once
and does not save an unchanged refresh.
Each composer shares one in-flight process read and queues one follow-up as needed.
The optional status bar keeps terminal discovery scoped to the session and directory.
Git fingerprint changes recheck test evidence without restarting server discovery.
Local PTYs and gateway terminals share a bounded main-thread output queue.
Each terminal waits for delivery before submitting more output.
The inspector reads only the current workspace's tabs. The terminal store keeps
owning inactive shells and their scrollback.
WebKit and the agent browser retain recent console lines and publish counts
when a host displays them. WebKit batches errors before sending them to Herm.
The inspector reads tab changes from its own browser
workspace. The browser store only broadcasts explicit presentation requests.
The Chromium connection acknowledges screencast frames on receipt and keeps
the newest compressed frame while the main thread is busy. Each connection
decompresses one batch at a time for all its visible canvases. Replies to
fire-and-forget commands finish on the socket reader.
Saved inspector tabs restore addresses and shell layouts without opening hidden
pages or starting unused shells. Live tabs retain their mounted state.
Chat navigation never starts Chromium. Explicit Browser use or the first
local turn prepares the profile's browser through the shared gateway. Readiness
is reused for the same connection and concurrent submissions share the handoff.
Local Review prepares a diff once per loaded patch. A cancellable projection
owns comparison search and file filtering by query and patch revision.
Cancelling a WebSocket RPC waiter releases the local continuation and deadline
without interrupting Hermes or the shared connection.

- `HermesRuntime/` — the Hermes boundary: `HermesControlRPC` (WebSocket JSON-RPC), `HermesCLIAdapter` (quoted-word Hermes CLI commands via `shell.exec`), `HermesCapabilityService` (fail-closed capability probes), `HermesFeatureContract` (feature IDs). All transport/process-launch concerns live here.
- `Conversation/` — `DockModel` (central presentation state machine; stored state + init in `DockModel.swift`, behaviour in `DockModel+<Feature>.swift` extensions), `DockPopover` (+ extensions, same pattern), session navigation rail/queue/session rows, transcript views, composer, session lifecycle guards.
- `ControlCenter/` — `ControlCenterModel` (same extension split), `WorkspaceActivitySidebar` (+ extensions per panel), command-center models, control-tower presentation.
- `Settings/` — shared settings components (`SettingsCategory`, `SettingsSection`, rows).
- `Kanban/`, `Calendar/`, `Office/` — kanban board, work calendar, and the 3D office scene.
- `EdgeDock/` — edge dock, notch/island previews, quick message, result peek.
  `EdgeQuickConversationModel` mounts a disposable `DockModel` for Quick Message's
  captured session and for detached chats and inactive split columns. It shares
  the gateway and standard session resume/history path. Each projection accepts
  events for its session, aliases, and tracked workers, plus unscoped gateway
  events. The workspace model owns automatic session-index refreshes.
  The workspace owns the gateway and handles reconnect replay. Conversation
  projections borrow the client and close only their own subscriptions.
Sequenced background terminal frames advance the workspace and owning
conversation's replay cursor. They carry no terminal text into the projections
and skip global activity subscribers.
  Loaded split columns retain their conversation models across focus changes.
  The inspector follows the focused model while global feeds stay bound to the
  workspace.
  `ConversationTranscriptView` renders the projection, and `QuickDraftStore`
  retains only unsent material.
  Detached worktree pickers read project paths from the shared `WorkspaceStore`.
- `DesignSystem/` — theme, component styles, icons (`PhosphorIcons`), modal/menu/hover primitives.
- `Bots/` — Bot roster page, avatar presentation (stable FNV-1a fallback identity), bot editor, bot chat routing.
- `Repository/` — GitHub remote discovery, pull-request center, source control, code editor.
- `Review/` — shared immutable diff documents, native canvas, read-only comparison loading, private revision notes, captured local changes, and review-guide coordination.
- `SessionWorkspace/` — session-scoped file explorer, browser, terminal, and execution trace waterfall.
- `Gateway/` — gateway state, connection health, recovery guidance.
- `Workspace/` — `WorkspaceStore`: persistent local state (preferences, filters, cached metadata). Never a second copy of Hermes-owned data.
- `Quota/` — provider quota adapters (Codex/OpenCode Go/GLM/Claude/Antigravity) plus the quota/usage/provider-connect views.
- `Voice/` — native voice gateway preference + labelled local fallback.
- `Operations/`, `Automation/`, `Profiles/`, `Knowledge/`, `Appearance/`, `Extensions/`, `Agents/`, `Configuration/`, `Plans/` — supporting subsystems for their named concerns.

## Design inspector

`Features/Design` holds the native AppKit canvas and transient SwiftUI workspace.
The inspector and expanded layer share a workspace bound to a specific DockModel,
gateway workspace, profile and runtime session. Herm owns each artwork file,
keyed by a digest of the local profile and runtime session. No chat state is copied.
The inspector and the app’s headless `--design` command use the same validator,
file lock, revision check and atomic replacement. Local text turns include a scoped Canvas command so
the agent can interpret requests in conversation context. The open command
returns editing instructions and reveals the inspector through its live terminal
receipt. Only a save receipt signals a document change.
Manual changes and agent updates never require a plugin. The legacy importer
only reads the prior database when the native artwork is missing.

`DesignScene` indexes layer positions, ordered boards, board contents and bounds
once per document snapshot. Only the original document fields are serialized.
The canvas owns its draft snapshot and measured text, including the previous
label during a reveal. Export and hit testing use the committed scene.

The optional `herm` integration still handles rules, guards and MCP Apps.
On local connections Herm compares the shipped files with the installed Git
checkout, including when the manifest version is unchanged. Both the native
CLI and legacy `plugins.manage` paths preserve activation and skip newer
versions, foreign origins and local changes. Native checks are scoped to the
verified profile and only update existing installs. The legacy gateway also
installs missing integrations disabled.

## Generative UI and artifacts

`Features/GenerativeUI/` owns versioned typed rendering, `RichFeatureRegistry`,
`RichGenerationContext`, `RichArtifactReference`, native presentation preferences,
and the isolated HTML host. Registry examples drive the next submission's prompt
catalog through GenerativeUIIntegration. App composition registers connected feature
readers/resolvers in RichHostActionRouter; it never creates a second capability probe.

`Plans/ArtifactService` extracts validated surfaces from assistant text through the
same RichDocument decoder as chat. Artifact records use typed content, original source,
and canonical message references, not fabricated paths. Artifact search builds a cancellable projection from a frozen index and reuses
the counts, labels, and day metadata for query-only changes. ArtifactIndexStore coalesces
reads per model/profile/session and keeps a bounded disposable cache shared by global
and session browsers. The open session rail extends its last complete index at a
verified stored-row checkpoint. Explicit refresh, reconnect, or a changed boundary
rebuilds instead. Artifact discovery omits inline transcript image bytes.
Source history remains in Hermes. WorkspacePresentationStore
holds only references and bounded user input/selection preferences; exports are
independent user documents. Existing provider models and action handlers own writes.

## Data flow

WebSocket `/api/ws` (authenticated; loopback in local mode, HTTPS/WSS for remote/cloud, or SSH-forwarded loopback) → `HermesControlRPC` → `DockModel`/`ControlCenterModel` projection → SwiftUI views. Mutations flow back only through typed RPCs or capability-gated CLI calls; Hermes responses remain authoritative — Herm never optimistically invents final state.

`GatewayWorkspaces` attaches enabled additional Local, Remote URL, SSH, and
Hermes Cloud connections alongside the launch gateway. Inactive entries retain
settings but own no transport. Each running gateway owns a transport, connection lifecycle, session index,
project reads, and chat model. One chat layout renders all gateways. It resolves
each tab by gateway, profile, and session, regardless of which gateway opened
the workspace. Navigation, inspector previews, and detached windows use the
same ownership. Chat projections reuse the owning transport. Remote reads and the
optional host terminal use authenticated gateway endpoints, while Mac-only
workspace tools stay in the main workspace.
For SSH gateway traffic, Herm opens a private local Webapp session, resolves the
registered connection, and uses the Hermes Agent relay for HTTP and JSON-RPC.
Hermes Agent owns the underlying SSH tunnel and remote credentials.
Gateway-scoped pages receive the owning DockModel, Control Center and Bot
roster, including that gateway's preferences for folders and quota ordering.
Remote Activity and Quota do not fall back to local sources. SSH terminals
inherit their gateway's SSH settings and never resolve the remote cwd on the Mac.
The gateway registry publishes only membership and transport identity. Views
track the owning gateway's inventory, settings, or connection status separately.
Session completion and store-change notifications share one background recents
read per gateway burst. Initial connection, reconnect, and manual refresh still
verify authenticated session reads. Project changes use their own notification,
with a coalesced backstop after session activity for project metadata and older
gateways. Project scope and connection generations reject superseded results.

`WorkspaceStore` indexes display tasks by task and session ID. Structural edits
and folder attachments rebuild the indexes. The sidebar and workspace overview
follow `projectPathsDidChange`. The workspace shell also follows worktree,
current folder and save failure changes through `workspacePresentationChanges`.
Task status and title edits publish to task consumers without refreshing folder
inventories. These indexes are rebuilt in memory when the workspace opens.

## Contracts

- Local mode discovers the running gateway through `hermes gateway attach` and verifies the profile, instance, and session capabilities before publishing a connection. After confirmed absence, Herm uses `attach --start` when the installed CLI advertises it. An explicit starting receipt schedules rediscovery with backoff. One ticket process per connection supplies fresh, purpose-scoped grants. The private loopback backend is available on first connect for older installations after confirmed absence or a supported compatibility result.
- TUI Gateway JSON-RPC: `session.create`, `prompt.submit`, `session.interrupt`, `approval.respond`, `clarify.respond`, streamed message events, `profiles.*`, `projects.tree`, `cron.manage`, `voice.*`, attachment RPCs.
- Hermes CLI via `shell.exec`: `hermes kanban ...` (per-call `--board` scope), `hermes cron ...`, `hermes update`, `hermes mcp ...` — every command built as quoted words in `HermesCLIAdapter`.
- User-state helpers: `~/.hermes/scripts/kanban-attribute-session.sh` (session attribution without engine patches).

## Persistence

No databases. `WorkspaceStore` persists preferences and display state. Session transcripts and
projections come from Hermes. Herm keeps outgoing drafts and attachment copies in a private recovery
folder scoped to the destination. It clears those copies when Hermes confirms delivery or cancellation.
Kanban, GitHub, and Reminders data stay with their providers.
`PrivateDataFile` writes file reviews (including document baselines), pin references and workspace
snapshots to owner-only temporary files in the destination directory, then renames them into place.
The preview worker normalizes a changed document once for all sent notes and applies results only
to notes that are still unchanged.

## Test map

- `Tests/HermTests/` — one suite per subsystem (`HermesCLIAdapterTests`, `CommandCenterModelsTests`, `DirectBotRoutingTests`, `SessionConversationIsolationTests`, `OfficePreviewSimulationTests`, ...). Run: `swift test`; focused: `swift test --filter <Suite>`.
- `HERM_WORKSPACE_PROFILE=1 swift test --jobs 1 --no-parallel --filter productionWorkspaceScrollUnderLoad` replays loaded scrolling and history paging with 3,500 sidebar sessions, 2,200 synthetic transcript rows, and four streaming sessions across two rendered chat windows. Replies contain tables, code, links, and inline bot avatars. Add `HERM_WORKSPACE_PROFILE_PLAIN_MENTIONS=1` to leave the bot handles plain or `HERM_WORKSPACE_PROFILE_PLAIN_TEXT=1` to use same-size plain text in the foreground long replies. The replay reports main-thread work, Markdown measurements, and paging counts without accessing saved chat content.

## Invariants

- Hermes is authoritative for sessions, agents, prompts, models, skills, profiles, MCP, cron; Herm stores references and display state only.
- Capability-gated, fail-closed: unavailable RPC/CLI contracts render explicit unavailable/stale states — never inferred from version strings.
- Credentials remain in dedicated authentication services and transient request buffers, outside conversation and presentation projections. Native Keychain access runs on a serial background queue and restricts legacy item access to Herm. Browser sign-ins stay in native stores scoped to each Hermes profile; only a nonsecret sign-out reset UUID is persisted by Herm. The browser never accesses Herm Keychain items. Credential values never enter diagnostics or ordinary UI.
- Session isolation: streamed events must prove ownership of the open session; identity mismatch fails closed.
- Documentation rule: every user-facing behavior change updates README in the same change set.

## Known sharp edges

- `OfficePreviewSimulationTests.routesConnectEveryActivityThroughWalkableSpace` currently fails (52 issues) — pre-existing debt in the office walking-mesh simulation; unrelated to kanban/runtime surfaces.
- `DockModel` is still the largest presentation type (split across extension files, but one type); new behavior goes into extracted testable helpers, not view types. Members are internal (not `private`) so extensions can span files.
- `ComposerQueueOrderingTests` is timing-sensitive: fails under parallel load, passes alone (pre-existing).
- The Hermes engine install is upstream-managed and read-only; extend only via the user-state layer (see `~/.hermes/HARNESS.md`).


## GitHub feature modules

`PullRequests/` and `Issues/` are feature folders within the existing Herm target.
Their center models own list selection, browsing preferences, detail loading, and
in-memory drafts. Global and session centers keep separate list state and share `PullRequestDetailStore` for PR details, discussion data, and per-item drafts. Tests use isolated stores. App
composition in `DockPopover+Context` handles navigation using `GitHubItemReference`;
features do not reach into one another's models.

`GitHub/` owns REST/GraphQL transport, pagination, errors, shared metadata editors,
authoring, and discussion presentation. Provider dictionaries stay in services.
Labels are changed with add/remove deltas. Provider data remains authoritative; persistence is limited to
references and presentation preferences.

`Markdown/` owns `MarkdownRenderDocumentBuilder`, block parsing, attributed text,
and native document hosting/caches. `MarkdownMessageView` is the shared facade for
chat, GitHub descriptions/discussion, and previews. Hosts may adapt sizing or
streaming without adding another parser or formatting policy.

Conflict analysis creates and removes an isolated bare repository, fetches the
base and PR ref, verifies both snapshot revisions, then runs `merge-tree` with NUL
output. It never operates on the user's checkout/index/refs. Cancellation, a
120-second deadline, and a 512 MiB repository budget bound the operation. Landing
mutations refresh capabilities and supply the confirmed expected head to GitHub.


Native generated command blocks route explicit clicks through `RichHostActionRouter`
to the existing `TerminalTabStore` and session inspector navigation. The router checks
the loaded reply revision and profile/session; app composition rechecks the captured
local project/worktree directory. Each command starts in a fresh terminal shell.
No generated executor, output store, Hermes RPC or HTML host bridge is added.

## File and update safety

Repository status read failures remain unavailable, including review baselines and
clean-tree labels. Repository inspection resolves the worktree's Git directory
once and reads merge, rebase, revert and cherry-pick markers there.
Git commands share a bounded process-group runner with deadlines
and cancellation. Repository Watch registers each repository ID once and shares
one status read between the summary and its fingerprint. The fingerprint reads
index and working-tree identities in batches. The Changes page reuses those
identities to refresh affected expanded diffs, with two reads per browser.
The Changes page runs
the full local review on request. Editor saves compare the loaded contents inside
file coordination. Draft edits made during saving remain unsaved. Only images
explicitly created by Herm are eligible for attachment cleanup.

Automatic app updates require a complete GitHub asset SHA-256 digest. Ad-hoc builds
verify the DMG's detached Ed25519 signature with the installed app's pinned public
key before mounting. Developer ID builds require the installed bundle's
Apple-validated team on the update. Both paths verify mounted and staged code
signatures. The user downloads explicitly and requests installation and restart;
Herm waits for the current turn and retains the existing rollback helper.

The composer reads the selected live session’s automation snapshot through `session.control.read` and projects `session.control.update` events. Hermes remains authoritative for goals, loops, and heartbeats.
