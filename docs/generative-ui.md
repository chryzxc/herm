# Generative UI in Herm

Generative UI ships in normal builds. Settings → Chat → Replies → Generative UI is on
by default and applies immediately. Written chats show validated surfaces inline
and use readable fallbacks when disabled. Voice mode and Talk keep their visual
previews. Existing artifacts remain accessible from Artifacts. HTML always needs
an explicit Open action.


No build or launch environment variable is required.

## Standard Markdown replies

Completed written replies and artifacts enhance compatible Markdown tables and
alerts when Generative UI is on. Write a header, separator with at least
three dashes per cell, and consistently sized data rows. Above ten rows the table
offers a filter. Plain Markdown remains available for large messages (over 64 KiB),
tables with linked headers, incomplete tables, and fenced examples. Two or more
bullets of the form `- **Label:** value` or `- **Label**: value` render as a fact sheet
when every bullet has a value. Copying the reply returns its original Markdown.

For a callout, place one of `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`,
or `[!CAUTION]` on its own quoted line, followed by the quoted body.
The following version-2 surface combines a fact sheet with a callout.

```herm-ui
{"version":2,"id":"export-format","title":"Export format","fallback":"The export uses UTF-8 CSV and includes archived rows.","kind":"native","blocks":[{"id":"spec","type":"facts","payload":{"items":[{"id":"file","label":"File format","value":"CSV"},{"id":"encoding","label":"Encoding","value":"UTF-8"}]}},{"id":"scope","type":"callout","payload":{"tone":"note","body":"Archived rows are included in the export."}}]}
```

## Card composition and motion

Use one compact interactive card for one result, with the main visual and its
selected detail kept together. The reference map adds another future card type:
selecting a place coordinates the marker, route, camera, and detail strip.
The PR reference uses the same principle for commits, checks, and merge state.

The visual thesis is a calm native surface, one clear focal point, and motion
that explains changing state. The content order is the working visual, one
compact selected detail, and an action only when Herm supports it. The motion
sequence is immediate selection feedback, a coordinated spatial transition,
and a short detail transition within an unchanged outer frame.

Follow the generated-card motion rules in `DESIGN.md`:

- Use the shared Herm easing curve; 160–220ms for controls/details and
  350–500ms for spatial transitions. Preserve selection and stable element IDs.
- Accept new input during motion; cancel or retarget obsolete transitions.
  Update authoritative state immediately, without waiting for an animation.
- Keep card dimensions and transcript scrolling stable. Do not replay the
  entrance on every token, animate fake progress, or add perpetual decoration.
- Honor Reduce Motion and motion-free themes, preserve keyboard focus, and
  review narrow/wide and themed states in a short recording before enabling.

The [map motion study](previews/generative-ui-map-motion.html) uses illustrative
places to review selection, route tracing, detail changes, rapid input, and
reduced motion. It is a standalone design fixture and is not loaded by Herm.
Actual map data, location access, place photography, routing, and device handoff
are not implemented. A future native map adapter must use supported sources
and existing destination/action validation; the offline HTML sandbox remains
offline.

The study was checked at 320px, 360px, and 768px in Light/Dark where applicable,
with keyboard selection, rapid changes during transitions, stable card bounds,
and Reduce Motion. These are browser prototype checks; native in-app motion,
Glass/monochrome appearance, and actual map integration still need acceptance.

## Isolation and maintenance

- `Sources/Herm/Features/GenerativeUI/` contains the implementation;
  `Tests/HermTests/Features/GenerativeUI/` contains its focused tests.
- `GenerativeUIIntegration.swift` is the host boundary. Rendering, prompt
  preparation, text projections, and view-lifetime hooks go through that API.
  Core conversation and tool records have no generated-content fields, and
  history parsing keeps Hermes records unchanged.
- Presentation scopes own unsent form values and preview lifetime. Existing
  destination-validated submission handlers remain authoritative. The feature
  adds no executor, event ingestion, tool interception, or transcript store.
- Copy and speech use readable text projections. Legacy rendering context
  stays hidden without rewriting canonical records. Turning off Generative UI
  closes active HTML previews.
