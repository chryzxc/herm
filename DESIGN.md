# Herm — Design Specification

This document is the source of truth for Herm UI behavior and styling. It has
five parts, and each has a different job:

1. **Purpose and principles:** why Herm looks and behaves the way it does.
2. **Design system:** the foundations (color, status, type, spacing,
   elevation, motion) and shared components that every surface is built from.
3. **Layout and interaction rules:** hierarchy, stability, states, and
   mutations. These apply to every surface.
4. **Surface specifications:** one section per surface, describing only what
   is specific to it.
5. **Engineering rules and review checklist.**

When a surface spec and the design system disagree, fix the spec. New surface
specs follow the template in Surface specifications.

## Purpose

Herm is a native macOS menu-bar control surface for a local Hermes
Agent session. It is an operational workspace, not a decorative dashboard or a
second task manager. The interface must make live Hermes state easy to scan,
safe actions obvious, and missing capability honest.

This document is the source of truth for UI decisions. When implementing or
reviewing a view, prefer the rules here over generic macOS defaults or a visual
reference from another project.

### Product naming

Use **Herm** for client UI, navigation, local companions, and default chat identities.
Keep **Hermes** for the backend agent, its connections, commands, API contracts,
profiles, shared configuration, and the official Hermes Desktop client. Preserve
user-configured bot and agent names. `make naming-contract` guards default labels
and common client-branding regressions; backend references still need copy review.

## Product principles

1. Hermes owns operational data. Herm renders canonical sessions, agents,
   tasks, tools, and runtime state; it only owns presentation state.
2. Scan first, inspect second. Dense lists show status and a short summary;
   full payloads are disclosed after explicit selection.
3. Show real state or an honest empty/unavailable state. Never use sample
   activity, invented counts, placeholder output, or guessed capability state.
4. Actions are narrow and visible. Mutating controls need a clear label,
   confirmation where appropriate, and an in-place pending state.
5. Compact does not mean tiny. The menu-bar surface keeps labels and metadata
   legible at a 12pt minimum.
6. Motion supports state change; it must never delay work or obscure a status.

## Design system

Every Herm surface is assembled from the foundations and components in this
part. A surface spec may choose layout and content. It may not invent a new
color, type size, radius, status hue, or panel treatment. If a need is not
covered here, extend this part first, then use the new entry.

### Visual direction: a calm native workspace

Herm feels like one considered macOS workspace: a quiet navigation rail, a readable
context list, one primary working canvas, and an optional inspector. Content leads;
chrome helps the user orient, act, and recover. **Liquid Glass is the default skin.**
Its translucency belongs to structural chrome and floating controls; the reading
surface stays calm and legible in both macOS Light and Dark appearances.

The design has two layers:

1. **Shared foundation:** information hierarchy, navigation, component anatomy,
   spacing roles, action placement, focus behavior, and stable layouts. These rules
   apply to every skin, including the default.
2. **Skin presentation:** semantic colors, shape, radius, outline,
   material, selection treatment, texture, and motion. Resolve them through the
   shared Dock components, `DockThemeStyle`, and palette. A skin is applied to the
   foundation; it does not replace the navigation or change what an action does.

- **One dominant work area.** Conversation, document, board, or tool content gets
  the most space and attention. Inspectors support that task and remain collapsible.
- **Quiet boundaries.** Separate regions with spacing and subtle surface contrast.
  Use a hairline when separation needs it. Do not stack borders, shadows, and inset
  cards around ordinary content. A card groups a distinct interaction or object.
- **Readable hierarchy.** Titles, body, and metadata have clear roles. Use existing
  semantic typography and spacing; do not shrink all text to fit more controls.
- **Progressive disclosure.** Keep the primary action visible. Put secondary
  configuration and diagnostics in established menus or inspectors. Stop, approval,
  recovery, and actionable errors must remain easy to reach.
- **Purposeful color.** Neutral skins keep neutral interactions. Character skins
  retain their authored accents. Status and identity colors communicate meaning;
  they do not recolor all chrome.
- **Action shapes.** Use `DockThemeShape.action` for buttons, not capsule badges.
  Plugin controls inherit the skin without adding a second border to nested inputs.
- **Stable feedback.** Hover and focus clarify controls without shifting neighbors.
  Motion follows the skin and accessibility preferences, never delays an action,
  and does not replay on routine refreshes.

The office scene and Bot characters remain Herm's expressive identity. Their
lighting and animation belong to those surfaces; ordinary pages share the same
calm workspace structure without reproducing the scene's decoration.

Selected text navigation remains recognizable without hover. Liquid Glass uses a
tonal fill without a leading marker; other skins retain their markers. Inverted, underlined,
and neon skins retain their own selection vocabulary. Selected icons use primary
ink (canvas ink on inverted fills). Compact text navigation and inspector tabs use
this shared treatment. Icon-only rails and sidebar toggles use filled active glyphs
and outline inactive glyphs without persistent boxes or selection bars. Selected content rows use a 1pt contour
so translucent material cannot erase their state; pull request and issue cards rely on that contour and their
themed fill without an additional leading bar. Hover alone never signals selection.

### Content-first layout contract

Use the same calm structure on every page, in every skin. Let the work itself
be the largest visual element: use a single reading surface, align its header and
body to the same content edge, and keep supporting actions in the existing header,
inspector, or a compact footer. Do not add a card around each paragraph, row, or
piece of metadata. Group related rows with spacing and a divider; reserve a card
for a distinct object or interaction. Do not nest a card solely to add decoration.

Search fields use `DockSearchField` for a consistent themed surface, placeholder,
inline clear action and Escape behavior. Draw the prompt in metadata ink without native
dimming. Pass an optional result label for a file count.
Use a separate reset only when it also clears other filters. Keep page controls
in flow for lists and forms. A compact empty state pairs its icon with the
heading and keeps the next step directly below. Use inset separators in lists.
Keep navigation glyphs the same size when selected.

Use `DockSpacing` for recurring relationships: 4pt within a label, 6pt for a
compact icon and label, 8pt between related controls or rows, 12pt within a group,
and 16pt between groups and at compact workspace edges. Page-level gutters use
20pt where the surrounding layout permits. Keep peer items aligned and give related
actions the same `DockButtonSize` on their common container. Use the shared
44pt row and 36pt dense-row metrics where the existing component calls for them;
allow content to grow for text scaling rather than clipping it to a fixed height.
Do not make a page less legible merely to match another page's density.

Keep primary content and controls readable in Light, Dark, Glass, and character
skins. Surfaces, text, focus and selection resolve through the theme; status and
identity use the shared semantic palette. Color has a job and is accompanied by
text, an icon, or position. Keep feedback in a stable existing slot and leave
space around the composer or footer so content does not hide behind it. Check
narrow windows, long labels, hover, keyboard focus, disabled, empty, loading, and
error states when changing a component. Preserve each skin's authored geometry
and material while applying the same hierarchy and spacing relationships.

### Skin refinement

Shared action faces follow each skin’s material. Phosphor uses a green key, High Contrast and
E-Ink print primary actions in reverse, Swiss and Capiz underline them, and Notebook uses a
marker stroke. Mechanical keys expose a bottom lip that recedes on press. Switches on instrument
skins slide a ridged thumb along a narrow slot. Canopy curves two opposing corners, Capiz clips
four facets, Ares clips one corner, and Island uses capsule controls (control-role wells taller
than 44pt keep a 22pt radius instead of a stadium). Those silhouettes carry
through cards, selection, and inputs. Machinery and paper skins seat the composer against its tray.

Every palette keeps its authored identity. Raised surfaces separate from the canvas,
secondary text remains quieter than titles, and metadata stays readable. Neutral
skins retain graphite interactions; paper skins retain warm stock; character skins
keep their own accent hue. Clay, Dusk, Storm, and Glass use restrained depth so
adjacent controls do not merge into broad shadows. E-Ink and Swiss retain their
minimal geometry and monochrome/editorial composition.

Warm Light and Clay use shallow relief. Dusk
uses a narrow glow. Search, task plans, and split columns enter a few points
from their opening edge and fade in place on dismissal. Bot status gestures
rest during live window and split-divider resizing.

Changing skins reveals the new appearance at the pointer in one visible window. Floating skins spread horizontally before rounding out; mechanical skins use a straight wipe. Switch thumbs lengthen briefly between stops and checkboxes reveal their mark from its leading edge.

Enabled actions retain stationary hover feedback. Pressing uses the existing skin-specific compression. Surface
reveals drift 5pt for floating skins, 7pt for springy skins, and 3pt for quiet skins;
mechanical and snap skins fade without travel. These are rendering transforms,
not layout changes. Settled surfaces do not animate continuously.

### Color roles

Theme-resolved tokens live in `DockComponentStyles.swift`. They are backed by
`DockThemePalette` in `DockTheme.swift`. Views never use system label,
separator, or window colors, or ad hoc literals.

| Token | Role |
| --- | --- |
| `dockCanvas` | Base canvas for windows, the notch, and HUD panels |
| `dockSurface`, `dockSurface2` | Raised content, such as signage cards and inspector groups |
| `dockSurface4`, `dockControlSurface` | Controls, hovered cards, and segmented tracks |
| `dockPrimaryText` | Titles and body text |
| `dockMarkdownText` | Message and long-form Markdown text, at full primary contrast |
| `dockSecondaryText`, `dockSectionText` | Supporting text and section labels, faded to about 5.2:1 so primary text leads |
| `dockMetadataText` | Timestamps, counts, and IDs, faded to about 4.6:1. High Contrast keeps its authored inks for both |
| `dockBorderLight`, `dockBorder`, `dockBorderStrong` | Dividers, panel hairlines, and contours |
| `dockAccent`, `dockAccentMuted` | Interactive emphasis, the selected tab, and selected fills |
| `dockInfo`, `dockMerged`, `dockReview` | Blue informational context, violet merged PR/closed issue outcomes, and teal reviewer/assignment context; appearance-aware across every skin |
| `dockSuccess`, `dockWarning`, `dockDestructive` | Health and outcome of non-task state, such as quota, verification, and mutation results |
| `dockOnAccentText` | Text on a filled accent control |

`DockAccentColor` in `DockAccentPalette.swift` owns the approved solid reference
palette: teal, amber, violet, coral, blue, orange, pink, green, cyan, indigo, and
tangerine. Solid artwork, avatars, dots, and data marks use `.fill`; those values
stay identical in Light and Dark. Small text and symbols use `.color`, which
adjusts only enough for 4.5:1 contrast. Never lighten the solid fills into pastels.
Every skin retains these semantic colors. Source identity colors remain authoritative.

Live work and answer-needed indicators use the shared blue working tone across the session rail, inspector, bot activity, automation, and overview; labels and icons continue to identify their state.

Skin interaction is separate from semantic color. Glass uses neutral gray actions and
selection. Clean uses neutral graphite actions, selection, and hover; project badges use stable
identity colors from the shared palette, as do project folders and configuration inventory marks. Character skins keep their authored interaction hue, such
as Dusk lavender, Phosphor green, Terminal mint, Classic brass, and Warm Light brown. Cool Blue
may use blue because it is that skin's identity. Never assign blue globally to
primary or secondary controls. Theme surfaces and selection live in `DockTheme.swift`;
shared components inherit them. `make color-contract`, included in `make check`,
rejects new feature-local color literals.

Interaction and task lifecycle keep separate meanings, using the same color
families. Lifecycle uses the status tones below.

### Status tones

`DockStatusTone` (`DockDesignSystem.swift`) is the only lifecycle palette for
work: sessions, bots, Kanban tasks, and background work. Office bubbles and
bot eyes always draw on dark sign ink and use `signageColor`. SwiftUI chrome
uses `color`, which follows the shared theme-aware accent palette.

| Tone | Meaning | Office status | Motion |
| --- | --- | --- | --- |
| `attention` | Blocked or waiting on the user | Blocked | Fast pulse (0.7s) |
| `working` | Running now | Working | Pulse (1.1s) and shimmer |
| `review` | Waiting for review | Review | Still |
| `queued` | Ready but not started | Queued | Still |
| `complete` | Finished, or idle with nothing pending | Idle | Still |
| `inactive` | Status is not current (stale or offline) | Not current | Still |

- Always pair a tone with a text label. Color alone never carries state.
- Tone hues color the dot, the card border, the shimmer, and the short status
  label. Titles and detail text stay in text tokens.
- Stale or offline data keeps its last content but switches live tones to
  `inactive`, labelled "Status not current". A finished result stays
  `complete`.
- Per-agent identity colors are separate from status. They never replace a
  tone.

### Typography

`DockTypography` in `DesignSystem/DockDesignSystem.swift` is the source of truth
for standard point sizes, weights, font designs, and Markdown heading sizes.
Feature views use `.dockFont(.body)`, `.navigation`, `.conversation`, or another
semantic role. Native text uses `DockTypography.size(_:scale:)`; do not copy
standard point sizes into feature views or renderer defaults. The explicit-size
modifier is reserved for artwork and specialized presentation sizes.


The Density preference supplies one inherited native sizing value across window and
floating chat presentations, including the session list, conversation, activity,
and composer, as well as other workspace pages and independent preview panels.
Code, diffs, terminal text, and chart labels resolve the same scale at their native
rendering boundary. Human-readable metadata uses the 11pt role rather than ad hoc
9pt labels. Fixed artwork and avatar symbols retain their intrinsic geometry.
User bubbles, streaming replies, and completed replies share the
conversation role; titles, previews, controls, and metadata retain their semantic
hierarchy. `dockFont` and native Markdown resolve that value exactly once.
Never magnify the workspace with a render transform or scaled AppKit bounds:
drawing, pointer events, and text selection must share native coordinates.
Display resolution and pixel alignment remain system-owned.
Compact uses the same native sizing as Default and 80% density-aware spacing,
prioritizing readability while reducing insets; existing saved Compact selections are retained.

Session and group-chat list titles use scaled 13pt text, previews use the 12pt
body role, and timestamps use 11pt metadata. Inline session renaming matches
the title font.

Markdown table headers and cells use the surrounding reply body size, including
the inherited window-mode sizing. Headings and fenced code derive their sizes
from that body size; native code measurement and its copy/language controls
must update when the presentation size changes. Workspace text, shared inputs,
inspector tabs, and chart labels use `dockFont` or explicitly resolve the inherited
scale when a drawing API requires `Text`.

System font for prose and labels. Monospaced for IDs, timestamps, durations,
command-like values, and section labels. Roles live in `DockTypography`.

| Role | Spec | Use |
| --- | --- | --- |
| `pageTitle` | 16pt semibold | Page headers only |
| Card / row title | 12pt semibold | Signage-card titles, compact empty-state titles |
| `body` | 12pt regular | Body text, empty-state detail |
| `control` | 12pt medium | Buttons, tabs, and footer actions |
| `metadata` | 11pt regular | Dense metadata beside an established 11pt component |
| Status label | 11pt semibold, tone hue | The short state on a card outside a pill |
| `machineMetadata` | 11pt monospaced | Relative time, durations, IDs |
| `metric` | 20pt semibold rounded, monospaced digits | Measured figures on monitoring surfaces, such as remaining quota |
| `sectionLabel` | 10pt semibold monospaced, uppercase, 0.6 tracking | Section labels via `DockSectionLabel` and `DockSectionHeader` |
| Navigation label | 13pt regular; semibold when selected | `DockNavRow` labels |
| Identity name / role | 13pt semibold / 11pt regular `metadataText` | Two-line identity in a header bar (Bot name over its role) |
| Pill label | 10pt regular | Metadata, state, or counts inside the shared capsule. Counts can use tabular digits. |

- Body text and standalone actions are never smaller than 12pt. Inline pill actions
  use the pill label role. 11pt is for metadata and status labels outside pills.
  10pt is for uppercase section labels and pill labels. Navigation labels use 13pt.
- Use sentence case for actions and uppercase only for section labels.
- Truncate only compact summaries. Expanded content wraps and stays selectable.
- Completed conversation activity starts expanded when its response has no text or images, and remains manually collapsible.
- Expanded Bot dispatch replies use a neutral `dockCard` with a light
  hairline, 10pt corners, and 12pt internal padding; no leading identity rule.
  Keep 12pt between the activity pill and reply, and 8pt above and below the
  expanded group so it stays clear of neighboring activity and message content.

### Spacing, size, and shape

| Token | Value | Use |
| --- | --- | --- |
| `DockSpacing.micro` / `tight` | 4 / 6pt | Inside a card, and between dot and label |
| `DockSpacing.control` | 8pt | Between controls, and card padding (vertical) |
| `DockSpacing.group` | 12pt | Compact insets, between sections in a list |
| `DockSpacing.section` / `page` | 16 / 20pt | Page gutters |
| `DockControlMetrics.compactHeight` | 28pt | Default text actions, icon controls, header-bar actions, and HUD chips |
| Inline header action | 24pt | `DockIconButton(size: 24)` inside a `DockSectionHeader` |
| Section header | 30pt | `DockSectionHeader` row height |
| Navigation row | 32pt | `DockNavRow` height; 18pt icon column, 10pt gap, 10pt horizontal padding |
| Header bar | 56pt | The identity-and-actions bar at the top of a pane; 8pt horizontal padding, 4pt between actions |
| `DockControlMetrics.standardHeight` | 36pt | Standard form action groups and modal footers |
| `DockControlMetrics.hitTarget` | 44pt | Minimum hit target (`dockHitTarget()`) |
| `DockControlMetrics.cornerRadius` | 8pt | Inputs and compact controls |
| `DockControlMetrics.paneRadius` | 10pt | Signage cards and inspector groups |
| HUD radius | 12pt | Floating HUD panels only |
| Capsule | — | Status pills, chips, tab indicators |
| `DockLayout.hairline` | 0.5pt | Fine rules and outlines. Signage cards use 1pt (1.5pt emphasized) |
| `DockLayout.paneDivider` | 1pt | Boundaries between workspace panes and along inspector edges |

Shared controls and surfaces resolve their silhouette through
`DockThemeShape`. The default silhouette is the continuous rounded rectangle
defined by the radius tokens above. Custom themes may replace that silhouette
without changing layout or hit targets. Origami uses clipped opposing corners
on controls and panels, plus one quiet crease in the top trailing corner of
larger surfaces. Status pills and other semantic capsules remain capsules so
their meaning stays consistent across themes. Use `.dockPill` for text-based status,
metadata, count, and inline action pills. It supplies regular text and density-aware
horizontal/vertical insets (8/3pt standard, 6/2pt compact). Prefer `DockStatusPill`
for lifecycle state with a glyph and `DockMetadataPill` for linked or static metadata.
Callers supply content and semantic color, not local font sizes, weights, or padding.
Segmented controls, avatar overlays, and meter geometry retain their own components.
The card contract rejects new hand-built label capsules.

Themes also set `DockThemeStyle.material`, `selection`, `chrome`, and
`animates`. Glass matches macOS Liquid Glass: an 82% neutral window tint in Light
and 88% in Dark over AppKit
`NSGlassEffectView` (macOS 26) (page canvases and the sidebar stay clear), frosted
cards, chips and inputs, shadowless controls and native `glassEffect` floating panels (`dockFloatingSurface`), fine material edges, and
`DockPaneBackground` under sheets and overlays.
Popovers and sheets use `dockPopover` and `dockSheet`, which apply the shared
opaque themed canvas to their content and native presentation background. This
includes the popover arrow. Layered panes use that same opaque canvas. Light
Glass cards, fields and floating surfaces have translucent white bodies (60–80%)
with a bright specular rim and a faint graphite edge, so the desktop reads
through softly. Dark uses a deep graphite canvas, pale text and a softer white rim.
Inline cards and fields place their 72% surface tint above the material blur in
both appearances. Keep the main window’s glass backing visible through the canvas.
The window uses one native glass layer, clipped to its panel silhouette; do not
stack a full-window SwiftUI glass effect over it, which adds broad reflections
across the reading surface.

Surfaces must be theme-aware. Never paint a box, field, chip or track with
`fill(Color.dockSurface…)` / `.background(Color.dockControlSurface)` directly:
use `shape.dockSurfaceFill(fallback)` (glass on Glass, `fallback` elsewhere),
`shape.dockSelectionFill(isSelected, fallback:)` for selected rows,
`.dockPaneTint(color)` for full-width header/column tints (clear on Glass), and
`dockFloatingSurface` for menus and popovers. Skeletons, avatars and status
pills keep plain tints. Only floating panels use elevated (native,
shadow-casting) glass. Buttons use shadowless glass in both modes, with opaque
graphite tint on primary actions and a frosted secondary body. Inline rims adapt
to the appearance: a visible dark contour on Light and a light contour on Dark. Light
controls place white frost above the blur material, with darker supporting ink
and a neutral tint on selected tabs. Inline glass is shadowless, and no `.shadow` is stacked on
glass. E-Ink inverts selected tabs and disables all animation. Swiss drops
card fills and strokes (`chrome: .open`), marks selection with a 2pt accent
underline, and uses a single-rule composer (`DockSkinPresentation.Composer.line`).

Clay molds controls with paired light and dark shadows (`emboss`) and round
corners. Pixel (`geometry: .pixel`) steps its corners, uses 3pt outlines and
hard shadows, and disables animation. Notebook (`.sketch`) draws slightly
uneven pencil outlines on ruled paper (`backdrop: .ruled`) with highlighter
selection. HUD (`.chamfered`) cuts opposing corners, adds corner brackets to
cards, draws a faint grid, and marks selection with a leading accent bar. Storm
uses a matte Tokyo Night palette: slanted rain over a low skyline with lit
windows and horizon haze (`backdrop: .rain`), quiet indigo surfaces, muted blue
primary fills with pale text and thin blue outlines, and `.bar` selection with
a solid leading marker. Controls and card rims have no multicolor gradients,
gloss, or neon glow. Hover strengthens the fill and outline.
Skins with `accentGradient` add a top-down sheen to primary buttons.

### Elevation

There are three semantic levels. Their rendering is owned by the active skin.

1. **Canvas.** The primary reading and working surface, with divider-led lists or
   plain content. Nested tools share this surface rather than drawing another window.
2. **Grouped surface.** A distinct object, form group, or interactive artifact.
   Use shared card primitives. Open-layout skins may express the group with spacing
   alone; solid skins use tonal separation; Glass uses its shared material treatment.
   Status-tinted signage is reserved for actual status-bearing work objects.
3. **Floating surface.** Menus, popovers, dialogs, and scene HUDs. Use the existing
   shared floating/modal/HUD components for the relevant presentation. They own
   material, contrast, contour, and depth.

Do not hardcode opacity, radius, or shadow to imitate a particular skin in a feature.
Character skins may use their centralized stronger outlines or shadows; feature
views must not add competing effects. Keep focus and selection visible in every
material. Reserve leading selection markers for navigation, never decoration.

### Motion

Menu rows, cards, tabs and list selections fade their fill or outline in place.
Status text fades in its own slot. Overlay panels travel at most 7pt and dismiss
in place. Voice search staggers arrivals by at most 75ms. Explicit chat, task,
review, inspector and replay jumps use short glides without overshoot. Keep
trackpad physics, history restoration and live follow under native control.

Shared tab tracks carry their themed selection artwork
between choices with matched geometry (0.22s). Only artwork moves; text, hit targets,
and destination views retain identity. Navigation glyphs grow by 8% on selection;
icon-only rail destinations retain the shared selected surface. Shared hover controls
retain stationary hover feedback. Navigation rows ease their selection in place (0.18s). Expanded
page content, modal bodies, and loading placeholders use one subtle 6pt rise and
fade on first appearance (0.22s); headers and layout footprints stay fixed.
These effects animate only presentation, retain view identity, and never delay
input or data. Shared disclosures fade their contents with a small upward offset
while their caret rotates. Retained disclosures centrally animate their reveal and
collapse (0.2s), keeping nested inputs mounted and disabling hidden interaction
immediately. Any section that inserts content under an animated toggle uses
`.transition(.dockPanelReveal)` (or `DockDisclosureGroupStyle`): it clips the height and
isolates child geometry, so the body never slides over its siblings or drifts from stale
frames. Never reveal a section with a bare fade or `.move(edge:)`. Shared progress meters ease only their fill as confirmed values change (0.22s);
section counts use a short numeric transition. Pending-action labels use the shared
loading indicator and fade between confirmed and pending text. `DockLoadingIndicator`
uses a two-by-two mosaic in the active skin's accent or the enclosing status tone.
Core Animation lifts and brightens each tile in clockwise order. Reduce Motion
and motion-free skins show all four tiles at rest. Native layer loops
centrally honor Reduce Motion and host visibility. Shared effects also honor still
skins, while Bot status artwork does not. Native loops release
animations on dismantle. No extra continuous animation clock is introduced.
Visible decorative loops keep their cadence during scrolling, momentum and divider drags.
Resizing changes the geometry of a recorded face without restarting its expression.
A hidden host or Reduce Motion skips new face strips. Shared decorative clocks and repeating layer animations target at most 30 fps on battery, 20 fps in Low Power Mode, and 15 fps in the background under either condition. Slower clocks keep their requested rates. The system controls the final display cadence. Preserve loop duration and phase when power or focus changes. Hidden surfaces may stop scheduling presentation work without changing the underlying agent state.
Reduce Motion and motion-free skins suppress shared motion, including press
scaling and inherited explicit animation transactions at themed roots. Disabled
controls do not compress. Existing skin-specific feedback curves remain in use.

- Use `dockEase` for state transitions (0.16–0.22s). Pressed controls scale to
  the skin's `pressScale`.
- Each skin sets a `motion` personality that `dockEase` reads, so views never
  pick curves per skin: `glide` (default soft deceleration), `snap` (Hermes:
  0.6x pace, fast ease-out), `mechanical` (Monochrome, Cool Blue, Terminal,
  HUD, Ares, Brutalist, Swiss: 0.7x, no overshoot), `bouncy` (Cartoon, Clay:
  springy overshoot), and `float` (Glass, Dusk, Storm, Island: slower
  weightless settle). Hover and press feedback use `dockFeedback`; under
  `snap` the active state paints in the current frame and only the return
  eases, as in the Hermes desktop.
- Bubbles and cards appear with a short rise-and-fade (about 0.24s). A status
  or task change may pop once.
- Live loops are the status pulse and the shimmer sweep (1.6s). GitHub loading skeletons use one slow opacity breath (1.2s) instead of a sweep. The running
  chat indicator draws a borderless 40pt Bot in a fixed 56pt slot. Real activity starts
  and completions trigger reaches, tilts, double nods, sideways peeks and skips, with a short
  crouch, soft landing, and an echo of the current activity glyph. Rapid updates
  blend from the current pose. New tool rows fade in within their own bounds.
  Changes in live activity do not animate the transcript's height.
- **The reply comes first.** A finished response shows its message in full primary text,
  its actions, then one metadata-size line: steps, pull requests, commits, test result, subagents and
  failures, in plain text without color. Every other visual waits until that line is
  opened. Nothing about the work sits above the reply once it has finished. Live steps stay above, where
  the reply streams in below them. A turn without a reply keeps its activity on its own.
- The chat's latest reply adds what is happening now to that same line, truncated to fit: a pulsing dot,
  "Running in background", how long, and the last output of a process the turn started or checked,
  matched by its process ID. With nothing running it names the last step instead. Older replies keep the plain line.
- Messages to other Bots and cards assigned to them are conversation, not steps. In a finished turn they stay centered
  between the reply and the steps line, open or closed, and are left out of the step count and list.
- Opening that line on a turn with three or more steps shows its activity ribbon: a 5pt bar placing each step by its recorded start and end, then
  counts by kind, lines added and removed, and failures. Kind hues are decorative and
  always repeat beside a labelled icon; a failed step ends in a 3pt destructive tick. The bar
  is left out unless every step has recorded times. It never animates.
- Under the ribbon, an opened turn lists what it left behind in one well: pull requests
  opened with `gh pr create`, commits, and its last test run. Results are read only from the command that produces them, never from
  a printed log, and a rerun replaces the earlier test result. A segmented bar appears
  only when passed, failed and skipped counts are known.
- Web steps list the sites they returned as chips that open the page. A failed command
  shows its last three output lines, scrubbed of secrets, beside a destructive rule.
  Both appear only in an opened, finished turn, never while steps stream.
- While a turn runs, step counts by kind sit on the elapsed-time line so a new step never
  changes its height. They are dropped when they do not fit.
- A finished Bot message shows the first line of its reply, or why it failed, below the pill.
- A step that started subagents lists them beneath it in one well: avatar, name,
  latest activity or summary, the model with its provider's mark, tools, files written, tokens and elapsed time. Two
  or more add a count by state and a shared time axis, so parallel and sequential work
  look different. Only running lanes carry a sweep, advancing on the same second. Rows keep
  their start order, six show before "Show more", and unreported facts are omitted.
  A stopped worker leaves the folded list immediately. In the expanded list its elapsed
  time stays at the reported duration or the difference between confirmed timestamps.
  Hide the time when neither is available.
  A worker running as a Bot shows that Bot's avatar. Other workers share a face
  seed and follow the selected appearance. The Subagents tab shows the same
  avatars, which move only while the worker runs. In the chat their
  expressions play from a recorded loop, since many can run at once, so they do not follow the pointer.
  The working ring marks a running worker and a corner badge
  names every other state. Each opens the worker's journal. Once every worker of a step finishes, its rows fold into
  the collapsed turn, which keeps their count. A step that stops, steers or continues a worker shows
  that worker too; one turn shows each worker once. The link comes from the worker IDs in the
  step's stored result, so it is the same on every gateway and in a chat opened after the workers
  started. A worker that cannot be matched to one call is left out
  of the chat and stays in the Subagents list.
- Steps show the real mark of what they used when Herm bundles it (`ToolArtwork`): the file type,
  terminal, Git, GitHub, npm, Python or a connected app. Search sources show the site's own icon.
  Anything else keeps its plain icon; never substitute a lookalike.
- Tool rows show reported progress while running, as a determinate line in place of the
  sweep when Hermes gives a percentage, "Failed" with its reason, and a
  warning pill when Hermes flags the output as risky. Web and session searches show
  how many results came back, reads show line counts and writes show size; memory, skill and schedule changes show Hermes' message.
  Disclosures keep the short `dockEase` transition. Gestures stay within the
  reserved area and its vertical padding.
- Under Reduce Motion, every loop stops, disclosures are immediate, and
  geometry changes snap.
- In a Bot huddle each working Bot takes a 2.6s turn: a thought bubble pops
  above it, types the headline of its latest step (or shows thinking dots
  when none is known), then bursts into sparks that drift to the next Bot.
  Bubbles float at one height above the lead's head, so the row never shifts.
  While a crew is working, the row's names, timer and steps sit under the
  huddle, lined up with the lead, so the bubbles never cover them.
- Decorative Bot motion pauses with the host and honors Reduce Motion.
  Working avatars and their tiles animate on native layers. A solo working Bot
  pauses its surrounding huddle clock until a partner joins. Live activity and
  the notch carry status while visible in the background.
- Bot status motion is one choreography, `BotStatusMotion` in
  `Bots/BotStatusMotion.swift`, used by every avatar that shows a status
  (chat working Bot, notch, quick preview, sidebar rows, activity panel).
  Working runs the reach, tilt and hop loop. Approval or clarify shakes at the
  top of every 2s beat. Done hops once when a Bot finishes, or again when
  another result lands; in the notch, which carries status, it also hops when
  it appears and repeats every 6s until the result is opened. Never pose a status Bot by hand at a call site.
  `BotAvatarView` applies it already; a bare `BotFaceMark` with a status mood
  adds `.botStatusMotion`.

### Components

Use these before building anything new. They live in `DockDesignSystem.swift`
and `DockComponentStyles.swift`.

| Component | API | Use it for |
| --- | --- | --- |
| Page header | `DockPageHeader` | The one title row of a full workspace destination |
| Expanded page | `DockExpandedPage(title:subtitle:help:close:content:)` | Any full-window expanded layer; owns the title row, Close, and Esc (see `docs/expanded-pages.md`) |
| Section label | `DockSectionLabel(title:count:)` | A static in-page label with no disclosure or actions |
| Section header | `DockSectionHeader(title:count:isExpanded:style:actions:)` | Any group label that has a count pill, a disclosure, or trailing actions |
| Navigation row | `DockNavRow(title:icon:isSelected:showsUpdateBadge:style:action:)` | One destination in a navigation list or page-local nav (tabs down a pane, settings categories) |
| Inline tools | `DockToolGroup { … }` | Adjacent compact icons share a single interaction treatment. Reserve a filled face for active tools. |
| Closable tabs | `.dockWorkspaceTab(selected:hovered:)`, `DockTabCloseButton` | Shared tab selection and close affordance across inspector and chat strips. Keep targets stable and preserve native drag surfaces. |
| Floating panel | `.dockHUDPanel()`, `.dockRaisedPanel(shape)` | One themed surface and shadow for transient overlays. Use the shaped variant for a custom outline. Content inside `.dockPopover` uses `.dockMenuSurface()`. |
| Floating tools | `DockFloatingToolbar { … }`, `DockToolDivider()`, `.dockToolInset()` | Group adjacent actions over a canvas, map or document. Keep spacers outside each group so the work stays interactive between them. Inset text, text menus and counters with `.dockToolInset()` so they don't touch the panel edge. |
| Icon button | `DockIconButton(icon:label:isProminent:isBusy:size:style:action:)` | Icon-only actions in header bars (28pt) and section headers (24pt) |
| Copy button | `DockCopyButton(_:label:accessibilityLabel:presentation:iconSize:color:confirmationColor:)` | Copy actions that confirm in place with a temporary check. Use .toolbarIcon to match the adjacent icon button target. Otherwise use icon, text, or icon-and-text presentation to preserve the surrounding control treatment |
| Status dot | `DockStatusDot(tone:size:pulses:)` | State beside a title; `pulses` only on live rows |
| Status icon | `DockStatusIcon(state:size:)` | Compact, consistent workflow, check, and GitHub lifecycle marks. Running uses the shared loading indicator. |
| Loading indicator | `DockLoadingIndicator` | Shared indeterminate loading mark for buttons, rows, and placeholders. The existing control size sets its footprint |
| Activity mark | `DockActivityIndicator(state:role:)` | Running uses the shared loading indicator. Done, approval, question, and failed use status glyphs. `role` sets size: `.compact` 10pt, `.inline` 14pt, `.badge` 15pt on an avatar corner with a canvas ring, `.row` 20pt in the 34pt notch avatar column |
| Status pill | `DockStatusPill(tone:text:symbol:)` | A standalone state, such as an inspector status or an offline marker |
| Signage card | `.dockSignageCard(tone:emphasized:highlighted:)` | One unit of work in a list: a session, task, or bot |
| Shimmer track | `DockShimmerTrack(tone:)` | Indeterminate progress under a working card |
| HUD panel | `.dockHUDPanel()` | Panels floating over the office scene |
| List row | `.dockListRow(isHighlighted:)` | Dense divider-led operational rows |
| Inspector group | `.dockCard(padding:)` | Grouped detail inside an inspector |
| Buttons | `.dockCompact`, `.dockPress`, `.dockSecondary`, `.dockPrimary`, `.dockLink`, `DockActionLabel` | Compatibility alias, icon controls, outlined actions, the local primary action, inline navigation, pending state; text-action size is inherited |
| Inputs | `.dockGlass`, `.dockSwitch`, `DockTabBar` / `DockTabButton` | Text fields, toggles, local scopes (never native `.segmented`) |
| Choices | `DockMenuPicker`, `DockOptionPicker`, `DockSegmentedPicker`, `DockSelectionList` | Pick one value. Use short titles and put the full path or explanation in the option's `detail` |
| Values | `DockStepper`, `DockSlider`, `DockDateField`, `DockDateEditor`, `DockColorField`, `DockLabeledRow` | Number, date and color entry, and a label with its value on one line |
| Menus | `DockMenu`, `.dockContextMenu`, `DockMenuLabel` | Button menus and right-click menus. A right-click menu whose conditions are all false does not open |
| Dialogs | `.dockAlert`, `.dockConfirmation`, `.dockRename`, `DockDialogWindow` | Messages, confirmations and renames. Use `DockDialogWindow` only where no SwiftUI view owns the question |
| Presentations | `.dockSheet`, `.dockPopover` | Sheets and popovers |

**No system-drawn controls.** Every control comes from this library; `make native-control-contract`
rejects the SwiftUI and AppKit ones. `docs/native-controls.md` lists the replacements and the few
exceptions, such as file panels and the edit menu inside text.

**Shared edges.** Text, icons and rules in a pane start and end on the same vertical lines as the cards
beside them. A borderless control that pads its own label for a hover fill must also use
`.dockEdgeAligned()`, which moves the fill into the gutter and keeps the label on the line. Disclosures
that hold full-width rows use `DockDisclosureGroupStyle(indentsContent: false)`.

Horizontal and vertical three-dot menu icons use Phosphor's bold paths at the
existing control size in every menu. They inherit the
control's themed ink and retain its orientation.

**Signage card anatomy.** Row 1 has the status dot, a one-line 12pt semibold
title, and trailing monospaced metadata such as relative time or "Current".
Row 2 is indented to the title and has the status label in the tone hue plus
` · ` and one detail line in secondary text. A working card adds a shimmer
track below. Padding is 10pt horizontal and 8pt vertical. The border is the
tone at 35% opacity. It rises to 90% for `attention` or an emphasized card,
and to 60% on hover. Hover raises the fill to `dockSurface4`. The whole card
is the button.

**Navigation row anatomy.** An 18pt icon column with a 15pt Lucide icon, a
10pt gap, the 13pt label, a flexible spacer, then at most one trailing
element: a count badge or an "Update"-style pill (10pt semibold, tone hue on
a 16% capsule of the same hue). Rows sit in a 2pt-spaced stack with an 8pt
radius. The whole row is the button.

**Section header anatomy.** The uppercase `sectionLabel` in `metadataText`,
an optional count pill (secondary text on a `surface4` capsule at 80%,
minimum 18×16pt), then, for a collapsible group, a 10pt chevron-right that
rotates 90° when expanded. Trailing actions are 24pt `DockIconButton`s; a
refresh action passes `isBusy` so its spinner replaces the icon in place. One
header style serves every group; do not mix title-case disclosure rows with
uppercase labels in the same pane.
Chats sidebar section headers (Recents, Agents & Groups, Pinned, Projects,
Automations, and the status sections) are quiet: a 12pt `metadataText` icon
(the layout picker's icon for the same group) leads the default 12pt medium
section label in `secondaryText`. The icon and divider, not a heavier weight,
separate sections from session rows. In All, hairline `divider` rules, inset
12pt, frame only expanded sections: one above the section's header and one
above the next section's header. Collapsed sections next to each other have no rule.

**Page header anatomy.** Full workspace destinations start with a text title
and subtitle aligned to the page gutter, with actions on the right and a
hairline divider below. Do not add a decorative destination icon beside the
title. Use the shared `DockPageHeader` treatment. In windows, Calendar is the
reference: one full-width 52pt title row above the page’s panes. Titles and
leading sidebar toggles use the same 16pt gutter after traffic-light clearance.
Keep the title row above split panes when a page's list collapses. Chat uses
three full-height panes with independent title rows: the session list owns the
traffic-light clearance and sidebar toggle, the conversation owns its session
identity and actions, and the inspector's tabs reach the top of its
pane. When the chat list is collapsed, its restore toggle moves into the
conversation header with traffic-light clearance.
Toolbar icons do not initiate window movement; blank title-row space remains draggable.

The leftmost title row shows a build pill before the sidebar toggle: violet **Dev** for
development builds, blue **Nightly** for nightly builds, and no pill for stable
releases. A terminal glyph marks Dev and a moon-and-stars glyph marks Nightly;
each pill has a subtle tinted outline. Monochrome skins use their neutral equivalents. Settings → Updates
uses the same pill and includes the short commit when supplied.
The build icon gently appears when the pill mounts; Reduce Motion and motionless skins show it immediately.
Explicit bundle channels override the debug-build default.

The session mode switch uses a borderless 28pt track, 24pt visible segments,
12pt control labels, and 44pt-high click targets. Selection follows the skin's
shared fill or marker treatment without an additional underline.

**Session rail.** The rail is shown by default whenever the column fits it. Chat has a
stacked-cards Show/Hide session rail icon immediately before Conversation actions. The summary card includes Needs attention (current approvals,
questions, and value prompts), Tasks (the selected session's Hermes todo plan),
Subagents (this session's delegated workers, identity and status without activity
descriptions; live state overrides history, and nonterminal history without live
evidence is status not current, not inferred complete). Worker rows open the
selected worker's work journal. Open work journal opens the roster in the same
on-demand inspector tab. Subagents never appears in the + menu or empty-state grid.
Checkpoints (`rollback.list` for the session workspace; Show diff
inline and a confirmed Restore that is disabled mid-turn and reloads the transcript
Hermes rewinds), Plan (see below), Outputs (the existing session artifact index), Pinned items
(canonical message pins), and Workspace (path and a matching fresh Git snapshot).
Omit sections without data.
Plan lists the plans this session owns, re-read every 2 seconds: Hermes `/plan` files
(Markdown under the session workspace's `.hermes/plans/`, excluding `reviews/`, whose
file name the chat mentions, newest first), then files linked with **Add to rail** in a
plan file tab's header (a local preference per session; **Remove from rail** there or
in the row's context menu unlinks). Progress comes from the file's checkboxes; agents
rarely tick them, so a plan without any falls back to the session's Hermes task list,
counting only steps a task names unambiguously (titles of six or more characters) and
labelled `from task list`. A row then shows a `DockProgressBar` (complete tone),
`N/M done`, `N blocked` and **Next up**. With neither it reads "No progress yet: neither
the plan nor the task list marks its steps." and offers a **Track progress** `.dockLink`.
That action, and the same `.dockSecondary` button in the file tab's header, only
attaches a context chip asking Hermes to name its task list after the plan's steps;
Herm never edits the plan or ticks steps. A linked file that is gone or unreadable
shows "File not found." in the warning color with Remove from rail, never old numbers.
Selecting a row opens the file tab in Plan view.
The rail and document preview refresh from the same local file revision. Visible
previews pick up external edits and atomic saves during reading and review.
Tasks and the composer reuse `TodoPlanTaskList`: in-progress tasks first, pending
tasks next, and completed/cancelled tasks last, preserving original order within each
group and original slots for identity. The active task has a progress indicator,
semibold title, accent status, and shared selection fill. With reduced motion or a
non-working session the indicator is static. The rail's Tasks label names the active
task even while collapsed; pending tasks are never labelled as in progress.
Workspace uses the palette's amber folder icon and violet branch icon, adapting to
monochrome skins. Expanded details lead with the project name and secondary path,
followed by labelled Branch and Latest commit rows with their existing Git icons.
These are disclosures with the same bounded inline scroll area as Changes and PRs.
Rail sections expand and collapse immediately so the scroll areas and neighboring headers settle together.
Keep Needs attention first, including while editing the order. Automatic order moves active
Tasks and running Subagents ahead of the remaining sections, in that order. The header menu
offers Collapse all and Reorder sections. Collapse all closes every disclosure in this session.
The inline editor lists all movable sections with labelled up and down actions. Done saves
a changed order across chats on this Mac. Restore automatic order clears the preference.
Section identity preserves expansion across moves. Workspace uses DockCopyButton beside
the path and branch. Copy the full path even when its display uses a tilde.
Rail disclosures align their caret and 14pt icon to the first title row, keeping
wrapped titles, task summaries, and secondary metadata below that shared line.
Pull requests uses the same section disclosure, icon, count, and 280pt list cap;
individual PR rows show inline details without a second disclosure and open dedicated inspector tabs.
New references reuse previously loaded cards and fetch details for newly discovered PRs.
Refresh session rail explicitly updates every referenced PR and retains existing cards on failure.
PR membership requires an explicit URL in the selected chat/tool input or a single-PR
result from a targeted `gh pr` operation. Broad list, search, and history results do
not establish membership. Live tool activity must have a mounted response owned by
the selected session; detached turn buffers are never discovery inputs. Rail identity
and cached repository paths include the owning profile/session and backend. Session
switches clear the old todo projection, including when two profiles use the same
session ID. Pins retain their existing session/profile/generation guards, and outputs
are filtered by their scoped session identity. Restoring or unselected chats omit summaries.
Output file rows use the shared `ArtifactFileIcon` renderer at the compact row size;
links and interactive outputs retain their semantic icons. Output rows preview images
or local text in a dedicated preview tab. View all outputs selects the third panel's
Artifacts tab. Pin rows show their preview and author inline and jump directly to the message.
Respond in chat reveals the pending
request at the transcript tail and focuses the composer; the rail never duplicates approval or credential submission controls.
Outputs refresh on mount, after a turn, and on manual refresh using ArtifactIndexStore;
failures retain prior outputs with an unavailable state. Session/profile identity and
request generations prevent results from one conversation replacing another's summaries.

The icon has no background fill; accent ink indicates that
the rail is open. The optional rail sits to the right of the transcript and
composer below their shared header. Below 800pt of actual conversation-column width,
hide both the rail and its toggle and release its reserved space to chat. Keep the
visibility preference so widening the column restores the rail if it was open.
When available, it uses a 320–360pt width with inset, content-height cards over the conversation's
continuous background. The rail has no full-height fill or vertical divider; its
repository heading, Changes row, and PR section share one floating card. Use
`dockCard(isQuiet: true)`: a solid theme surface and neutral hairline without glow
or decorative edges. Glass and typographic skins retain their shared treatments.
The heading uses the repository name or "Session overview", with 12pt secondary text and an overflow menu for Refresh session rail;
the pending spinner occupies that same 24pt slot. Hide the entire PR section when
there are no linked PRs, including its divider and heading. When no section has data,
show a compact empty state inside the same card with the general
description "Session details will appear here." Pending and
unavailable states stay in the card and never claim that failed data is empty.
Changes appears only for a fresh snapshot matching the active session/worktree,
with unique file counts and tracked text additions/deletions measured against HEAD.
Git status describes the worktree, so sessions sharing it share local edits; the rail
does not infer which session authored each change.
New files contribute to the file count; the count tooltip explains that untracked
and binary lines are excluded. Without readable line counts, show the file count.
Changes and the PR group are disclosures. Changes discloses changed files; selecting a file
opens its session preview tab. PR rows show branch, author, readiness, and line counts
inline and open closable session-scoped tabs. Expanded Changes and PR details use the
same 280pt maximum scroll height, shrinking to fit shorter content.
Keep View all changes below the bounded file list so it stays available during scrolling.
At eight change rows, show a DockSearchField above the list. Match current and previous
paths and count unique matching files. Keep an active filter visible if the list shrinks.
Label staged rows in metadata ink. Keep the warning for unavailable plans, outputs,
pins and PR details visible in the disclosure label even when collapsed.
View all changes selects Source Control; activating a PR opens its own full detail tab
without changing the fixed GitHub selection. These actions never change the center's Chat mode. Inspector requests
are scoped to session identity and consumed after tab restoration. Clean repositories
omit the row; unavailable snapshots show an in-card retry note. The transcript's native
scroll viewport spans the full session panel, with its scrollbar at the outer right
edge. The conversation and session rail share one canvas. The message content and
composer reserve the rail's width so the rail cards stay clear of the scrollbar.
Visibility is presentation state and starts hidden. Other session modes retain
their existing layout. The rail contains only PR overview links found in the active
session's loaded messages and tool results, deduplicated by repository and number.
Link discovery runs in the background and reuses results for unchanged messages and tool calls.
It never substitutes the repository PR list. Each entry shows fetched title, PR number,
repository, and readiness. Refresh uses the shared GitHub transport/detail store. Loading, empty, and unavailable
states remain inside the rail; failed refreshes label retained details as last
fetched. Session identity remounts the disposable projection to isolate results.

**Header bar anatomy.** Identity on the left, actions on the right, a hairline
divider below. Identity is a 28pt avatar and a two-line stack (13pt
semibold name, 11pt role). When the identity can be switched, the block is a
button with a trailing chevrons-up-down icon and the standard hover fill; a
fixed identity shows neither. Actions are 28pt `DockIconButton`s: quiet ones
first, then at most one `isProminent` action (the pane's create action) last.
Bot avatars add no surrounding outline in any theme.

**Interaction states.** Every row, header, and icon button uses the same
four states:

| State | Treatment |
| --- | --- |
| Rest | No fill. Icon and label in `secondaryText`; section labels in `metadataText` |
| Hover | `surface4` at 60% (rows) or 70% (icon buttons); icon and label lift to `primaryText`; collapsible headers lift the label to `secondaryText` and the chevron to full opacity |
| Selected | Theme `selectedFill`, accent icon, semibold label, and a 3×14pt accent capsule on the leading edge |
| Busy | A mini `ProgressView` replaces the icon in the same frame; the control is disabled |

A prominent icon button sits on accent at 14% (24% on hover) with an accent
icon. Hover transitions use `dockEase(0.16)` and are disabled under Reduce
Motion. Hover is never the only way to find an action: trailing actions stay
visible at rest in their quiet color.

**Navigation identity.** Chats keeps its speech bubbles; Integrations uses a puzzle piece
for configuration, and Artifacts uses stacked files for saved outputs across
the rail, compact navigation, and inspector. Bots uses the robot glyph.
The Chats rail button overlays a compact badge without changing its footprint:
the shared running spinner plus the unread completed-session count (capped at
99+), independently visible. Deduplicate pinned/index rows, omit hidden sessions,
and prioritize working over unread for each session. Keep the selected bot's
session index refreshed while the workspace is visible, including other pages.
The running mosaic follows rail visibility independently of inspector expansion. Disconnected state stops the live spinner. The tooltip and accessibility value
explain both states; Reduce Motion and motion-free skins keep the spinner static.
The badge owns a cached aggregate from the filtered sidebar publisher, independent
of parent view rendering and transcript deltas. Publish only changed aggregates.
Composite the loading mark in its own layer, and skip session
polls while the workspace is hidden or disconnected; do not refresh immediately
on every navigation remount.
The Bots icon uses the same compact overlay. Show a running mark or a higher-priority
needs-attention mark, with an independent unread count. Combine Bot and group
states from the connected gateway caches without polling from the rail.
Pinned GitHub, Tasks, and Kanban icons reuse their existing data feeds. GitHub
counts changed pull requests until opened. Tasks shows an amber Needs you dot,
and Kanban shows a static blue dot while tasks are running. These badges start
no polling and update only when the displayed count or status changes.

**Iconography.** Chrome uses only the vendored Lucide catalog
(`LucideIconName` and `LucideIcon` in `PullRequestCenter.swift`) at a 1.8pt
stroke. Sizes are fixed per slot: 15pt in a navigation row, half the frame
in an icon button (14pt in 28pt, 12pt in 24pt), 12pt for a switcher chevron,
and 10pt for a disclosure chevron. Views may pass SF Symbol-style names
through `LucideIconName.from(systemName:)`, but an unmapped name falls back
to a document icon. When a destination needs a new meaning (for example
Issues → `circleDot`), add the glyph and its mapping to the catalog rather
than reusing an unrelated icon.

**Empty state.** Use a 12pt semibold title and 12pt secondary detail,
top-leading, inside the same container the content would occupy. It says what
will appear or what to do next.

**Buttons and inputs.**

- Shared icon-and-text labels inherit the same foreground ink for both parts.
  Do not assign metadata gray to action icons: filled Glass and neon actions
  need their on-accent ink, while secondary and destructive actions supply their own.
  Repository navigation uses `record` (circle-dot) for Issues and `gitPullRequest` for Pull requests.
  Repository activity branch pills use compact metadata sizing with 6pt horizontal
  and 2pt vertical insets; linked branches retain their underline and navigation icon.
- Every clickable text label must be distinguishable at rest. Use
  `.dockSecondary` for outlined actions and `.dockPrimary` for the
  one primary action in a local section. Both inherit the same size: 28pt by
  default, or container-level `.dockButtonSize(.standard)` (36pt) or
  `.dockButtonSize(.accessible)` (44pt). `.dockCompact` is a compatibility alias
  for `.dockSecondary`. Hosting roots default to
  `.dockCompact` so an unstyled action still looks interactive. Use
  `.dockPress` for compact icon controls. Native bordered styles are not used.
- Use `.dockLink` for inline navigation and Show more/Show less. Its persistent
  underline remains recognizable when a theme's accent is monochrome. Ordinary
  `Link` controls need the same treatment unless their label already has a
  button surface or a navigation icon. Linked `DockMetadataPill` values include
  an underline and `navigationIcon` (external arrow or internal chevron);
  static metadata has neither.
- `.dockHover` is only for labels that already communicate interaction: rows
  with navigation cues, tabs, icon actions, and chevron disclosures. Never use
  `.plain`, `.borderless`, or `.dockHover` for a standalone text action. A
  tooltip, pointer change, or hover-only color/outline is not a resting cue.
- Menu toggle labels use the normal leading row inset, with a visible checked
  or unchecked box at the trailing edge. Do not reserve a blank leading gutter
  for an invisible checkmark.
- Action buttons for on/off modes keep their size during presses and state
  changes. The shared marker fades in at the bottom of the existing control
  footprint and stays visible while on. Expand, collapse, panel visibility, and
  popover controls use their own glyph or action label for state. Switches use thumb
  position and a check or mechanical ridges.
  Checkboxes retain their checkmark reveal. Use `DockMotion` for these state
  changes so Reduce Motion and motion-free skins show the settled state
  immediately. Disabled controls dim their existing state cues.
- Secondary and compact action outlines remain visible in every skin,
  including Glass and open chrome. Keep disabled outlines and labels visible
  with reduced emphasis. Text labels use at least 12pt; pending feedback stays
  in the same control. Preserve keyboard activation and native focus indication.
- Action labels use `DockTypography.control` (12pt medium) and themed text. Primary
  actions use `dockPrimaryText` over the canvas with a 14% accent tint,
  increasing to 24% on hover and 30% while pressed, with an accent contour. In
  Glass they are accent-tinted interactive glass (like `.glassProminent`) with
  `dockOnAccentText` labels; secondary actions are plain interactive glass.
  All shared action styles show hover/press feedback and suppress hover emphasis
  when disabled. Keep theme geometry, material, and reduced-motion behavior.
- Keep icon controls visually compact but give them a 44pt minimum hit target.
  The exception is `DockIconButton` inside a header bar or section header:
  its hit area is its 28pt or 24pt frame, and neighbouring actions keep at
  least 2pt between frames so pointer targets never overlap.
- Use `.dockGlass` for text input. Native `.roundedBorder` fields are not
  permitted, because their warm fill breaks the palette. Inputs and compact
  controls use an 8pt radius and `Color.dockControlSurface`.
- Disabled controls stay legible and explain why they are unavailable through
  nearby text or capability guidance.
- An action that calls Hermes keeps its footprint while pending. Use
  `DockActionLabel` rather than replacing nearby content or allowing duplicate
  submission.

### Tooltips

SwiftUI controls use the shared `.help` / `.dockHoverTip` renderer. After a
450ms hover, show one non-activating, mouse-transparent child panel above the
host content; never draw a tooltip inside a row or scroll container. Nested
controls show the smaller control's help. Empty help shows nothing. Use 12pt
control text, a fully opaque native window with a solid themed canvas, and a
hairline border. Wrap long text at 320pt with at most 12 lines. Prefer the
requested edge with a 6pt gap, flip
at the display edge, and try the other sides if clamping would cover the hovered
control. Keep a visible gap beside the control and stay inside the display bounds.
Dismiss on pointer exit, click, typing, scrolling, host movement/resizing/hiding,
or source removal. Preserve hover on initial attachment and cancel pending display
when the source is removed.
Informational tooltip windows never prevent normal notch/workspace dismissal.
Profile previews use the same panel behavior with a rounded opaque surface,
clear corners, and a native shadow.

### Themes

**The foundation is shared; skins supply its expression.** Liquid Glass is the
default presentation, not a mandatory material for other skins. All skins share
navigation, content order, component anatomy, action placement, and spacing roles.
They may vary color, shape, outline, shadow, texture, selection, and motion through
the central style and palette. Skins share the macOS system font; code and other
explicitly monospaced content retain their semantic typography.

The native unified title row remains 52pt with title-bar clearance. Keep workspace
identity, current context, and contextual actions in one header hierarchy. Use
sentence-case labels and quiet counts, and omit decorative pills and icons. Avoid
redundant dividers under title rows. Clean is the opaque porcelain alternative with
12pt controls, 16pt panes, and graphite actions. In Light, a white reading canvas
sits within a cool gray frame and pale raised panels. Fine graphite outlines
define the frame, cards, search wells, segmented controls, and composer chips.
Selected items retain a stronger tonal fill and focused inputs have a clearer rim.
Clean Dark uses the same hierarchy with graphite surfaces and softer edges. Open-layout
skins retain their unboxed treatment rather than inheriting Glass panel chrome.

The skin popover, Appearance settings, and onboarding share a gallery card. Use a group inset around the preview, match its corners to the host card, and inset captions and checkmarks another 4pt horizontally and 2pt below. Keep the candidate skin’s controls inside the preview.

**Skin identities.** Each skin has a short material signature in the gallery.
Glass is native Liquid Glass with a neutral graphite tint (it absorbed the old macOS skin); Clean is porcelain.
Hermes mirrors the Hermes desktop: GitHub Default neutrals, Nous blue, 4pt
square controls, and its etched filler art as a whisper backdrop
(`backdrop: .etching`, inverted in light); Ares uses oxblood and bronze;
Monochrome is a graphite ledger; Cool Blue is a steel blueprint; Warm Light
is cream stationery. Cartoon uses inked stickers; Phosphor uses green
scanlines; Terminal uses a near-black shell canvas, cool off-white text, thin dividers, and mint selection bars.
Existing selections of the original Terminal skin resolve to Phosphor.
Brutalist uses a dotted print grid; Origami uses folded ivory;
Dusk uses plum and lavender; Retro uses silver desktop bevels. E-Ink is
high-contrast print; Swiss is an open red-accent editorial layout; Clay is
soft terracotta; Pixel is an indigo arcade; Notebook is ruled cream paper;
HUD uses cyan crosshairs; Storm uses Tokyo Night indigo with neon rain.
Canopy pairs a matte evergreen canvas with a fine leaf vein in its lower corner.
Capiz uses pearl-edged ivory panes and deep teal underlines. Hi-Fi pairs graphite
faceplates with fine amber tuning marks and a recessed composer. High Contrast
follows macOS appearance with bold outlines, inverted navigation, a selection
checkmark, a thicker keyboard marker on text actions and a stronger composer edge. These are centralized skin treatments, the
exception to the default flat chrome rules: patterns stay faint and static,
surface shadows stay local, and semantic status hues retain their meaning.

Retro reverses navigation labels on navy, Pixel on pink, and Phosphor on green.
Rows with independent status colors use the same ink as a contour instead.
Capiz places its teal rule inside the facets on a pearl-green wash. Swiss keeps
the rule alone. Notebook marks the full row with a darker lower stroke.
Storm insets its rounded bar. HUD and Origami keep bars clear of cut corners.
Active cards retain a visible edge even on outline-free skins.

Navigation and tabs honor the skin's selection treatment (inverted ink,
underline, marker, bar, or tonal fill). Composers use the skin's panel radius,
outline and material details without changing their footprint. Patterned skins
use distinct static scanline, dot, rule, grid or crosshair backdrops; Clean,
Glass, E-Ink and Swiss keep their canvas clear. No decorative loops.

**Adding a built-in theme (standard).** Add a `DockBuiltInTheme` case in
`DockTheme.swift` and its `DockThemeID` shortcut. The `title`, `detail`,
`appearance`, `style`, `hermesSkinID` and `baseRoles` switches are exhaustive
(no `default`), so the compiler lists every place to fill in. Then:

1. Pick `appearance` honestly: `.system` only for themes with distinct light and
   dark palettes (`baseRoles(_, dark:)`); native-material themes (Glass) must be `.system`.
2. Set `style.material = .glass` for Liquid Glass; `usesNativeMaterial` derives
   from it. Never special-case a theme id in views; add a `DockThemeStyle` knob.
3. Read colors only through `Color.dock*` tokens and `DockThemeStyle.current`.
4. Run `DockThemeContrastTests` (text/icon contrast) and
   `everyThemeSatisfiesTheThemeStandard`; both iterate `allCases`.
5. Switch to it from a light skin and from a dark skin without relaunching;
   window appearance is reset per window in `applyToApplication`.

Herm has one global theme preference stored under
`hermes.dock.theme.v1`. Glass is the default and follows the system
Light/Dark setting. On macOS 26 and later, its light appearance uses clear native
glass with a restrained frost layer, a translucent window tint, and
darker text and dividers to retain contrast over dark backdrops. It composites
graphite role colors over the native material; the
other themes keep opaque authored canvases. Hermes palettes map stable skin IDs (`default`, `ares`,
`mono`, `slate`, `daylight`, `warm-lightmode`, `poseidon`, `sisyphus`, and
`charizard`) to semantic Herm roles. Daylight and Warm Light force light
appearance; the other Hermes palettes use dark appearance. Theme selection is
Herm-owned presentation state and never invokes Hermes skin commands or changes
Hermes configuration.

Skins own semantic component styling roles in `DockSkinPresentation`. Views
consume these roles rather than theme IDs. Skins must preserve the sidebar,
navigation destinations, control order, message alignment, and workspace layout.
**Retro** is a Herm-only skin with square gray panels and Win95-style bevels
(`bevel`): cards and buttons are raised with light top-left and dark
bottom-right edges, pressed buttons and text fields are sunken, selection is
inverted, and nothing animates.

New skins extend the centralized styling contract and reuse shared components
rather than forking feature views. Native text updates both fonts and colors
when the theme revision changes.

Theme palettes resolve canvas, layered surfaces, text, selection, controls,
dividers, accents, success, warning, destructive, and message fills. Every
Herm surface consumes these semantic tokens: navigation, workspace,
conversations, composer, inspectors, repository tools, settings, popovers,
menus, sheets, and confirmations. One shared theme store drives every window.
The selected theme also sets the application appearance (Light, Dark, or system
for the Glass skin), so AppKit text, nested hosting views, menus, and sheets
resolve colors under the same theme. Every hosting root, including split-view
panes, applies the themed default text color and control tint. Views must not
use system label, separator, or window colors in themed surfaces, and content
that bakes colors into attributed text must re-render when the theme revision
changes, even if its text is unchanged. Unknown local or hub skins remain visible as
read-only inventory and are disabled until an explicit Herm palette mapping
exists.

A hosting root names its theme surface: `dockThemedRoot(surface:)` takes `.app`
(the default, which follows the skin) or `.cameraNotch` (always Onyx, because the
notch is black). The surface sets the window appearance, the color-scheme pin
and the chrome theme in the environment in one place. Shared components
(buttons, cards, wells, pills, tabs, fields, selection, hover, icon buttons) read
their shape, outline, bevel, material and selection style through
`@DockChromeTheme` or `dockChrome { view, theme in … }`, never through
`DockThemeRuntime.current`. A new themed component does the same. Then it renders
correctly on any surface without a notch-specific branch.
`make theme-surface-contract` (part of `make guard`) rejects direct skin reads
in notch views and shared components. Bot faces are the one
deliberate split. The skin colors the face, and the chrome theme inks its
outline, badge rim and queued ring, so a Brutalist bot stays Brutalist on the
notch with a light outline. An explicit preview skin (the skin gallery) inks
itself.

### Workspace shell

When a workspace write fails, show one persistent message with a **Retry Save** button. Keep it visible until the latest revision is saved. Do not rely on color alone.

Every desktop destination renders inside `DockWorkspaceShell`
(`DesignSystem/DockWorkspaceShell.swift`): a tinted chrome frame (icon rail and
title row, `Color.dockSidebar`) around one rounded content card painted with
`Color.dockCanvas`. Pages never paint their own frame, corner or card edge.

- Left-hand panes inside the card (session lists, navigation) use
  `Color.dockCanvas` so the curve stays visible. Only the rail and title rows
  use `dockSidebar`.
- The title-row divider comes from `DockWindowChrome.titleRowSeparator`, which
  draws only on flat skins; the card edge divides the row elsewhere.
- The card border and mask start below the full title row at both densities.
- Shell metrics (margin, radius, flat) live in `DockShell`. Change them there.
- Shared splits give each pane its allocated size without consulting the content's
  intrinsic width. Divider and window drags update the outer bounds immediately.
  Content reflows during the gesture on a lower-frequency clock and settles
  at the exact size on release, keeping its mounted state and reading position.
  Use the same split for list/detail pages and local review.
- Use `.dockShellPane()` for panes inside the card and `.dockShellChrome()` for rail and title rows.
  `make shell-contract` (part of `make guard`) rejects raw `dockSidebar` and `sidebarBackground` in pages.

#### Chats sidebar gateway scope

With multiple gateways, the first slot of the Chats bot rail is a gateway menu
with the current scope icon above a small All caption. It offers All gateways
and individual gateways. With one gateway, the All bots control shows only
the small All text. It sits flush with the top of the rail, aligned with the
session list. The avatar rows below follow the scope and keep each gateway’s
saved bot order. In All gateways, the rail is one list: dragging an avatar
moves it above or below bots of any gateway, and that cross-gateway order is
saved separately, so single-gateway orders do not change. New bots start in
their gateway's own order, primary gateway first. With the rail off, place the gateway
menu immediately to the right of New chat in a shared tool group beside search.
Use matching 32pt targets with quiet icons. A stack represents All gateways.
For a single selected gateway, show its device or network icon and a short name.
Keep the full name available on hover and to VoiceOver. Keep the menu enabled
when search and compose are unavailable. The Bots page keeps its
gateway chip and clear action above the list. Brief activity pills overlay the search row without moving
it. The shared activity icon leads each pill, followed by the bot's avatar, name,
and status text. Approval and clarification requests take precedence over a generic
waiting notice. The picker lists only bots on the chosen gateway and offers
All agents within that gateway. The All agents label stacks up to three actual
avatars from the current scope, with one per gateway before repeating a gateway.
Each foreground avatar cuts out the layer behind it so faces never bleed through one another.
It keeps the same footprint as a single avatar. In All gateways, it lists all visible bots grouped
by gateway. Picking a bot also selects its owning gateway. Selecting a gateway filters the lists without
changing the active chat, open tabs or inspector. Show gateway badges in the
combined list and omit them in a single-gateway filter. Compose always opens a new
chat at once, without a menu. It uses the filtered gateway and bot. In All gateways it stays on the open chat's
gateway, and with no bot filter it uses that gateway's current bot. The new chat's composer offers the gateway and
bot. Keep the sidebar filter unchanged.
Kanban worker transcripts are excluded from the Chats list, search, and unread inventory.
Refresh stays with the section actions. The sidebar status row and connection
popover offer Reconnect when a gateway is unavailable. Connecting and reconnecting
show progress in the same row. Replace an unavailable gateway's rows with this status
until its first or recovery refresh finishes. In All gateways, keep
other gateways' rows and counts visible.
For saved SSH gateways, Settings tests and popover reconnects use the same
Hermes Agent relay. A manual retry replaces a disconnected remote gateway’s
pending attempt immediately. If the connection is live and only the session
list failed, retry the read without disconnecting open chats.
Reconnect verifies access while a chat is loading. Session
and project refreshes can wait for the foreground transcript.
Keep Unread, Needs you, Running and Archived in the existing section order.
They follow the selected gateway filter. Needs you uses the shared session attention policy
for approvals, clarifications, password and vault prompts, desktop cards, pending connections
and gateway-reported waits or blockers. A live request takes precedence over running work.
Clear it on answer, expiry or settlement. Keep private input in its owning chat and show
only a generic request to open the chat elsewhere.
Disclose unavailable sources rather
than displaying a misleading zero. Read actions affect only the visible gateway scope. Pinned messages appear directly
under Pinned alongside pinned conversations. Each bookmark row shows its
conversation and, in the combined view, its gateway. The section count includes
both kinds of pins. Selecting a bookmark jumps to its original transcript row.
Background recents updates do not switch the selected chat or show a refresh
spinner. The connection warning follows connection state, not list updates.
Session rows reuse the sidebar's pin and project-menu lookups while scrolling.
The session list uses the shared overlay scrollbar, with the thumb drawn over the themed pane.
The scroll gesture pauses row hover without disabling sticky section controls.
While dragging the desktop divider, the sidebar and rich content reflow during
the gesture. Each pane uses its last placement cost to pace the next width
change. The sidebar combines fine pointer movement into fewer row layouts.
Rows keep their status while hover and title shimmer pause during the drag.
The divider follows the pointer and both panes take their exact widths on release.
A failed project chat read offers Retry in the expanded project. Project rows
open the session for the owning gateway and profile using its stored ID.

#### Workspace status bar

`WorkspaceStatusBar` (`StatusBar/`) is a 32pt chrome strip (`.dockShellChrome()`,
`dockBorder` top divider) along the bottom of the card, below the list and page, in the window and
the floating panel. The bar is off by default. Enable it with **Show status bar** in Settings or
the rail gear menu’s Status bar submenu. `WorkspaceStatusModel` gathers its input from specific
publishers (Edge tasks, routines, repository, plan, queue, pull requests,
Calendar), so it adds no whole-model observers. Optional local previews and test failures
use the active session's existing terminal workspaces.
New Git revisions and terminal verification events recheck test evidence without clearing the current local server. Turning the bar off stops its idle clock.
The opt-in simulator indicator polls only while the bar is visible and has local access.
Reopening the bar within the two-minute interval reuses the last result.
`StatusBarLayout.make` is the pure rule for what shows, in which order and tone (`StatusBarLayoutTests`).

- Status bar text uses regular weight. The attention count stands out with a filled warning glyph
  and a `.dockWarning` capsule with a tinted rim. Trailing warnings and failures use semantic icon
  color. Quiet mode and held counts use secondary ink, and summary links have a navigation glyph
  and underline. The Activity shortcut follows the action label in secondary ink. Compact layouts
  show the Activity pulse icon and keep the shortcut available.
- With default item settings, the visible bar shows the attention count and the trailing Activity button.
  The optional Tasks summary is on by default and shows read-only Needs you and To plan counts
  when those reads are available. Needs you adds fresh counts across connected
  gateways. To plan stays with the Mac’s task sources. Both reuse the Tasks cache.
  The visible summary refreshes automatically every five minutes. Local counts prepare
  in the background and combine with the newest peer counts as they arrive.
  Needs attention has a dedicated preview of approvals, questions, blocked cards, failures, and
  failing checks on the user's pull requests. The Activity snapshot uses the same attention inventory.
  Queued Bot work does not count as running. Each Activity preview uses its task’s
  gateway, bot artwork and reported status. Missing peer identities keep the task glyph.
  A Kanban card opens the board on its own gateway, including the main gateway.
- Gateway resources is on by default with the bar and has its own switch. One pill shows the
  peak resource name and percentage across the connected gateways. Its hover or pinned
  preview names the peak resource and percentage in the header badge. List the active
  gateway first. Separate gateways with inset hairlines. Pair each semibold gateway name
  with a server glyph and align its connection badge to the trailing edge.
  A compact status pill uses a success tint for Connected, a warning tint for Not current or
  Stats unavailable, and a destructive tint for Disconnected.
  Show CPU, RAM, and storage in that order. Each row pairs a resource glyph and label
  with a trailing percentage above a full-width meter. Show used / total capacity beside
  RAM and storage labels. Storage measures the volume that holds Hermes data.
  Shared warning ink marks 80% and above, destructive
  ink marks 95% and above. Compact, tinted badges distinguish High, Near limit, and At limit. The pill
  folds before other context when space is tight. Missing data never reads as zero or falls
  back to the Mac, and last readings are labeled not current after a failed refresh or disconnect.
- The default context beside Activity is the nearest meeting or enabled routine in
  the next 30 minutes. It opens that item directly. Mac meetings honor Calendar access and
  hidden sources, and the bar does not request permission.
- Settings can add eligible items alongside the schedule. Failed tests for the active repository fingerprint open
  their Terminal tab. Unpushed commits open Source Control. A reachable listener owned by a
  terminal in the active session and directory opens its local URL. These take priority over
  the other opt-in indicators, including queued prompts.
- Compact layouts shorten the schedule label to “Meeting” or “Routine” and keep the time.
  Task counts sit beside attention on the leading edge. Other context stays beside Activity.
  In normal mode, lower-priority items fold into a +N popover with the same previews and actions.
  Count gateway resources once regardless of gateway count. Keep Quiet and stale modes separate.
- Source control offers independent, opt-in branch, changed file and behind-upstream indicators.
  Use only current local Git snapshots. Show conflicts in destructive ink in place of the file
  count, with staged, unstaged and untracked totals in the preview. Hide zero file and behind
  counts. All three open Source Control. Behind uses the last known upstream revision.
- `BackendReach` decides per resource whether an item can work on the active gateway: Hermes data
  everywhere, Calendar on this Mac, and repository status, pull requests, local previews,
  verification, and simulators with the Local gateway. Unavailable items hide in the bar and
  say why in Settings.
- Modes share the same row. Quiet shows "Quiet until 14:30", the attention count, "N held", and
  End quiet. End quiet and Gateway resources share the same inline capsule sizing and
  regular-weight pill text.
  When space is tight, Quiet folds the held count first. Stale counts dim and become
  inert, with a reconnecting message when Hermes Agent is offline. After the selected idle period,
  a return summary chip can show "While you were away: 3 finished · 1 needs you".
- The pulse icon and ⌘J open the 344pt Activity popover with one status headline and at most two rows.
  Attention takes priority, then one running item or one recent result. A row opens its source
  when Herm can resolve it. Empty and offline states use the same status slot. Open Activity
  leads to the full workspace page through the existing rail destination.
- Running work combines task rows with the notch’s shared Bot activity board, so switching
  profiles keeps other running Bots visible without counting the same work twice.
- Hovering over a status item opens its own anchored popover after a short delay. Running work and
  review previews show their own items with a Bot avatar for a resolved identity. Quiet shows its
  expiry and notification behavior. Held notifications shows up to two recent updates and includes
  older updates in the count. End quiet, reconnecting, and the return summary each explain their status.
  The preview stays open while the pointer crosses to it. Clicking Needs attention, the held count,
  or the running count pins that item's popover.
  Clicking Activity or pressing ⌘J opens the Activity popover until dismissed.
  When the bar is hidden, ⌘J opens the Activity workspace directly.
- Right-click toggles items, opens Settings › Status bar, or hides the bar. Settings › Status bar
  groups items (Live work, Attention and review, Source control, Context) with the stalled threshold, floating panel,
  and return summary choices. The rail gear menu’s Status bar submenu embeds the same settings
  in a bounded scroll view. Keep the master switch, enabled count and Enabled only filter
  above the scroll area. Use icon rows with help text and keep unavailable reasons visible.
  `StatusBarPreferences` owns the on/off switch (`herm.statusBar.enabled`)
  and the visibility rule shared by the footer, Settings, and the keyboard shortcut.

### Text-action sizing

Priority is independent of size: primary, secondary, compact compatibility alias,
and modal styles use `DockButtonMetrics`. Default actions use a 28pt minimum height and 8pt horizontal insets.
Popover actions, section header actions, and actions inside list rows use a 24pt
minimum height. Popovers preserve explicit modal footer and approval target sizes.
Use compact icon buttons for familiar secondary actions with descriptive tooltips
and accessible names. Keep primary and destructive actions labeled. Modal form footers
inherit 36pt from `DockModal`; approval decisions use 44pt. Set
`.dockButtonSize(...)` on the common container, never on one button. Native
`.controlSize` does not resize Herm text actions. Labels must not invent heights
or vertical padding. Multiline content can grow beyond the shared minimum.
See [Button sizing contract](docs/button-sizing.md) for examples, audit scope,
exceptions by interaction type, visual verification, and the enforced source gate.
Legacy `.dockPress` is reserved for icons and content rows. Text actions, including
container-inherited styles in settings and connection management, must use
`.dockPrimary` or `.dockSecondary` so they inherit the shared size.

### Component color semantics

Use `.dockStatusPill(tint:)` for state labels. Keep the skin’s primary text on a
10% wash with a subtle rim. Pass the status fill for the wash and use readable
accent ink for small symbols. Triage and other neutral states use the standard
metadata surface. Solid urgent counts pair their fill with its own on-fill ink.

`DockCategoryTone` in `DockAccentPalette.swift` supplies category identity without
implying health or urgency. Calendar reminders are amber rather than warning
orange; task categories are teal; automation and review categories are violet;
modified files and integrations are cyan; renamed files are violet. Staged file
selection uses the skin accent. Additions are green and deletions red across all
diff viewers. Charts use solid fill roles and keep legends mapped to their data.

Ordinary IDs, branches, repository metadata, drafts, paused automations, unknown
readiness, and triage are neutral. Actual links and actions use the skin's
interaction accent. Never turn an ordinary identifier blue just to imply a link.
Global navigation and page titles remain neutral; put category color in the
content's meaningful marks. Never add color to fill space or imply a status
that the runtime/provider did not report.

The expanded floating workspace fills the panel vertically without extra top or bottom shell padding.

PR Summary branch-route icons use the shared violet `dockMerged` ink. Reviewer and
merge-warning icons use text-sized Dock glyphs to align with the first text baseline,
including wrapped warnings.

The Merge toolbar button uses a live Dock glyph that inherits the primary button's
foreground with its label, including on Storm's matte fill and Glass's filled surface.
Keep icon and text at the same contrast in every skin and interaction state.
PR toolbar actions inherit small control sizing, keeping Attach to chat and Merge close
to the adjacent 28pt icon controls while retaining 12pt labels and themed feedback.

PR Summary content cards use 20pt insets. Their section headers omit sidebar-only
leading padding and use 12pt semibold primary ink so titles and body share an edge.

PR Activity commit entries show a monospaced short hash as a visible link below
the message. Selecting it opens a read-only commit diff sheet using `DockExpandedPage`
and `SharedDiffView`, with a changed-file picker and addition/deletion counts.
The sheet loads that exact commit from GitHub, retains partial-coverage notices,
and offers retry on failure. Missing patches show an unavailable message.

Review actions group pull-request watching and guide actions in a compact menu. Raw submission diagnostics stay in the guide; startup shows a loading indicator. New review sessions wait briefly for project-directory confirmation, and active first turns wait for saved history.

Markdown GitHub pull request and issue overview links open the shared PR or issue detail view in chat’s Pull Request or Issue inspector tab
when GitHub is enabled in Settings and GitHub resolves the item. Each chat keeps
its own GitHub selection; opening a link leaves the conversation visible. Links retain
the browser fallback when GitHub is hidden, the item is unavailable, or the URL targets an anchor or subpage.

Chat’s Pull Request and Issue tabs use the standard 12pt inspector side gutters.

Open pull requests offer Edit beside Reviewers to select people with repository write access.
Changes require confirmation, preserve team requests, and refresh from GitHub.

PR merging uses `PullRequestMergeButton` in both toolbar and landing panel, hosted
by `PullRequestLandingView` so selection, requirements, confirmation, pending state,
and GitHub writes follow one path. The primary segment names the selected method;
the chevron shows repository-supported methods with descriptions and a checkmark.
Selection stays available when checks block immediate merging, including for
auto-merge. Unavailable requirements and blocked or queued merges disable the
main action; the dropdown opens requirements. Successful eligibility requires explicit confirmation
and provider revalidation. All segments share primary-button ink across skins.

## Layout and interaction rules

### Desktop session controls

Keep the gateway name and compact Screen and Mac actions in one composer row. Collapse action labels before hiding the gateway. Open Agent screen in a single session panel tab; expand the same viewer to full screen and return with Escape. Keep screen viewing, interactive control, and local command approval separate. Open local sandbox and remote screens in view-only mode and ask for each local command individually. Show the gateway’s setup command only for missing desktop packages. Copying it never runs it. Keep learning history read-only. Pass theme changes and turn events to installed plugins rather than duplicating their Memory and Git Review interfaces.

### Layout and information hierarchy

The shared workspace has four responsibilities:

| Region | Responsibility |
| --- | --- |
| Navigation rail | Chats, pinned global destinations, and access to remaining destinations |
| Context list | Sessions, agents, repositories, or records for the selected destination |
| Primary canvas | The selected conversation, document, board, or task |
| Optional inspector | Files, terminal, browser, artifacts, and detail for the current context |

Do not expose every capability as another permanent navigation layer. Keep global
navigation distinct from session-scoped tools. Existing destination pinning and
overflow provide access without making the rail a feature inventory. The selected
context and back/close behavior must remain understandable as panels open.

At narrow widths, collapse or switch supporting regions before compressing the
primary task into unreadability. Preserve selections, drafts, scroll position,
and keyboard focus when changing presentation. Tables, code, and other intrinsically
wide content may scroll inside their own bounded region; primary page layout must
not require horizontal scrolling.

The composer keeps text entry and send/stop as its strongest interaction. Group
attachments and queued work in the existing tray; constrain their growth and disclose
detail in place. Model settings, context usage, and workspace metadata remain
secondary. Do not move the input or navigation targets merely on hover.

The composer and session rail share the Effort selector. Show pending,
unsupported, unverified and stale states in its existing slot; refresh stale
state without repeating a write. Choices represent Hermes-offered inputs, not
an inferred final provider wire level, and a draft choice never changes the
global default. Show a differing Hermes route entry mapping beside the selected
input, including in its accessibility label, without claiming the final wire level.

Within a control tab, use this hierarchy:

1. Section label and a compact count or live-state label.
2. Current status and actionable exceptions.
3. Dense list or projection rows.
4. On-demand detail, forms, and confirmations.

The most urgent or active information belongs near the top. Secondary
diagnostics, history, and setup guidance follow it.

### Layout stability

- Do not insert or remove transient loading, retry, or projection-status rows
  above a page header or primary content. When that row disappears, the entire
  page jumps and disrupts the user's visual position.
- Put short transient status into a footprint that already exists: a page-header
  subtitle, a fixed status slot, or an in-place control spinner. Longer errors
  belong inside the affected section with stable placement; they must not
  reflow unrelated content.

### Connected workspaces

This is the default for **new features and changes to existing screens**. Start
with the question someone has when they open the feature. Give them a way to
see the answer and act on it in the same place. Keep the working list, editor
or inspector when it already handles the next step well.

| User question | Interaction to build | Working example |
| --- | --- | --- |
| What happened before this failed? | Scrub a timeline across aligned tracks. Pin a comparison point and inspect the selected event. | [Time Machine](docs/media/time-machine.webp), `ConversationTimeMachineTimeline.swift` |
| What does this depend on? | Trace connected nodes. Highlight the selected path and show its evidence beside it. | [Knowledge graph](docs/media/knowledge-network.webp), `KnowledgeGraphView.swift` |
| Which outputs belong together? | Arrange, zoom and select items on a canvas. Keep source links distinct from notes. | [Artifact canvas](docs/media/artifact-canvas.webp), `ArtifactsInspectorView.swift` |
| What changes if I move this step? | Edit a node or date and preview the consequence before applying it. | [Roadmap](docs/media/roadmap-schedule.webp), `ProjectRoadmapTrace.swift` |
| Where is work concentrated? | Show relative size and exact counts. Select a category to filter or jump to its rows. | [Change map](docs/media/change-map.webp), `TaskCurrentWorkView.swift` |
| Is this the right destination? | Preview the selected result without navigating. Confirm to open it. | [Command search](docs/media/command-preview.webp), `WorkspaceNavigator.swift` |

#### How to apply the pattern

1. **Choose one primary interaction.** A graph earns its space when the links
   affect a decision. A single preference still needs only a control. Do not
   turn every screen into a dashboard or leave a chart disconnected from its data.
2. **Bind both views to one state.** Selection updates the existing detail,
   editor or results. Keep the current gateway, scope, search and sort. Provide
   a clear way back. Inspecting an item must never start a run or send a draft.
3. **Make the meaning visible.** Use Herm typography, surface roles and status
   colors, including imported themes. Pair color with labels, shapes or icons.
   Use motion to follow a change, with a reduced-motion path. Keep missing data
   distinct from zero and explain how to recover from an empty result.
4. **Keep the action reachable.** At narrow widths wrap controls or move the
   inspector below the work. Offer a keyboard and VoiceOver route to the same
   selection as a gesture. Show focus separately from selection.
5. **Document the behavior in the owning surface section.** State the question,
   data source, selection effect, return path, narrow layout and missing-data
   behavior. Include a concrete example, not just a list of component names.

Keep the work visible while the selection changes. Maps use the viewport for
panning and zooming; the inspector describes the selected item. Distinguish
recorded links from user annotations without relying on color. In the timeline,
keep the comparison anchor dashed and the playhead solid. Keyboard focus
strengthens the selected column. Scrubbing changes only the inspected record.

Keep the same selection when switching roadmap views. Preview a proposed date
before applying it. A draft branch or approval is not a scheduled operation.
Use reported command outcomes and durations; missing evidence stays unknown.
A workspace miniature reflects content structure, not a capture of private text.

### Lists, statuses, and empty states

- Every row needs a stable semantic ID from Hermes or a locally owned
  presentation identity. Do not key state by a mutable title.
- Show status with both text and color. Color alone is insufficient.
- Empty states explain what Hermes must provide or what the user can do next.
- Session Pull Request and Issue warning rows use 8pt vertical padding so messages
  clear the filter-bar divider.
- Refresh failures retain the last successful projection, mark it stale, and
  show the error locally to the affected section.

### Confirmations and mutations

- Confirm persistent or externally visible Hermes mutations before sending them.
- State exactly what the action affects; do not use vague labels such as
  “Continue.”
- Ask with `.dockConfirmation` or `.dockAlert`. Escape always cancels, and Return never
  confirms a destructive action.
- In-turn steering is an exception: it is explicitly presented as an ephemeral
  correction and does not need a confirmation dialog.
- After a mutation, refresh or apply Hermes’ authoritative result. Do not
  optimistically fabricate a final state.

### Motion and accessibility

- Use `dockEase` for short state transitions (roughly 0.16–0.22
  seconds). Pressed controls scale to 0.96.
- Respect `accessibilityReduceMotion`: disclosure and pressed-state changes
  become immediate; continuous decorative animation is disabled.
- Do not rely on hover, color, animation, or an icon alone to convey state.
- Use accessible labels that include control purpose and disclosure state, for
  example “Agent A, running. Click to expand activity.”
- Preserve keyboard focus through refreshes and disclosures where SwiftUI
  permits. Textual output that may be copied should use text selection.
- Disable the system focus ring at themed roots and on custom focusable views.
  Keep keyboard navigation visible with a title underline, a short marker below
  an action, or a row fill. Keep text carets and selection visible.
- Drag and drop share one language from `DockDragMotion.swift`. An item a custom
  gesture moves pops with `.dockDragLift` (scale, shadow, raised z-order, a
  `DockMotion.lift` spring back on release) while its neighbours reflow. A system
  drag image gets `.dockDragPreviewChrome()` so it reads as lifted. A drop target
  uses `.dockDropSlot`: the row slides 5pt away from the insertion edge and an
  accent bar with a ring opens in the gap. Only the drawing moves, so the drop
  frame and its before/after halves stay stationary. With Reduce Motion the bar
  appears without the lift or slide. During any system drag, `DockDragAutoscroller`
  scrolls the innermost scroll view under the pointer while it is held within 28pt
  of an edge that still has content beyond it, vertically or horizontally.

### Async action feedback

Failed explicit actions use the shared `DockActionErrorCenter` and
`DockActionErrorPopup`. A nonactivating child panel places the error at the
bottom-right of the active window or sheet with a 20pt inset, clamped to the
visible screen, without reflowing content or stealing keyboard focus.
The popup's hosting view accepts first mouse events; its borderless panel permits
key status only when needed, so the close button works on the first click. It
inherits the parent's screen-sharing privacy setting.
Use a destructive-tinted background and border, a warning icon, readable title
and sanitized detail, and a labelled dismiss button. Errors remain until dismissed
or replaced by a newer action error; an old dismissal cannot clear a newer error.
Monochrome skins retain their semantic palette and the warning icon. Background
polls keep their existing inline stale/unavailable states and do not open popups.
Pin actions retain their footprint with a spinner until acknowledgement and refresh;
late index reads cannot undo a confirmed pin or publish it into another profile.
If a verified existing session's HTTP pin write reports `not_found`, use the
installed Hermes pin/unpin CLI contract, with the captured profile and saved ID.
Probe both command signatures first. Other HTTP refusals never use this recovery path.

User-triggered asynchronous actions acknowledge the click immediately, keep progress
visible until their awaited work settles, and disable repeat submission while pending.
Use `DockAsyncButton` for persistent controls without model-owned pending state; its
spinner slot preserves the control's width. Existing model-owned `DockActionLabel`,
`DockIconButton`, and modal pending states remain the preferred treatments when available.
Menu and confirmation actions show progress on the persistent parent, since their
invoking control dismisses. Errors and drafts stay owned by the existing action.

Markdown GitHub overview links show a non-interactive “Opening…” progress overlay in
the current conversation while resolving, without moving transcript content. Progress
is scoped to that conversation and clears on success, failure, or cancellation. Repeated
clicks during resolution do not start another lookup. Browser fallbacks remain available.
Group sends, approval responses, rename, retry, stop, and disband expose room-scoped
request progress, separate from the runtime's working status.

Merge eligibility and its tooltip share `GitHubLandingSnapshot.mergeDisabledReason`
in toolbar and landing controls. Drafts disable immediately from the PR record,
even before requirements load. Missing requirements fail closed. GitHub merge
state controls required-check and branch-protection gating; optional failing
checks remain warnings when GitHub reports the PR mergeable. Disabled Merge
keeps an active hover-tip anchor and the separate requirements dropdown.

The empty chat centers the orb, introductory text, and composer as one group, with the composer directly below the text. Once a message appears, the welcome fades and the same mounted composer moves to the bottom with a short spring transition. Reduce Motion and motion-free skins disable these animations. Recording retains the existing voice layout.

### Expand/collapse state retention

Narrow, desktop, and fullscreen workspaces share the same pane identities. Collapsing
the chat list or inspector changes pane geometry without replacing the conversation
or inspector. Shared adaptive list/detail layouts follow the same rule when their
sidebar is hidden or their width crosses the compact breakpoint. Collapsed panes
cannot receive interaction and are hidden from accessibility. Reopening restores
the divider position, including a manually chosen fixed width.

Shared disclosure groups mount content on first expansion and retain it when
collapsed, preserving nested inputs and disclosure choices within the mounted
workspace. This is presentation lifetime retention, not durable session storage;
leaving a workspace or restarting Herm may recreate local view state.

### File, sign-in, and update failure behavior

Repository read failures occupy the existing unavailable state and never display a
clean working tree or enable mutations. Editor saves preserve newer draft text and
reject a file changed since it was loaded; the inline save error retains the draft.
Attachment cleanup is based on explicit ownership, not a temporary-directory prefix.

Browser sign-out saves a nonsecret reset UUID before clearing running Chromium and
WebKit stores. Pending cookie transfers are invalidated and drained before clearing,
and closed Chromium profiles apply the reset before their next Hermes handoff.
Failures use the shared action-error presenter and retain the reset for retry;
Herm never reports successful sign-out while a running store remains uncleared.
Existing browser profile paths and WebKit identifiers remain stable. The legacy
shared-cookie file is ignored on startup and removed only on explicit sign-out;
its Keychain item is never accessed. Gateway Keychain storage remains separate.
Annotation selection, submission, and cancellation require trusted user input.

Automatic updates require a full asset checksum. Ad-hoc builds additionally verify a
detached Ed25519 archive signature against the public key pinned in the installed app,
before mounting the DMG. Developer ID builds require matching publisher signatures
before and after staging. Both paths validate the staged code signature. A failed
trust check stays in Updates and does not replace the installed app.

User-message bubbles follow the selected text size, including when it changes while a chat is open. Short prompts hug their text from the first layout, without briefly stretching across the chat.
Wrapped prompts measure their full text height at the available bubble width,
including when a conversation pane resizes across a wrap point.
The chat composer keeps its minimum input height for a short draft and grows as text wraps.

Generated HTML previews inherit the selected text size and update without resetting interactive inputs; authored styles may override the default.

Pull request details keep navigation tabs in a separate row above a labeled actions row. Actions wrap in narrow panes; review-guide access stays in the actions menu.

Markdown website links in the chat transcript open Browser in that conversation's
inspector, revealing it when collapsed. In split chat, the inspector follows the
column containing the clicked link. Markdown on surfaces without a chat inspector
opens website links in the default browser. Chat links reuse an open tab with the
exact destination URL. Otherwise,
an empty primary Browser opens the link; an occupied primary Browser keeps its page
and the link opens in a selected additional browser tab. Pending agent navigation
is preserved. GitHub overview links retain their native inspector routing.

Primary and additional Browser tabs show the live webpage title, updating when
the page name changes. Empty, untitled, and URL-only titles retain the generic
Browser label (with the existing number for additional tabs).
Tab changes update the inspector for that conversation without changing the
visible inspector for another session.
The shared Chromium preview reads frames independently of workspace layout.
Ordinary console messages stay off the UI queue. Console errors and exceptions
remain available in the browser toolbar.
If the UI is busy, keep the newest waiting image at the same size and retain a
fallback frame during viewport changes. Preserve browser event order, page state,
and input while the preview catches up.

Keep emulated CSS dimensions, recent widths and visual fit per browser tab.
Changing visual scale keeps CSS dimensions fixed. Return to original restores
the starting width and scale. An emulated preview is not a device test.
Recording summaries align numbered steps with thumbnails and viewport details.
The storyboard orders selected notes independently of their stable pin numbers.
Preview exactly which notes, screenshots, viewport measurements and element
details will enter the unsent draft. Note only excludes page data. Before leaving
through browser controls or a same-tab link, offer Add to draft, Discard or Stay.
Independent navigation detaches notes and disables their selectors and screenshots.
Only an additional WebKit tab can record. Start explicitly and keep Stop visible.
Review the short, local frame sequence, remove sensitive frames and add only
selected steps as a PNG to the draft. Never capture a shared agent canvas.
Hidden tab resources reports WebKit resource sizes and DOM counts, not CPU or
live memory. Only an explicitly selected, rechecked idle static local preview
can unload. Reopening it reloads the original file.

The model chip shows the current thinking effort beside the model name and a lightning icon when Fast is enabled. The speed switch moves immediately and indicates a pending change; the chip reflects the confirmed setting, and a failed change restores the switch. The picker stays open for model selection and catalog refresh, with vertical insets around its contents. The model picker keeps provider marks beside a search field and compact model list. Matching leading circles mark model choices, with a check identifying the active model; available thinking effort choices wrap into a compact grid below the choices, with a check and contour identifying the selected effort, with fast and catalog actions separated by a divider.

Hermes answers a model-list request from its cache and fetches missing provider lists afterwards. Every model list
(composer, bots, automations, subagents) reads the catalog again shortly after loading (`ModelCatalogReread`), and new
models join the list in place without a loading state. A failed second read keeps the shown list.

Under the active provider's name, the picker shows the account in use, how long ago its limits were read, and one
meter row per allowance (`QuotaWindowMeter`, shared with the notch quota list): window, bar, percentage left and time
until reset. Exact dates are in tooltips. If the account in use is unknown, the block says limits are unavailable.

Ask for confirmation when Hermes warns that switching models would drop a large
cached context. Explain the possible one-time uncached input charge before switching.

Within each provider, the picker and model editor show model names in descending natural order; search preserves that order. This does not imply verified release dates.
Model picks for open chats use the revision confirmed by Hermes, including for live sessions that do not yet appear in stored history.

### Compact workspace controls

Floating panels expose chat-list collapse/restore and Switch to window; the side navigation omits Expand panel.
Side-attached workspaces use 24pt vertical and 12pt trailing clearance; the navigation
rail owns its leading padding. The top island uses one status band for menu-bar
and camera clearance, with no extra spacer. It stays visible during startup,
with actions disabled until the workspace opens. Left of the camera, show up
to three overlapping 22pt faces of the Bots working now (one per Bot, `+N`
beyond; each opens its session). Keep the active title and muted gateway together.
On the right, the running count opens Activity, grouped by current status across
gateways. Include review items. Keep direct attention and finished shortcuts beside
the lowest remaining quota ring. Hide labels first on narrow displays, then fold
task shortcuts into Activity. Retain the warning icon when attention is pending. Opening the
workspace from the notch commits the collapsed notch shape first, then grows it with the island spring. The sidebar surface fills the side panel’s outer clearance,
so decorative gutters do not surround the navigation and conversation list. Navigation destinations scroll on short displays while
connection and window actions remain reachable. When a desktop chat cannot fit its list,
conversation, and inspector, the list temporarily collapses. Restoring it hides the
inspector if necessary; resizing wider restores the list unless it was manually hidden.
Window title-row drag regions occupy empty space only, outside action and menu targets.

### Performance boundaries for artifacts and review

Artifact counts, filtering, revision groups, and date sections reuse a disposable
presentation projection until their inputs change. Local/data image icons use a
96-pixel decode budget, with 1040-pixel previews. Remote images retain asynchronous
loading. File Markdown is prepared off the UI actor before publication; native
layout still runs on the main actor. Plan parsing and folder discovery share work
for the same file or folder while allowing independent previews to load in parallel.
Completed turns invalidate their own session,
not every session in the archive. Manual Refresh remains explicit forced work.
Native Artifacts and the all-profile Archived section advance each profile's
own cursor. Profiles with unavailable history leave progress from other profiles visible.
The final artifact index uses the same background preparation as progress updates.

Latest activity enrichment has an independent cancellable owner so archive reads
do not delay core status. Only explicit recency and message-count metadata can
validate reused activity steps; storage is bounded to 512 sessions/10,000 steps.
Diff gutters use cached UTF-16 row offsets to start at the visible range.
Wrapped diffs keep their measured width and aligned rows while the next width is
measured. Apply the new widths and row spacing together.
Local Review matches prepared patches off the UI actor and applies only the
current query and comparison revision. Keep the existing search controls and
selection in place while results update. Confirmed
session deletion releases its browser pages and subscription; merely switching
sessions continues to preserve user page state.

GitHub Issues, Pull requests, and Repositories share `GitHubAccessRecoveryView`: a
compact permission panel with a selectable CLI command, Copy command, and pending
Retry feedback. Typed sign-in and permission errors show this panel when no cached
records exist; ordinary outages and rate limits retain their existing error UI.

GitHub includes a Repositories tab listing repositories accessible to the existing
GitHub credential, ordered by GitHub’s last-updated timestamp, newest first, with undated entries last.
List timestamps show that same update time; the detail pane separately shows the last push. Search matches names and descriptions;
visibility and archived filters operate on the loaded inventory. Repository browsing
uses the same single page header and resizable list/detail layout as Issues and Pull
requests. On wide windows, a compact list opens a spacious native detail pane; narrow
windows use the shared Back navigation. Details include description, language,
visibility, stars, forks, combined open issue/PR count, default branch, last push, and
license. The overview uses the loaded inventory and supports refresh; missing values
remain unavailable. Open on GitHub is a separate action, and Copy clone URL copies the
HTTPS address without cloning. The tab uses the shared access-recovery panel, reports
partial coverage, and retains data on refresh failure. Filters survive switching between
GitHub sections.

Repository browsing explicitly includes owner, collaborator, and organization-member
affiliations available to the active GitHub credential. The owner filter includes all
returned accounts and organizations; search and archive filters apply across them. Rows
use shared typography, compact descriptions, and the standard divider-led selection
treatment. Repository glyphs, visibility, and star metadata use neutral theme ink.
Language names use neutral pills with the existing bundled file icons; unknown languages
use a generic file icon, and Monochrome/E-Ink render the glyphs in neutral ink. Search,
visibility tabs, and a fixed status slot match the GitHub list controls.
Repository names retain the full row width, with a navigation chevron; update times
sit beside language and stars below descriptions that wrap to two lines. Search
includes a clear action, and empty unpinned sections are omitted. Details use
shared section headers and inspector groups; actions share compact sizing, and the
standard copy control confirms temporarily. The repository detail pane also loads the
five most recent commits on the default branch and the first release returned by GitHub,
including its tag, publication date, and draft or pre-release state. Commit links, SHA
copying, release notes, and an explicit external Actions link support deeper inspection.
Issues and Pull requests open the existing native browsers scoped to the selected
repository, with open state and recently updated sorting. Previous list filters and rows
reset on entry; cached details and comment drafts remain available. Search,
state/history, conversations, reviews, authoring, and recovery use the existing
features. The inventory supplies your highest reported repository permission and last-
updated time; absent permissions remain unavailable. Commit and release reads share the
existing GitHub credential, load independently, retain prior data with a stale note on
refresh failure, and cancel when the detail pane closes or changes repository. The
detail toolbar refreshes these reads and a recent activity feed. The feed shows up to
ten events returned by GitHub, ordered newest first, with actor, action, target, time,
and safe links to the relevant repository page. It includes pushes, issue and PR
updates/comments/reviews, releases, branch/tag changes, and other reported events.
Counts are labeled Statistics; recent issue, comment, and release events remain in
Overview. GitHub can delay events and limits the available history; an empty response
does not imply the repository has never been active. Activity has independent
unavailable, retry, and stale-data states and cancels with the selected repository. A
separate Activity tab follows GitHub’s repository code activity view: compact commit-
message rows, actor avatars, branch links, revision ranges, and semantic merge/force-
push badges. Branch, activity type, user, time-period, and oldest/newest filters query
GitHub’s repository activity endpoint. Branch/user menus list values discovered in
loaded activity. Up to 30 matching records are shown per query, with an explicit
coverage note at the limit. Visible rows load commit messages and comparison counts
using shared, bounded requests; missing counts are never invented, and immutable details
are retained if a refresh fails. Row menus open changes, copy links or SHAs, and retry
failed commit details. Switching filters cancels old work and clears rows from the
previous scope; leaving the pane cancels pending reads.

## Surface specifications

Each surface section states what is specific to that surface and builds on
the design system rather than restating it. New or rewritten sections follow
this template, using bold run-in labels:

- **Purpose:** the question the surface answers, in one or two sentences.
- **Structure:** layout from top to bottom, fixed slots, and sizes.
- **Content and states:** loaded, loading, empty, unavailable or offline, and
  stale.
- **Actions:** direct actions compared with those in More and the context
  menu, plus where each action routes.
- **Motion and accessibility:** only where the surface differs from the
  shared rules.

Older sections are migrated to the template when they are next changed.

### Side activity notch

Quiet’s menu can collect routine completions in the local Activity digest without delaying decisions. Show the reporting gateway, event kind, source and time. Open source follows the captured reference; Later keeps the digest intact. Use regular body text for digest and task titles and regular metadata for details, times and quota windows, even inside buttons. Reserve stronger weights for controls, headers and quota values.

Talk to Herm names the live call. Dictate into draft names the editable transcription. Before a screen-aware voice turn leaves the Mac, identify the captured app, gateway and profile. Include only checked window metadata, text and screenshot sources. Sending speech alone omits all screen context.

The macOS Focus notification filter uses notification metadata to identify
approvals, failures, and routine notices. The filter affects system delivery.
Pending approvals and routine activity stay accessible in Herm.
New approvals, questions, and failures use the notification sound preference.
If Herm suppresses the desktop banner while it is open, it plays the alert in-app.
Replayed notices stay quiet, and snoozing alerts leaves the attention rows visible.

The retained notch follows its own window’s visibility, including when another
Herm window is active. Ordering it out pauses decorative clocks. Keep activity
and approval delivery live and resume at the current pose on reveal.

The notch is visible during startup while Herm reads local workspace preferences
and activity archives. Clicks and shortcut requests can open the workspace as soon
as those reads finish. The normal notch preview becomes available at that point.

Visible notch Bot status animations continue during workspace scrolling and when Herm is not the active app.
The native notch window fits the opening or closing shell in a single resize.
The shell animates inside that frame, and task rows update as their sources change.
The quick preview uses the session title for chat rows. A Bot's main chat
uses the Bot name and avatar. When no title is available, show “Untitled chat”.
Every connected gateway contributes live work and decisions. In a multi-gateway
workspace, show the owning gateway in a small, single-line pill beside task titles
in the notch and Activity previews. Give the text 6pt horizontal and 2pt vertical
insets without widening the compact badge. Truncate long names and keep the full name
available to assistive tools and on hover. Keep the original gateway when opening,
previewing, replying, or answering.
Stale work is never counted as live. Peer workflow reads share the existing
notch timer, one peer per tick, while chat activity follows lifecycle events.
Clearing a completion updates its status immediately. The task list refreshes
after the shell settles.
Core Animation composites the reach, shake, and hop around the face's own
expression updates. Reduce Motion shows the resting pose in every skin.
Local delivery questions refresh on inbox changes, with a minute-scale recovery
check. The background Bot roster backs off to a minute while the notch is idle.

When the workspace opens during startup, a full-workspace surface covers the
session list, conversation, and inspector. The startup mark uses the app icon’s graphite tile, ivory H and mint period.
The period arcs over the right stem, depresses the crossbar and rebounds to its place beside the letter.
To answer “Is Herm still connecting?”, one centered line below the mark follows
the main gateway at both panel and window widths. For example, after a Mac restart,
“Connecting to Hermes Agent…” changes to “Starting Hermes Agent…” while the local
gateway reports startup and retries. The saved profile and chat selection wait
for the connection. “Opening workspace…” covers profile resolution and “Loading
chats…” covers the first session read. Other gateways connect independently.
The surface fades out over 200 ms on the first available session rows, a confirmed
empty list, or a failure. After 45 seconds it also releases the workspace so
selecting Settings → Gateway opens the existing recovery controls. Background
retries and older history loads never bring the screen back. Reduce Motion and
motion-free skins show the assembled logo and reveal the workspace immediately.

As a pet approaches a side rail, the lower contour bends toward its docking point. During the drag it tracks proximity directly and settles on release; the top camera housing retains its outline. A held pet tips once. Sprite frames step through the Hermes sheet in Core Animation.

**Hermes companion.** When the selected Hermes profile has an enabled pet, its
sprite sits outside and below the rail with a 4pt gap, in its own sized window.
The status marker stays inside the same 22 × 72pt contour; the 44pt hit target
still opens Herm. The pet has a separate minimum-44pt hit target: hover greets, click
plays a short petting reaction, and neither opens the notch or sends a message.
It remains below the expanded preview, never duplicated in its header. The
window reserves an extra 48pt for the companion; the contour and preview content
keep their original sizes. The pet follows work and approval poses, with a brief
error reaction; the notch remains the authoritative status display. Hover/click
reactions briefly override the live pose, then return to it. Successful work triggers a brief celebration
through the common notch announcement path. Quota announcements use review,
attention uses waiting, working uses run, and other updates use wave; failures
use failed. `HermesPetReaction` owns this mapping, with exhaustive cases and tests.
Unsupported poses fall back
to idle. Reactions use Hermes' spritesheet, not locally invented assets. This opt-in sprite is an
exception to the chrome illustration and motion rules; Reduce Motion uses a
static frame, and offline/stale sprites are dimmed and static. No passive
lifecycle label is added to the rail.

General → Appearance shows the searchable pet list directly, without a disclosure
button. Its fixed-height list keeps loading, unavailable and loaded states stable.
Installed pets load first; the remote catalog enriches that list. A bad community
label is skipped without discarding the catalog; remote failures retain local pets.
It also offers an enabled switch and
Hermes size slider. Changes are staged and confirmed with Apply to Hermes;
Hermes owns adoption, downloads, selection, and persistence for the selected
profile. The settings explain that changes also affect Desktop/TUI and that
the floating pet uses native frame dimensions multiplied by the saved scale,
clamped proportionally to fit its display. Its panel, home placement and roaming
bounds use that same size; the Settings thumbnail stays compact. Failed reads retain the previous
sprite with stale presentation and show recovery guidance in this settings
section. Generation, export, rename, and deletion are outside this UI.

Roaming is an opt-in Herm-only preference. A separate transparent, non-activating
A pet-sized window (minimum 44pt hit target) starts at the notch and strolls across the current display's
bottom edge with directional walking sprites, pauses, and returns home after
several strolls. Like Desktop, live activity pauses roaming to show its reaction.
Hover pauses movement; dragging repositions
within that display. The notch and pet context menus offer Call pet home. Moving
the notch or changing screens resets home; opening the workspace hides the pet
along with the notch. Reduce Motion, offline state, and stale assets keep it home.
Only the small pet window intercepts input; no screen-sized input overlay is used.

**Purpose.** The notch is the primary launcher; the menu-bar item is
temporarily hidden. At a glance it answers three questions: what is running,
what needs me, and what finished that I have not opened?

**Rail.** Idle is a quiet, theme-colored 22 × 72pt silhouette with a 44pt-wide
hit target and no passive lifecycle label. It keeps this contour in every
activity state. Settings → Appearance offers three persisted status displays:
Dots, Vertical line, and Ring, with working-animation previews. Bots is the
default; existing installs switch to it once on first launch after it ships,
and any style chosen afterwards sticks.
Dots breathe during work; the line sweeps vertically and the ring rotates.
Settled states hold still. Attention and updates retain a separate dot above
ongoing work, so neither hides it. Idle is subdued, offline is hollow, updates
use the success tone, and attention pulses in the warning tone. Hover reveals
the full text, and the button's accessibility label always names the status.
Reduce Motion holds every work marker still. Changing style never changes the
rail geometry or its interactions.

**Bots display.** Each mark is the face of the Bot behind it; an unknown Bot
uses the neutral face. Working shows one face per Bot at work, up to three:
working task rows first, then every Bot `BotActivityBoard` marks working,
so a Bot running elsewhere still appears. The rail and island ears grow by one
slot per extra face. Each island ear fits only its own marks, so a lone badge
never sits beside an empty slot; the island shifts sideways to keep the gap on
the camera. Blocked and finished show the first live task's Bot, else
the board's. `BotActivityBoard` (on `BotModeModel.activity`) is the single
working/blocked/finished/idle answer the notch and the Bot picker both read. It
merges the roster heartbeat, every live gateway session (mapped to its Bot
through session rows, not only the Bot's latest chat, with `waiting` as
blocked), session events and pending approvals, so status changes at the event
rather than at the next roster poll. The roots (`DockPopover`, the notch) inject it
as `\.botActivity`, so every `BotAvatarView` face, Bots roster row ("Working",
"Waiting on you") and roster filter reads the same status; Bot surfaces never
re-derive it from roster flags. Session lists change on every streamed event,
so the board only sees each session's id, profile, working and unread fields
and resyncs at most once per main-actor turn. Each face plays the shared
`BotStatusMotion` and keeps moving while Herm is in
the background because the notch carries status. Working blinks, scans and
loops the reach, tilt and hop with its tool ring turning. In animated skins,
working faces using the Herm preset take the shared upright turn on beats two, four and six by slot
on the side rail and top island. Between turns they peek, nod and skip.
Badges stay anchored and uploaded portraits
skip the turn. Blocked shakes every
2s and carries the compact activity mark. Finished hops once per new result
and shows a success count badge of live finished tasks (9+ caps it), which pops
when the count changes. Offline and idle show a dimmed sleeping face. Changing
state cross-fades the mark in place. Under Reduce Motion the faces hold still
and only the mark and badge carry state.

**Notch off.** Settings can hide the notch. Returning from the native window
to the floating panel turns the notch back on, because the panel grows out of
the notch and has no other way back once closed.

**Notch quick menu.** The rail's gear menu has a Notch submenu with the same
show toggle, Side/Top island picker and style picker as Settings. Both draw
`NotchPreferenceControls` on the same keys; the menu stacks the style picker
in a column and dims position and style while the notch is off.

The generated workstation-and-side-dock icon is shared by the notch and the app
bundle. Sparkles are not used as app identity. The compact, preview, and
workspace states share the theme's canvas and text colors, with a 1pt
`dockBorderStrong` border around the contour.
Left and right previews and expanded side panels retain that border in Glass;
the top island remains outline-free so it blends with the camera housing.
The top island renders on the `.cameraNotch` theme surface. Its chrome
(selection fills, outlines, buttons, text) is Onyx whatever the skin, and its
bots keep the selected skin with Onyx ink. Left and right rails follow the skin.
The expanded workspace’s black status band uses Onyx text and status colors
with every workspace skin. Its headline remains full contrast when it has no action.

**Preview.** Hover or new work morphs the rail into an attached preview. The shell
fits its content up to 360pt high on either side and 300pt plus camera clearance
on top. Side previews stay 368pt wide. Measure the toolbar, footer and insets
along with the body so short lists leave no empty gap. Longer lists, details
and announcements scroll within the cap. The preview has three parts:

- A 40pt tab row with a Tasks / Quota segmented pill (shared selection
  on a raised well), and a trailing fixed slot led by a 28pt mic icon
  button and an ear toggle. The top island places the tabs and mic left of the camera
  housing, and the ear and tab actions on the right. The toolbar follows the preview's
  side gutters and adds a 4pt top inset beside the housing. Both groups fit within equally
  wide spaces. A wide camera housing moves the full row below it when either group needs more room.
  Voice is an action, not a tab: the mic (or ⌥⇧ Space) starts
  it and the notch voice stage replaces the panel. Minimizing voice keeps the call running
  and restores hover for the quick preview. Its mic button reopens the minimized stage.
  The mic's tooltip lists the configured shortcut and wake phrase when starting a call. The ear is the always-on wake word (the same preference as
  Settings → Voice → Wake word): filled and accent-tinted while on. Either control can
  request Speech Recognition and Microphone access when enabled. Denied permissions or
  unavailable on-device recognition keep it off and put the reason in the existing control. Once capture starts, a filled
  microphone appears in the collapsed notch while it listens for the wake word.
  Native materials add a contrasting outline so the mic reads over changing backdrops.
  The 14pt glyph sits inside a fixed 20pt slot. While listening, a soft backdrop
  breathes behind the glyph using shared Core Animation motion. The mic itself
  stays sharp and in place. A steady, unslashed mic means wake is on but not
  listening yet. A slash indicates a recognition error. Reduce Motion keeps it still.
  On the top island the slot sits after the faces and is inset 16pt from the rounded
  end. On the side rail it gets an extra 16pt bottom inset with its separation from
  the faces preserved. The rail's accessibility value announces
  wake listening, and a reminder due within the hour counts down before the mic.
- A scrolling body. Center empty Tasks and Quota messages between the toolbar
  and footer with a small status icon, title and short explanation.
- A fixed footer with a labelled Quick message entry and compact Search and
  Open Herm actions. The top island uses the same labelled entry so its primary
  action is discoverable without hovering.

The tab selection survives collapse and reopening. Automatic announcements
show Tasks without changing the stored selection. The preview has no close
button, upward arrow, or duplicate icon rail; pointer exit handles dismissal.
An automatic decision preview stays for about six seconds, remains actionable
while hovered, and collapses directly on exit without consuming the request.

**Tasks tab.** Sessions and Kanban cards share one activity list. The trailing
controls offer Quiet and refresh. List and grid controls belong to Quota.
A Kanban card row carries a compact board pill after its title, using the board's
display name ("CRX board"), or "Kanban" for the default board. The detail line
does not repeat the board.

Activity lists every session that is working, waiting on the user, or finished
with a result the user has not opened. The list has no cap; the body scrolls.

- The sections appear in this order, each with a `DockSectionLabel` and a live count:
  - **Needs your attention:** the same outstanding session requests as Needs you in Chats.
    Only approvals and supported clarification choices offer inline answers.
  - **In progress:** working sessions and the working Bot count from
    `BotActivityBoard`. Show working Bots without current session rows as
    read-only avatars and names beside the count when space allows. Wrap them
    below the heading on narrow previews. A thin rule separates the section
    title from its trailing metadata.
  - **Finished:** unopened results, newest first.
  - **Review:** Kanban cards waiting for review.

  An empty section is omitted. Pending requests include other sessions, use a
  bounded request summary, and remain visible until answered or expired. Select
  the row to review the full request and respond in the workspace.
  One-tap answers capture the original profile, session and request ID. Only
  that request is disabled while submitting; a received refusal exposes Retry
  in the same card. An unacknowledged response remains unavailable for another
  quick submission and directs the user to review the session. Answers never
  retry automatically. Check request uses an authoritative pending-request
  read before enabling another answer. If the runtime cannot provide that read,
  the request stays uncertain. Answers never consume the workspace draft or
  attachments. Missing request IDs require the
  workspace rather than an unscoped quick answer. File-delivered questions are
  removed only after acknowledged submission and only while their contents
  still match the answered question.
  A finished session row opens Result Peek inside the same preview.
  Result Peek reads the latest saved reply on demand, with files from that
  reply's user turn. It never uses the index preview as output or asks Hermes
  to generate a summary. Reading does not switch the workspace session. A
  deliberate selection marks a matching completion reviewed after its content
  loads; hovering does not acknowledge it. Copy copies a bounded excerpt; Reply deliberately
  enters the targeted quick composer; Open session selects the captured session.
  Missing files show File not found, and relative paths require the session
  rather than resolving against Herm's process directory. Loading, unavailable,
  empty and loaded states keep the same header and footer.
  The fallback label is Latest completed reply. The excerpt is limited to
  12,000 characters and 12 actual outputs. At most eight snapshots are held
  in memory. New activity invalidates cached reads while the displayed result
  stays frozen; Update explicitly requests new content.
- Rows are quiet: no border or surface at rest, including the current session,
  in both the side preview and top island; hover and composing use a `dockSurface4` fill. A one-line 12pt semibold title
  reserves a fixed slot for Reply on eligible rows, so hovering never shifts or
  retruncates the title. Composing, keyboard navigation, and VoiceOver keep Reply visible.
  The reveal takes 0.18s and snaps under Reduce Motion or motion-free themes.
  The title sits beside the status dot and trailing metadata. The next line is the 11pt
  status label, colored only for attention, then " · detail" in metadata text.
  Keep the gateway and Current pills together with a 6pt gap after the title.
  Only elapsed time aligns to the trailing edge.
  The status label is "Needs your approval", "Needs your answer", "Working", or "Finished", or a more specific label such
  as "New response" or "2 background tasks running". The detail line is the
  running tool, the latest response excerpt, or the session preview. Trailing
  metadata is the time since the last update. Center the avatar or status mark
  against both lines. It carries the working animation on its own so the
  task list has no progress tracks.
- The open session appears only while it has live activity or an unseen
  completion. It leads its group and shows
  "Current" instead of a time.
- Background tasks roll up into their parent session rather than appearing as
  separate rows.
- Selecting a card resumes that session in the workspace, which clears its
  unread state. The current session's card opens the workspace.
- While Hermes is offline, the refresh slot shows a warning icon with an
  accessible unavailable label. The last list stays. Working and needs-you cards switch to the `inactive` tone,
  labelled "Status not current". Finished results keep their tone.
- The empty state reads "No activity in progress", "No Kanban activity", or
  "Hermes is offline", with one line saying what will appear. A failed Kanban
  read explicitly shows "Kanban is unavailable" when no cards are cached.
- The footer holds Quick message and Open Herm actions. Quick message replaces
  the preview with a compact drafting panel. Entering Quick message starts a
  new session, even when another chat is selected or busy. Continue previews the latest draft in the same profile and gateway; Start fresh leaves its saved copy alone. Acknowledged sends keep
  that destination for follow-ups until the user chooses another destination.
  Each session row also has Reply, which opens a composer beneath that row
  and captures the session identity and profile. Command-Return submits either
  composer. Neither action changes the workspace selection. Reply drafts stay
  with their target session; a composing row stays visible through refreshes.
  A failed new-session submission retains its created session for retry. The workspace draft and attachments remain untouched. Pending
  and rejected sends stay in place; rejected text remains available for retry.
  Busy chats and offline state explain why sending is unavailable.
- Quick message hides the Tasks/Quota tabs, Quiet, refresh, activity banners, and
  Open Herm footer while its standalone composer is visible. A quiet destination
  picker and icon-only Close action are the only header controls. The composer
  sits directly under the destination in a new session. The shell fits the editor, attachments, and feedback. Quick messages grow up to 560pt plus camera clearance on top. Existing sessions keep the composer anchored below the scrolling conversation.
  Above it, `ConversationTranscriptView` renders Hermes-owned sent messages,
  streamed replies, activity, approval/clarification controls, and message actions.
  A disposable `DockModel` shares the gateway's event router and existing session
  resume/history path; workspace selection and drafts remain separate. Changing
  destinations or closing detaches the projection. Failed history reads show the
  existing chat error and a Reload conversation action without resending.
- **Voice stage.** A live voice conversation outside the Talk tab uses the
  voice widget. It expands inside the top or side notch when visible. The minimized
  widget leaves the quick notch available. When the notch is hidden, the floating
  `EdgeVoiceIsland` is a 580pt panel centered at the top of the screen, sized to its
  content. The top and floating variants use the notch's dark chrome, and the side
  version follows the selected skin. All three share one native Liquid Glass
  backdrop (`EdgeVoiceGlass`, using the system glass on macOS 26 and a HUD blur
  before), with a restrained rim and a tint for readable captions. Reduce Transparency
  uses the same shape and solid theme canvas. The embedded top shape keeps the glossy
  body below the solid black housing band, which fades into the glass over 28pt.
  The floating panel uses the same geometry with a camera housing, and otherwise has a 28pt rounded glass card just below the menu bar. Its header starts with a 56pt
  orb that is the bot you're talking to (`BotModeModel.voiceBot`, which needs no bot
  plugin; before the roster loads it shows the last bot voice used, remembered under
  `DockModel.voiceBotFaceKey`; an uploaded avatar shows as a 44pt round picture), its `BotFaceMark` (38pt, `.glass` face so it
  reads on black) wearing the voice mood (`VoiceOrbView.faceMood`) on a faint white disc
  (6% idle, 10% live), scaling up to 8% with your voice. No ring or gradient. When the
  bot roster isn't ready (`orbHermFaceID` is nil) the orb is a sphere of the same light
  instead; tapping either is the orb action. Interrupting before submission discards the
  unsent request and returns to listening. Center the status and signal between equal side columns.
  Use 18pt for short standalone states and 13pt for longer labels or when
  a caption takes priority. Show up to four helper faces below the status. Listening needs no invitation underneath.
  A 16pt signal below the status responds to microphone level while listening,
  sweeps while processing and ripples while speaking. Hide it when muted,
  paused, starting capture, folded or reporting a failure. Reduce Motion
  and motion-free skins keep the signal static. Mute, minimize and end use 16pt
  glyphs in matching 32pt circular controls separated by 4pt. The handset
  uses the destructive color. Center live words, requests and replies across
  the full width below the header in 18pt medium type, up to three lines. When the stage is
  embedded in the notch, Minimize voice collapses it to the quick-preview rail.
  Approvals and open-ended clarifications use the existing status and caption. Caption-only
  prompts fit within the 160pt compact header at the side notch's default width and scale.
  A clarification with options uses a scrollable, numbered read-only list in the same order
  as the spoken choices. In an embedded notch, the list stays with the question. An active
  question replaces the previous result preview; no buttons or new answer path are added. Approval
  speech describes known actions without reading commands, tool names, or coordinates.
  Optional Apple Intelligence explanations play locally for less obvious actions.
  The exact action, scope, and typed-input controls stay in chat. Apart from clarification
  choices, only generative results use the preview. In the top, side, and standalone
  notch stages the reply visual has its own dark-glass panel (`EdgeVoicePreviewView`,
  26pt corners, up to 640pt wide and 460pt tall). It sits 12pt below the top or
  standalone widget, or toward the center of the display beside a side notch. The
  panel fits the active display without changing the widget's caption height. It shows
  only the visuals (`RichDocumentView`
  `visualsOnly`: charts, tables, previews; never the prose, which is spoken and captioned)
  on the glass without a second card. Voice previews read-only blocks from a reply
  even if it also contains a form, checklist, command, record target, HTML surface,
  or inline widget. Those parts are not shown in Voice. Selection and rendering share
  `RichDocument.Segment.showsInVoiceGlance`, and empty groups are hidden. Rendering and spoken
  navigation use the same parsed visuals, so replying with a revised spoken summary does
  not collapse or replay the preview. The preview drops
  out of the widget (scale 0.4 from the top, lifted 36pt, fading in) on the liquid spring
  and draws back up the same way, then leaves
  the screen. The caption trades lines with a 4pt upward settle
  and cross-fade confined to its own bounds. Live transcript revisions update in the
  same line without an animation, and the previous spoken line holds through a
  synthesis gap in the same playback. Reduce Motion keeps the caption fade-only.
  The glass body still uses `EdgeVoiceWidget.liquid` for shell transitions
  (response 0.5, damping 0.74). Each panel jumps once to room for the whole spring (160pt height
  headroom, `EdgeVoicePanelSizer`) so the body animates inside it, then trims once it settles. Opening is one moment: the body springs open from the
  camera housing's width while the content fades and lifts 6pt just after.
  The floating panel rounds its height to 40pt steps, grows immediately and
  waits 0.45s to shrink. The orb and signal pause when folded. Reduce Motion
  uses a fade. Call state labels derive from `VoiceStagePresentation`.
  The same status slot shows microphone startup or speech preparation instead of
  advertising listening before capture is ready. During confirmed compaction it names
  the work and uses the caption to explain that earlier messages are being summarized.
  Live speech and pending decisions still take priority. Route recovery does not reopen a muted call.
  Speaking over narration keeps the current visual and work intact.
  It floats over the real desktop, where the browser or terminal is already in view, so
  it never shows Herm's tabs or the agent screen: only the reply's generative UI,
  until "close" or the next request (see Talk).
  An explicit place-map request resolves through Apple Maps and shows a read-only native map
  in the same preview. A completed Markdown table can populate a read-only preview without
  replacing its chat message. A Calendar agenda uses the same preview to show a paged list
  from the selected calendars without adding their details to chat. Say "close the map",
  "close the chart", "close the table", or "close the calendar" to dismiss it.
  Recent activity and open approvals use the same read-only preview without adding
  any approval actions. “Open Browser” still opens the inspector. Explicit voice
  requests for Chrome or the default browser launch the separate Mac app without
  changing the agent’s Browser preference or opening a page.
- **Voice assistant layer.** Everything it says or shows comes from real state.
  - *Local commands.* The notch mic, keyboard shortcut, Command Palette’s Start Voice action,
    and wake word open a local listening stage without selecting a workspace chat. Herm speaks
    direct results in the selected local voice. Readbacks and speech setup errors use the existing
    caption area. App status and accessibility labels use Herm. General requests resume the
    default bot's existing main chat across calls. An unavailable main chat uses the caption
    to ask the user to open it in Herm and try again. After a quiet pause, the wake prompt
    uses the current bot's display name or the user's custom wake name. Show the prompt
    while the on-device recognizer is listening. A wake phrase alone gets the optional
    spoken “I’m listening.” A request in the same breath goes straight to the
    request. During a running Hermes turn, recognized private commands stay local and the caption asks the user to
    repeat the request after the reply or after answering a pending approval or clarification.
    Spoken approvals reach the current call’s pending card, including a short “yes”
    for Allow once during readout. The readout does not say its own yes or no.
    Clarification uses the current question's labels and numbered choices, with
    joined choices only for multi-select. A selection can be said plainly after
    readout. An explicit “option two” or “choose …” can cut in without letting
    the options' own audio answer the question. Ambiguous choices leave it open.
    Sending and retry feedback stay in the caption, and a rejected batch answer
    keeps listening to that same question.
    A separate chat request joins the same conversation’s queue and leaves the current
    approval untouched. Time and arithmetic can be answered locally while it waits.
    The voice gate removes only the current approval's exact spoken readout from
    the edges of a transcript, even if recognition arrives after playback. Unclear
    speech leaves the card open and shows a short “Heard” excerpt and guidance
    in the existing caption without repeating the question. Denial also needs an explicit decision. When the
    user asks to retry a denied action, the assistant uses the normal approval flow
    for a fresh attempt instead of trying to reopen the previous request.
    Activity summaries use a bounded
    recent history read and disclose partial coverage. Completed replies exclude typed failure
    notices and hidden transcript rows.
  - *Decisions.* Only one clarification or confirmation is active per call. Its caption
    names the action and its destination. “Cancel” clears it, and sensitive follow-ups
    expire after 45 seconds. Mail and Messages enable “send it” after the full literal readback
    plays successfully. An incomplete readback shows recovery guidance in the existing caption.
    Hermes approval prompts take precedence in an agent turn.
  - *Acknowledgment.* When enabled, acknowledgments use the same voice route as
    the reply. Apple Intelligence writes a spoken line on-device based on the current
    request. It can be a phrase or a full sentence. Herm uses a neutral receipt when
    no usable line is ready or during approval,
    and “I’m listening” when the wake phrase has no request, even in an active call.
    A ready answer skips
    a receipt that has not started playing. Mute replies also stops receipts.
    Echo protection stays active throughout a receipt and briefly after it ends.
    The receipt stays separate from the approval decision. Tool activity stays on screen.
  - *Spoken text.* Generated replies lose Markdown markers, fenced code, and visual
    directives before synthesis. Chat keeps the original formatting, and confirmation
    readbacks preserve the literal text.
  - *Screen chip.* When "Let voice see the front app" is on, an explicit screen or selection
    request shows a "Seeing <app · window>" chip inside the voice header. A screenshot requires
    an explicit request and existing Screen Recording permission. The chip uses an
    11pt eye icon in `.dockPill`, and its tooltip lists exactly what was shared
    (`VoiceScreenContext.sharedSummary`). It lasts for that turn. Copied screen and
    briefing text stays literal, so it cannot add runtime references. The screenshot
    reference comes only from the file Herm staged for that request.
  - *Reminders.* Voice lists and cancels timers on request. Timer cards do not occupy
    the preview. Herm schedules confirmed reminders with macOS and reconciles on
    launch and wake. Alerts use macOS notification settings.
  - *Countdown ear.* The closed top island shows the soonest reminder within an hour
    as an 11pt monospaced countdown in its own 52pt slot in the right ear, before
    the listening microphone. The ear widens by that slot.
  - *Spoken notices.* With "Announce aloud" on and the wake word on, a notice that
    would show a banner is said through the Mac voice after the `Glass` earcon.
    Notices are approval, question, failure, completion, and a reminder coming due.
    This happens only with no call open, outside Herm's Quiet mode, and while the
    screen is unlocked. Completions are at least 20 s apart. Message text is never
    read aloud.
- Quick message and inline reply reuse the session composer's native growing
  editor, attachment control, and send button. In the standalone notch, a divider
  separates the header or conversation from one borderless input row. The editor
  grows between the attachment and send controls. Inline replies use the themed input surface. Return and Command-Return send;
  Shift-Return inserts a newline. Attachments scroll within the composer.
  The + menu contains files, paste, capture, saved drafts when available, and
  discard; interrupted sends also expose review and retry. Project choices appear
  only for a new session, with a directory reset only when a project has been chosen.
- Inline quick reply uses the task row as its only title. Destination stays tied
  to that row's captured session. Quick message and inline reply omit quota advisories.
  Actual preparation, errors, and unavailable states use the feedback area; the
  send shortcut stays in the Send tooltip. Draft errors remain visible and prevent
  sending. The replying task row yields keyboard focus and its selection outline
  to the composer.
- Explicitly entering the composer gives the panel keyboard focus and prevents
  pointer-exit dismissal and automatic announcements from interrupting typing.
  Close or Escape leaves standalone composition; the row reply toggle closes inline
  replies. The separate draft survives preview collapse and restart in a dedicated
  QuickDraftStore file. Destination, attachments, paste, and draft recovery stay in
  the existing composer. The
  destination names the captured profile and session; a chosen project is
  explicit. Workspace navigation never retargets a nonempty quick draft.
  Captured URLs are references, not browser or agent actions. Files use
  bookmarks; pasted images live in draft-owned storage. One PDF up to 50 MB,
  images up to 25 MB and generic files up to 50 MB are supported. Folders are rejected.
  Generic files use file.attach and its actual returned reference.
  Missing, changed and inaccessible files remain visible for repair. Preparing,
  rejected and uncertain submissions use the existing status slot. Protected
  attachment submission requires the runtime's advertised exclusive-submit
  capability. An interrupted operation restores as needing review, never as
  an in-flight send. Known uploads are retained for safe retry or scoped image
  cleanup. Only acknowledged sends or confirmed discard clean up owned files.

**Keyboard preview and saved actions.** Hover keeps the preview passive. The notch shortcut
enters an interactive preview, preserving a scoped row selection through updates. Arrow keys
move among rows; Return inspects the selected row and never answers a decision. Typing fields
and menus retain their own navigation. Escape leaves a comparison first, then detail/composition,
then the preview. Outside clicks save the quick draft and dismiss without activating another app.
Dismissal returns focus only when Herm still owns focus; it never overrides a later app switch.

More exposes four editable starter actions and custom instructions. An action only prepares a
quick draft; Send remains explicit. Unbound actions retain the captured recipient and material.
A bound action that changes destination requires confirmation and preserves the original draft;
the new draft contains instructions alone. Actions and working-set checkpoint notes belong in a
separate versioned WorkflowContent store, using atomic writes and restrictive file permissions.
Corrupt content remains intact and disables saving rather than being overwritten.

**Working-set checkpoints and watching.** A checkpoint records a user note, a member destination
and, when present, the exact quick draft ID. Opening the editor and autosaving note edits retain
the existing draft association. Save checkpoint explicitly associates a matching current draft,
only while capture/submission is inactive. Restore affects notch context only. Missing drafts
never substitute another draft with the same recipient; the note survives and the destination
opens as an empty draft. Checkpoint clearing and set removal use confirmation. Choosing Watch
filters ordinary activity to concrete sessions in one saved set without changing the recipient
or workspace. Decisions and blocking failures remain global. Activity scope stays visible in the
fixed header. Watch metadata reads are scoped to each profile, bounded to two concurrent reads,
and triggered by selection, opening, refresh, reconnect or existing events, with no new timer.
Saved session metadata does not prove current execution state. Unknown or disconnected state
is marked stale; references absent from the bounded recent inventory remain repairable.

**Visual results.** With Generative UI enabled, opening a finished chat in Result Peek
can show one validated native chart or table alongside its caption and source notes.
Chart and Table share the selected row. Mark selection and labeled previous/next controls
expose exact values with units. Tables page through six source rows at a time.
Keep the existing scrolling body and fixed actions. Selection belongs to the displayed read.
Only a successful update replaces it. Copy, translation and comparison use the text excerpt.

Project the saved reply off the main thread during the existing read. Keep at most one
passive dataset from a reply of up to 64 KiB. Plot up to 48 distinct categories and four
series with at most 64 values. Show denser or ambiguous data as a table. Unsupported
content and oversized replies keep the readable excerpt. Never mount generated actions,
web views or network-backed content, retain raw generated artifacts or start polling.

**Result comparison.** An explicit successful update retains the previous read in memory.
Compare shows added/removed text and output references from these two reads. It does not claim
an exact historical turn match when reply identity is absent, or unchanged file contents from
an unchanged path. Failed updates retain the displayed result and its recovery action. At most
two bounded reads belong to the open result; closing it clears comparison history. Longer text
uses separate snapshots rather than an expensive line diff. Comparison never changes source
pins, drafts, or workspace selection.

**Routine recovery.** Activity includes failed execution, blocked configuration, delivery errors,
and explicitly pinned routines. Routine detail replaces the body, names its owner profile,
and separates execution from delivery. View report reads its captured report session. Pause,
Resume and Run now confirm the affected profile/job and refresh authoritative state. Run now
starts a new execution; it does not retry delivery. Repeat triggers remain disabled until a
new run is recorded or the user explicitly reviews history and authorizes a fresh attempt.
Skills & MCP repair opens the existing workspace modal with the captured profile. Lifecycle
operations keep Hermes' installation checks; credentials use secure fields and never enter
preview/draft persistence. OAuth polling and skill-removal outcome checks run only during
an explicit action. A live MCP reload warns that it affects all connected runtime sessions.
The Integrations workspace (rail and compact sidebar) combines Messaging with the
Skills, Tools, Connectors, Plugins, and MCP inventories. Shared category navigation,
a profile menu, and a filterable divider-led library open a detail drawer for
SKILL.md previews, toolsets, accounts, plugin settings, and platform setup.
Skills, Plugins and MCP add an Installed / Discover scope (Skills Hub search, the
plugin catalog, unadded and custom MCP servers) instead of an embedded hub page. Only theme
tokens are used, so every skin restyles it. Tools reads `GET /api/tools/toolsets` and toggles via
`PUT /api/tools/toolsets/{name}`, hiding the same internal toolsets Desktop hides. Plugin
Discover groups the whole catalog by its `category` (a menu narrows to one) and ranks each group
by GitHub stars or A–Z; Hermes has no popularity data, so stars come from one batched GitHub
GraphQL read using the launch `GH_TOKEN`/`GITHUB_TOKEN` and are simply absent without one. Load
errors show only in their own category. Integrations loads inventories on first visiting each category; successful inventories are reused until explicit Refresh or a profile change. Counts remain absent until their inventory has loaded. Page Refresh reads only its selected category, and plugin mutations refresh only the plugin inventory (and an already-open catalog after install/remove). Plugin changes invalidate the other tab inventories so the next visit reloads their authoritative state. The profile picker uses the profile-only roster without plugin or live-session probes. Catalog sorting and normalized search text are indexed only when catalog, installed plugins or star counts change. Empty catalogs are valid loaded results, concurrent catalog reads coalesce, and cancellation discards responses. Optional GitHub stars do not keep the catalog loading and are attempted once per page; catalogs without GitHub repositories skip that work. Quick-view details show installed plugin version, source, runtime status, catalog version and pinned revision when supplied; toolset configuration and counts; connector policy, connection and account count; MCP enabled state, transport and required key names; and skill identity and profile alongside its preview. Missing version fields are omitted.
Every Integrations inspector, Messaging included, follows the same order:
1. An identity header: the item name and status beside a 48pt glyph, followed by description, category and scope (`Profile · name` or `Account connection`).
2. An action bar with primary actions on the leading edge and the destructive action on the trailing edge.
3. Titled detail sections separated by fine rules; messaging setup retains grouped form panels.

SKILL.md previews render through `MarkdownMessageView` with frontmatter removed. An available update shows as an `Update available` label on the library entry and as a "New version available" callout in the inspector. Updates in flight replace the callout with an indeterminate linear progress card, and the card reads `Updating…`; no percentage is shown because Hermes reports none. Messaging's footer status keeps a fixed-height slot with a tone dot for test and save outcomes. The detail drawer closes with its labelled icon control or Escape; pending edits block dismissal.
The same Integrations modal lists Hermes plugins (`plugins.manage`: enable, disable, remove
user installs) and hosted connectors (`connectors.*`, account owner: connect via the browser
link Hermes mints, disconnect per account). Plugins that ship a Hermes Desktop UI half say so;
Herm can run their pages (see below) but not their panes, themes or composer slots, and the
plugin's agent tools load either way. Plugin settings save
plain fields through `plugins.manage settings` and secret fields through `PUT /api/env`;
secrets are never read back, only shown as saved. The catalog installer (from
`/api/dashboard/plugins/catalog`) hides non-macOS entries and Desktop-only packages (category
`desktop` with no tools, hooks or middleware). Connector rules toggle a connector through
the member policy layer, guarded by its revision; without a member layer they are read-only.
Accounts can be renamed to a Hermes alias (`[a-z0-9][a-z0-9-]{0,31}`).

**Destinations and Recall.** Named working sets store profile/session/project references, not
transcripts or runtime aliases. Choosing a destination never navigates the workspace. Missing
references remain visible, disabled, and repairable. Search replaces the scrolling body from
an existing footer/menu action and deliberately takes keyboard focus. It searches the chosen
profile on Hermes with a 300ms debounce and at most 20 results. Open conversation makes no
exact-message jump claim. Insert preserves the quick draft recipient and adds its source.

**Session capacity.** A user-selected session may expose configured model choices and Stop
this turn after an owned resume. Changes require acknowledged session scope and idle state.
Quota figures come exclusively from `ControlCenterModel.providerQuotas`, the same inventory
as the Quota page and chat composer. Session model responses supply model choices and provider
identity, never a second quota reading. Compact summaries use the page's limiting window.
Provider/account selection is an aggregate advisory, not a claim about the session's active
credential. The provider reading time is explicit. Remaining allowance of 20% or less adds a
nonblocking quick Send advisory; it does not switch models or predict completion.
Capacity reads occur when the user opens the relevant composer/detail, without another idle
polling loop.

**Source and coding review.** Result Peek has Sources and Coding review disclosures. Links
actually present in the saved excerpt are candidates, pinned only explicitly. User-added URLs,
labels, origin and supplied reply references remain references; they do not verify particular claims. Selected
sources and quoted corrections target the original session. Markdown export names the bounded
reviewed excerpt and its pins. Coding reads the originating session directory only when expanded.
A clean captured HEAD plus acknowledged and observed turn ownership enables Changes since turn started, with a warning about other writers;
missing/dirty baselines show current repository scope. Verification requires matching repository
and revision provenance. Refresh is explicit and external changes invalidate known evidence.
New task in worktree confirms the repository/profile, creates a native Git worktree from HEAD,
then verifies Hermes' explicit directory before presenting the unsent task. Partial setup retains
the worktree and recoverable draft. Live-subagent steering selects a child from its owned parent
session; Queued remains distinct from delivery. Memory correction loads the actual fingerprinted
entry/profile and confirms edit/delete. No memory graph or pending-write approval is recreated.

**Desktop notification settings.** Settings → Notifications uses shared preference rows for sound,
attention/failure switches and independent opt-in automation, Kanban, quota and watched-PR alerts.
Completion and watched-repository preferences retain their existing values. All desktop delivery
paths honor a local snooze deadline, including blocking alerts; notch and in-app attention retain
their existing behavior. Snooze offers 15/30/60 minutes and Resume, and every banner category offers
a 30-minute snooze action. Expired snoozes resume future events without replaying missed banners.
A test alert reports permission/delivery errors in its existing preference row; System Settings
opens macOS notification controls. Native banners and sounds remain subject to macOS Focus settings.

**Quiet periods.** Quiet is explicitly started from the existing Tasks header;
60 minutes is the default, with 30 minutes and Until I end it alternatives.
The icon-only trigger shows a bell when off and a slashed bell in primary text
when active. Its tooltip shows the remaining time ("Quiet · 42m", "Quiet · 1h 30m")
or "Quiet · On" for an open-ended period. Menu items carry timer, countdown,
infinity, ringing-bell and tray icons; the popover anchors to the trigger's trailing edge.
One app-boundary coordinator classifies existing notices. Approval, clarification
and authoritative stopping failures may interrupt; ordinary completion, quota
and informational notices enter a digest. This policy applies before notch
expansion, pet announcement reactions and opted-in system notifications. The rail
keeps meaningful attention and unread indicators. No new polling loop is added.

The While quiet header pairs a back arrow with the retained count. Two-line rows
show status, a gateway- and profile-matched chat title or short chat reference,
profile and event detail, and the event time or date. Only actionable rows show
a chevron. Keep the full reference in help and accessibility text.
Stack repeated updates from the same gateway, profile, board and source. Show newest first. Expanding
a stack changes no read state, and opening a child reviews only that event under its normal read rules.

The digest replaces the preview body and keeps its surrounding slots. It holds
at most 50 origin/event references and an overflow count, persisted with quiet
expiry; it does not save response bodies. Restored card and other unavailable
source references wait for their owner inventory to reconcile. Selecting a
completion opens Result Peek, and only a successful deliberate read reviews it.
A completion retains its original profile and session even outside the visible
inventory. Restored completions permit an explicit scoped read with the existing
retry state; this does not restore expired questions as actionable decisions.
Other entries open their actual source. At period end, one announcement waits
for composition, dragging and result-reading guards to permit it. Clear requires
confirmation and removes only Herm's saved references.

**Kanban activity.** The Kanban selection shows all running, blocked, and
review cards across boards,
plus up to 30 recently changed cards until opened. Rows reuse the session row
layout, with the canonical card status, board and assignee, and a short
observed transition such as “Running → Review”. Assigned rows show the bot's
stored avatar (or shared bot fallback), with a small status dot; unknown
assignees use the existing initial avatar. Clicking a row opens its board
and card inspector. Recent changes lead the list so the announced move is
visible immediately. Queued and review rows never imply running work.

The first successful all-board read is a silent baseline. Subsequent confirmed
card additions, edits, and status moves use the same six-second automatic
announcement as session activity. The notch refreshes the shared unfiltered
Kanban projection every five seconds, including while the workspace is closed.
Unchanged reads, visible-board filters, optimistic moves, and failed reads do
not announce. Failures retain the last cards with inactive live status; refresh
in flight does not flicker the rows. Snapshot comparison can miss intermediate
moves between reads. The rail includes running and blocked Kanban work even
when no conversation is active.
The Kanban rail icon carries one status dot for the most urgent live lane:
blocked (attention), then review, then running, in that lane's tone. Its
tooltip and accessibility value name the lane and task count.

Session completions and requests for attention expand the preview automatically
for six seconds. Work, unread, background-task and tool progress update the
compact status without expanding the preview. Approval, clarification and
failure marks retain their distinct meanings across indicator styles.
Only bounded response excerpts and tool
names appear; full results and decisions stay in the workspace.

The regular preview shows one tab at a time. Keep provider meters and balances
inside Quota so the full Tasks area stays available for activity and replies.

**Quota tab.** While Quota is selected, the trailing slot holds a List/Grid
segmented toggle and the refresh control (a small spinner while reading). The
tab shares the ControlCenterModel provider inventory with the workspace. It
reads quota only on explicit selection or refresh. It presents every connected
provider with its reported allowance windows: the 5-hour window (`Session`, shown as
`5h`) and weekly window (`7d`) appear first, followed by other reported windows
under their own names. Balance providers show balance and runway when available. Meters and rings show remaining
capacity (`remainingPercent`) in the Quota page's health hues, so both
surfaces read the same way; missing values stay unavailable. Cached quota stays visible during refresh and
after failed reads, with stale status shown instead of clearing the last
successful values.

- **List rows** align provider names in a leading column beside the meters
  when space allows. Stack the name above the meters on narrow panels.
  Place peak notices below the reading. Each window shows a
  short label, a 4pt meter with the daily-budget tick, the remaining
  percentage, and a reset countdown.
- **Grid** uses two columns of surface tiles. Each tile has the provider mark,
  the name, and a 3pt ring per window holding the remaining percentage and
  a radial daily-budget tick, with the short label and reset countdown
  beneath.
- **Provider marks** are vector Simple Icons paths (CC0) on a themed tile.
  Claude keeps its coral. OpenAI/Codex and OpenCode use primary text.
  Providers without a mark use a monogram.

The footer shows the last-updated time and a compact Open Quota button (`.dockCompact`), which routes to the
full quota workspace in the same native window. Quota menus can be used
before collapse.

**Workspace transition.** A click or a double-tap of Command expands the same
native window into the workspace at the notch's location. Closing it, moving
the pointer out of the window, or clicking outside returns that window to the
notch. There is one conversation host, retained across these transitions.
Hover never activates the app, mounts the conversation, or marks responses
read. The workspace reserves a 12pt horizontal and 32pt vertical safe inset
for the contour, and the entire workspace, including its header and bottom
controls, fits inside it. Native panel dimensions include these insets.
Responsive content dimensions exclude them and clamp to the selected display.

Revealing the workspace with the shortcut coordinates a 460ms edge expansion
with a restrained inward spring slide and a staged content fade. Collapse
takes 260ms. Repeated toggles cancel content animations, and focus is
available immediately. Leaving either the preview or the expanded workspace
collapses it after a 350–400ms grace period; returning cancels the dismissal.
Attached sheets and popovers stay usable, and fullscreen stays open. Reduce
Motion makes geometry changes immediate and replaces the work animation with a
static symbol.

**Placement.** Drag the notch along either side of any connected display. It
snaps to the nearest side and persists that side, the display, and the
relative vertical position. The context menu also offers left/right
placement and Quit. Screen changes clamp the surface to an available display.

### Office simulation and exterior

The music controls check playback while the scene is visible. Hiding the window
or covering the scene with the compact desk suspends polling. Playback continues
and the controls refresh when the scene returns.

The 3D office projects canonical bot identities, live session activity, and Kanban
assignments. The office reuses the notch's live session and dispatch titles and
steps, along with the shared Bot activity board when no details are available.
Live session status does not depend on Kanban freshness. Any bot with
running work uses its assigned workstation. When the desks fill up, additional
bots work standing at reachable points inside the office wings. Keep the central
hall, seats, break spots and their approaches clear. Full planning and review
rooms send extra participants to their own work positions. Removing a bot from
the displayed roster frees its slot for reuse. If another
session is blocked, the attention status stays visible without stopping the
work pose. A status-only working signal does not replace a current running
Kanban card's details. Each rostered bot has one character even if it is
working in several sessions. Each bot starts at a distinct home position;
shared leisure destinations are reserved
before travel. Refreshes and desk changes preserve walking continuity. Ambient
breaks do not claim task progress. Planning/review interactions require a shared
reported board and phase, and begin only after both participants arrive.

Bots persist. Hiding bots only hides them; the simulation keeps running and
showing them resumes where each bot stands. Placements also survive closing and
reopening the office and app relaunch. New idle bots randomly choose among
uncrowded activity spots. Coordinates are checkpointed every ten seconds and
on leaving Office; no task content is persisted. Newly shown working bots start
at their assigned workstation. Bots already in the scene walk back when work
starts. Idle bots spread across the whole office. Solo activities are ranked
against crowding and repeat visits, so every room gets used. Activities include
coffee, reading, strolling, arcade games, charging bays, workbenches and parts
shelves. Idle
colleagues sometimes pair up at facing chat spots for a short scripted chat:
wave hello, take turns talking (a speech bubble marks the speaker), share a
laugh, high-five, and wave goodbye. A reported task always takes priority and
ends a chat.

Bot animation uses jointed pivots (hips, waist, shoulders, neck) and one
per-frame pose driver that blends toward each target. Sitting, standing,
walking and gesturing never pop. Walking eases in and out across corners on
smoothed routes. The gait has counter-swinging arms, a forward lean, torso
twist and a speed-scaled stride. Walkers brake before entering another bot’s personal space. After a standstill,
one bot looks for a clear sidestep or backs up to a passing place. If a queue
blocks that retreat, the other bot gets a turn to yield. The yielding bot pauses
briefly before resuming its assignment. These detours respect walls and furniture. Walking routes and leisure reachability checks run off the main
actor. Drag input accumulates between scene updates so the camera moves once per
rendered frame. Releasing a moving drag lets the camera glide and ease to a stop
(grabbing, keys or Reset stop it; Reduce Motion never glides). A mouse wheel zooms;
two-finger trackpad scrolling pans like a map, pinch zooms, a two-finger twist orbits,
and Command- or Option-scroll zooms on any device. Reduce Motion snaps bots to their destination pose and
disables leisure and chats.

Bots look toward the next path segment and slow at tight bends. The mail station
has parcels and cubbies, and the snack area has a vending machine and water cooler.
Bots reach for mail and snacks, carry coffee and hold an open book when reading.
Paired chat locations include facing café seats and the shared project table.

Lower cubicle panels and shorter displays keep heads visible. A light above each
monitor switches on when its worker reaches the desk and switches off on departure.
Floor-standing panels with trim caps, end
panels that stay clear of seat approaches, and a cork tackboard frame each desk.
Six desk personas rotate so neighbouring cubicles never match: plant lover,
gamer, organizer, traveler, maker and reader. Their static props include
succulents, a robot figurine, an inbox tray, sticky notes, a calendar, a globe,
postcards, a backpack, a desk fan, a puzzle cube, a blueprint and a desk lamp.
Every room has its own floor finish and signature furniture, so no two rooms
share a table set. The café, beside the entrance hall, has checker tiles, a
slatted-oak coffee bar with an espresso machine and pastry case, bar stools,
bistro tables and booths under pendant lamps. An open library nook sits south of
the café, with bookcases and two reading armchairs. The planning room in the east
wing holds the kanban wall with two stand-up rows, a sticky-note wall, a roadmap
strip, a standing table and a round huddle table. Mission Control has two
tiered console rows facing a display wall. The Parts Depot has warehouse racking,
aisle lines, a pallet and a packing bench. The Game Room has ping-pong and two
arcade cabinets. Maintenance has a robot service lift and a tool chest. The Design
Studio has plank floors, an easel and a slatted accent wall, and the QA Lab has an
ESD mat. Rooms also carry everyday fixtures: water coolers, extinguishers,
charging-pad caution stripes, an Assembly Bay safety line, a QA parts-bin rail
and a server-room cable spool. The office shows no clocks or other displays that
would need to state real time or data.

The exterior is a connected campus forecourt: stone promenade, timber pergola,
seating terrace, fountain court, planting beds, and bicycle parking. Outdoor
seats are reachable activities, while solid furniture and landscaping contribute
to the same obstacle map as the interior. Reuse cached geometry and materials;
static scenery does not introduce animation timers.

The campus sits in countryside that runs to the horizon, so it never floats:
a meadow just below the site slab, a hedge around the back and sides, an
access road to a country road, a car park with parked cars, striped farm
fields, a pond, tree clumps, and rolling hills hazed toward the horizon. It is
static scenery merged by the batcher and lies outside the walkable site.

Time of day follows the local clock (`OfficeDaylight`). The sun's position is
computed from the date and time at a fixed mid latitude, so sunrise and sunset
move with the seasons; +x is east and the midday sun sits over the forecourt.
The coordinator re-reads the clock every 30 seconds. Sun elevation sets the
sky colors, light, stars, and night bloom. Lighting (`OfficeSceneLighting`) is a
key light that is the sun by day (clamped to a low elevation at dawn and
dusk) and the moon at night, a sky-tinted fill from the opposite side, and the
sky gradient as image-based light, cached per two degrees of sun elevation.
Night is moonlit, not black: the moon key, the fill, and a lifted blue-grey
copy of the sky used as ambient light keep the countryside readable while the
lamp pools still read as night.
`OfficeSky` draws a gradient dome, sun and moon discs, a merged star field, and
low-poly clouds held beyond the site so they never hide the office. The clouds
drift slowly (one transform per frame), and the drift stops under Reduce Motion.
Sky geometry casts no shadows (macOS 15 and later). macOS 14 keeps a flat
horizon-coloured background, RealityKit's default image light, and clouds
only. Shadow reach follows camera distance. Street lamps ring the
site (sidewalk, both sides, the back and the forecourt), and rooms without
their own pendants have slim linear ceiling lights, so the office reads as lit
at night. Lamps, sconces, ceiling lights and bollards do not add dynamic
lights; each one lays an unlit, transparent glow pool on the floor, which the
static mesh batcher leaves unmerged (merged meshes carry no UVs) and which
never registers as an obstacle. A screen-space finish (`OfficePostProcess`)
applies a light warm grade, bloom on near-white lamps, signs and screens, a
and a soft vignette. The scene itself is never blurred: no tilt-shift or depth of
field. Cached Metal pipelines run the two bloom passes at quarter resolution, and the
full-resolution composite samples the bloom once. Working textures change only with viewport
size or GPU; frame rendering builds no Core Image filter graph. If the effect is
unavailable, the original frame still renders. Apart from cloud drift and the clock-driven sky, none of it animates.

The office palette is derived from the selected Herm theme (`OfficeScenePalette`).
Only the shell follows the theme: plaster, floors, trim, paving and ground take
the hue of the theme's base surface at fixed lightness, with saturation capped
so strong themes tint rather than flood the scene. Furniture stays one
honey-oak studio set with low-poly potted trees in every theme. Dark themes
dim the same materials; light and sky follow the clock in every theme. The theme accent tints glass, signage and screens only. Room floor finishes blend toward the base floor so they stay calm
in both appearances. The Glass skin follows the system appearance. Changing the theme
rebuilds the room materials, lights and background in place. Rooms are
identified by numbered hanging signs with a title and a short subtitle that
names the room's work (for example, QA Lab: Tests & verification). Every bot is the same
robot with a luminous white shell, dark visor, glowing eyes, broad colored headphones, a
back battery pack and an antenna whose bulb shows the status color; the face
silhouette is never extruded into a body. Bots with a Herm Face (including missing
avatars) use their skin-aware face color as the accent, custom artwork uses a seeded
accent, and a main-session robot wears gold with a compass badge. Main sessions share the default bot's face identity. Avatar and
skin changes replace the visual in place, preserving travel, placement, and selection.
A single status vocabulary (`OfficeAgentStatus`, mapped onto `DockStatusTone`: Blocked,
Working, Review, Queued, Idle, Not current) drives robot eye color, bubble tint, HUD
dots and roster order. A matching floor ring marks current work and clears when
the bot is idle or its data goes stale. Selecting a bot shows a floor selection ring, and the
selected bot turns its head toward the camera (within ±0.9 rad) unless it is chatting.
Between blinks the visor eyes open to the status (`OfficeAgentStatus.eyeOpenness`):
wide and pulsing when blocked, relaxed when idle or queued, dim when not current.
The antenna sways faster with activity; its bulb pulses while working and flashes when
blocked or celebrating. Work routines are paced loops, offset per bot: typing comes in
bursts broken by a lean back with a hand at the chin and a mouse reach; review reads line
by line with a head sweep, scroll, chin rub and nod; planning points, ponders and counts
off; resting bots look around and sometimes stretch and yawn. Seated idle bots nod off
about once a minute (eyes closed, head drooping, rising sleep bubbles) and jolt awake;
charging bots sleep the same way. Strolling bots check a phone and look around the room.
While walking, the profile seed varies arm swing, torso sway and bounce.
Distance sets footfalls. Acceleration tips the torso forward on push-off and
brings the hands forward when braking. On bends the outside arm opens and the
visor counter-tilts. The support foot stays grounded while the torso rises.
The desk and inspector use each agent’s own status, including queued and stale work.
A status change Hermes reports plays one short reaction (`OfficeBotReaction`) layered
over the routine and faded out: entering Blocked raises a hand, finishing work
(Working to Idle or Review, Review to Idle) raises both arms with a hop (a chair
bounce when seated) and a squint, and starting work nods. The first sighting and any
change into or out of Not current never react. A bot that stops walking within 3 m of
a free colleague with a clear path can wave and receive a delayed nod. Both
participants must be free, with a twelve-second cooldown between greetings. Reactions never play
while walking. Head motion, blinking and reactions stop under Reduce Motion.

Each bot carries an AppKit task bubble instead of an icon. The full tier shows
a status dot, bot name, reported status with time elapsed since the task
started, task title, and the latest reported step. Running work shows an
indeterminate shimmer, never a percentage. At room scale the two-line sign pairs the bot name and
status with the reported title or step. Signs slide horizontally with the pointer
anchored to the bot before collapsing to name pills. Selected idle bots use a name pill. At close range, idle bots with an activity can show a compact name and action
in remaining space. Other unselected idle and stale bots have no labels, and
crowded bubbles step down to a dot instead of overlapping. Bubbles rise in when
they appear and pop when status or task changes. Those animations stop under
Reduce Motion.

The Office desk is a docked leading pane, divided from the scene by a single
hairline. It never overlaps the scene. In narrow containers, the same layout
slot switches between desk and scene without losing the tab, filter, bot
selection, or camera state. The page header's leading sidebar toggle, beside the
back and forward buttons, collapses the desk with a slide so the scene takes the full width; selecting
a bot or the board reopens it. When Hermes can create tasks, a `.dockSecondary`
**New task** button follows the gateway picker and opens the shared task composer sheet.
The floating toolbar groups bot visibility and follow, map and heat,
then snapshot and reset. The minimap uses small neutral marks for idle or stale
bots, larger circles for active work and squares for blockers.

The single-gateway desk uses five labeled icon tabs in a shared track. Work links to
populated open Kanban lanes when current and previews the three newest events.
View all clears the event filter. Chats searches the gateway’s visible bots, loaded
conversation titles, group names and member names. Keep each bot’s main chat
separate from its profile-scoped sessions. Open sessions and group rooms in the
desk using the shared composers. Selecting a scene bot or wall lane exits chat.

When space permits, a floating control opposite the map cycles through blocked
then working bots. One bot gets one full-width hit target. For several bots, align
the count menu with the previous and next buttons at their shared scaled height.
Keep row padding inside each action so the hover fill surrounds the label and
adjacent controls stay independent. Locating a bot changes only the camera. Suppress the control
when bots are hidden, while the blocked alert is visible or when no work qualifies.

Work uses status-tinted signage cards with a named status, task and latest step.
Concurrent sessions share one avatar and show individual states when mixed.
Crew and Kanban use divider-led rows. The crosshair on a row or an attributed
Activity entry centers the bot without opening details.

**All gateways** shows one scene and a searchable desk grouped by gateway.
The desk shows matching counts for All bots and Active work. Switching tabs
leaves the scene intact. Each gateway lists active tasks in divided rows and idle
bots in an adaptive grid. Groups with more than four idle bots collapse that grid
by default. Search reveals all matching bots. Each gateway owns its session,
task and profile identities. Scene labels lead with the gateway picker’s icon.
The full gateway name remains in help, accessibility text and the roster heading.
Handoffs and task interactions stay within the originating gateway. Unavailable sources identify their state and suppress live activity.
The combined desk is read-only. Each group links to its own Office for actions.

Office work goes through the same paths as Kanban and Tasks (`OfficeWorkActions`); a
command the connected Hermes cannot run is hidden, never shown disabled without reason:
- **Task actions** (outlined `DockMenu`) list the lane's status changes (Mark Done,
  Block, Retry, Archive) and edits (comment, assign or reassign, schedule, promote,
  reclaim) that pass the Kanban capability checks. Each opens the existing Kanban
  confirmation or `KanbanMutationEditor`; pending writes disable the items. Delete stays
  in the Kanban inspector. Nothing in the Office navigates to another page.
- **Chat with a bot** is a `.dockSecondary` Chat button beside the quick message field
  (one row) and opens its
  persistent bot chat in the desk side panel, in place of the details: an
  `OfficeInspectorHeader` (avatar, name, back) above `SessionPaneChat`, the split
  pane's transcript and composer. It opens the chat with `resumeBotChat` in the Office
  gateway's workspace conversation, the same path as the sidebar's Bot Chat, so the
  workspace selects that chat too. Drag the desk's edge (column-resize cursor) to resize
  it from 300pt to 70% of the window; the width is remembered and double-click restores 364pt.
- **Quick message** is a field at the row's compact button height (it matches the Chat
  button on every skin) with a 22pt send `DockIconButton`. Sending starts a new session for the bot; a failure shows the
  `safeSummary` text under the field, success shows a relative "Sent … ago" line. It is
  hidden while Hermes is offline.

- **Work** groups bots by needs attention, working now, and review or queue.
  A bot appears once, at its highest-priority status. Rows use the bot avatar,
  a `DockStatusPill` (status icon and label) for the status, Crew rows included,
  up to two lines of reported work and step, and a concurrent-work count only
  when there are multiple active items. Idle bots do not fill the work list.
- **Activity** mixes real session steps, recorded bot handoffs, and reported
  Kanban events in timestamp order, with a filter for each source. Each source
  keeps a bounded recent window so a burst of one kind does not erase the
  other kinds. Offline events are last reported, not live.
- **Crew** is a searchable directory. Selecting a bot focuses its workstation
  or current scene position and opens the same desk details.
- **Kanban** shows populated lanes as cards with counts. Task rows show title,
  priority bars, assignee and reported step; selecting one expands its fields and
  task actions. An unavailable board shows last reported tasks or an unavailable
  state. The physical Kanban wall opens this tab.
- **Bot details** are a drill-in within the desk. Each concurrent session or
  dispatch has its own state and reported step, with recent events and recorded
  handoff origins when available. Known stored sessions open the existing
  Timeline inspector. The header subtitle carries role and availability (no separate
  status pill). The current task is one card: a `DockStatusPill` lane and priority
  bars, title, step, running time, a three-line description with Show more, then the
  key/value fields in a collapsed Details disclosure and the task actions. "Assign a
  task" is an outlined menu shown only when assignable tasks exist; other assigned
  tasks lead with a status dot.

Scene tools sit in the bottom HUD toolbar: show bots, **Follow** the selected bot
(the camera's ground target eases after it; any drag, key or Reset stops it), the
**map**, the **activity heatmap**, and **Snapshot** (Copy image or Save image…).
The minimap is a top-trailing HUD panel with the authored room floors, one status
dot per visible bot and a ring at the camera target; clicking it glides the camera
there. The heatmap tints each room by how many bots with reported work stand in it
(working, review or blocked; the smallest enclosing floor wins), in the most urgent
status hue, both on the floor and on the minimap. Idle and not-current bots never
add heat. When Hermes reports a bot newly blocked, a top HUD toast names it with
**Show** (focus and open details) and dismiss; it clears after eight seconds.
Dotted teal arcs join the bot or main session that started a piece of work (its
origin session) to the bot doing it, and only when both are on the roster.
Assignable Kanban tasks in the desk can be dragged onto a bot to assign them,
through the usual confirmation, when Hermes supports assignment and data is
current. Clicking a lane row on the Kanban wall opens that lane in the desk.
Activity has a replay bar that steps or plays through the recorded events oldest
first, moving the camera to each event's bot without leaving the desk; it replays
only what was recorded.

The front of house has a reception counter by the entrance and two phone booths
under the neon sign; the operations corner has a printer and a plant, and the
west console is a hot desk with a laptop.

Idle bots spread through the whole office. Every room floor of at least 9m² without an
authored activity gets up to two standing spots near its middle, clear of furniture, and
spot choice ranks down rooms that already hold bots and the room a bot just left. When an
idle bot has arrived somewhere, its bubble names what it is doing (Getting coffee,
Reading, Recharging, Playing arcade, Chatting, Napping…) and floats gently; the compact
bubble shows it after the name, the full bubble as its last line. Bubbles over real work
never show it.

No percentages, invented timelines, or resource meters are shown.

### Navigation sidebar

Command Center lists Open work from the current layout before actions. Match exact
titles first. Arrows and hover change the scope preview only; Return activates the
highlighted result. Do not index browser history, transcript text or closed tabs.

**Connection paths.** In Gateway connections, expand Machines, agents and live panes to answer “Which machine owns this chat, and can I open it now?” Each path joins a machine to its named Hermes Agent gateway using existing connection and reconciliation state. Select a path by click, keyboard or VoiceOver to highlight it and reveal its reported bots (18pt avatar beside each name), verified process owner, active chats, decisions and mounted visible transcripts below. Select it again to return or select another path to switch details without switching gateways. Long paths wrap onto two levels. For example, a reconciling remote gateway has a dashed link and shows last known activity with chat links disabled until online. Missing inventories stay unavailable. Opening a chat uses its original gateway; inspection never starts a refresh.

Gateway connections expands by machine and gateway. List reported agents, active chats and decisions with their owners. Open a chat through its original gateway only. Separate reconciliation from transport health and message delivery. Count mounted visible transcripts on demand and explain what they follow without adding a poller or a performance mode.

The desktop shell lays out the Chats list, current page, and session inspector in
the window's SwiftUI host. It commits final widths immediately when visibility
changes. The narrow divider has a wider grab area and can be adjusted with VoiceOver.
While dragging, the Chats list follows the divider as layout time allows and keeps
its scroll position. Open chat columns reflow during the drag on separate ticks.
Feature-local AppKit splits keep their own frame-sized pane hosts and transitions.

Below search, group the sliders icon, current view name, and down caret into one compact, unboxed menu on the left. Keep 10pt of horizontal padding on each side inside the hover area. Align the view actions on the right.
The menu defaults to All, restores the saved view, and offers All, Inbox, Done, Agents & Groups, Sessions only,
Projects only, and Runs. Selecting a view clears search and exits
Pinned. Use an icon-only pin with a tooltip and accessible name in Inbox, Sessions only, and Projects only.
Use overlapping chat bubbles for All in the menu. Reserve the four-square grid for Chat tiles.
Done filters loaded conversations to read, idle history with a seen time covering the last update. New
activity removes the match. Switch to Inbox for the unfiltered list. Neither view archives chats or changes files.
Anchor transient bot activity near the lower edge of search. Stack notices downward
across gateways and clip the overlay to the session pane, clear of the window toolbar.
In All, stack independently scrolling sections with sticky, draggable Pinned, Recents, Agents & Groups, Projects, and Automations headers. Keep each header outside its scroll viewport so Glass clips rows at the edge without fading a whole folder or directory. Omit gateway headings in All and show directory rows regardless of gateway collapse state in Agents & Groups. Start with Recents expanded and Automations collapsed. Keep actions in each expanded header. Drag the boundary below an expanded section to resize it (row-resize cursor); the next sections share what is left and always keep their headers. Double-click the boundary to return to the automatic split. Resized heights persist.
Anchor the insertion line to the top or bottom half of the hovered header. Keep drop targets stationary during hover, including the last header. Animate the reorder on drop.
Runs opens automation history directly, with refresh and mark-all-read in the view toolbar.
Show more reveals at most ten more sessions per click in recents, runs, dated lists, agents and projects.
Use underlined 11pt metadata text for Chats pagination links, brightening to primary text on hover. Keep each agent and project limit independent. Show fewer restores the initial limit.
Inbox, Sessions only, and Projects only offer the layout menu beside Pinned.
Hide the layout menu during search and in Pinned. Group the switcher menu under Agent layout and Agent order.
In Projects only, put Sort, Add, and Refresh in the view toolbar alongside the pin.
Keep the folder and project name together on every gateway. The chat view menu can switch all folders
to neutral ink. Its chat completion menu mutes one gateway on this Mac for one hour and shows the local
expiry alongside Unmute. This never silences decisions or failures.
Collapsed project folders show the most urgent loaded request beside their count. Opening the folder
puts that chat first, even beyond the first page, without expanding other folders or changing saved order.
In All and Projects only, drag the project icon or name within its gateway. Dim the source, show a folder preview, and mark the insertion edge. Use folder spring motion unless Reduce Motion is enabled. A successful move switches to Manual order from the visible order. Clicking toggles disclosure. Keep trailing actions outside the drag target. Preserve hidden profile positions and keep session ordering independent.
Newest first uses the newest loaded session in each project without fetching collapsed histories. Show the agent-filtered project tree directly below the picker, with a disclosure for each folder. Switching between Horizontal list, Agent picker,
and Agent rail preserves the view. Default to the horizontal list. Keep it pinned above the
scrolling list, never inside it. With multiple
gateways, mark the lower right of each avatar with the local or remote icon
and include the gateway name in help and accessibility text. Clicking an
avatar in the horizontal list or rail filters by agent and gateway. Highlight
the selected agent and keep the full roster in place. Click again to clear
the filter while retaining the explicit gateway scope. Preserve selection
across layouts. Start the horizontal list with a non-draggable All tile
that clears the agent filter. Stack up to three visible agent avatars from the displayed gateways in the same space as one avatar. Use the group icon only when no avatars are available. In all three layouts, show the selected agent’s
Main chat as a flat row with a two-line preview above the conversation list.
Align its text and bottom hairline with session titles. Show a short leading accent
line only while Main chat is open. Keep the divider visible across selection changes.
When the picker shows the selected agent, omit the duplicate avatar in Main chat,
matching sessions and that agent’s message headers on the same gateway. Keep unread
and activity marks visible. Align agent and group timestamps at the trailing edge.
Show the latest recorded activity age in readable units (for example, 4 mins ago,
1 hr ago or 1 day ago) on mounted session rows. A shared minute tick refreshes
only the timestamp labels whose text changes. Missing dates omit the label.
Keep the timestamp in the existing trailing metadata slot and truncate long titles.
Selecting a session opens its existing chat.
Use 14pt glyphs in 28pt square targets with 2pt spacing for trailing Chats view actions. Share the bare icon hover treatment and horizontal ellipsis. Fill the pin when Pinned is active.
In Inbox, show conversations directly without a Recents heading, count, or disclosure.
Snooze a primary chat for an hour, a day, tomorrow at 9 AM local time, or a chosen future date and time.
Show the deadline with Undo. In Snoozed, order by earliest deadline, include the profile, session ID and
time left, and offer Wake now. The reminder context menu can add another hour. Neither waking nor undoing changes the unread flag. Fresh decisions and
failures wake their own chat; reconnect replay does not.
Place Mark all as read and Refresh before the pin and layout controls in the Inbox toolbar.
With an agent selected, show Main chat above the list and keep both actions in its context menu.
Offer Open main chat in the horizontal avatar context menu.
Session hover reads only the cached reply, delivered filename and current question or failure. Hide session
previews removes this content from rows and hover help. Hover never acknowledges the chat. Review chat
opens a failed session without sending anything. Rename and archive errors stay beside the affected row.
Drag an avatar or its label horizontally to reorder it without selecting it. Keep the lifted item under the pointer as neighbors
move. Holding at either horizontal edge scrolls the list. Share the rail’s
per-gateway and All gateways orders, including VoiceOver adjustments.
The picker replaces the list in the same area and
filters by agent. Keep a selected agent visible with a clear action across views.
The rail replaces both inline presentations. Show Needs you above the menu only for actionable requests.
Stack live requests by urgency across connected gateways. The collapsed stack names the highest priority
reason; opening it reveals that child first. Emphasize a new count once unless Reduce Motion is on.
Next decision is an icon button in the expanded heading; it cycles through live rows when more than one is waiting. Confirm the remote host before navigating, recheck the destination
and never submit a reply or decision. Opening one item leaves the other requests in place.
Use a filled amber warning triangle and a matching count beside Needs you. Align request avatars under the triangle and titles under the heading. Keep the reason and agent on a separate line. Leave space around the divider above the view menu.

In Agents & Groups, mix folders, rooms, and agents at the top level per gateway.
Across several gateways, default to Mixed: one combined list with no gaps or gateway headers.
Top-level agents, group chats and folders share one order across gateways (Manual order is saved
locally and drags move entries between gateways' stretches); a folder and its contents stay on
their own gateway, because Hermes folders cannot hold another gateway's agents. Mark each agent avatar with the local or remote gateway icon, naming the gateway in
help text and unavailable notices. The **…** menu's Gateways section offers Mixed and Separate by
gateway, each with a one-line description. Separate restores collapsible gateway headers. Hide
the choice when the list shows one gateway.
Agent rows open on click and drag like session rows: in Manual order the drag reorders, and
dropping it in the conversation area opens the agent's main chat as a split column. Mount the
row's New chat and expand buttons only on hover or selection, in reserved space, and expose
both as accessibility actions; per-row hover trackers made long rosters drop frames. Never
put `.onDrop` inside a scrolling chat list: it costs every scrolled frame several milliseconds.
Use `sidebarDropList` with `sidebarDropRow`; the scroll view's `sidebarDropHost` receives the
drag. Resting Herm faces draw as cached
bitmaps (`BotStillFace`) and go live on hover or activity.
Indent folder members. Drop at an edge to reorder, or in the center of a folder to file a row.
Default to Manual order. Newest first sorts siblings by activity, including the latest child
of an agent or folder, and leaves saved positions intact. Give reorderable pinned sessions and
the agent switcher independent order choices. Use the gateway header for group loading
progress and compact inline indicators for pending sidebar lists.
Use one search field and one creation menu for New Agent, New Group Chat, and New Folder.
Offer a gateway submenu for multiple destinations. Under More, put Agent appearance above Generate Herm Faces. Reuse the live three-preset picker and keep it available offline.
More also toggles Show all agents: the conversation area beside the list becomes a four-column
grid of compact agent cards (`AgentGridPage`, `.dockCard`). Header: avatar, name, a gateway icon
(when several are listed) and role, with a Working or Waiting status pill on the right only while
busy. Then two lines of description and a `.dockWell` config block: the model maker's mark (as
session rows resolve it, else the provider's, else a chip icon, never a letter guess), the model
(the pin, else the profile's `model.default`, else Default model) over its provider slug, a
reasoning-effort pill trailing, and the first fallback (+N) with its own mark or No fallback.
Below the well, labeled counts of enabled skills, toolsets and MCP servers. Model and
counts come from `profiles.describe` for every profile in parallel; fallbacks follow from
`GET /api/config?profile=` (RPC `config.get` only as a fallback, since it blocks the gateway read
loop). Rows show redacted placeholders, never guessed values, until Hermes answers, and Fallback
unavailable if the read fails. A card opens the agent's
main chat and closes the grid; so does picking a chat, or the toolbar's close button.
An agent row's context menu belongs to the row itself, not its nested sessions, and offers Agent
settings (the profile editor sheet on that agent's gateway) above Move to Folder. The row's
subtitle describes the main chat only; another session's live work stays on that session's row.
Start each gateway expanded.
Collapsing a gateway keeps its counts visible and preserves its agents’ session disclosures. Show the visible working count when
positive, a working ring, a live detail when available, and Waiting for blocked
agents. Use the latest activity time. Opening an agent and starting a new chat
are distinct actions. Connect the newest two sessions to each agent with
curved branches. Place status marks at the trailing edge beneath the time. Preserve session actions. Allow collapse
and expansion to older sessions. Drag an agent onto another agent or its nested sessions to reorder within a gateway. Keep the order shared with the gateway picker and rail.

Keep preview text at body size. A timestamp or selection change must not shift
the row’s title. Use the same hover region for row actions and the full preview.
Collapsible section labels accept Space and Return when focused. Underline the
focused title when the pointer is outside the header. Keep trailing
actions separate so a refresh never collapses its section.

The connection popover shows the main gateway and a compact list of enabled
additional gateways. Each row pairs the gateway name with a status pill and
shows its transport and version underneath. Gateway settings opens the Gateway
category directly. The main Local gateway shows its installed version. Other
gateways show their running version while connected, with Version unavailable
when Herm cannot read it. Disconnected rows omit the unavailable version label.
Version availability does not change connection status. A gateway with an
unavailable connection shows a Reconnect action in the popover and a compact,
unboxed status row inside its Chats section. The row leaves an 8pt gap above it
and uses a 28pt icon-only Reconnect action beside the status, matching the size
and right edge of the section header actions. During
a retry the status shows progress in place. The row exposes diagnostics on
hover and to VoiceOver. Both actions retry only that gateway
without replacing the workspace or dropping saved rows. The rail dot changes
to warning when another gateway needs attention. An inset for the local
messaging gateway shows its default profile, current status, and process ID
when Hermes reports one. Refresh and confirmed restart stay inside the inset.
The inset appears only when a local gateway is enabled.
The main gateway status reports a failed manual reconnect alongside the latest
available diagnostic. Gateway diagnostics wrap at the popover width and can be
selected and copied. If a local connection fails without a specific error, show
the Hermes CLI diagnostic from that connection attempt when available.
An open chat on that gateway shows a centered recovery state in the conversation
area. It names the gateway and offers a primary Reconnect button. Connecting and
reconnecting show progress in the action slot. The desktop inspector leaves its
pane quiet. When the narrow layout shows the inspector in place of chat, it shows
the same recovery state. Preserve the tab, draft, and reading position while the
gateway reconnects.

Working and unread activity follows each session through selection, pinned rows,
and project summaries; the notch uses the same session activity state.
Each session row shows at most one status mark below the timestamp. Approval, clarification, running, and failure
icons take precedence over the unread count. An unseen failed turn from history
shows a red triangle using `dockDestructive` in that slot, including in All profiles. Use a 14pt status mark and let unread counts grow inward.
Give ordinary session titles
secondary text and timestamps metadata text. Use primary text for selected, unread,
failed and input-requesting sessions. Keep inline editing at full contrast.
Align session titles with the section heading. Use the standard 12pt `rowTitle` for session titles, inline renaming, Needs you titles, agent names, and Main chat. Use 11pt `metadata` for previews, matching the timestamps. Replace the time with actions on hover or focus.
Use a subtle rounded selection fill without a border. Give the agent avatar and gateway icon separate circular badges with 14pt content and equal compact insets. Keep project and source in separate compact pills, with the colored folder and project name together. Space the badges and pills 2pt apart as one cluster, with a wider gap before the detail text. Keep the message excerpt in the hover card. The hover card also names the full model beside its provider mark, including models without a known mark, and shows Started and Updated times when they differ. Let the project name use the space left by the badges, source, and trailing status. The trailing status takes no width or gap while it is empty, so the provider mark ends on the same right edge as the timestamp. Use this same row under agents and projects.
Opening the session acknowledges
the history warning while retaining error details in the transcript.
Approval and clarification marks follow open requests, not historical activity
names. A confirmed answer clears the mark and refreshes the Needs you list.

Canonical Bot Chats belong to Bots and do not appear in Sessions, even if a
gateway reports them as visible or pinned. Ordinary sessions owned by bots remain
in Sessions. Match roster chat IDs within the owning gateway and profile.

A fixed Search chats field beside New chat filters loaded session titles,
previews, and project names case-insensitively in the selected Bot scope. Nonempty
search replaces the normal sections with deduplicated results in newest-first order,
including pins and project sessions, independent of section disclosure and the recent
row limit. A count and no-match state describe loaded sessions; projection failures
remain visible. Above them, matching Agents and Group chats list only gateways with a
match; a section or gateway with none is left out rather than showing its own empty or
loading line. Clearing search or pressing Escape restores existing disclosures.
While the first search runs, use its results heading for the loading status.
Search is transient presentation state and does not fetch transcript history.
Keep Chat tiles in the sidebar title row. Put agent layout and order in the
chat view toolbar. Preserve previously saved section visibility.
The pin filter opens chats and message bookmarks directly without a section header
or disclosure. Ignore saved Pinned disclosure preferences in this filter.
When visible, Unread, Needs you, Running, and Archived collapse independently in the selected agent scope.
They start collapsed. Recents cannot be hidden. Expanded live sections share one
active-session read per profile while visible. Opening Archived loads the archive
on demand. Keep its disclosure available during search and match archived rows
against the same query. Loading and incomplete notices stay inside their sections.
Pointer and search updates reuse the sidebar’s session inventory for unread badges.
Recents and Automations reuse sections prepared when the session inventory changes.
Pinned rows and status marks also come from that projection. A pinned conversation remains visible in Recents as well as Pinned. Unread-count reads
pause while the Chats list is collapsed or covered. Show a badge only for a confirmed positive unread count. Leave missing counts blank while reads retry.
Background activity groups and sorts rows off the main thread. Initial rows and
selection changes appear immediately.

The bottom connection indicator opens a quick-action popover in every connection
state. Show Herm's backend connection separately from the local default-profile
messaging gateway. Reuse General's gateway status, refresh, confirmed restart,
pending, and unavailable states; offer Reconnect when the backend is offline.
Use inline-sized text actions in this compact popover.
Show the latest redacted diagnostic under its gateway status. Diagnostic text
wraps across the popover and can be selected and copied.
Keep the title and Gateway settings fixed. Scroll everything below them once the
content reaches 520pt, or less on a short screen, so the popover stays on screen.
Keep the indicator's dot tied to backend connectivity.

The sidebar is the reference implementation of the navigation patterns in
the design system; other panes copy it rather than restyle it.

The GitHub destination groups Pull requests and Issues under one icon, selected
while either page is open. GitHub shows a 200pt section panel with shared
`DockNavRow` controls beside the selected page at widths of 960pt and above.
Narrower workspaces use a section picker in the GitHub header. Section navigation
retains each page's model-owned filters, selection, and drafts; returning to GitHub
reopens the last section used in this app session.
Pull requests, Issues, and Repositories are always available within GitHub.
The section panel reserves the window-control clearance; the page title row beside
it starts without a second traffic-light inset. Session inspector tabs remain scoped
to their conversation and repository.

The desktop panes default to 25% conversation list, 40% conversation, and 35%
inspector, excluding the fixed navigation rail. Minimum readable widths take
priority in smaller windows; dividers remain adjustable.
The desktop conversation list keeps its 300pt minimum while resizing; the
workspace takes the remaining width when both pane minimums cannot fit.
Section headings stay on one line and truncate rather than wrapping vertically.
Each sidebar section scrolls on its own: its header stays pinned at the top of
its own lazy scroll view, so a long section never pushes the others off screen.
Sections that fit an even share of the height keep their full height; longer
sections split the remaining height. Search results keep one shared scroll. Headers are transparent in the list;
at the scroll viewport edge they use the matching canvas or native window
material to cover scrolling rows. Retain disclosure, actions, and section reordering.
Keep headers clickable during scroll momentum. Pause hit testing on the rows
below the headers so scrolling does not churn through their hover controls.
Section disclosure stays with the sidebar across workspace presentations. Its
updates stay in the list and do not invalidate the conversation or composer.
Each lazy section uses the same captured disclosure value for its header and rows.
Routine session polls and runtime notifications reuse older loaded history
for up to five minutes while fetching the recent page and current pins/activity.
Manual refreshes and profile switches bypass that reuse; older sessions remain
searchable between full-history reads. External changes to older rows reconcile
on the first refresh after expiry, or immediately through manual refresh.
On a cold list load, the first recent page and pins appear while older pages load.
Search covers the loaded rows while the existing refresh slot shows progress.
Unread baselining waits for the full inventory. Projects show the overview's
preview rows immediately and hydrate linked sessions as expanded groups enter view.
The Office and Chats tiles request archived activity when opened.
The floating desktop shell keeps the conversation and inspector side by side
when the inspector opens, using a 360pt conversation minimum (520pt in
fullscreen). Expanding the inspector must not replace the conversation.
Only the narrow single-workspace layout switches between those panes.

The inline agent picker shows the avatar, name, and a disclosure arrow. While a Bot's saved avatar is
still loading, the avatar slot shows a small spinner instead of a stand-in face; a
Bot whose avatar Hermes cannot serve shows its face. Each profile in the switcher
has a drag handle; rows animate into their new order while dragging, unless Reduce
Motion is enabled. The focused handle also supports arrow keys and accessibility
adjustment. The local order survives restarts without changing selection
or conversations. New chat sits beside search. Top-level
destinations (Today, Inbox, Kanban, the Tools group, and the Quota and
Settings footer) are `DockNavRow`s. Settings shows the "Update" pill when a
Hermes update is available. Tools, Pinned, Conversations, and Projects all use
`DockSectionHeader`; Tools is static, the others are collapsible, and
Conversations and Projects carry a 24pt refresh action.

The New Project modal requires a name and labels the source folder as optional.
Name-only creation saves an empty project in the Projects list; choosing a folder
also opens its first chat.

The Projects section uses one shared outline tree:
the section disclosure, label, count, and refresh action form a flat header;
each project row places disclosure and folder identity before its name, with
session count and new-chat action trailing. Sessions align under the project
name and use a title plus one compact relative-time/preview line. Show the ten
newest sessions by default, with an independent per-project expansion control
for the rest. Keep project and session rows cardless and preserve 44pt action
targets.

The session-title popover uses `SessionNavSidebarSessionRow`, matching the
Recents sidebar’s typography, status slot, timestamp, inline project label, preview,
selection, and Pin/More actions. Search and refresh remain in the popover header.

Session management follows a progressive action hierarchy: Pin is the only
direct session-management control and shares the profile-scoped pinned store
with the Pinned filter. Rename, Hide/Show, and Delete live in the row’s More
menu and context menu. Rename edits inline; visibility and deletion
remain Hermes-authoritative mutations, with a shared confirmation/error
surface. Runtime controls (steer, branch, compress, interrupt, and model
changes) stay with the active-session workspace rather than navigation.

Inbox shows the ten newest conversations by default. Show Mark all as read beside
Refresh when a completed conversation is unread. It updates seen timestamps and
clears unread flags for all loaded conversations in scope, including rows under Show more. Preserve working, approval,
clarification, and failure states.
Each session is a 50pt two-line row. The
second line may combine relative time, an inline repository identity, and a
single-line detail after the pills; missing values do not leave separators behind.
The detail is, in order: the actionable or working status label (warning ink
when it needs the user), the first prompt Hermes reports as `preview` when it
does not repeat the title, then the message count. It uses only row data, so
it costs no extra RPC, and it truncates before any pill does. Project
labels show the saved repository path on hover. Repository
identity is inline metadata rather than a capsule so the list remains calm at
narrow sidebar widths. The Pinned filter keeps its own ordering.
Drag a Pinned row above or below another Pinned row to set its local order for
the current bot or All scope. Use the same opaque drag pill and drop spring
as folder reordering. The insertion line grows into place at the destination
edge and displays immediately with Reduce Motion.
Recents and Projects order their sessions by last update.
When Hermes reports the session's model, a 14pt round badge after the source
pill shows its provider's mark (Claude, OpenAI, Gemini…), with the model name
in the tooltip and accessible label. An unknown model shows no badge rather
than a guessed letter. It reads `modelName` from row data and the cached
bundled marks, so it adds no RPC or image load per row.
Messaging origins reported by Hermes use the shared compact source pill beside
the preview. Known messaging services (Slack, Discord, Telegram, WhatsApp,
Signal, BlueBubbles, Google Chat, Microsoft Teams, Mattermost, Matrix, LINE,
ntfy, SimpleX, Home Assistant, QQ, WeChat) show only their 12pt brand mark
inside the same neutral pill, so the preview keeps the row's width; the service name stays in the tooltip
and accessible label. Other reported sources keep a labeled pill with a generic
icon. Local and unspecified sources do not show a pill.
Hovering a session row opens a card on its trailing edge, styled like the bot
rail's profile tip: the owning bot's avatar (when known), the full title, a
status, last-update and message-count line, gateway, bot, source and project
pills, then the preview below a hairline. It shows only what Hermes reported. Tool and
one-shot executions, delegated subagent runs, per-member group runs, and Kanban
workers are excluded from chat navigation, including pins, projects, archives
and search. Scheduled runs remain under Automations.

Session rows show only the device or network
glyph before source and project metadata at every width. Expose the gateway name on hover and to VoiceOver. Pinned, Recents, Projects, Automations,
and search accept loaded sessions from the additional gateways. Each gateway
also has a collapsible section with its own new-chat and refresh actions.
Recents, Automations, and Search merge those rows by last update before
limiting the visible list. Show more reveals ten rows per click and requests an
older page when the loaded rows run short. The first read is bounded and keeps
pinned conversations available. A short additional-gateway preview does not establish
the end of saved history. Check the first history page when the list becomes visible.
Use a separate cursor for each agent, starting at zero when a shared preview has few matches.
Stop at the reported total and keep the gateway’s preview visible if a history read fails.
Pinned preserves its manual ordering and Projects preserves its folder groups.
The main gateway section starts collapsed since its chats already appear
above it. A remote gateway shows a connection issue in its own section and
in its chat header. Reading a remote gateway never delays the main sidebar.
The remote transcript, composer, and split panes use the standard conversation
components. Switching gateways preserves each gateway's split layout. Pop-out
windows carry a gateway pill and can remain open across gateway changes.
Each live reply prepares Markdown chunk boundaries off the UI thread when its
editable tail fills. Completed replies use the full text, even if the live
preview is still catching up.
The gateway chat toolbar uses borderless Pop out and Return icons, followed
by the workspace toggle at the trailing edge.

The sidebar shows the bot header and the enabled sections for the selected bot.
Automations contains automation sessions separately from Recents, with its own
disclosure and row limit. Unread, Needs you, Running, and Archived follow the
existing sections by default. Inbox, Projects, and Runs use the shared Chats toolbar spacing. Saved section ordering remains customizable. Recents read every bot's
chats from one all-profile sidebar read merged with the selected bot's fresher
list. Other bots' history is baselined once from that read so first use shows no
unread flood. Drag a section header onto another to change their order; the order
is a local preference. Bot folders reorder the same way on the Bots list.

When more than one Bot is visible, the Bot switcher starts with a fixed
"All" row (not reorderable) whose mark lines up to three Bot avatars in
one row, the selected Bot first, with no overlap or backing. The choice is a local preference. It merges every
Bot's pins into the Pinned list and every Bot's chats into Recents and
search. The selected Bot's pins come from its own pinned list; other Bots' pins
come from the all-profile read's `pinned` flag. While a Bot switch is still
waiting for that Bot's own pin list, Pinned keeps the rows it already showed and
takes the selected Bot's scan rows as a preview, so moving between pinned chats
never empties the section. A scan row for the same chat settles its pin either
way; a chat the bounded scan omits keeps the pin Herm last showed. Pin keys are profile-scoped. In
this scope the second line starts with a 14pt avatar. The accessible label
and hover card identify the agent by name. Opening a row switches to its owning profile and keeps the merged
scope. Picking a single Bot leaves the merged scope.

In All gateways, the picker uses the same drag handles and saved order as
the single-gateway picker. Reordering stays within each gateway group. The
All bots choice and gateway headings stay in place.

Holding a dragged row in the picker's top or bottom edge band scrolls the
picker through rows it has not shown yet, and the row's slot follows that
scroll, so the last Bot reaches the first slot in one continuous drag. The
scroll stops when the pointer leaves the band, the list reaches its first or
last row, or the drag ends; a new drag starts from wherever the list then is.
The dragged row stays under the pointer, and the pointer's own travel still
counts, so an ordinary short drag behaves as before.

On remote connections or while conserving power, visible roster and session
fallback reads use a 30-second interval. Native cross-profile scans have a
60-second minimum. Secondary gateway bursts share a trailing recents read
at least eight seconds after the previous automatic read. Live worker status
falls back to ten seconds when visible under this policy, three seconds on
local mains power and 30 seconds when hidden. Manual refreshes and streamed
turn events remain independent of those timers.

Session activity uses `session.active_list`, not the REST index’s recent-write
flag. The visible sidebar refreshes activity every ten seconds for the selected
profile, including unopened Bot sessions and pins. Successful live snapshots
replace prior working flags so missed completion events cannot leave a spinner
running indefinitely. Stream events arriving during a read take precedence;
unavailable live reads retain the last observed activity.

Pinned is a saved-conversation outline with 8pt inner margins and a comfortable
72pt row. Title, project context, timestamp, and preview occupy separate visual
levels: project context uses a quiet folder icon, timestamps align
independently, and dot-separated metadata strings are avoided. Unpin remains a
direct trailing action while less frequent session actions stay in More. In the
Projects tree, the selected session owns the only selected fill; its parent
project remains neutral and uses only an accent folder to show containment.
Session selection is profile-scoped and owned by navigation state, so refreshes
may update projections but never clear a still-valid selection. Only explicit
navigation or authoritative removal can clear it.
Startup restoration selects from the shared session index and awaits any in-flight
list load. It never publishes a partial list over the sidebar's loaded snapshot.
An explicit refresh can supersede an older background poll after a session mutation.

### Pinned messages

The bookmark editor keeps a short label, optional accent and excerpt offset
with the existing pin reference. Derive the 160-character excerpt from the
loaded row; do not save a second copy of the conversation or guess a match.

Message pins are Hermes-owned bookmarks, separate from conversation pins and
model context. Completed user and assistant messages with verified stored row
identities offer Pin/Unpin in their existing action row. An unpersisted or
streaming row never guesses its durable identity from text or position.
The row's equality boundary includes its action target so a resumed runtime
session refreshes callbacks even when the retained message content is unchanged.
Accepted pin operations belong to the conversation model and survive replacement
of the disposable transcript projection. Revalidate the selected session and
message before a queued pin starts.

The conversation actions menu opens a fixed-size Pinned messages popover with 12pt
titles and previews. Selecting a pin pages in older history if necessary and
jumps to the exact original message; it never falls back to a nearby message.
The popover and inspector use the same author icon, label, and excerpt. Hover
shows the excerpt in the shared opaque preview panel beside the row.
Refresh, loading, empty, unavailable, stale, and mutation errors stay inside
this popover. A failed refresh retains existing pins with an error and disables
mutations until a successful refresh. Mutations display pending state and
change the pin projection only after Hermes confirms and is reread. A completed
mutation opens the popover; failures remain visible across refreshes until a new
attempt or conversation reset. An unmatched or unavailable reread is unverified.

Pins follow the compression lineage's stable message identities. Explicit
branches have independent pin sets. Profile or conversation changes discard
the local projection and fence late responses from the previous selection.
Older Hermes runtimes must show support as unavailable, never local-only pins.

### Settings workspace

**Preview before applying.** In Settings → Appearance → Density and Chat → Layout, answer “What will Chats look like if I change this?” with one shared layout miniature. Selecting Compact, for example, tightens the preview’s native insets without shrinking the text or changing Herm. The other setting follows its applied value: List shows Sessions beside Chat, while Tiles shows reply panes side by side. The preview uses the active skin and structural marks, never session content or invented activity. The applied value stays visible. Choose it again or leave the section to discard a preview. Only Apply writes the named preference; the chat default takes effect when opening Chats, not by switching the current view. Missing preferences use Herm’s existing Default and List fallbacks. At narrow widths the picker moves below the description. Keyboard and VoiceOver users can select the same options and read the preview’s layout and spacing without relying on motion or color.

**Bot appearance** follows Density in the rail’s gear menu and in
Settings → Appearance. The same picker appears in Agents & Groups and
in the profile editor. Show Blink, Wave and Plush in one row, in that order.
Blink is the default. On upgrade, switch the shared Classic setting to Blink
once. Keep saved Blink, Plush and per-agent choices. Selecting Wave restores
the former Classic appearance and persists across launches.
Changing the shared preset updates visible Herm Faces immediately, including
workers in conversation steps, the Subagents tab and voice. Only a profile ID
can select a custom appearance. Worker IDs keep each animation in its own
phase. Uploaded portraits stay in place.
A checkmark marks the saved choice. Hovering previews another preset without
changing the selection. A click selects the artwork and motion together.
Blink draws paired white eyes on a softly shaded silhouette. It shares Plush’s
rounded lighting, Wave’s Glass reflections and the Clay skin’s fleece finish.
The eyes rest upright at the center of every shape. They tilt with turns
and dip on tapered shapes as they approach the edge. Eyes lead each turn and occasionally shift
while the head holds still. This preset hides accessories and their picker
without changing the saved profile accessory.
Plush has a fleece finish and round white eyes with moving dark pupils.
Wave keeps the original shape and eyes. Idle avatars smile, look toward
the pointer and wave once. A sustained hover can then start a full turn.
The Wave tile previews the open-eyed smile and wave. An orange info icon beside
its label shares the tile’s hit target. Centered hover help and the accessibility
hint explain how to choose accessories in the profile editor. Blink and Plush
follow the pointer over the face and glance around while idle. Reduce Motion
and hidden hosts pause motion. Visible faces keep moving during live resizing. Saved PNGs and uploads stay intact.
On full-color skins, Blink previews a blue circle, Wave an orange tile
and Plush a violet cloud. Activity and hover
gestures run automatically when motion is enabled.

Shared configuration reads and saves use the selected gateway and profile.
Show the gateway’s supported choices, including plugin terminal backends.
Only show confirmed values after a successful save. Skills and MCP shortcuts
carry the selected profile to Integrations and respect unsaved edits there.
Gateway status and API setup use the connection being edited, even when Settings
opened on another gateway. Live voice fields follow the selected engine and
transcription provider. Identify Hermes Desktop voice and project discovery
preferences separately from Herm’s own voice pipeline and project list.

The macOS Settings command opens the existing Settings workspace in the active Herm surface.
General offers Quit Herm with a confirmation. Command-W closes the focused
workspace or hides the floating workspace. The menu bar, notch, and
notification delivery remain available until Herm quits.
Performance capture records timing and publication counts by default. Enabling stack samples adds stalled-frame stacks and publication call sites.

Gateway settings put Connections above the single editor. Rows separate the
connection’s role and transport from its current status, including inactive
connections and a main gateway that has been saved for restart. Add gateway
opens the editor for a Remote URL, SSH, or Hermes Cloud connection. Save and
connect registers a new gateway in Hermes Agent before saving or opening it
in Herm. A failed registration leaves the editor open without a client-only
connection. This preserves the current main gateway. Test connection and Save changes
stay with the editor. Manage gateway holds Enable or Disable, Make main, and
Remove separately from editing. Saving an inactive connection leaves it inactive.
The SSH connection test and reconnect both use the saved gateway's Hermes Agent
relay. Reconnect shows failed verification in the gateway status.
For a saved SSH connection, the gateway options offer Register with Hermes Agent.
This saves the entry in the local Agent's Webapp registry. The primary gateway
selection and the tunnel lifecycle belong to their existing controls.
When a name points to a different SSH destination in Hermes Agent, registration
and reconnect show the conflict in the existing diagnostic slot.
Report the Agent's availability and registration result in the editor status slot.
The Mac messaging-service panel runs only when a local gateway is enabled.
Saved additional connections open on every launch, and Chats displays the
connection state under the saved name. Use Local and keep this gateway converts
a saved remote main connection into an additional gateway after confirmation
and one restart. A saved connection can be enabled and disabled independently.
Inactive connections keep their settings and do not appear in Chats. Make main
keeps the previous main gateway enabled as an additional connection after restart.
The API server section opens an editor scoped to the selected running gateway.
It exposes enablement and Hermes-reported status, keeps existing usable
credentials, and changes no network settings. Starting or restarting the
messaging gateway requires a separate confirmation.

Updates uses a leading-aligned column up to 920pt wide. A Software updates card groups the Herm and Hermes Agent controls, followed by Agent compatibility and the Herm changelog. Release highlights flow from a single column to two as space permits. The version menu opens on the newest documented release. Each dated entry explains where a change appears and what the user can do or expect. A version-specific link opens the full release notes.

Settings groups destinations by purpose:

- **App:** General, Gateway, Appearance, Status bar, Notifications.
- **Agent:** Models & tools, Subagents, Providers, Chat, Memory & Context, Voice, Advanced.
- **Tools & access:** Files & terminal, Browser, Passwords & Logins, Privacy & safety, Integrations.
- **Activity & maintenance:** Active session, Diagnostics, Updates.

Settings remembers the last category locally. A missing or unknown choice opens General. Skin changes preserve the mounted surface and its
selected category, including Appearance, while updating colors and native controls.
At 760pt and wider, a 240pt rail of `DockNavRow`s
scrolls independently from the detail page. Group labels separate destinations;
narrow layouts use the same groups in a category menu below the Settings header.
The detail stays mounted across that layout change so its editing and scroll state can survive resizing.
Each detail page starts with its category title and a short description, and
opens at the top when the category changes.

- **Grouped cards.** Each detail page is a short stack of `SettingsSection`
  groups: a 13pt semibold title and an optional inline 11pt subtitle above one
  quiet card (`surface` at 0.34, `borderLight` hairline, radius 10, 14pt
  padding). Never nest a card inside a card; subgroups inside a card use a
  divider and an 11pt semibold `settingsSubheading`.
- **Predictable locations.** General contains Startup, Keyboard shortcuts, Power, and app Restart.
  Gateway owns backend connections and the local messaging gateway service.
  Chat owns Typing (including autocorrect Apple Intelligence follow-ups, and trackpad haptics), visual Replies, reply summaries,
  automatic session titles, quota display, personality, timezone, and attachments.
  Privacy & safety owns screen-sharing privacy, Spotlight indexing, window
  capture permissions, approval assistance and authentication, and checkpoints.
  Providers owns credentials and account rotation. Advanced owns agent limits.
  Subagents owns routing and delegation limits. Appearance exposes Theme, Density,
  Bot appearance, Notch and Herm companion directly.
  The theme gallery uses adaptive columns with a 224pt minimum card width;
  specimen avatar spacing compresses to keep previews within their cards.
  Notifications contains completion and repository alerts. Updates contains
  both app and agent updates, plus Hermes update behavior. Files & terminal
  keeps the working directory, execution backend, shell, file access, and output limits together.
  Panel and window share one agent updater. Its owner-scoped phase affects only
  ambient rail and companion activity, never session tasks or announcements.
  Herm checks for app updates hourly, and on app activation or opening Settings
  when the last result is over 15 minutes old. An available update badges the Settings
  rail icon and Updates in both the gear menu and the full Settings page. The gear
  menu’s Updates submenu places Herm first and Hermes Agent second in a compact
  popover. Both use the same update controls and show installed and available
  versions, progress, and failures. Under Herm, only **Current build** gets an
  inset background. It groups the running version, the shared Dev or Nightly
  pill with its short commit when known, and the update status. The build
  details wrap as needed. The popover puts the Hermes Agent status and release
  notes on one row. Installed and latest versions are in aligned columns below,
  with build dates or differing release tags on a quieter line.
  Herm uses the same warning dot and semibold status as Hermes Agent for an
  available update. Nightly updates show installed → available short commits.
  A stable release offered to Nightly explicitly names Stable.
  The other channel uses a single line of regular metadata text below Current
  build, with no background or outline. Dev and Stable offer Nightly from main,
  and Nightly offers Stable. The channel name, version and short commit when
  available share the line with a bare download icon. The tooltip and VoiceOver
  label include the disk image's update date and whether the nightly shares a
  known Dev base commit. A different commit alone implies no ordering.
  The download icon saves a verified archive in Downloads and changes to Show in Finder.
  It does not stage or install a channel switch. Hermes Agent keeps its explicit confirmation.
  Compatibility and the changelog stay in the full Settings page.
  Supported builds offer Download, then Install and
  restart; a requested restart waits for the current turn. Builds that cannot
  install in-app explain why. A secondary Release page button remains visible in every
  state. Downloading shows an animated byte-based progress meter and percentage;
  unknown lengths, verification and staging use the shared shimmer. Reduce Motion
  uses the shared components’ static treatment, and the meter has a fixed layout slot.
  Checkpoint limits live beside the checkpoint switch in Privacy & safety.
  Preference rows keep the 52pt minimum with a small switch trailing.
- **Voice settings.** Preference rows add 6pt above and below so wrapped descriptions
  have space around dividers.
- **Voice acknowledgment.** On by default. The existing row explains that
  Apple Intelligence can vary the wording and the receipt follows the reply’s
  voice. The row’s Play sample action demonstrates your local voice.
- **Voice output.** Voice uses the shared preference rows for the conversation engine,
  local voice picker, Preview, and speaking speed. The preview plays the selected voice
  at the saved speed and can be stopped in place. Kokoro setup appears when it is selected
  and needs installation. Its status stays in that row while Apple Speech remains available.
  When Hermes Agent speaks chat replies, the Apple picker still applies to local answers
  and notices.
  Natural automatically picks an installed Apple voice for the Mac’s language without
  replacing the user’s manual Apple Speech selection. It shares the same preview and speed.
  Both menus suggest Kokoro as a conversational English alternative when the Mac supports it.
  The rail gear menu’s Voice submenu puts output controls first, then recognizer and speech
  language, Smart turn detection, and the wake, acknowledgment, announcement, and activity
  toggles. It shares the same preferences and model setup progress as full Settings. On Apple
  silicon, selecting Kokoro before setup shows the install or prerequisite action in place.
  The quick menu scrolls when necessary and caps at 440pt. A trailing gutter keeps the
  scrollbar clear of the controls. Voice access to the front app,
  shortcut configuration, and contacts stay in full Settings.
- **Gateway service.** Gateway shows the default-profile messaging gateway's
  running, stopped, or unavailable status with a dot and text. Refresh every
  15 seconds while visible and on demand. Keep progress and failures in fixed
  slots. Confirm Restart gateway because messaging and scheduled work may be
  interrupted; run the local, allow-listed Hermes CLI command outside the chat
  transport, then read status again. Restart requires a verified launchd service
  because unmanaged CLI restarts may run in the foreground. Unknown CLI output
  and failed reads show unavailable, never an inferred running state.
- **Gateway connection.** Gateway configures Herm's machine-level backend:
  Local, Remote URL, SSH, or Hermes Cloud. Use the existing preference controls
  and keep test progress and errors in a fixed slot beneath the actions. Remote
  URLs preserve proxy path prefixes and require HTTPS outside loopback. Tokens and native OAuth credentials use
  Keychain; browser sessions use Herm's dedicated WebKit store. Native OAuth
  uses PKCE and a loopback callback when advertised, with the gateway's browser
  sign-in for password providers and older runtimes. Cloud uses portal sign-in,
  organization selection, agent discovery, and a separate per-agent session.
  SSH uses the local Hermes Agent Webapp's relay for registered Linux and macOS
  gateways. The Agent manages the SSH tunnel and remote credential. Herm uses
  an in-memory Webapp session and a one-use relay socket ticket. Test checks
  HTTP and WebSocket access through that relay. On quit, Herm closes its
  connections and stops its own Local backend; the Agent controls its tunnel.
  Local mode reuses the verified profile gateway and asks Hermes Agent to start
  it when discovery confirms absence and the CLI supports startup. During
  startup, automatic retries use the existing connection status and error slot.
  Save applies after restart; Save and restart Herm requires confirmation
  because draft text and the current session view are cleared. Startup remote
  environment overrides are read-only. The launch mode is the single gate
  (`GatewayConnectionStore.isLocalBackend`): outside Local, runtime info
  comes from backend REST, and features that read this Mac's Hermes home or
  loopback (agent updates, messaging gateway status, Hermes-home quota
  credentials, Kanban attribution, delivery questions, agent-browser handoff)
  show an honest remote-host message or stay off. Repository tools continue
  to target this Mac. In SSH mode terminals open a login shell on the host,
  and Browser tab `localhost` loads forward the same port with `ssh -L`
  (`SSHPortForwards`); a port already used on this Mac fails in the tab's
  error slot rather than showing the wrong server.
- **Skins gallery.** Compact tiles show a miniature material/type/selection
  specimen with a **Built-in** or **Imported** origin pill in its top-right corner
  (drawn in that skin's own surface and ink, so it reads on any specimen), the Herm
  skin name, a short material signature, and one line for
  the mode plus "Active in Hermes" when it applies. Specimens use the target
  palette and geometry independently of the active skin; they contain no
  invented activity or metrics. A miniature primary action sits beside the type
  sample. The switch sits at the foot of the rail and the number sample yields
  first on narrow tiles. Each specimen also shows four sample Herm
  Faces (idle, tool, needs approval, done) drawn in that skin, so tone,
  outline and badge colors are previewed before switching. The selected tile gets an accent stroke and
  checkmark in a fixed slot; the description is a tooltip. Selecting a
  tile changes Herm presentation only and never invokes Hermes skin commands.
  **Import from clipboard** reads T3Code version 1 theme JSON on demand. The sidebar
  gear’s **Skins** submenu keeps this action above its scrolling gallery. Imported
  skins use Clean’s geometry and Herm’s shared status colors, with supported
  hex and OKLCH palette roles mapped to Herm’s surfaces, text, and actions.
  A quoted, embedded SVG image in a conversation background renders behind the visible transcript
  with its original animation and reduced opacity. Reduce Motion uses the palette alone.
  The wallpaper receives no pointer or keyboard interaction. Older imports gain artwork on reimport.
  Two-appearance imports follow macOS. Imports appear at the start of the
  settings gallery and persist on this Mac. The import applies the palette
  immediately. Reimporting the same theme ID updates that palette. Removing
  the selected import returns to Glass. In each gallery, right-clicking an imported card
  opens a menu with **Remove skin** for that card, including when another skin is active.
  An import error appears in a dialog.
  Unmapped skins and installed companions are quiet lists below the grid.
- **Color and copy.** The Quota rule applies: healthy and ready states stay
  neutral, and warning or destructive hues mark only states that need action.
  Row labels and buttons use sentence case, not monospaced capitals. At most
  one accent-tinted `.dockPrimary` button per card, used for the committing action
  (for example Update Hermes).
- **Badges** are reserved for actionable state: the update indicator on Updates,
  the setup-needed count on Integrations, and the open-attention count on
  Session. Loading, unavailable, and empty states stay inside their category.
  Disruptive session actions keep their existing confirmations.

### Quota workspace

**Usage and provider comparisons.** Activity → Spend answers “When did consumption rise, and which provider accounted for more of the period’s usage?” In Cost & tokens, select a daily bar or drag across reported dates. From and Through offer the same selection by keyboard or VoiceOver; All days restores the report. The end markers, conversation totals and cumulative USD points follow the selected session-start days. For example, selecting June 8–10 with no June 9 record counts two days, not three. Baseline dots distinguish reported zeros from gaps. Providers compares two billing identities across the whole report, including background work. Each bar uses the provider total for its own row; no daily provider breakdown is inferred. In Quota, Compare providers shows two accounts’ latest windows, limits and resets under their gateway identities. A credit balance stays in its reported units, never on a percentage scale. Accounts returns to management. Both comparisons require two records, stack at narrow widths and use existing refresh and unavailable states. Selection never requests data or changes a provider.

Quota’s All filter uses one toolbar, overview and account list. Each account
uses the same gateway pill as Chats. Manage selects the gateway that owns that account and opens its
quota controls. Only individual gateways report a count of available providers.
Quota, Spend, and workspace Search retain independent gateway filters and default
to All gateways. Bots and Kanban also offer All gateways. Each gateway updates
its own Spend report. If a connection is replaced, keep its gateway selected
and reload its reports with the new connection. Workspace Search waits 150 ms
after typing before requesting sessions from each visible gateway. Hiding a
report cancels its pending search. Clearing the field removes results immediately.
Remote gateway quota uses
only that gateway's provider reports and never reads this Mac's provider accounts.
Scheduled local checks retry absent providers at increasing intervals up to five
minutes. Refresh and post-turn checks bypass that delay. Keep a failed reading
marked stale until the provider reports fresh data.

Quota uses the available canvas width with the standard page gutters. The
toolbar leads with the connected/attention/available sentence over one freshness line
(last update, the auto-refresh cadence when on, warning hue when stale; the same
slot shows peak-hour sync progress or failure). Trailing actions are Refresh and
the Quota options menu (icon buttons at their drawn size, 6pt apart, no 44pt hit
frame), then the secondary Sync peak hours (pending "Syncing…" in place) and the
primary Add account. The options menu starts with Show in sidebar. A Quota in chat section groups
the Show quota beside the composer and Quota drop banner toggles. All three visibility
options are on by default and honor saved choices. Dividers
separate these groups from one another and from the Auto-refresh section listing Off/1/5/15 minutes as checkable
choices. The visible page owns one timer at the selected interval. Off and a hidden
host stop it. Opening the page, Refresh, post-turn checks and notch checks stay
independent. In narrow windows the actions wrap below the status.

- **Account rotation.** Quota options opens the same per-provider rotation
  controls as Account pooling in Settings → Providers. Show the pools reported
  by Hermes, independent of quota availability. The strategy picker’s tooltip
  and VoiceOver hint explain the four choices. Confirm the affected provider
  before saving. Keep the current choice visible until Hermes acknowledges
  the change. Hermes uses the new strategy the next time it loads that pool.

- **Remote backend.** Display Hermes-reported backend quota and supported
  OpenRouter credit balance without substituting this Mac's backend credentials.
  Claude Code and Antigravity remain local. Backend device sign-in requires an
  advertised device-code flow; otherwise provide backend-host recovery. API keys
  save to the backend. Activity → Spend is recorded usage, not remaining quota.
- **Disconnect.** Local providers offer Disconnect in Settings → Providers. A remote Quota
  card can also offer it when its reading identifies the selected profile and provider.
  The confirmation stays bound to its original profile and gateway. If either changes,
  reopen the action. Remote Disconnect uses a verified session for that profile and
  does not open a conversation. Herm's Mac-wide quota key has a separate removal action. Readings
  backed by legacy external credentials are quota-only and offer no Hermes removal action.
- **Overview.** One `dockCard` row with three measured figures: Most headroom
  (the provider whose tightest window has the most left), Needs attention
  (count and names), and Next recovery (soonest reset of a low or exhausted
  window, else Next reset). Figures use `DockTypography.metric`. A figure with
  no reported data shows an em dash and says why. The figures sit side by side
  from 700pt of content width and stack below it.
- **All gateways accounts.** Use one shared card with inset dividers between
  accounts. Align provider names and gateway pills on the left, quota windows
  in the middle and Manage on the right. Stack multiple windows within their
  account. At 1000pt of content width, move forecasts and budget details beside
  the meters. Below 720pt, put readings below the account and Manage button.
  Accounts without readings show a short explanation in place of the meter.
- **Provider cards.** Scoped views keep the reorderable list. One signage card per connected provider: drag handle,
  provider mark, name, a metadata line (reported name when renamed, model,
  plan detail), a health pill only for Low, Critical, or Exhausted, and an
  actions menu (Rename, Restore reported name, Move up/down, website, and
  Remove from Hermes for pooled accounts). Borders stay neutral; the pill
  (colored dot on `surface4`) carries health. Windows
  sit in an adaptive grid that only reserves columns for reported windows:
  label and `Resets in` countdown, remaining percent
  in the metric role, a 6pt meter with the daily-budget marker, and up to two
  insight lines (exhausted-until, run-out forecast, today's budget, or pace
  against even use). The daily line shows the amount over today's budget in
  warning ink when the remaining balance falls below the marker, including
  overages below 1%. Countdowns re-render each minute.
- **Color discipline.** Healthy is neutral: figures in `primaryText`, meters
  in `secondaryText`, the budget marker and forecasts in neutral text. Warning
  and destructive hues flag low or exhausted quota and the daily-budget
  warning, so the page is calm until something needs attention. The refresh
  control is a 28pt `DockIconButton`.
- **Rename.** Double-click the name or choose Rename. The field edits inline;
  Return or losing focus saves, Escape cancels, and an empty name restores the
  reported one. Nicknames persist per reported provider id and also appear in
  the notch Quota tab.
- **Order.** In Custom order, drag a card by its handle to reorder live; Move
  up/down is the accessible equivalent. The order persists per reported
  provider id, so individual accounts can be arranged, and it is shared with
  the notch Quota tab. Health order shows worst health first and keeps the
  custom order within each tier; drag is hidden in that mode.
- **Hermes pooled accounts.** Codex via Hermes shows one card per entry in
  Hermes' `openai-codex` credential pool, numbered as `hermes auth list`
  numbers them and keyed by pool entry id, so nicknames and order survive
  another account being removed. The singleton Hermes login appears only when
  Hermes has no pool yet. The metadata line leads with `Hermes pool · <label>`.
  An account whose usage read fails still gets a card, with the failure as its
  detail, so it can be removed.
- **Remove from Hermes.** Only pooled accounts offer this destructive action.
  A confirmation names the account and pool position and states that Hermes
  stops using it everywhere. It runs `hermes auth remove <provider> <id>`
  through Hermes, so Hermes also does its own cleanup. While it runs, a
  spinner replaces the actions menu; a failure replaces the metadata line in
  the warning hue. Herm forgets that card's nickname and position only
  after Hermes succeeds.
- **Disconnect.** Provider-level cards use the same confirmed Hermes disconnect
  action as Settings → Providers for the selected profile. Quota drops the
  provider's cached readings after Hermes confirms removal. Local API-key
  readers also support read-only credentials from Herm’s launch environment and
  provider account files. Show these as Quota only. Moonshot balance reads use
  international platform credentials. Claude Code and Antigravity keep their own sign-in flows.
- Disconnected providers appear afterward under Available to connect with
  Connect and website actions.
- **Sidebar quota.** Show in sidebar (Quota options, on by default) adds one
  38pt provider slot pinned above Connection in the rail footer, after a
  hairline, in the shared custom order. Long lists scroll within the footer so
  Connection and Settings remain visible. Hairline 2pt rings: the outer is the
  first percentage window (5-hour), the inner the second (weekly), around the
  bare provider mark; tracks use a faint `dockBorder`, arcs the health colors.
  Providers with a credit balance and no percentage show their bare mark. A
  short radial tick mirrors the Quota page's daily budget marker when visible.
  The Hermes-active pool account has a 7pt accent dot at 45°, with a canvas
  colored outline to match the card's Active pill; there is no fill or glow
  behind the mark. Hovering opens a popover with that provider's card windows
  (shared `QuotaWindowCell` in its compact type: 13pt figure, 11pt labels).
  The provider mark has no press action. Dragging a mark reorders it like the
  pinned destinations (lifted 1.045×, neighbours spring aside, no popover
  while lifted), and the context menu and VoiceOver actions offer Move up /
  Move down. Both write the shared Quota order, so the page cards follow;
  providers outside the rail keep their slots.
- **Multi-day sessions.** A window labeled Session or Rolling that resets more
  than a day out (Codex's account-wide allowance) is a weekly (≤7d) or monthly
  (≤30d) cycle: it gets the budget marker, pace forecast, and daily allowance
  on the page, a tick on its ring, and its real label in the ring's VoiceOver
  announcement instead of "5-hour".
- **Meter motion.** Quota meters (page cards, rail popover) grow from empty on
  first appearance over 0.6s and ease to each new reading over 0.45s; rail arcs
  sweep clockwise from 12 o'clock over 0.7s, then ease 0.45s per reading or
  health-color change. Animations run only when the value actually changes
  (unchanged polls redraw nothing), and Reduce Motion or a non-animating skin
  shows final values in place.

Healthy, warning, critical, and unknown states use `dockSuccess`,
`dockWarning`, `dockDestructive`, and `dockMetadataText`. Missing numeric data
is never rendered as a fabricated meter or percentage.

### Automation

**Run history.** Which run failed, and what did Hermes record? Run history plots all loaded executions for the selected owner and schedule in order, oldest first, not by elapsed time. Checks sit above the line, failures below it, and running or unconfirmed outcomes on it. Select a mark or row, or choose Latest failure and then Next failure to cycle through older failures. For example, select a failed upload to read its error, check the reported status and compare its output with the preceding run without leaving the timeline. The inspector shares Started, Reported status and Run error with the workflow’s Last run view. These are recorded facts, not inferred workflow steps. Missing reports and vanished runs stay unavailable. At narrow widths scroll the timeline horizontally above the output. Keyboard and VoiceOver users can activate the same buttons. Close returns to the highlighted history entry. Inspection never starts a run.

Group Copy run output and Close as icon controls in the output header.

Workflow studio in custom creation connects the schedule to one prompt and the
owner’s delivery targets. Added instructions join that prompt in order. Conditions,
parallel branches and approvals remain selectable draft text and block scheduling:
the cron contract cannot enforce them. Blueprint creation uses its own fields.

Confirmed runs use the existing status slot for Starting, Running, and unavailable or uncertain feedback. Refresh inventory and history while the selected automation is visible without treating a pending request as a confirmed execution.

Selecting a row opens a closable, resizable panel to the right of the schedule list. Everyone includes the main
agent and visible bot profiles on this gateway. Owner and state filters intersect with search
by owner, name or job ID. Rows identify ownership even when job IDs collide. Recent strips
show up to twenty loaded runs, oldest first; height and text supplement status color. The
outcome bar and keyboard-operable run timeline share the same sample. At compact widths
open the selected schedule in place with a back action. Failed profile reads do not hide
other schedules. Creation starts with the selected owner and reveals the created schedule.

The selected schedule header carries the owner, Active, Overdue, or Paused, cadence and
the name, and one compact action row for Edit, Run now, and More. View workflow opens a zoomable plan with selectable nodes and a right-hand step inspector.
Apple Intelligence may extract ordered phrases and one explicit branch from the request on device.
Label suggestions and show the original. When suggestions are unavailable or fail validation,
show ordered instructions locally with the caption “From schedule instructions”. Keep unclear
branches together and reserve configuration alone for schedules without an agent request. Last run uses
recorded data only, never inferred execution. Run output replaces history until closed. Operation
feedback occupies a fixed single-line slot with the full error in its tooltip.
A shared inset summary groups Next run, Last run, and success among confirmed
outcomes. Summary values use 12pt medium text, with sentence-case metadata labels.
Violet `DockCategoryTone.automation` identifies scheduling context; green, amber, and red
retain their success, warning, and failure meanings. Unconfirmed outcomes stay
neutral and are excluded from success percentages. These colors resolve through
the existing palette across every skin.

A details disclosure and run history sit below the summary. History has a loaded-run count,
labelled outcomes, and rows that open the run inspector; a finished run
without a reported outcome stays neutral. Details includes the request, cadence,
configuration, identifiers, and reported errors. At narrow widths the run
inspector replaces the workspace and offers a back action. Loading, empty,
unavailable, and stale states remain within their content regions. Inventory
errors and overdue counts use the existing page subtitle so updates do not move
the content.

The schedule title leads the detail pane, with cadence and actions on separate rows.
Run output precedes a collapsed technical-details disclosure. The inspector uses a
12pt semibold title, a quiet timestamp, and compact Copy/Close actions. Script
previews use selectable 12pt regular text so log separators cannot become oversized
Markdown headings; full agent reports retain the shared Markdown renderer at a
12pt body size. History freshness stays in its header slot. List and history titles
use 12pt medium; selection is conveyed by the surface and leading marker.

Creation and editing use matching sheets with schedule explanations, delivery, working directory, and
model/provider overrides. Editing loads the complete Hermes job before saving.
Run now, Pause, Resume, and Remove preserve their confirmation and capability
gates. Pause and Resume use the authoritative profile-scoped mutation path.
Per-job history uses Hermes-returned session identities and script-output
previews; reports stay attached to their owning job and profile.

### Session inspector

Keep pinned tabs out of bulk close actions. Recheck the session and eligible tabs
when the action runs. Show the browser destination or search provider before
opening an address or submitting an explicit `?` search.

Search the + picker with open tabs first; Return prefers an exact open title.
Escape cancels without selecting. Control-Command-T opens inspector recents;
arrows preview, Return commits. Hover and focus show a bounded turn pattern,
change counts or a GitHub reference, never captured page pixels or message text.
Control-Command-[ and ] move between visible workspace regions. Terminal input,
marked text and dialogs take precedence. Shortcut search accepts task synonyms.

Message and trace headers use the toolbar copy icon. Copying a truncated trace includes the full field.

File tabs choose a viewer through `FilePreviewKind`. Show complete HTML in an
isolated offline frame using the document’s styles. Keep Preview and Source in
a fixed row above it. Annotation targets the source. Show truncated HTML as
labeled source only. Keep Markdown plans and image zoom in their existing
viewers. Local PDFs, office documents and media use Quick Look. Gateway tabs
render only the returned bytes and report unavailable formats in place.

For chats on a remote or secondary gateway, the inspector takes its session and profile
from the focused conversation, including when a split column has focus. Local and
remote chats share the inspector, its visibility preference, tab strip, content
insets, and resizable divider. The tab strip and New Tab menu list only the
gateway’s supported tools. Gateway inspectors with no saved tab choices start
in the shared Open a new tab grid. Previously chosen tabs stay scoped to the
chat. The old automatic all-open layout is treated as an unset preference.
A chat dragged from any enabled gateway uses the same Add as tab and New column
targets and retains the gateway and profile of its sidebar row. Split columns keep their composers on the bottom edge when focus moves. Dropping it on the inspector adds a chat tab to the active column
instead of replacing a tool tab. The focused chat determines which gateway
and session the inspector uses. A gateway that cannot be resolved does not
borrow the host workspace's data or tools.

Maximize workspace, beside the inspector's collapse toggle (in the tab strip or
the chat toolbar), hides only the chat column, so the whole inspector panel takes
its space, whatever it shows. The chat list stays as it was. Dragging the divider past the chat's
minimum width fades the chat out; releasing below 60% of that minimum maximizes,
anything else springs back. With the chat list hidden, the tab strip insets past
the window controls and carries the sidebar toggle and history.
The chat stays mounted and floats at the bottom right as a pill that expands into
a compact transcript and composer for the focused conversation. Restore chat, in
the tab strip and the floating chat header, returns to the previous layout. Split
columns keep the side-by-side layout.

In Timeline, use the shared search field with inline clearing, match count and
keyboard focus. Keep the search and view controls available as the pane narrows.
Reserve one aligned slot per step in the waterfall. Missing timing and offscreen
controls belong to their own rows even when adjacent bars are visible.
File previews put plan progress below the filename. At compact widths shorten
Open in to its icon and keep Remove from rail in the file menu when space is tight.
Keep the same file and plan selection across these layout changes.

Remote Files uses the same Explorer tree with directory data from the session’s
gateway. Files appears after the gateway confirms access to the session folder. An SSH file preview reads the session gateway even when a file exists at the same path on the Mac. Finder actions and Mac repository probes require a local workspace. Local and SSH use their native terminal. HTTPS adds Terminal only after
the gateway issues a host-terminal ticket. The shell opens only when selected
and accepts input after the gateway confirms the working directory. Switching
tabs or hiding the inspector leaves the shell running. Each terminal tab owns
its own shell, and closing the tab ends that shell. Timeline and Artifacts use session data and stay available independently. Timeline follows the inspector's
visibility for every gateway and does not depend on local server discovery. If a selected
tab becomes unavailable, show Timeline without bringing in data from another
gateway.
The Subagents journal keeps the selected worker's last prepared ledger visible
while activity refreshes. Resizing reuses that ledger without rebuilding history.

Chat and inspector tabs use the same quiet hover fill and selection shape.
Close stays in its own slot and highlights independently.
Inspector tabs share a fixed-height 32pt row with separate selection and 28×32pt
close targets. Use the full available strip width. Collapse only as many background
tabs to icons as needed for the open tabs to fit, starting farthest from the active
tab; keep the active name visible when it fits. A narrow pane alone does not force
collapse. Hovering a collapsed icon shows its full title through the shared tooltip;
it never inserts a label or close button into the strip. Labeled tabs keep their
separate close target; compact tabs retain Close in the context menu. Native tracking
areas provide hover feedback without changing the tab footprint.
The drag preview captures the complete rendered tab, including its background and close action.
Deleting a saved conversation also closes its profile-scoped local terminals.
Only the selected browser or terminal tab lays out its native view. Switching
tabs retains the live page or shell in its workspace, including terminal scrollback.
In the floating panel, the inspector tab row shares the adjacent chat header's canvas;
the window presentation retains the shared title-row chrome.

Tab name/icon pointer input is owned by a native drag surface that refuses window
dragging and starts a tab move after a short drag threshold. A click still selects;
a drag does not trigger selection or Close. Drop targets explicitly negotiate Move.
Entering an already visible close button does not move its target. Tab hover only shows a non-interactive tooltip, never an action popover. The + menu and panel toggle stay outside the scrolling strip.
The active tab is revealed on selection, workspace change, reorder, and resize;
if even the icons cannot all fit, horizontal scrolling remains available. The
content below the title row does not move.

**Canvas** is an on-demand native tab for a local chat. Its empty canvas and
manual editing are available independently of plugin and terminal settings.
A new local chat opens the same editable canvas before its first message.
Keep unsent artwork in memory with the profile and project draft. When Hermes
creates the chat, keep the active Canvas tab open and save the artwork and
undo history under its stored session ID. A runtime alias change must not
switch documents.
Agent edits use Herm’s built-in command through the local terminal tool.
Let the agent interpret visual drafting requests and follow-ups in context.
Reveal Canvas when its open command succeeds in the foreground local chat.
Keep the picker and first successful live edit as additional ways to reveal
the canvas. Replay and background chats
must not steal focus. The inspector and its expanded page share selection, camera
and text draft. Use the window's expanded page stack, with a sheet in narrow layouts.
Keep controls in the toolbar and put the selected layer's actions below the canvas.
The grid and canvas span the full inspector width. Keep the toolbar, layer
controls and messages inset. Drag the dotted background to pan. Dots follow the artwork through pan and zoom.
Show an open hand over that background and a closed hand while panning.
Reveal agent saves board by board, fading in shapes and revealing new text
from left to right. A pointer labeled Herm follows the revealed layers, skips
rapid stops in dense batches and fades after the last layer. Keep the pointer
at a constant screen size, hide it during direct interaction and omit it from
exports and Reduce Motion presentations. Keep manual edits immediate. Clicking the canvas skips
to the latest committed revision. Respect Reduce Motion. Exports and copies
always use the complete artwork without the grid.
Stop drawing the reveal while the canvas is hidden. On return, show the current
point in the original animation or the finished artwork if the reveal ended.
Direct manipulation dismisses the reveal for that revision.

Fit Artboards starts on, with a visible indicator, and follows the full
composition until the user pans or zooms. Click Fit or press ⌘0 to resume. Artwork colors and
type sizes come from the artwork. Chrome and selection use Herm roles.

Show Desktop, Phone, Square and Letter in the empty canvas, with proportional
thumbnails and dimensions. Wrap to two columns or offer a menu in short panes.
Offer the same presets in Add. Hand mode pans over artwork without clearing
selection. Escape exits the hand and pin tools. Wider canvases expose quick
insert buttons for text, rectangles and ellipses when the target is clear.
Extend the dotted workspace beneath floating control groups. Put creation and
history at top left, feedback, review and workspace actions at top right.
Activate the hand tool each time Canvas becomes visible so dragging over artwork pans.
Keep the chosen tool during artwork refreshes.
Keep tools and Layers at bottom left and zoom out, a live percentage menu,
zoom in and Fit at bottom right. Show the artboard pager between them when
it fits. Keep previous and next in Layers at every width. Float selection
actions just above the tools. Fit reserves room for titles and selection actions.
The percentage menu offers presets, selection focus, a temporary view bookmark
and Follow Herm’s edits. Follow frames the most recently changed board on each
agent save. Manual pan and zoom release it. Pin feedback stages board-relative
coordinates and the revision in the owning chat. The latest agent change menu
offers layer focus and a draft summary. Neither action sends a message.

Keep Add, Undo, Redo and Fit visible at inspector width. Place export, refresh
and layer deletion in the overflow menu. Add targets the selected board or the
only board. Show only applicable fields in the properties popover. Preview
properties on the canvas until Apply or Cancel. A newer revision invalidates
the preview and disables Apply. Canvas undo and redo (⌘Z and ⇧⌘Z) apply only
to recent manual edits since the last agent change.

Drop plain text onto a board to add a layer. In selection mode, drag a layer or board to move it.
Double-click text or press Return to edit. Preserve unsaved text across revisions
and require review before saving against newer content. Ask Herm appends the
selection as a removable context chip to the originating draft. The paperclip includes the rendered artboard.
Use **Copy** to put a board image on the clipboard or drag the icon into another app.
**Export artboards as PDF** saves one page per board in creation order, preserving its dimensions.
Neither action sends. A stale or disconnected canvas cannot accept changes.

Compatible Hermes Desktop plugin panes appear by plugin name in the local
inspector’s + menu and empty tab picker. Both pickers and the resulting tab use
the plugin’s declared Desktop icon, or the puzzle piece if Herm can’t render it.
Opening one adds a closeable plugin tab
to that chat and renders the plugin without a second page header. The host loads
the first visible pane, passes the focused chat context, and offers Reload in
place if it cannot render. Remote and secondary gateway inspectors do not offer
local plugin panes. Plugins are only loaded while their tab is visible.

Built-in tabs, extra browsers/terminals, previews, and plugin panes share one draggable order.
Dropping onto a tab moves to its position without changing selection or restarting
content. The tab context menu offers Move tab left/right as a non-drag alternative.
Order is presentation state scoped to the backend/profile/session workspace for the
current app run. New tabs append, and closed tabs disappear without leaving gaps.
Only tabs belonging to the active workspace enter the inspector layout. A
session switch does not close a live terminal or clear its scrollback.
Local HTML previews open in a separate Browser tab in the originating chat,
even when external browsing is preferred for web links. Reopening the same
file refreshes that tab. Give WebKit read access only to the requested HTML
file and keep its website data separate from the shared browser.
An agent-requested web preview selects its matching Browser tab in the owning
chat and expands the existing inspector. If narrow Explorer hides it, switch
that chat to Chat mode first. A covered or minimized window still takes the tab.
When the chat is in the background or no window can present it, open the page in
that chat's workspace and select it for the next time its inspector appears. Show
the unavailability in the owning chat only if the page cannot open at all; do not
redirect an in-app preview.


Bot and activity previews share the message reading tab strip and its workspace
scope. Known mention pills have an underlined name; clicking
opens the bot's available roster data. Unknown mentions stay plain text. Bot
dispatch pills open their full task, state, timestamps and reported reply. Activity
keeps its existing disclosures, with tool details available by clicking existing
rows. No separate preview links or menu actions are added to the transcript. The open-preview icon
appears only in the whole message bubble’s More menu, never
on inline bot pills or activity text. Preview tabs deduplicate by data kind and exact source identity.

Detail pages use an identity/avatar header, compact metadata, and shared quiet
surfaces for execution facts and full selectable Markdown payloads, with Copy at
the trailing inset. Tool payload formatting reuses Timeline's safe code/diff
formatting. No inferred capabilities or fabricated outcomes appear. Current loaded
projections refresh previews; unavailable projections retain explicitly labelled
captured data. Tabs remain temporary and scoped by backend, profile and session.
Windows showing the same workspace share preview selection. Preview changes leave
other workspaces' tab states alone.


Message bubbles offer **Open message in new tab** for completed messages. It reveals
and selects a closable reading tab in the third panel without navigating the chat.
Each message opens once per backend/profile/session workspace; opening it again
selects the existing tab. Tabs contain a disposable reading copy with the user or configured bot name when available,
time, selectable text, shared Markdown rendering, images, attachments, and Copy.
They remain available when switching tabs or conversations during the current app
run and are released when closed. They are independent of backend message pins
and are not restored after quitting. Streaming messages finish before opening.


Video attachments in chat and message reading tabs reserve a bounded 16:9 preview
above the existing file row. Native AVKit controls provide playback, seeking,
volume, and fullscreen without autoplay. Video content fits without cropping.
Unmounting releases playback; ordinary transcript updates preserve the playhead.
Playback failures stay inside the same preview footprint with an unavailable
message and the existing **Open** and **Download** actions remain below it.

Chat attachment **Open diff** opens a dedicated, closable Diff tab in the session
inspector with read-only staged and working-tree changes from the attachment's own
worktree. Source Control keeps its inline file previews. Both reuse `SharedDiffView`;
long lines wrap by default in unified and split layouts without horizontal scrolling.
Keep **Open** (a preview tab with an Annotate toggle, or another app)
available for the file itself.
Annotation is one shared component (`TextAnnotator`) for every tab that shows
text: file previews and message tabs. **Annotate** is a `DockTabButton` toggle (28pt,
`highlighter` glyph that fills while on, the tab selection background while on) of fixed
width. Message tabs keep it in the header inside a `.dockTabTrack()`. File previews take
the header down to the filename and **Open in**. The document floats its tools top right,
10pt in, matching the map's: an Annotate `DockIconButton` (`highlighter`, prominent while
on) and `arrowsOut`, which opens the same annotator in a `DockExpandedPage` sheet (notes
stay in sync). When the file maps, the Document (`fileText`) and Map (`treeStructure`)
tabs float over the bottom edge, centered 12pt up in one `.dockCard(padding: 3)`; the
document scrolls clear of them through a 56pt bottom content inset and the inline map
adds 48pt of bottom room.
Message **Copy** uses a compact labeled secondary action.
Selection guidance lives in the review footer and accessibility hint; tooltips stay short.
Review and note-editor actions use shared compact button sizing. The review footer grows with its controls
so they remain fully visible at larger interface scales. Turning Annotate off keeps saved notes.
The file document reserves 44pt above its text for those top-right tools, and text
scrolling under them is covered by a 76pt canvas band: solid behind the tool row (the
top 62%), then fading to clear, so the icons never sit on text.
The review footer's notes popover groups **Not sent** and **Sent** under `DockSectionLabel`
counts. Each row leads with its quote as a two-line citation (metadata ink, a 1pt
`dockBorderStrong` rule on the left), then the note in body type; draft rows carry their
document number as plain accent tabular digits, never a pill. Delete appears on row hover
or while editing. **Add general note** is a compact `.dockSecondary` action under a divider.
Message tabs show rich content until
Annotate is on, then the plain message text; images and attachment cards return
when Annotate is off. Structured tabs (bot, task, tool, activity) do not annotate. Opening a diff does not rebind the session's project; closing the tab clears its transient attachment selection.

Markdown file tabs whose plan has at least two nodes add the **Document | Plan**
tabs to those floating controls. The map is derived from
the file on every reload and never stored. It reads as a node-graph pipeline on the plain
canvas color that pans both ways, so nodes keep their natural size in a narrow
pane; a top-right `arrowsOut` icon opens the same map in a `DockExpandedPage` sheet
(its actions close the sheet first). Beside it, a `listBullets`/`treeStructure` icon
switches between **Tree** (default) and **List** (a local preference shared by both views;
each state's tooltip says what the other layout is for).
As a tree, the root (the 240pt title node with more than one phase, else the single phase's
own node) sits at the left and every node's children stack to its right, the parent centered
on them, joined by right-angle wires: out of the parent's right edge at its header's middle,
along a bus 28pt beside it, then a rounded elbow into each child's header. The fold port sits
just outside the card's right edge on that wire. Tree cards are 280pt and widen to 440pt
while selected, for their notes and actions. Hovering a step lights its dependency wires; that
hover redraws only the wires layer, never the cards, so scrolling across many cards stays
smooth. The rest of this paragraph describes the list, which stacks phases top to bottom
(chained with arrows looping down their left side). With more than one phase, a 240pt root
node (the document title, an overall completion ring, phase and step counts) leads.
Each repeated heading is
a 440pt column: a phase node on top (`.dockCard`: completion ring over steps with a stated status, `Phase N`, title,
step count plus any active or blocked counts in their tone colors) whose bottom-left
port folds its steps: an 18pt open circle in the canvas color with a `dockBorderStrong`
rule, hung fully below the card's bottom edge at the trunk (so it never covers the index or
text), showing `minus`/`plus`; a folded node leaves an 18pt gap for it. One quiet accent
tree drops a trunk from each port and branches with rounded elbows toward each
child's left edge; a stated done, working or blocked status recolors
its own branch, and the selected node's branch is solid accent. Each branch ends in a
filled input dot seated on the child's left edge, haloed in the canvas color. Steps are checklist
items, numbered items and sub-headings; nested checklist and numbered items and
deeper sub-headings become further levels indented 36pt under their step with their
own port, trunk and branches, and a folded node shows a `treeStructure` count.
A step's card opens with a label strip: status icon, monospaced `STEP 03` (just `03` for
a single-phase outline, whose top level is its sections), then right-aligned quiet
metadata (non-to-do status label, readiness, ID pill, subtask count) and a caret, over a
full-width title, so narrow tree cards fit. Nested items stay one compact row: status
icon, title, metadata, caret. Every metadata mark has a tooltip that says what it means
and what to do about it. Stated
`depends on`/`blocked by`/`requires`/`after` references between nodes, across phases
too, are dashed accent wires (`requires` and `after` count only when they name a node; an
unmatched `depends on` or `blocked by` shows as not found) with arrowheads (forward out of the right edge,
backward out of the left, same-column wires looping out to the right), solid when
they touch the selected node; a dependent node that is not done shows **Ready**
(`lightning`, complete tone) once every source is done, otherwise `lockSimple` and
the number it waits on. Titles are always the document's words, never generated: a bold lead
(`**Name:** rest`, punctuation inside or after the emphasis) is the title and the rest a
one-line metadata summary; a hard-wrapped item joins its continuation lines; a title over
72 characters breaks at its first clause (` — `, `: `, `. `, `; `) into title and summary.
Selecting a row shows both in full. Purpose traces the document title, phase and parent
steps. Parent links reveal the selected step. Project roadmap in Plan actions shares
selection across dependencies, proposed dates, status columns and phase milestones.
Reject missing, duplicate, self and cyclic dependencies before adding a proposal.
Copy proposals explicitly; neither dates nor links edit the document. Reload clears them.
Rings and hollow status circles appear only where the
document states status, so a design spec reads as structure, not as unstarted work. A
checklist plan maps as written; a reading without stated status must keep every
phase-level section, or the parser falls back to an outline (sections as steps, their
lists as children). No sparkle glyph anywhere (`make icon-contract`). Status comes only
from the document (`[x]`, ✅ or a fully struck-through item complete;
`[~]`/`[-]`/`[/]` or 🚧 working; `[ ]` or ☐ inactive; ⛔, ❌ or "blocked" attention); a
section takes its status from its checkboxes. Documents without checklists fall back
to plain bullets as steps, and heading-only specs to an outline of their headings;
prose with no structure keeps the picker hidden. Selecting a node tints it and its
phase with the accent (`.dockCard(tint:)`) and expands it in place: its notes
(source text after the title line) in a sunken well, a **Depends on** row of pills
(complete tone when done, accent when pending, warning when unresolved), and a
footer under a hairline: the source line (`Line N`, monospaced), outlined `.dockSecondary` icon
actions (13pt glyphs) for **Show in document** and **Comment** (opens the note popover on its title), and a
primary **Send to chat** (attaches a context chip; never sends), all at `.inline`
24pt. Notes render through `MarkdownMessageView` (metadata size, full height with no nested
scroll view; hard-wrapped prose lines join into paragraphs) with ```` ```mermaid ```` fences drawn by `MermaidDiagramView`; a section's
table rows become its child nodes (first cell as the bold lead, other cells as the
summary). Relative file paths in a node's notes that exist beside the plan (or in a
folder above it) show as `.dockLink` chips that open a preview tab. A node with no
bold-lead summary previews its first sentence, or `Table · N rows`, until selected.
Headings name what a status-less section is: open questions and risks get a
`question` mark in the attention tone, decisions a `sealCheck` in accent, non-goals
and deferred work a `prohibit` mark and secondary title ink.

Rows also carry live state in their metadata, before status: **Updated** (accent)
on nodes whose text changed since the file was last loaded, cleared when selected;
**Working** or **Done in chat** when the session's task list names the node (only
titles of six or more characters that match one node; the file stays the status
source); and a `chatCircleText` count of unsent review notes quoting the node, with a
footer button opening the first one in the document. A top-right `magnifyingGlass`
(⌘F) opens a 280pt find card at the top left (match count, then an `x` close button; Esc also closes): non-matches fade to 35%, folded
branches hiding a match show a small accent `magnifyingGlass`, and Return selects the
next match, unfolding its path. A `dotsThree` menu holds Expand all, Show steps only,
Collapse to phases, Zoom in, Zoom out, Actual size (showing the current percent) and
Copy as outline (a Markdown checklist keeping statuses); there is no image export. The
map has no scroll bars: drag the empty canvas to pan (closed-hand cursor; cards keep
their clicks), and scroll or pinch to zoom at the pointer between 25% and 200%. Panning
always leaves 80pt of the plan in view, and selecting a node pans just far enough to
show it clear of the top fade and bottom view controls. The canvas is a drafting
surface: `SpecMapGrid` draws 1.6pt `dockBorder` dots every 24pt on `dockCanvas`, fixed
to the plan so they travel with a pan and tighten with zoom; below 14pt on screen the
spacing doubles so the grid never turns to noise. Dragging updates the viewport
transform and moves the existing dot pattern. The cards and wires keep their canvas
coordinates. Toolbar icons are
`DockIconAction`s, so they share one square size and outline. Folds are remembered per file. On reload, selection, picks and folds
follow their step by title when edits move it to another line. The map takes keyboard focus: ↑/↓ move through visible nodes, → unfolds or
steps in, ← folds or goes to the parent, Return shows the node in the document, Esc
clears, ⌘C copies the node's title, summary and notes. ⌘-click picks several nodes; a
top-left card then reads `N selected`, **Clear** and **Send N to chat** (one combined
context chip). Switching to Document scrolls to the selected node; switching to Plan
selects the section at the top of the document.

When the file states status, the first open step with no open nested items and no
undone dependency shows **Next up** (`arrowCircleRight`, accent) and the toolbar gains
an `arrowCircleRight` icon that jumps to it; the pane header shows `N/M done` (plus
`N blocked` in the attention tone) after the filename in both views. When steps
changed since the file was last seen, a `.dockSecondary` **N updated**
(`clockCounterClockwise`) leads the toolbar and jumps to the first. Dependency pills in
an expanded node are links (underlined, `arrowUpRight`) that select their source, and
the label reads **Waiting on** while any source is open. Hovering a node lights its
dependency wires as selection does. An open node's footer has one chat action,
**Send to chat**; no second icon duplicates it.

Expanded edit activity uses a selectable, monospaced diff preview. Lines wrap to
the available width and the bounded preview scrolls vertically.
These are current Git changes, not a response-specific patch.
Working-tree diffs begin with the file header, without an extra section heading.

The session inspector uses one compact text switcher for Timeline, Terminal,
Explorer, Source Control, and Browser. They share the canvas, 12pt typography, and 12pt
side insets from `DockSpacing.inspectorInset`, applied once by the tab host.
Artifacts uses the host inset for its header and filters. Browser applies the
shared inset only to its toolbar; Chromium and WebKit pages fill the tab width,
including additional browser tabs. Explorer starts with the repository and filter, without a repeated
page label. Secondary tree actions live in its options menu. Changes prioritizes
branch and staged/unstaged files; GitHub account and PR management remain in the
full repository workspace. Missing projects use a compact top-aligned message.

Timeline (formerly Trace) replaces the session Activity Overview / History interface. Its inspector content uses a single 16pt horizontal gutter. It opens a native
execution waterfall on All activity. The latest requests are shown first.
Large histories prepare their initial execution rows in the background.
Load earlier activity reads a bounded batch into Timeline without modifying the
chat transcript. The current trace remains usable while a page arrives. Its header
marks the read in progress and offers retry if it fails. Idle gaps between requests collapse to 2s without
compressing overlaps. The request menu selects one request or Follow current turn. The page header holds
only that menu and Expand. Run flow is a time map above the trace, with labeled
request, worker, and action routes on the same axis. It uses solid spans for
recorded intervals, ticks for point events, live endpoints for ongoing activity,
and distinct failure marks. The routes can overlap and do not imply completion
percentages or a sequence of stages. Click or drag to move the visible trace
range and release Live. The map shares the playhead during replay. The trace
keeps worker scope and the expandable tree in one `dockCard`. Its controls include
search (⌘F focuses, Esc clears), Fit/Zoom, Next error within the current scope,
Trace failure for a selected error (links back through unique parent rows;
an earlier failed sibling is a possible link only when its end precedes the error),
and a Live toggle (compact button
with a success-colored dot when on). Live defaults on, keeps the last waterfall
row (bottom-anchored) and the playhead in view, and turns off on any user wheel or trackpad
scroll inside the list (momentum ignored). The waterfall uses the available
inspector height up to its compact cap. Expand presents it in a `DockExpandedPage`
through the expanded-review router (sheet fallback below 800pt). Both use the same
projection. The Run flow is followed by elapsed time, a compact wrapping line for
model calls, tool calls, subagents and reported tokens, and a failure count only
when nonzero. Step labels and worker outcomes stay fixed beside the horizontally
scrolling plot. One vertical scroll keeps the tree and bars aligned. The tree
starts expanded, and finding or jumping to an event opens any folded ancestors. The worker menu uses the same titles as the tree and keeps ancestor
rows for context. Everyone clears the filter. Ruler ticks use readable minute-and-second labels (for example,
`2 mins 43 secs`), omitting zero seconds at whole minutes and leaving room between labels.
Delegates disclose their tool calls. A step for a known Bot shows its avatar
and current name in place of the delegate glyph and transcript label (such as
"Bot Chat"); unknown delegates keep the glyph.
Bars outside the horizontal viewport show a compact directional timing button at
the corresponding edge. Selecting a step pauses Live and reveals its bar without
changing the time scale. Fit resets the native horizontal offset. The plot uses
native scrolling for the bars and updates each directional button when its step
crosses a viewport edge.
The longest finished step carries an amber Slowest badge when there is more than one.
Hover after a short dwell for a transient popover without a separate tooltip, with owner, status, timing and
available payload excerpts. Long excerpts offer copying the full text. Clicking
a row only selects or reveals it and never changes the waterfall height. A named
accessibility action also opens the preview. Dwell state belongs to mounted row
anchors, not the timeline canvas. The footer holds replay play/pause, restart,
speed (0.5–4×), the coverage slot, and the legend. Unnamed delegates are titled by
their goal's first line. Bots and temporary subagents get separate Activity lanes. Bots use `SessionBotParticipants` to include explicitly attributed replies and direct Bot calls across the selected requests; All activity shows unique profile identities from all loaded requests. Chat uses the same author lookup. Plain-text mentions do not establish participation. Transcript-only appearances carry unavailable timing; no inferred delegation links or execution intervals are drawn. Direct dispatches retain exact job/profile/session references.

The on-demand Subagents tab uses one continuous canvas across skins. Separate roster and details with a single hairline. The tab supplies the title. Place the status filter and a labeled Timing / Network switch above workers, stacking them when the roster is too narrow. Show the shared clock range on its own line in Timing. Place Timeline and Expand beside Overview and Activity. Worker rows use the shared list selection treatment, with each worker’s stable identity accent confined to its icon. A worker with a matching profile in the session gateway’s Bot roster uses that Bot’s display name and avatar. The shared Overview and Activity header pairs the selected worker’s title with the matching Bot’s 36pt avatar. Wrap reported profile, model, route and role beneath the title. Use the shared provider mark for recognized model families and a CPU glyph otherwise. Each field exposes its label and full value on hover and to VoiceOver. Pair status glyphs with labels and a one-line result, activity or assignment preview. Run bars share a clock range across all workers, including filtered rows. Omit bars for missing or invalid intervals. Only connected running workers extend to the current time. At 720pt and above, show a scrolling roster beside the selected worker. Narrow layouts stack up to three rows above details. Overview leads with the assignment, followed by the result or latest action and up to three recent events. Align disclosure titles and body text on the same edge. Omit repeated assignment titles and keep worker metadata together. Activity search matches event titles, tools, context, inputs, results and outcomes. Activity shows the full event history along a vertical line with tool and file markers. Expand uses `DockExpandedPage` with a sheet fallback.
Agent network groups the session’s workers by reported parent or launch call.
Show up to five recent handoffs with a persistent source and destination only
when a successful event reports both. The arrow moves once unless Reduce Motion
is on. Leave unlinked workers separate. Selecting a node opens its
overview. Keep blocked, failed, cancelled and interrupted distinct. A chat worker
opens a read-only preview anchored to its step. Its journal can show the recorded
child conversation only for the exact archive key. Neither preview sends input.

Files in the Subagents journal replaces the roster and detail with a session-wide
map. Use solid lines for reported writes and dashed lines for reads alone.
Place shared writes first and keep exact paths distinct. Selection highlights
related edges and names the access on each connected row, including reads
followed by writes. Open worker returns to the journal. Keep the full path
selectable. Each page draws up to four workers and four paths. Page the selected
node’s connections separately. Prepare the index off the main actor only while
visible, label truncated reports and never infer conflicts or inspect the checkout.

The journal combines the parent trace with worker-owned lifecycle, progress
and tool events, even when there is no parent Timeline placement. If Hermes
supplies a linked child session, read its recent stored tools and worker updates for the selected
worker without opening or changing that session. Merge matching tool IDs, do
not fabricate timestamps or steps, and leave an honest unavailable or empty
state when the runtime has no evidence. Link only events available in Timeline.
The compact rail remains a roster, not a second activity feed.

Delegates
without a reported start are placed by their start event, then completion. Rows
show an open-conversation icon when the child session is available. Restored tool
steps carry only Hermes' result timestamp, so they sit at that instant and read
"Finished"; live thinking and compaction rows are timed as observed.

Performance: Timeline subscribes only to execution-relevant publishers and coalesces
updates at 250ms. Its parent equality boundary excludes unrelated workspace refreshes.
Completed history is projected once per message revision; live tool updates reuse
that projection. Fixed-height labels and bars share one native vertical viewport
and mount nearby rows with a viewport of buffer, preserving the full scroll extent.
Pixel movement updates the grid without republishing the row window until its buffered range changes.
VoiceOver, Switch Control, and full keyboard access retain the complete row hierarchy.
The grid and ruler draw only the visible region. Stable combined activity and
disclosed rows reuse their projections. Step search prepares matches outside the
UI thread. Clock bounds are prepared once per projection; the 10Hz clock updates
duration, ruler, nearby bars, and a running step's
detail metrics, never step labels, static counts, or Markdown. Native horizontal
scroll keeps the ruler and grid aligned. Hidden timelines cancel their subscriptions
and scheduled projection work; returning reads the current canonical state.

Step icons reuse `TurnActivityView.icon(for:)` and file-type icons from the chat.
Tool bars and icon tiles take a DockAccentColor per chat icon family (terminal teal,
edits orange, reads blue, search cyan, and so on); unknown tools use a stable identity
hue, never coral, which is reserved for failures. Derived model spans use the owner's
hue, delegates their identity hue, and the request root a neutral hatch.
The trace uses stable worker colors from DockAccentColor, hatched parent intervals,
34pt rows, and shared 12pt text roles. Failed steps carry an explicit failure mark;
finished tools do not imply success. Live bars grow with measured elapsed time,
disclosures and details use 200ms Herm easing, and Live scrolls with 350ms
easing. Reduce Motion and motion-free skins disable interpolation and transitions;
time readings still update. Timers stop when the trace is unmounted or settled.
Queued delegates do not keep Duration ticking. Queued and waiting Bot requests end
their displayed spans at the last recorded state update. An unfinished tool in an idle session uses
its recorded execution or delegate stop boundary; without one, its duration remains
unavailable instead of advancing on later projection refreshes.

Execution projection coalesces at 250ms, ignores reply-text changes, and merges live
and loaded calls by ID. Search waits 150ms and preserves matching ancestors. Timeline
stays scoped to backend/profile/session; saved Activity and Trace tab references
migrate to Timeline, including closed and recently closed tabs. The removed inspector's Kanban
polling and Bot refresh tasks are not retained.

Closing an inspector tab stops its work, not just its view: Terminal closes its shells
(confirming a running command), Browser stops the agent's Chrome and blanks its page,
and Timeline, Files, Source Control and GitHub unmount and cancel their tasks. Timeline
also pauses while the inspector is collapsed or covered by another tab.

Measured tool duration takes priority over receive-time subtraction. Positions from
local event receipt are labelled observed; restored/replayed records without usable
timestamps remain inspectable with timing unavailable. The footer identifies partial
coverage or disconnected state within a fixed slot. No exact LLM-call spans, per-step
billing, inferred success, or durable trace archive is claimed. Chat and global
Activity retain their existing presentation and controls.

Chat retains the established `TurnActivityView`: live tool steps, `SignalTrace`,
stable duration text with separate animated live-work decoration, and a compact expandable completed summary. Running and completed tool durations align at the trailing end of their rows. Generated
reply content must not replace or restyle this activity presentation.

### Generated replies

Settings → Chat → Replies has a Generative UI toggle, on by default. Written
chats, including bot and group replies, enhance compatible Markdown tables,
alerts and fact lists on completion. Show validated cards, diagrams and inline
widgets alongside the prose. Keep streaming surfaces read-only and defer
interactive content until completion. Disabling the setting restores readable
Markdown without changing canonical Hermes records. Voice mode and Talk retain
their visual previews when enabled. The review guide and artifact library keep
their own presentation.

Hermes owns execution and transcripts; there is no additional workflow engine
or operational store. Rendering instructions travel through
existing prompt submissions and remain hidden from the visible conversation.
Protocol-owned answers and runtime-owned voice keep their existing contracts.
Generated forms use existing destination-validated submission handling without
adding rendering context or replacing the workspace composer.

Generated surfaces use a themed macOS-style document container: a header with a
wrapping 12pt semibold title over one metadata line of supplied provenance, with
visible icon-labelled Expand and an actions menu trailing. Working content is inset
16pt with 20pt between blocks. Explicit sections use spacing and heading dividers
without another card boundary; metrics share one inset well with the shared rounded
metric typography. Shared card materials follow the current skin,
including Glass; the surface introduces no custom palette or window traffic lights. A compact actions menu owns
source inspection, readable copying, Export, Save/Unsave, Reset inputs, Revise, and
composer-context actions. Source opens expanded within its existing padded panel.
Native expansion uses DockExpandedPage and the shared expanded router/sheet fallback.
Sections stack below 640pt; explicitly paired sections use columns at wider sizes.
Tables retain source order until sorted and expose filters above ten rows. Numbers
align trailing. Dataset charts share row selection with their table and show exact
selected values. Source, assumptions, fictional labels, and observation times come
only from supplied metadata. Graph nodes remain keyboard-selectable; tree expansion
and image-comparison position/zoom use the shared native presentation state.
Dense charts wrap category labels and scroll horizontally within their fixed-height
container so narrow replies do not overlap labels.

Session Artifacts is a closable/reopenable inspector tab beside Explorer and Terminal,
not a new top-level session mode. It scopes the existing Artifacts browser to one
profile/session; the global library spans accessible sessions. Interactive and Saved
filters join the existing resource filters. Latest explicitly linked revisions occupy
one list entry, with prior versions and comparison in detail. Missing saved sources
retain an unavailable entry and removable reference. Refresh remains in the header;
new outputs never steal the selected tab or move transcript content.

Connected record cards resolve existing PR/issue, Kanban, Calendar automation/task,
usage, and session-trace projections. Their navigation opens established Herm pages,
where permissions, confirmations, mutations, and pending state remain authoritative.
Unavailable records are labelled unavailable. Generated labels never establish live
status or an action permission. Mac calendar items remain owned by the Calendar page;
CI reruns, deployment control, and network capture are not advertised integrations.

Native surfaces use the current Dock canvas, surface, typography, border and
action tokens. Tables scroll within bounded containers; charts use Apple Charts
and the theme accent; gallery images do not fetch arbitrary remote resources
on display. Forms reuse native Dock controls and destination-validated drafts.
Generated content cannot declare verified Herm records, approvals, credentials,
or automatic tool actions. Explicit command-card Run actions use the existing local Terminal. Source inspection is explicit. Expanded source uses a
bounded, padded panel with a theme-aware surface and border; its top-right Copy
source action stays above the scrollable, selectable monospaced content. Plain-text projections
serve copy, search, speech, and Result Peek. Existing runtime-owned export
contracts remain unchanged; host text projections use `GenerativeUIIntegration`.

Version-1 replies remain supported. Version-2 payloads use typed components, shared
datasets, stable item IDs, and optional explicit revision references. The feature
registry supplies the generation catalog; unavailable connected features are omitted.
Only complete, validated surfaces render. Limits are 1 MiB per surface, 100
blocks, and 1,000 table rows or chart points per block. Unsupported or malformed
content retains a readable fallback. Partial streamed JSON and HTML never run.
Table cells accept JSON strings and numbers; numbers become display text only in
the presentation decoder. Invalid surfaces show “Visual reply unavailable” above
their readable fallback and source disclosure. Canonical reply source is preserved.
Assumptions metadata accepts text or ordered string lists and wraps without losing
entries. Type errors identify the affected field path. Connected-card examples use
IDs from the same available-record catalog as their resolver.

HTML uses a native fallback card and explicit “Open interactive view” action.
Its separate nonpersistent WebKit host embeds the document in an opaque-origin
sandbox with scripts enabled, restrictive CSP, blocked resources and navigation,
and no action bridge. It exposes no tools, credentials, session browser state,
network, filesystem, downloads, popups or device permission access. Native Close
and Reload remain outside authored content; process failure retains recovery
and fallback. Only one preview may run. The same WebKit host transfers between inline, artifact,
and expanded containers and returns to the previous container on close. Explicit
Close, disabling Generative UI, and session/profile changes destroy that host.
Native drafts and selection are bounded local presentation preferences keyed by
source reference and digest; they do not duplicate transcripts or provider records.
Saving a tool stores its original reply reference. Export is an explicit user file.
HTML DOM/input state is never persisted.

A finished ```mermaid fence in a generated preview can render as a `.dockCard` with a
toolbar: the `mermaid` language label in metadata ink, a `DockSegmentedPicker`
(Preview / Code), and compact secondary Copy and Expand actions. Preview is a
native image scaled to fit the column (max 640 pt tall); Expand opens a
`DockExpandedPage` at full size with scrolling. With Generative UI off, written chat shows the source as a code block. Render failures show
"Diagram unavailable", the reason, and a Show code link in the same card.
Mermaid runs in one shared offscreen WebKit page with no network or storage, strict
security level and SVG-only labels; the PNG result is cached per source and appearance.

A Hermes inline widget line (`::preview{file="….html"}`) renders the file live in
place, without a card or header, clipped to the pane radius, full column width, and
sized by the widget's height reports within 120–1200 pt (280 pt before the first
report). When the widget fits, vertical wheel gestures scroll the transcript.
Wide content can still scroll horizontally, and previews taller than the cap
keep a theme-colored scrollbar.
Non-HTML targets and unreadable files use the standard attachment treatment.
For remote sessions, read HTML through the owning gateway under the reply's
profile. If the gateway cannot serve the file, show “Inline preview unavailable”
with the existing file link when available.
Remote `MEDIA:` images load through the same gateway and profile, up to 420 pt on
either side, above their file link. Selecting either opens the inspector tab. If the
image cannot be read, keep the link alone. Remote videos show “Load video” and play in
place once fetched. Remote files offer Download beside their link and in the inspector.
Rooms read a member's files under that member's profile; members on a linked host keep
the link alone.
Widget message requests show a native per-action review with the complete prompt and
conversation; Cancel denies the request. Rendering is not authorization.

MCP App views (tool results carrying a `herm.mcp-app.v1` receipt) render as one
`.dockCard` per call below the turn's activity summary, in the same place whether
the activity is collapsed or expanded. The header shows the tool title, server
name in metadata ink, and a compact secondary Open/Close. Open runs the cached view
in the same sandboxed host as generated HTML (one active preview), sized by the
view's `size-changed` reports within 80–720 pt. Declared network domains appear as
a metadata note; a missing cache shows "This app view is unavailable on this Mac."
Theme variables and reduced-motion defaults are injected into the saved document;
changing themes reloads an open HTML preview. Authored styles may customize the
interactive content itself. See `docs/generative-ui.md` for isolation and removal.
External links requested by an MCP view require a native per-action review of the
complete URL; opening the view does not authorize links.

#### Generated card motion

A generated card is one stable interactive surface. Its main visual, selection,
details, and actions belong to the same state. A map may coordinate its camera,
selected marker, route, and place detail; a PR card may coordinate its graph,
checks, and recovery action. Keep explanatory assistant prose outside the card.

Use the existing `dockEase` curve. Small control and detail transitions take
0.16–0.22s. Spatial transitions such as moving a map camera or tracing a route
may take 0.35–0.5s so the relationship remains legible. Respond to input at once;
animation must never gate a control, an authoritative update, or a result.
Preserve stable identities and animate changes in place. Avoid rebuilding or
replaying an entire card when one value changes.

Coordinate related motion from one selected item or confirmed revision. Rapid
input interrupts the current transition and moves toward the newest state;
do not queue transitions or use artificial waiting and staggered step reveals.
Keep the card's surrounding layout and transcript anchor stable. No continuous
camera drift, attention pulses, or entrance replay on unrelated streamed tokens.

Reduce Motion and motion-free themes make camera, route, and layout changes
immediate and stop decorative loops. Keep selection, focus, loading feedback,
and all actions readable in that state. Keyboard selection must use the same
state transition as pointer selection, with focus retained on the initiating
control. Colors and materials follow the active Dock theme.

Review a short interaction recording before enabling a new card: first display,
place/item switching, rapid reversal, pending/error recovery, keyboard focus,
and Reduce Motion. Check narrow/wide layouts and Light/Dark, Glass, and
monochrome themes. Map cards require a supported source for actual places,
routes, images, and locations; the offline HTML host does not gain network or
device privileges for them.

### Kanban

**Card dependencies.** What does this card wait for, and what needs it next? Select a card with a click, Return or Space. The board uses the open inspector’s Hermes parent and child IDs, not counts or status guesses. Solid arrows lead from prerequisites into the selection; dashed arrows lead to dependent cards. For example, choose **Waits on** on a blocked publication to open its cover proof in Review. The two menus count links in the current view, including cards in collapsed or scrolled lanes. Choosing one reveals its lane and changes the same inspector without clearing filters. Cards outside the result stay in Dependencies; missing details draw no paths. Closing the inspector clears the trace. Narrow windows keep the inspector’s stacked map and Close returns to the board. VoiceOver names the relationships and selection; the connectors are static and stay out of drag gestures.

A fixed search row below the board controls shows matches out of loaded tasks,
a focus menu, reset, and a Board/List segmented track. Both layouts share
local filters and the task inspector. Reset leaves server filters intact.
Switching boards clears the local search and focus. No matches offers a reset
in the content area. The list uses lazy, divider-separated rows in source
order with a status icon and label, title, original ID, known dependency count
when positive, priority, assignee and activity. Both layouts keep the same
More menu, including Copy task ID. Dragging is confined to Board.

To identify which tenant owns a task, show its Hermes-reported tenant as a static
neutral pill on Board/List cards, the inspector and task previews across
workspaces. For example, a card with tenant “platform” displays the platform
pill. Missing or blank tenants have no pill. The label truncates at narrow
widths and exposes its full value to VoiceOver and help. Selecting the card
continues to open the existing task inspector.

Lane headers use the shared status icon vocabulary for work states.
Task cards show the exact priority next to the same ascending bars as the Tasks
outline. Zero or negative values fill no bars, 1–39 fills one, 40–79 fills two,
and 80 or higher fills all three with the warning tint. The tooltip and
accessibility label name the exact value, not its bucket.

The session Activity panel and conversation handoffs use the same archived
card read. Each shows cards attributed to its session and includes completed
cards in Recent.

Kanban’s gateway picker sits in the page header, to the right of Refresh, in both
the floating window and the full window.

To add a card from All gateways, **New task** beside the gateway picker lists the
gateways. For example, choosing a remote gateway opens the Tasks composer bound to
it; the new card stays parked in Blocked on that gateway's default board until
someone assigns it. On one gateway, **Add task** stays visible and is disabled with
a reason when task creation isn't verified. Refresh checks again.

Kanban’s All gateways filter uses the existing board with one lane per status.
Eligible cards can move between Triage, Todo, and Ready without opening them.
Such moves stay on the card's original board and gateway. Each card uses the
same gateway pill as Chats. **Delete task** also works directly from the card
menu when that board supports deletion. Confirmation stays bound to the card's
original gateway and board. Opening a card selects its gateway and board before
loading details. Other mutations are available in the gateway's own board.
The release check uses the latest status-changing event, including a Hermes
retry breaker’s `gave_up` event. Worker telemetry can follow a block and does
not change whether the task was parked. Move errors distinguish failed detail
reads, unverifiable task details or history, and confirmed parked tasks.
Ready is an unblock request for a blocked card, so Hermes may return it to
Review instead. Review is not a manual drop target.
**Open chat** brings the linked conversation forward on the task’s gateway.
**Edit task** is visible in the Kanban inspector and in the card’s More and
context menus. A `DockModal` loads the full Hermes title, description, and
integer priority before enabling edits. Save sends only changed fields on the
source board and never changes status, assignment, or the running worker.
Unconfirmed saves keep the draft and show an in-form error.
Projects, Calendar, Automations and Work Activity use one full-width gateway
workspace selected from the shared picker in the normal page header. When one
remote gateway is enabled, the header names it without a redundant picker.

The fullscreen Kanban page uses a compact native board. Its header subtitle
names the selected board and reports filtered results as “shown of total”. A
single persistent toolbar keeps board selection, Status, Assignee, Mine, Sort,
active-filter count/Clear, and Add Task available in loaded, loading, and empty
states; filter visibility is not gated by an optional capability when the
board adapter can apply the filters. Updated, Created, Priority, and Title
sorts are readable labels backed by stable adapter ordering.

Cards with a known board route can be dragged as soon as the board loads,
without opening the inspector. A refresh keeps previously verified routes
usable while it runs. A failed visible-board read disables moves until that
board reads successfully again, even if the cards come back unchanged.

The board menu stays enabled whenever it has boards to list or can create one;
a single board still opens the menu. The inventory loads from the Kanban
dashboard API (`GET /api/plugins/kanban/boards`) before the CLI listing, so a
failed shell capability probe cannot leave the menu on "Board inventory
unavailable". When that API answered or `kanban.boardCreate` is available,
a divider separates the boards from **New board…**, which opens a 420pt
`DockModal` holding one name field, a monospaced slug preview, and an inline
error slot. Create stays disabled until the name produces a valid Hermes slug
and while the request is pending. After Hermes confirms, the sheet closes,
the new board is selected, and the inventory refreshes. Boards are global in
Hermes, not tied to a profile, so the menu does not add a profile scope.

Kanban lanes are flat columns in canonical order. The page header and toolbar
stay fixed; the board fills the remaining height, scrolls horizontally, and
each expanded lane scrolls its own cards vertically. Non-empty lanes use a
compact working width; empty lanes collapse to a narrow full-height rail with
icon, count, and a rotated, readable lane name, and expand locally
on selection or automatically when work arrives. Any expanded lane can be
collapsed from its header's left caret; the collapsed rail uses a right caret to expand. Cards prioritize
title, priority/assignee, model metadata, summary/current step, and relative
activity. Selecting a card opens the existing detail inspector. Details, Done,
Block, Unblock, and Archive are progressive actions in More and the native
context menu. Send to chat lists the Bots on the card’s gateway, then that Bot’s
chats (see the shared destination menu under context attachments). It stages the original task ID, board, and gateway as a reference so
the conversation can read the current Kanban record when the user sends the message. The More control stays visible at rest, and Details always opens
the available board summary even when CLI detail enrichment is unavailable. Health diagnostics stay behind a compact disclosure above the
board. Card mutations go through the existing model and verified Hermes routes.
The card's More menu and inspector include **Delete task…** on a known board.
The destructive confirmation names the task and explains that its related
Kanban data is removed. Herm refreshes the authoritative board after deletion.

Kanban cards are essential-compact: a two-line title first, up to two summary
lines, then a single footer with priority, assignee avatar/name, and compact
relative activity (minute resolution). Cards use a
hairline border that strengthens on hover and an accent border when selected;
More stays in a top-trailing overlay without changing card layout; its icon
becomes a spinner while a card mutation is pending. Provider/model and execution diagnostics belong in the task
inspector, not on every card. Selecting a card immediately opens a fallback-first inspector so
the authoritative board summary remains visible while Hermes enriches it. The
inspector opens at about 420pt in wide Tasks and Kanban layouts, with an adjustable
divider and a 360pt minimum when split. Narrow windows show the inspector in place
of the list or board. Keep the lane, priority, copyable ID, refresh, More and Close in a compact row
above the full-width title. Refresh uses the existing button’s busy state.
Group Edit and Attach to chat with the header icons. When a move is available,
the lane pill shows a caret and opens the destination menu. Otherwise it stays
static. Comment beside the assignee is an inline link to Activity.

Use one shared segmented track for Overview, Activity and Details. Overview
pairs the assignee with available actions. It keeps the description on the
reading surface with full-width expansion and a copy action for the entire
original text. Omit empty attachments. Details groups the model and Bot with
board, branch, source, workflow, workspace and timing facts. Lead time spans
creation to completion only when both dates are present and in order.
Activity keeps the draft while switching tabs within the same card and gateway.
Read details from the card’s own board and distinguish missing history from
empty results. Blocked cards link directly to Activity.

Overview groups the
recorded reason and recovery actions in one inset. Long descriptions open
from a short preview so task details stay in reach. Activity keeps the blocker
and comment thread above separate disclosures for task context, events and
runs. Long comments expand in place, and timeline rows pair a small semantic
icon with a compact date and the full timestamp on hover. Activity distinguishes
missing history from a confirmed empty timeline,
and makes clear that chat messages are not copied into Kanban. The comment
composer stays visible and preserves its draft until Hermes confirms the write.
Comments are scoped to the displayed gateway and board and never requeue the task.
Comments are separate from the event feed so worker events do not bury a reply.
The event feed shows recorded status changes, reasons, and run references.
Overview and Activity surface card diagnostics from Hermes. Show the linked cards'
titles, statuses, and available downstream results even outside the filtered list.
Use the current attempt's timestamp, heartbeat, and task retry details when Hermes
reports them. Use the board-scoped attachment list supplied with the card detail.

**Dependencies** maps only the open card's direct links. Arrows run from
**Waits on** through **This task** to **Needed by**, top to bottom in a narrow
inspector. Pair status icons with text and expose the relationship, title,
ID, status and selection to VoiceOver. Select any card to preview its full
title and available event note, copy its ID or expand a reported downstream
result. Keep the open card's outcome with its run handoff. Offer **Open
task** only for a loaded match on the same gateway and board. Keep unknown
links identifiable by ID and mark missing status as unavailable. Page the
two sides independently, two cards at a time. Draw static connectors and
resolve the visible IDs from existing inventory without fetching other cards.

Triage and Todo put preparation actions together in Overview. Edit instructions
or change the Bot before choosing **Move to Ready**. Blocked cards place the
same preparation actions beside their explanation, with **Retry task** as a
separate action that does not fix the blocker. Triage labels a historical
blocker as previous and explains when Hermes recorded a loop. Todo surfaces the
last prerequisite hold when it caused the regression. Parked tasks retain their Start flow.

In Review and Done, Overview puts **Handoff** before the task actions and
description. Use one quiet inset for the current run's report, submitted
revision, worker-reported tests, and verification status. Only passing Hermes
PR acceptance recorded for that run and exact revision gets a checks link;
missing or stale evidence is not verified. **View activity** opens run history,
where runs are numbered. **Open Review** rechecks the exact local submission
before opening its pinned comparison. These actions never change task status.

Description formatting belongs inside the lazy card view so opening or refreshing
a large board does not process offscreen task bodies. Card comparisons include
only their own selection, pending actions, drag state, and displayed activity age;
updates to another card must not rebuild unchanged card content or menus.

Cards drag between lanes, matching the Hermes desktop board. The card lifts
(slight scale, tilt, and shadow) and follows the pointer at its grab offset,
leaving a dashed slot in its lane that keeps the source row mounted. Over an
expanded lane that accepts it, cards part to open a dashed gap under the pointer.
On drop the card settles into the gap. A release outside a valid lane, or a
Done/Blocked drop awaiting confirmation, flies the card back to its slot. If the
gesture is interrupted, clear the preview without sending a move.
Confirmed lane ordering changes use a short dockEase transition, respecting Reduce Motion. Expanded lanes and
collapsed rails are both drop targets and highlight in the lane color while a
droppable card is over them. Running, Review, and Scheduled are system-owned:
cards can leave them but never enter, and those lanes show the forbidden cursor
instead of a highlight. Triage, Todo, and Ready drops use the Kanban plugin's
task route, enabled by a current successful HTTP board projection rather than
the separate CLI probe. The Move to submenu exposes the same destinations.
Done and Blocked drops require their CLI capabilities and use the same
confirmation as the card menu because they release a worker claim. A dropped
Triage/Todo/Ready card holds its drop slot with the pending spinner while Hermes
applies the move, then takes Hermes' lane order (Hermes has no in-lane
position); a failed move returns it to its original lane.
A refused transition surfaces Hermes' reason in the error banner.
Assignment is one step from the card's More and context menus ("Assign to"),
listing Bot profiles with the current assignee checked plus Unassign. Like the
desktop assignee menu, it reassigns and reclaims a live worker first, so a
running card can change hands.

### Chat workflows

Open Workflows from the composer attachment menu, where it is a submenu row, or the inspector tab picker, never as a rail destination. Use 12pt `body` text throughout the tab, semibold for headings and names, and 11pt `metadata` for details; `pageTitle` is too large here. The library is one goal field, template buttons, then Recent work, Drafts and Saved as matching rows; each row ends with the workflow's steps drawn as agent faces, stacked where work is parallel. Opening a template without changing it does not create a draft. Keep selection scoped to the next message. The builder is one top-to-bottom rail: an agent face at each stop, every instruction editable in place, and a fork where two agents work at once. The workflow name is the header field. Insert, move and duplicate live in each step's menu; dragging a face onto another step moves it there. Use the existing composer for unassigned instruction sequences. Show only scoped work, actual dependencies and recorded handoffs. Use the same selected task in graph and list. Open the owning Kanban card for decisions. Keep unsupported gates editable but never launch them as prose. Saving a local template or opening a schedule must not dispatch work. Review the destination and assigned steps before launch; verify the staged graph before releasing it.

### Tasks

Tasks is a project tracker over the same Hermes Kanban tasks as the board. It
owns no data: every row is a Kanban task, and projects are the active profile's
Hermes projects, the same ones that group chats in the sidebar.
Reuse task ordering, counts, and suggestions across view updates while their data
and scope remain the same.

When more than one gateway is active, the header offers **All gateways** and
each gateway. All gateways keeps the Tasks rail, with combined All tasks and
Needs you, a gateway menu for To plan, and projects grouped under their
owning gateways. Project folders use the same identity colors and open-task
counts as the single-gateway rail. Each gateway shows projects with open work
first and folds its quiet projects independently. The same choices are in the
compact scope menu. Selecting a gateway heading filters the list to that
gateway while the page picker stays on All gateways. Selecting a project
filters by both project and gateway. Opening a task uses the shared Kanban
inspector without changing the selected gateway. The Owner control uses the
shared Bot picker, scoped to the task's gateway. The Current work row menu
offers the same moves as the inspector, including Move to Ready when available,
and the Kanban card's Send to chat, staged on the task's own gateway.
New task uses the shared composer. In All tasks and Needs you it asks which
gateway to use, and in a gateway or project scope it uses that gateway. Task rows show
their gateway pill when multiple gateways are available. To plan and Sources
remain local-only.

A 204pt project rail fixes Needs you and To plan at the top, above All tasks and the independently scrolling project list. At narrow widths a scope menu replaces the rail with the same ordering, with a direct Needs you action beside it.
The shared Tasks and Kanban inspector offers **Attach to chat**, using the shared
destination menu. It stages a task attachment without sending a message.
The queues list Needs you (blocked and review tasks: work
waiting on the person), To plan (items from the tools that aren't tasks yet),
All tasks, projects with open work (busiest first), and No project. Every row
but To plan shows only Kanban tasks.
Projects with nothing open fold under a "N quiet projects" toggle, which opens
by itself when the selected project is quiet. Counts are open (not done) tasks.
Drag a project's grip onto another row to give it that spot in the rail.
The full row follows the pointer. The target opens a marked slot above or below
it, and surrounding rows slide aside before the drop. Rows spring into place
on drop unless Reduce Motion is enabled.
No project can move with the main project rows. Quiet projects reorder within
their disclosure. All tasks stays fixed at the top. Move up and Move down are
also available from the row menu and VoiceOver actions. The order is a local
preference per gateway and profile, also reflected in the compact scope menu.
The plan outline follows the same project order, including No project.
A project shows its repository folder name, plus the parent folder when two
projects share one; the tooltip shows the full path. A task linked to another
profile's project appears under All tasks only. The page header names the
scope, its subtitle reports open and done counts, and its trailing primary
action is **New task**.

All tasks and project scopes offer a Plan outline / Current work switch. Current work uses a continuous list with collapsible status headings and matching counts rather than separate cards. A single Task / Owner / Updated header aligns the wide list. Omit the Updated column if the scope has no reported update timestamps. At narrow widths, owner and any timestamp sit below the title and update summary. Show reported activity beneath the task title, with no placeholder when nothing was reported. IDs remain searchable and available in the tooltip and Copy task ID menu action. Done starts collapsed alongside open work in an unfiltered list, unless the person has already opened it. Both presentations use the same scoped tasks and inspector. Needs you separates blockers from reviews; To plan keeps its reason filters in a compact menu.

The Plan outline / Current work switch stays at the leading edge of the same centered reading column in both views, with the same top inset. Current work adds search and filter on the right, or below the switch when space is tight. The Filter menu can sort each status group by creation date. Tasks without a reported creation date appear last in either direction. An empty filtered result offers Clear filters. Local pins store the criteria and sort order for reuse in the current scope. Counts reflect matching rows. Clear resets the view without removing a pin. Needs you uses theme-aware cards with status icons and an explicit detail action.

In Current work, the strip answers “Where are these tasks concentrated?” Each
segment represents a share of loaded tasks after search, owner and priority
filters, before the status filter. Select a labeled count to show and expand
that group. Select it again to clear only status. The other counts stay visible;
the selected label is underlined and announced. Labels wrap in narrow panes.
Omit the strip for an empty scope or one unfiltered status. This never moves a task.

Current work status headings use compact lane pills and keep their counts
separate. A Bot owner is named with its avatar first in both the list and the
owner filter, including when the narrow layout puts ownership below the title.

The default List content area is a plan outline, not a status board: it is organised by
what waits on what, never by stage. A chain is a task and the tasks that wait
on it (Hermes parent links), drawn as indented lines with a hairline elbow to
the line they wait on. A chain with steps has a heading line in navigation
weight with "N of M done", and collapses from its status icon. A task with
several parents nests under the oldest one in view and notes "also waits on N
more" for the other unfinished ones; a parent outside the scope leaves the
task at the top level. Chains order oldest first so new work lands at the
bottom; fully done chains fold under "N finished tasks", newest first. All
tasks groups chains under project headings, busiest first, then No project.
The column stops at 900pt.

Linked tasks show the provider mark and name in the trailing controls, before
the owner. The link opens the original item and names its reference on hover
and for VoiceOver. When creating a task from To plan succeeds, switch to
**All tasks** on that gateway, reveal the confirmed row as soon as it loads,
and briefly highlight it. Respect Reduce Motion for the scope change and scroll.

A line shows the lane icon, the title (struck through when done), the stage
name in a compact pill only for stages that need a look (Triage, Scheduled, In progress,
Blocked, In review), then fixed trailing columns: an assign menu (avatar and
name, or Assign; it lists visible Bots and Unassign, gated on
`kanban.reassign`), and priority bars (Hermes integer priority bucketed into
three). A heading line adds its done count. The task ID is the tooltip and a
Copy task ID menu item. Selecting a line opens the Kanban inspector beside the
outline; selecting it again closes it.

Writing happens in place. "Add a task…" under a section, or the + that
appears on hover at the end of a line, opens one inline editor line: a dashed
status ring, a text field, and a hint row (return adds, tab waits on the line
above, shift-tab outdents, @name assigns a Bot, esc closes) that states what
the new line will wait on. Typing @ offers matching Bot names. The outline row's
Assign control opens a popover with available Bots or an unavailable message.
Tab can indent at most one level deeper than the
line above. Return creates a standalone task on `default` or a child on its
parent's board. Unassigned tasks are created parked and release through
**Assign and start** or **Start**. An unconfirmed submission keeps its draft
and retry key. Confirmed submissions keep the editor open at the same depth.
Only a visible Bot's name counts as a mention. Needs you (blocked and review)
does not take new lines and tags each line with its project.

Parent links and park evidence come from the board-scoped task endpoint. Herm
reads mounted rows, at most four at a time, and refreshes mounted rows before
unmounted ones. Failed refreshes retain prior links. The outline and suggestion list
use the full content height without a fixed status footer. The header's
**New task** opens the full composer for a parked task with an optional
description and project. The outline row’s context menu offers available
assignment, start, and move actions.

Suggestions from the person's tools have one page, **To plan**, kept apart from
tasks so every other view answers one question: what tasks are there. Nothing
becomes a task until they choose **Create task** or explicitly assign a Bot. A task is planned work (Kanban); a
suggestion is an open GitHub item that involves them.

- **To plan** lists, grouped by project with "Others" last. In the combined list each project starts collapsed and its disclosure shows the filtered count. A single project's list shows its rows directly:
  everything for each project's repositories (mentions included, since a mention
  is context about the project, and unassigned issues others opened, searched in
  every project repository, organisation ones included, batched as `repo:` terms
  under GitHub's 256-character query limit), plus direct asks from anywhere else:
  assignments, review requests and unassigned issues others opened in the
  person's own account (`no:assignee -author:<login> user:<login>`). Its sidebar
  count is the items waiting; new ones add an accent dot beside it, and looking
  at To plan marks them seen and clears the dot (a per-gateway local list of
  seen item URLs). The page subtitle says they aren't tasks yet. Group headings
  and individual suggestions are entries in one lazy scroll stack; a project
  group is not a layout container. Collapsed headings use 15pt folder marks
  and full-width 34pt click targets without extra gaps. Add separation only
  after the visible items of an expanded group.
  GitHub searches read one page at a time, up to 300 of the most recently
  updated matches per automatic search or 1,000 per manual search.
  API tokens can stay in memory until Herm quits when Keychain is unavailable.
  Reuse fresh authenticated search pages from a
  bounded, credential-scoped memory cache. Revalidate older pages and manual
  refreshes with GitHub's ETag when provided. Do not cache partial search pages.
  When a search reaches that cap with no read errors, Sources explains it in
  metadata ink without a warning dot. Incomplete reads still warn. When GitHub
  reports no search allowance left, pause before the next request. Resume
  short waits at the requested page instead of restarting the refresh. During
  longer or repeated throttling, keep existing suggestions and retry after the
  cooldown while Tasks stays visible. Other sources can still refresh.
- **A project** shows only its tasks, ending with an "N to plan from your tools"
  link that opens To plan filtered to that project, with **Show every project**
  to go back. The link uses a compact 10pt arrow, matching the Tasks scope,
  reason filter, and Pinned menu carets. A quiet project with something to plan counts as active.
- **Needs you** has only tasks: blocked and in review, with a quiet line when
  there are none. Its count is orange when non-zero. Its cards use the same
  centered reading column and side gutters as To plan and Current work.
- Mentions count only with activity in the last 30 days. Skip mention searches
  when no project repository is known. Scope the search to project repositories
  when it fits in one query, otherwise filter the results of one broad search.

A suggestions section header is a fold caret, the GitHub mark, the title and a
count, a fixed spinner slot, then the reason filter (All, Assigned, Review, plus
Mentioned in a project; empty reasons hidden, and no filter when only one reason
is present). The filter keeps the compact button height and uses a 10pt caret
so the selected reason reads first. A row starts with the open-state icon and
an underlined title that opens the issue or pull request details in Herm,
then padded reference, workflow status, and reason pills, the relative update
time and up to two GitHub-colored labels. Status colors are shared across
providers and match the Kanban lanes. In progress, review, blocked, and done
use stronger fills, while To do and unknown workflow names stay neutral.
On the right, **Create task** pairs with an 8pt caret
in a full-size compact square for **Create and assign**. The separate **More**
menu contains **Open on GitHub** and **Hide suggestion**. The hide action uses
an 11pt X centered in the standard menu icon slot. If the CLI reply is
incomplete, Herm checks the target board for the same write key before treating
the outcome as uncertain. If Hermes still doesn't confirm a Plan,
**Retry Plan** reuses the original project and Bot choice. If that project or Bot
is unavailable, the row explains why and links to All tasks without claiming the
card is absent. A confirmed receipt opens the scoped task inspector with its
returned status; a receipt alone does not say that a Bot started. Hiding stores the item's reason at the time; it stays
hidden through ordinary activity and returns only when its reason becomes more
direct (mentioned → review requested → assigned). **Hidden (n)** at the end of
the section lists hidden items with **Show**. Hidden items are a local,
per-gateway preference capped at 300.

Opening Tasks verifies Kanban creation, assignment, and board options after binding the
gateway, using a dedicated check independent of the broader capability sweep.
The Tasks refresh action retries that check.
If creation is unavailable, the To plan subtitle and each disabled Create
task button explain the relevant blocker.

A task created from a tool shows the tool's logo and reference as a pill after
its title (`compaliance#1`, `PROJ-123`). Suggestion rows carry the same source pill.
An existing task with a legacy `Source:` / `Status:` header shows its saved
snapshot separately from a checked value or a Kanban note. Source reads never
rewrite the task description or move the task. When
the saved status is done and the task is not, a non-GitHub legacy row can offer
**Mark done**, with a reminder to check the source first; imported GitHub prose
does not enable it. The Bot control names Assign, Reassign or Start rather than
relying on hover to disclose its action.

A task planned from the Tasks page without a Bot is parked: created Blocked with no assignee, and labelled **Not
started** in metadata ink with a tooltip. Hermes gives unassigned Ready tasks to
`kanban.default_assignee` and starts them, and Triage tasks may be
auto-decomposed; the dispatcher does not pick up the parked Blocked task. Assigning a Bot to a
parked task unblocks it, which is the request to start.

The header pairs **Sources** and **New task** at the compact button height.
The icon-only **Sources** button shows five compact, workspace-scaled provider marks.
Unconfigured or inactive marks are desaturated and dimmed without disabling
the button. Refresh remains a quiet icon-only action. A warning dot marks
source read problems. The popover uses 24pt inline buttons and compact provider labels.
The GitHub switch is on by default and kept per gateway. The row
names the source, so the switch has an accessibility label but no separate
visible label, leaving room for account details. Refresh is available while GitHub is on;
it is disabled while loading and becomes Retry beside a failure. Jira Cloud,
Asana, ClickUp and GitLab.com offer browser sign-in when the HTTPS sign-in
service is configured. Pending browser consent keeps a Cancel sign-in action
on the same row. The account menu holds Sign in again and Use API token.
Connected accounts show a separate outlined **Disconnect** button with
destructive ink. Disconnect clears both the saved credential for this account
and any session-only override. A failed removal leaves the account connected
and explains how to retry. Use API token closes Sources and opens a workspace-owned
modal whose drafts survive switching apps and are discarded on dismissal or account
scope change. Update token restores the saved account details without
displaying the token. Leaving the token field blank keeps the saved one.
Jira uses one account and token for the entered Cloud sites. A scoped token
requires the Cloud ID for each site. Builds without an OAuth service offer
the secure token form only.
Credentials are validated by a read before saving to this Mac's Keychain,
scoped to the gateway and profile, and never travel through Hermes. Refreshing
does not open a system password prompt. If access is blocked, the affected
source offers **Unlock token** to retry with macOS Keychain authorization. Sources
fetch incomplete work assigned to the account on entry, at
five-minute intervals while visible, and on refresh. Each source retains the
last successful read on failure and reports source health separately. Suggestion
rows show the provider's status in a pill beside the source reference. Jira and
ClickUp use the reported workflow name, Asana uses an unambiguous project section
or completion state, and GitLab shows its issue state. These are read-only
labels, separate from Kanban status. Non-GitHub suggestions stay ungrouped by
Hermes project and their titles open at the provider. Tasks does not read or
control scheduled jobs.
GitHub uses this Mac's sign-in, but project paths belong to the gateway. Herm
reads `origin` over the gateway's `shell.exec` for remote, SSH and cloud projects;
projects it can't read stay unmatched.

The task inspector’s Edit task, Attach to chat, and Move to actions share
the compact button size, including workspace scaling. The action row wraps
on narrow inspectors.
Attachment names open a resizable preview sheet. Markdown and text render in a
scrolling reader; local files of other types use the native file preview. Missing
or unsupported files show an unavailable state.

The task inspector is the Kanban inspector, shared by Tasks and the board, so
both show the same panel. The header holds the title, the monospaced task ID
with a copy button, an actions menu and close. The Overview tab reads top to
bottom in the order a person decides: status, priority, Bot and model pills; one
next-step row (Unblock for blocked work, Assign a Bot for work without an
owner, Mark done for running or review work; Comment is beside it); why it is
blocked; the worker's outcome or latest result; last failure; a Details list
(project, branch, step, workflow, created by and when, started, finished,
workspace, session, skills); dependencies as Waits on and Unblocks rows that
open the other task; the description; attachments. Details rows appear only for
values Hermes returned, never as empty placeholders. The Activity tab leads with
a comment field, then the merged timeline and run history.

The actions menu is never empty. It groups status changes (Mark done, Block,
Unblock, Archive), edits that fit the lane (Add comment, Assign or Reassign,
Promote, Schedule, Reclaim from worker), manual moves (Triage, Todo, Ready),
then utilities: Open chat session, Reveal and Copy workspace, Copy branch, Copy
task ID and Refresh details. Hermes commands are enabled by one parallel help
probe per sweep; a loaded board also enables them, so a slow probe cannot leave
the menu bare.

### Bots

**Agent faces.** In All agents, roster rows and connected peers always show the built-in Herm face. Use the profile’s Agent appearance override or the selected default, even when the gateway has a saved image. Keep uploads intact.

**Shared workspaces.** In All agents, “Who shares this agent’s workspaces?” is answered by expanding a profile in its gateway roster. The highlighted row anchors the portrait and a branching map beside it, stacked below at narrow widths. A folder uses the reported section ID; a saved group uses local profile memberships from that gateway’s loaded rooms. For example, selecting Finch under Studio follows the branch to Finch’s profile without opening a chat. Select the expanded row to return to the compact roster; the chat button opens the agent’s main chat directly. Keyboard and VoiceOver use the same buttons. Neither shared membership nor gateway proximity implies delegation. Only visible peers appear. Without links, keep the profile, model, capability and recent-session evidence and point to Groups for updated membership. Stale rosters mark the portrait not current; empty rosters offer filter clearing or refresh without inventing counts.

The Agents grid’s profile button opens a read-only portrait without switching chats.
Keep identity, enabled capabilities and the recent session on the card’s gateway.
Only a current live-session report establishes busy or idle, never a recent timestamp.

Chats owns the only conversation sidebar. Under search, show **Needs you** only for actionable sessions across agents in the current gateway scope. Use the warning token only for the count. Keep the disclosure and All agents scope muted. Align request titles with session titles and show the reason before the small agent avatar and name on the second line. Open the exact owning session. The roster is separate from the scope picker: All agents shows **Agents**, while a single profile keeps its main chat shortcut. The plus action starts a separate session. Keep folders and picker ordering on their owning gateway. Show group chats alongside agents and match scoped rooms by local membership, not remote handles. Never auto-open an agent when the roster refreshes.

In Groups, All gateways shows a collapsible heading for every gateway, including
those with no rooms. Search expands the results without changing saved disclosure
choices. Refresh each visible gateway’s group inventory independently of the
agent roster, on connection and every 15 seconds while visible. Keep saved rooms
available with a stale notice on disconnect. Show a zero count only after a
successful read. If the connected profile lists no rooms, check the default
profile on that gateway. Route subsequent room reads and actions to the profile
that listed the room. A room opens on its owning gateway even when room IDs match.
Open the transcript at the newest message unless a specific event was requested.
Keep the current reading position when replies arrive while reading older messages.

New Group Chat lists members under their gateway names and labels the room
owner. Mixed groups include a bot on the owner gateway. Check the owner and
each remote bot’s RoomLink capabilities before creating the room. Keep the draft
and show the affected gateway and the setup step it needs if a check fails. Remote member avatars must
never resolve through a matching profile ID on the owner. The API server
prerequisite offers the same API server editor as Gateway settings, on the
gateway that reported it. Closing that editor reruns the check without
discarding the room name or selected members.

When remote-bot setup fails after group creation, the New Group sheet identifies
the existing room and confirmed progress. Retry Setup resumes unfinished seats;
closing the sheet leaves the room and confirmed registrations intact.
Group activity uses stored tool identities so replayed history keeps the existing
tool rows and their interaction state. Member activity updates leave earlier replies visible.

The Bots destination is a Messenger-style page: the icon rail, a 360pt bot
list, and the open chat: a bot's main chat (its canonical Bot Chat) with bot
mode on, or a group room. It has no session sections and no inspector. The list
mounts rows on demand and observes room list and preview changes. A group room
uses measured message rows to preserve the reading position. Split panes and pop-outs
reading the same room share its thread index and live refresh. Sidebar avatars
update when the set of replying members changes. The last visible reader stops
live refresh and releases the loaded history, thread projections and image
previews. Bot rows show “No message yet” in the
usual preview line when the main chat has no message preview.
The sidebar's “No Bots” empty state uses a 12pt horizontal inset so longer
gateway diagnostics wrap inside the sidebar gutter.
Bot rows use the background fill for selection and keyboard focus. Chat rows show unread
reply counts, loading, and any approval or clarification reported for that chat.
Group unread counts reflect member replies. A room read that cannot confirm the count
shows its unavailable state.
Opening a bot with no canonical conversation creates its hidden Bot Chat on its
own gateway so the user can send the first message from the ordinary composer.
The empty transcript shows “No messages yet”. No greeting is sent on open.
A failed open of a known conversation remains a
load error and does not silently create a replacement.

The header shows only the title; a search field above the list filters bots and
rooms by name without changing the open chat. A + menu beside the search
offers New Bot (when Hermes can create profiles), New Group Chat (when Hermes
exposes its room driver; it stays a modal) and New Folder. New Bot replaces the
chat area with a centered form under a "New Bot" toolbar title: a 96pt live face
preview that follows the name, Name (slugged into the Hermes profile id, shown
as "Profile: …" when it differs), an optional Role (the profile title) and
"What should this bot help with?" (the description), the shared model card and
an Advanced disclosure (Clone from, Start without bundled skills). The model card
(`BotModelCard`) is one `.dockCard` used by New Bot and Edit Bot alike: a Primary
row whose single menu lists every model grouped under provider headers ("Hermes
default" leaves the profile's model unset when creating), then numbered Fallbacks
tried in order, each with a remove button, and an Add Fallback menu that hides
models already used. Edit Bot adds its reasoning and context limits as a footer
row of the same card and words its fields Role and "What should this bot help
with?" like New Bot. A picked model and fallbacks are applied after creation; an
expensive model asks Keep Default / Use This Model first, and if only those steps
fail, Create retries just them. A created profile whose role could not be confirmed
keeps the form open and retries only the role. An unconfirmed creation admission
cannot be submitted again from that draft; the user checks the roster first.
Create opens the new bot's main chat; Cancel, Escape, or
opening any row closes the form. The onboarding New Bot modal uses the same
fields in a scrolling body capped at 400pt so the header and footer never clip. Group rooms share the
list with bots and keep the group row (member avatars, unread, approval and
working marks, the more-actions menu); the whole list sorts by last activity,
newest first. If the group preview cannot load, the row keeps its existing
preview and retries on the next room-list refresh. The group composer keeps Stop accessible while a send is awaiting
admission or the room is working; Hermes remains authoritative about the outcome.
The group editor and its placeholder share the same top inset. The editor
reserves its minimum height for an empty draft and grows for multiline text.
Group transcripts mount each message with its receipts and discussion summary as it comes into view.
They keep in-view messages visible during updates and follow new
replies while the reader is at the bottom.
Scrolling up keeps the reader's position and shows the shared floating
Scroll to bottom control above the composer. Its count reflects new member
replies in the selected thread and clears when the reader returns to the latest.

Folders are Hermes Agent Desktop's bot sections and hold bots and group rooms.
A bot's folder is written to its profile (`ui_meta['hermes-bots']` `sectionId`
and `sectionName`), so it matches Hermes Agent Desktop and other clients; a
section first seen on a bot appears as a folder here. Folder order, collapse
state and group-room placement stay local, as they do in Hermes Agent Desktop.
A move shows at once and drops back with a toast if Hermes rejects the write. They list above the top-level rows in the user's
order. Each is a flat sidebar group, not a card: a disclosure button and 12pt semibold name header
with a folder mark at the trailing edge (open while expanded; the count follows
the name when collapsed) that a more menu (Rename, New Folder, Delete Folder)
replaces on hover. Unfiled rows sit at the top level without an extra header. Clicking the header
collapses it; New Folder starts an inline rename. Drag a row onto a folder to file it,
onto the top-level area to take it out, and drag a folder header onto another
to place it before that one (or onto the top-level area to move it last). Rows
and folder headers show the grab cursor, and the drag card shows the bot's
avatar beside its name. Under a drag the target folder takes a selection
tint and lifts 2%, its icon opens and hops, and an empty one shows "Drop to
add"; a collapsed folder springs
open after 0.65s. A drop squashes the folder and lets it bounce back, the count
ticks, the row grows in from the header and flashes once. Reduce Motion keeps
only the tint. Moves, collapses and reorders use one 0.32s spring. Row menus offer Move to Folder and Remove
from Folder for keyboard users and bots without a main chat. Search flattens
folders so no match hides in a collapsed one. Deleting a folder returns its
items to the top level. In All Gateways, every gateway uses these folder
headers, row menus, and within-gateway drag targets.

On an animated avatar at least 20pt wide, a 180ms hover acknowledges the pointer
with a gesture matched to the current status. A busy bot peeks, a thinking bot
tilts and a bot awaiting approval nods. The response ends on its own while the
status artwork keeps running. Uploaded portraits share the motion. Sleepy,
offline and hidden bots skip it. Preserve the original hover target throughout.
Static tabs and pickers keep neutral thumbnails unless given an explicit status.
Group tabs resolve members on their owning gateway and use initials when a
remote member’s art is unavailable. Main chat tabs resolve by session and profile.

A deliberate 550ms hover on an idle, animated Herm face of at least 28pt
can trigger one slow turn in place. A started greeting finishes even if the pointer leaves. Hover greetings and both notch layouts
share one 2.2s vertical-axis turn. The body narrows slightly in profile,
front features disappear around the rim, and the shaded back comes into view.
Keep headwear upright, the tool ring centered and the hit area fixed. Preserve live status expressions and keep
uploaded images upright. Group rows reserve the actions slot while showing
the time. Long thread names use a tooltip so hovering cannot move other tabs.

Rows are compact. Each bot row shows a 38pt avatar whose face animates while the main chat
works (no spinner), the name, a small pill in 10pt medium type with the bot's role (its Hermes
title; no pill without one), the main chat's last-message time, and a one-line
preview ("No messages yet" when empty). Like the Sessions list, the list pauses
row hover while it scrolls. The avatar carries the Sessions list's
unread-reply count badge at its bottom-trailing corner while the row is not on
screen; opening the chat marks it read. Rows sort by main-chat activity, newest first; idle bots keep roster
order. The open bot takes the selected fill. On open, the page reopens the
room last opened here if it still exists, else keeps the open bot's chat, else
reopens the bot last opened on this page (a local
preference), else the default bot.
Working marks here follow only the main chat's live state. The Chats bot
switcher's working and done badges follow only the bot's other sessions and
workers, so main-chat work never appears there. Main chats themselves are
hidden from Chats Recents, Chats search, and the rail Chats badge; they open
only from the Bots page.
The Bots rail badge follows main chats, bot workers, and group rooms; the Chats
rail badge follows ordinary conversations. Concurrent activity can mark both.
Session identity is scoped to its owning gateway and profile.

Bot rail hover cards show a compact owning-gateway pill when multiple gateways
are registered, including when the rail is filtered to one gateway. In All gateways, a small desktop or globe badge beside each avatar identifies
the gateway type. Selecting a bot filters conversations while keeping the rail on All gateways. Choose All gateways again to clear the bot filter.

The side rail’s Bots shortcut uses the Phosphor robot without the mouth in both
rail states and opens the bot chats page. The vertical ellipsis
and right-click open the same bot row menu. Conversation and folder actions
appear alongside **Edit Profile…** and, for non-default profiles, **Delete Bot…**.
Edit opens the shared profile editor.
Delete requires verified Hermes profile-deletion support. Confirmation names
the bot, its gateway, and the profile data and active sessions affected.
Failures show a safe diagnostic and the list reconciles against Hermes.
Both actions follow the row’s owning gateway, including when two bots share
a profile ID. Manage routines in Automation.

On a bot's main chat, the toolbar ⋯ menu starts with Bot settings. It opens
the shared profile editor as a tab, with Save Changes in a footer bar that
reloads the profile after saving. The editor fills the available tab height,
with its form scrolling above the compact footer. The modal keeps a bounded
form height. The model card rows keep 10pt of vertical padding around the
complete row, including actions, clear of borders and dividers.

In conversations, the author header beside a bot reply uses a 32pt avatar (group
rooms too) and the Bots toolbar identity a 30pt one. Main bot chat toolbar avatars
animate their expressions without moving out of the title row. A gateway bot's main
chat uses the owning roster's avatar and display name in place of the canonical
session title, with the gateway pill beside it. Mention avatars inside
bubbles stay 16pt. A bot's name never appears without its avatar: rows, drag
cards, and bot choices in menus and pickers (18pt) all show it.

The composer’s bot picker shows display names while retaining
canonical profile IDs for selection and delivery.
When more than one gateway serves bots, the same picker labels each bot with its
gateway and keeps same-handle bots distinct. Pick the bot to address another
gateway explicitly. The composer shows the destination before sending. After
acceptance, the originating conversation shows the request, its destination,
and an Open Bot Chat link. With no open conversation, the composer holds the
confirmation instead. Replies on another gateway live in that Bot Chat, and
the receipt does not claim the Bot finished. The cross-gateway request carries only the
typed text, not the originating transcript, attachments, or quotes.

Recognized bot mentions show their pill and body inside the sent bubble on the
first layout, whether selected from the picker or typed manually. History uses
the current bot roster to recognize mentions. Unknown handles and mentions inside
code or links stay plain. Draft restoration and queue editing retain explicit
selections; deleting a handle clears its selection. Native text measurement must
preserve the displayed wrapping width and leave frame sizing to SwiftUI.

Single-bot mentions eligible for direct delivery, including mentions after words
such as “hey”, submit a user turn to the recipient’s profile-scoped canonical Bot
Chat. Confirm its session and profile before sending; a busy or unconfirmed
recipient fails visibly. On the same gateway, only the confirmed recipient’s stream supplies its reply
in the originating conversation, without navigating away from it. Queued mentions
retain the recipient selected at submission and cannot steer the current bot.
Unsupported selected-bot payloads keep the draft and explain the text-only,
single-recipient requirement, including in Bot Chats.

Navigation cancels only mentions whose submission has not started. Submitted
mentions retain their origin and recipient session identities while another chat
is open. Returning restores the request and the pending bot bubble; completion
updates the originating activity even while it is hidden, and the saved reply
rehydrates with its bot name and avatar attribution. The recipient’s canonical
Bot Chat is persistent and hidden from the regular session list by Hermes;
opening its bot on the Bots page reaches that same conversation.
Reselecting a healthy Bot Chat with the same confirmed session pointer on the
same uninterrupted connection leaves its transcript, draft and live turn in
place. After a reconnect, the next selection reloads. Retry and Refresh still
reload.

The existing replying huddle shows the mentioned bot’s latest reported activity
below its elapsed time. When a plain message starts a foreground turn, pending mentioned bots
join the session bot side by side in the streaming huddle. Each bot appears once
and stays visible while its work is active. A mentioned bot’s reply appears directly under its request, including after quitting Herm and reopening the session. Replies with identical text keep their individual bot attribution.
Exact recipient-session events supply thinking, tool
titles, responding and approval/question waits; raw reasoning and tool output
never enter this caption. Navigation retains that disposable projection and
completion removes it. Ordinary handoffs keep their existing partner captions.

Native typing supersedes queued completion caret moves in the shared composer,
including chats open in an inspector tab. Redraws must not restore a selection from before the edit.

Forward to bot uses the shared destination menu (`ChatDestinationRows`), then opens the chosen
chat as an inspector tab beside the current one with the message staged as a removable chip.
The tab shows the bot's avatar in place of the chat glyph, like a split tab.
The tab is a full chat: the note is its composer draft, and nothing is sent until the user sends.
The note leads the prompt and the forwarded message follows; a slash command takes both as its
argument. Forwarding again to the same chat adds a chip to its open tab and keeps the draft. A chat
already open in the main view, a column or its own window is used there instead of loading twice.
Closing the tab drops its unsent draft and never stops or deletes the conversation. Quick chat, the
Office panel and the pull request chat have no tabs beside them, so there the chat opens in the main view.

**Herm Faces.** The vertical ellipsis beside Bots search opens Generate Herm Faces
for the gateway shown in the menu. Each PNG uses the bot's own Agent appearance,
else the selected default, and still animates live in any appearance. Wave and Plush faces without a saved accessory choice
show an accessory seeded by profile ID immediately, without regenerating the image
or writing profile metadata on startup. Include Accessories starts checked and uses
each bot’s saved accessory in Wave and Plush PNGs. For bots without a saved choice,
generation assigns an accessory seeded by profile ID and saves it to the profile.
An explicit None stays plain. Turning Include Accessories off generates a base
face and hides accessories on the affected live faces. Generating with it on
restores the saved choices. Both generated
variants are recognized as live Herm Faces. Fill Missing saves avatars for bots
without one. Regenerate All confirms before replacing all avatars, including uploads.
The ellipsis shows progress while the operation runs. Bots without uploaded art draw a seeded face (`HermFace.swift`)
in a 100-unit box. The profile ID picks one of nine rounded silhouettes, including a
capsule, a soft triangle, and a rounded hexagon, plus ten hue
palettes, four eye styles, and a resting lean. In Edit Profile, the Herm Face
accessory picker previews None, Beret, Round glasses, Bow tie, Headphones,
Beanie, Sunglasses, or Scarf. All accessories use black with neutral shading
across skins. Adding choices does not change seeded defaults.
Save Changes stores the choice in the profile’s roster metadata.
Custom appearance on this Mac starts from the shared settings and saves an
independent copy by profile ID after a successful edit. Turning it off and
saving restores the shared appearance. Wave and Plush show profile accessories.
Blink hides them and preserves the saved choice. The Name field
sets the display name in Herm without changing the Hermes profile ID or existing
chats. The centered avatar and accessory preview is the first control in Identity.
Typing a name reshapes the live Herm Face preview. Saving uses the same seed in
the conversation list and notch. Clearing the field restores the Hermes name and
original face seed. A custom
image keeps its existing artwork and hides the Herm Face accessory picker.
Live faces keep their silhouette. Eyes move first. The head follows after a short delay,
turning the face and glasses around the body while headwear shifts slightly.
Thinking looks up, tools scan sideways and listening leans in. Replying gives
two nods with a softer second beat. Approval looks toward the badge, clarification
tilts from side to side, handoffs follow the passing dot and compression squints
and rebounds with the chevrons. Working gestures change each axis by at most 2% for a soft
landing. On the shared face clock, berets
rock, beanie poms rebound, round glasses nudge up, shades dip and catch light,
bow ties flutter, headphone pads pulse, and scarf tails swing. The preview
crossfades and scales when its choice changes. Reduce Motion suppresses these
effects. Office robots use the face color as their accent. Live full-color faces use an approved fill
from the seeded face palette. The notch status and preview resolve the same gateway-owned
bot and avatar bytes as the conversation list. Each `BotMood` maps to something Hermes or
Herm actually knows: tool (busy or `working`), clarify (`waiting`), queued,
done, failed, stopped (canceled), voice listening/thinking/replying, sleepy
(hidden) and happy (hover). Live session asks override the busy face through
`BotMood(ask:compacting:)`: approval, then clarify (sidebar Bot rows, notch
rows, the streaming reply), then compressing while Hermes compacts the open
session. Effects use theme tokens only: accent rings, dots
and waves for activity; warning, destructive, success and metadata badges for
outcomes. Badge glyphs drop below 24pt. Live face canvases observe the shared theme store and redraw on skin changes;
gallery faces retain their explicit preview skin. Skins set the tone (hue; gray on E-Ink
and Monochrome; accent on Terminal and HUD) and ink outlines (Cartoon,
Brutalist, E-Ink). Glass adds sheen and rim light. Clay adds soft shading and
fleece texture at readable sizes. Saved PNGs remain skin-neutral. Only moving states run a clock. Bot status
motion works in every skin and pauses under Reduce Motion, when hidden, or
while resizing. The PNG saved to Hermes is the still, skin-neutral
idle face. Regenerate All re-renders it for every Bot. Herm recognizes earlier
matte and glossy saves and draws them live in the current style. The legacy blob renderer stays only to recognize older saves. Group chat stacks place faces
side by side with no cut-out border.
While members reply, the group transcript ends with one reply stage (`GroupReplyStage`) rather than a
row per member: 28pt live faces side by side (up to four, then a `+N` chip) that think, use a tool,
wait on approval or doze (sleepy) once a turn has made no progress for 120s; "Ada and Bo are replying"
(three or more collapse to "Ada, Bo and N others"); and the chatter ribbon (`GroupChatterRibbon`),
word-shaped capsules in the writers' identity fills that type in over a 2.4s cycle with a caret, in
place of loading dots. A metadata line adds "↳ replying to X" for a later-round turn, the lead's
handoff ("Ada gave this to Bo") from `room.assignment` / `room.routed`, "Using tool", and "Round 2 of
3" from `max_rounds`. Queued members sit after an arrow as dimmed 20pt faces ("up next"); with nobody
writing they lead the stage. A stalled stage says "has gone quiet" and offers a compact Stop action.
Its progress indicator uses the label’s space while the stop request is pending. One
`DockBotFrameClock` drives every stage face and the ribbon, and only while someone is writing; text
lives in an `Equatable` caption so frames never re-lay it out. There is no elapsed "Running for"
timer or live tool rows. Who is replying comes from `groups.state` `driver_status.member_activity`,
falling back to open `turn.started` log rows on gateways that don't report it.
Header faces (`GroupHeaderFace`) show each member's live mood anywhere in the room: approval,
sleepy (stalled), tool or thinking, queued, offline (RoomLink `peer_routes` not ready). Live
expressions keep the faces centered on the same row while members reply. Faces use
28×44pt slots with 4pt gaps so each animation is visible without enlarging the toolbar.
Narrow toolbars shorten or hide the activity subtitle before compressing the room name.
Faces hop when that member's reply lands and turn attentive (listening) when the draft would reach them (`@handle`,
`@all`, or no mention: everyone, or the lead in lead routing), and doze after 15 minutes of quiet.
Clicking a face jumps to its last reply (thread switch, scroll, brief accent highlight); hovering
450ms opens a member popover with identity, description, model and live state.
The latest reply preview groups its timestamp and readable excerpt with a
single-line Jump to reply link. Mention is the primary footer action, with
Message beside it when the bot has a chat. Dragging a face into the composer inserts
`@handle`. A landing reply's row face shows done for 1.6s. Failed rows show the member's failed face.
Under a finished message, `GroupRoundFooter` sits between hairlines: who passed (dimmed 14pt faces),
"3 replied · 1 passed · 14s", a round-cap pill, and Continue (`groups.continue`) while Hermes'
paused-discussion rule allows it. It shows only for a pass, a cap or more than one participant.
The room index prepares large transcript updates off the UI thread and keeps
thread rows current as replies arrive.
Read receipts (`GroupReadReceiptRow`, 14pt faces, "Seen by …") sit under the last row each member's
turn had seen (`seen_through_seq`), unless that member replied after it. Thread chips show the faces
working in that thread or an unread dot. Sidebar group tiles animate only the faces replying in an
open room. The `@` list shows each member's live state and face. An empty room shows `GroupWelcome`:
faces wave in turn and each handle is a chip that starts a mention. A member reply that lands while
its room is not on screen in an active Herm posts a notification titled "Name in Room" with the
member's face attached; clicking it opens the room at that message. All motion follows
`DockMotion.isEnabled`; under Reduce Motion faces hold still and rows appear without movement.
An idle group composer uses the shared Apple Intelligence follow-up and Tab hint. Predictions read only the selected thread. Changing rooms or threads hides the previous suggestion, and repeated suggestions are suppressed per thread. The mention hint fills the same slot when there’s no suggestion.

Group chat action errors use toast notifications without an inline error row above the composer. The group composer reuses the main chat composer chrome (`composerCard`, `composerTray`, `composerColumn`, `ComposerFolderBarSlot`, `ComposerControlLabel`, `ComposerSubmitLabel`), so its input sits at the same position and size as a session composer. When `groups.capabilities` lists `groups.attachment.upload`, the **+** popover adds Files and Images, and files dropped or pasted onto the editor upload through the same `ComposerInputEditor(onDropFiles:)` path as sessions; uploaded files show as removable chips above the controls (Send waits for uploads), and sent messages use the main chat's user-message chrome (`UserMessageImages`, `UserMessageAttachmentRow`, `.userMessageBubble()`): images read back with `groups.attachment.download` sit above the bubble and open the image preview, other files (and images Hermes refuses) are named rows inside it, and a timestamp and copy action sit underneath. Group actions (thread, Edit Group…, Disband…) sit at the trailing edge of the toolbar, including in a tab column where the tab row carries them. Edit Group uses Save for in-place changes and preserves the room and its history. The member checklist is enabled for idle rooms with local members when the gateway advertises `groups.members.update` and supplies a roster revision. Supported edits keep the existing identities of retained members. When a send with attachments is accepted, its text and attachment chips clear before the next room refresh. Failed sends keep the draft, and acceptance preserves newer edits. In Bots, dropping a conversation onto a standalone group room or picking one from the inspector’s **Conversation** menu moves the room into the tab layout and opens the chosen conversation beside it. Bot, group and session rows in the sidebar take their insets and gaps from `DockSidebarListMetrics`, so the Bots list spaces rows exactly like Recents, including the shared `titleToPreview` gap between a row title and its last message. In Sessions, New chat is an icon button (tooltip "New chat") to the right of the search field, mirroring the Bots + menu.

Group member replies share the main chat’s completed reply body. Hermes media
deliveries show inline images or video previews and file actions for documents.
Click a local image to open the room’s image viewer. Files and edit previews from
tool history require a full match to the room reply. Local file actions require
a room gateway that shares this Mac’s filesystem and a confirmed local member.
Paths from elsewhere show as unavailable on this Mac.

The group composer's Files action is labeled **Attach File**. An open room rechecks its attachment capability after reconnecting, including while the Bots sidebar is hidden. Pasting a file or clipboard image when the gateway lacks attachment support reports an error without changing the draft. Clipboard images upload as PNG and use the same removable chips and error toasts as files.

Sent group messages appear in the conversation and list preview as Pending until confirmed. A failed send stays copyable with Send failed; an exact room-log match replaces the local message without a duplicate.

In the Sessions title strip, a vertical ellipsis beside the Chat tiles button
opens the Agent switcher layout menu. Mark the active choice in the
popover. **Agent rail** replaces the horizontal list or picker with a
scrollable 72pt avatar column between the main navigation rail and the session list.
Keep **All** above the scroll area when several bots are visible. Center the
label on a neutral avatar tile the same size as the bot avatars. Both use a
38pt base size inside the 52pt row target. The avatar list scrolls within the
available height with the scrollbar hidden. Hovering
over a bot shows a profile preview beside the rail. The bot's avatar, name,
and role form its header. A hairline separates the description when one is
set. Activity and unread badges use separate corners within each avatar
slot. The working Herm face's ring spins on its own layer without animating
the face or moving the row. Drag an avatar to reorder it using the same saved order as the picker.
Both layouts use the same edge scrolling. Hold the pointer near or past the top
or bottom of the avatar list during a drag to reach offscreen bots.
New Bot appears when creation is available. The layout choice persists locally.

### Conversation workspace

Show Turn summary only for changed files or a reported test result. Align its
details with the reply. Metadata and tool calls alone belong in the existing
footer and activity list. Do not infer tests from prose.

The clock in Find a message opens Time Machine. A dashed outline marks the
comparison baseline, a solid outline the current turn. Warnings mark failures. Scrub loaded, finished messages
in transcript order. The filmstrip uses recorded images or text and output excerpts.
Compare from here holds one message beside the selected chat, agents, tools, files
and outputs. Missing fields mean not recorded, not unchanged. Go to turn jumps by
the original message ID within its owning workspace. Failure traces distinguish
reported errors and explicit launch dependencies from possible explanations.
The review never runs commands, reloads file contents or reconstructs snapshots.

Image-only attachments offer editable prompts, never automatic analysis. Show the active provider’s rate-limit window and refresh time in the model menu, separate from context. Local queue rows explain gateway and approval waits. Bind approval previews to the original session, profile, request and generation. Recheck uncertain delivery before an explicit resend.

The context ring and static percentage use the reported window. At 80% add a Near limit warning. Keep compaction thresholds separate. The popover maps category and file estimates separately, with a keyboard source picker and the last 24 observed changes or compactions in this pane. Never infer a compaction from a decrease alone.

File delivery rows use a Download icon and keep Open and Open diff labeled.

Number local follow-ups in send order. Drag previews an insertion gap; only
drop changes order. Edit in composer moves the item and its attachments out of the
queue and into the draft, then focuses it; sending adds it to the end. Edit last queued
(⌥⌘↑) requires an unselected caret at the start, outside composition and
completion. Pause and Resume affect only local items in this conversation.
Show remotely accepted work separately. The send menu and accessible name
describe the next action, never an anticipated delivery receipt.

Keep editable restores a converted paste of at most 128 KiB at its original
caret if the draft is unchanged. Show original locates a unique quote in the
loaded message; the reply note belongs to the outgoing text. Recalled live
prompts offer text snippets and images separately. Never reopen files from
history. A thumbnail stack expands in selection order; preparation status
does not depend on its animation. A pasted local saved-prompt reference
previews the destination and text before insertion. Clarification card
answers belong to the current question, not the ordinary draft.

Chat search offers Has draft and Queue paused for loaded sessions on the
selected gateways. Keep recent rows in place under the pointer while unread
state changes. Branch in split opens beside the parent, or as a tab at the
column limit. The child links back to the source message.

Preview navigator events before jumping. Fold related messages from a user
turn up to a long gap, failure, system notice or live answer. Expand at the
anchor and reveal hidden jump targets. Use the response outline and Back
for headings within an answer. Compare only observed saved versions with
the same stored message identity. Briefly emphasize changed streaming text
without requesting a scroll. Respect Reduce Motion. Group repeated completed
steps in the activity ribbon, keep failures visible and expand for the trace.
Evidence links expose their destination on hover and keyboard focus.

Hermes connection, MCP setup, and catalog install cards appear at the transcript tail while their operation is open. Restore pending operations from the owning session and accept newer snapshots for the same operation. Browser authorization opens only from a card action. Use the same callout, status capsule, and action footer as approval and clarification cards. Name the app in the title for a single sign-in. Show the proposed action and target under the setup header for MCP and catalog requests. Setup choices use the same outlined rows as clarification choices, and decision buttons stack when the pane is narrow. Keep the command or server host visible for review, place supporting diagnostics under Technical details, and keep labels visible above secure fields as the user types. Saved tool results use compact read-only cards alongside the turn’s activity. Add the shared micro spacing above and below each saved tool result. Guided setup uses the same callout treatment, including a skip action when a Hermes Desktop preset or tour needs a different host.

A pasted image appears in the attachment tray while Herm prepares the file.
Send waits for that file. In a group, one press waits for the room’s uploads
in selection order. If preparation fails or the draft changes before the
uploads finish, keep the draft for review.

During a window or divider drag, the composer keeps its measured height. When
the drag ends, it measures the draft at the settled width. Native typing still
updates height immediately.

The existing connection indicator shows network loss independently of gateway
reachability. Offline remote chats keep the editor and draft available while
Send is unavailable. On reconnect, paused queued messages require an explicit
send. Local loopback connections keep their normal behavior.

When the session list is open beside the conversation, a 1pt themed divider
runs from below the title row to the bottom of the panes. Drag it to resize the list.

An external project link creates the scoped session before placing its text in
an isolated, editable draft. Outgoing and project scratch drafts remain intact;
lookup and creation failures use the existing error surface. Opening a stored
chat from a link pauses its queued messages until the user sends them.

Terminal uses the single-rule composer and places a `>_` shell prompt mark in
the existing editor gutter. The mint mark brightens when the editor has keyboard
focus. The text inset, caret, and composer footprint stay in place.

Markdown links to absolute file paths show the destination’s file-type icon
beside the author’s label. Clicking opens the file in the owning chat’s inspector.

When a pane switches conversations, reuse its native scroll view. Replace its
session-scoped rows and restore the saved reading position or live tail after
the new layout is ready. Geometry changes while it lands do not count as reading.
If the unread boundary needs an older-history read, show the confirmed
transcript while it runs. A newer reply does not erase the opening unread marker.
Honor an explicit jump as soon as its target row loads, even while the unread
search continues. Land on the marker only if the reader has not chosen a different position.
Prepare nearby file-change summaries with the transcript window. Keep an
already-prepared summary stable while its message and turn activity are unchanged.
An opening chat preview includes recent Bot replies, including late replies to
older requests. Prepare that preview in the background and let the saved
transcript appear while new replies finish preparing. Kanban task references
are used for attribution. Actual task notices appear as cards in the chat.
Reopen archived Bot replies as the reader scrolls back. They keep the same
message identity when the chat releases older rows from memory.

While scrolling a split chat window, keep already-visible live reply text stable
across its panes and catch up to the latest text when scrolling settles. First
text, reply completion, and status animations remain visible. Separate windows
keep receiving live text updates. When the last viewer leaves, defer Markdown
layout until a viewer returns. A completed reply remains available in full.

With Chats collapsed and the inspector open, pane widths follow window resizing
without revisiting the workspace root for every minimum-width change.
Once the split has assigned widths, position its panes from those widths
without asking transcript or inspector content for an intrinsic width.
The desktop window minimum is 900 points multiplied by the workspace window
scale; checking lower shell widths requires a resizable host that permits them.

Gateway chats use the shared Chats navigation to switch gateways. Their toolbar
uses the same session rail, Conversation actions menu, and inspector toggle as
the main chat. Actions read the selected conversation's gateway. Project
choices come from that gateway. The remote rail omits Mac Git, GitHub, local
plan files and locally scoped checkpoint or process controls.

Stored transcript images retain their place above the message while a thumbnail
loads. Open image preview fetches a larger representation on demand. A missing
source stays in the same attachment slot and is labeled unavailable.
Standalone HTML MEDIA deliveries retain the complete local path, including spaces;
missing local files remain unavailable.

Local image attachments open the same session inspector file tab from the image
and its Open action. The image viewer offers keyboard-accessible zoom controls
and scrolls in both directions when enlarged. Double-clicking the image zooms to
200% at the pointer, or back to fit when enlarged. Dragging an enlarged image
pans it, with open- and closed-hand cursors.

Refreshing or recovering a transcript preserves Hermes' saved row order. Locally
retained prompts use saved timestamps to recover their place, without treating
placement as delivery confirmation. A prompt still queued at the gateway stays
after the current live reply. For background sends without a prior row ID,
match the submitted text to an unclaimed user row with a Hermes timestamp at
or after the send. A row still marked queued can represent the pending bubble
but cannot confirm delivery.

`ProviderLabel` pairs the name with its shared provider mark immediately on the
left. It supplies the same unboxed mark to compact transcript metadata, menus,
settings, and usage. Each named provider gets its own mark in a multi-provider
row. The accessible label comes from the provider text.

Completed assistant replies show the provider and model from their Hermes turn
receipt when the gateway supplies it. A stored transcript row with a known
identity can retain that label in the in-memory transcript cache. When there
is no matching receipt or cached attribution, the footer omits the provider.

A chat scrolling toward its oldest buffered rows requests stored history ahead
of the reveal threshold. During a scroll, Herm starts adding prepared rows
up to two and a half screens ahead, at most two per update. At the edge or
after motion stops, it can add up to four. Each update preserves the reading
position. When every visible reader of a chat returns to its live tail,
older loaded pages can be released and fetched again.
The same rule applies to history accumulated during a long visit. Herm verifies
a recoverable stored boundary first and keeps any unconfirmed messages in place.

When a conversation is loading, the shared loading mark appears above the status
text. The collapsed review chat places the small mark beside the text.

If runtime resume times out but stored history is readable, keep the normal
transcript and scrolling, with the existing Retry action. Responding and other
runtime actions stay disabled until resume succeeds. The session list keeps its
own loading and availability state.

The send arrow folds into a square in the same button when its action changes to Stop. Thinking uses a three-bead relay, and live compaction folds the outer two lines into the middle line. Both use native layers and retain static marks when motion is paused. The shared progress meter interpolates its filled path inside a fixed track.

Stop uses its existing control slot to show progress and stays available during
model setting changes. A refused or unconfirmed stop leaves the reply visible
and puts the error in the composer’s request feedback. Stop parks local follow-ups
across automatic refreshes and when reopening the chat. A new send or Send Now
can explicitly resume the queue.
On resume, match the running prompt against the restored user message after
removing internal instructions and extracting image references. Show the prompt
and its images once, even when the reply is still streaming.
When Hermes reports a running turn, the composer exposes Stop even before reply
text arrives. The composer offers Refresh when a transcript load fails or
automatic replay leaves missed conversation updates. Show progress in the
same button while reloading and hide the action when the transcript recovers.
Open remote conversations refresh in place after a verified reconnect or an
unrecoverable replay gap. Recovery follows the selected session in each pane
and pop-out and preserves its composer draft. If it fails, the existing
Refresh action remains available.
The Conversation actions menu always shows **Refresh conversation** for the
chat in its pane on every gateway. Disable it when there is no session or a
reload, Stop, or Resume is in progress.
A reported lost turn shows **Chat paused** and the waiting
message count in the composer tray. **Resume chat…** reveals a confirmation
in the tray that distinguishes the previous reply, which won’t retry, from
waiting messages that may start. The row shows **Resuming…** through the
following conversation reload.

A user-message reaction sits at the top-leading corner of the bubble, or of the image group when present. It grows from the corner touching the message content, and later emoji changes briefly compress the pill around that point. The assistant footer uses its leading corner.

The composer names a conversation's reported model as soon as it is available,
independently of catalog loading. A reported name alone does not imply a provider route.
The chip shows the thinking level supplied by the session resume response or its
scoped settings read while the transcript and model catalog load. Level choices
wait for the catalog, and changing the level requires transcript confirmation.
When Fast is confirmed, the chip shows an accent-tinted lightning icon with a
faint pulse. The icon stays visible at rest with Reduce Motion or in a motion-free skin.
New chats prefill the last composer model and thinking choices for the active
profile. The session-create request applies choices that the profile's current
catalog supports. Existing chats continue to show their Hermes session settings.

Reserve the session rail's actual width in both density settings, including for the
transcript, composer, welcome and floating controls; density only tightens visual spacing.

Remove the approval card from the conversation as soon as Hermes confirms a decision, whichever surface answered it. Pending and uncertain responses stay in the same card with explicit recovery. The record is process-local and does not alter transcript history.
Approvals, clarification questions, and secure input requests appear only in
the owning conversation, including a Bot's main chat. The confirmed runtime
and stored IDs identify the same chat. A blank conversation never shows
another session's request. Reopening a local or remote chat restores requests Hermes
still reports as pending. Answers to gateway-owned prompts use the requesting session,
profile, prompt ID, and execution generation.
Before answering an approval translated by an SSH relay or issued with a turn
generation, Herm verifies the exact pending prompt on the owning profile. A
prompt already closed by Hermes clears without submitting a decision.
A clarification whose turn has ended closes with a short note and the conversation
reloads; it is never offered again. A failed answer that can be retried leaves the
card open, removes its unsent row, and returns typed text to the composer.
The clarification question keeps its transcript position above the answer. When
the same turn streams the same question again, its existing row supplies the text
while subsequent tool activity and new reply text continue below the answer.
When a chat reopens, the saved clarification result supplies its question and
answer rows in order. A question already present in the transcript keeps its row.

Desktop controls share the composer tray background. Keep the gateway name on
one line with middle truncation and the full name in its tooltip. The monitor
button opens Agent screen in the focused chat’s inspector, even when a secondary
gateway is selected. Keep Use this Mac… and Stop Mac access labeled
in remote chats, with command details and approval actions below.
While Mac access is on, a quiet row under the gateway name shows a laptop icon, this
Mac's short name and an Asks every time pill. The profile, gateway and full hostname
stay in its tooltip.

The composer background-process tray uses a shared disclosure with a terminal icon,
separate running count or neutral Finished label, and the last running process's
output as a collapsed preview when available. Expanded rows keep state, command,
output and confirmed Stop actions distinct; narrow rows move the action below the
text. The bounded list retains the existing session-scoped process projection.

The composer quota indicator centers the selected provider’s mark inside the
remaining allowance ring. The ring has a 22pt outer diameter and shares the
compact composer action buttons’ hit area. The arc uses the shared quota colors: green above
20% remaining, amber above 10% through 20%, and red at 10% or less. At zero,
the ring shows an empty track. The tooltip and VoiceOver label include the
provider, window, and percentage.
It prefers a reported short window, then another specific window, then the overall
quota. For Hermes-pooled accounts it uses the account marked Active on the Quota page.
A gauge icon opens the provider list when a reading is unavailable or in a group chat,
where a room can use several providers.

The context usage ring shares the quota ring’s diameter and hit area. It centers
a stack icon and shows a loading indicator during compaction. It fills toward the
point where Hermes compacts, which can sit far below the model’s window, and falls
back to the window when that point is unknown. The percentage is available in the
details popover and VoiceOver label. The popover uses a fixed scrollable frame so its
placement stays stable as details load. It labels a start point derived from settings
as an estimate, lists measured tokens the category estimate misses as Not itemized,
and shows a last compaction only after a smaller reading confirms it.
The quota and context hit areas sit directly beside each other in the composer.

Session and group composer toolbars add the tight spacing token at both sides and
the micro token at the bottom inside the input card. Refresh uses the same compact
icon button face as Attach.

Unresolved user sends show status in their own metadata, not assistant content. Sending is in flight;
Accepted is not proof of storage; Queued is an explicit acknowledgment. A matching turn start, proven row
receipt, or conservative history match clears status without a permanent stored badge or read receipt.
A queued user message with a Hermes admission ID offers a trash action beside Copy.
Confirming deletion checks that admission, then asks Hermes to withdraw it. The button
shows progress in place. Remove the bubble only after Hermes confirms cancellation.
If the message already started, keep it in the transcript. Hermes may interrupt that
specific reply if the queue advances during deletion.
Delivery unconfirmed keeps a private local copy of the outgoing draft and its attachments, scoped to
the gateway, profile, and saved conversation. Restore it with the transcript after refresh or restart.
For remote chats, Herm checks recent history when a send is unconfirmed and when the gateway
reconnects. When Hermes explicitly refuses a send because the chat attachment is stale, Herm
resumes the saved conversation and retries once if it verifies the same live session.
The footer pairs a warning icon with Delivery unconfirmed. Shorten the label to Unconfirmed
when needed to fit one line. At narrower widths, move Check status and Resend together below
the full warning. Reserve the check link’s width
while checking. For these rows, show only the time on hover and the full timestamp in help.
Resend confirms the destination and duplicate risk, checks recent Hermes history, and reuses the
same bubble and attachments if delivery remains inconclusive and the conversation is idle.
Keep the existing composer draft intact. When initial preparation fails before submission, return
the outgoing draft to the owning composer when it is empty.
Every message footer is a `ConversationMessageFooter`, anchored to the side its bubble hugs: always-shown
actions sit on that side, status (Sending, Delivery unconfirmed, Steering, duration/tokens/model) beside them,
and the hover-only timestamp at the outer edge, so its hidden slot never opens a gap between visible items.
Text items are `ConversationMessageFooterMetrics.itemSpacing` (6pt) apart. User
message footers reserve the same 6pt gap before Copy. Adjacent icon buttons sit
flush, with their 24pt boxes insetting each glyph by 6pt.
Use `MessageActionButtonStyle` for direct and group chats so the full slot
stays clickable with a quiet hover fill. While transcript hit testing is suspended
during a scroll, newly mounted history rows may draw the same icons in the same
slots. Restore visible controls when the scroll settles and offscreen controls
as they enter view. Keep existing controls mounted and provide full controls
immediately for VoiceOver, Switch Control and Full Keyboard Access.
Composer tools share a 32pt target
and show a background on hover. Keep recording and stop states distinct.
Image, context and PDF attachments share one inset treatment and removal action.
Suggestions and the message navigator share the floating panel treatment.

Completed replies group delivered files and edit diff previews into one compact,
headerless file list. Exact matching paths share a row; uncertain matches remain
separate. Rows show type icons and filenames, delivered files offer Open and
Download. The file row reports the download result, and Show reveals the saved copy
in Finder. Preview line counts and disclosure chevrons open the supplied diff.
With several files, a small bar compares each preview's size with the largest one shown;
eight rows show before "Show more files".
Previews may omit changes,
so the card does not present their counts as complete working-tree totals.

The first message replaces the welcome with the transcript while the same composer
glides from its centered position to the bottom, decelerating into place. The welcome
fades in place rather than following it. Reduce Motion and motion-free skins skip motion.

- **⌘K** opens the existing Command Center action palette from the floating panel or companion window, whether or not the activity sidebar is mounted. The sidebar button uses the same presentation state. Stop and Focus Composer follow the selected chat tab and never fall back to a chat behind an unavailable tab. Gateway-specific commands use the selected chat’s gateway. Other actions use the sidebar’s existing handler when mounted; tab navigation and Restart Herm are deferred until it mounts when opened from another workspace surface, preserving its selection refresh and restart confirmation behavior. File, View, and Go menus use the command registry for Settings, palette, Back, and Forward shortcuts.

The session title uses the available header width before the flexible spacer;
toolbar actions remain visible and the title truncates when space is limited.

While composer dictation is recording, the input and toolbar give way to a compact
row with Cancel, a live microphone-level waveform, Stop, and Send. Cancel discards
only the current dictation and preserves the prior draft; Stop keeps the transcript
for editing; Send submits through the normal composer. The waveform reflects actual
input levels and the controls retain accessible labels and the active skin.
Sample the visible waveform ten times per second. Hiding the pane suspends
waveform drawing and leaves the microphone and transcription under user control.

On a return to a recently viewed conversation, select it with its cached transcript
in the same update, including across bots, split tabs, and detached windows. These
surfaces share the workspace's bounded in-memory cache keyed by backend, profile,
and saved session ID. Include saved bot replies in the cached tail before positioning
the viewport. Warm pinned and recent chats as soon as the recent list appears.
Keep visited chats ahead of speculative previews when warming a full cache.
Among speculative previews, prefer running chats, then pins and recent activity.
Prepare Markdown for recent replies while input is idle. Reopening a hidden
pane reuses unchanged rows and shows any edits made while the pane was hidden.
For long replies at the bottom, mount enough messages for the visible area
and one screen of scrollback. Verify the measured height before revealing the
transcript and expand the window if needed.
Give running chats first priority, including a bot’s main chat with a known session
ID. Show their available tail while Hermes confirms the turn and locates unread
messages. Preserve the reader’s position if they start scrolling during refresh.
Group chats can show up to 24 recent events from the sidebar or last visit
while the room loads. Keep previews separate from read markers and live activity.
On a first visit to an idle chat, a preloaded tail may appear immediately when the complete stored
page and the session's current activity show that the tail was already read.
Other cold opens wait for the initial reading position. Reuse the loaded history
for the unread divider when it covers the unread boundary. The session title uses
its existing slot for “Refreshing…”
or “Not current”; retry belongs in the conversation actions menu. Cached text
remains selectable and the draft editable, while session actions wait for a
confirmed fresh transcript. Session replacement and refresh retain the transcript
container and do not insert a status row above it.

#### Split session panes

The icon rail keeps the selected destination when the Chats list collapses.
Workspace overview opens from the rail’s destination menu and can be pinned to the
rail. Search comes first, then filters for state, host, project, mounted branch and
reported model. Open chats lead the list; loaded chats follow by gateway identity and
then by day, one line each with model and age, without transcript previews. The split
control replaces the age on the hovered row, or on every row once a split is started.
Layout actions stay together in the footer. Recent destinations keep their original gateway.
Keep the loaded inventory in column, gateway and newest-first order. Typing,
moving the cursor and dragging tiles reuse that order until the inventory changes.
Drag one tile onto another to compare them without acknowledging unread replies,
or select tiles in their menus and choose a fitting column diagram. Chat + tool
pairs the focused session with Timeline or Artifacts when space permits. Existing
splits offer numbered tab and column targets instead of replacing drafts.
Restore last layout resolves saved identities against loaded chats only, skipping
missing or detached chats. It restores no terminal and holds queued prompts.
The divider menu locks one reference width; the readable minimum wins on resize.
Double-click unlocks and equalizes. Inspector reflow preserves the visible row.

Chat can split into up to three equal, flat columns separated by 1pt themed dividers.
Every column is a tab group of sessions, and exactly one column is active. The
active column renders the main conversation with the full header (title and
menu); once it holds more than one tab, or whenever chat is split, its tab strip
(with close buttons) replaces the session title in that header. Inactive columns show only their tab strip in a
title row of the same height, fill and separator, over a live projection of
their selected tab, plus a "…" menu (Pin, Rename, Hide, Find) and a trailing
inspector toggle; each of those first makes
the column active. Tab strips take the header's spare width before its spacer,
so titles are not clipped. Selecting a tab switches
only that column. Clicking a column's inspector toggle makes it active and moves
the header there. In Chats, clicking a sidebar session already open in the current
layout reveals its tab in the strip and briefly highlights it like a message search
result. The active column, selected tabs and transcript positions stay in place. While
split, the inspector (one at a time, 360pt) sits directly beside the active
column instead of at the window's trailing edge, and follows the active column
when it changes. The docked inspector has a 1pt leading divider. The floating
inspector has a 1pt divider on each side. Focusing an already-loaded column keeps each
native transcript in place, including its reading position, live turn and draft. Unsent drafts
and attachments also stay with open tabs when switching tabs or moving between
Chats and Bots. Dragging a divider between chats reflows only its two neighbors.
Resizing the whole workspace staggers all visible columns. Each column settles
at the exact divider position on release. Search and session
controls follow the focused column. When the columns would drop below 280pt
with the inspector beside them, it floats over the columns next to the active one instead, so
columns keep their widths. The leftmost column carries the sidebar toggle and
history controls when the chat list is hidden. Tab titles truncate with an
ellipsis rather than collapsing to icons, and the selected tab keeps its title
longest. New tabs open beside the selected tab, and **Open in Split View**
opens its column beside the active column rather than at the far right; when
three columns are open it adds a tab to the active column. The inspector's **Open a
new tab** grid adds one **Conversation** card. It opens a small `DockMenu` with **Bot chat**, **Group chat** and
**Sessions**. Bot chat is a submenu with a search field on top; Bots show their avatars. Group chat lists
each room's name over its members' 16pt avatars in one row (side by side, not stacked). Sessions
opens a three-column grid of Bots (32pt avatar over the name, only Bots that have recent sessions, in
roster order); picking a Bot opens that Bot's sessions, merged from the all-profile scan and the
selected profile's fresher rows. The grid scrolls on its own at three and a half rows, so the half-shown row signals more. When the Bot roster is unavailable, Sessions lists every session
directly. Searchable menu lists (Bot chat, Sessions) use `DockMenuSearchList`: the search field stays pinned while only the rows scroll beneath it. Session lists show each session's short last-updated time
(20 at a time, most recent first; scrolling to the end reveals the next 20, and search matches every session). Picking one opens it in split view beside the active column and collapses the inspector, so the grid does not linger; the inspector toggle brings it back.
A split tab shows the avatar of the Bot its session belongs to (its Hermes profile), not the chat
glyph; a Bot's main chat also shows the Bot's name, and a group chat its members' avatars.
Split tabs hug their titles (up to 220pt, then truncate); when a column is
too narrow for its tabs, the strip scrolls sideways (keeping the selected tab in
view) rather than squeezing titles, and they show a Bot's avatar and name
for its main chat (never Hermes' canonical "Bot Chat" title). After the title,
each session tab shows the sidebar row's own status (`SidebarSessionStatusIndicator`,
resolved by `SidebarSessionStatusResolver` from the same snapshot): a spinner while
working, the approval, clarification or failure glyph, or the unread reply count.
When a standalone group chat covers an existing layout, treat the visible room as
one drop target. Dropping another group on the left adds a tab in the room's
column. Dropping on the right opens a column beside it. Show only **Add as tab**
in narrow layouts or when all three columns are occupied.

A group chat (dragged from the Bots page or picked from **Group chat**) opens as a
tab with the group glyph and renders the room's own `GroupChatView` with a slim bar
for its thread and room actions. It joins any column, the active one included: a
selected room tab there shows the room under the column's tab strip while the main
conversation waits unchanged behind its own tab, and the inspector hides until a
session tab is selected again. Room columns have no session menu or inspector
toggle, and a lone room tab keeps its column instead of collapsing the split. The Bots page splits
the same way: drag a Bot row (or use its **Open in Split View**) to open its main
chat beside the active one. There, the session menu omits Pin, Rename and Hide,
which apply to sessions rather than a Bot's main chat, and the session rail
starts hidden (Chats shows it by default). Chats and Bots each keep their own
split layout, restored when you switch back. Closing a column's last tab closes the column; a column that loses
its last session tab while active hands the header to its neighbor.

Drag a sidebar session row (open-hand cursor on hover, closed hand over the
drop area, an upright card preview inset from its bounds so its corners never clip) over the conversation workspace, or choose
**Open in Split View** from its menu. While a session is over the row, every
drop zone shows at once as a small solid `.dockHUDSurface` pill: **Add as tab**
centered in each column (the first column included) and **New column** at the
trailing edge while there is room (the trailing half of a single column, the
last quarter otherwise). Every zone mutes the transcript beneath it with the
opaque canvas at 80% (92% for the hovered zone, which also gets a dashed outline
and a larger pill), so the drop choices read clearly over any content. Hovering never resizes columns (re-laying out every transcript
on each frame of a back-and-forth drag stalls the app); the new column slides
in once, on drop (0.28s `DockMotion`; cross-fade only under Reduce Motion). Column widths are computed, never
intrinsic, so no column overflows the window. Columns start equal; dragging the
hairline between two columns (resize cursor, 9pt grab area) trades width between
just those two, each kept at least 280pt, and double-clicking it evens the
columns again. Drop zones follow the resized widths. Opening or closing a column
returns to equal widths.

When the inspector moves between a docked column and a floating overlay during
resize, it keeps the same view and its reading position.

Every session on screen in a column counts as active: the sidebar highlights
all of them, and clicking one activates its column instead of moving it.

Loading and unavailable states stay inside the column's content area. A
session is never shown twice: dropping a session that is already a tab selects
it, and a sidebar session that is not in any column replaces the active tab. Columns are hidden in the narrow layout and
outside Chat. They are disposable projections and are not restored after
relaunch.

The conversation workspace uses a stable cool-navy canvas in both fullscreen
and compact layouts, independent of the sidebar concept selector. Its header
is a single flat row.
The session identity gets the flexible header width and may wrap to two lines.
The header has no mode tabs: Talk, Pull requests and Issues open as inspector
tabs (see Empty session inspector). The actions menu holds session actions.
The composer reserves the worktree bar's full 32pt when no bar shows, and split
columns use the main conversation's metrics, so every column's input sits at the
same height whether or not it has a folder bar (Bot chats have none). Below that
reserve the composer keeps an 8pt inset, with 8pt above it. While a turn runs, the
reply block is not drawn until its first visible text arrives, so the activity
row sits directly above the composer. The inspector toggle remains direct from
340pt and moves into the view menu below that. All destinations remain available
at every width. Controls retain 44pt targets and resizing does not animate.
The transcript mounts a bounded window of messages and pages earlier or later
history automatically as the reader scrolls within one viewport of either edge.
Herm uses 240-row pages for ordinary conversation history. When scrolling up toward the
oldest loaded history with four mounted batches or fewer left, it starts the next
request within three reveal distances of the top. A refill preserves the mounted
messages and any anchor correction already in progress.
History refills refresh transcript and search data. The workspace shell and input
controls update for their own state, while the rail refreshes when discovered
content or session details change.
A first visit that needs an unread check keeps the loading state until the opening
row is known. Refreshing the unread divider preserves the current reading position.
History batches prepare up to 16 messages in either direction, starting at three
viewports from the edge. A request wakes paused preparation immediately.
Ready rows start mounting within two viewports of the edge, at most four per
layout, preserving the same reading anchor between slices. The next slice waits
for the current layout to land and yields a frame. Near the edge, even a smaller
ready prefix can mount while the rest prepare. The initial window stays at 12 messages
and the mounting backstop stays at 36. A larger visible span is protected from eviction.
There are no show-more buttons, and the reader's position is held while a page
mounts. The reading anchor also holds through later Markdown measurements until the reader
moves again. Mounting a tall code block must keep the viewport still. Focused text,
selections and accessibility navigation can reveal text in the native scroller.
Page anchors track reader movement during layout and repair native origin clamps;
programmatic corrections and resize events do not trigger edge paging. One session-scoped
coordinator owns mounting, anchors, navigation, and deferred scroll work. A page remains
pending until its session, generation, range, and anchor match the measured row batch;
settling alone never completes it. Session changes and explicit navigation cancel stale work.
When returning to a saved reading position, reveal the transcript after the next
layout turn confirms the anchor is still aligned with the native viewport.
The document reports exact row positions in its own coordinates. Moving the
viewport does not change them. Activity and reply content share one measured row,
including zero-height rows for hidden messages.
An interrupted turn without a visible reply keeps its tool activity before the
next prompt or system card when reloaded.
When Hermes seals an interim reply, the transcript keeps that reply above later
activity and the final reply. A completion that explicitly reuses the sealed
reply does not add a second copy.
In voice mode, completion updates the live reply in place so a rewritten visual
keeps its identity and a removed visual clears its preview.
AppKit scroll phase notifications pause transcript hover while the viewport moves.
An explicit jump to the latest reply positions the native scroll view immediately
when its window is hidden.
During a wheel gesture, the affected split pane updates its local constraints
before laying out newly visible content. The split retains its frame and avoids
an extra update of the surrounding window.
Scrolling upward immediately suspends streaming follow until the reader
returns to the bottom or chooses Jump to latest. Streamed output, new blocking
prompts, and same-session transcript refreshes preserve the reader's position
above the bottom. While following, content-height changes target the measured
footer after layout without a second streaming timer. Jump to latest animates
only when Reduce Motion is off. The floating latest-message control has an opaque
themed background so transcript text cannot show through it. While a
response is in progress its down arrow turns accent, rests, drops out of its 22pt slot
and returns from above (1.8s): more is arriving below. The capsule itself never moves
or lights up, and an unread count alone leaves the arrow still. A native layer
drives the single loop without per-frame SwiftUI invalidation. A short fade/rise and 0.94-to-1 scale introduce the control;
count changes use a numeric transition. These effects belong to the floating
control only, never the transcript layout or paging transaction. Under Reduce
Motion or motion-free skins the control appears immediately and the
accent arrow holds still. The accessible value reports response progress independently of motion.

Transcript snapshots include live activity only while its streaming row is mounted,
and bot-step inputs are scoped to the selected conversation’s dispatches and mentions.
Background tool progress updates session activity without rebuilding the attention list.
Activity labels format only the tool arguments they display.
User prompts reuse their measured size at each wrapping width until their rendered text changes.
The canonical stream and activity continue accumulating while browsing history;
returning to the live reply presents the current state without replaying UI updates.
The jump-to-message rail sits on the left edge of wide conversations, with hover
previews opening inward to its right. Find opens at the same left edge.
The message navigator prepares previews when the rail or Find needs them. A visible
wide transcript requests the stored prompt timeline for its message map. Long
maps build in the background and keep the last map for the same session while
updating. Unchanged previews are reused when prompts are sent, replies complete,
or older pages load. Ordinary Markdown chunks do not restart visual-reply
parsing tasks.
Find matches full message text away from the main thread. It shows matches from
the loaded conversation first and marks the result count as still searching
while it scans older history. Query edits reuse the bounded search projection
of recent history and scan uncached pages one at a time. Choosing an older result
loads through it in batches without moving the reader before the target is ready.
A newer jump cancels the older one and keeps batches already loaded.
If earlier history is unavailable, Find labels its results as partial. Query edits, history
changes, closing Find, and session changes cancel obsolete matching; stale results
cannot be selected. Return reuses matching results or waits for the current query,
and the existing result slot shows progress while matching is pending.

Completed assistant replies use the section renderer at every length, including
replies over 8 KB. Long native Markdown documents retain their full measured height while mounting
visible sections and a short lookahead. Previously seen sections stay mounted
farther out so reversing direction can reuse them. While the divider or window is
being resized, the pane reflows at the paced width and settles at the final
width without replacing its scroll view. Completed Markdown reuses line wraps
across nearby drag widths. Split chats take turns reflowing, and widening a
pane starts loading older message-map entries after the drag ends.
Adjacent completed pages prefetch Markdown sections and attachment splits away
from the main actor. Visible replies reuse those splits. Adjacent pages prepare native layout in
small slices, including frame assembly when the heights are already cached.
The current page stays visible until its next page is ready.
Preparation creates native measurement views only for sections missing a cached size.
Requested pages continue preparing during scrolling; speculative work waits for
the reader to pause. Older stored pages parse and prepare message references off
the main thread. A waiting page rechecks readiness when preparation advances or
the reader crosses into the area where a smaller page can be revealed.
A width change restarts measurement for the same waiting page so it can appear
while the reader is already at the edge. Prepending older messages reuses the
navigator rows and counts for unchanged history.
Prepared documents and measurements survive cache eviction
until the matching page layout completes. A bounded 32,000-entry memory cache reuses numeric completed-section heights by exact
source, kind, width, body style, theme identity/revision, and mention revision. Stable
streamed sections share these measurements with the completed reply. During a long
reply's handoff, its existing content stays visible while the completed document is
prepared in slices that yield to input. If a final streaming batch is still queued,
the outgoing live row keeps its already visible text until the completed row takes over.
Matching native text sections stay mounted
with their selection. Code entries also retain their numeric content size.
Reusable text and code views
measure sections before their display views are created, so cold history pages
do not construct a text view for every offscreen paragraph. Sections receive their
measured frame before joining the scroll view's hierarchy. Scrolling remounts the same
section views without reparsing their content. Small scroll movements reuse the
current visible-section buffer. Fast jumps still mount every newly visible section.
Focused text remains mounted so
selection and Copy survive scrolling; VoiceOver, Switch Control, and full
keyboard access retain the complete section hierarchy.
Text selection stays within a Markdown section; the message's Copy action copies
the entire reply.

Long live Markdown replies retain the stable prefix of their section projection
and classify only changed chunks. Native rendering uses the existing canonical
stream text rather than joining the full chunk history for each update. Exact
source/context checks invalidate reused chunk identities across stream replacement;
theme changes restyle sections without reclassifying unchanged source. Activity rows
receive only their own dispatches and bot steps, so another message’s bot updates
do not rebuild completed activity. Centered bot dispatch rows keep 8pt of outer
vertical padding in both collapsed and expanded states, separating their pills
from adjacent activity data. Live bot steps stay in the bottom activity area;
the centered dispatch row shows only its pill until a completed reply is expanded.
Reopening a session keeps the dispatch reply accessible from its pill.

While the reader manually scrolls, a long live reply keeps its current Markdown
layout. Incoming chunks continue accumulating in the existing streaming state;
the native renderer applies the latest chunks once the clip view has been still
for 80ms. Programmatic following and history-anchor corrections do not start
this pause. The same reader phase suppresses row hit-testing across direct
scrollbar movement and momentum, then restores it when scrolling settles.
A newly mounted live reply always renders its first snapshot.

Website links in native Markdown keep their underlined accent labels and a
fixed-size inline site icon. GitHub uses the bundled theme-aware mark; other
public websites load their HTTPS origin's `/favicon.ico` without cookies, saved
credentials or redirects. Local and reserved names such as `.local`, `.home.arpa`
and `.onion` keep the theme-aware globe. Icon downloads stop at 256 KiB and
ImageIO downsamples them to at most 48 pixels off the UI thread. Custom labels are
preserved; bare GitHub PR and issue URLs may use `PR #123` and `Issue #123`.
When an icon finishes loading, only its text run redraws.
Fixed icon bounds preserve text layout and the link destination.

Assistant responses are open document content; user prompts use
restrained right-aligned navy bubbles with a tighter sender-side corner, and a
steering prompt's status sits in sentence case beside its timestamp. The prompt's
40pt leading clearance is applied as an inset, so scrolling does not ask a
horizontal stack to measure both a spacer and the message. Fenced
code blocks carry a quiet header with the lowercase language and a Copy action.
Long lines wrap at the conversation width, and the block grows vertically to show
all of its text. Copy preserves the original line breaks. The block's fill,
border, and divider follow the same window appearance as its text.
User image attachments sit above the text bubble. Single images fit within 220pt
in each dimension and retain their aspect ratio without transparent square padding;
multiple images fill square grid tiles. Gateway chats send the uploaded image references with the turn
when Hermes returns explicit references. A failed reference keeps the draft available instead of sending
a text-only turn. History prepares thumbnails in the background as it loads images.
Assistant image previews fit within 420pt in each dimension. The preview
uses the fitted image height so surrounding text and file actions stay close.
Clicking a thumbnail opens the full preview. Sent documents show file-type labels inside the message bubble, and composer attachment chips align to the leading edge. PDFs are submitted as original files. Several PDFs (up to 25 MB each) can be dropped or picked together; each gets its own removable chip, and a rejected PDF is named in the attachment error while the rest still stage.
Completed assistant
responses keep a compact action rail permanently visible beneath the content.
The rail uses compact labelled Copy and Retry actions plus an ellipsis More menu.
More contains read aloud, branch, reply, pin/unpin, open in a tab, and forward to bot,
with their existing availability and pending checks. Active playback exposes Stop
beside More. Timing and other subdued monospaced metadata align to the trailing edge,
without a divider before the hover-revealed timestamp. Hover and keyboard focus strengthen the control surface but
never reveal or hide actions. The composer is one centered floating surface with
the editor, attachments, model, reasoning, and send controls kept together.
The shared editor stays compact for short drafts, grows for wrapped or explicit
lines, and shrinks when lines are removed, including after restoring or sending a draft.
Typing a leading `/` immediately opens the command menu with a loading status until
Hermes returns the available commands.
Local and remote chats use the same slash dispatcher and command menu. The list
and the submitted command use the selected gateway and profile. Once Hermes opens
the session, it resolves project skills in that session’s workspace.
When automatic session naming is enabled, Apple Intelligence reads excerpts from
the opening request and reply after the first turn. For a slash command, it names
the work rather than the workflow. Herm only replaces an existing title if it
observed Hermes generate that command title and verifies it is still current.
There is no dedicated Writing Tools button. All shared chat composers use native
macOS spelling correction by default, controlled by Autocorrect in chat under
Settings → Chat → Typing. Changes apply to open composers without replacing
the draft or moving its selection. This setting does not require Apple Intelligence.

Apple Intelligence predicts one likely next user message in the empty composer,
including from saved history while a session reconnects. It can appear before
the editor has keyboard focus. Herm reads up to eight recent messages in order,
reserving space for the latest exchange and up to two earlier user messages.
The prediction follows the user’s language, phrasing and latest limits. It stays
under 20 words and within 90 characters. A specific offer can invite “go ahead”
and a temporary failure can invite “try again”, even if the user said it before.
Herm checks the supporting quote against the latest reply and looks for a
shared topic before showing a new request. Suggestions belong to a specific
conversation and reply. Herm skips the last suggestion on subsequent replies
in that conversation, ignoring capitalization and punctuation. When the model recognizes completed or paused work, an open decision,
or no clear continuation, the normal placeholder remains.
The suggestion uses the placeholder’s baseline and secondary text. A compact
neutral “Tab” pill stays visible beside it when the suggestion truncates, with
no change to editor height. Tab in the editor inserts ordinary editable text without sending.
Typing, attaching context, switching conversations, or starting another turn hides
the suggestion. The original placeholder stays in place until a suggestion is available.
Suggest follow-ups with Apple Intelligence is on by default under Settings → Chat → Typing.
Attach, model, and reasoning are 28pt control-surface chips inside 44pt
targets. It is aligned to the reading column, stays at a compact two-row idle height,
and grows for narrow toolbars, multiline drafts, attachments, suggestions, and actionable
errors. When the toolbar runs out of width, the model and attachment controls take
the first row. Quota and context stay on one line each, and the action group stays
trailing on the bottom row. Files, Images, and Folder share one native picker presentation, configured for
the selected action. Files and composer drops accept generic files up to 50 MB as
removable context chips, using the existing protected file upload on send.
Dragging files over an editable composer traces its outline once. Attachment
chips appear as soon as the item is staged, with no entrance animation. An image
icon occupies the thumbnail's fixed slot while the preview decodes in the
background. Dragging a queued prompt marks the insertion point above the destination row.

Context attachments use one removable tray chip per source. Attaching or refreshing
context never inserts a second chip into the text editor. Restored inline context
references move into the tray while preserving their payload and the surrounding
draft text; repeated sources keep the latest context.
Send to chat and Attach to chat share one destination menu, `ChatDestinationRows`. It opens on
the searchable Bot list. When more than one gateway is active, each Bot names its gateway next to its
avatar and name. A Bot opens a submenu with **Main chat**, **New session** and **Existing sessions**.
Existing sessions lists that Bot’s own conversations from its gateway, newest first, read when the
submenu opens and paged on scroll or search; it omits main chats, automations and hidden sessions.
Selection opens that chat and adds only the context chip. Keep the recipient’s draft text and never
submit a prompt. If the target goes offline, surface the failure without
falling back to another bot.
Pasted file URLs take precedence over clipboard icon bitmaps and use the same
attachment path as picked or dropped files; ordinary image pastes keep thumbnails.
Native Paste validation accepts file and image clipboards when the editor is editable
and its composer provides the corresponding attachment handler.
Folder selection inserts its path into the draft.
Unsent text, images, PDFs, context chips, reply quotes, and attachment errors stay
with their profile and session while Herm is open. Navigation restores that
session's draft without sending it or deleting temporary images. New-chat drafts
are scoped to the profile and chosen project until Hermes creates the session.
Sending, queueing, or removing content updates the active draft; returning later
must never resurrect consumed input. Drafts are in memory and clear on quit.
Draft snapshots are taken only during navigation, without per-keystroke archive
work or file reads. Restore publishes the final editor text once and leaves
unchanged attachment fields alone; snapshots reuse existing text and image storage.
When the current conversation has queued input, subsequent composer sends join
the queue in order; plain text must not redirect the live turn past queued messages.
An offscreen turn advances its own message queue one item at a time on completion.
The send uses that conversation’s runtime and profile without switching the visible transcript.
Queued slash commands and direct Bot relays wait for their conversation to reopen.
Attach is icon-only; model and reasoning context remain available at
normal widths, while the send/steer action retains the strongest emphasis.
When Fast is selected, two amber streaks travel through the filled part of the
effort bar on its existing motion clock. A soft amber glow pulses behind the
model chip's lightning icon while Fast is active and the window is visible.
Reduce Motion and motion-free skins keep the Fast label and lightning icon static.
Streaming, approvals, clarifications, voice state, and errors may use semantic
surfaces when they represent an active decision or recovery path.
On-device speech input is separate from Hermes Agent's speech-to-text settings.
Its Settings → Voice card shows the last recognizer and effective language, lets
the user choose the speech language or Classic Apple Speech, and keeps model
readiness and download recovery on the speech language row. Automatic downloads
the Apple-managed model on launch without starting the microphone. The sidebar
quick Voice menu reuses the same status and recovery action. Changes apply on the
next utterance. Renewed microphone activity restarts the pause even before new
words appear; brief pauses do not finalize a request. The notch shows partial captions but never dispatches an
unfinished request, including a spoken approval. A timed-out partial asks for a
repeat in the existing caption. A wake alternative may correct the wake address
but cannot change the command that follows it.
Smart turn detection downloads automatically on launch when missing. Cancel and Remove
keep automatic downloads off until the user chooses Download. Downloads show
byte-weighted progress from 0–100%. Keep the
percentage on one line in a stable trailing slot beside the bar and Cancel action.

Voice speaks complete prose sentences during generation through one session-owned
speech queue. Finishing a sentence while the agent still works returns to thinking,
not idle capture. The final response drains its unspoken suffix; corrected final
answers remain audible. Structured output waits for the completed renderer.
Stopping playback discards queued audio, and late callbacks cannot change captions
or reopen capture. Repeated message-start events do not restart speech.
Voice uses compact spoken instructions rather than the visual UI catalog. Voice
provider/model/reasoning controls configure Hermes' subsequent voice turns and do
not change the main conversation model. Background delegation remains runtime-owned.
Authoritative background-task and subagent terminal transitions enqueue one spoken
notice for the owning voice session. Notices wait for current playback or a quiet
microphone gap with no recognized words; approvals and clarifications take priority.
Leaving voice clears pending notices. Spoken approval requires an explicit affirmative
phrase. Questions and ambiguous replies keep the request pending without authorizing work.
Voice submissions use the active session's profile. Pending replies and playback
retain ownership of the voice state until completion or interruption; late
recorder transcripts cannot reopen capture. The workspace and notch share one capture owner.
Ending voice discards a request still gathering context. A screenshot file reference
belongs only to the request that asked for it, never the session's next turn.
Voice and chat image attachments use the same bounded bitmap loader as gallery
images. For extensionless local deliveries, check the regular file type and
decode a bounded thumbnail off the UI actor. Show the image only after a
successful decode. Other files retain their filename row. Unknown remote
hosts require Load image before a preview connects.
A conversation turn leaves about two seconds for a pause before closing the recognizer,
even when smart turn detection suggests the speaker is done. A trailing thought gets longer.
A failed request pauses voice
with a transcript error and the existing tap-to-resume action.
Voice activation is bound to one session. Talk ends when its conversation changes
or its voice stage closes. Hands-free voice has its own conversation projection. The ⌥⇧ Space shortcut (configurable) and the
opt-in idle wake word (Settings → Voice → Wake word: a toggle plus an optional wake name
that defaults to Herm) start voice from any app; the notch or the
voice widget then shows it. The notch mic, shortcut, and wake word use the default
bot's main chat in the hands-free projection, preserving the workspace window or
floating panel's selected view, conversation, and draft. With no bots, the projection
can create a chat. The command palette's Voice action opens the default bot's chat in
the workspace. Local recognition starts after permission without
backend recorder checks. Hermes synthesizes the owning profile's reply audio;
Herm plays it locally and cancels pending synthesis/playback on exit. Backend
recording uses session-scoped controls. Process-wide speech toggles are never
used. Recognized words cannot be held indefinitely by background noise.
Voice keeps captions and labeled controls in a centered column, without floating
activity cards overlapping the conversation or a worktree chip above it. Activity card shadows extend beyond
their scroll columns without being clipped. The icon and text block share a vertical
center, including when a pill has only a title. When the pane is too narrow for side
columns, the newest card sits in a fixed slot below the controls; the orb shrinks
to the available height, the stage scrolls rather than clipping, End voice wraps
to its own row (controls otherwise sit in one call-style row: mic and reply
toggles, the turn action, full-screen, then End voice; muted toggles show a
slashed icon), and a generative panel takes the reply caption's slot instead of
squeezing the stage. Every tool step gets an activity card; running cards stay
until their step completes or the turn ends. Once the agent uses a tool, the
agent screen (`VoiceAgentScreen`) slides in on the right like a generative panel
and pushes the stage left; a generative reply replaces it. It is a read-only,
hands-free preview with no links. While the agent works it shows every step,
and a new view replaces the current one only after 1.5 seconds on screen
(`VoiceAgentScreen.minimumDwell`; steps in between are skipped, never flashed).
After the turn it keeps the turn's last real view (while the agent speaks and after)
until the next request; a turn with only title-only steps (a skill, memory) leaves nothing. Saying "close" or "hide that", or the ✕ in its header, dismisses it
(and a generative reply) for the turn. `VoiceStagePresentation.preview(on:)` is the one rule for every surface: full voice
mode shows a revealed tab, then the generative reply, then the agent screen; the
inspector's Talk tab, the notch and the island show only the generative reply (the
tab is too small; the notch and island float over the desktop itself). The
browser view shows the tool's screenshot; scripted steps report "Used the browser"
once done. An inspector tab asked for this turn outranks both panels: saying "open
the browser" (or terminal, files, changes, diff, timeline, artifacts), Hermes'
`herm_inspector`/`focus_pane`, or the agent starting to browse all go through
`DockModel.revealInspector`, which in full voice mode shows the real
`SessionInspector` tab beside the orb (title and ✕ header, no Talk tab, voice keeps
running) until "close", the ✕ or the next request. Voice turns ask Hermes for one
compact `herm-ui` surface whenever the answer has something to see, and for
`herm_inspector` when the user asks for a tab, when the `herm` plugin is loaded. One `.dockFloatingSurface` holds the newest tool's own view over a
step log of the turn's last five steps (running step highlighted), and the
activity cards hide while it shows. The screen speaks plainly: no commands, line
numbers, exit codes or timings. Views: terminal (the output's last lines in a well,
tests), file search (up to eight files, one per file, with their folder), file
read, write or edit (up to twelve real lines, added and removed lines tinted
`.dockSuccess`/`.dockDestructive`), browser (page title, screenshot, trail), web
results and generated images; other tools show as their step. With Apple
Intelligence, the three newest steps' titles are rewritten on device from their
real args and results into one plain sentence ("Found 24 projects in your Projects
folder") with no sparkle badge; the screen and the activity cards both use it, and
a card updates in place when its sentence arrives, dropping its detail line. Without
it, or with Settings → Voice → Describe steps with Apple Intelligence off, Herm's own
step wording shows; cards never show a tool's raw input. While the agent works, the status hint under the orb names
the current step. Hermes reports only a tool's start and result, so a running view shows its
args under an ambient `HUDScan` sweep (off with Reduce Motion) and never invented
progress. Each new view enters out of a blur; paths open only when they exist on
this Mac. Too narrow for a side panel, the screen takes the reply caption's slot
without its log, as on the notch and island stages. Leaving full voice mode keeps the
Talk tab open and the conversation live; only entering full voice mode fades,
leaving it restores the workspace without an animated relayout. Words before a pause stay in the
utterance when on-device recognition restarts its partial text, and a final
answer that differs from the streamed text only in whitespace is not spoken twice.
On macOS 26 recognition uses `SpeechTranscriber` once its language model is
installed (the classic recognizer otherwise, or after a failed session), primed
with the wake, agent and helper names; an utterance is sent only after the
recognizer's final result (at most 0.6 s after the pause when words were heard), and a
rescored final replaces the partial instead of repeating it. Speech starts with the
finished sentences before a code, link or `herm-ui` marker; the rest waits for the
completed reply. Settings → Voice → Conversation voice selects Hermes Agent, Apple Speech,
Natural, or Kokoro. The selected local engine also speaks direct results and notices. With Apple
Intelligence, a short utterance that mentions a panel or hiding but misses the
keyword commands is classified on device into close or one tab; anything else, or
no answer within 1.2 s, goes to the agent unchanged. Each completed turn logs its
stage durations (never its words). Microphone startup and permission
errors occupy the existing status slot with Retry microphone. Muting releases
capture in every phase and rejects late speech callbacks. Speech that interrupts
local playback retains the same recognition request so opening words are kept;
a completed agent turn is not interrupted again just to stop its local audio.
Recognition partials update the Talk stage. Audio levels update the orb.
Normal phrases settle after 0.8 seconds (1.2 without confirmed quiet); unfinished
phrases retain their longer hold. Quiet follow-ups wait 30 seconds before sleep.
Spoken captions use the exact plain-text segment sent to synthesis and change
only when that segment's audio starts. Show a preparation status while audio
loads. Center caption text without Markdown list indents or timer-based advance.
Dictation follows the same Recognizer and Speech language settings, including the
`SpeechTranscriber` preference and classic fallback, and stays on this Mac wherever the
language supports it.
Dictation replaces its live partial transcript in the composer without sending,
duplicating words, or overwriting manual edits. Real recognition failures keep
recognized text and offer visible Retry and Dismiss actions. Clear old warnings
on retry or session change.
The welcome and voice orbs share the responding profile's live Herm face,
falling back to the selected or default Bot. Faces require an explicit enabled
`hermes-bots` status from `plugins.manage` and a ready roster. Disabled or
unconfirmed plugin status, uploaded art, and generated art keep the plain orb.
The welcome orb retains the same footprint and pointer reactions as voice,
including Reduce Motion support.
The running indicator uses the responding Bot's stored avatar or generated
face, falling back to the session profile and selected Bot for ordinary chats.
The work ring around a Herm face spins independently of the avatar's pose.
Reduce Motion keeps the ring visible but still in every skin.
The lead’s live face follows the latest unfinished call and response phase.
A question, approval or compaction takes precedence. Mentioned bots follow their
own reported activity. Search and read steps scan, command and edit steps tap,
and completion can nod or skip. Concurrent steps echo the glyph of the changed
call. Partial output never restarts a gesture. Each waiting stride alternates
with a status gesture. Core Animation keeps movement and the three diamond tiles
within the existing footprint. A new event blends out the visible pose during
the crouch. Reduce Motion keeps the avatar still and hides the tiles.
Welcome faces use the same roster check in split panes, floating chats and
Office. Only the visible orb accepts pointer input.
Activity rows appear immediately; their insertion and the Bot's movement share
one short spring transition. Disclosure and completion transitions use the same
motion preference, with no delayed or queued row reveals.
The live activity highlight uses a native gradient layer so its motion continues
during scrolling without relaying out the activity row.
Unavailable bot rosters use the ordinary activity glyph. An explicit disabled
`hermes-bots` runtime plugin status prevents roster loading. Desktop-only plugin
preferences require a gateway contract before Herm can mirror them. Custom avatar
assets take precedence over generated-face recognition and are never overwritten
by bulk avatar population.

The composer input sits in one tray (`dockSurface4`, composer radius, light
border) that also holds the task plan, background tasks, queued prompts and
reply quote above the input, and the session's folder and branch below it.
With none of these showing the input covers the tray; line skins draw no tray.
The folder bar is a 28pt metadata row: folder on the left, branch at the trailing
end. The row appears only for a confirmed Git repository; non-Git folders and
the filesystem root do not show a worktree row. In a Git repository the branch
opens an anchored worktree popover above the composer. Its fixed header shows the current worktree, and search and a bounded
scrolling list make other worktrees easy to find. The new-task action remains
visible below the list as a full-width standard-sized action. Explorer and Source Control follow the workspace confirmed
by Hermes. Rows show registered worktrees, including paths outside the project,
with folder, branch and changed-file count. A reread of the same checkout keeps
its badge in place, and an unchanged automatic refresh does not restart badge
reads. In a chat with a Hermes session, choosing another worktree switches the
same fixed-size popover to a choice step: a back link, the chosen worktree, then **Move this chat here** (moves the
session with `session.cwd.set`, disabled with its reason while a turn runs) and **Start a new chat here** (moves the
draft to a new chat). A folder chosen this way is pinned by Hermes, so later agent worktree moves do not follow it.

In the expanded panel, an empty new chat with no session yet shows a 28pt project bar at the top of the tray: a
folder icon and **Choose project** (the project's folder name once chosen). It opens an anchored popover with a
search field, the Herm projects (check on the current one) and **New project**, which creates a project from a
folder. The choice sets the folder the session is created in, and the new session is grouped under that project as
soon as it exists. The project choice is absent in the popover, once a session exists, and in Bot chats.
Until the first message is sent, the same bar ends with a gateway menu (with several gateways) and a searchable bot
menu. Choosing either moves the text and attachments into a new chat there, after any draft already waiting. A bot
change keeps the chosen project; a gateway change clears it. The attachment row names the destination only once this
bar is gone.
A chat without a session starts in the chosen worktree directly. When the
session worktree has a committed HEAD, **New task in worktree…** creates a new
worktree and moves the draft to a new chat there. Existing shells keep running in
their original directories.
Session Explorer and Source Control therefore show no branch or worktree header.

The task plan above the composer keeps a compact progress ring, resolved-step
count, and current-step summary in a 44pt disclosure target. Expanded steps use
12pt wrapping text, a quiet fill on the current step, and distinct completed
and cancelled marks. Long plans scroll within a bounded area. Progress, count,
status marks, and disclosure use short `dockEase` transitions; Reduce Motion and
motion-free themes disable them. Only an active turn animates the current-step
indicator. Plan updates preserve disclosure; changing sessions resets it.

In-chat approvals, clarification requests, input prompts, and errors use the shared
neutral callout surface with a tone-colored icon and status. Decision actions use
compact button sizing. The approval footer groups session and permanent permissions
apart from the immediate decisions. Deny and the primary Allow once sit at the
trailing edge with matching icon-only Delete and Enter keycaps on wide panes. When
the full row does not fit, the ellipsis menu holds longer-lasting permissions and
their scope note. The compact row keeps Deny and Allow once visible with an Enter
keycap, and can wrap at the smallest widths without clipping. "Approval required"
is sufficient for a fresh request, while badges report sending and recovery states.
With only immediate choices, the repeat-request note leads the same footer and
moves above the decisions when the pane is narrow.
Unmodified Return or Enter applies Allow once when
the card is focused, or from an empty composer when its Allow once button is in
view. The shortcut never takes over draft submission or answers another request.
Reopening a chat restores its pending clarification card, including its answer choices.

#### Pop-out conversation windows

**Pop Out Conversation** (session, Bot and group-room row context menus; **Pop out conversation** in the session "Conversation
actions" menus) detaches a conversation into its own small floating window
(`ConversationWindowController`, default 460×600pt; resizing stops at 420×360pt, and
a saved smaller frame reopens at the minimum). Transcript row metadata (plugin event
ids, task ids) drops to the time alone when the column is narrow, so rows never widen
the window. A
conversation lives in one place: detaching the main conversation clears the
main chat to a new one without leaving the current page, and detaching a split tab closes that tab. The
window holds only the transcript and composer (`SessionPaneChatContent`, the
same view as a split column) with the main chat's composer and transcript features:
the folder and worktree bar under the composer (listing the session's own
worktrees through `ConversationWorktreeState`, never `DeveloperWorkflowModel.shared`;
opening a worktree in a new chat and creating a task worktree start that chat in
the main window carrying the window's draft, and moving the chat moves this session), ⌘F search, the quota
chip and banner, and session-scoped previews. Outside a Git folder the composer
drops the empty folder-bar slot, and the composer sits 6pt above the window's
rounded bottom. There is no inspector; instead, what the chat opens as a tab (Open
as new tab on a message, a file, tool call, task or bot) opens a 380pt trailing
preview panel showing only the selected (or newest) tab's `SessionDataPreviewView`,
separated by a hairline, with no tab strip: the title row's toggle already collapses
it. Opening it widens the window by the panel (kept on its screen) and raises the
minimum width; closing it narrows the window back. A trailing sidebar toggle in the title row (shown only while tabs
exist) hides and reopens it; the rest of the title row still drags the window. It sits
under a compact title row (an empty `.unifiedCompact` toolbar centers the traffic
lights; the 12pt semibold session title sits on their line, and a metadata
`dockPill` names another profile); there is no sidebar or header menu. It floats above other apps (also over full-screen apps), keeps a per-session
frame (re-centered on the pointer's screen if the saved frame is mostly
offscreen; new windows cascade 24pt), and follows renames. Picking a detached
session in the sidebar, or opening it in split view, focuses its window instead,
and the sidebar keeps it highlighted. Closing the window stops projecting the
session without interrupting its turn; an unsent draft and any queued follow-up
prompts are discarded. Deleting the session in Herm closes its window. Every
opener of the main conversation (history, Spotlight, notch, task rows) focuses a
detached window instead of resuming the session in the main model.
Each window uses its own AppKit visibility and resize state. A covered
conversation suspends transcript snapshots and Markdown prefetch. Bringing it
back refreshes the transcript from its current session state.

On the Bots page, a Bot row and the Bot chat's header menu pop out its main chat
(the row item is disabled until Hermes has created it) as a session window. A
group-room row's menu leads with **Open in Split View** (disabled while the room
is already shown) and **Pop Out Conversation**, then a divider before the room
actions; the room header's actions menu (Bots page and split column) also has
**Pop out conversation**. A detached room renders `ConversationPopoutRoomView`
(`GroupChatView` on the shared `GroupChatStore`); the room's own toolbar is the
window's title row (live avatars, name and members on the traffic lights' line,
thread and room actions trailing, without a pop-out item). Popping out the room the Bots page shows returns the page to its
list, tapping a detached room focuses its window, disbanding it closes the
window, and a group an edit creates opens in its own window.

### Explorer

HTML and Markdown open in Preview with Source beside it. Switching modes
preserves the current draft. In the inspector, local images and Quick Look
documents open in file tabs and leave the tree available.

Explorer is a dedicated, cardless source workspace. Its navigator starts at
280pt and remains between 220pt and 360pt, leaving the remaining width to the
selected file editor. The navigator uses a flat repository header, compact
30pt tree rows, neutral file icons, and one quiet selected-row fill. Top-level
folders are collapsed initially; filtering reveals matching ancestors without
discarding the user's disclosure state. Generated and dependency trees are
hidden by default, while `.git` remains excluded for safety. Compact layouts
drill into the editor and provide a 44pt Back action. The workspace continues
to use the global cool-navy Herm tokens and does not inherit sidebar brand
concept colors.
The initial Explorer scan stops descending once its row budget is met, but always
lists direct root entries. Expanding a folder loads its children on demand.
Restoring previously expanded folders reuses complete listings from the initial
scan and fetches missing listings with bounded concurrency.
Disclosure visits open branches, and typing a new search cancels the previous one. Git
badges reuse the same ancestor status index until the working-tree snapshot changes.

### Artifacts

Choose Open Map in the fullscreen header for a temporary board of the active profile's
indexed chats and outputs. The project picker filters the library, not existing
cards. Pan the dotted surface or drag a card. Numbered outlines show selection
order. Deleting a card closes the gap in the numbering and preserves the relative
order of the other cards. Links show their relationship when there is space between cards. Ordered selection drives
clusters, region notes, links, comparison and draft attachments. Solid arrows
show recorded relationships; dashed arrows are manual. Only successful branch
actions observed during this run provide parent references. Never infer a fork
from similar text. Alternative titles are local to the board.

Sources shows linked excerpts, support and contradiction, and findings still
missing citations. Shelf groups recorded revisions in filmstrips. Expanding a
thumbnail returns focus on close and skips motion with Reduce Motion. Compare
shares one scroll and zoom space for both layers. A review pin belongs to the
ordered pair and layout. Draft review shows citations, selected references and
notes before opening a new chat, without sending. Generated revisions carry
their source digest; plain file paths and URLs are live references, not snapshots.
Closing the board discards its arrangement, local names, notes and pins.

The fullscreen Artifacts destination is a two-pane output browser. Its fixed
header and toolbar keep search, type scope, counts, and refresh visible while a
lazy newest-first results list drives a selected detail pane. Images use an
explicitly bounded, clipped thumbnail in each browser row. When the type segments
cannot fit, a checked type menu retains every filter and count below search.
In a session workspace tab, the tab supplies the title; a compact status and refresh
row sits above search and type controls, which share a row when space allows.
The detail header stays visible while the preview scrolls. At narrow widths,
a 24pt Back icon sits beside the artifact title and returns to the filtered
results. If a refresh removes the previewed version, show the selected artifact
instead, or return to the list when it is no longer available. Provenance and the
selectable path or URL have their own lines. Open
and Copy stay visible on one line, Save and optional Reveal in Finder live in
the more-actions menu, and the source-session link appears once. Images use
aspect-fit previews; unavailable files and unsupported previews use compact
inline notices. The compact conversation inspector
retains its existing grid/list and pagination presentation. Both read a paginated,
profile-aware index of unarchived sessions independently of the sidebar window, including
pre-compaction messages, assistant links, and producer/terminal outputs. Transcript
extraction runs off the main actor in bounded pages, with at most four concurrent
session reads. Indexing starts as each session-list page arrives and reads recent transcript
pages first, keeping the earliest citation for repeated output when the scan completes.
The browser groups incremental updates before rebuilding its results, with indexing status in
the fixed header; only complete sessions enter the shared cache. Search prepares the
latest result in the background, preserving the prior list and selection until it
can publish the matching results and their counts together. Sidebar updates do not
cancel indexing. Opening the page or using Refresh starts a scan. Partial profile/index
failures keep readable results and prior outputs for unreadable sessions, with a warning
in the existing header subtitle. The bounded in-memory cache retains the most recent sessions
and reuses artifacts only while Hermes session recency, message count, and display title agree.
The session rail keeps known outputs while it checks new transcript rows
after a turn. Refresh or an invalidated history boundary rebuilds the index.
Raw transcripts are not cached. Refresh
failures stay in the fixed header subtitle and preserve the last loaded output.

### Agent Board and activity disclosure

The Agent Board is a live operational projection of Hermes subagents, agent
events, and main-agent tool activity.

#### Identity and status

- Give every displayed subagent a stable accent color derived from its stable
  agent ID. The color must survive reorder and status updates.
- Identity color differentiates agents only. Status color remains responsible
  for Pending, Running, Completed, Failed, Interrupted, and other lifecycle
  meaning.
- Render one row/card per Hermes worker for batch delegation. Do not merge
  workers just because their display names match.

#### Disclosure behavior

- Agent cards and pipeline rows are collapsed by default.
- Selecting an agent expands the available live event history, grouped as
  Pending, Running, and Completed.
- Selecting an individual activity expands only that event’s available content:
  event text, tool name, handoff target, input, result, and diff preview.
- Diff previews never appear by default and never cause an activity to expand.
- Expanded content must come from the same canonical Hermes event payload as
  the compact row. Do not synthesize output, summaries, or metrics.
- The bounded activity window is retained locally per Hermes session so session
  switches and app relaunches preserve the agent graph and pipeline. It remains
  operational context rather than durable audit storage.

### Developer workflow surfaces

#### Mission Control, changes, and verification

- Today answers needs-me, running-now, changed, and readiness using only live
  Hermes projections plus an explicitly attached local repository snapshot.
- A targeted verification result is never a ship-ready result. A clean tree and
  repository-wide passed evidence are required for a green readiness state.
- Change Review reads Git state only. It renders repository-relative paths and
  bounded diffs after explicit disclosure. Agent attribution requires an exact
  Hermes-reported written-file match; otherwise the change is unattributed.

#### Source control in the session inspector

Group the Copy hash and Open on GitHub icons beside the commit identifier.

- The Changes tab is a compact source control surface for the selected worktree.
  It has a commit message input, Commit staged changes action,
  collapsible Staged Changes and Changes groups, and a commit Graph for that branch.
- Review comparisons and Actions use matching compact outlined controls with
  leading icons; Actions includes an explicit dropdown chevron.
- Staged Changes, Changes, Stash, and Graph titles share a secondary-text lead
  icon and count capsule tint (`DockSectionHeader` `icon:`/`tint:`), with
  primary-text semibold titles. Status colors and graph lane accents stay in
  the section contents.
- Staged Changes, Changes, and Graph contents have an additional 12pt leading
  inset beneath their headings, including empty, loading, and error states.
- File rows are single-line, 30pt rows with a file icon, name, secondary directory,
  a 20pt stage/unstage toggle shown on hover or keyboard focus (its slot stays
  reserved so rows never shift), and textual Git status.
- Expanded file diffs stay open on repository refresh. An unrelated file update
  leaves the existing diff in place. Closing the section stops its pending read.
- Rows and group headers carry VS Code–ordered context menus. Discard is
  working-tree only, always confirms, restores tracked files from the index,
  and moves untracked files to the Trash; conflicted and staged rows offer none.
- A collapsible Stash section uses the same header and 12pt content inset. Its
  add action opens a message field and Include untracked files toggle (on by
  default; ignored files stay untouched). Expanded rows reserve the full bounded
  diff height so its toolbar and canvas do not overlap neighboring sections. Rows disclose a read-only diff and
  Apply, Pop, and Delete actions. Apply/Pop restore the index and worktree; Pop
  removes the selected stash only after successful restoration. Failures retain
  the stash and show an actionable error. All three actions confirm their scope;
  Delete warns that it cannot be undone in Herm. Git owns the list, shared across
  repository worktrees, and refresh failures show unavailable rather than empty.
- The Graph draws lanes from `RepositoryCommitGraphPalette` (approved
  `DockAccentColor` fills) in single-line 24pt rows. Each row's text starts right
  after its own lanes, so it nests with the branch structure. HEAD is a ring,
  merges a ring with a center dot; author, date, and hash live in the tooltip
  and expanded card. Ref pills are
  static (no underline) and tinted with their lane. An expanded commit shows a
  surface card with message body, email, parents, changed files with +/− counts,
  Copy hash, and Open on GitHub when a GitHub remote exists. Author uses 12pt
  semibold above secondary email and date metadata. A ten-character monospaced hash
  sits beside Copy hash, which copies the full hash; hover reveals the full value.
  Commit identifiers throughout repository and pull request views use shared scaled
  code typography. Inline check status requires current evidence for the exact
  repository and revision; missing checks have no indicator and incomplete checks
  never imply a pass. Existing commit and compare links retain their destinations.
  Actions wrap in narrow cards. A divider separates the file summary, with counts
  aligned to the trailing edge; empty commits read “No files changed” without +0/−0.
  Header icon actions
  fetch, pull (fast-forward only), and push; pull/push appear only with an upstream. Selecting a row opens its bounded,
  read-only diff. Group actions stage or unstage the displayed files.
- Staging and unstaging update only the Git index. Commit includes staged changes
  only, requires a message, and is disabled for unresolved conflicts. Pending
  actions disable duplicate mutations. Errors occupy the existing helper slot;
  failed commits retain the message. Each worktree keeps its own in-memory draft.
- Commits shows the latest 50 commits reachable from the selected worktree's HEAD.
  Disclosure reveals author, date, local references, and Copy commit hash. Upstream
  counts describe the last fetched local state, never live remote synchronization.
  Repository switches and refreshes update this history; no automatic fetch occurs.
- These explicit local Git actions belong to Source Control. Change Review and
  diff previews remain read-only.

#### Terminal and external workflow states

- Session Terminal is an interactive local PTY with a native SwiftTerm canvas.
  Typing occurs at the shell cursor; there is no separate command field.
  Agent SSH Terminal reveal requests are declined with an attach-unavailable notice;
  an inspector shell is not presented as the agent's existing process.
  It starts in the session project or the user's home directory without
  requiring verification recipes. The inspector tab and directory context remain visible;
  the terminal owns selection, scrollback, completion, and keyboard history.
  Each Terminal inspector tab owns one shell; use the inspector's new-tab control
  for another. Clear, interrupt, and restart are in the options menu immediately
  after Previews. Its grid resizes with the panel; failed and closed shells offer recovery.
  Local and gateway terminals share an output queue that keeps byte order and
  yields between small slices. Each local PTY queues one slice at a time so
  another shell can make progress during a burst. Covered terminals update their canvas when shown again.
  PTY input is queued in order and written in bounded, nonblocking chunks.
  Interrupt discards a blocked paste and signals the foreground job. Verification
  waits for a complete exit receipt before reporting a result.
  User-entered commands never create verification evidence.
- Find searches the active terminal’s bounded output literally. Error lines open
  the same read-only excerpt without taking shell focus. Escape closes the
  excerpt. Follow the selected occurrence as new output arrives.
- Commands and snapshot groups known checks with their receipts. Do not infer
  shell results from prompt text. Copy never runs a block. Local pins are
  labeled, scoped to the terminal layout and insert only reviewed single-line
  commands without Return. Restored layouts say New shell. Optional snapshots
  keep line lengths and error positions only, never text or replayable input.
- Compare open terminals by host, transport, shell and start folder. Include
  the reported backend and branch only for a matching workspace. Never
  enumerate environment variables, credentials or user profiles.
- Previews lists reachable listeners from the active shell. Each endpoint
  opens its preview, refocuses the shell or reveals the bound repository.
  Failed refreshes mark retained entries stale and disable preview navigation.
- **Attach to chat** adds only the selected terminal output to the owning chat’s
  draft. Local, SSH and gateway terminals share a 32 KiB excerpt limit and mark
  truncated output. In local terminals, **Open in Herm** sends an HTTP(S) link
  to that chat’s Browser only on request. **Copy saved command** appears in
  terminal options when the workspace has eligible terminal actions. It copies
  the command without writing to the shell or changing the run confirmation.
- Verification recipes are presented only when repository facts produce an
  allow-listed command. A missing project root or unsupported command is shown
  as unavailable and cannot be executed.
- Change Review is genuinely read-only: it renders repository-relative paths and
  bounded diffs only. File editing and save callbacks belong exclusively to the
  explicit Project Files editing surface.
- GitHub is a read-mostly projection in the repository Changes context. Show
  no remote, not loaded, unavailable, stale, and available states with text as
  well as color. A stale refresh retains the last successful PR rows and
  displays the local failure beside them.
- PR rows show a deep link and at most the first normalized blocking reason;
  provider payloads, credentials, terminal output, and source diffs are never
  persisted as integration state.
- Repository watchlists and last-seen state may persist only stable references
  and presentation preferences, never prompts, diffs, tool output, or copied
  Hermes records.
- Repository-wide local review is bounded, added-line-only, and honest about
  partial coverage. A complete saved review baseline additionally requires all
  covered files to be explicitly marked reviewed. Partial coverage may be
  acknowledged after its covered files are reviewed, but remains partial and
  cannot become a green readiness signal. A baseline contains only stable repository
  identity, revision/fingerprint, time, and acknowledged finding IDs; it never
  stores source or diff content. Hermes review is a separate explicit no-edit
  background request.
- Repository watching is opt-in and passive. One managed service owns retained
  FSEvent registrations for every explicitly watched repository and debounces
  each repository independently. Exact file events reuse fingerprints for
  untouched regular files. Uncertain events and Git metadata changes take a full scan.
  It may refresh local Git state,
  invalidate stale presentation, and suggest Hermes actions, but it never
  submits prompts, verification, or mutations automatically. System notices
  contain only a repository display name and aggregate count.
- Worktree fleet views are read-only local Git projections. The composer moves
  this chat or opens a new one in another worktree; the active session workspace follows Hermes.

#### Verification Center

- Consume `project.facts` and `verification.status` from Hermes; do not
  re-detect package managers or invent verification commands in Herm.
- Show manifests, package managers, context filenames, and Hermes-provided
  verification commands as read-only facts.
- Copying a command is always available when a command exists.
- Running a verification command requires an explicit user action and is
  submitted through Hermes background execution with a no-file-edit request.
- Preserve Hermes evidence scope. `targeted` evidence must never be labelled
  as a repository-wide pass.
- Do not display prompt contents, credentials, raw environment data, or private
  filesystem details.

#### Background tasks

- `DockModel` owns the in-memory background-task lifecycle.
- Register a task only after Hermes returns a valid `task_id`.
- Match `background.complete` by task ID and update the existing row.
- Background rows are collapsed by default and show prompt/output only after
  selection.
- Keep a bounded recent window; background tasks are not durable audit history.

#### Session and runtime controls

- Control actions call named Hermes RPCs and use Hermes responses as truth.
- Manual compaction targets the current conversation and profile, including bot
  main chats; distinguish confirmed compression, no change, refusal and an
  unconfirmed completion.
- Rename and in-turn steering are direct actions; branch, compress, undo,
  global delegation pause, agent interrupt, and process stop require
  confirmation.
- Rejected text remains in its input field for retry.
- Never optimistically mark an agent interrupted or a process stopped before
  Hermes confirms the transition.
- Delegation pause is global and must be labelled as such.
- **Add to project** / **Move to project** appears in every conversation menu
  (sidebar and pinned rows, project groups, the session picker, the header and
  split panes) and lists the other projects. It calls Hermes
  `session.workspace.move`, then links the conversation locally and moves it
  between project lists at once. The menu is disabled while the conversation is
  working or waiting on an approval or clarification, and while another move is
  running; Hermes' busy refusal shows the same message. A failure keeps the
  conversation where it was.

#### Runtime parity and control authority

- Hermes remains authoritative for the active model, reasoning settings, skills,
  plugins, MCP configuration, sessions, and agent execution. Core may render
  verified inventories and invoke only named, capability-gated controls.
- Session model/reasoning changes are explicit Hermes mutations. Disable them
  without an active session and while a prior change is pending; replace the
  displayed configuration only from Hermes' response.
- MCP reload is an explicit confirmed Hermes action when the installed runtime
  advertises it. It affects subsequent runtime work, not the active transcript;
  adding/removing/authenticating servers and third-party tool invocation remain
  unavailable without upstream typed contracts.
- Skills and plugins are inventory/readiness surfaces only in the current Herm.
  Installation, enablement, disablement, removal, and configuration are
  unavailable until Hermes supplies a verified contract. Do not imply that a
  displayed inventory grants mutation authority.
- `hermes update` is explicit and confirmed. It streams progress, never starts
  automatically, and requires a Hermes restart before new sessions use the
  updated agent. Recovery commands are copy-only unless a separately verified
  action is exposed.
- Any missing, malformed, denied, or unsupported capability is rendered as
  unavailable; a previous valid projection may instead remain visible with a
  stale marker. Never infer support from a Hermes version string alone.

### Pull requests and Issues metadata

**Review history.** What changed between a review request and approval? In PR Summary, Activity aligns the loaded pull request history, commits, reviews and comments in event order, one column per record rather than elapsed time. For example, scrub from Changes Requested to the following commit to inspect its message, then select the SHA to open its diff. Selecting a column only focuses the existing Activity feed on that record. View review threads opens the PR’s Reviews tab, not a guessed thread. Return to Summary and choose Show all, or press Escape on the timeline, to restore the feed. Left and Right, the step buttons and VoiceOver adjustments follow the same order. Narrow panes show fewer columns with the inspector below. A single record needs no ruler. Missing timestamps stay unknown, incomplete activity points to Refresh, and a missing selection restores the full feed. Inspection never refreshes, posts or changes the PR.

The release train groups development, review, checks and release evidence for the
selected PR. A merge alone does not verify a release. Show the published tag only
when GitHub confirms ancestry. Show declared prerequisites separately from the
proposed order; missing or cyclic dependencies block ordering. The pipeline uses
literal workflow dependencies at the PR head. Keep check results separate from
job names, which can differ for matrix builds. Verify selected failures against
the current head before staging a chat draft. Never attach logs or trigger CI.

The detail header copies the current number, owner/repository#number or canonical
GitHub link. Never copy a page query or fragment. A successful write replaces the
copy glyph with a check for 1.5 seconds without changing the control's bounds.

On the standalone Pull Requests page, full-width search leads the list toolbar.
The shared GitHub browse row names the current repository scope and lifecycle
state with single-caret menus. Long repository names truncate in the middle
without squeezing the state, sort, refresh, or New controls. Refresh shows
progress in place, and the pull request list filters sit below the browse row.

The checks pill on pull request rows uses a static open ring for pending checks.
A checkmark indicates success, an X indicates failure, and a dash indicates
a neutral result. The count and status description stay available.

When repository open-PR pagination is incomplete, session and attached-repository
fallback lists retain retrieved rows and show a warning in their existing status
area. A complete refresh clears the warning; other diagnostics remain visible.

When a pull request chat closes, Herm keeps the most recent idle chats ready to
reopen. Open chats, running turns, and unsent drafts stay available.
Changed-file trees prepare rows outside the UI thread and reuse them while their
file list and search stay the same. Detail updates notify the matching PR. Recently
viewed details stay available for quick reopening without evicting open reviews or drafts.
Discussion comments prepare embedded HTML before rendering and reuse that Markdown
when the comment re-enters the viewport.

The pull request detail header is one toolbar row: tabs lead and actions trail, stacking only when narrow. In Changes, the branch line and diff tools share a single 38pt row so the diff keeps the space.

Wide PR Summary layouts place a `dockBorderLight` vertical hairline midway through
the existing gap between the reading column and details sidebar. Stacked layouts omit it.

The PR detail panel follows the ChatGPT pull request reference: an open reading
canvas, a compact skin-shaped shared tab strip (Summary, Changes with line totals, Reviews),
and a quiet action toolbar. Before wrapping, the header drops tab line totals and
uses compact icon actions. At phone-like widths, compact tabs and actions
form left-aligned rows, with actions wrapping further when needed. Watch, GitHub,
Refresh, More, and Merge remain
available. Line totals remain in the summary. Repository/number, status, title, author/freshness,
and base ← head branch direction sit above the content without an overview card.
At 840pt and wider, description and Activity occupy the reading column while a
280pt right column holds Changes, reviewers, checks, readiness, and metadata,
separated by hairlines. The comment composer follows all summary sections, including in narrow stacked panes. The reviewer picker uses a searchable checkbox list with a stable list area and an explicit no-match state. Reviewer and metadata pickers center initial loading in the list area. Narrow panes stack these sections. File categories are
available through the Changes disclosure. The shared metadata and breakdown views
support an embedded presentation; Issues retains its existing card treatment.
Metadata editors use aligned checkbox rows for labels and assignees, a stable
scrolling list with explicit empty and no-match states, and a labeled development
lookup. Review changes is available only after a selection changes.
The Reviewers section includes requested reviewers and authors of submitted
reviews, including bots, without duplicates. Incomplete review history is identified.
Pull request lifecycle, checks, and lifecycle activity events use shared status
icons; unrelated activity retains its actor avatar.
Activity comments render supported GitHub HTML as Markdown, hide HTML comments,
and retain literal HTML inside fenced code.
The Merge toolbar dropdown opens the shared landing controls in a popover,
retaining requirements, permissions, confirmations, expected-head checks, queue
state, and merged-branch cleanup. More contains Generate review guide, using the
existing separate-conversation flow with the default profile. A current guide
exposes Read review guide beside Reviews. Generation tooltips identify Hermes
Agent's bundled `github` skill and its code-review workflow. The request tells
Hermes to load the skill and `references/code-review.md`, report unavailability
instead of silently substituting a review, and keep analysis private without
checkout, file edits, or GitHub writes. Activity uses the shared individual event
surfaces. The comment editor and submit action occupy separate rows.

On the standalone Pull Requests page, a floating bottom-right panel is titled “Chat” and reuses `ConversationTranscriptView`
and `ChatComposerView` from session chat, including message bubbles, Markdown,
activity, reply actions, approvals, clarification, attachments, and send/stop controls.
Minimized chat is a compact Chat · #PR button, at most 200pt wide, with the transcript
and composer hidden. Clicking it opens the transcript and composer and focuses the
input. The header minimizes the entire panel; drafts and attachments stay in the
PR conversation model. Typing or sending expands it.
Minimized and expanded chat float over the page without reserving a bottom strip;
the content viewport continues to the bottom edge in Summary, Changes, and Reviews.
Only the panel has a background; PR content remains visible and interactive around it.
Expansion is immediate, without width animation; the row stays leading-aligned.
The drag preview captures the complete rendered tab, including its background and close action. Each PR has an independent presentation model over
Hermes-owned history. Herm saves only the PR-to-session reference (profile and stable
session ID), so reopening the PR after navigation or an app restart resumes the same
conversation rather than creating another one. A new conversation uses the explicit
`default` profile and the PR’s local project path when available. Every composer
submission includes current PR context. The selected workspace conversation and its
draft and attachments remain untouched. Open conversation navigates to the linked
session. Missing or unavailable history uses the standard session recovery behavior;
a failed resume never silently replaces the linked session.

Session PR inspector tabs, including expanded code review, omit the floating chat
panel. Pull request and issue tabs own their scrolling without an extra enclosing
gutter. Their toolbar offers Attach to chat, staging current PR
context in the existing session composer without sending or replacing the draft.
Reattaching updates the existing chip. Compact toolbars use a labelled icon action.
The standalone Pull Requests page and the repository overview offer an icon-only Attach to chat
menu. Issues group the same menu with refresh, GitHub and a distinct paired-bubble action for the issue chat. Issue chat links read
Start chat, or Open chat once linked. Links on GitHub pages open in the external browser; the
in-app browser opens only from a chat's inspector. Window back/forward restores the GitHub section
and selected pull request, issue, or repository.

The Changes group classifies current loaded file paths, with mocks/fixtures
preceding tests, then docs/configuration/code/other. Totals lead the group, followed by compact rows with category, file count,
additions, and deletions. Binary files count even with zero line changes; renames
count once at the destination path. The totals explicitly label loaded files for incomplete/unknown coverage, with a
coverage explanation below the rows. Unverified revisions show unavailable or
loading text instead of presenting stale totals. Review files opens the Changes tab.
The Changes tab centers its loading indicator and message in the available content area beneath the fixed header.
Blue denotes informational context, violet merged outcomes, amber pending or
blocked work; green/red remain line additions/deletions and success/failure.
Color always accompanies text. All skins resolve the shared semantic colors.

Both modules use the existing Dock canvas, cards, disclosures, modal editor,
button styles, color tokens, and 12pt body typography. Metadata uses the same
Labels, Milestone, Assignees, and Development presentation in each
feature. An empty assignment, restricted access, loading, and a failed refresh
must be distinguishable. Provider permission failures retain the edit draft.

Readiness presents independent state/check/review/conflict facts. Successful
checks never conceal a draft or conflict. Conflict-file analysis is explicit and
labels the analyzed revisions. Landing controls confirm the item/head and show
requested, waiting, queued, failed, and merged results honestly. Description,
comment, review, and edit-preview Markdown use the chat's canonical native
rendering pipeline and follow the active theme.

Pull request filter labels stay on one line at their intrinsic width. When tabs
show merged history, the label is “Merged”. Session lists include repository-scoped
merged PRs from the last 14 days, independent of the signed-in user's involvement.
Session PR and issue rows and selections belong to the current repository; a switch
clears the previous projection. A failed same-repository refresh may retain rows
only with a visible last-loaded warning and refresh action.
Merged-history failures keep open PRs visible with an unavailable message. When tabs
cannot fit, use the shared menu picker showing the selected filter. Session pull
request toolbars follow the Issues list layout: full-width search first, filters
and refresh below, 14pt horizontal gutters, 8pt row spacing, and a canvas background
with a bottom hairline. Use unmodified shared tab/menu controls without extra tracks
or outlines.

Pull request and issue headers expose Open on GitHub through their dedicated
external-link button only. The item actions menu keeps editing and Copy link
without duplicating the open action.

The Code toolbar exposes review actions through a 28pt ellipsis icon using
`DockMenu`, with “Review actions” help and accessibility text.

The Reviews tab separates thread browsing from the review composer with a quiet
divider. Thread filters wrap below the title in narrow panes. Loading, unavailable,
and empty thread messages share a stable content slot; empty threads explain where
to add line comments. The review type sits beside “Your review”. Write and Preview
share one bordered input surface, with a visible editor prompt, character limit,
and a trailing primary submit action. Empty preview explains that no text is present.

Assigned GitHub metadata uses `DockMetadataPill` and the shared `DockChipFlow`
layout. Pills wrap within the detail pane; empty, loading, and unavailable
messages remain plain text. Linked pills preserve their navigation actions.

The PR landing card lists known merge blockers beside the disabled action.
Use provider review decisions and named check results; when GitHub only reports
a generic blocked rule, say the exact requirement is unavailable and link to
GitHub. Do not send users to another card to explain a disabled merge action.

Pull request readiness, metadata, and count pills use regular-weight text.
Conflict emphasis comes from its warning color and wording, with regular body
weight. Keep the established emphasis for page, section, and PR titles.

GitHub activity and discussion rows show a 24pt circular provider avatar beside
the author when its URL is supplied. Reserve its size while loading, use the
existing user-icon fallback on failure, and keep the author name visible.

GitHub Details uses the same content-section header typography and leading alignment as Description, Checks, and Activity.

GitHub Details uses aligned label/value rows with a 104pt section-label column,
wrapping values, and trailing edit actions. Recovery text stays beside the
affected value. Landing method/actions wrap together; blockers use warning icons and regular-weight text
below the shared readiness divider. Header refresh uses the
shared 24pt icon control with its pending state in place.

Readiness uses a compact aligned 64pt label column. Freshness
occupies the header action slot. Show conflicts once in the Merge fact with a
warning icon and regular-weight text; recovery actions wrap below a divider.

`DockIconButton.size` is the final control footprint, including its surface.
Do not apply a padding-bearing button style around an already sized icon.
GitHub header icons and Attach to chat use 28pt height; section actions use
24pt. Match their neutral resting surfaces as well as glyph sizes.

GitHub state switches keep a reserved spinner slot beside Open/Closed/History.
Issues uses loading rows while a changed scope is fetching and a loading label
in the existing count/status slot. Keep prior results for recovery, and disable
the state selector during the active request.

PR actions must be supported by the current item state. Conflict analysis and
resolution belong only to open PRs with provider-confirmed conflicts; failed
checks and unknown mergeability are not conflicts. Omit the Readiness recovery
action row when it has no work to do. Closed PRs offer Reopen. Merged PRs show a compact success/remote-branch cleanup
card instead of merge controls. Status mutation requires provider-confirmed edit permission.
Empty check data is “No checks” only when coverage is available. Activity counts
come from the rendered timeline items, including reviews.

GitHub asynchronous actions show pending feedback inside their existing control:
28pt item-action menus, 24pt section refresh icons, and compact save/reply/resolve
buttons. Show the spinner only on the active action and disable conflicting
submissions until it finishes. Failed choice loads replace loading with Retry;
never leave a spinner running after an error. Preserve staged edits on failure.
Capture the confirmed request before dismissing a dialog. Apply provider write
results before background refreshes, and reject older reads that would undo them.

PR diff file rows contain the disclosure, file path/status, and change counts.
Do not add local Viewed switches or repeat a page-wide progress count per file.

Landing uses GitHub's merge state to enable merging. `UNSTABLE` is mergeable
with non-passing checks; show those checks as warnings, not inferred required
blockers. Keep provider-reported blocks, permissions, reviews, drafts, queues,
and expected-head checks. Use the compact method menu and a small primary merge
button; recovery links name checks or requirements according to the situation.

A confirmed merge updates shared PR state directly from the mutation response;
stale REST/search results cannot undo this terminal state. Keep the selected PR
detail visible after its open-list row disappears so branch cleanup is reachable.
Offer Delete branch only for a merged PR with an unchanged, non-default,
unprotected remote head and provider-confirmed deletion permission. Confirm the
repository, branch, and revision; compare-and-delete the remote ref, preserve
local worktrees, and keep a failed deletion separate from the successful merge.

PR Summary shows the description directly beneath the title/author using the
canonical Markdown view, without a card or a redundant Description heading.

GitHub label pills use the repository-provided six-digit RGB color as their fill
in both item details and label editors. Keep the shared pill geometry and regular
text weight; choose black or white ink for maximum contrast. Invalid/missing
provider colors retain the neutral theme treatment. Other metadata stays neutral.

Session PRs and Issues tabs appear only after Git is verified for the session's local repository or worktree. If that context becomes unavailable, the conversation returns to Chat.

### Empty session inspector

Use the shared card button style for tool, plugin, and Conversation cards. Hover and keyboard focus highlight the surface and edge while titles, details, and symbols retain their skin colors.

The third panel allows closing every tab, including the final tab. No closed section
is rendered or forced back into the strip. With no tabs open, show a compact
“Open a new tab” heading and actionable cards for Browser, Terminal, Explorer,
Canvas, Artifacts, Source Control, and Timeline, plus Talk and, when the session has a
GitHub repository, Pull requests and Issues. Talk renders the voice stage and
runs voice only while its tab shows; leaving or collapsing the tab ends it, and
Talk never reopens on its own after relaunch. Pull requests and Issues show the
repository list; picking a row shows its detail over the list with an **All pull
requests** / **All issues** link back. Cards are ordered by use: Talk,
Conversation, Terminal, Browser, Explorer, Canvas, Source Control, Pull requests, Issues,
Diff, GitHub, Artifacts, Timeline, then the simulators. Every card reserves two
detail lines so the grid's rows share one height. Cards use existing section icons, theme
surfaces, and 12pt title/detail text; they adapt to one column in narrow panes.
Show up to six available choices initially. Show more reveals Source Control and
the remaining choices, including plugin panes. Show less collapses them again.
The tab strip, + menu, and panel toggle keep their positions. The Conversation
card and the + menu’s Conversation row share the split-view picker for sessions,
Bot chats, and group chats. `SessionInspectorNewTab` defines the choices for
both surfaces. The other cards reuse the existing section-opening actions.
Terminal foreground-job confirmation and
Command-Shift-T reopening continue to apply. Empty state persists on restoration.

### Native review and local workflows

Repository universe opens from Source Control. Compare local worktrees and
explicitly chosen repositories read-only. Show unavailable status rather than a
clean count when a read fails. Keep the lexical index coverage visible. Source
locations and relative imports link to the file that supplied the evidence;
shared imports are not callers. Large tiles show their share of changed lines.
History and PR treemaps use reported additions
plus deletions. Binary files remain separate; a missing patch is not proof of
binary content. The Tests lens compares two local JUnit reports in memory and
prepares a focused request without executing it.

The diff ruler separates additions, deletions and private notes. Pointer previews
reuse the open comparison's hunk positions. Hovering a treemap updates the
highlight within its existing file layout. A click on the ruler or the
focused Go commands moves by hunk and announces the position. The note editor
keeps keyboard ownership. Sending selected open notes keeps the private checklist;
Submit review never includes it. Locate requires unique side and source context.
For an ambiguous match, retain the excerpt and confirm a new selection before
replacing the anchor. Local and PR tree filters identify their scope and count.
HTML beside a diff is the local working copy with page scripts and network
resources disabled. Long Markdown previews navigate by heading occurrence.

This turn requires a verified local interval, including edits outside Herm. Show
reported workers and their tool events at file scope only. Neither time nor a
file report establishes who wrote a particular line.

Shortcuts identify projects and sessions by gateway, profile, and record ID.
A project shortcut opens a new session with editable prompt text. Task creation
and approval answers require confirmation. Approval dialogs omit request details
and confirm the same gateway connection, record, and execution generation before responding.

Shared diffs use the existing Dock canvas and code tokenizer. Newly opened files start at horizontal offset zero after the line-number gutter is laid out. File navigation remains
flat, with a 220–360pt expanded navigator and a compact picker in narrow contexts.
Split presentation falls back to unified below 520pt without changing the preference. Both split panes scroll vertically together without requiring focus. Split rows use the taller rendered line so corresponding old and new lines stay aligned when code wraps. Large split and unified diffs measure wrapping in the background and update during resizing. Split columns update together. Horizontal positions remain independent.
Full-width expanded review headers reserve the navigation rail plus traffic-light
clearance. File titles show the filename with its parent path as supporting text.
Diff toolbars use the standard Unified/Split tab treatment and 28pt shared
icon controls for wrapping, Find, context loading, and expansion. Wrap retains
an active tint and an accessible On/Off value; context loading uses an in-place
spinner. Every icon has a descriptive tooltip and accessibility label.
Long-line wrapping defaults to on in shared diffs, pull request reviews, and the
repository code editor. Keep the wrap controls available and honor saved preferences.
The code editor shares its line index with the status bar and updates that index
from native text edits.
Unified/Split choices reflect the visible layout. Panes under 520pt and one-sided
diffs disable Split and
render a single full-width source pane. Escape closes the expanded file review.

Expanded review uses the existing workspace/modal treatment and restores the source
conversation. Read-only code has native selection, Find, and line-number gutters;
private revision notes are distinct from provider review comments. Highlighting
diff text (or "Add revision note" in the context menu) opens a note popover anchored
under the selection's last line, matching the markdown/text annotator; click-away
discards it. Saved notes tint their rows and draw an accent gutter bar; clicking an
annotated row reopens its popover with Delete. PR diffs expose
keyboard-accessible + actions in the line gutter. Selecting a line opens an in-file
review editor with captured source and an old/new line label; it stays available
in expanded file review. Saved comments remain private, editable drafts beside the
file and in Reviews until confirmed batch submission. Reviews leads with the
summary and Comment/Approve/Request changes choices, explains disabled submission,
and places thread history below authoring. Narrow PR headers wrap actions beneath
the tabs so navigation labels remain readable. Expanding local
context validates the captured comparison and never combines stale source silently.

Review guides are the single AI-review entry point. The PR header has no separate
Prepare review action; Attach to chat supports general conversation context, and
the guide provides Open review conversation for follow-up. Review guides are
explicit requests in a separate Hermes conversation. Generation
offers the visible reviewer roster only when Bots is enabled and current, with a
default-bot fallback. The guide opens immediately in a stable reading container;
its waiting state explains automatic refresh and provides conversation access.
Saved replies refresh while visible, retain prior content during empty/error
refreshes, and reset on profile/session changes. Body copy uses regular-weight
Markdown in a bounded reading column. Generated
explanations never become verification evidence. Source changes invalidate their
references. All review and comparison source stays bounded in memory; durable stores
hold only user drafts or presentation references.

Terminals are owned by the session-scoped terminal workspace store, not SwiftUI view
lifetime. Switching sections or conversations preserves shells. At most four split
panes are visible per group. Closing an active foreground job requires confirmation.
App termination stops all owned shells; restored tabs start fresh shells. Terminal
excerpts are user context and never count as verification evidence. Bursty output
reaches the terminal in order over short batches so the workspace can handle input
and scroll events between deliveries.

Source Control has no project Actions menu, saved-command editor, model-comparison
launcher, or project model overrides. New chats use the selected model or Hermes default.
Preview discovery is limited to
Herm terminal process descendants and never opens a server automatically. Desktop
capture stages one explicit window in a draft, with optional app text off by default.
Capture failures retain the draft. Saved prompts restore for editing without sending.
Each saved prompt is one divider-led row with a two-line preview, a labeled Restore action
and a More menu for Copy link and Delete, which asks first. Naming is off until the
composer holds a draft. New plan in the footer opens Goal tree or Decision tree.
Attach conversation excerpts keeps search and conversations on the left. Choosing one
highlights its row and loads its messages on the right; the attach button counts the
selection. Loading, empty and failed states stay in the message pane, with Retry on failure.
Prompt playground inserts typed context at `{{context}}` or appends it to saved text.
Compare two recorded replies in the current chat by model and optionally exact input
text. Show each original input beside its output. Never restore attachments, switch
models or send requests from this preview.
Goal tree expands one milestone at a time and traces its tasks to the goal.
Decision tree compares alternatives, assumptions, cost and risk. Save draft plan records
the comparison and only the chosen branch’s checklist as a new saved prompt. Neither
editor changes the active composer or sends a message.

PR watching stores stable references, respects notification preferences and quiet
mode, and performs provider reads only. Changing window visibility adjusts the
next check from the time of the last completed read. Keep any in-flight check
and respect the provider’s retry deadline.

Preference rows put the title and explanation in the leading column. A trailing
`SettingsPreferenceSwitch` uses the row title for VoiceOver and shows it only once.
Chat → Replies contains Generative UI. Optional capture text belongs to
Privacy & safety → Window capture. Do not place capture
permissions in the reply-presentation group. Compact diff controls wrap using the
shared flow layout, and long revision notes put editing actions below their text.
Terminal panes retain their preferred split axis but stack vertically when a horizontal
split would make them unreadable. Pending model-comparison launches disable sheet dismissal, including Escape.
Visual acceptance includes inspecting the exported native fixtures, not only checking
that export succeeded. Check compact and workspace widths across light, dark, Glass,
monochrome, and motion-free themes. Settings fixtures include an established preference
row beside the new controls so alignment and control treatment can be compared directly.

Private revision-note popovers are 340pt wide: file and line metadata, a note well,
then trailing Cancel and Add/Save (⌘↩) actions. Changed-source notices use a warning
icon with quiet supporting text. Saved notes surface as a note icon with a solid
accent count badge at the leading edge of the review toolbar (the PR code toolbar,
or each file diff's toolbar when no header hosts it), shown only while notes exist.
It opens a list popover with "Send to chat", per-note location, Remove, note text
and stale-source status. Explain why sending is unavailable in the button's help.

Terminal Previews uses a compact, surfaced globe/label/chevron control with a
closely adjacent vertical-dots terminal options button
and a shared 320pt themed popover. Its header owns refresh feedback; rows separate
process names from monospaced loopback addresses and include an open arrow. Empty,
checking, and failed discovery occupy one stable slot. Failed refreshes retain
previous rows with an explicit stale subtitle. Discovery pauses under hidden surfaces
and rejects results from a previous terminal scope. Opening remains an explicit click.

Browser uses the session composer exclusively. Attach Page stays visible in the
responsive toolbar and stages a removable context chip without sending or changing
the chat draft. It captures the title, URL, shared Chromium tab ID when available,
and selected text as untrusted page context. Reattaching the same page refreshes
its chip; navigation does not silently change attached context. Async selection
capture is discarded if the session, page, or tab changes. The action shows pending
feedback and is disabled on blank pages. Annotation and attachment stay in the
toolbar at every width; More retains console-context actions. Herm opens additional
pages as Browser tabs rather than a separate agent-tab switcher.
WebKit batches console errors while keeping the latest 50 lines available to attach.

**Browser review pins.** In Chromium and WebKit, Annotate adds up to eight
numbered pins per page. A trusted click opens the themed note editor. Return
adds a pin, Shift-Return inserts a newline and Command-click pins without a note.
Escape dismisses the note or exits annotation mode, keeping collected pins.
Choose a marker or the floating Review pins button to open the popover.
Each row supports editing, inclusion and removal. Add to draft appends one
removable context and available crops to the current composer, preserving its
contents and leaving unchecked pins available. Only the user sends the draft.
Keep each crop linked to its pin by attachment ID. Resolve image numbers from
the final attachment order for both the outgoing message and the transcript.
Removing a crop keeps its note and drops the image reference. Restore the same
associations when a saved prompt or interrupted send creates new attachments.

Pins stay in memory. Navigation, reload and changes of owner invalidate pending
captures and unstaged pins. The bridge accepts only the current document ID
from the isolated main frame. Capture one visible crop at a time, capped at
640 pixels on the longest side. Show a text-only pin when capture is unavailable
or the selection includes form fields. Position markers together on scroll and
resize, with no idle timer. Editing notes updates the tray independently of the page.

The Browser toolbar uses 28pt controls and a compact themed address field. It
first collapses viewport labels; phone-width
panels give the address a full-width row above navigation and viewport actions.
Browser has no Local Previews control or discovery polling. Auto follows native
page bounds on every resize without reloading. Phone (390 × 844) and Tablet
(768 × 1024) offer portrait and landscape CSS dimensions scaled to fit both axes.
Desktop keeps a 1280 or 1440 CSS pixel width and follows available height.
The wide toolbar offers a full-screen toggle, also available in More at every
width. A native full-screen window hosts the same page until exit or close.
Panel changes that leave CSS and capture geometry unchanged skip Chromium
metrics updates. WebKit sizing belongs to its native page container;
Chromium’s canvas reports frame changes directly rather than waiting for a
subview layout pass. Chromium keeps the emulated viewport and device scale while
streaming high-quality JPEG frames sized for the visible page. Large previews
cap each frame at the pixel count of a 1920 × 1080 image. Every frame is eligible
for capture so a single click or keystroke can repaint promptly. The socket
callback enqueues Chromium's frame acknowledgment before checking eligibility or
reading image dimensions. A busy canvas decompresses the newest pending image
and retains a candidate from the preceding size during a resize. Visible canvases
share the decoded image as layer contents. Blank WebKit tabs keep the full page
area available and create their native web view on navigation. Hidden canvases
release their previous image and restore the browser's cached frame when shown.
Unchanged navigation state
does not publish workspace updates. During a window or divider drag, Chromium
fits the existing frame to the panel. Releasing the drag updates the viewport
and restarts capture at the settled size. The preview keeps the last usable
frame if Chromium briefly sends pixels from the previous layout. It retries
capture once when the first frame has the wrong proportions or resolution.
Chromium emulates page focus so focus rings and carets show in form fields.
While Hermes drives, the page gets a 2pt accent
frame and an accent "Herm" cursor that glides to each pointer move, click, and
focused field Hermes produces in the main frame; clicks spread a ring. The
cursor never takes input. A leading horse marker in an agent page title appears
as a themed pointer icon in the tab. The cursor's last position remains visible
between tool calls and survives reopening or resizing the pane. Taking over, using
the page, or changing pages clears it.
Pointer and focus events in supported nested and cross-origin frames map into the
same page coordinates. Unavailable frame geometry suppresses the affected cursor
event without blocking the browser. The browser owner tracks tool-call identity
and input control even while the inspector is hidden; page scripts cannot create
trusted pointer events. JavaScript-only work retains the activity indicator without
an invented cursor position.
Reduce Motion jumps the cursor and drops the ring. Auto rounds
CSS viewport dimensions down to whole pixels and aligns the page origin to the
backing pixel grid, preserving 1:1 text rendering in fractional panel bounds.
Device previews scale down only when needed to fit. Screencasting stays paused
while the pane is hidden. The viewport menu stays visible and names the
selected CSS width; its accessible label includes the device preset. Page loading
uses a reserved address-field spinner and a slim indeterminate track over the
toolbar’s bottom edge; Reload becomes Stop in the same footprint. Navigation
failures and the agent-offline notice overlay the page below the toolbar,
preserving the browser viewport and page geometry through recovery.
Retry and dismissal stay local to the failure. Empty tabs offer address
entry. Back/Forward availability follows each engine’s live history, including
same-document changes. Copy Address, Open in Default Browser, and Sign Out of All
Sites live in More. Sign-ins stay within each Hermes profile's native Chromium
and WebKit stores; sessions of that profile share them. No cross-profile sharing
controls or browser Keychain unlock appear. Sign Out of All Sites is disabled
while its reset is pending. The agent canvas mirrors the page's cursor shape and opens
`<select>` dropdowns as a native menu anchored on the field, since headless
Chrome paints them where the screencast can't see. Frame capture follows the visibility of its canvas, not app activation. Hiding the canvas does not close the page or interrupt browser tools. When Hermes starts browsing or
shows a page, the inspector expands to the Browser tab; Settings → Browser →
Use Herm's browser (a switch, on by default) turns that off and sends shown
pages to the default browser. Either way, the Browser tab is already listed in
the chat whose agent browsed, including background chats, when its inspector opens.
The same holds for simulators launched, Canvas artwork saved, and tabs requested by
an agent: listing a tab never expands the inspector or takes focus.
A Browser or Canvas tab the user closes stays closed until the agent's next turn.
With the Herm agent plugin enabled, the switch also blocks recognized terminal
browser launches and desktop control calls targeting external browsers. The
agent reports unavailable browser tooling rather than showing a substitute UI.
While Hermes drives the page a tide runs at its edges: a steady 2.5pt accent
line, backed by a canvas-colored hairline so it reads on any page color, and
a 22pt inward glow that swells and ebbs every 3.2s, so a page it is
only reading still looks driven. The bottom pill reads "Herm is using your
tab". Each Hermes click adds an action pulse: a ring grows from the click
past the farthest corner and the page edge flares, then both fade (Core
Animation, about 1s). Reduce Motion holds the tide still and skips the
pulse; Take over clears both.
Hermes' `focus_pane` and the `herm_inspector` tool reveal other tabs the same
way, through the session tab request; they never add a tab the chat can't show.

PR list rows separate repository/number, title, branch, and readiness into a clear
reading order. State icons use green for open work, neutral ink for drafts,
violet for merged work, and red for closed work. Leading marks describe lifecycle
only. A separate readiness badge uses amber for conflicts, red for failed checks,
pink for requested changes, violet for required review, and neutral ink for missing
checks. Terminal lifecycle takes precedence over old readiness results. Selection has an accent leading marker as
well as the shared selected surface. Status controls pair a state icon and
readable semantic ink with a quiet tinted surface. Reviewer assignments use
`dockReview` teal, which resolves to deep ink in light themes, bright ink in dark
themes, including Monochrome and E-Ink. Description prose stays within an
820pt reading measure while its surrounding card fills the pane.

### Calendar workspace

**Weekly workload.** Where can I fit work this week? Week aligns seven local days on one ruler. A solid bar shows timed events from enabled calendars; a split bar marks concurrent time. Two events from 9–11 and 10–12 count as three hours of events, one overlapping. Reminders and projected runs are points, not durations. All-day items count toward the day only. Search and type filters narrow counts, points and inspector rows, never the underlying event time. Select a time band by mouse, keyboard or VoiceOver to see the longest gap between events and inspect matching items in the existing agenda. Expand a future event to review Schedule prep; selection never submits a request. Choose the date or Whole day to return. Plan in chat always includes the complete day. Narrow windows drop the title preview and stack the inspector below the tracks. Missing access or a pending range shows a notice and dashes, not a guarantee of availability.

The daily timeline separates projected starts, timed events, recorded claims and decisions. Mark simultaneous starts and collisions with timed events, not inferred durations. Today’s briefing combines overnight claims, pending decisions and upcoming items. Review action uses a local-output, one-time automation draft bound to the shown gateway and profile. Confirmation applies to scheduling, not execution.

Use the Attach to chat icon beside the labeled task and scheduling actions in the item inspector.

Calendar and Reminders permission requests require an explicit Connect or enable action.
Never reset macOS privacy decisions; denied access exposes Privacy Settings immediately.
Page construction and cleanup must not initialize microphone capture. Cancelled voice
startup must not advance to another permission request.

Week and Month share a search row with Agenda, a weekly list grouped by date.
Search matches titles, source names, and locations within the displayed range;
a type menu narrows the projection and the reset arrow clears both filters. The month heading
opens a date picker. Agenda rows select the day and expand the item in the inspector.
Calendar prepares the date index in the background. Search and type changes
reuse it for the same range and sources. The current range stays visible while a
filter updates. A new range shows loading in the agenda until its index is ready.
The inspector separates all-day items from the schedule and labels overlapping timed
events using all enabled sources before search/type filtering. Touching event boundaries
do not conflict. Plan in chat includes the complete selected day from enabled sources.
Conflict markers reuse the selected day's results when only the search or type changes.

Calendar uses the shared semantic palette for item identity: `DockCategoryTone.event` blue for events,
`.reminder` amber for reminders, `.automation` violet for scheduled agent runs,
and `.task` teal for Kanban. These are category accents, not lifecycle status.
EventKit calendar/list colors take precedence for Mac items; icons and source labels preserve identity.

Keep the month/week grid dominant beside a 340pt daily agenda. Weekends have a
quiet surface tint; today has a filled date circle and selection has a tinted
cell with a top rule. Day cells are keyboard-focusable buttons. Event chips show time above title with a quiet category tint. The daily agenda is a divider-led list with an aligned time column, category icons, and expandable details/actions. Selection uses the skin accent; category identity stays in icons. The compact category legend sits below the grid without adding controls.

Date navigation keeps Today in a fixed slot, disabled on today. The toolbar
wraps into two rows when needed. Narrow windows stack the grid and agenda in a
scrollable workspace. Very narrow grids show category icons and item counts
instead of truncated event titles; full titles remain in the daily agenda. Agenda headers show the selected date and actual item
count. The Mac connection prompt follows the schedule and describes confirmed notch voice writes.
Agenda and
selected-day lists mount individual rows on demand, keeping their existing day
headers and selection. Apply the day selection treatment once to its header.

### Activity usage heatmap

Select a reported day by square or menu to inspect work on the reporting gateway. Activity dates may differ from session-start usage dates. Work’s project trends follow its period and gateway and show linked chats and task completions only. Do not assign gateway-wide tokens to projects.

Project trends answers “which days did this project move?”. Each day is a divider-led row: date, a bar
measured against the busiest day shown, chats and completed tasks, and the day's usage for All projects.
Selecting a row opens that day in Day detail. The project menu shows folder names, adds the parent folder
when two match, and keeps the full path in the option's detail line. Rows, menu and dividers share the
edges of the card below.

Activity → Spend shows the yearly usage heatmap above the fixed 30-day spend report.
Tokens, Cost, and API calls select the measured intensity; hovering a day shows
its reported usage. The year loads independently of the spend report
and reloads with Refresh. No date-range picker is shown. Missing reports show an unavailable state; failed
refreshes retain the last successful heatmap with a stale diagnostic.
Space month labels according to the available width and text scale. Skip
crowded labels while retaining all daily cells. Draw hover feedback over the
grid so the calendar and its labels stay in place as the pointer moves.

Issues follows the PR overview hierarchy: repository/number and a labeled state,
16pt page title, author, then assignment/freshness separated by a hairline. Open
issue state uses `dockInfo`; closed uses `dockMerged`, without implying a merge;
unknown state remains neutral with a question icon. Assignments use `dockReview`.
List rows use an unfilled lifecycle icon and show number/freshness, a 12pt semibold title,
then plain neutral state text and assignment; omit repeated colored icon discs and state pills. The
detail overview retains one tinted state badge. List selection has the shared surface plus a leading accent marker. Repository scope
moves below intrinsic-width filter tabs when horizontal space runs out.
The default open Issues list combines the viewer's authored and assigned issues with open issues from their GitHub repositories and local projects. Issue searches exclude forks and their original repositories; repository search or fork-status failures report partial coverage.

Issue Description precedes Details in a shared Dock card, starts expanded, and
uses the canonical Markdown renderer within an 820pt reading measure. Conversation
uses one grouped timeline card, with loading/empty/unavailable in a stable content
slot and refresh feedback inside its 24pt control. Leave a comment is a separate
card: Write/Preview share an input surface, with a visible prompt and empty-preview
message. Character count and Post comment sit below the editor. Preserve drafts,
confirmation, posting feedback, and provider-authoritative metadata editing.

### Activity workspace

The month overview links its busiest recorded day to Day detail. The event count covers sessions, completed tasks, commits, and automation runs; usage-only days do not qualify.

The gateway picker changes which Hermes agent supplies Activity. Remote Work
shows that gateway's sessions, usage, tasks, and automations without reading
local repositories or the Mac's GitHub history.

Opening an Activity tab refreshes the data the tab uses. Recent activity history
refreshes while Office or the Chats dashboard is visible.
Activity Work retains source data for the three most recently visited months.

In Activity → Work, switch between Daily and Hourly charts for a week or month.
Select a daily bar to open that date. Select a count under Recorded work to filter
by category, or select failed runs to see only failures. Search across titles,
repositories, PR numbers, commit hashes, task assignees, and automation names.
Select the category again to clear it. Charts and usage retain the full period.

In Spend, the 30-day report has Cost & tokens, Models, and Tools & skills tabs.
Search Models by model or provider name and rank matches by tokens, estimated cost,
API calls, or sessions. Bars compare the selected measure against the largest match.

Work shows wrapping day metadata.
Its adaptive Usage grid shows reported input, output, cache-read and reasoning tokens,
API calls, usage sessions, estimated cost, and the number of days with usage reports.
Missing usage is explicit; reasoning tokens are not added to output totals.

Work's Recorded work comparison uses labelled buttons with count bars for PRs, tasks, commits,
sessions, and automation runs. Do not sum overlapping categories or describe event-hour
buckets as focus time. A checkmark and a labelled Clear action identify the active category across themes. Failure counts include only reported failures. Titles and metadata
use separate wrapping lines in record rows. Empty hourly charts announce no events.
A failed month switch settles in the existing detail container rather than leaving a spinner.

Spend's cumulative cost chart and reported-day average use daily conversation buckets;
missing dates are not inserted as zero, and background costs remain separate. The chart
uses the shared teal role, date and USD axes, and accessible point values. Tools/Skills
retain one adaptive layout and expose their full reported lists through Show all.
Spend's five token totals use a normally measured grid at narrow widths, avoiding
height estimates that overlap the following section. The heatmap omits a clipped
opening month label when it would crowd the next month.
Work's selected-period projection is reused until its data/date/scope changes. The
detail pane observes Work Activity data and pauses row hover during scrolling. Long
record sections mount lazily. In-flight month reads are shared, obsolete reads are cancelled,
and successful sources have a one-minute freshness window. Runtime rebinding clears
Work caches. Spend's refresh task awaits provider accounting after its independent yearly
read, so a slow provider response cannot permit overlapping page refreshes.

Activity navigation uses the shared pulse waveform icon.

Work retains its pinned calendar and scrollable detail pane. The calendar starts
with a labelled month overview of shipped work, sessions, and active days. Its
heat cells and shipped meters use `dockReview` teal; sessions and hourly rhythm
use `dockInfo` blue; automation uses `dockMerged` violet. Failed runs keep
`dockWarning` amber. Legends, row icons, and counts preserve meaning without
color. These category accents reuse the shared appearance-aware palette and
remain colorful in every skin. Refresh errors occupy the existing
toolbar status slot; initial unavailable content retains a stable content area.
Work's scrolling content reserves 16pt of trailing space; Spend is opened from
the top Activity tab rather than a duplicate link inside Work.

A summary card sits below the Activity calendar in the left scrolling column on
wide windows, and after the detail sections in the narrow scrolling pane.
On narrow windows Day and Week pin a single week. Month scrolls the full calendar
with the report so the details remain accessible in short windows. Selecting any
calendar date opens Day.
The wide calendar column scrolls within its viewport below the Activity header.
The wide calendar column retains 16pt of bottom content padding so the summary
card clears the viewport edge when scrolled to the end. It
summarizes the selected Day, Week, or Month using Apple's on-device model, with
bounded metadata samples and full recorded counts. A week crossing a month edge
uses only the loaded month's records. Changing period cancels the previous request;
empty, loading, stale, unavailable, and retry states retain the same card container.
Summaries use the shared `MarkdownMessageView` at body size, preserving paragraph
and list breaks. Generation requests a short overview and 2–3 bullets with bold
labels, up to 90 words, focusing on concrete changes rather than repeating totals.
Apple Intelligence attribution uses the shared `OnDeviceAssistNotice`: a content-width
neutral badge with 6pt horizontal and 3pt vertical padding. Center the 12pt orange
info icon from `DockAccentColor.orange.color` vertically beside the `dockMetadataText`
body label. Reuse it for Activity and notch
summaries, automatic title information, and Apple Intelligence settings.
Generated summaries show “Generated by Apple Intelligence” with help explaining
local generation and possible inaccuracies. Existing reply summaries retain that
attribution in notch detail, approval notifications include an accuracy notice,
and session title help explains automatic naming.

Today uses a 24pt filled date badge with `dockOnAccentText`, a 2.5pt skin-accent
cell outline, and a light accent tint in every scope. Other selected days retain
the thinner selection outline; today's marker remains visible independently of
selection and activity. Date rows keep the same height, and VoiceOver names today.

Day, Week, and Month use the same detail sections for merged PRs, finished tasks,
commits, sessions, automations, and usage, projected from the selected daily buckets.
Range totals retain their underlying records, repository counts, and navigation
actions. Rows in Week and Month include a date as well as a time; every capped list
offers Show more. Usage-only periods remain visible even with no event records.
The hourly chart sums the selected days; longest stretch is the longest within one
day, never a continuous stretch across midnight. Range-specific day bars, weekday
patterns, and assignee summaries remain available below the shared details.

Pull requests merged keeps its total and individual PR links in every scope, with
per-repository counts above the list. Reuse the commits section's repository labels
and count bars, sorted by count descending and repository name ascending.

The 30-day report loads before yearly analytics; both loads belong to the model
and survive tab changes. Reopening within one minute reuses successful reports;
explicit Refresh reloads both, sharing any in-flight request. The refresh control
stays pending through the yearly load. Failed loads settle to unavailable or stale
content, without showing old errors alongside active loading messages.

Spend leads with the yearly heatmap, then a single quiet surface with the 30-day
estimated USD cost and a Models / Providers toggle for the four leading entries beside the daily chart. Models rank
by estimated cost, then tokens, then name; unpriced models retain $0.00. Show
cost shares against the full conversation-plus-background estimate. The full
expandable model ledger follows below. Never attribute a model's cost to a
provider when Hermes reports multiple providers for it. Provider rankings aggregate
same-period `/api/analytics/models` accounting rows by their exact billing-provider
identity, including auxiliary work. Missing identities form an Unknown provider
row. Costs missing from an old or malformed response remain unavailable, not $0.
Shares use the provider accounting total, which may differ from session totals;
help text explains this. Provider loading, empty, and unavailable messages share
the ranking's fixed-height area. Refresh remains pending through the provider read;
provider failures leave the recent usage report available and can be retried.

Daily defaults to a teal line with a faint area fill; Tokens retains stacked
input/output bars, with Cache reads and API calls also available. Hover selects
a day and exposes exact figures without moving surrounding content. Metric
changes transition briefly unless Reduce Motion is enabled. The chart explicitly
covers the main conversation, grouped by the start-day buckets reported by Hermes; no per-model
daily series is inferred from aggregate totals. Narrow windows stack summary
and chart vertically. The installed API exposes no daily model/provider breakdown,
so separate daily cost lines cannot be synthesized from period totals.

The scroll viewport owns width measurement. A single chart changes layout through
AnyLayout rather than measuring duplicate charts in ViewThatFits. An equatable
analytics-only report boundary keeps unrelated control-center publications out of
chart rendering; heatmap and daily-chart inputs have their own equality boundaries.
Heatmap hover uses an in-page floating surface instead of creating native popovers
as the pointer crosses cells during scrolling. Hover only updates on a changed day.

Below, an unboxed adaptive totals row shows processed tokens (input plus output
plus separately reported cache reads), cache reads, uncached input, output, and
cache hit rate. Reasoning is already part of output and is never added again.
Token mix and conversation/background cost use proportional horizontal bars
with labelled legends, side by side when space permits. Monochrome skins use
distinct ink densities and thin surface dividers between segments. Zero values draw no
segment. Cache figures explicitly cover the main conversation only. All currency
values preserve cents. API calls, reasoning, and model count form a compact
supporting row. No cache savings, token-type prices, speed tiers, or daily
background costs are invented when Hermes does not report them.

Input is blue, output and cost teal, cache reads and background work violet.
Tools and skills occupy two equal columns when space permits and stack in
compact panes. Selection uses the interaction accent; charts and meters retain
their category colors across metric and theme changes.

Neutral skins use neutral interaction and selection. Character skins use their
own hue. Semantic status and identity colors use the shared solid palette.

Disclosure groups use `DockDisclosureGroupStyle`: the caret, label, and remaining header width form one keyboard-focusable button. The body reveals from the header at its natural width, so text keeps its wrapping and a second click can reverse the reveal. Expanded content keeps its own interactions; the header reports expanded/collapsed state and respects Reduce Motion.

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

Timeline uses compact 36pt bot faces and shows bot context only after selection. Summary metrics and Steps controls wrap at narrow widths, placing search above the actions when needed. Steps offers Follow and Fit time actions and Next error navigation that wraps through failed steps. Replay is labeled, and bot/subagent sections remain separate.

### Integrations workspace

**Skill requirements.** Skills → Installed asks “What does this skill need, and which capability is missing?” In the existing inspector, select a prerequisite to highlight its branch and read the declaring preview field alongside the selected profile’s inventory evidence. For example, a tool declared in `requires.tools` can appear in two toolsets: one disabled and one enabled but still needing setup. Inspect prerequisites follows a skill one level at a time; Back restores the parent and its selected evidence. Repeated skills stop the path. Narrow panes stack status below the name. Keyboard and VoiceOver use the same disclosure buttons. An unavailable or stale inventory cannot establish absence, and a command declaration does not establish installation. Discover uses the same read-only tree; inspection never changes a skill or toolset.

**Memory sources.** Where did this memory come from, and what else connects to it? In Skills → Knowledge, select a topic to inspect its reported links. Choose a source such as Field notes to see that profile’s entries from the same source, newest first, with undated entries last. Selecting a date’s entry moves the graph selection; shared authorship never draws a link. Focus on connections keeps the topic centered while paging through its neighbors. Back restores the previous selection, page and search. The inspector moves below the map in narrow windows. Unknown sources have no link. Only Read memory requests a fingerprinted entry’s full text; changing entries clears it. Correction remains a separate confirmed action.

Skills → Knowledge opens the selected profile’s learning graph. Keep connections
inside that scope. Different values for the same explicit key are review hints,
not findings. Flags last only for this visit. Open fingerprinted memories in
the separate correction editor and reload after an acknowledged change.

Inspect skills in both Installed and Discover before making changes. Follow
declared prerequisites one level at a time. Missing previews or stale inventories
are not evidence that a skill is self-contained. Inspection never installs it.

Tools and Connectors → Map separates account access from profile toolsets and
scheduled workflows. Join only explicit identifiers. Missing grant, health or
dependency data remains unknown. Never show account IDs or credential values.

The Models & tools settings link directly from the installed Skills and MCP
inventories to their respective Integrations categories. The workspace’s
gateway and profile selectors identify the configuration being managed.

**Integrations** replaces the separate Capabilities and Messaging destinations.
Its categories are Messaging, Skills, Tools, Connectors, Plugins, and MCP servers.
The first visit opens Skills; later visits restore the last category. Search,
selection, discovery scope, and plugin filters stay separate per category in memory.
Only the category preference is persisted; Hermes owns all inventories and settings.
New bundled plugins are installed disabled; users enable them in Plugins → Installed.
On local connection, Herm automatically refreshes its managed `herm` integration
and keeps the existing enabled or disabled choice. Design remains available
in the inspector regardless of that choice.
Plugin cards with a Hermes Desktop half carry a plain tag: **Page in Herm**,
**Pane in Herm**, **Page and pane in Herm**, **Needs a newer Herm**, **Desktop-only**,
**Not checked** or, in a build without the plugin host, **Desktop UI unavailable**
(no plugin surfaces are offered). The pane detail points to the local chat inspector’s + menu. The inspector lists any Desktop
SDK names that Herm lacks. Desktop plugins without an agent plugin still get a card.
Recognize literal routes and panes alongside SDK area constants. Use the plugin’s
exported name and sidebar icon for bundled plugins when available. Multiple pages
share one destination and navigate inside the plugin. A user-initiated new chat
can accept one draft for review through either Desktop composer verb.
Installed and Discover share a row with a name, up to two lines of description,
source and category metadata, and a separate status and update column. Plugin
metadata includes Desktop compatibility and GitHub stars when available. Both
scopes read the catalog so installed plugins retain their category, official mark,
stars and GitHub and Docs links. Stars are cached for an hour.
Workflow inventories show 30 entries at a time. Show more gives the next batch
size and the visible count. Changing scope, search, filter or sort resets paging.

During a skill or plugin install or an MCP preset addition, show the active
operation in the row and detail pane. Open the matching Installed entry only
after Hermes reports it. Clear conflicting filters on that transition. A skill
update requires a fresh up-to-date result. Plugin permission changes must be
readable beside the approval action. Preserve restart guidance.

When multiple gateways are enabled, the title row chooses the gateway before
the profile. Integrations edits one gateway at a time. Switching gateways keeps
the category, restores the destination's profile and filters, and uses the
existing save-or-discard guard before leaving a dirty editor. Main navigation
and history use that same guard for the selected gateway's editor.

One shared title row provides profile selection, Refresh, and a fixed status subtitle.
Connectors instead identifies Account connections, including account-wide connection
and member-policy effects in confirmations. Choosing a configuration profile never
changes the active chat. Skills, Plugins, and MCP servers retain Installed / Discover
lists; Skills Hub search requires explicit submission. All existing messaging setup,
QR pairing, tests, gateway recovery, plugin settings, and MCP management remain available.
Custom HTTP MCP setup opens a separate form.

The page uses horizontal category navigation: Skills, Plugins, Tools, Connectors,
MCP servers, and Messaging. Loaded counts appear beside each tab. Narrow windows
use a category menu. A purpose line explains the selected inventory, followed by
its runtime summary and search/scope/status controls.

Rows and detail headers share the same artwork. Prefer a catalog logo, then
a recognized native application icon or bundled brand mark. Preserve original
artwork colors. Use a theme-aware identity color on fallback symbols only.
Rows use dividers and stack metadata under the name in narrow panes.
Status filters use reported state. Tool search includes individual tools and
connector search includes account labels. Skills Hub results belong to the
submitted query. Empty results offer relevant recovery actions.

At 800pt and above, selecting a row opens a resizable detail pane beside the
inventory. Narrower windows show details with Back navigation. Pending edits
block selection and closing. Detail headers group name, status, description,
category and scope above the actions. Messaging retains secure credentials, QR
pairing, gateway recovery, test and save actions. Metadata uses aligned unboxed
rows and SKILL.md has a separate reading surface.

Headers and diagnostic slots remain stable across loading, empty, unavailable, and
stale states. Inventory rows open details; management actions belong to the drawer. Counts
appear only after reads.

Unsaved forms offer Save and Discard and lock category, profile, search, and item
changes. Navigation away offers Keep editing or Discard changes. Failed saves retain
inputs; blank saved-secret fields preserve their value. Same-scope refresh failures
retain stale inventories and disable actions requiring current data. Superseded reads
cannot replace a newer profile. Pairing and authorization work is cancelled when its
owning context closes. Existing profile-scoped bot/routine repair dialogs are retained.

### Chats tiles view

Chats offers List and Tiles layouts. Settings → Chat → Layout stores the default
layout locally. Chat tiles in the Sessions header and Show chat list in the Tiles
header switch the current view. Opening Chats from the rail or reopening Herm
restores the default. One Chats rail destination is selected for either layout.
Explicit session links and sidebar New chat open the conversation workspace
without overwriting the preferred layout. The grid's page title is Chats, with New chat
control and no modal Close action. Tiles show every agent’s chats at once. New chat offers a gateway choice when needed, followed by the shared searchable agent picker. Use `DockExpandedPage`
for the title row. When multiple gateways are available, the picker at the right end of the toolbar
selects one gateway and follows the Chats sidebar scope, defaulting to the primary
gateway when the sidebar shows all. Switching gateways resets the grid identity.
Secondary gateways use their existing session index, live events, projects, bots,
unread store and conversation workspace. Their chats use the same transcript as the
main gateway, and each keeps its own saved worker and bot records, so finished cards
survive a relaunch. Opening a remote tile or starting a
remote chat enters that gateway’s workspace directly. Preview reads are cached
per runtime, profile, session, update time and message count.
Use a full-width adaptive grid (320pt minimum card width, no maximum so
columns always fill the row; 16pt gaps) under collapsible `DockSectionHeader` groups with counts.
The toolbar aligns search and project selection on the left and status filters on the right.
At narrower widths, the status filters move below search. Status filters scroll horizontally when the full set cannot fit.
Keep the toolbar in place while the first tile set prepares. Show loading inside the grid area and keep
the existing tiles visible while an updated inventory or search result is prepared.
The Tiles header uses a Show chat list icon to return to List. New chat uses a plus icon. When several bots exist, each tile
shows its bot avatar (16pt) and name beside its project in the reserved metadata line. The Ready to review section header carries a trailing 24pt
checks `DockIconButton` (Mark all as read), matching the Inbox toolbar.
Refresh and New chat share the compact 28pt toolbar size and an 8pt gap. Narrow
panels stack these actions when needed.
A manual refresh keeps loaded tiles current; only a failed refresh marks them not current.
During a scroll gesture, tiles pause pointer hit testing so hover effects do not
replay on every card that passes under the pointer. Section headers and keyboard
navigation remain available. Other windows retain their own pointer feedback.

Cards lead with a compact metadata row for bot, project, unread badge or
activity indicator, actionable status, current tool and relative age. A single
check marks one review tile as read and is unavailable while it holds a draft.
The two-line semibold title gets the full width below this row. All counts only
displayed groups. Clear filters resets search, project and status after an empty result. Project folder icons use the same name-based identity color as the session list.
Recent sessions omit passive idle labels. A fixed 64pt update slot shows up to four lines of the latest
reply as inline Markdown (links kept), with full text on hover and no nested scroll.
A pending `DockModel.sessionAttention` request grows this area so answer buttons
are never clipped (first choice `.dockPrimary`, others `.dockSecondary`, Deny
destructive). Answers use `answerAttention` and the shared answer-state message.
The footer uses a 36pt skin-shaped reply field (`dockControlSurface`) with an inline
prominent send icon via `sendQuickMessage`, disabled with a reason while working
or unavailable. Working gateway-owned turns offer Stop via
`HermesWorkflowRPC.stopSession`. Keyboard focus strengthens the input and card
outline. Errors pass through `safeSummary` and appear in the footer.
Visible cards read a bounded tail of saved messages without resuming sessions.
Preview requests queue for available read slots and cancel when their card goes out of view.
Respond opens a separate conversation sheet; no empty chat pane occupies the grid.
A click anywhere on the card opens that sheet too, except the reply field and send
or stop button; the title and request choices keep their own actions.
New chat starts a fresh conversation with the selected bot in that same sheet,
keeping the tiles visible behind it. The focused sheet uses a single expanded-page header
with Open workspace and Close actions, and renders the regular composer and transcript;
Open workspace switches to the full conversation workspace. Closing the sheet does
not send a message or discard its unsent draft. Profile changes dismiss the sheet.
Cards use shared surface and border tokens, skin-owned pane geometry, 16pt horizontal and 12pt vertical insets. Hover
gently changes the surface and border over 160ms; cards do not lift. Status
changes appear immediately without a fade. Card positions use stable profile/session
identities and update immediately when refreshes reorder them. Running
cards sort by start time, not last update, so polling never reshuffles them. All
sections share one grid; a card changing section is re-created in its new slot rather
than gliding, so no outgoing copy keeps a stale status. Insertions and removals appear
immediately without fading or scaling. Reduce Motion and skins without animation
disable movement. Clicking anywhere on a card opens its chat; there is no separate open
button, and the reply field, Stop and approval buttons keep their own clicks. Runtime aliases reconcile to saved session keys,
so one conversation has one card without merging unrelated chats with matching titles.
Filters wrap beneath search when space is tight. Reply actions stay in the
footer; generated replies use their readable text projection.
The title subtitle owns loading and stale notices, keeping content geometry stable.

Order the continuous grid by Needs you (approval, clarification, failure),
Ready to review (unread completed work), and In progress. Settled chats remain available in the Chats list. Do not synthesize
completion or mark all historical sessions unread. Use the shared sidebar status
resolver and profile-scoped seen timestamps. Search and project filters affect
only the list, never the selected conversation or draft. The bot picker changes
the existing profile scope and clears dashboard selection.

Selection resumes through the existing ownership-checked session loader. While
loading, show the matching cached transcript or the already open conversation's messages
when available; otherwise show a loading state in the conversation container.
Keep actions unavailable until ownership is confirmed. A failed or superseded load must not expose another session's composer.
The selected conversation reuses the existing transcript, approvals, clarification,
composer, attachment, steering, and stop handlers; no parallel mutation path or
session store is introduced. Open workspace returns to the full chat tools.
Disconnected or stale inventories retain their rows, label statuses not current,
and suppress running indicators. Session and project refreshes retain selection.

### Session simulator tabs

The session inspector’s + menu offers iOS Simulator and Android Emulator. Both
use direct device display/input; window mirroring and permission prompts are absent.
The toolbar selects running device IDs, not desktop windows. A sole running device
can be selected automatically; multiple devices require a choice. A validated chat
launch receipt selects its exact device ID in the owning session.
The toolbar and recovery content use the shared workspace inset without a second
outer gutter, leaving the device display the full available width.

The display fits available space with aspect ratio preserved. Under load, Herm
skips superseded frames so the device preview catches up to the latest image.
Hiding its tab
pauses the video stream. Returning resumes it on the connected device, and input
stays disabled until a fresh frame arrives. Click to focus;
click/drag sends touch events and typing sends device key events. Home and Power
are available on both platforms; Android adds Back and Apps. Debugging and device
controls appear when a display is connected; setup and failures use the same recovery region. Narrow layouts stack recovery
actions and scroll long setup instructions. Input is released when focus is lost
or the connection closes. Closing a tab, or quitting Herm, shuts down only devices Herm
or its Hermes tool booted (recorded in the bridge's `owned-devices.json`); leftovers from a
crash shut down at the next launch. User-started devices are never shut down.

Live frames and annotation snapshots clip to the rounded screen inside the device shell.

Android uses authenticated loopback emulator gRPC. iOS uses an owned idb companion
on a private Unix socket. A 30-second first-frame deadline, bounded packet decoding,
and explicit disconnected/error states prevent stale images from looking live.
Missing dependencies show setup and retry actions, never a capture fallback.
See [Direct simulators](docs/direct-simulators.md) for setup and limitations.

### First-launch onboarding

A dedicated, resizable welcome window uses `DockExpandedPage`, a four-part progress
indicator, one scrollable content region, and fixed Back / Continue / Set up later
actions. The steps cover the existing Hermes connection, bots and Herm faces,
notch and skin preferences, and Apple Intelligence. Step changes fade briefly and
respect Reduce Motion. Content has a 640pt maximum reading width and consistent
24pt gutters. Welcome uses a compact identity row and two short feature rows.
Connection status, Check again, and Connection settings share one quiet bordered
surface; its actions stay together below the status. Installation guidance appears
only when disconnected. The fixed footer separates Set up later on the left from
Back and Continue on the right, with a hairline divider.
The native window close control and Escape retain progress; the page omits a
duplicate Close button. Explicit completion or deferral suppresses automatic
presentation. General settings can reopen the guide.

Use the existing bot creation sheet, avatar rendering, notch controls, skin
specimen, and settings rows. The bot picker uses an adaptive grid of selectable
cards (190pt minimum width, 12pt gaps) with a face, name, role, and reserved selection checkmark. Refresh and
Create bot share the picker header. Face generation sits beside its own heading
below the grid. Connection feedback stays in a fixed subtitle slot above the grid.
Skin selection uses an adaptive preview grid (240pt minimum width, 12pt gaps).
Each whole tile is selectable, with the existing skin specimen above a consistent
name/signature row and reserved selection checkmark. The top island is always
pure black to match the camera housing, whatever skin Herm wears.
Changing skin plays a circular reveal that grows from the pointer across every
window (skipped with Reduce Motion).
Plugin enablement and missing-face generation require confirmation of their
Hermes scope. Existing avatars are preserved. Unavailable, malformed, disabled,
and restart-required runtime states disable bot actions and retain a fixed
connection-status slot. No configuration is reset or copied. The guide labels
local preferences separately from Hermes profile writes and generated session
titles. Unsupported Apple Intelligence controls stay visible and disabled.
On-device assistance groups its three switches in one divided surface. Information
uses orange warning-tone callouts with an info icon for on-device scope, model
limitations, and how to reopen Herm. Availability recovery stays inside the first
banner. Default bot profiles use the shared static metadata pill beneath the name.

### Generated command cards

A version-2 command card shows selectable monospaced command text in a horizontally
scrollable themed surface, followed by Run in Terminal and Copy at shared compact
button size. A fixed position below the controls identifies “On this Mac” and the
actual working directory, or an honest unavailable/error reason. Generated text
cannot supply a different working directory. Run is a labelled primary action with
a play icon; Copy is secondary. Cards remain legible at narrow widths.

Only an explicit click from the loaded original reply revision can run a command.
Execution revalidates session/profile, enabled setting and captured directory.
The action selects the existing Terminal tab and a fresh shell, without sending input
to an existing process or unfinished prompt. Existing split shells remain alive;
the newly selected shell receives a single focused pane. Generated Run does not add
a shell to a group already containing 16 shells.
Failures stay on the card, and a submitted command never becomes a fabricated success
badge or verification result. Ordered cards run independently. HTML and ordinary
code blocks gain no execution access. Saved and expanded views retain source identity.

Both simulator tabs open 3D preview flat and front-facing. Dragging uses viewport-relative orbit with fixed framing, so rotation does not pump the zoom. Reset view returns to flat; the cube icon or Escape exits preview. App logs groups the app filter and severity above an editable excerpt, with a clear empty state and Attach logs action that adds only the reviewed text to the chat draft.

Repository browsing uses a compact filter toolbar and one detail tab bar. Overview uses an unboxed identity, compact statistics, and divider-separated repository details, release, commits, and events. Activity uses an avatar-led, divider-separated feed aligned to the overview’s reading width. Shared theme typography, language pills, native navigation, copy actions, and Activity filters remain consistent across widths.

### Pinned navigation destinations

The side rail keeps Chats and pinned destinations visible. Bots starts pinned directly below Chats,
followed by Automation, Calendar, and Tasks. Saved rail arrangements stay unchanged.
Bots, Kanban, and GitHub are available in the **…** menu. The Bots shortcut and existing Bots pins open the bot chats page. Bots carries the selected
rail treatment on this page. Chats still displays its activity and unread badges.
Each destination has a separate pin button. Opening a destination closes the menu, and pinning keeps it open. Right-click a pinned
icon to unpin it. Pins persist locally and are shared by floating and window mode.
Existing visibility settings still hide disabled destinations without erasing their pins.
The menu indicates an active unpinned destination, and Settings update badges remain
visible through More. Connection and window-switch actions stay directly accessible.

Installed Hermes Desktop plugin pages that Herm can run, with no switch in Herm,
follow the built-in destinations in More. Each row carries a **Plugin** pill and the same
pin control. Rows and pinned rail buttons draw the codicon the plugin declares for its Desktop
sidebar entry, using the codicon font bundled with the plugin host; a plugin without one, or a
build without the host, uses the puzzle piece. A plugin page opens as a `DockExpandedPage`
that shows the same **Plugin** pill right after the plugin name. Its header subtitle holds only loading
state and plugin notices, and is empty once the page is ready. The plugin canvas
starts directly below the native title row with no extra top inset.
Load or run failures stay in the same container, with a Reload
action; a page that never reports ready fails after 20 seconds instead of loading forever.
Pins of uninstalled plugins stay stored but are hidden.

A plugin handoff to a linked local chat opens or focuses a Herm conversation
window without replacing the plugin surface. If the plugin is already in that
chat’s inspector, keep the current conversation. Supported draft handoffs append
to that chat’s composer and focus it without sending or changing the plugin layout.
A full-page plugin can also open a fresh-chat draft in Herm’s normal composer.
The user reviews the draft and sends it using Herm’s Send action.

The page runs Hermes Desktop's own components, restyled through the same CSS variables a
Desktop theme paints: the color seeds and shadcn tokens (text, accent, on-accent ink, canvas,
surfaces, controls, borders, inputs, focus rings, destructive, success), the sans font for
rounded, serif and monospaced skins, and `--radius-scalar` so Desktop's corners match the skin's
control radius. Pages and panes also bridge the text, surface, border, hover, selection,
and status roles used by custom plugin markup. Apply the skin before the plugin starts and
repaint it in place when the skin or system appearance changes, without moving focus or
reloading plugin state. Enforce component styling on standard buttons, semantic
tabs, and recognizable cards. Plugin-specific aliases map existing custom
components without editing bundles or changing event handlers. Do not infer
components from generic wrappers, or change layout or hit testing to restyle them.
Glass stays in Herm’s native chrome and the
web canvas uses the skin’s opaque base color.

Standard/plugin-SDK fields and selectors use the skin’s well and focus paint.
Menus and dialogs use opaque surfaces, and enabled menu items retain a distinct
highlight. Checkbox and range inputs retain native interaction and use the
skin accent. Badges and meters keep their semantic colors and capsule shape.

Custom plugin buttons and cards can opt into Herm’s native compact sizing, padding,
and skin radii through the [plugin CSS tokens](docs/desktop-plugin-styles.md).
Use the documented data attributes when custom markup needs an explicit role.

### Generative visualization refinements

Written chat favors Markdown for simple answers and requests a useful visual
when interaction or structure helps. The plugin supplies the catalog on demand.
Without it, written composer submissions use compact guidance in the hidden
settings note. Spoken turns and dedicated artifact requests keep their own guidance.

Editable plans and to-do lists use the native planner block. Show a progress
bar and the count checked locally, followed by All, Open and Done filters
and Copy plan. Groups stack in the supplied order. Each group offers Add,
and shows a time total when every visible item has an estimate. Starred rows
lead their group. Checkboxes and strikethrough show local completion. The row
menu holds editing, moving between groups and removal. Use an inline editor
with Save and Cancel. Keep the whole planner out of voice and streaming previews.
Edits use the existing per-reply presentation state. Reset inputs restores the
supplied plan. Copy plan includes every group regardless of the active filter.
Ask about selection shares only checked entries from the planner.

The written fallback includes at most one relevant registry example. Plain-text
requests and explicit visual opt-outs skip it. Completed Markdown tables with at
least three rows and a text column add a small bar beside varying, nonnegative
numeric measurements with recognized headers. The scale uses the full column
maximum and stays fixed through sorting and filtering. Keep the original values,
formatting and links.

Dataset charts can show a donut for parts of a whole, low–high intervals on one
scale, or a heatmap for comparable measurements. Keep row order and exact values.
The donut center shows the total until a selection replaces it. Its legend stacks
below the ring in narrow replies. Interval endpoints and numeric heatmap cells
keep the data legible without color. Selection uses a check and the shared table
row ID. Read-only previews omit selection controls. Result Peek uses the compact
table for these three styles.

A native `map` block shows a verified place pin with a spoken-friendly title. Voice
previews disable map interaction and fit the map in the existing glance slot.

Single-series plots, intervals, heatmap intensity and inline table bars follow
the current skin accent. Heatmap cells inherit the skin’s control geometry and
keep primary ink readable at the highest intensity. Donut slices and multiple
series use the shared categorical palette so their identities stay stable.
Charts and tables in the camera notch follow its Onyx override. Changes to the
skin update mounted charts in place and retain the selected row.

Native generated charts use unit-aware legends and distinct line/point symbols.
A row picker supports keyboard inspection and
shares selection with the dataset table. Version-2 chart payloads now accept
`area` (one series) and `point` alongside `bar` and `line`; categories retain
supplied row order. Area charts do not imply a forecast or combine unrelated series.
Metrics sit together in one inset well (an adaptive grid with identity dots, a
`.metric` value and its unit), never as separate cards. Comparisons are a criteria ×
option matrix; choosing an option header tints its column and marks it with a check.
Timelines draw one continuous rail with dates trailing. Checklists show a progress
bar and the count of local selections, never an execution/completion claim. Tree branches
retain their supplied values when expandable. Workflows show a status icon (outlined
when open, solid when settled) and a status pill. Findings lead with a severity icon
and put the recommendation behind a return arrow. Code is left-aligned in a sunken
well with a filename/language header. Tables span the column with quiet headers and
hairline rows; numbers align trailing. Single-series bar charts with up to 12 bars
label values on the bars. Keep descriptive series titles and units visible, and
omit generic unitless “Value” legends. All colors follow Herm's
shared palette across all skins.

Native text blocks and the HTML preview's plain-text fallback use the same conversation
text size as chat replies. Structured blocks and metadata keep their own type roles.

The surface title is vertically centered alongside the trailing Expand and overflow
buttons, which use centered 28pt icon targets. The metadata line (fictional-data pill,
source, observed time) and any assumptions go below the title row. The larger ellipsis
stays legible without a second border. Both controls have a tooltip and spoken label. There is no tinted
toolbar or separate provenance band.

**Glance (voice previews).** `EnvironmentValues.richGlance` renders a generated
surface read-only for the notch preview and the Talk tab: no Expand, menu, filters,
pickers, sliders, Run/Copy, disclosures, or tappable rows, and no text blocks (they
are spoken). Sources and gallery items render as plain text, not links, and a failed
visual is left out of the preview (the chat keeps its unavailable state). Tables
show six numbered rows at a time in source order, independent of chat sorting or
filters. The row range follows the page. The preview scrolls vertically as one surface
when the reply exceeds its height. Wide code and tables can scroll horizontally without
unlocking generated actions. "Next results" and "previous results"
page the first table. "Read row seven" goes to that row, highlights it, and reads
its fields. Comparisons number options and stack them when columns won't fit;
"read the second option" highlights the same option it reads. "Zoom in" and
"zoom out" move the first map's camera without moving its pin. A quiet footer
suggests commands supported by the preview. These controls only change temporary
preview state, never the chat or its saved selection. Charts fit the preview
width and thin crowded category labels to about eight. A generated surface does not
replace its sibling image, video, or file deliveries. The completed voice reply shows
those same images and videos, with a read-only filename row for local files. Chat
keeps the file actions. Images fit the preview bounds and videos use the native
player without autoplay. Local videos show a still frame with Play video.
A remote video connects only after Load video. Native galleries render embedded raster data and direct Wikimedia Commons images
inline. Other public links have a Load image action in chat. Loading and failure
stay within the image slot. The full, interactive surface stays in the chat list.

A closed, validated native visual or diagram can appear in chat and voice while
the rest of the reply is still streaming. Streaming visuals are read-only, and
forms and HTML wait for the final reply. One leading-aligned loading row reserves
space for an unfinished block without removing preceding prose. Chat and voice
reuse validated blocks as later prose arrives. Replaced content and different
message/session identities invalidate the retained presentation.

Generated charts reserve space for horizontal scrollbars and separate the plot,
wrapping legend, inspection control, and selected values with consistent gaps.
Dense chart labels remain inside the scroll viewport. Tables, code, commands,
graphs, and image comparisons include trailing/bottom clearance for scrollbars.
Markdown and dataset tables use a sunken well with the skin’s pane geometry.
Metric tiles, comparison options, code blocks, and command previews use raised wells
with the same pane geometry, including when text wraps or an option expands.

Compact stateful icons (session rail visibility, sidebar destination pins, session
pins, and message pins) use filled icons when active and outline icons when
inactive, without persistent boxes or borders. All Phosphor icons include both
weights so this distinction works across skins. Pin labels describe the available action.

Simulator agent navigation uses the same direct device adapters as manual input.
The tool requires an explicit running device ID, provides screenshot/hierarchy
capture, and returns a fresh capture after taps, swipes, device buttons, or
navigation keys. A delivered action never becomes an invented success indicator.
The connected tab shows the device's real pixels; no external desktop window or
extra placeholder controls are added. Browser navigation and tab destruction
clear the previous page's agent cursor, while subframe navigation preserves it.
Keep the pointer position current while hidden or under Reduce Motion. Apply
takeover immediately in these cases and skip glides, fades and click ripples.

Generated HTML defaults inherit the selected skin's font family, light/dark control
appearance, and motion preference, with font and corner-radius CSS variables for
authored controls. Open-layout skins keep generated native toolbar backgrounds clear.
HTML artwork with explicitly authored styles may override defaults; theme variables
remain the supported way to match Herm. Switching skins reloads an open HTML preview
and resets its interactive inputs.

### Automation overview

A session model pick keeps the current model visible until Hermes acknowledges the change.
Model switches use a quiet inline transcript row with a switch icon, wrapping model/provider text,
and timestamp. Shared metadata typography and neutral text roles keep the notice distinct from
assistant replies. Only Hermes-stored model-switch markers render; confirmed changes fetch the
newest marker, and normal history restoration preserves it across session navigation and restarts.
Runtime instructions inside the marker are omitted from its display, while unrecognized formats
retain their original text. No separate local model-switch history is stored.

Automation starts with a full-width searchable schedule list. Selecting a schedule opens its details and history; All automations returns to the list. Run output opens on request, keeping the overview and details focused.

Shared history buttons inherit their actions from the window shell; keyboard shortcuts are registered once per window. Every leftmost title row places the build badge, sidebar toggle and history buttons through one `DockTitleLeadingControls`, so their gaps match on every page: the badge sits 6pt before the toggle's 28pt box, and the back and forward chevrons use 22pt-wide boxes so their narrow glyphs keep the same visual gap. The window draws the badge once at the fixed title-row gutter. Title rows reserve its width without reporting their geometry. Shell dividers begin below the title row. Modal headers show their title, subtitle, close control, and optional identity badge. Group-chat transcripts and composers use the same reading widths as regular conversations; thread chips reveal longer titles on hover and respect Reduce Motion.

### Hermes compatibility tracker

Settings → Updates contains a Compatibility section beside the existing app and
agent update disclosures. Its header keeps Check upstream in a fixed action slot;
known work and detected changes use disclosures inside the same section. The
expanded disclosure content uses the available width and leading alignment. The
installed CLI version, reviewed upstream revision, and last successful check are
separate facts. Results are refreshed on opening after six hours or explicitly.
A failed refresh retains the previous result and labels it stale.

Removed or structurally changed used RPCs, notifications and server requests need
contract review; new contracts are feature candidates. The reviewed baseline and
known backlog ship with Herm and change only through code review. No state says
that a runtime is certified compatible, and the tracker never starts an update.

Pull request descriptions display task-list states, separators, and embedded remote images in reading order, with a link when an image cannot load. Code fences remain literal.

### GitHub workspace navigation

Pull requests, Issues, and Repositories share a compact switcher in the page toolbar. At narrow widths it becomes a labeled menu. The list and detail panes use the recovered workspace width.

The Issue inspector keeps its displayed details while covered by another tab.
Automatic issue, metadata and discussion reads start only while that surface
is visible. An already-started metadata or discussion read can finish.

Repository detail Overview aligns commit titles in a fixed SHA column and folds an empty release state into its section header. Activity keeps its title, count, sort, and filters in the same reading column as its rows; the 30-entry cap note sits after the list.

### Models & tools settings

Model defaults, execution limits, skills, MCP servers, command allowlist, and enabled plugins use separate shared settings sections. Model and Mixture of Agents selectors follow workspace density; inventory columns adapt to the available width. Runtime loading and recovery remain in the default model section.

Profile route selection uses bot avatars and aligned switches, with profile IDs beneath custom bot names.

### Unread AI responses

Opening an unread session positions the first unread reply below an “Unread
messages” divider with a solid red pill (the shared unread badge colors) and red-tinted rules. The divider stays for that visit while the reviewed count
clears. A session already viewed during this app run instead reopens at the
reader's last position (or the live tail if they were following it); the
divider still marks where unread replies begin, without a jump. The Bot picker counts unread sessions, rather than replies, in a solid red badge for each Bot;
partial inventories show a lower bound or an unavailable marker. Running Bot
activity remains independently visible.

Completed session rows show a compact red numeric unread AI-response pill in the leading status
slot when no other status is present. An unseen failure shows a warning triangle in the same slot.
The fixed leading slot stays stable while
the count loads. Counts above 99 display as `99+`; accessibility exposes the full count.
A failed or incomplete history read shows `?` with an unavailable description, never
a guessed number. Read sessions show no completion marker.

The sidebar counts Hermes history after the existing profile/session seen timestamp.
Marking a conversation as seen updates its visible badge immediately and writes
the local timestamps in the background. Verified read, idle sessions stagger
their history checks while changes to session activity or the seen timestamp
trigger a refresh. Incomplete failure scans continue at their regular cadence.
The floating latest-message control counts replies arriving while away from the tail.
Both use `ConversationUnreadMessagePolicy`: only nonempty AI replies (including
image replies) count, excluding user prompts, steering, tool/activity-only rows,
system and Kanban notices, errors, and empty streaming placeholders. A placeholder
becoming a reply counts once even when transcript row count stays the same. History
prepends never count as new replies; reaching the tail clears the floating count.
Kanban task Overview uses the available inspector width for its description; Activity retains its compact reading width.
Kanban card drags track the pointer in-board; lift, gap, and settle transitions respect Reduce Motion and motion-free skins.

# Pointer behavior

Browser cursors follow the webpage's cursor and the item under the pointer. Selectable text uses an I-beam, links use a pointing hand, and drag handles use a grab cursor without leaving it active after the handle disappears.

Chat history reveals prepared neighboring messages in order while preserving the visible message and its position.

Session automation shares the composer tray: goal, loop, and heartbeat disclosures show only Hermes-reported values for the selected profile and session. Details are bounded. Poll only while the visible session is connected and ready. When refresh fails, mark each retained disclosure with a warning icon and “Last known” in the warning color. Disable its actions until a verified update arrives. Empty trays stay empty. Each disclosure header ends with compact 22pt bare icon actions sent through `session.control`: pause or resume (matching status), then clear for goals and heartbeats or stop for loops; finished goals offer only clear. An action in flight shows a spinner and disables the others; resuming a goal submits the follow-up turn Hermes returns.

### Direct simulator display

Direct simulator displays use a black canvas in every theme to blend with device
corner masks. Bridge input pipes suppress SIGPIPE per descriptor, so a helper that
exits during discovery cannot terminate Herm when queued input is released.
New bridge package installs use the bundled hash-checked wheel lock; existing
importable environments and custom Python overrides are not audited.

**Settings → Chat → Simulators → Open simulators in Herm** defaults on. The
Herm agent plugin uses Hermes' pre-tool hook to veto recognized external device
launches and desktop control calls targeting Device Hub, Simulator, or Android
Studio/Emulator. The agent uses `herm_simulator` to open the matching session tab
and `herm_simulator_interact` to drive it. Normal build, install, and app launch
commands use the returned device ID. If tools are missing, the agent reports
that instead of generating a replacement device UI. Without the plugin, the
local submission carries guidance only. Turning the setting off removes its
guards and automatic tab opening without changing existing devices or tabs.
The veto covers recognized calls, not arbitrary shell scripts or unrelated tools.

The bot step begins with a required Hermes Bots callout. Enable Bots plugin and
Check bot support stay inside it, with verified success, unavailable, disabled,
and restart-required feedback. Continue requires freshly verified bot support on
this step; Back and Set up later remain available. Hermes runtimes with built-in
bot support satisfy the same gate without a separate plugin mutation.

A compact banner at the top of the chat identifies a simulator launched through
that session's tool flow once its direct display is connected. **Open tab** focuses
the matching simulator tab. A launch receipt alone never shows Connected. Other
sessions and manually selected unrelated devices do not acquire the banner. It
clears on disconnect, tab closure, or when the simulator surface becomes inactive;
the virtual device may remain running. The banner shares the existing chat overlay
slot so connection changes do not shift the header or transcript.

Simulator controls use a vertical action rail immediately to the right of the
fitted device, inside the black canvas. The top bar keeps only device selection
and reconnect. Debugging, hardware controls, and presentation/copy actions form
separate vertical groups. Power and Copy screenshot have independent icons;
there is no overflow menu. Every icon has a tooltip and accessibility label.
Feedback uses an information popover in the rail instead of reserving a text row
above the device. The rail scrolls if the panel is short and never covers device
pixels. Its width is reserved before fitting the display, preserving input geometry.

The cube action enables an optional 3D presentation preview: a rounded solid
shell with live device pixels, drag/arrow-key rotation, and vertical tilt limits. It is a
generic hardware model. Device touch,
keyboard, annotation, and hardware input pause at the capture boundary; held
input and annotations are released on entry. Screenshots and logs remain available.
The cube action or Escape restores the flat interactive screen.
Disconnect and device changes reset preview mode. Screenshot attachments always
contain original device pixels, excluding the rail, shell, and 3D transform.

Annotate freezes the display and highlights accessible elements. Clicking an element
or dragging a region opens an anchored comment popover, matching the browser's
Describe the change / Cancel / Send flow. Send stages the cropped screenshot,
metadata and comment in the owning draft and restores live input. Escape exits
annotation. Send screenshot and Copy screenshot use the full live display. App
logs retain an explicit app filter and editable excerpt because native device logs
are not scoped to a browser page. Send logs stages context without sending a chat
message. Disconnect invalidates pending diagnostics and dismisses annotation.

Simulator picker changes invalidate the old stream immediately and take priority
over previously received launch receipts. Automatic sole-device selection applies
only before a manual choice. Inspector/log observations follow the retained capture
object across view reconstruction; controls and results share that same owner.

Both simulator platforms share a compact device toolbar and a neutral device shell
around the direct display: black bezel, subtle outline, rounded screen corners.
The shell scales with the display, preserves aspect ratio and input coordinates,
and is excluded from screenshots. Flat and 3D presentations share softer screen
corners to reduce black wedges around rounded device displays. The 3D bezel sits
outside the display to preserve its aspect ratio. It does not duplicate camera cutouts or status
bars already present in device pixels, or claim model-specific hardware fidelity.
Disconnected tabs hide debugging and hardware actions. A quiet, unboxed recovery
column anchors 16pt from the leading edge and 20pt below the toolbar, never centered.
Its compact icon and heading share a row; readable copy is capped at 480pt and the
device picker at 320pt. The column places device selection next to its explanation and Start action; the header
keeps platform identity and the single refresh control. Setup help uses an inline
disclosure, and IDE launch is shown for setup rather than alongside normal device
selection. The same column distinguishes missing SDK tools, no installed devices, stopped devices (explicit
Start device), and connection errors. Discovery checks SDK tools rather than IDE
presence; installed IDEs provide an Open action for setup. Both tabs remain in the
+ menu without probing devices. Only the active simulator tab checks setup and shows missing tools. Launch is headless;
window mirroring is never a fallback. Action sizing uses the shared compact container.

The simulator action rail is vertically centered beside the display and fits its visible actions. Empty feedback adds no row. The 3D preview uses a rounded solid body with a live front screen, continuous horizontal orbit, constrained vertical tilt, scroll zoom, double-click/Reset view, and Escape to return.

### Settings: passwords, subagents and agent groups

Settings → Passwords & Logins extends the native settings layout with a profile selector and two shared
SettingsSection groups: Saved credentials and Password managers. The profile scopes every vault request;
switching profile or connection replaces the projection and dismisses secure drafts. Credential rows show
metadata only, with removal limited to local entries. Add login and manager unlock use secure fields in
DockModal; Save/Unlock is the explicit confirmation, and transient secrets clear on submit or dismissal.
Removal and manager enable/disable require confirmation naming the selected profile and active-session
impact. Status stays below the existing page header. Loading, empty, unavailable, and loaded states retain
the same section containers. Failed reads disable mutations; errors use fixed safe recovery copy. External
password-manager entries remain managed by their source application.

Passwords & Logins and Subagents share a notice area and refresh target.
Show progress in that target while an initial read is pending. Reserve
unavailable and recovery messages for a completed read or a known failure.

Settings → Subagents lives alongside Models & tools in the Agent group. Its profile selector uses the same
native preference-row layout as Passwords & Logins. Routing is a single group of descriptive rows with a
visible Use action, an In use marker for the saved choice, and disabled controls for unavailable backends.
Hermes-reported blocked routing retains the saved selection and shows recovery guidance. Advanced Delegation
installation appears only for a verified official catalog entry. Defaults use aligned preference rows, with
Apply changes and Reset draft grouped at the bottom. Provider/model defaults become inactive while another
routing backend owns the model choice. Route editors use DockModal and preserve options they do not edit.
All changes name the profile and apply to future delegations; running subagents retain their settings.
Connection/profile changes discard drafts. Refresh keeps existing values visible and disables stale actions.

Settings opens inside the existing workspace from navigation or the macOS Settings
command (⌘,). The app scene remains windowless, with no separate native Settings
window for macOS to open or restore.

Runtime configuration, model catalog, and thinking defaults load once when the
Models & tools section mounts, rather than on every Settings opening.

Settings groups use shared skin-aware cards and wrapping detail text. Integration
icons use the skin's control geometry. PR and Issues inspectors share the canvas
and 16pt toolbar/error gutters. Dense content retains its own row insets.
Composer queues retain edit, steer/send-now, remove and reorder actions in a
144pt-bounded scrolling region with a readable queue count. If Hermes no longer
accepts steering for the targeted turn, the follow-up remains visible in the queue.
Running background task rows use a 96pt-bounded region. Long lists cannot grow without bound above
the input; submission and process ownership remain unchanged.

A successful process listing for the current chat also establishes availability for
its confirmed Stop action when the general activity probe is missing or unavailable.
Polling uses verified session control as well as activity availability. New output
does not invalidate an open Stop confirmation; session, connection, process identity,
and process state changes still invalidate it.

Settings preference rows place controls beside their labels when space permits and
below them when a wide control would crowd the text. Detail text wraps at the body
role. Bots filters use shared compact secondary actions and put search above filters
at narrow widths. Artifact origin is quiet metadata, not a success-colored badge;
artifact icon geometry follows the active skin.

Density offers Default and Compact, stored as the workspace selection (1.1 / 0.96). Text, icons, icon buttons, button heights, and bot avatars retain Default native sizing through `DockWorkspaceScale.points`; margins and padding use `.dockPadding`, which keeps Default unchanged and tightens Compact to 0.8×. Use `.dockPadding` instead of `.padding` for view insets. Stack spacing and fixed frame sizes do not change with density yet.

## Engineering rules

### State ownership

- `HermesGateway` owns the authenticated loopback connection and raw RPC.
- `HermesControlRPC` owns named gateway method wrappers.
- `HermesCLIAdapter` owns allow-listed Hermes CLI command construction.
- `HermesGatewayLifecycleModel` owns the default-profile messaging gateway's
  local status checks and confirmed CLI restart, independently of the chat transport.
- `DockModel` owns the active conversation, event stream, subagents, tool
  calls, agent activity, and background tasks.
  Global session tool labels use a dedicated publisher consumed by the edge dock;
  label changes must not invalidate the open conversation or workspace.
- `ControlCenterModel` owns read-only projections, refresh generations, stale
  state, and user-triggered control actions.
- `DeveloperWorkflowModel` owns the single active local repository projection,
  bounded review/baseline state, watch coordination, worktree inventory, and
  local notices. It does
  not own Hermes records or retain prompts, diffs, or Hermes output.
- SwiftUI views own only disclosure, selection, form, and confirmation state.
- `WorkspaceStore` persists local task/reference presentation metadata. It must
  not create a second Hermes gateway or execute background agents.
  An unreadable or undecodable workspace remains untouched and edits are temporary;
  normal quit waits at most one second for queued workspace saves.

### Implementation boundaries

- Keep shared components in `DockDesignSystem.swift`, shared styles and color
  tokens in `DockComponentStyles.swift`, and theme palettes in `DockTheme.swift`;
  do not duplicate control styling in every view.
- Views render typed models. Transport dictionaries, shell command assembly, and
  JSON parsing belong in transport/adapters/models, not in a SwiftUI body.
- A view may own local disclosure, selection, form, and confirmation state. It
  must not create another source of truth for Hermes data.
- Do not render private filesystem paths, credentials, raw environment data, or
  unredacted provider output.
- Context pressure is derived only from Hermes session context breakdown: below
  80% is normal, 80–89.99% is warning, and 90% or higher is critical. It guides
  handoff, branch, and confirmed compression; it is not verification evidence.

## Review checklist

Before considering a UI change complete, verify:

- Show the primary interaction before and after selection and after returning.
  Confirm that the visual, details and underlying records agree. Check empty,
  failed and populated states. Test narrow and wide layouts, light and dark,
  an imported theme, keyboard, VoiceOver and reduced motion. Report any gaps.
- Identify whether screenshots show a running workspace or a component fixture.
  A fixture proves that rendering only, not integration or live interactions.

- The new state has a canonical owner and stable identity.
- The compact view is useful without expanding every row.
- Expanded content is real, bounded, and safe to render.
- Pending, error, unavailable, empty, and stale states are intentional.
- Controls meet hit-target, contrast, and reduced-motion rules.
- Clickable text is recognizable before hover in light, dark, Glass, and
  monochrome skins; links are underlined, actions have a visible surface or
  outline, and static metadata cannot be mistaken for linked metadata.
- Every `TextField` uses `.textFieldStyle(.dockGlass)`; `grep -rn roundedBorder
  Sources` returns nothing.
- Navigation, group headers, and icon actions use `DockNavRow`,
  `DockSectionHeader`, and `DockIconButton` rather than one-off rows.
- Icons come from the shared Phosphor catalog at their slot size, with no unmapped
  fallbacks.
- The same layout works in default Glass (Light and Dark), an opaque skin, a
  monospaced/square skin, an open-layout skin, and a motion-free skin. Character
  outlines and materials remain intact; no feature-local skin imitation is added.
- Narrow/wide layouts and enlarged text preserve primary actions, focus, and
  readable content. Hover does not resize navigation targets.
- The README is updated when user-visible behavior changes.