- New workflow cards belong here, using read-only adapters over existing stores
  and existing action handlers. Keep provider-confirmed state separate from
  generated content; do not derive a merge result from an assistant claim.

Run `swift test` for ordinary regression, generated-content, and WebKit isolation
checks. `GenerativeUIIsolationTests` covers shipping availability, readable
fallbacks, canonical message preservation, and compatibility with old archives.
The focused suites cover validation, forms, and the offline HTML host.

## Response format

Only assistant conversation content recognizes a fenced `herm-ui` JSON object.
When enabled, Herm instructs Hermes to use visual replies whenever interaction or
structure helps; users do not need to mention “Herm UI” or HTML. A request such as
“Create a savings calculator with starting balance, monthly contribution, annual
interest rate, and years” requests a complete HTML surface with editable inputs and
an immediately recalculating result. Explicit requests for plain text, source code,
or project/file changes retain their requested deliverable.
Use ordinary Markdown whenever an interactive view adds no value. The Herm
plugin supplies session guidance and serves the block catalog on demand. Without
the plugin, written composer submissions include compact guidance and up to one
matching registry example in the hidden settings note. For example, “How has
traffic changed over time?” suggests a line chart. Explicit requests such as
“plain text” or “no charts” skip this guidance. The model chooses the final
response. Voice and dedicated artifact
prompts use their own instructions. Markdown enhancements and rendering work
locally even when the model has no access to the catalog. Runtime-owned voice turns remain compatible.

```herm-ui
{"version":1,"id":"checks","title":"Validation","fallback":"The build and tests passed.","kind":"native","blocks":[{"type":"table","columns":["Check","Result"],"rows":[["Build","Passed"],["Tests","Passed"]]}]}
```

Each surface requires version `1` or `2`, a unique short `id` within its reply, `title`,
`fallback`, and `kind`. Native surfaces require `blocks` and omit `html`.
Supported block fields:

| Type | Fields |
| --- | --- |
| text | `text` |
| table | `columns: [String]`, `rows: [[String]]` |
| sources | `items: [{title, url}]` with public HTTPS URLs |
| gallery | `items: [{title, url}]` with direct HTTPS image URLs or inline PNG/JPEG/WebP data URLs |
| chart | `style: "bar"` or `"line"`, `points: [{label, value}]` |
| form | `fields: [{id, label, type, required?, options?}]`, optional `submitLabel` |

Inline image data and direct Wikimedia Commons gallery images render automatically.
Other public image links offer a Load image action in chat. Gallery fetches are
bounded raster downloads, not webpages. A reply can include explicit MEDIA: deliveries
outside a fence alongside a surface. Images, native videos, and file rows are kept
separate from the generated content rather than replaced by it.

Table rows are arrays of string or number cells matching the columns. Numbers
become display text during decoding; the saved source remains unchanged. Objects,
arrays, booleans, and null cells are unsupported. Invalid visual replies show
“Visual reply unavailable” with their readable fallback and source disclosure.

Forms submit within canonical session conversations. Group replies can display
rich content; generated forms there retain their readable fallback.

Form types are `text`, `number`, `choice`, `multipleChoice`, and `boolean`.
Choice fields require unique string `options`. Submitting sends a user message
to the original profile/session; it does not execute a generated action. Never
request passwords, credentials, or approval decisions in these forms. Changes to
the source revision disable old forms. Unsent values survive view unmounting and
session navigation during the app lifetime; they are not a second transcript.

A surface is limited to 1 MiB, 100 blocks, and 1,000 rows/points per block.
Tables allow at most 20 columns, source/gallery lists 100 items, and forms 64
fields. Malformed, oversized, unsupported, duplicate-ID and incomplete content
uses readable fallback. During streaming, structured content stays pending until
the reply commits. Source inspection and source copying remain explicit.

```herm-ui
{"version":1,"id":"calculator","title":"Local calculator","fallback":"Enter a number to calculate its square.","kind":"html","html":"<label>Number <input id=\"n\" type=\"number\" value=\"4\" oninput=\"document.getElementById('answer').textContent=Number(this.value)**2\"></label><output id=\"answer\" aria-live=\"polite\">16</output>"}
```

HTML documents must inline CSS/JavaScript and resources. Prefer the injected
`--herm-background`, `--herm-surface`, `--herm-text`, `--herm-secondary`,
`--herm-accent`, and `--herm-border` CSS variables. A native explicit-open card
precedes execution. No persistent storage, external resources, network, files,
authentication, action bridge, tools, downloads, popups, or device access is
available. Closing or switching sessions destroys state; reopening reloads the
saved document. Changing the Herm theme also reloads an open preview to apply
the current palette. These restrictions combine the documented
[iframe sandbox](https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/iframe#sandbox)
and [CSP](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Content-Security-Policy)
with native WebKit navigation, resource and permission policies.

Generated replies are separate from operational activity. Chat retains its
existing loading animation, live tool steps and expandable completed summary.
PRs, routines, integrations, checkpoints and updates keep their established
native controls. Context and quota retain the existing monitoring views.
Herm adds bounded typed native graph/tree components, not an arbitrary layout language
or scriptable graph editor. A2UI compatibility and connected HTML apps are not included.

## Mermaid diagrams

Finished ```` ```mermaid ```` fences in assistant replies split out of the Markdown
like `herm-ui` fences (`RichDocument.Segment.diagram`) and render as images. One
shared offscreen WebKit page loads the bundled `Resources/Mermaid.js` (11.17.2, MIT)
through a custom scheme; a content rule list and CSP block every other load.
Mermaid runs with `securityLevel: 'strict'` and `htmlLabels: false`, so the SVG
rasterizes on an untainted canvas and only a PNG data URL returns to Herm.
Sources over 50,000 bytes or renders over 10 seconds fail with a visible reason.
Turning off Generative UI keeps Mermaid fences as Markdown code blocks.

## Hermes inline widgets

Hermes tells models on the desktop surface to write an HTML file and put
`::preview{file="path.html"}` alone on its own line. Herm follows the same contract as
Hermes Desktop (`inline-preview-directive.tsx`):

- With Generative UI on, finished written replies render widget directives outside
  code fences. Local `.html`, `.htm` and `.xhtml` files up to 2 MiB render in place.
  Remote files use the session's gateway and profile with the same 2 MiB
  limit. Relative and absolute `<img src>` files beside the widget are embedded from the
  same host, up to 12 images and 8 MiB in total, counting repeats. CSS `url()` and images added by scripts
  are not embedded. Non-HTML targets and unreadable files fall back to the attachment
  treatment.
- The frame is the generated-HTML sandbox (offline, no storage). Herm injects
  `--foreground`, `--muted-foreground`, `--accent`, `--border` and `--card` from the
  current skin, zero margins, then the widget's own styles. The theme reloads the frame.
- The widget reports its body height (`hermes-inline-preview-size`); Herm clamps it to
  120–1200 pt, starting at 280. Width follows the transcript column. Widgets that fit
  hand vertical wheel gestures to the transcript, while overflow scrollbars follow the skin.
- `window.hermes.send(prompt)` and `data-hermes-send="prompt"` request a normal
  user turn in the reply's session. Each request needs native confirmation; opening a view
  does not grant future actions. Prompts are trimmed, capped at 500 characters and
  throttled to one per second; the frame gets `{ok}` or `{ok:false, error}` back.
  Herm shows the turn in the transcript (Hermes Desktop hides it), and sends only while
  that reply is still in the current session.

## MCP Apps

Any MCP tool that declares an [MCP Apps](https://github.com/modelcontextprotocol/ext-apps)
view (`_meta.ui.resourceUri` pointing at a `ui://` resource, `text/html;profile=mcp-app`)
renders that view under the turn's activity. Herm does not need to know the tool.

1. The bundled `herm` plugin's `transform_tool_result` hook (only while Generative UI is on)
   reads the tool's `_meta` from Hermes' MCP client, fetches the view with `resources/read`,
   and caches the HTML plus this call's arguments and `CallToolResult` in
   `~/Library/Application Support/Herm/mcp-apps/` (newest 200 kept). The model only sees
   an added `herm_app: {schema: "herm.mcp-app.v1", id}` receipt. Any failure leaves the
   result unchanged.
2. Herm reads the receipt from the raw tool result (live and history) and shows an app card.
   The view runs only after **Open**, in the same offline sandbox as generated HTML.
3. A relay in a separate WebKit content world carries postMessage objects between the iframe and Herm.
   The view can only `postMessage`; page scripts never see the native handler.

Supported host methods: `ui/initialize` (theme, locale, time zone, tool info),
`ui/notifications/initialized` (Herm answers with `tool-input` and `tool-result`),
`ui/notifications/size-changed` (80–720 pt), `ui/open-link` (public HTTPS only), `ping`
and `notifications/message`. `tools/call`, `resources/read`, `ui/message` and other requests
get JSON-RPC `-32601`. Network domains declared in `_meta.ui.csp` are listed on the card
but not granted.

Each `ui/open-link` request requires native confirmation of the full URL; cancel denies it.
Opening the app view does not grant later link requests. See issue #155.

## Expanded native formats and session Artifacts

The session Artifacts inspector tab uses the same disposable history index as the
global browser. Interactive replies join files, images, and links. Indexing validates
completed assistant surfaces without opening HTML. Saved tools store their original
profile/session/message/surface reference and source digest. A missing source remains
unavailable; Export creates an independent `.herm-ui.json` or self-contained HTML file.
Native inputs, sort/filter settings, selected items, tree expansion, and image controls
restore only for that source revision. HTML transfers one host between presentations;
it never persists DOM state. Close, session/profile changes, and disabling the setting
destroy the host. Theme changes and Reload restart its original document.

Use in current chat, Ask about selection, and Revise attach bounded untrusted context
to the existing composer. They preserve the draft and do not send automatically.
Forms remain restricted to the loaded original message in its owning conversation.
Revision links must resolve to an earlier exact source in the same profile/session.
The browser groups verified revisions and compares readable results through the shared
diff renderer. Reused titles or IDs do not establish lineage.

Version 2 retains the envelope and adds optional `datasets`, `metadata`, and
`revisionOf`. New blocks have `id`, `type`, and a typed `payload`. Existing legacy
blocks remain valid in version 2. Block IDs and dataset row/column IDs must be unique.
The original source is never rewritten.

```herm-ui
{"version":2,"id":"sales","title":"Fictional sales","fallback":"January had 12 fictional sales.","kind":"native","metadata":{"fictional":true},"datasets":[{"id":"sales-data","columns":[{"id":"month","title":"Month","type":"text"},{"id":"sales","title":"Sales","type":"number","unit":"units"}],"rows":[{"id":"jan","values":["January","12"]}]}],"blocks":[{"id":"table","type":"table","payload":{"dataset":"sales-data"}},{"id":"chart","type":"chart","payload":{"dataset":"sales-data","label":"month","series":["sales"],"style":"bar"}}]}
```

Dataset cells are strings, interpreted by typed text/number/ISO8601 date columns.
Tables preserve source order until sorted. Charts share dataset row selection and
support multiple numeric series. Crowded category charts scroll horizontally and
wrap labels in narrow layouts. Dataset cells, metric values, comparison values,
and tree values are strings. `metadata.assumptions` accepts a string or a list of
strings; list entries retain their order and render on separate lines. `source`
and `observedAt` are strings; `fictional` is a boolean. No field establishes verified
runtime status. Invalid field types identify their field path in the unavailable
reason. Original JSON, including assumption lists, remains unchanged in chat,
Artifacts, and explicit exports.

For version 2 chart blocks, set `payload.dataset` to the dataset ID, `label` to
the category column ID and `series` to the numeric column IDs. The following
styles require distinct nonempty category labels and matching series units.

| Style | When to use it | Data |
| --- | --- | --- |
| `donut` | Shares of a single whole | 2–10 categories, one nonnegative series with a positive total. Omit totals and subtotals. |
| `range` | Low and high estimates, observed intervals | 1–24 categories, two series ordered low then high. Equal endpoints are valid. |
| `heatmap` | Patterns such as visits by day and hour | 1–24 categories, 2–8 comparable series. Every cell needs a value. |

For example, `{"id":"duration","type":"chart","payload":{"dataset":"routes","label":"route","series":["fastest","slowest"],"style":"range"}}`
compares the two time columns for each route. Selecting a row also selects it
in a table using the same dataset. Result Peek shows the underlying table.

| Block | Payload |
| --- | --- |
| section | `title`, referenced block IDs in `blocks`, optional `paired`; no nested sections |
| metrics | `items: [{id,label,value,unit?,comparison?}]`; at most 20 |
| comparison | `criteria: [String]`, `options: [{id,title,values:[String],detail?}]` |
| checklist | `items: [{id,title,detail?}]`; local choices attached explicitly to chat |
| planner | `groups?: [String]`, `items: [{id,title,group?,detail?,minutes?}]`. Omit groups for one to-do list. |
| timeline | `items: [{id,title,detail?,date?,dependencies?:[id]}]` |
| graph | `nodes: [{id,title,detail?,status?}]` (workflow states), `edges: [{source,target,label?,style?}]` (`solid`/`dashed`); 200 nodes/500 edges |
| tree | `items: [{id,title,value?,parent?}]`; 1,000 items, no cycles |
| imageComparison | `before` and `after`, each `{title,url}` using inline PNG/JPEG/WebP data |
| record | `kind`, `id`; resolved by a registered current-workspace adapter |

All formats retain the 1 MiB surface limit and existing count limits. Missing fields,
unsupported types/versions, duplicate identities, cycles, and unresolved references
show an honest unavailable reason and readable fallback. Inspect the exact source
through the actions menu.

### Editable plans and to-do lists

Use a planner when the user wants to organize or change a list. For a simple
choice among fixed items, use a checklist. For an actual reminder, calendar
entry or task update, use the corresponding tool and its confirmation flow.

```herm-ui
{"version":2,"id":"study","title":"Study plan","fallback":"Read the notes in the morning and practice in the afternoon.","kind":"native","blocks":[{"id":"day","type":"planner","payload":{"groups":["Morning","Afternoon"],"items":[{"id":"read","title":"Read the notes","group":"Morning","minutes":20},{"id":"practice","title":"Try the exercises","group":"Afternoon","minutes":35}]}}]}
```

Supply up to 100 items and 1–14 distinct group names when grouping. Each
item needs a unique ID and a title of up to 240 characters. An omitted group
means the first group. Optional time estimates are 1–1440 whole minutes.
An empty `items` array opens a blank list ready for input.

Checks, priorities, moves and edits stay in the local draft for that exact
reply. Use **Copy plan** for all current items, including filtered ones, or
**Ask about selection** for checked items. The original reply, readable source
and exported JSON stay unchanged. **Reset inputs** clears local edits.

## Adding a feature without prompt drift

1. Implement its typed payload, validation, readable projection, and renderer.
2. Register its descriptor and a valid example in `RichFeatureRegistry`. The prompt
   catalog is generated from these descriptors; do not add another handwritten list.
3. Connected features register their current record IDs and resolver together through
   `RichHostActionRouter.Feature`. Use existing capability/permission authorities and
   action handlers. The catalog uses these same readers for each captured destination.
4. Add format, renderer, availability, and action-boundary contract tests. Unimplemented
   registrations are not advertised. Existing RPC names alone never establish support.

Registered connected navigation covers loaded PRs/issues, available Kanban tasks,
Calendar automation/task items, usage reports, and the current session Timeline.
Session records also cover subagents, the working plan, background tasks, goals, loops,
and Bot messages, plus loaded automations. Each lists its most recent records first
and shows only facts Hermes or GitHub has already returned.
Pull requests, plans, goals and loops add a segmented bar when they report a real total.
Mac EventKit items remain local to Calendar. Missing CI reruns, network capture, and
deployment adapters use supplied snapshots or normal agent follow-ups instead.

`RichGenerationRecipes` contains natural-language acceptance prompts and fixtures for
calculations, scheduling, organization, learning, decisions, research/writing, data
inspection, developer exploration, UI review, and delivery workflows. These exercise
reusable native components and offline HTML, rather than installing separate apps.
Run the original Generative UI/HTML suites plus
`RichExpansionTests|RichLifecycleTests|RichTemplateContractTests|RichTemplateInteractionTests`.
The template suites cover every catalog entry, all twenty recipe families, documented
`herm-ui` examples, mixed dashboards, all form controls, and linked multi-series
charts. HTML examples execute in the real offline WebKit host to check input changes,
quiz scoring, and reset. Optional `HERM_TEMPLATE_REVIEW_DIR` writes native captures
at 320/640/1000pt and HTML snapshots without relaunching Herm.


### Task and development visual replies

Generated replies support native `code`, `findings`, and `workflow` blocks in version 2.
Code has a bounded, selectable monospaced viewport and an explicit Copy code action.
It displays commands without executing them. Findings show severity, detail, optional
location, and recommendation. Workflow steps show ordered proposed work or supplied
outcomes; every non-proposed status requires evidence and the view is labelled
Reported snapshot. Generated evidence remains an assistant claim, not live provider state.
Comparisons adapt to columns at wider sizes and visibly mark the selected option;
checklist details align beneath their labels. All use existing theme and action tokens.

The generation catalog guides planning, debugging, code review, CI-log review,
runbooks, configuration, onboarding, research, and budgeting toward appropriate
combinations of supported components. Simple answers still use Markdown.

| Block | Version-2 payload |
| --- | --- |
| code | `code`, optional `language`, `filename`; up to 64 KiB of code |
| findings | `items: [{id,title,severity,detail,location?,recommendation?}]`; severity `info`, `warning`, `critical`; up to 200 |
| workflow | `items: [{id,title,status,detail?,evidence?}]`; status `proposed`, `running`, `passed`, `failed`, `blocked`, `skipped`; up to 200; non-proposed states require nonblank evidence |

These formats participate in readable projections, exports, saved artifacts, and
registry-driven rendering tests. Filenames and finding locations are display text,
not filesystem access or executable actions.


## Runnable command cards

Version-2 `command` blocks render selectable shell text with Copy and Run in Terminal.
Use one block per step, in execution order. For example:

```herm-ui
{"version":2,"id":"drizzle-setup","title":"Drizzle setup","fallback":"Run bun run db:migrate, then bun run start after the migration succeeds.","kind":"native","blocks":[{"id":"migrate","type":"command","payload":{"command":"bun run db:migrate"}},{"id":"seed","type":"command","payload":{"command":"bun run start"}}]}
```

The card shows the local working directory before execution. Run uses this Mac's
session Terminal tab, with the selected worktree/project directory or Home when
unbound. The generated payload cannot override that directory. Each explicit Run
opens a fresh shell (reusing an unstarted initial shell), selects it and opens the
Terminal inspector. Existing jobs and partially typed input remain untouched.
Split shells remain alive; the new command is shown as a single focused pane.
Commands are not chained across cards: inspect the first result before running the next.

Run is available only while the original reply revision is loaded in its owning
profile/session and Generative UI is enabled. The action rechecks those conditions
and the captured directory at click time. Historical artifacts from other sessions
remain copyable; opening them never executes anything. Output, interruption and
shell lifetime belong to the existing Terminal workspace. A click is not a verified
success result, and it does not create verification evidence.

Commands are limited to 512 UTF-8 bytes and one line, without control or invisible
format characters. This stays below the initial PTY line buffer while its shell
starts. Longer scripts belong in copyable `code` blocks or project files.
Generated Run opens no additional shell once a group contains 16 shells; reaching
that limit or losing the directory
produces an in-card error. HTML remains offline without an execution bridge.
The generation recipes now include ordered database setup, dependency installation,
focused tests and development servers.
