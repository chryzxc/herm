# Herm

[![CI](https://github.com/chryzxc/herm/actions/workflows/ci.yml/badge.svg)](https://github.com/chryzxc/herm/actions/workflows/ci.yml)
[![platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-1f6feb)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138)](#development)
[![local-first](https://img.shields.io/badge/local-first-f0883e)](#how-it-works)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![Sponsor](https://img.shields.io/badge/sponsor-%E2%9D%A4-db61a2)](https://github.com/sponsors/chryzxc)

**Herm is a native macOS companion for [Hermes Agent](https://github.com/NousResearch/hermes-agent) and an agent development environment (ADE).**

Use Herm when you want to work alongside an agent, whether or not there’s a repository involved:

- **Build and review software.** Follow tool calls in the [execution timeline](#execution-timeline), inspect a [pull request](#pull-requests), or run an app in the [iOS Simulator or Android Emulator](#ios-simulator-and-android-emulator).
- **Research and give feedback.** Watch the [agent browse](#agentic-browser), take over to point out a detail, then hand the page back. Explore results as [interactive charts](#generative-ui) alongside the conversation.
- **Organize everyday work.** Bring tasks into the [workspace](#tasks-from-your-tools), see runs and reminders on the [calendar](#calendar), or check in through the [notch](#the-notch) without switching apps.

*Named after the herms, the markers of Hermes that stood at doorways and crossroads, always in view and always within reach.*

Glance at the notch to see what your agents are doing and how much provider allowance remains. Send a quick message without opening the workspace, reply to a specific session when it is idle, or talk with your agent through continuous **Voice mode**. Expand into the full workspace when you want to inspect files, review changes, answer an approval, or manage your bots and tasks.

Session activity remains visible in the sidebar and notch when you switch conversations, including pinned and project sessions. Recently viewed conversations reopen instantly at your last reading position and refresh in the background.
Saved chats can show their cached transcript while Herm prepares recent Bot replies.
The Chats sidebar updates as you drag its divider and keeps your place in the session list, including with several conversations open side by side. The session list uses a trackless overlay scrollbar. Dragging a divider between chats resizes the two adjacent conversations while the third keeps its width.

In-chat approvals, questions, and input requests keep their actions compact; errors use the same clear callout treatment.

When Hermes supplies edit previews, completed replies show a changes card with expandable file diffs. These previews can omit files or lines and are not a complete working-tree diff.

While browsing chat history, prepared messages appear in order as they become ready. Your reading position stays in place as long code blocks come into view.
Split and detached chats share one main-thread budget for preparing Markdown history.
Completed replies reuse attachment splits prepared for nearby history.

Scrolling the Chats tiles pauses hover effects on the tiles until the scroll settles. Other open windows keep their normal pointer feedback and animations. Tile previews share a bounded read queue and stop waiting when their cards leave view.

Performance captures record callback timing and workspace updates locally. Enable stack samples to include the call sites responsible for model updates.

Unread session badges and the floating “new messages” control count AI responses only. User messages, tools, activity, system notices, errors, and empty streaming placeholders do not increase the count. Opening an unread session takes you to its first unread reply and marks the captured updates reviewed; a blue-tinted unread divider remains visible for that visit. A session you already viewed since Herm launched reopens where you left it instead; the divider still marks the first unread reply. The Bot picker counts unread sessions per Bot in a red badge, with a plus sign when the available session inventory is incomplete. Scrolling to the latest reply clears the floating count.

The Bots list shows gateway-scoped unread reply counts, a spinner for active work, and indicators for pending input when a chat needs a response. Group unread counts reflect member replies.

Session titles line up with the section heading. Status icons and unread counts appear below the timestamp on the right. The unread count appears only when there is no approval, question, running, or error indicator. In long histories, a verified unread count can appear while earlier failed turns are still being checked. An unseen failed turn shows a red triangle there, including in All profiles. Opening the conversation acknowledges the history warning and retains the error details in the transcript.
Read, idle sessions with verified counts check their history less often. Changes to the session or its read status still refresh the badge.

[![Herm driving a shared browser with a live agent cursor](docs/media/browser-demo-poster.webp)](docs/media/browser-demo.mp4)

*▶ [Play the recording](docs/media/browser-demo.mp4)*

Unless noted, screens and recordings in this README show fictional projects and conversations.

> **Ask from anywhere → keep working → notice when needed → respond quickly → inspect the result.**

App labels and default chat identities use **Herm**. **Hermes Agent** names the backend; its commands, API endpoints, and shared configuration keep their Hermes names. `make naming-contract` checks default labels and common client-branding regressions as part of `make guard`.

Herm is a **frontend for Hermes**. Agent execution and session history stay with Hermes. Herm connects to the runtime already installed on your Mac and gives it a native interface alongside the Hermes CLI. It's an unofficial community project, separate from the official Hermes Agent Desktop app ([more](#disclaimer)).

```sh
git clone https://github.com/chryzxc/herm.git
cd herm
swift run
```

---

> [!IMPORTANT]
> **Herm doesn't yet do everything Hermes Agent can.** It includes a subset of Hermes features, and each one only turns on when the installed Hermes version supports it. Hermes Agent moves fast, so Herm will keep adding features over time. If something works in the Hermes CLI but doesn't appear here yet, it probably hasn't been added. See [Current limitations](#current-limitations) for the full list, and feel free to open an issue.

---

## Table of contents

- [Why Herm](#why-herm)
- [The notch](#the-notch)
  - [Quick Message](#quick-message)
- [Features](#features)
  - [Generative UI](#generative-ui) (visual and interactive replies)
  - [Appearance](#appearance)
  - [Conversations](#conversations)
  - [Chat composer](#chat-composer)
  - [Voice mode](#voice-mode-continuous-spoken-conversation)
  - GitHub: [Pull requests](#pull-requests), [Issues](#github-issues), and [Repositories](#github-repositories)
  - [Execution timeline](#execution-timeline)
  - [Developer tools](#developer-tools) and [native review workflows](#native-review-and-workflow-tools)
  - [File previews and revision notes](#file-previews-and-revision-notes)
  - [Agentic browser](#agentic-browser) and [iOS Simulator and Android Emulator](#ios-simulator-and-android-emulator)
  - [Projects and session continuity](#projects-and-session-continuity)
  - [Bots](#bots)
  - [Kanban](#kanban), [Activity](#activity), and [Calendar](#calendar)
  - [Office Preview](#office-preview)
  - [Control center](#control-center) and [Integrations workspace](#integrations-workspace)
  - [Native macOS integration](#native-macos-integration) and [Apple Intelligence](#apple-intelligence)
  - [Automations and quota](#automations-and-quota)
- [Requirements](#requirements)
- [Getting started](#getting-started)
- [How it works](#how-it-works)
- [Privacy](#privacy)
- [Current limitations](#current-limitations)
- [Development](#development)
- [Contributing](#contributing)
- [FAQ](#faq)
- [License](#license)

## Why Herm

Herm is built around a simple idea: **keep your agents within reach without making their workspace your workspace.** Start work, return to your editor or another app, and use the notch to check progress, quota, and requests for your attention. Open the full workspace when the work needs a closer look—not just to watch a conversation scroll.

It is not intended to reproduce every page or feature in Hermes Agent Desktop. Herm selectively brings useful Hermes capabilities into a **SwiftUI and AppKit interface designed for macOS**, with the notch as its everyday entry point.

### What makes the Herm experience different

| Experience | What Herm offers today |
|---|---|
| **Ambient agent awareness** | An edge notch with session activity, Kanban updates, requests for your attention, and finished results you haven't opened. |
| **Quota at a glance** | A notch preview for supported providers' allowance and reset times, without opening a dashboard. |
| **Quick interaction** | Start a new chat or reply to a specific session from the notch without changing the conversation selected in the workspace. |
| **Real-time spoken conversation** | Continuous Voice mode with spoken replies, interruptions and steering, captions, and a native voice stage with live activity. |
| **Inspect and give feedback** | Preview files in-app, annotate selected text, send revision notes back to the originating session, and inspect local Git diffs. |
| **A view of your agent team** | Profile-based bots, real Hermes Kanban boards, a map of agent handoffs, and a 3D Office Preview driven by task status. |
| **Watch the agent use real devices** | An agentic Chromium browser you share with Hermes, with a live cursor, step status, element annotation, and one browser per Hermes profile; plus iOS Simulator and Android Emulator tabs with touch input, UI annotation, screenshots, and app logs that attach to chat. |
| **Review alongside the work** | Repository checks and coverage information, changed-file diffs. These are aids for inspection, not a guarantee that the agent's work is correct. |
| **Act without opening the app** | Approve, deny, or reply from notification banners (optionally behind Touch ID), send selected text from any app via the Services menu, and trigger Ask Herm from Shortcuts. |
| **A native Mac companion** | Global keyboard access, composer autocorrect and dictation, optional on-device Apple Intelligence summaries, system appearance, Reduce Motion support, and an optional Hermes pet that can roam from the notch. |
| **Generative UI** | Replies that render as native tables, charts, forms, plans, findings, graphs, runnable commands, and sandboxed offline HTML apps, with session and global artifact browsing. |

These are highlights of Herm's experience, not a list of features exclusive to Herm. Hermes Agent Desktop shares many underlying capabilities, including voice mode. The distinction is how Herm brings them together around ambient awareness, quick interaction, spoken conversation, and local inspection.

The design priorities are **useful attention rather than constant activity**, **clear status rather than assumed success**, and **keeping quick actions tied to the right session**. Future improvements should strengthen those qualities rather than add features for parity alone.

## The notch

The notch is the main way to use Herm. It sits against the left or right edge of your screen, stays out of the way while nothing is happening, and shows you when Hermes needs attention.
Side-notch previews and expanded side panels keep a visible themed border, including in Liquid Glass.
The preview animates within a window sized once per transition. Clearing a
completion leaves the task-list refresh until the collapse settles.
A microphone icon on the collapsed top or side notch shows when Herm is listening for the wake word.
On the side notch, extra space separates the mic from the bot and activity icons.

[![The Herm side panel showing tasks and provider quota from the screen edge](docs/media/notch-side-poster.webp)](docs/media/notch-side.mp4)

*▶ [Play the recording](docs/media/notch-side.mp4)*

### Hermes companion

Herm displays the selected profile's enabled Hermes pet just below the notch, outside its contour. Its
poses follow task activity: hover over it for a greeting or
click to pet it, without opening the notch. It stays below the expanded preview,
with an occasional celebration after successful work. Hover the notch itself
for status and Quick Message. The pet uses the same assets and selection as Hermes
Desktop and the TUI. All pet surfaces use the same renderer, with Hermes' row
order mapped to native image coordinates so animation does not cycle through
another row's blank padding.

In **Settings → Appearance → Hermes companion**, choose a pet from
the always-visible **Select a pet** gallery, enable or disable it, and adjust its Hermes size.
**Apply to Hermes** confirms the shared change; Hermes handles any download.
After **Apply to Hermes**, the floating pet uses the saved size (100% is the
sprite's native frame size). Its window and roaming bounds resize with it;
the Settings thumbnail remains compact. Oversized pets fit within the display.
Notch announcements, including quota changes, share a centralized pet-reaction
mapping; hovering and petting remain short-lived interactions.
This requires Hermes' `pet.*` gateway methods. Older runtimes keep the ordinary
notch and show companion availability guidance in Settings. Reduced Motion
displays a static sprite.

Enable **Roam from the notch** in the companion settings for walks across
the current display's bottom edge with directional animation, pauses, and periodic
returns home. Task activity and hovering pause movement; drag repositions it.
Right-click the notch or pet and choose **Call pet home** to return it. Roaming
is local to Herm, defaults off, and is disabled by Reduce Motion.

### What the notch shows

The top notch keeps the **Tasks** and **Quota** tabs inset from the preview edge.

The notch changes to reflect what Hermes is doing, so you don't have to keep a terminal open:

| State | What you see |
|---|---|
| **Idle** | A thin, quiet rail on the screen edge. |
| **Working** | A live indicator while Hermes is running a turn, a tool, or a background task. |
| **Needs you** | The Chats sidebar, dashboard, and notch flag approvals, questions, and other pending input even while a tool is running. Open the chat to answer password, vault, and setup requests. |
| **Finished** | A short announcement when a session completes, which stays marked until you open the result. Tool and background-task progress stays compact. |
| **Offline** | A clear indicator when the local Hermes runtime isn't reachable. |

Choose **Tasks** for session activity and **Kanban** cards, or **Quota** for provider limits. The notch remembers your choice when it closes. Select a Kanban card to open its board and inspector. The notch checks Kanban every 15 seconds while work is active and about once a minute when idle. The initial load stays quiet, and unchanged or failed refreshes do not announce. Up to 30 recent card updates remain until opened; active cards stay visible.

The notch quick panel shows **Needs your attention** first, followed by **In progress** and **Finished**. Kanban cards waiting for review appear below those sections when present.
New approvals, questions, and failures can play the macOS alert sound even while Herm is open. Use **Settings → Notifications** to change the sound or snooze alerts.

The Activity preview separates **Needs your attention**, **In progress**, and **Finished, not opened**. **In progress** shows the same working Bot count as the Bot picker. Working Bots without session rows appear beside the count or wrap below it on narrower screens. In each row, the Bot avatar or status icon shows activity alongside the chat title and latest update. The gateway and **Current** labels stay together beside the title.

Approval requests and clarification questions show their own status and a short summary, including requests from other sessions. New requests open the preview; select the row to review and respond in the workspace.

An automatic decision preview stays open for about six seconds and remains actionable while hovered. It collapses without dismissing the request, which remains available in Activity or its conversation.

Hover over an idle Herm face in the Bots list to see it turn around and face you again. Active Bots keep their status expression. Group chat thread titles show their full text in a tooltip without moving adjacent tabs. Panel reveals, selections, and jumps to messages use short transitions that respect Reduce Motion.

In the side notch and top island, working Herm faces take turns rotating all the way around and returning to face you. Uploaded portraits stay facing forward. Working and waiting Bots keep animating in every skin while you scroll or switch to another app. Core Animation handles whole-face movement. Reduce Motion pauses these animations.

The expanded top island fits its toolbar beside the camera housing, with Tasks, Quota, and the mic on the left and the ear and tab actions on the right. The toolbar moves below the housing when it needs more room.

Activity rows in the side notch and top island have no background fill at rest, including the current session. Both previews offer a labelled **Quick message** entry. Reply controls reserve their space so activity titles stay still on hover.

In the floating top workspace, click the task title or an agent face to open its conversation. Open the **running** count or **Activity** menu to switch between tasks across gateways, including items in review. **Needs you** and **Finished** jump to the first matching item. The quota ring shows the lowest remaining percentage. Hover for the provider, limit window, and available reset details, or click to open Quota.

Chat also shows Hermes Agent’s connector authorization and directory, MCP setup, and catalog install cards. Pending connection cards return when you reopen the chat. Connection and setup cards use the same callout styling as approval and clarification, with visible decision buttons and expandable technical details. Hermes reports the outcome back to the card, and saved tool results show read-only cards with spacing between consecutive results. Guided setup can collect your name and first-task choice in chat, and points you to Herm’s settings for Desktop-specific appearance and setup steps.

Conversation approvals, clarification choices, and secret/login requests share a compact neutral card with explicit status, labeled inputs, and grouped actions that stack in narrow panes. Reopening a local or remote gateway chat restores its pending approval or clarification and answer choices. Multi-select answers show their selected state; submitting keeps an in-place progress indicator and disables duplicate responses.
Clarification questions appear once above their answers, even when the running turn repeats the question in its reply stream.
When you return to a chat, Herm restores submitted clarification answers from the saved conversation.

Chat approvals keep **Deny** and **Allow once** visible in narrow panes and move longer-lasting permissions into the ellipsis menu. The wide footer shows all available choices. Press Return or Enter with the approval card focused, or from an empty composer while **Allow once** is in view.

The latest conversation approval stays visible as resolved after it is answered in the conversation or notch. This presentation is kept in memory for the current Herm process, not reconstructed after restart.

Choose **Quick message** in either Tasks view to start a new session without opening the workspace. Hover a session row to reveal **Reply** and compose directly beneath it; its reserved slot keeps the title stable. Reply stays visible while composing or navigating with the keyboard, and the reveal respects Reduce Motion. Replies stay tied to that session, and neither action changes the workspace’s selected chat. The compact composer keeps its own draft, preserves workspace attachments, and stays open while typing; **Close** or Escape leaves it. Failed sends keep the text for retry. Kanban rows show the assigned bot’s stored avatar or its existing fallback identity.

Choose a finished session row to peek at its **Latest completed reply** inside the notch. Copy an excerpt, open or reveal generated files, reply to that session, or open it in the workspace. Reading leaves the selected workspace chat alone. A deliberate selection marks the matching completion reviewed after its content loads; hovering does not. New results offer **Update** while the displayed excerpt remains stable.

The notch shortcut opens keyboard interaction: arrows select a session and Return inspects it;
Escape backs out and then dismisses. **More → Saved actions** prepares editable starter or custom
instructions without sending. **Working sets → Checkpoint** saves a note and exact quick-draft
reference for later resumption. **Watch activity** focuses ordinary session activity on one set;
blocking decisions and failures remain visible globally. Result Peek's **Compare with previous
read** compares two deliberately loaded snapshots, including changed output references.

The quick composer accepts dropped files and links, pasted text and images, and an explicitly chosen project for a new session. Its **To** picker captures the profile and session before sending. **Drafts** restores unsent content after a restart; missing or changed files remain visible. Images, one PDF up to 25 MB, and generic files use Hermes' attachment methods when supported. Interrupted or uncertain submissions require reviewing the destination session before resending.

**Settings → Notifications** controls the desktop alert sound and separate alerts for completions,
approvals/questions, session failures, automation results, Kanban updates, quota warnings, watched
pull requests, and watched repositories. New feature alerts are opt-in. Snooze all desktop banners
and sounds for 15, 30, or 60 minutes, or resume early; banner actions also offer a 30-minute snooze.
Snooze includes approvals and failures, keeps in-app attention visible, survives restarts until its
expiry, and does not replay missed banners. Quiet periods below still apply independently.
Use **Send test alert** and **System Settings** to check macOS permission, sound, and Focus settings.

Choose the bell icon in the Tasks header for a quiet period of 30 minutes, 60 minutes, or until you end it. Hover for the current quiet status. Completions, ordinary quota changes, and informational updates enter a digest. Approvals, questions, and failures that stop work can still interrupt. The same policy controls notch announcements, pet announcement reactions, and opted-in system notifications. **Review digest** returns to the recorded sources; it stores references rather than response bodies.

In the chat composer, dictation shows a live microphone waveform with controls to cancel, stop and edit, or send. Cancel preserves the draft from before dictation.

Quick approval and clarification answers stay tied to their original request, session, and profile. A pending answer blocks repeated clicks. A confirmed refusal offers **Retry**; an uncertain acknowledgment offers **Check request**, which enables another answer only after Hermes confirms that request is still pending. These answers preserve the workspace draft and attachments.

The status colors match the rest of the app: blue means active, green means healthy or done, amber means a warning or that Hermes needs you, and red means a failure.

Global hover tooltips show one floating, fully opaque, theme-aware panel beside the hovered control and above workspace content and scroll containers. Hover descriptions appear on first attachment and are cancelled when the control is removed. Long help wraps, stays within the display, and never takes keyboard focus.

Chat message timestamps appear on hover, with no separator after the assistant message actions.
User message footers leave extra space before the Copy icon.

### Quick Message

Quick message opens a clean message-only panel with a destination picker and Close.
Tasks, Quota, Quiet, refresh, and Open Herm controls stay out of the way while composing.
The attachment button, growing text editor, and send button share one borderless row. A new draft opens directly beneath the destination picker and grows with the text and attachments. Once the session exists, the 560pt conversation panel shows your sent messages and live
replies using the session chat's transcript and message actions. Follow-up messages
stay in that conversation; the destination menu starts a new one when you choose it.
The workspace's selected session and draft stay separate. The composer stays at the
bottom; attachments appear inside it.
The + menu offers files, paste, window capture, saved drafts, and discard; review and
retry appear for interrupted sends. Project choices appear only for new sessions.
Inline replies share the same composer and stay tied to the task's session.
Quota advisories are hidden in both composers; send failures remain visible. Return or Command-Return sends;
Shift-Return inserts a newline.

The notch also offers **Recall** for profile-scoped conversation search, **saved working sets**
for explicit destinations, and **session capacity actions** with acknowledged model changes.
Result Peek includes explicitly pinned sources, quoted corrections, Markdown export, and coding
review. Clean turn baselines enable scoped diffs.

Failed or pinned routines open a compact recovery view with execution and delivery shown
separately. Supported Pause, Resume and Run now actions retain the owning profile. Skills & MCP
repair uses Hermes' own installation, credential and OAuth paths. Targeted subagent steering
labels queued corrections honestly; fingerprinted memory entries can be inspected and corrected.
Each operation remains unavailable when its installed-runtime contract cannot be verified.

### How to use it

Session and group-chat lists, project pickers, inspector tabs, approval details,
usage labels, shared inputs, and the chat composer follow the window text scale. Markdown headings
and fenced code resize with reply prose.

Standard UI and conversation font sizes live in `DockTypography`; SwiftUI views
and native Markdown/composer text share these definitions.

Window mode uses standard 100% sizing for fonts, icons, and action
controls: 12pt body text, 13pt navigation labels, and 14pt conversation text. Text renders at its final size, with normal pointer and selection
coordinates on Retina and standard-resolution screens.

| Action | Result |
|---|---|
| **Hover** | Opens a preview with two tabs. |
| **Tasks tab** | Lists every session that's in progress, with the ones that need you first, plus finished results you haven't opened yet. Click one to go straight to it. |
| **Quota tab** | Compare remaining allowances and reset times in aligned rows or switch to the ring grid. A compact **Open Quota** button opens the full quota workspace. |
| **Mic button** | Starts a voice conversation right in the notch, the same as **⌥⇧ Space**. |
| **Ear button** | Turns the always-on wake word on or off: Herm listens on this Mac for “Hey <name>”. While it listens, a small glowing dot pings beside the bots on the closed notch. |
| **Click** | Expands the notch into the full workspace in the same window. |
| **Double-tap ⌘** | Opens or closes the workspace from anywhere. |
| **Double-tap ⌥** | Opens or closes the hover preview from the keyboard. |
| **⌥ Space** | Quick capture: opens a new message in the notch from any app. Change it to ⌃ Space or turn it off in Settings → General → Keyboard shortcuts. If nothing happens, another app is using the chord. |
| **Drag** | Moves the notch along either screen edge. Its position is saved. |
| **Right-click** | Moves the notch to the left or right edge, or quits the app. |

A typical workflow: start a long task in chat, collapse the workspace, and keep working. When the notch turns amber, hover over it to see which session needs approval, click that session, approve, and collapse again. When the task finishes, the notch tells you.

The notch quick preview shows each session's title. A bot's main chat is labeled with the bot's name and avatar.

Choose **Dots**, **Vertical line**, **Ring**, **Icons** (a status icon, with an unread mark for finished replies), **Count** (the number of working sessions), or **Bots** (the face of the Bot that is working, blocked, or finished, with a badge counting finished results) in **Settings → Appearance → Notch**, or from the gear menu's **Notch** submenu. Both switch the notch between a screen **Side** and a **Top island** around the camera. Count is the default. The selection applies immediately and is saved across launches. The vertical line sweeps while work runs; the ring rotates. All notch animations respect **Reduce Motion**. If you hide the notch, switching from the window back to the floating panel shows it again, since the panel opens from the notch.

## Features

Expandable detail sections toggle when you click anywhere in their header row, including the label and empty space beside it.

Async actions show local progress while requests are pending. Markdown PR and issue
links show an “Opening…” indicator while GitHub resolves their inspector tab;
settings, connection, memory, review, and group-chat actions expose pending feedback
and suppress repeat submission. See [the loading-state audit](docs/loading-states.md).

### Generative UI

With Generative UI on, written chats, bot replies and group chats automatically
turn compatible Markdown tables into sortable tables, labelled lists into fact
sheets and alerts into callouts. Simple answers stay in Markdown. The agent can
choose a chart for trends, a checklist for a plan or a comparison for a decision
without an explicit request for a card.

Completed replies show generated cards, Mermaid diagrams and Hermes inline widgets
in place, including HTML files the session's remote gateway can serve. Turn
Generative UI off to read text fallbacks. Original cards remain in Artifacts.
Inline widgets scroll with the transcript when they fit. Larger widgets use a
scrollbar that follows Herm’s theme.

In **Voice mode** and **Talk**, Herm can show charts, tables, maps, and other
read-only visuals alongside the spoken reply. Control visual previews in
**Settings → Chat → Replies → Generative UI** (on by default).

**What a generated artifact can contain**

| Kind | Components |
|---|---|
| Data | Sortable, filterable tables with aligned numbers; bar, line, area, and point charts with multiple series linked to a shared dataset (selecting a row highlights it in the chart); metric tiles with comparisons |
| Decisions and plans | Option comparisons against shared criteria, checklists, timelines with dependencies, and workflow steps (proposed, running, passed, failed, blocked, skipped) |
| Structure | Label–value fact sheets, callouts (note, tip, important, warning, caution), graphs (up to 200 nodes, solid or dashed edges, with status) and collapsible trees |
| Development | Copyable code blocks, review findings with severity, location, and recommendation, and runnable command cards |
| Media and sources | Source link lists, image galleries, and before/after image comparisons |
| Input | Forms with text, number, choice, multiple-choice, and yes/no fields |
| Connected records | Cards that open loaded pull requests and issues, Kanban tasks, Calendar items, usage reports, and the session Timeline in Herm's existing views |
| Interactive HTML | Self-contained HTML apps that use your Herm theme colors |
| Mermaid diagrams | Preview diagrams in chat and switch to the source code. Rendering is offline with the bundled [Mermaid](https://mermaid.js.org) 11.17.2 (MIT) |

Sections group related components, and metadata labels **Fictional data**, assumptions, source, and observation date when supplied. Generated status is the assistant's claim: a workflow step marked passed needs supplied evidence and is labelled a reported snapshot, never live state.

**Acting on a reply**

- **Forms** send your answers as a normal message to the original session. They never run actions and must not ask for passwords or approvals. Unsent values survive navigation until Herm quits.
- **Run in Terminal** on a command card opens the session Terminal in the project or worktree directory (or Home), in a fresh shell, so it never overwrites a running terminal. Each command needs its own click; code blocks stay copy-only. See [the command format](docs/generative-ui.md#runnable-command-cards).
- **Use in current chat**, **Ask about selection**, and **Revise…** add the reply as context in the composer without sending or replacing your draft. Revisions of the same reply are grouped, and you can compare a revision with the previous one.
- **Expand**, **View source** / **Copy source**, **Copy readable result**, and **Export…** (`.herm-ui.json`, or a standalone HTML file for HTML apps) live in each reply's menu.

**Safety and limits**

- **MCP Apps.** An MCP tool that ships its own view (the MCP Apps standard) shows an app card under the turn's activity. Click **Open** to run it in the same offline sandbox; it receives the tool's input and result and can request HTTPS links, each requiring native confirmation. Network access a view requests is listed but not granted, and views cannot call tools yet.
- Interactive HTML runs only after you click **Open interactive view**, in an offline sandbox with no network, storage, files, credentials, tools, downloads, popups, or device access. Closing it, switching session or profile, or restarting Herm resets it; changing the theme reloads it.
- A reply is limited to 1 MiB, 100 blocks, and 1,000 rows or points per block. Invalid or oversized replies show **Visual reply unavailable** with their readable text, the reason, and the source. While a reply streams, visual content waits until it finishes.

**Artifacts.** The session inspector's **Artifacts** tab and the global Artifacts library list interactive replies alongside files, images, and links. Outputs appear as transcript pages are indexed; the header shows when indexing is still in progress or incomplete. Saved tools are references to their original reply; inputs, sorting, and selections are restored for the same revision.

See [Generative UI formats and isolation](docs/generative-ui.md) for the `herm-ui` JSON format.

### Appearance

The Herm window's interface scale (its setting is temporarily hidden) is
**Compact** (100%), **Default** (110%), **Large** (120%), or **Larger** (130%). Icons and controls scale
with the text, and the choice is saved across launches.

[![Switching Herm skins across the workspace](docs/media/skins-demo-poster.webp)](docs/media/skins-demo.mp4)

*▶ [Play the recording](docs/media/skins-demo.mp4)*

Actions use visible buttons, including compact buttons in dense panes. Inline
navigation and Show more links stay underlined before hover, and linked GitHub
metadata carries a navigation arrow so it is distinct from static metadata.
Mode buttons such as **Annotate** show a short line while active. The line
fades in without resizing the button and stays visible with Reduce Motion.
Expand and collapse controls signal their state with their icon or label.
Session Pull Request and Issue warnings keep vertical spacing below the filter divider.

Workspace page headers use consistent text titles and subtitles, with refresh
and other actions on the right. Buttons share 12pt themed labels, hover and
pressed feedback, and disabled states. Shared action icons inherit their label's
skin-specific color, including on filled Glass and neon buttons. Repository Issues
and Pull requests buttons use their matching destination icons. Activity branch
pills use compact metadata sizing. Primary actions use a quiet accent tint;
secondary actions use the shared outlined or compact treatment. The pull request
Merge action uses matching icon and label ink on every skin, including filled
Storm and Glass controls. PR toolbar actions use compact sizing for a tighter row.
Merge uses a shared split button in the toolbar and merge panel: choose an available
merge commit, squash, or rebase method, then confirm the selected action. The dropdown
also opens merge requirements; repository rules and expected-head checks still apply.
Workspace pages, including Settings, use a flat theme canvas without a corner glow. Open Settings from the workspace or with the macOS Settings command (⌘,). Settings opens inside the workspace; Herm does not create a separate native Settings window.
Settings loads the runtime model catalog only when Models & tools opens, keeping General free of those backend requests.

**Settings → Passwords & Logins** manages the same profile-scoped vault as Hermes Agent Desktop.
Choose a profile to view credential metadata, add a website login (with an optional OTP secret), or remove a local entry.
The Password managers section shows backend-reported installation and lock status and supports enable, disable, unlock,
and lock. Manage external entries in their password manager. Passwords travel directly to Hermes through its authenticated
RPC connection and are never saved in Herm preferences or displayed in the credential list. Changes affect future fills,
including active sessions; removing a credential does not sign out existing website sessions. Unsupported or malformed
vault responses disable actions and show recovery guidance. Herm does not implement a separate credential store.

**Settings → Subagents** configures delegation per profile. Choose Default routing or an available model/profile
routing backend, and install the official Advanced Delegation plugin from the catalog when offered. Model routes
support adding, editing, removing, and choosing a default; profile routes show bot avatars and let you choose allowed profiles and a default.
Provider, model, turn limit, parallelism, timeout, and reasoning effort use explicit Apply confirmation and affect future
delegations. Running subagents keep their settings. Routing availability comes from Hermes; unsupported routes stay
disabled, and a blocked saved route is shown honestly. Route edits preserve additional backend options and credentials.
Existing direct-endpoint defaults remain intact and can be edited in Hermes Agent Desktop.

Herm uses one shared workspace design across every custom skin: consistent navigation,
content hierarchy, spacing, actions, and macOS system font. Skins apply their colors,
geometry, materials, and motion on top. Liquid Glass is the default presentation;
its light appearance lets more of the backdrop show through while retaining readable text.
The Skins gallery previews the sidebar, selected destination, primary action,
switch, and Bot faces together. Retro uses navy selections, Pixel uses pink,
and Phosphor uses green. Chat rows keep status colors visible inside a matching outline.
Action buttons keep distinct corners even on rounded skins. In GitHub, repository
facts and pull request checks wrap when you narrow the pane.
See [the design specification](DESIGN.md) and [UI refinement audit](docs/ui-foundation-audit.md).

Shared settings groups and integration icons now follow each skin's material and
geometry. Inspector tabs keep stable widths on hover, with full-title tooltips;
PR and Issues toolbars share consistent insets. Settings controls stack below their labels when needed,
and Bot filters adapt to narrow panes using shared actions. Long composer queues and background
task lists scroll within bounded trays so the message input remains reachable.

The default **Glass** skin follows macOS appearance. Dark uses a deep graphite
background with brighter text, while Light pairs a cool, pale canvas with white
frosted controls. A single native glass layer lets desktop color show through
softly without washing out chats. Cards and fields use fine edges and a neutral
tint over the blur. Popovers and sheets share the skin’s opaque canvas.
Filled graphite actions stay distinct from frosted secondary controls. **Clean**
uses porcelain surfaces with clearer outlines around the workspace, cards, and
controls. Light has a white reading canvas, a cool gray frame, and more distinct
selection and focus states. Clean keeps neutral graphite actions and stable palette
colors for projects, agent activity, and configuration inventories. System-following skins update
automatically when macOS switches between Light and Dark, including while the
workspace is open. Skin changes also apply to the side notch and its open preview.

Dragging files over an editable composer traces its outline once. Attachment
chips appear as soon as files or pasted images are staged. An image icon holds
the thumbnail's place while it loads. Dragging a queued prompt marks the insertion
point above the destination row.

In chat, the send arrow folds into the stop control while a reply is running. Thinking dots pass a highlight between them, and context compaction draws three lines together. Both indicators run in Core Animation. When a tool changes in a chat without a bot avatar, its icon draws once inside a continuous breathing halo.

Search, task details, and new columns open from their respective edges. Bot motion pauses during live resizing. Warm Light, Clay, and Dusk use shallower card relief. Switching skins reveals the new material from the pointer. Switch thumbs stretch between stops, checkmarks draw into place, and a side notch curves toward a pet as you drag it home.

Herm uses a content-first layout across skins: shared spacing and action sizes, quiet dividers, and cards reserved for distinct objects or tasks. Selected list rows follow the active skin’s selection surface.

Active navigation, icon rails, inspector tabs, and open sidebar toggles keep
visible selection treatments at rest, with filled icons and stronger ink. Liquid Glass
uses a tonal fill without a leading line. Selected
content rows retain a fine contour across translucent and solid skins.
Glass controls have clearer outlines in light and dark appearances.

All skins retain their own visual identity with balanced surface steps, clearer
supporting text, and quieter depth. Paper skins keep warm stock and ink; dark
skins keep their graphite, oxblood, steel, plum, phosphor, and neon hues.
Floating and springy skins lift actions subtly on hover and settle on press;
surface reveals follow each skin’s motion style. Reduce Motion disables these
effects, and Retro, Pixel, High Contrast, and E-Ink keep their controls still.

Status badges in Tasks, chats, and reviews use soft tints with the skin’s primary text color.
Urgent sidebar counts use a solid warning color with a contrasting number.

Choose from the skin gallery in **Settings → Appearance**. Each card is labeled **Built-in** or **Imported** and previews
its own material, geometry, and selection treatment. Switching skins
keeps the Appearance page selected while the new skin applies immediately. The gallery
reflows into fewer columns in narrow windows. The skin picker, Settings, and onboarding keep previews, labels, and checkmarks clear of card corners. The built-in skins
range from Hermes' desktop look (Nous blue with the etched backdrop from Hermes
desktop) and Ares' oxblood panels to folded
Origami, ruled Notebook, molded Clay, and silver-beveled Retro. Phosphor keeps the green scanlines
of the original Terminal skin, and existing selections carry over. The new Terminal skin uses a near-black
canvas, mint selection bars, and a single-rule composer with a `>_` prompt that lights up on focus.
Pixel has stepped arcade outlines, HUD has cyan
crosshairs, and Storm has Tokyo Night indigo with rain, matte blue actions, and solid selection markers. Navigation and composers follow the selected skin while keeping
the workspace layout and controls in place. Each skin also moves in its own
way: Hermes snaps like its desktop app, instrument skins move crisply, Cartoon
and Clay spring, and Glass, Dusk, Storm, and Island settle softly.

Skin changes also reshape controls. Phosphor uses green keys, Notebook marks actions with an
ink swipe, Swiss uses ruled actions, and mechanical skins use ridged slide switches. The gallery
shows each skin’s switch beside its type sample.

Canopy pairs matte evergreen with a lichen-colored frond. Capiz has pearl-rimmed ivory panels and teal underlines. Hi-Fi has graphite faceplates and amber tuning marks. High Contrast adds bold outlines and checked navigation in both macOS appearances.

To use a T3Code palette, choose **Copy theme JSON** on the theme page, then
open the sidebar gear → **Skins** and choose **Import from clipboard**. The same
action is available in **Settings → Appearance**. Herm applies the palette to its Clean skin and saves it
on this Mac. Embedded SVG conversation wallpapers such as Pixel Quest animate behind chat messages.
Reimport older copies to pick up their artwork. Reduce Motion uses the plain palette.
Palettes with light and dark variants follow macOS. Reimport a
theme to update it. To remove an imported skin, right-click its card and choose **Remove skin**. [T3 Themes](https://t3themes.com/)

Herm uses one centralized solid accent palette throughout the app: teal, amber,
violet, coral, blue, orange, pink, green, cyan, indigo, and tangerine. Neutral skins use gray actions and selection;
character skins use their own hue. Live work indicators use the shared blue status tone across sessions, bots, automations, and the overview. Status, charts, agent identities, and file icons reuse the
same approved solid color families. The [color-system audit](docs/color-system.md)
records the mapping for each app area; `make color-contract` guards future features.
Solid fills stay the same in Light/Dark; text ink adapts for readable contrast on each
theme, including Light/Dark, Monochrome, and E-Ink.

The desktop workspace card clears the full toolbar in both density settings.

The expanded floating workspace fills the panel vertically without extra top or bottom shell padding.
When docked at the top, the workspace starts directly below the status strip, which stays visible during startup.

PR lists use green for open work; Issues uses blue status icons with neutral state text.
Ordinary IDs, branches, and drafts keep neutral ink. PR readiness is colored separately from lifecycle.
Category colors distinguish calendar sources, automation, and file changes;
orange is reserved for attention rather than normal draft or modified state.

Shared tabs carry their selection highlight between choices. Navigation glyphs respond to selection, floating-skin controls lift gently on hover, and retained disclosures ease open and closed while preserving nested inputs.

Popover, section header, and list row actions use compact controls. Refresh and reconnect icons have descriptive tooltips.

Shared interface motion includes smoothly updating progress meters and section counts, short tab and navigation selection transitions, rotating disclosures, and subtle page and modal reveals. Loading screens, pending actions, and running session indicators use a four-tile mosaic. Each tile lifts and brightens in clockwise order, including on the Chats rail when the inspector is closed. These indicators follow the active skin and stay still with Reduce Motion or a motion-free skin. Controls remain usable and keep their layout footprint.

### Conversations

Press **⌘W** to close the workspace and keep Herm running in the menu bar.
Use **⌘Q** or **Settings → General → Quit Herm** to exit the app.

The chat composer updates its height to fit the draft when you finish resizing
the window or a pane.

In macOS **System Settings → Focus**, add **Herm** under Focus Filters to allow
all Herm notifications, only approvals and failures, or none. Routine notices
have their own toggle. Herm resumes its usual notification settings when the
Focus ends.

Herm accepts external links for exact IDs in the current workspace and profile:
`herm://session/<id>`, `herm://new?project=<id>&prompt=<text>`,
`herm://kanban/<task-id>`, and `herm://approvals`. A project link requires an
available local project folder. Encode each value separately: for example,
`herm://new?project=p_demo&prompt=Review%20A%2BB%20%26%20notes` uses `%20` for
spaces, `%2B` for plus, and `%26` for ampersand. The new chat opens with an
editable draft; review and send it manually. Approvals opens Chats Needs you;
each approval requires your action. Opening a saved chat from a link pauses its queued messages until you send them.

Manual `/compact` and `/compress` target the current conversation and profile, including a bot's main chat.
Herm distinguishes confirmed compression, no change, refusal and unconfirmed completion.

Standalone HTML MEDIA deliveries preserve complete local paths containing spaces; missing local files remain unavailable.

Saved conversation images are restored from Hermes history when reopening a session, including images stored within message content. Images in view are prepared first so an image-heavy session can stay responsive while the rest load. Images already shown in a cached preview carry over without duplicating them.
Emoji reactions on your messages sit on the corner of the message bubble or its image attachments.
Reopened messages omit Hermes' appended memory recall context and reconcile confirmed sends with saved history.
Refreshing a conversation keeps locally retained prompts near their original place when saved timestamps are available,
so a reply does not jump above its prompt just because Hermes has not confirmed the prompt as a saved message.
Sending means submission is in flight. Accepted means Hermes accepted the input, not that storage is confirmed;
Queued reflects an explicit queued acknowledgment. A matching turn start, proven row receipt, or
conservative history match clears the status. Herm keeps unconfirmed messages and attachment copies
on this Mac, scoped to their gateway, profile, and conversation, so they survive refresh and restart.
On unconfirmed messages, hover over the time to see the full date. In narrow chats, both
recovery links sit below the warning.
**Check status** reads recent Hermes history. **Resend…** checks that history before sending the same
message and attachments to the idle conversation. A missing row leaves delivery uncertain, so Herm
asks you to confirm the chance of a duplicate before it resends. If initial preparation fails before
submission, Herm restores the draft and attachments when the composer is free.

Recently viewed conversations can show their last loaded messages immediately while
Herm refreshes them from Hermes. Herm also preloads a bounded set of recent and pinned
conversation previews across profiles in the background. The title shows when the
conversation is refreshing or not current; session actions become available after the refresh succeeds. Drafts
remain editable, and the conversation menu offers retry if loading fails.

The session-title popover reuses the sidebar session row, with matching typography,
status marks, timestamps, inline project pills, previews, and session actions.

![A Herm workspace conversation with tool calls and files inline](docs/media/workspace-conversation.webp)

Workspace pages share Calendar’s top titlebar treatment, with sidebar toggles aligned
beside the traffic lights. Chat uses three full-height panes: the session list,
conversation, and inspector. One-point dividers keep workspace pane boundaries
visible as you resize them. Session rows stay visible while scrolling, and live replies
keep their place above the composer. The session title uses the available header space,
with actions inside the conversation pane; the inspector's tabs extend to the top of its own pane.
Visible status and loading animations continue during scrolling.
Use Space or Return to toggle a focused collapsible section header. In Timeline,
clear the search inline and continue typing in the same field.
In a narrow plan preview, look for **Remove from rail** in the file menu.
With several chats open side by side, ongoing replies collect text while you
scroll and show the latest text when the gesture settles. Other windows keep updating.
Focusing an open column keeps each chat’s reading position. Open tabs keep their
unsent drafts when you switch tabs or move between Chats and Bots. Older chat
pages prepare in the background and reuse the navigator’s existing rows.
Waiting history continues preparing if you resize the conversation at the edge.
Click anywhere in the view menu below **Search chats**, from the sliders icon to the arrow, to choose **All**, **Inbox**, **Agents & Groups**, **Sessions only**,
**Projects only**, or **Runs**. Chats defaults to **All** and remembers your last choice. Choosing a view clears search
and exits **Pinned**. The pin icon filters to **Pinned** in **Inbox**, **Sessions only**, and **Projects only**. Click it again to clear the filter.
**All** (overlapping chat bubbles) combines Pinned, Recents, Agents & Groups, Projects, and Automations. Each section scrolls independently so its header stays visible. Click a header to expand or collapse it. Drag it onto the upper or lower half of another header to place it before or after that section. Agents and groups appear directly under their section without gateway headings. Drag a project name onto another project in the same gateway. The highlighted line shows where it will land.

An amber warning triangle and count mark **Needs you** above the menu when a session needs input. Expand it to see the reason and agent for each request. **New chat** sits beside search.

Navigation distinguishes Chats (speech bubbles), Integrations (puzzle piece),
Artifacts (stacked files), and Bots (a robot). Chats shows a small
spinner for running sessions and a count of completed chats with unread updates
for the selected bot. Both appear together when work is running and results await
review; opening a completed chat clears its unread badge. Use **Mark all as read**
beside Refresh in the **Inbox** toolbar to clear unread updates across loaded
conversations in the current scope, including those under Show more. Badge calculations are
cached independently of transcript updates; status polling pauses while the
workspace is hidden or Hermes is disconnected.
Approval and clarification icons clear after a confirmed answer, including in
the session picker and dashboard. Old activity does not restore a cleared icon.
The **Chats** and **Bots** sidebars share a gateway filter. In **Chats**, choose a
gateway to narrow the agent list and conversations. Use the stacked layers icon to the right of **New chat**
to choose a gateway. When filtered, the gateway’s name appears there. Hover for the
full name or open the menu and choose **All gateways** to clear the filter.
The menu stays available if a gateway disconnects.
With the bot rail on, its top icon and small **All** caption open the gateway menu. With one gateway, the All bots button shows just **All**. The avatars below
follow the selected gateway, or show bots from all gateways when unfiltered.
Choose **All gateways** to browse sessions across gateways, or **All agents** to
browse the selected gateway without an agent filter. **All agents** stacks avatars
from the current gateway scope, keeping each face distinct where they overlap. In **All gateways**, the bot
picker lists every visible bot under its gateway name. To start a chat from
**All gateways**, click **New chat**, choose a gateway, then search for or
select a bot on that gateway. Changing gateways keeps the
sidebar header in place and does not switch the open chat. The sidebar stacks enabled session sections below
search for the current scope. Click a section title or press Space or Return
when it has focus to expand or collapse it.
Brief activity banners stack downward from Chats search, keeping the toolbar clear.
Each banner leads with a status icon, followed by
the bot's avatar and name. They show running, finished, waiting for input,
approval, and clarification.
Inbox shows conversations directly below the toolbar and agent switcher. Main chat and session titles are one point larger than previews throughout the chat lists. Semibold section headings separate the lists, and selected and unread chats stand out from ordinary rows. In the bot picker, drag a profile's handle to reorder it,
or focus the handle and use the arrow keys. In **All gateways**, each bot can
move within its gateway group and each gateway keeps its own order. Drag it to the top or bottom edge and hold
there to scroll through a long list's hidden profiles in the same drag. The order is saved locally across restarts without changing the
selected profile or its conversations. Choose **All agents** at the top of the
agent picker to merge every bot's pinned and recent conversations into one list; each
row shows its agent’s avatar. Hover for the name. Opening the chat switches to
that bot. The sidebar reuses its Recents and Automations groups and unread inventory while you hover, scroll, or search. Each section header stays at the top of the scrolling
list until the next section replaces it; rows remain lazily rendered. Click a
section header to expand or collapse it even while the list is still scrolling.
The section heading and rows update together without refreshing the open chat.
Pinned conversations also remain in Recents. Pinned keeps the pins it already showed while the switched bot's own pin list is
still loading; a chat drops out only when that list, a recent-session scan row, or
an acknowledged pin change settles it.
Recent chats and pins appear as soon as the first page arrives. Older chats load
in the background and join search as they become available. Background polls and
runtime notifications refresh the latest history page, reusing older loaded sessions
for up to five minutes. Explicit refreshes reconcile the full saved history immediately.
During sustained session activity, Herm batches sidebar refreshes and gives chat opens
and history reads priority over background session lists.
One Hermes request loads recent chats for all bots. Switching to a bot shows its
conversations at once: the list Herm last showed for that bot, or on a first visit
its rows from that all-bot request. Hermes is then re-read quietly in the
background. Returning to a bot reopens the chat it was left on, at the same
reading position when that transcript is still cached. Retained lists stay keyed
to their own profile and are cleared when the Hermes sign-in changes.
Startup confirms the selected bot before reopening its last chat. Bot avatars and
live status load independently of restoration.
Recently opened chats show their cached transcript immediately across bots, split tabs,
and detached windows while Hermes refreshes it. The cache is bounded and held in
memory. The opening preview includes bot replies received while you were away.
Herm gives running sessions priority when it preloads bot main chats, pinned
chats and recent sessions. It shows the latest available messages while Hermes
confirms live state. Text still in transit appears when Hermes delivers it.
In **Agents & Groups**, use **+** to create an agent, group chat, or folder. With several gateways, choose the destination in the submenu. The **…** menu offers **Generate Herm Faces**.
In **Projects only**, use **+** to create a project or add a folder. Refresh is beside it above the project list.
**Runs** puts refresh and mark-all-read beside the view menu. The smaller, muted **Show more** links reveal up to ten additional sessions at a time, including under agents and projects.
For additional gateways, Chats checks saved history when the sidebar preview is short. Selecting an agent with few recent chats checks that agent’s own history. In **Agents & Groups**, expand an agent or use **Show more** to reach older sessions.

In **Agents & Groups**, choose **All gateways** to see rooms under each gateway’s name.
If the connected profile has no rooms, Herm also checks the gateway’s default profile. Collapse a gateway to reach the next one. Search includes rooms under collapsed
headings. Each gateway refreshes independently and shows when its list is empty,
unavailable, or displaying saved rooms.

Group chats render messages as you scroll and reuse recent messages from the sidebar or the last visit. Opening
a long room starts with 100 log entries, with earlier history available on demand.
A complete, already-read preload can show immediately on the first visit while
Hermes confirms the session.
When scrolling back, Herm requests the next stored page before it needs to mount
older messages, leaving the current reading position in place.
Rich replies keep their full height while mounting nearby Markdown sections.
Moving within the displayed transcript does not rebuild message positions.
Interrupted turns keep their tool activity above the next prompt after a reload.
The conversation sidebar reuses pin and project-menu lookups as rows scroll into view.
The sidebar combines small width changes during divider drags so the handle can
keep moving while visible rows reflow. The list takes the exact width on release.
Split chats take turns reflowing and completed replies reuse measurement at nearby
widths. The message map loads older prompts after the divider is released.
The inspector keeps its contents mounted as it moves between a column and a floating overlay.
If Hermes times out while opening a stored chat, Herm can still show its history
read-only, including older messages as you scroll. Retry loading the conversation
to respond. A conversation timeout does not make the session list unavailable.
When the opening position is unknown, Herm opens at the first confirmed unread
reply. If older history is needed to locate it, the transcript opens while Herm
checks. You can jump to a message as soon as its row loads, even while Herm is
looking for the unread marker. Scrolling or jumping to a message keeps that
reading position when the unread marker arrives. A reply that arrives during
the check does not clear the opening marker.
When the loaded transcript covers that check, opening the conversation uses the
same history read to position the unread divider.

Chats, Activity, and other desktop pages share the window's layout host. Showing
or hiding the Chats list or inspector applies the new pane widths immediately
and keeps each mounted pane's state.
With Chats collapsed and the inspector open, pane widths follow window resizing
without revisiting the workspace root for every minimum-width change.
Chats groups and sorts background session activity off the main thread.
Focusing an already-loaded split column keeps both conversations live while
the inspector follows the selected column.

The inspector’s **Open a new tab** grid puts **Canvas** among its primary tools where available. Hovering or focusing a card highlights its edge while keeping the text and icons at their usual contrast. Use **Show more** for **Source Control** and the remaining tools, including Pull requests and Issues.
Voice runs while the Talk tab shows. Choose **Conversation** from the inspector’s
**+** menu or empty grid to open another session, Bot chat, or group chat in split view.
Opening the inspector in the floating desktop panel keeps the conversation visible beside it, with the inspector tab row matching the chat header. The three panes default to roughly 25% list, 40% conversation, and 35% inspector, with adjustable dividers and minimum readable widths.

Each Terminal inspector tab owns one shell; open another Terminal tab for a separate shell. Terminal options use a vertical-dots menu beside Previews.
In a local terminal, choose **Copy saved command** from that menu to copy a
terminal command from Workspace actions without running it. To open a web link
in the current chat’s Browser, select the URL, right-click and choose **Open in Herm**.
In a local, SSH or gateway terminal, select output and choose **Attach to chat**
to add it to your draft without sending it.

The session rail shows beside the transcript and composer by default; use the
stacked-cards **Hide session rail** button beside Conversation actions to hide it. The rail and its toggle hide
when the conversation column is narrower than 800pt, including when opening or resizing
the third panel leaves too little space. Widening the column restores the chosen visibility.
Both density settings reserve the rail's full width so it does not cover chat content.
The session rail shares the chat canvas, with the transcript scrollbar at the outer edge.
The card is titled **Session overview** when no repository is selected.
Its sections summarize pending questions and approvals, the session task plan,
delegated subagents, workspace checkpoints (with diff and a confirmed restore),
outputs, pinned messages, and the current workspace alongside Changes and PRs.
Expand **Changes** to see staged edits labelled alongside working tree edits.
With eight or more rows, filter by path or a renamed file’s previous name. Press Escape to clear the filter.
Collapsed sections flag missing plan files, failed output or pin refreshes, and unavailable PR details.
**Needs attention** stays first. Automatic order puts active tasks and running subagents next.
Open the rail’s **…** menu to **Collapse all** or **Reorder sections**. Use the arrows and
choose **Done** to save your order for all chats on this Mac. **Restore automatic order**
returns to activity-based ordering. Expand **Workspace** to copy the full path or branch name.
Subagents show identity and status in the rail. Live status wins, and nonterminal
history without live evidence is shown as status not current. Click a worker or
**Open work journal** to open the on-demand **Subagents** tab. It does not appear in
the inspector’s new-tab picker. The journal shows reported progress and tools even
before the parent Timeline can place them. It also reads recent stored activity from
the linked child session when available. Filter workers by status and compare their run bars on a shared clock to see which ran together. Workers without reliable timing stay visible without a bar. Select a worker to see its assignment, latest action or result and recent events in Overview. Use **View all** to open the full activity list. Search Activity for a tool, file or result across the available history. Wider windows show the roster and details side by side.
Profile-routed workers use their matching Bot’s name and avatar when available.
The header in Overview and Activity shows the worker’s profile and model with a
model family icon where recognized. Hover over a field to read its full value.
Other workers show their reported name, role, or model route with a worker icon.
File actions show the same file-type icons as chat.
**View in Timeline** is available for workers or events recorded in the trace.
Journal history prepares in the background and stays in place during resize or refresh.
Tasks share the composer's status indicators and ordering: in-progress tasks first,
pending next, and completed or cancelled tasks last. The active task remains visible
in the Tasks summary and uses a highlighted row and progress indicator when expanded.
Empty sections stay hidden. Sections open and close immediately. Expand a section for details; **Respond in chat** reveals
the existing request at the end of chat and focuses the composer, a pinned item jumps to its message, and
**View all outputs** opens Artifacts in the third panel. Output rows use the shared
file-type icons for images, documents, archives, and code. Outputs reuse the shared
artifact index and refresh after a turn or from the rail's refresh action.
Disclosure carets align with the first-row icons, including wrapped titles and task summaries.
Pull requests also collapse as a group, with a count and a bounded list of individual PR quick views.
New references load their own details. **Refresh session rail** updates the PRs already in view.
PR membership comes from explicit links in the selected chat or targeted PR tool operations;
repository listings, searches, and other sessions' history do not add their results.
Live results must belong to the selected response. Switching sessions or profiles resets
rail state and its cached workspace folder; tasks, plans, outputs, attention, and pins use that session's data.
The Plan section lists the `.hermes/plans/` files the chat names and any plan you added with **Add to rail**, with progress from their checkboxes or else the session's task list, and a Track progress action when neither has any; selecting one opens it in Plan view. Visible rails and document previews share file updates when a plan changes.
The rail picks up file edits while it is visible and reuses parsed plans and unchanged chat references.
Workspace uses a colored folder icon, a project name and path, and labelled branch
and latest-commit details.
Changes reflects Git status for the session's worktree. Explorer and Source Control follow the folder
confirmed by Hermes, including linked worktrees outside the original project. Chats sharing a worktree
share its local edits. The composer shows the folder and branch row for Git worktrees.
In that menu, find the current worktree above a searchable list. Its status labels
stay in place while Git refreshes the same checkout. From the list,
choose another worktree, then **Move this chat here** to keep the conversation in that worktree, or **Start a new chat here**
to carry the unsent draft into a new chat. Moving waits until the current turn ends, and the chat then stays in the chosen
worktree even if the agent works in another one. A chat that has not sent anything simply starts there. **New worktree task** creates a new worktree
and moves the draft to a new chat there. Existing terminal shells keep their folders and running commands.
Use **Add to project** or **Move to project** in a conversation's menu to re-home it under another project; the conversation keeps its history and the project label and lists follow at once. It is unavailable while the conversation is working or waiting on you.
The icon has no background and highlights when the rail is open. Its floating
cards sit over the same continuous conversation background, with the conversation's
scrollbar at the far-right edge beyond the rail. The rail discovers PR
links in loaded conversation messages and targeted PR tool activity in the background, fetches their GitHub details,
and shows PR details inline. Refresh updates details; missing access shows
an unavailable state. The rail uses a quiet repository card with compact PR rows
and a **Changes** row when that session's repository has local edits. The wider card
hides the PR section when no PRs are linked, and shows one empty state when no section
has data. Click Changes to expand the file list, then a file to
open it in a session preview tab. PR rows show quick details in the card. Every
expanded detail area has a 280pt maximum height and scrolls longer content inside
the card; short content keeps its natural height. **View all changes** remains below the file list.
Use **View all changes** to select Source Control, or activate a PR row to open a
separate, closable PR tab in the third panel; the center stays on Chat. Counts show
tracked text additions/deletions against HEAD; new and binary files remain included in the file count. The card's actions menu
refreshes both GitHub and repository data. Hide the rail to give the conversation
its full width.

Session list spinners follow Hermes’ live execution state and refresh every ten seconds while the sidebar is visible, including unopened sessions for the selected bot. Recent writes alone do not indicate running work; the next live refresh clears missed completion events.
Approvals, clarification questions, and secure input requests appear in the
chat that owns them, including a bot's main chat under **Bots**.

The empty chat centers the orb, introductory text, and composer together. Once a message appears, the welcome fades in place and the composer glides to the bottom. Transitions respect Reduce Motion and motion-free skins.

Every third-panel tab can be closed, including the last one. With no tabs open, use the launch cards, the **+** menu, or **Command-Shift-T**.

Tab close buttons have full-height click targets. Hover a tab’s icon or name to expand the tab in place, revealing its complete name and close button. Compact tabs return to icons when the pointer leaves. Labels use the available width; only the tabs needed to fit the strip collapse, with the active name kept visible when possible. Switching tabs or resizing reveals the active tab automatically. Drag its name or icon to move the tab while the window stays still; the tab menu also offers Move tab left/right. The + menu stays reachable, and each conversation keeps its order during the current app run.

Inspector tab hover expansion uses a leading-aligned row without width animation. Drag previews carry the whole tab, including its icon, title, background, and close action.

Session workspace tabs share a centralized 16pt horizontal inset. Artifacts uses the
tab title and a compact status, search, and filter toolbar. In artifact detail,
the small Back arrow returns to filtered results. If a refresh removes the selected version, detail returns to the latest available artifact or the list. Open and Copy stay visible,
and Save and Reveal in Finder are in the more-actions menu when available.
Browser keeps its toolbar inset while rendered
webpages fill the available tab width, including additional browser tabs.
Restored browser pages and inactive terminal shells open when their tabs are used. Changing sessions only lays out that session's tabs and does not stop terminals in other sessions. Deleting a saved session closes its local terminals.
Already-open pages and running shells keep their state when you switch tabs.
Local Review searches the loaded comparison in the background.
Pull request, issue, and simulator tabs avoid a second outer gutter around their content.

Messaging sessions show a compact source pill beside the preview, including Discord, WhatsApp, Telegram, Slack, and other reported integrations. Unknown integrations use a generic icon; local sessions omit the pill. The session list and search exclude internal tool, one-shot, delegated subagent, group member, and Kanban worker runs. Scheduled runs remain under Automations.

Markdown GitHub pull request and issue overview links open the shared PR or issue detail view in chat’s Pull Request or Issue inspector tab
when that page is enabled in Settings and GitHub resolves the item. Each chat keeps
its own GitHub selection; opening a link leaves the conversation visible. Disabled pages,
unavailable items, and links to anchors or subpages retain the browser fallback.

- **Streaming chat** with Markdown (including tables with optional outer pipes and table text sized to match reply prose), images, tool output, and inline clarification requests. History prepares image thumbnails in the background. Response text reflows at the current pane width, keeping its action rail beneath the content when resizing. Fenced blocks wrap long lines, grow to show their full contents, and follow the window’s light or dark appearance.
- Visible reply text stays on screen when the final streaming batch is still being prepared at completion.
- **Image previews** preserve their original proportions without square padding, so wide and tall screenshots fill their intended thumbnail size. Click a local image to open the full preview. Remote images from other than known static hosts ask you to load the preview.
- **Website links** show an inline favicon beside their underlined label. GitHub links use a bundled, theme-aware mark; bare PR and issue URLs display as `PR #123` or `Issue #123`. Other public sites load `/favicon.ico` over HTTPS with a globe fallback.
- **Working bot**. In chat, the bot looks up while thinking, scans as it searches, taps as it edits, and nods while replying. Its face follows the current step, including approvals, questions and context compression. A completed step gets a brief acknowledgment beside its own icon. The bot moves inside a fixed space so the transcript stays put. Hover over a working bot to see it react without losing its status. Reduce Motion keeps the artwork still.
- **Running activity** keeps duration text free of shimmer. Approximate elapsed labels update when their displayed second, minute, or hour changes. New tool rows fade in without animating the transcript's layout. The native highlight keeps moving while scrolling and is hidden under Reduce Motion or motion-free themes. Running and completed tool durations align at the right end of each chat activity row.
- **Workspace resizing** moves pane bounds with the pointer and reflows content at a lower rate during the drag. Chat history prepares larger batches ahead of the scroll so a read position needs fewer mount and anchor corrections. Long Markdown replies reuse their ready-to-display sections across nearby scroll positions, and cached history frames are assembled in small slices. File review and GitHub refreshes stay in the panes that show them.
- **Completed activity** starts expanded when the response has no text or images; the activity disclosure can still be toggled.
- **Edit activity** can expand to a selectable, wrapped diff preview that scrolls vertically.
- **Reply files** combine delivered files and edit previews when their paths match exactly. Diff counts reflect the available previews. After downloading a file, use **Show** to reveal it in Finder.
- **Long-running chats** keep preview rendering focused on the current reading window. At the live tail, Herm can release older completed turns after verifying they can be reloaded from Hermes. It keeps unconfirmed messages in place. Stored images load thumbnails as their rows come into view and load a larger image on demand when opened. Earlier messages remain available through chat history.
- **Chat tabs across gateways** accept sessions from any enabled gateway. Drag a session onto the chat to add a tab or split into a column, or drop it onto the inspector to add it to the active chat column. The new tab uses the dragged session’s gateway and profile. The inspector follows the selected chat and uses that gateway's tools.
- **Transcript scrolling** follows new output only while you are at the bottom. Scrolling up keeps your reading position through streamed replies, new questions, and transcript refreshes; return to the bottom or choose the floating **Scroll to bottom** arrow above the composer to resume following. The arrow appears whenever you are away from the latest content and shows a count when new messages arrived, with an opaque background that keeps it legible over the transcript. A single travelling rim highlights unread messages or an active response; the down arrow stays still. The control eases into view and animates count changes. Loops stop under Reduce Motion, motion-free skins, or a hidden workspace. Completed assistant replies of every length create nearby text sections as needed while preserving their full height and selected text. Completed replies reuse their line wraps across nearby divider positions and reflow at the final width. New sections enter the scroll view already sized for the current width. Conversation scrolling uses 240-row history pages and starts fetching older history before the local buffer runs out. The visible window stays bounded as adjacent messages prepare for scrolling. A requested page wakes preparation immediately. Prepared rows enter the window in small slices, and each slice preserves the current reading position. After you return to the latest message in a long chat, Herm releases older loaded pages and can fetch them again. Replies with tool activity and hidden entries also continue loading older pages. A session-scoped coordinator owns paging and navigation; unrelated workspace refreshes leave transcript snapshots unchanged. Bot turns running outside Herm update the newest rows without discarding older history you’ve loaded or jumping away from your reading position. Activity in other sessions and streaming activity outside the mounted history window also leave the visible transcript unchanged; returning to the live reply shows its current activity. Background tool progress updates session labels independently of approvals and failures. Requested history pages prepare during scrolling and stay pending until their measurements are ready; bounded in-memory height measurements survive row remounts. Long streaming replies reuse stable Markdown sections and prepare only changed chunks. Chunk preparation moves to the background when a live reply fills its editable tail, including when several sessions stream together. Sequenced background terminal output skips chat rendering and no longer causes unnecessary gateway recovery reads. Navigator history is reused across activity updates, and ordinary Markdown streaming avoids restarting visual-reply parsing tasks. Find shows matches from the loaded conversation first while it searches older history in the background. Older history stays out of the visible transcript until you select a result. Long message maps build in the background and reuse existing previews. Activity updates reach only the message owning the relevant bot dispatch. During manual scrolling, live replies defer text reflow and show the latest received text when scrolling settles. Jump to latest respects Reduce Motion and lands immediately if the window is hidden.
- Interim assistant replies stay in the transcript when the final reply arrives. After tool activity, the final reply appears even if Hermes only sent its text at completion.
- Voice previews follow the final reply. A visual that survives a rewrite stays open, and a final reply that removes the visual clears its preview.
- Adjacent history prepares its text layout in small slices before it appears, creating measurement views only for uncached sections. During scrolling, each layout adds up to four ready messages while the full history page continues preparing. Prompt bubbles reuse their measurements and reserve leading space with a fixed inset. The current page stays visible while it prepares; an unusually slow preparation falls back to normal rendering so older messages remain reachable. The transcript pauses hover while the viewport moves, including through momentum or a scrollbar drag. Split panes update their own constraints when scrolling or refreshing content, reducing layout work in the surrounding window. Timeline updates its row window only when the buffered rows change.
- Scrolling resolves the mounted message positions in one batch. Loading older messages updates the transcript and search data directly. The composer and session rail update as their own controls and cards change.
- Switching sessions in the same pane keeps its scroll view in place. The new conversation restores its own reading position or the latest message. A cached conversation is revealed after its saved position aligns with the viewport.
- In tool-heavy conversations, file-change summaries prepare alongside nearby messages and are reused while scrolling. Saved system notes stay available when older history is released from memory.
- Opening a Bot-heavy conversation shows the recent preview first while older Bot activity prepares in the background. The session rail checks new rows for outputs after a turn, using a full scan when refreshed or when the stored history boundary changes.
- Long chats release older archived Bot rows and restore them as you scroll back. Live updates reuse Timeline's Bot history, and large sidebar badge counts prepare in the background.
- **Jump to message** sits on the left edge of wide conversations, with hover previews opening to the right. Find opens along the same left edge. Herm prepares message previews when either control needs them.
- **Reply activity**: tool steps fold into a summary when a reply finishes. Long streamed replies stay visible while final Markdown preparation yields to input. Matching text sections keep their selection, and opening or closing the steps updates the transcript in one layout change.
- **Message actions**: completed replies show Copy, Retry, and More, with timing metadata aligned to the right. More contains read aloud, branch, reply, pin/unpin, open in a tab, and forwarding to a bot. Active playback keeps a Stop control visible.
- **Bot replies** expand beneath their activity pill into padded cards with vertical breathing room and fully selectable text.
- **Pinned conversations** use Hermes' own pin, so pins are shared with Hermes Agent Desktop and `hermes sessions pin`. Drag a conversation within Pinned to reorder it using the animated insertion line. Pin changes appear after acknowledgement; older refreshes cannot undo them. Saved TUI sessions without an HTTP execution owner use Hermes' verified, profile-scoped pin/unpin command.
- **Action errors** appear in a popup with a red background at the bottom-right of the active Herm window or sheet. The close button accepts the first click while the workspace keeps keyboard focus. Session, model, group, Bot visibility, project, task, automation, memory, GitHub, source-control, and login-setting actions report failures with sanitized details. Background refreshes retain their inline unavailable or stale states.
- **Bot and activity previews**: click a known bot mention pill, a bot dispatch pill, or an activity row to open its own closable third-panel tab. Inspect the available bot profile and model, full dispatched task/reply, or tool input, output, arguments, timing, and changes. The preview action stays in the message bubble’s More menu; inline previews use clickable names and rows. Existing tabs are selected and refreshed instead of duplicated; unloaded data is labelled as a captured preview.

- **Images in replies** keep their aspect ratio and fit their actual height, with file actions directly underneath. Click a local image or its **Open** action to view it in the session inspector, where zoom controls let you inspect it at different scales.
- **Message reading tabs**: use a message bubble’s **Open message in new tab** action to keep a completed message visible in a closable third-panel tab while you work. Tabs support Markdown and attachments, stay scoped to their conversation, and last for the current app run. Reopening the same message selects its existing tab. No backend patch is required.
- **Markdown file links** show a file-type icon next to the link label. Click to open the file in the chat inspector.

- **Pinned messages**: pin or unpin saved user and assistant messages, then use **… → Pinned messages** to jump to them. Bubble actions refresh their session target when a conversation resumes under a new runtime ID. Accepted pins survive transcript-view replacement and remain scoped to the selected conversation. Pins live in Hermes and survive compression. They bookmark messages for navigation; they do not keep them in model context or protect them from deletion or rewind. Profiles and new branches have independent pin lists. Requires the message-pins backend patch in [docs/message-pins.md](docs/message-pins.md); stock runtimes show an unavailable notice.
  Hover over a pin in the popover or inspector to read its excerpt in a solid preview. Message pin updates open the pinned list after verification. Errors remain visible across refreshes until another attempt or conversation reset; an unavailable or mismatched reread leaves the saved state uncertain.
- **Dangerous-command approvals**: *Deny*, *Allow once*, or *Always allow*. *Always allow* is saved to the Hermes allowlist.
- **Split session panes**: drag a session from the sidebar into the chat area, or use **Open in Split View**, to work in up to three columns side by side. Each column is a tab group with its own transcript and composer. Click any tab to make it the active session; the header and session menu move to its column, and the inspector opens beside it. Clicking a session already open in the chat layout from the sidebar briefly highlights its tab without switching conversations. Drop onto a column to add a tab, or at the trailing edge to open a new column. New tabs and columns open beside the session you came from. Bot main chats split the same way from the Bots page, and group chats can be dragged in or picked from the **Group chat** menu as tabs. Tabs show the same status as the sidebar (working spinner, unread count), and Bot tabs show the Bot's avatar and name. Columns last for the current app run.
- **Pop-out conversations**: choose **Pop Out Conversation** from a session's, Bot's or group chat's context menu (or **Pop out conversation** in the Conversation actions menu) to move that conversation into its own small floating window, which you can drag to any screen. It shows the transcript and composer with the same chat tools as the main window (folder and worktree bar, ⌘F search, quota) and stays above other apps. Opening a message, file, tool call, or bot preview expands a panel beside the transcript. Clicking the session in the sidebar brings its window forward. Closing the window keeps any running work going in Hermes Agent, but discards an unsent draft and any queued follow-up prompts. Group chat rows also offer **Open in Split View**, like Bot rows.
  Covered conversation windows suspend transcript snapshot updates and Markdown prefetch until they are visible again. Hermes Agent continues the turn while the window is covered.

### Chat views

Main Bot Chats appear in **Bots** only. Ordinary bot-owned conversations remain in **Sessions**.

The chat sidebar has a **Search sessions** field for loaded session titles, previews,
and project names in the selected bot scope. Results include pinned and project
conversations beyond the ten recent rows. Clear the field or press Escape to restore
the normal sections. Search runs in the background against the loaded session index.

Click **Pinned** beside the chat filters to see pinned chats and messages. Click it again to return to your previous list.
Use **Show sidebar sections** in the sidebar ellipsis to choose which other sections appear.
The menu stays open while you change multiple sections.
**Unread**, **Needs you** (approval), **Running**, and **Archived** open directly
in the list and follow the selected bot scope. Open **Archived** to load it and search its
conversations. Recents is always enabled. In **Inbox**, **Sessions only**, and **Projects only**, open the **…** menu beside **Pinned** to change how you switch agents.
Herm remembers the layout on this Mac. In all three layouts, selecting an agent puts **Main chat** above the conversation list. A divider separates Main chat and its two-line preview from the sessions below. A short line on the left marks Main chat when it’s open. When the picker shows a selected agent, its avatar is hidden in Main chat, session rows and that agent’s message headers. In **Inbox**, the agent’s sessions appear directly below it. Right-click **Main chat** to refresh conversations or mark them all as read.

- **Horizontal list** is the default. Click an avatar to filter chats. The **All** tile shows up to three overlapping agent avatars. Click **All** or the highlighted agent again to clear the filter. Right-click for **Open main chat**. Drag left or right to reorder agents.
  With multiple gateways, each avatar shows a local or remote icon. Hover for the gateway name.
  Hold near either edge to scroll. The list and rail share the same saved order for the selected gateway.
  In **All gateways**, you can drag agents across gateways without changing the order inside each gateway.
- **Agent picker** filters the list by agent. Click **×** to clear the filter.
- **Agent rail** keeps agents in a column with the gateway menu at the top.

Drag a conversation within **Pinned** to set its saved order. Recents and
Projects list conversations by last update. Hover over a project pill to see
its repository path. Hover over a session to reveal its actions in place of the time.
Session rows show circular badges for the agent avatar and gateway icon, with compact pills for the project and source. Hover over the row to preview the message or over the gateway icon to see its name.

The **…** menu beside **Chat tiles** also offers **Agent switcher layout**.
Horizontal and vertical three-dot menu icons use the same heavier weight across Herm.
The agent rail has room for avatars and activity badges.
The ring around a working Herm face spins in both the Bot rail and the conversation in every skin, unless Reduce Motion is enabled.
Click an avatar to switch bots, or choose the **All** tile at the top to see
sessions across profiles. Scroll to see more avatars and drag them to reorder the rail.
As in the picker, holding a dragged bot near or past the top or bottom of the list
scrolls to bots outside the visible area.
Hover over a bot in the rail to see a profile preview with its avatar, name,
role, and description.
Herm remembers the layout and shares the saved bot order with the picker.

Chats has two layouts: **List** (one conversation beside your sessions) and **Tiles**
(active and actionable sessions). Click **Chat tiles** in the Sessions header to open Tiles,
or **Show chat list** in the Tiles header to return to List. **Settings → Chat → Layout → Default chat
view** chooses which layout the Chats rail button opens. Tiles cover every bot's
loaded sessions that need attention or review or are in progress, with no bot picker;
with several bots each tile shows its bot avatar and name. It is not a complete historical archive.
Use the gateway picker at the right end of the Chats header to switch boards. For **New chat**, choose a gateway when several are available, then search for and select an agent.
Tiles follows the sidebar gateway selection and defaults to the primary gateway
when the sidebar shows all. Remote tiles and **New chat** open directly in the
selected gateway’s workspace. The sheet controls below apply to the primary gateway.
Opening a tile from another bot switches to that bot.
Opening a tile shows its cached transcript when available, including the currently open
conversation while it refreshes; actions become available after the session resumes.
The **Ready to review** header has a **Mark all as read** button at its trailing edge that clears every tile listed there (respecting the search and project filters).

Tiles are grouped into **Needs you** (approval, question, failure), **In progress**,
and **Ready to review**, using the same runtime and
unread states as Chats. The status filter shows each group's count; you can also filter
by project or search titles and previews. Settled chats remain available in the Chats list.
Large boards prepare updates and search results
in the background, keeping the previous tiles available while results load.

Use the single check on a review tile to mark just that chat as read. If no
chats match, **Clear filters** resets the search, project and status together.

Tiles show the bot, project, status and age above a full-width title;
project folder icons use the same colors as the session list. Each tile shows
a readable preview of the most recent saved reply (read from the latest eight
messages without activating the session). Click anywhere on a tile to open its chat.
Working tiles show the current tool and keep a steady order while they run.
On wide boards the filters share one row. In narrow windows the status filters
scroll beneath search and project selection. Reply fields and tile outlines highlight keyboard focus and follow the
selected skin. Cards appear and change status without fading. The header uses consistently
sized compact controls, a layout menu, bot avatars in the picker and its choices,
and New chat at the trailing edge. From a tile you can:

- **Answer requests**: approvals and single-choice questions show their buttons
  (for example *Allow once* / *Deny*) and send through the same path as the notch.
  Multi-question requests ask you to open the chat.
- **Reply** to an idle session without switching chats. Replies to a working session
  are disabled until its turn finishes.
- **Stop** a working turn that Herm's gateway owns. Runs started in another process,
  such as `hermes chat` in a terminal, show progress but cannot be stopped from Herm.
- **New chat** opens the regular composer in a focused modal above the tiles, using the
  selected bot. **Open workspace** moves it into the full conversation workspace.
- **Open** the full conversation by clicking the title. It opens in a sheet with the
  regular composer, attachments, and steering; **Open workspace** opens its full tools.

Activity refreshes with the workspace's ten-second poll; disconnected or failed reads
keep the tiles with a not-current notice.

### Chat composer

Chat keeps unsent text, attachments, context, and reply quotes with each session
while Herm is open. Switch sessions, pages, or bots and return to continue your
draft. Drafts are separate for each bot/profile and are cleared when Herm quits.
Drafts are saved during navigation; typing continues to update only the composer.
Short drafts keep the composer compact; it grows with wrapped and explicit lines and shrinks as text is removed.
In narrow chat panes, the composer toolbar wraps so the model, quota, context,
and send controls remain visible. Hover or click the context ring to see its percentage and usage details.
The quota and context indicators sit together in the composer toolbar.
Toolbar buttons have extra space from the sides and bottom of the input card, and
Refresh uses the same button style as Attach.
Typing a leading `/` immediately opens the command menu while Hermes loads its commands.

When a remote gateway refuses a send because the chat attachment is stale, Herm
reopens the saved conversation and retries once if it verifies the same live
session. If delivery is unclear, Herm checks the saved transcript automatically.
Herm verifies gateway-owned command approvals over SSH before sending your
decision to the profile that requested it.

Background processes listed for the current chat can be stopped after confirmation,
even when the general activity capability probe is unavailable. Process output
continues refreshing after the turn finishes; Stop targets only that session's process.
The composer disclosure shows the running count and the latest running process output;
expand it to inspect process states and stop a running process.

The **Effort** control uses Hermes' model catalog to offer inputs for the selected
provider and model. Unsupported or unverified availability is shown in place;
open an unverified control to refresh. Session changes are confirmed by a Hermes
readback. New chats remember your last model and thinking choices for each
profile, including after a restart. They apply as session settings, separate from
Hermes’ global default. Offered inputs are not a promise of the final provider wire level:
Hermes or the provider may adjust them. When Hermes reports a different route
entry mapping, the control shows both values (for example, Ultra → Max).
Fast sends a quick sweep through the filled Effort bar. The composer’s lightning
icon uses the active skin’s accent with a faint pulse. The Fast label and icon
stay visible with Reduce Motion.

The composer’s **@** picker shows each bot’s actual name, with its description when available. Hover or click the context gauge to see usage, the estimated category breakdown, and the runtime’s compaction threshold with remaining tokens in a popover, without a separate hover tooltip. Older runtimes show when the threshold is unavailable.

- **Autocorrect in chat** is on by default. Change it in **Settings → Chat → Typing**. Native macOS spelling correction and continuous spell checking follow the languages available on your Mac; the setting applies immediately without replacing your draft or selection. It works without Apple Intelligence.
- **Suggested follow-ups** use Apple Intelligence on your Mac. Herm predicts a short next message in your style from the recent conversation. You might see “go ahead” after a specific offer or “try again” after a timeout. Herm skips repeated suggestions in the same chat and leaves the composer empty when the next step is unclear. Reopened chats can suggest a draft from saved history while the live session connects. With the composer focused, press **Tab** to insert the suggestion as an editable draft. Turn it off under **Settings → Chat → Typing**.
- **Live dictation** inserts recognized words and corrections into the draft without sending. Retry or dismiss recognition warnings while keeping the words already captured.
- **Removable context tray** keeps attached PRs, browser pages, files, and conversation excerpts beside the draft. Inspect or remove a chip before sending. **Send to chat → Bot chat** and **Attach to chat → Bot chat** let you search bots across connected gateways and stage a chip in the selected bot’s chat without sending or replacing its draft.
- **Steering during a turn**: guidance you type while Herm is working can join the running turn at the next tool boundary. If Hermes can no longer accept a correction for that turn, the message stays in the queue for the next turn.
- **Queued messages**: when the current conversation has queued messages, every subsequent send joins the end of that queue, including plain text during a running turn. New submissions also wait behind a redirect still awaiting Hermes' reply. During a turn, text and attachments queue together. Submitting clears the composer immediately while preserving images, PDFs, context, and reply quotes with the message.
- **Attachments**: files, pasted images, prompt snippets, several images or PDFs at once (up to 25 MB per PDF). PDFs are sent as original files for the agent to read, without requiring `pdftoppm`; sent images show previews and documents show file-type labels. Gateway chats include uploaded images in the agent’s turn, and keep the draft if Hermes cannot confirm the attachment. Drop Markdown, text, source, and other files into the composer as removable attachments (up to 8 MB each); uploads require Hermes protected file attachment support. **Files** and **Images** open a native attachment picker; **Folder** opens a directory picker and inserts its path into the draft.
- **Video replies** play inline with native playback, seeking, volume, and fullscreen controls. Playback starts when you press Play and stops when the attachment leaves the view. Open and Download remain available; formats or codecs macOS cannot play show an unavailable message.
- **Model picker** grouped by provider, with search. A conversation's reported model can appear before the model catalog finishes loading; provider routing still comes from the catalog. **Edit available models… → Unselect All** hides every model except the active one; selections are saved locally.
- An open chat can switch models before its live session appears in stored history, once Hermes confirms the session and its current revision.
- A large-context model switch asks for confirmation because the next reply may incur a one-time uncached input charge.
- The composer shows the reported thinking level while the transcript and model catalog load. Thinking choices become available when the catalog loads.
- Provider labels in chats, model pickers, settings, and Usage include the provider icon. Completed replies show the reported provider and model below the response when Hermes supplies a turn receipt.
- Changing a model in an open chat applies to that session. Confirmed model switches appear inline in chat with the model, provider, and time. Notices come from Hermes session history and return when you reopen the chat.
- **Mixture of Agents**: Settings → Models & tools edits Hermes' MoA presets (reference models, aggregator, enabled). Enabled presets appear in model pickers as `MoA · <preset>`; while a MoA turn runs, advisor output, fan-out progress and the aggregating phase stream into the thinking block. Settings → Models & tools also sets the default thinking level for new sessions.
- **Context guardrails**: the composer shows context progress without a session token total. Its percentage measures the full context window; Hermes can compact earlier based on its configured token limit or other runtime triggers. During compaction, the composer shows **Compacting**, including during streaming turns, and refreshes usage afterward. Context usage is labelled normal, warning (80%), or critical (90%), with actions to branch, compress, or hand off.
- **Capture and reusable context**: attachments include window capture, saved prompts, and selected conversation
  excerpts. Large pastes become text-file context; Command-Shift-V keeps text editable.
  Command-V and the Paste menu accept copied files as compact file chips, even when
  the clipboard also includes a file icon preview.
  Optional app text is configured in **Settings → Privacy & safety → Window capture**.

### Voice mode: continuous spoken conversation

Voice mode is more than a microphone button for dictating a prompt. Speak with your agent, hear its replies, and continue the conversation without typing each turn.
The voice stage keeps worktree details out of the conversation view.

![Herm full voice mode speaking a reply, with helper orbs and live captions](docs/media/voice-speaking.webp)

- **Earlier spoken replies:** complete prose sentences begin synthesis while Hermes is still generating. The final response drains only the remaining text; cutting in or changing sessions discards queued speech. Structured output waits for completion so partial markup is not read aloud.
- **Conversation-focused requests:** voice uses a compact spoken-response instruction instead of the visual UI catalog, asks for concise replies, and encourages available background delegation for substantial work. Hermes still owns tools, persona, memory, and approvals; delegation depends on its configured capabilities.
- **Background completion announcements:** active-session task and subagent completions are spoken once, after the current reply or in a quiet microphone gap. They do not replace approval questions or speech already in progress.
- **Quick voice settings:** Open **Voice** from the rail’s gear menu to switch conversation voices, choose and preview a local voice, or adjust speaking speed. Install Kokoro or download Smart turn detection from the same menu. Natural suggests Kokoro for conversational English on supported Macs. Recognizer, language, wake word, acknowledgments, announcements, and activity cards are available there too.
- **Liquid Glass voice notch:** The open voice stage is translucent below the black camera housing, with one grouped set of call controls. It uses native Liquid Glass on macOS 26 and honors Reduce Transparency.
- **Voice settings layout:** Preference rows have extra space around their dividers to keep longer descriptions readable.
- **Shared voice settings**. Settings → Voice shows the engines and transcription options available on the selected gateway. Live voice settings, including greetings and provider instructions, apply to Hermes Desktop. Herm continues to use speech recognition, the agent’s reply and speech synthesis in sequence.
- **Voice model controls:** Settings → Voice exposes Hermes’ voice conversation provider, model, and reasoning effort. These affect subsequent spoken turns without replacing the main chat model. A faster configured model or lower reasoning effort can reduce model latency; provider audio latency still applies.
- **Smart turn detection:** Herm downloads the local model automatically at launch. Settings → Voice shows progress, and Cancel or Remove keeps it off until you choose Download.
- **Continuous conversation** with local speech recognition, voice activity detection, and Hermes-configured speech synthesis. Local recognition starts without waiting for backend recorder checks; Hermes' session recorder is used when local transcription is unavailable. Recognized requests submit after speech stops, including in a noisy room. Herm waits about two seconds after you stop speaking before committing a conversation turn and waits longer when your words trail off. This does not shorten Hermes model or synthesis latency.
- Voice belongs only to the session where you activate it. In Talk, switching conversations or leaving Voice mode stops capture and playback, including delayed audio that finishes synthesizing afterward. The always-on wake listener skips smart-turn analysis until a call is listening for a request. Spoken requests and reply voices stay with that conversation's Bot profile. Playback returns to listening when its audio finishes; failed requests or playback pause Voice mode and show the error in chat. Microphone startup failures appear on the voice stage with a Retry microphone action. Capture reconnects after sleep or an audio-device change while voice is still enabled. Muting the microphone releases capture, including during replies.
- **On-device speech input:** Settings → Voice shows the recognizer and language last used by the notch. Apple’s newer model installs automatically when supported. Its status appears in Voice Settings and the sidebar’s quick Voice menu. Change the speech language or select Classic Apple Speech if you want to compare. Hermes Agent’s speech-to-text provider settings do not change this notch path. Herm holds through short pauses, waits for the final transcript, and asks you to repeat an unfinished request rather than sending its live guess.
- **Voice acknowledgment:** On by default. Herm gives a spoken acknowledgment in the same voice as the answer. Apple Intelligence writes a phrase or a full sentence that fits the request on this Mac. If the answer is ready before the receipt starts, Herm goes straight to the answer. Muting replies also silences acknowledgments. Saying only the wake phrase gets “I’m listening,” even when the notch is already listening. Tool and skill activity stays on screen.
- **Speech-ready replies:** Herm speaks the prose without reading Markdown markers, fenced code, or visual directives. The chat keeps the formatted reply.
- **Spoken interruption and steering:** Speak over a reply to quiet it without canceling the task. Ask to read a preview option or give a correction while the agent works. Say “stop talking” to quiet the reply, “cancel the task” to stop the work, or “end the call” to close voice. The orb still lets you send, cancel, or resume directly.
- **A native voice stage** with an audio-reactive orb (Bots wearing a Herm face appear live at its core only when Hermes reports the `hermes-bots` plugin enabled; uploaded or generated avatars keep the plain orb), listening/thinking/speaking states, centered spoken-reply captions, subagent indicators, and labeled microphone, reply, interrupt, and end controls. The conversation stays centered without floating activity cards covering captions or controls. Immersive mode gives the conversation the workspace.
- **Spoken approvals and clarifications** when on-device recognition is available. You can say “yes” or “I allow it” for **Allow once**, even while Herm is reading the request. For clarification, say an option name or “option two.” You can also join several options with “and” when the question allows it. Say “option two” or “choose” followed by the name to answer before the readout finishes. If sending fails, the notch keeps listening and lets you retry. The notch shows the request in its caption instead of a card. Spoken answers go to the current call’s pending request, and the interactive card stays in chat. A separate chat request queues behind the pending task without changing the decision. Local time and arithmetic questions can still be answered. If the decision isn’t clear, the notch briefly shows what it heard and keeps listening without repeating the readout. Questions such as “can you run it?” do not authorize execution. If an action was denied, ask Herm to try again to start a fresh attempt with its normal approval requirements. Permanent **Always allow** approvals still require the on-screen control.
- Talking over a local spoken reply stops playback and keeps the recognized words for your next request. Reply-echo filtering uses the currently spoken caption. No extra speech package or provider key is required.
- **Follow-up and wake behavior**: with on-device recognition, a 30-second quiet follow-up window can pause into wake-phrase listening. Say “Hey” followed by the displayed bot name or your custom wake name to resume.
- **Talk from any app**: press **⌥⇧ Space** (change it in Settings → Keyboard shortcuts) to start or end voice without opening Herm; the shortcut and notch mic open the notch assistant. General requests reuse your default bot’s existing main chat across calls while your workspace window or floating panel stays on its current view. If the main chat is unavailable, Herm asks you to open it and try again. Full voice mode also shows a live view of the agent's work beside the orb (the files it searched and the lines it read or changed, web results, the browser page, terminal output), rewritten on device by Apple Intelligence when available; say "open the browser" or "show the terminal" to see that tab there. Wherever Herm's panel is docked, voice appears at the top: a compact dark Liquid Glass widget grows out of the camera notch (or drops below the menu bar on a Mac without one) with your bot's face (its mood follows the conversation, and helper bots appear beside the status while they work), what's happening, and your words or the reply. Local image deliveries can appear in chat and voice even when the filename has no extension. A small waveform under the status responds to your voice, sweeps while Herm thinks, and ripples during replies. Captions are centered below the waveform. The three matching controls mute, minimize, or end the call. The notch shows when the conversation is being compacted instead of saying “Thinking.” Approvals and open-ended questions use the caption. When a clarification has choices, the notch shows a read-only numbered preview so you can say the option name or number. When the answer has a visual (a chart, table or preview), it appears in its own floating glass panel below the top notch or beside a side notch, without repeating the spoken text or expanding the caption. The hands-free preview shows the read-only parts of a reply, including charts, comparisons, diagrams, timelines, and findings. Forms, checklists, commands, and live widgets are omitted from the voice preview. Both stretch and settle like liquid as they change size. It keeps the same dark look whatever skin Herm wears, floats over your desktop so the browser and terminal stay in their real windows, and provides mic and End voice controls. Minimize voice keeps the call running while you hover to open the quick notch. Click the mic in the quick preview to show the call again.
- **Faster, more accurate voice**: on macOS 26 Herm transcribes with Apple's newer on-device speech model (downloaded once; the classic recognizer is the fallback), primes it with your agent and helper names, uses alternate spellings only for wake matching, and waits for its final transcript before sending. Herm keeps the speech model’s corrections, including words it withdraws, and separates consecutive segments. Quiet or empty turns stay listening, and brief recognition failures are retried instead of immediately pausing. Speech recognition stays on the Mac; see [Voice on Apple's native speech stack](docs/voice-native.md). Spoken replies start on the first finished sentence, even when a visual follows. Use **Settings → Voice → Conversation voice** to select Hermes Agent, Apple Speech, Natural, or Kokoro. With a local voice, replies, timer announcements, and confirmations share your choice. See [voice setup and previews](docs/voice-native.md#choose-a-voice). With Apple Intelligence, **Understand commands with Apple Intelligence** recognizes short phrasings like “get rid of that” or “pull up the browser” on this Mac; anything else goes to the agent as you said it.
- **Optional wake word**: turn on **Listen for “Hey …”** in Settings → Voice → Wake word to start voice with “Hey” followed by your default bot’s name while Herm is idle; the voice stage opens in the notch and uses the same conversation as the notch mic. Start the utterance with the wake phrase. You can say the request in the same breath. The initial listening window closes after 30 seconds of quiet. Say “Stop listening” to end the call locally. **Wake name** overrides the bot’s name. With the default setting, “Hey Herm” also works. It's off by default. The Settings toggle and notch ear can ask macOS for speech and microphone permissions the first time you turn it on. Listening uses on-device recognition only. Herm listens for quieter wake phrases and checks alternate spellings for the full address. The collapsed side and top notches show a pulsing mic while listening and a steady mic while waiting to listen. A slash signals a microphone or speech recognition error. The side mic has extra space below it, and Reduce Motion keeps the indicator still. macOS shows its own microphone indicator while it’s on.
- **Hands-free previews:** Ask for a map of a named place and Herm looks it up in Apple Maps and shows the result in the voice preview, without opening Browser. Tables, diagrams, images, and videos from replies can appear in the same preview, along with read-only summaries of open approvals and recent activity. Videos don't autoplay. A preview stays visible when the reply finishes with the same visual. Say “show my calendar tomorrow” for a spoken summary and a paged agenda from your connected calendars. Use “next results,” “read row seven,” “read the second option,” or “zoom in” on supported previews. These commands work the same for built-in and AI-generated previews and don’t send a new chat message. Say “close the map,” “close the chart,” “close the table,” or “close the calendar” to dismiss it.
- **Hands-free commands from the notch**. The mic, voice shortcut, Command Palette’s Start Voice action, and opt-in wake word start listening on this Mac. General requests resume the default bot’s main chat in the notch when needed. Local answers use your selected local voice. Say “open Chrome outside Herm” or “open my default browser” to launch the separate Mac app without changing where the agent opens pages. “Open Browser” still selects Herm’s Browser tab. If Hermes is working or waiting for an answer, Herm keeps private commands local and asks you to repeat the command after the reply or prompt.
  - **Timers**. Say “set a coffee timer for five minutes,” “list my timers,” “how long left on coffee,” or “add two minutes to the coffee timer.” Canceling and extending ask for confirmation. Timer creation needs a connected local Hermes profile. Ask Herm to cancel a voice timer, or manage the job in Automations. Alerts use macOS notifications.
  - **Calendar and Reminders**. Grant access on Herm’s Calendar page, then ask “what’s next on my calendar,” “when am I free tomorrow afternoon,” or “block thirty minutes tomorrow morning for planning.” Say “add oat milk to my Groceries list due tomorrow” to create an Apple reminder. Herm reads back the destination before saving.
  - **Mac actions and work**. Try “open Downloads,” “what time is it in Manila,” “convert five miles to kilometers,” “what needs my approval,” “what finished today,” or “what changed since lunch.” Activity answers check recent history and say when that history could only be checked in part. “What finished today” reports completed replies. Say “add review the notes to my task board” to capture a Kanban task after confirming the board.
  - **Shortcuts, Mail, and Messages**. Bind installed shortcuts and optionally connect Contacts in Settings → Voice. Say “run shortcut” plus an alias, or “draft a message to Alex saying I’m on my way.” For email, add “subject” before “saying.” To send a draft, say “prepare to send,” listen to the full recipient, subject, and message readback, then say “send it.” If the readback is interrupted or muted, start the send request again with voice replies on. See the [sending shortcut setup](docs/voice-native.md#configure-mail-and-messages-shortcuts).
- **Assistant behaviors**:
  - **Reminders.** “Remind me in 10 minutes” becomes a one-shot Hermes job. It counts down in the collapsed top notch, and macOS delivers the scheduled alert even while Herm is closed.
  - **Briefing.** “Good morning” gets a briefing built only from your calendar, reminders, scheduled jobs, open approvals and running tasks. Only standalone briefing requests add that context. A source Herm can't read is named as not connected.
  - **Screen context.** With **Let voice see the front app** on, “Summarize this page” shares the front window’s title and text. Text capture skips known password managers and secure fields. Ask explicitly to attach a screenshot. The screenshot is shared only with that request. A “Seeing …” chip shows what was shared.
  - **Announce aloud.** With the wake word and **Announce aloud** on, Herm says when a bot needs you or finishes while no call is open, following Herm's Quiet mode.

  Screen context and Announce aloud are off by default. See [Assistant layer](docs/voice-native.md#assistant-layer).
- **Separate microphone and spoken-reply controls**, so you can mute input or turn off spoken replies.
- **Playback-aligned captions** show the same short segment sent to speech synthesis when its audio starts. Captions stay centered and wait during synthesis, rather than advancing on a reading-speed timer.
- **Live dictation** updates the composer as words are recognized, including corrections, without sending the draft. Recognition warnings offer Retry and Dismiss, clear on a new capture or session change, and keep any successfully recognized words.
- **Clearly labeled fallback** to macOS speech when Hermes voice support or dependencies are unavailable. The fallback is not a promise of the same continuous experience.

Opening or leaving other pages does not initialize microphone capture. Permission requests stop progressing when voice startup is cancelled. Voice mode requires microphone access; on-device recognition also requires macOS speech-recognition permission. Transcription and speech output depend on the installed Hermes runtime and its configured voice services. “Real-time” here describes the interactive spoken experience, not a claim of a provider-independent, full-duplex speech-to-speech transport.

Hermes Agent Desktop [also documents voice mode](https://hermes-agent.nousresearch.com/docs/user-guide/desktop). Herm's emphasis is its native voice stage and its integration with the rest of the agent workspace, not an exclusive claim to voice support.

### Pull requests

Pull request descriptions display task lists, separators, embedded HTTP(S) Markdown images and GitHub-style image tags, and common inline HTML (such as Dependabot release notes) as formatted text. Links on GitHub pages open in your default browser.

Selected pull request and issue cards use a themed fill and outline. Wide pull request summaries separate the description/activity column from the details sidebar with a themed vertical hairline.

![The Herm pull requests page](docs/media/page-pull-requests.webp)

- The pull request detail uses a ChatGPT-inspired open reading layout: Summary, Changes with line totals, and Reviews tabs; description and activity in the main column; and changes, reviewers, checks, readiness, and metadata on the right. Narrow panes stack the columns, and the comment box follows all summary sections. The header separates the tabs from a labeled pull request actions row, which wraps in narrow panes. Compact tabs omit line totals, which remain in the summary. Expand Changes for file categories and partial-coverage notices. The Merge dropdown opens protected landing controls from the toolbar.
- Metadata editors show clear empty and search states, aligned label and assignee selections, and a labeled development lookup. Review changes becomes available after editing.
- The Reviewers section includes both pending requests and submitted review authors, including bots, with incomplete history marked.
- Activity comments render supported GitHub HTML and hide embedded HTML metadata while preserving fenced code.
- Pull request states, checks, lifecycle activity, and Kanban lanes share compact status icons. The checks pill in the pull request list shows a static open ring for pending checks and a checkmark only when all checks pass.
- Kanban cards show the exact priority beside ascending bars. Higher priorities fill more bars, and the highest tier uses the warning tint.
- Task inspector actions share the compact button size as the workspace scales.
- Select a task attachment to preview Markdown and text, or other local files in the native preview.
- On the standalone Pull Requests page, a floating bottom-right **Chat** panel uses the session chat’s composer, message bubbles, activity, and reply actions. Minimized and expanded chat float over the page without reserving a bottom strip. PR content remains visible around the panel in Summary, Changes, and Reviews. Each PR links to its own Hermes session under the default bot profile; reopening the PR, including after restarting Herm, resumes that conversation. PR context accompanies messages, and the selected workspace conversation and attachments stay separate. Minimize the panel or open its linked conversation in the workspace.
- Session **PRs** and **Issues** tabs appear when the session's local working directory belongs to a Git repository or worktree. They use the existing session chat instead of a floating panel. **Attach to chat** adds the PR as a removable context chip without sending, switching sessions, or replacing your draft. Reattaching refreshes the chip. On the standalone Pull Requests page and the repository overview, the **Attach to chat** icon offers a new chat or a recent one.
- Session PR and issue lists clear the previous repository's rows and selection when switching repositories. If a refresh fails for the same repository, retained rows are labeled as last loaded and can be refreshed again.
- Attached context appears once in the composer’s removable chip tray. PRs, browser pages, files, and other context no longer also insert a copy into your message text. Existing inline context moves to the tray without losing its contents.
- Minimized PR chat collapses to a small **Chat · #PR** button, hiding both the conversation and composer. Click it to reopen and focus the composer; drafts and attachments are kept.
- Pull request rows separate repository, title, branch, and status, with a visible selection marker. Lifecycle and readiness colors adapt to the active theme. Summary status controls include state icons, and description text keeps a readable line width.

- PR summaries use a violet branch-route icon and baseline-aligned reviewer and conflict-warning icons. The reviewer picker provides a searchable, aligned checkbox list and reports when no reviewers match. Reviewer and metadata pickers center their initial loading indicators.
- Open pull requests for the session's repository, with check status, review state, blockers, and deep links. The **Merged** filter includes the repository's merged PRs from the last 14 days, including PRs by other contributors; unavailable merged history is reported without hiding open PRs.
- If a repository's open pull request list only partly loads, the session and attached-repository fallback keep the retrieved rows and show a warning. A complete refresh clears the warning.
- The session header shows Pull Requests only when the session is connected to a project or repository.
- Pull request filters adapt to narrow panes with a compact selection menu; session search stays in the full-width first row, matching the Issues layout.
- The standalone Pull requests list puts search first, with labeled repository and state menus below it. Refresh shows its progress in the same button.
- Pull request and issue headers provide one GitHub open button; the actions menu keeps editing and Copy link.
- Summary, Changes, and Reviews tabs keep their full clickable area when the detail header shares the window title row.
- Reviews groups thread filters and feedback in clear sections, with an editor prompt, Markdown preview, and character limit.
- Newly opened diff files start at the left edge, with source visible beside the line-number gutter.
- The Changes tab centers its loading indicator and message beneath the fixed pull request header.
- The attachment Diff tab shows working-tree diffs directly under the file header, without a “Working tree changes” heading.
- GitHub Details matches the shared content-section title style used by Description, Checks, and Activity.
- Diff toolbars use a grouped layout switch and compact icon actions, with a visible wrap state and loading spinner for additional context.
- Long lines wrap by default in pull request reviews and the repository code editor, matching shared diff views. Wrap controls remain available, and saved preferences are respected.
- Every expanded page (Timeline, file diffs, local and observed reviews, pull request code review) shares one header that stays clear of the window controls, with Close and Esc to return. The pull request inspector’s Changes tab has an Expand button for full-window review.
- Expanded reviews show explicit Unified/Split choices, keep corresponding lines aligned and scroll both split panes from either side, and use the full width for added or deleted files.
- Review-option menus align labels to the left and show checked or unchecked boxes on the right.
- The Code toolbar uses an ellipsis menu for review actions, including watching a pull request and generating a review guide.
- The Pull requests page loads its list first, then fetches branch, check, and review details as rows come into view.
- Create draft pull requests and edit a pull request's title or body, with a confirmation step.
- Shared metadata uses wrapping pills for assigned labels, assignees, milestones, and Development links. Labels, Milestone, assignees, and Development editors prepare changes locally and confirm before saving.
- Readiness keeps state, check, review, and merge facts in the summary side column. The Merge toolbar dropdown opens requirements and landing controls; narrow panes stack the sections. Freshness stays in the header and conflict-recovery actions wrap below the facts. It keeps checks, reviews, drafts, and conflicts separate. PR status and metadata pills use regular-weight text consistently. Network actions show compact pending feedback, prevent duplicate submissions, and apply confirmed lifecycle changes immediately. Merge actions refresh stale already-merged pull requests without submitting another merge. Successful merges update shared PR state from GitHub’s confirmed response and offer confirmed remote branch cleanup without changing local branches. **Analyze conflict files** appears only for open PRs with confirmed conflicts and known revisions, and uses an isolated temporary repository; **Prepare resolution in Hermes** fills chat context without submitting it.
- Activity and discussion entries show the author’s GitHub avatar when available.
- Pull request Activity shows a clickable short commit hash. Select it to review that commit’s changed files and diffs in Herm.
- Commit identifiers use a shared code style. Check status appears only for verified current checks on the exact repository and revision; incomplete or unavailable results are never presented as a pass.
- Discussion, review bodies, inline threads, replies, thread resolution, approval, and request-changes use the common Markdown renderer. Changed lines have line numbers and a context-menu comment action.
- GitHub recovery links in readiness and landing use compact themed buttons with an external-link icon.
- GitHub detail metadata uses compact label/value rows, with wrapping pills and section-specific recovery actions. Merge method and landing actions share a wrapping control row.
- Landing controls show merge blockers inline, including missing reviews, failing/pending checks, conflicts, permissions, and branch updates. They use repository-supported methods, current permissions, confirmation, and expected-head protection. Auto-merge and queue requests display waiting/queued states separately from merged.
- **Not supported:** force-pushing, dispatching workflows, or a native conflict editor.

PR Summary sections share a padded leading edge for headings and content, with stronger section titles.

Open pull requests offer Edit beside Reviewers to select people with repository write access.
Changes require confirmation, preserve team requests, and refresh from GitHub.

Merge stays disabled for draft pull requests and unmet GitHub merge requirements.
Hover over the main button for the blocker; the dropdown retains View merge
requirements for refresh, queue, and auto-merge actions.

### GitHub issues

The **GitHub** destination opens a navigation panel with **Pull requests**
and **Issues**, with the selected page beside it. GitHub reopens the last section
used during the current app session. Narrow windows use a section picker instead
of the extra panel. Settings can hide either section; hiding both hides GitHub.

![The Herm GitHub issues page](docs/media/page-issues.webp)

- PR and Issues headers share compact action spacing and keep window dragging clear of controls. The Issues repository filter uses the themed menu.
- Header icon actions share a 28pt footprint; section refresh/edit actions use 24pt with no extra button-style padding.
- PRs and Issues use compact New, refresh, recovery, landing, and inline discussion actions.
- Switching Open, Closed, or History shows an in-place loading spinner; Issues shows loading rows while a new scope loads, retaining prior results if it fails.
- PRs and Issues share a compact view-options menu with checked sort choices and separate save/restore actions.
- The **Issues** page includes your authored and assigned issues, plus open issues in your GitHub repositories and local projects, including reports from others. Forks and their original repositories are excluded; incomplete results are reported. Repository scopes, open/closed/history views, metadata filters, sorting, and saved presentation preferences are also available.
- Create or edit issues, manage assignment and metadata, comment, close as completed/not planned, and reopen with confirmation. Descriptions, comments, and editor previews use the same native Markdown pipeline as chat.
- Development links navigate between Issues and Pull requests. Descriptions and selected discussion entries can be attached to Hermes chats.
- Lists and selected details load when the page opens and refresh only from the refresh button, so reading code or a description is never interrupted. Last successful content and per-item comment drafts are retained.

Issues uses the same themed overview and selection markers as Pull requests.
Open issues use blue, closed issues violet, and assignments teal. List status icons
are unfilled, with neutral state text; the detail header keeps one tinted state badge. Description
comes before Details, with readable line lengths and a collapsible section.
Conversation events share one divided group, and the comment editor includes
Write/Preview tabs, an empty-preview message, a visible prompt, and a separate
submit row. Repository filters wrap below issue tabs in narrow lists.

See [GitHub workspace behavior and validation](docs/github-workspace.md) and the [pull request page audit](docs/pull-request-page-audit.md).

### GitHub repositories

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

Repository browsing uses a compact filter toolbar and one detail tab bar. Overview uses an unboxed identity, compact statistics, and divider-separated repository details, release, commits, and events. Activity uses an avatar-led, divider-separated feed aligned to the overview’s reading width. Shared theme typography, language pills, native navigation, copy actions, and Activity filters remain consistent across widths.

GitHub Issues, Pull requests, and Repositories share `GitHubAccessRecoveryView`: a
compact permission panel with a selectable CLI command, Copy command, and pending
Retry feedback. Typed sign-in and permission errors show this panel when no cached
records exist; ordinary outages and rate limits retain their existing error UI.

### Execution timeline

**Show slowest step** jumps directly to the longest comparable finished tool or model step, even when search or a lane filter would hide it.

The session inspector’s **Timeline** tab replaces the former Activity Overview/History
with a live execution waterfall. **All activity** starts with recent requests.
Opening a large Timeline prepares its first set of rows in the background.
Use **Load earlier activity** in its header to page through older turns without
loading them into the chat. It collapses idle gaps and leaves overlaps intact.
If a page couldn’t be loaded, the header offers a retry. The menu
narrows the view to one request or follows the current turn. A metrics strip shows duration, model calls, tool calls,
delegates, reported tokens, and errors. Duration stops when work is no longer running,
including queued delegates or Bots waiting for input. Unfinished tools use a recorded
stop boundary or keep their duration unavailable. Steps use the chat’s activity icons
and a color per tool type. The slowest step is badged. One expandable execution
tree places worker names, outcomes, steps and their timing next to each other.
The tree starts expanded. Fold a branch or use **Everyone** to narrow the view to one worker. The time ruler uses readable durations such as
`2 mins 43 secs`, with spacing for the full labels. Search (⌘F) preserves the step
hierarchy; Fit and Live help navigate longer runs. Live is on by default and keeps
the last row of the waterfall and the playhead in view; scrolling the timeline turns it off.
Offscreen steps show a directional timing button; selecting a step pauses Live and
reveals its bar. Fit returns to the start and shows the full time range.
The Timeline moves existing bars as you scroll and updates the directional controls as steps cross the viewport edges.
Expand opens the full Timeline over the workspace (Close or Esc returns).
Finished requests can be replayed at 0.5–4× with a playhead. Hover a step to preview
its timing, input, result, and diff in a popover without a separate tooltip. Clicking doesn’t open a detail
pane or resize the waterfall. Restored
history takes timing from Hermes message timestamps; restored tool steps are placed at
the time Hermes recorded their result and labelled Finished, since Hermes keeps no start time; local receipt is labelled
observed, and missing timing stays unavailable. Model calls are derived from gaps
between tool batches and labelled as such; the final reply’s model call and cost
are not reported. Delegated subagents appear as their own rows, named by their task when Hermes
gives no name, live bars, nested tool calls, and a link to their conversation. The **Run flow** map above the tree shows requests, workers and actions on separate
labeled routes. Drag to move through the run, **Fit time** to see it all, or **Zoom in**
to inspect individual steps. Failures have visible markers, and **Next error** selects
the next recorded failure in scope.
Bot and subagent attribution uses the same recorded identities as chat. Transcript-only Bot appearances
have no timing bar.

Saved Activity and Trace tabs reopen as Timeline. Long timelines prepare nearby labels and bars instead of every loaded step. Step search runs off the UI thread, live activity reuses completed history, and hidden timelines stop their update work.

Timeline uses a single horizontal gutter and compact 36pt bot faces, and shows bot context only after selection. Bot steps show the Bot's avatar and current name; other subagents keep the group icon. Summary metrics and execution controls wrap at narrow widths. Search and Next error reveal a matching step without losing its execution context.

### Developer tools

- **Task plan above the composer**: a compact progress ring and count expand into readable steps, with an emphasized current step and completion marks. The current step spins while the turn is working, including after reopening the task details. Progress, step changes, and disclosure animate briefly; Reduce Motion and motion-free themes keep them still.
- **Explorer**: a repository browser with blame information. Project chats use their assigned folder immediately, even before the project list refreshes.
- **Source Control** stays available in the inspector and its + menu while Git state loads or refreshes.
- **Source Control / Changes**: compact Staged Changes and Changes lists with icon-led section titles and a 12pt left inset for section contents (including Graph), hover-revealed per-file stage/unstage toggles, group stage/unstage actions, VS Code–style right-click menus (Open Changes, Open File, Stage/Unstage, Discard Changes with confirmation — untracked files go to the Trash, staged content is kept — Add to .gitignore, Copy Path, Reveal in Finder; group headers offer Stage/Unstage/Discard All), read-only diffs, and a commit message field (⌘Return commits staged changes only). A collapsible **Stash** section saves staged and working-tree changes with an optional message and untracked files, previews saved diffs, and offers Apply, Pop, and confirmed Delete. Apply and Pop restore staged state; failed restoration keeps the stash. Stashes are shared across repository worktrees. A collapsible **Graph** section draws the latest 50 commits of the branch and its upstream as colored lanes with branch, remote, and tag pills; expanding a commit shows its full message, author email, parents, and changed files with line counts, plus Copy hash and Open on GitHub. Expanded cards group author and date metadata, pair a short hash with Copy hash (which copies the full hash), and separate the file summary; empty commits show “No files changed.” Graph header actions fetch all remotes, pull (fast-forward only), and push to the upstream; Git credential prompts fail fast instead of hanging. Local review also checks added lines for conflict markers, likely credentials, and debug statements; credential values are never shown.
- **iOS Simulator / Android Emulator**: live device tabs Hermes can launch and you can drive. See [iOS Simulator and Android Emulator](#ios-simulator-and-android-emulator).
- **Terminal**: a native terminal in the session's project folder, with history, Tab completion, and optional repository checks. When an agent asks Herm to reveal its existing SSH terminal, the originating chat reports that Herm cannot attach to that process. Enter passwords only at a trusted terminal prompt.
- **Repository review**: **Run local review** checks the repository's working changes and reports what it covered. Optional repository watching refreshes change counts and review freshness as files change. It reuses fingerprints for untouched files when it can identify the edit. Unrelated file edits leave an expanded diff in place.
- **⌘K command palette** for app actions and Inbox filters; in a workspace window it opens the same Command Center action palette as the Activity sidebar button, with registry shortcuts in the View and Go menus.
- **⌘N** starts a new chat and **⌘.** stops the current generation; both appear in the command palette and menu bar. Stop targets the selected conversation, including a remote chat in a split tab.
- **⌘,** opens Settings; **⌘[ / ⌘]** navigate backward and forward through visited workspace destinations.

### Native review and workflow tools

![A split diff in Herm review](docs/media/pr-split.webp)

Source control alongside a real Herm conversation:

![Herm source control showing changed files, a stash, and commit graph beside a chat](docs/media/source-control.webp)

- Source Control uses matching outlined **Review comparisons** and **Actions** controls with leading icons and a dropdown chevron for Actions. Section icons and count badges use a consistent neutral tint; file statuses and graph lanes retain their semantic colors.
- Source Control's **Review comparisons** opens staged, working-tree, branch, and
  commit comparisons from local Git, without fetching. Search covers loaded files;
  incomplete coverage and changed sources remain visible.
- Shared native diffs support syntax colors, split/unified layouts, wrapping, Find,
  expanded review, private line-range revision notes, and validated local context expansion.
  Large wrapped diffs preserve selection during panel resizing and keep matching
  rows aligned in split view.
- The repository editor updates line numbers and the status bar from the same
  line index as you edit.
- Revision notes stage context in the source conversation. Use **+** beside a PR
  diff line to compose an inline review in the file, including expanded file views.
  Line comments stay private and can be edited beside the file or in **Reviews**;
  **Submit review** publishes them together with the summary after confirmation.
  The Reviews panel explains unavailable submission actions and links directly to Code.
- Highlight diff lines to open a revision-note popover beside the code. Annotated
  lines stay tinted; click one to edit or delete its note. A note icon with a count
  badge appears in the review toolbar once notes exist; open it to **Send to chat**.
  The tray keeps **Send revision** in its header and explains when an owning
  conversation is required.
- **Generate review guide** requests analysis in a separate Hermes conversation. It
  preserves the original task and draft and does not claim an execution sandbox.
  **Generate review guide** is the single AI-review entry point; the PR toolbar
  keeps **Attach to chat** for general questions inside session tabs. PR **More**
  offers **Generate review guide**; a current guide exposes **Read review guide**
  beside Reviews. The tooltip identifies Hermes Agent's bundled `github` skill.
  The request asks Hermes to load that skill's code-review workflow, report if
  unavailable, and keep findings private without changing files or posting to GitHub.
  Choose a reviewer when Bots is enabled, or use the default bot. The guide opens
  immediately, shows a waiting state, and refreshes saved replies automatically
  while open. Open its conversation to follow tool activity or answer the reviewer.
- Terminals survive inspector and session navigation, support splits, and attach
  selected output to chat. Covered terminals keep processing output and preserve scrollback. Large pastes and bursts of output are processed in order. Closing the app or a Terminal tab ends its shells (Herm
  asks first if a command is running); reopening starts fresh ones. Closing the
  Browser tab unloads its page until you reopen it; the profile's agent browser keeps running.
- Source Control provides Git changes, commits, stash, and review comparisons without a project Actions menu.
- **Previews** finds loopback
  servers in Herm's terminal process trees. Its themed panel lists process names and
  addresses, supports Refresh, and labels stale results. Nothing runs or opens automatically.
- PR watching is opt-in and passive while Herm runs. It never starts agent work.

Review actions group pull-request watching and guide actions in a compact menu. Raw submission diagnostics stay in the guide; startup shows a loading indicator. New review sessions wait briefly for project-directory confirmation, and active first turns wait for saved history.

### File previews and revision notes

- Chat file rows keep the filename and status on the left, with Download, Open, and available Open diff actions on the right. **Open** shows Markdown (such as plans), text, and images in a session tab beside Timeline and Terminal; other files open in their default app. The tab is a plain preview until you turn on **Annotate** (beside **Copy** in a message header, or the highlighter icon at the top right of a file preview, beside full screen): then selected text takes notes that go back to the chat as one revision request. The annotation footer accommodates larger interface scales. Turning it off leaves annotation mode while keeping saved notes; the header controls keep their size as modes change. A file with unsent notes reopens with Annotate on. Messages opened with **Open message in new tab** use the same annotator: Annotate swaps the rich rendering for selectable text, and notes go back to the chat quoting that message. **Open in** opens the file in any app macOS registers for it, or reveals it in Finder.
- Preview **Markdown, text/code, and images** inside Herm. Unsupported file types open in their default app.
- Switch a Markdown plan to **Plan** to see it as a node graph: every step branches out to its right from the plan title as a tree (or switch to a stacked list), each step branches into its nested items, and stated dependencies are drawn as wires between steps (even across phases), with steps marked **Ready** once everything they depend on is done. Status comes only from the file (checkboxes, status emoji, strikethrough). Plain bullet lists and design specs map too, keeping every section. Titles use the document's own words: a bold lead becomes the title and the rest a summary line. The document view has a top-right full-screen button too. Select a step to jump to it in the document, comment on it, or attach it to the chat; ⌘-click several to send them together. Notes render as Markdown (tables, Mermaid diagrams), table rows become nodes, and file paths open in a preview tab. Use the arrow keys to move and fold, ⌘F to find, and the **…** menu to expand or collapse everything or copy an outline. Steps show when Hermes changed them, when the session's task list is working on them, and how many unsent notes quote them. Plans with checkboxes show their progress in the header and mark the **Next up** step; dependencies link to the steps they wait on. Agents rarely tick a plan's checkboxes, so a plan without any counts progress from the session's Hermes task list where tasks name its steps (marked "from task list"); **Track progress** attaches a request asking Hermes to name its tasks after the plan's steps (Herm never edits the plan). **Add to rail** shows any other Markdown plan in the session rail. The map updates as Hermes edits the file and keeps your place when you switch views. Drag the empty canvas to pan, or scroll or pinch to zoom at the pointer. Separate plan documents can load in parallel across panes.
- Drag the empty Plan canvas to pan. The map moves the existing dot pattern along with its cards and wires.
- Select text in a document to add a quoted review note, or add a general note. Notes are saved locally and remain highlighted in the preview.
- Document previews prepare Markdown before native display and lay out note markers only near the visible text.
- Send draft notes as one **revision request to the session the preview came from**, rather than manually copying excerpts into a different conversation.
- Inspect changes against the file contents saved when notes were sent. A removed quote can be marked addressed; that is a matching heuristic, not proof that the requested revision is correct.
- Use **Open diff** on chat file attachments with local Git changes to open a dedicated **Diff** tab in the third panel. It shows current staged and working-tree changes separately, or the added contents of a new file, from the attachment's own worktree. **Open** remains available for the file itself. These are current Git changes, which may include edits beyond the AI response. Source Control keeps its inline file previews. Both use the shared diff viewer, which wraps long lines by default without horizontal scrolling.

### Agentic browser

The session inspector's **Browser** tab is a real Chromium browser that you and Hermes share, so you can watch it work.
The shared Browser console shows page errors and exceptions without queuing ordinary logs on the UI thread.

![The Herm browser tab with the agent cursor on a page](docs/media/workspace-browser.webp)

- **Attach browser context.** Click **Attach Page** in the browser toolbar to add the page title, URL, shared Chromium tab ID, and selected text to the session composer. Review or remove the context chip, then type and send your request in chat. Attaching never sends a message or replaces your draft; reattaching the same page refreshes its context. This is a snapshot, so attach again after navigating.
  If the shared Chromium tab is no longer available to the chat, Herm keeps your draft so you can reattach the tab or remove the attachment before retrying.
- **Hermes browses here.** Opening Browser or sending the first local turn starts the profile's background Chrome (or Brave, Edge or Chromium) and connects Hermes' browser tools to it. Switching chats alone doesn't start a browser. When Hermes uses the browser, the inspector opens on the Browser tab, the page gets an accent frame, a status pill shows its current step, and a "Herm" cursor shows where it moves, clicks and types. Its last observed position stays visible between steps and when reopening the pane; taking over, using the page, or navigating clears it.
- **Embedded pages.** The cursor also follows observed pointer and focus events in supported embedded frames, including cross-origin frames. Page changes made without a pointer or focus event show browser activity without a fabricated cursor position. When a frame cannot be mapped, its cursor events are omitted while browsing continues.
- **Hermes can show inspector tabs.** Hermes' `focus_pane` (files, terminal, review) and the `herm_inspector` tool from the `herm` plugin (`Sources/Herm/Resources/HermesPlugins/herm`) expand the inspector to the requested tab in that chat.
- **Use Herm's browser** (Settings → Browser, on by default) opens pages Hermes shows (`desktop_preview`) in the originating chat’s Browser tab. If Herm can’t reveal the tab there, it reports that in the chat instead of opening another window. With the Herm agent plugin enabled, this setting vetoes recognized terminal launches and desktop control calls targeting external browsers. When off, web previews open in your default browser. Local HTML drafts still open in a separate Browser tab in the chat. Reopening the same file refreshes that tab. Use self-contained HTML because the preview can only read that file.
- **Take over and hand back.** **Take over** pauses Herm so you can handle a login or captcha yourself. **Hand back to Herm** then tells it to continue from that page. While Herm is working, your clicks and typing are ignored so they can't interfere with it. While Herm is in control, an accent glow slowly swells and ebbs around the page edge and a "Herm is using your tab" pill floats at the bottom. Each Herm click sends a wave out from its cursor that briefly lights the page edge.
- **Page dialogs** (alerts, confirmations, prompts, "Leave this page?") appear as a card in the panel, so a page can't stay frozen waiting for an answer. If Hermes answers a dialog itself, the card closes.
- **Annotate** (cursor icon): click any element, describe the change, and Herm sends the element's selector, styles, HTML and a screenshot to the chat. The popup uses your Herm theme.
- **One browser per profile.** Each Hermes profile (and bot profile) runs one agent Chrome, matching Hermes' profile-wide browser connection. A bot chat uses its own profile's browser even when the surrounding workspace is scoped to another profile. Its sessions share it and its sign-ins; each session returns to the tab it last showed, and switching sessions doesn't reconnect Hermes. Switching sessions or closing the inspector keeps live pages and form state without reloading. The browser quits once no session of that profile remains open.
- **Sign-ins stay within a profile.** Sessions of one Hermes profile share its browser and remembered sign-ins. Other profiles, including bots, keep separate sign-ins. Chromium and regular WebKit tabs retain their existing profile stores; opening an extra tab copies only that profile's sign-in for the destination site, and changes carry back to that profile's agent browser. Herm no longer exports shared cookies or requests a browser encryption key from Keychain, including in ad-hoc builds. Existing browser profiles keep their sign-ins after upgrading; the old encrypted shared-cookie file is ignored. More → **Sign Out of All Sites** clears running browser stores and saves a nonsecret reset identifier so closed Chromium profiles clear their cookies before their next handoff to Hermes. A failed reset reports an error and can be retried. Explicit sign-out also removes the obsolete shared-cookie file without unlocking its Keychain key.
- **Typing and forms.** Dropdowns open as a native menu, the pointer changes over links and text, ⌘C, ⌘X, ⌘V, ⌘A, ⌘Z and ⌘⇧Z work in fields, and accents and input methods (⌥E E → é, Japanese, Chinese) compose in place.
- **Downloads and permissions.** Files the agent browser downloads go to `~/Downloads/Herm`. Pages are refused location, notifications, camera, microphone, clipboard reading and similar permissions without a prompt.
- **Website links in chat** open their exact destination in that conversation's Browser tab and reveal its inspector, including while the browser is starting. In split chat, the inspector follows the column containing the link. A different URL opens an additional tab without replacing the current page. Clicking an already-open exact URL selects its tab. Loaded tabs show the webpage name, and untitled pages keep the Browser label. Tab updates stay within their owning conversation. Markdown on pages without a chat inspector opens website links in your default browser.
- **Sharp page rendering.** The shared browser streams high-quality frames sized for the visible pane. While the workspace is busy, Herm acknowledges incoming frames and decompresses the latest one the pane can show. Large previews limit the pixel count to keep clicks and typing responsive. Reopening a hidden pane immediately restores its cached frame. When the last pane is hidden, frame capture pauses and Hermes can keep browsing. On resize, Herm keeps the last usable frame until the new layout is ready. Auto keeps one CSS pixel per point. Fixed device previews scale down when the pane is narrower. Blank WebKit tabs create their web view on first navigation.
  For a repeatable disposable scroll and navigation check, see [browser scroll performance QA](docs/browser-scroll-performance.md).
- **Browser activity icon.** The Browser tab uses a pointer icon in place of the horse marker in the agent page title.
- **Navigation feedback.** A spinner and slim loading track appear while pages load; Reload becomes Stop. Failed navigation offers Retry without shifting the page. Back and Forward reflect the active page’s history.
- **Responsive browser controls.** The toolbar keeps navigation and the address on one row when space permits; phone-width panels give the address its own full-width row. **Auto** follows the panel’s live width without reloading the page. Choose Phone (390 × 844) or Tablet (768 × 1024) in portrait or landscape, or Desktop at 1280 or 1440 pixels wide. Use the expand button or **More → Enter Full Screen** to move the current page into its own macOS Space. Exit Full Screen returns it to the tab. Annotate and Attach Page stay in the toolbar at every width, without duplicate entries in More; Local Previews is removed from Browser. Use ⌘L for the address and ⌘R to reload. Local addresses such as `localhost:5173` open directly; the actions menu includes Copy Address and Open in Default Browser.
- **Offline notice.** If the agent browser can't start or keeps closing, a notice says Herm can't browse, and the tab falls back to a regular web view. Browser notices overlay the page below the toolbar so failures do not shift the page layout. Use **Retry**, reopen the tab, or reconnect Hermes to try again.
- **Remote backends.** Hermes is pointed at the agent browser only in Local mode; with a remote backend its loopback address would reach the remote host instead.
- **Dev servers over SSH.** In SSH mode, opening `http://localhost:<port>` (or `127.0.0.1`, `[::1]`, `*.localhost`) forwards that port from the SSH host with `ssh -L`, then loads the page. Ports 1024 and up are forwarded; tunnels last until Herm quits. If this Mac already uses the port, the tab says so instead of showing the Mac's server.
- **Sharing the browser with other tools.** New agent browsers use an OS-assigned loopback debugging port; Hermes follows the selected session's endpoint. Tools hard-coded to port 9333 must instead use the active endpoint. An existing browser may still use 9333. Loopback and a random port do not authenticate local clients: other local processes may access debugging and browser data.

### iOS Simulator and Android Emulator

Simulator and Emulator tabs show a virtual device's screen live inside a rounded device shell in the session inspector, so you can watch Hermes run your app and step in yourself. Herm streams device pixels and sends input directly; it never mirrors the Simulator.app or emulator window and needs no Screen Recording or Accessibility permission.

![An iOS simulator in Herm Annotate mode, outlining a hovered element](docs/media/workspace-annotate-ios.webp)

- **Hermes launches the device.** Ask "Run this app on the iPhone simulator" or "Open the Android emulator for this project". With the [Herm simulator tool](Sources/Herm/Resources/HermesPlugins/herm-simulator/README.md) installed, Hermes picks the right device, booting one if none is running, and the matching tab opens in that session. A banner at the top of the chat shows when the session's device is connected, with **Open tab**. iOS boots without opening Simulator.app; new Android emulators start headless. With the Herm agent plugin enabled, Hermes vetoes recognized external launches and desktop control calls targeting Device Hub, Simulator, or Android Studio/Emulator. Turn this off in **Settings → Chat → Simulators → Open simulators in Herm**.
- **Drive it yourself.** Click to focus, drag to swipe, and type to send keys. Home and Power on both platforms; Back and Recent apps on Android. Open a tab manually from the inspector's **+** menu, pick a running or stopped device, and **Start device** if needed.
- **Live preview.** When the device sends frames faster than Herm can render them, the preview skips older frames to catch up.
- **Annotate the UI.** Annotate freezes the frame and reads the device's accessibility hierarchy. Click an element or drag a region, write a comment, and **Send** sends the cropped image and the element's label, identifier, role, value, and bounds to the chat (they stay in the draft if the session is busy).
- **Screenshots and app logs.** Send a screenshot to chat or copy it. **App logs** reads a recent excerpt for your app (Errors or All levels), lets you edit it, and attaches only the reviewed text. Nothing is sent automatically.
- **3D preview.** The cube icon shows the live screen on a rotatable device; drag or use the arrow keys to tilt, scroll to zoom, Escape to return.
- **Hidden tabs pause the video stream.** Return to the tab to resume the live display. The device accepts input after a fresh frame arrives.
- **Closing a tab shuts down devices Herm started.** A device Herm or Hermes booted shuts down when you close its tab or quit Herm, and any left behind by a crash shut down at the next launch. Devices you started yourself keep running.
- **Local backend only for the agent.** Devices run on this Mac, so a remote Hermes cannot launch or drive them; you can still open tabs yourself.

Setup: run `Scripts/setup-simulator-bridge.sh` (plus `brew install facebook/fb/idb-companion` for iOS), with Xcode iOS runtimes or the Android SDK Emulator and an AVD. New bundled plugins are installed disabled: enable them under Integrations → Plugins → Installed, then start a new session or restart when prompted. Existing enabled and disabled choices are retained on upgrades. See [Direct simulator tabs](docs/direct-simulators.md) for details and limitations (single touch, limited hardware-keyboard mapping on iOS).

### Projects and session continuity

- Namespaced skills such as `/cpipe:run` can be sent as slash commands. The composer and sent message bubbles highlight the full token.
- Slash command completions and execution use the selected chat’s gateway and profile, including the first command in a new chat. Plugins and skills are available where Hermes Agent has loaded them for that profile.
- Browse project previews in the selected bot's scope. Opening a project loads its full conversation list.
- Rename open and saved conversations in their bot's scope.
- Create a project with just a name; the source folder is optional and can be added later. Folder-backed projects open their first chat automatically.
- Create a project, set it active, archive it, or delete it when the installed Hermes runtime exposes the corresponding project methods.
- Keep queued messages and attachments with their session when switching conversations or starting a new chat. Reopening a session restores its queue, including when Hermes assigns a new runtime session ID.
- Edit a queued message to move it, attachments included, back into the composer; sending it again adds it to the end of the queue.
- Use the trash button beside **Queued** in the transcript to withdraw a message from Hermes Agent’s queue. The bubble disappears after Hermes confirms cancellation. If the message starts during deletion, Hermes may stop that reply and the message stays in the transcript.
- Queued chat messages advance automatically when their session’s turn settles, including while you view another conversation. Voice mode sends the next message after reply audio drains. Stop keeps the remaining queue parked even when you reopen the chat. Sending from the composer resumes the queue.
- Refreshing a chat matches messages sent in the background to saved history so a delivered message appears once, before its reply.
- **Remote conversations refresh automatically** after the gateway reconnects or detects missed events it cannot replay. Herm reloads the selected conversation in place and keeps the composer draft. **Refresh conversation** is available in the three-dot Conversation actions menu on any gateway and in the composer when the transcript still needs recovery. Stop is available when Hermes reports a live turn, even before it replies. If the composer shows **Chat paused**, choose **Resume chat…** and confirm in the composer to release the chat’s queued messages. The composer shows **Resuming…** while it reloads the chat.
- Share conversation pins with the Hermes CLI and Desktop rather than maintaining a separate pin list.

### Bots

The Chats rail badge follows regular conversations. Agent main chats and group rooms now appear in the Chats sidebar rather than on a separate rail destination.

Recognized bot mentions show their avatar-and-name pill inside your sent message bubble, whether picked from the **@** menu or typed manually. Saved history uses the current bot roster to recognize mentions. Picker selections follow unsent drafts and queued messages. A single resolved bot mention is submitted to that profile’s canonical Bot Chat, including when sent from another bot’s session. Queued mentions retain their recipient and wait their turn. Herm verifies the recipient’s profile and session before sending, and shows its reply in the current conversation. A busy or unconfirmed recipient shows an error. Selected bots accept one text request per message; attachments or multiple recipients keep the draft with an explanation.

[![A Herm group chat with several bots replying](docs/media/bots-demo-poster.webp)](docs/media/bots-demo.mp4)

*▶ [Play the recording](docs/media/bots-demo.mp4)*

These screenshots show a real bot handoff; a project name has been redacted.

![Herm conversation showing a bot handoff and work in progress](docs/media/bot-handoff.webp)

![Herm conversation showing a planning handoff](docs/media/bot-planning.webp)

Once sent, a mentioned bot keeps answering when you switch conversations. Return to see its replying bubble or completed reply with the same bot attribution; replies received while you are elsewhere are restored from saved activity. Mentions reuse the recipient’s persistent **Bot Chat**, which Hermes hides from the regular session list. Click the recipient on the **Bots** page to view that conversation; each mention does not create a separate session.

With multiple gateways connected, the same **@** picker shows bots from each gateway. Pick a bot by name and gateway. Once that gateway accepts the request, Herm shows the handoff and an **Open Bot Chat** link in the originating conversation. The reply stays in the destination Bot Chat, which is listed under Bots rather than regular Recents. Herm sends only your typed request, not the current transcript, attachments, or reply quote. This direct message does not require RoomLink.

If you send a plain message while a mentioned bot is still working, the chat shows both animated avatars side by side until one finishes. A mentioned bot’s reply appears directly under its request, including after quitting Herm and reopening the session. Replies with identical text keep their individual bot attribution. The replying area shows the mentioned bot’s latest reported activity, including thinking, tool work, responding, and waiting for approval or an answer. Activity follows the confirmed recipient and remains available when you switch away and return.

Solo working avatars animate on native layers in Chats and pop-out conversations. The huddle clock pauses until a partner joins.

The forward-message composer keeps the insertion point with newly typed text when a delayed completion update arrives.

When multiple gateways are registered, bot rail hover cards identify the owning gateway. In All gateways, avatars also show a desktop or globe badge. Selecting a bot filters conversations while keeping the rail on All gateways. Choose All gateways again to clear the bot filter.

- In **Chats**, choose **Agents & Groups** for the full list. Click an agent for its main chat or the pencil to start a separate chat. Click a gateway heading to collapse or expand its agents. Its working count stays visible. Branches link recent sessions to their agent. The arrow collapses them and **Show more** reveals older ones. Drag an agent by its name or avatar onto another agent in the same gateway to change the order. Filtering by agent also narrows **Groups** to its rooms. **Needs you** appears above the roster only when a conversation needs input, across agents in the current gateway scope.
- Bot rows show **No message yet** in the usual preview line when there’s no message to preview.
  On the same uninterrupted connection, clicking the already-open, healthy Bot Chat with the same confirmed session pointer leaves it in place. After a reconnect, the next selection reloads it. Retry and Refresh still reload it.
- **Agents & Groups** lists folders, agents, and group chats together per gateway. Choose **Manual order** to drag them into place. Drop on a folder’s center to file an item or near its edge to place it alongside the folder. **Newest first** sorts by activity and preserves the manual order. Reorderable pinned chats have their own sort menu. In **Projects only** and **All**, dropping a project into a new position switches the list to **Manual order**. **Newest first** uses the latest loaded conversation in each project. The **…** menu separates **Agent layout** from **Agent order**. The **+** menu creates an agent, a group chat or a folder; **New Agent** opens a form in the chat area with a live face preview and a model picker. If a created agent's role cannot be confirmed, retrying finishes the role rather than creating another profile. If creation itself cannot be confirmed, check the Hermes roster before starting a new request.
- On a bot's main chat, the toolbar shows its avatar and name. On a remote gateway, the gateway badge stays beside them. If the bot has no chat yet, opening it prepares the chat on its gateway and shows **No messages yet** until you send the first message. **Bot settings** in the toolbar ⋯ menu opens the bot's profile editor as a tab, with a full-height scrolling form and a compact save footer.
- Use ⋮ or right-click a bot row for its conversation, folder, and profile actions. **Edit Profile…** and **Delete Bot…** follow the bot’s gateway. Editable fields include avatar, title, model, `SOUL.md`, skills, toolsets, and MCP servers. Deletion requires Hermes support and asks you to confirm which profile and data to remove. The default bot is protected.
- The bot editor keeps vertical space around model actions so Keep and Edit sit clear of the card border and dividers.
- **Group chats** bring selected bots into a shared room, with member replies, tool activity, unread indicators, and pending approvals. Rooms open at the latest message. Scrolling up keeps your place as new replies arrive. Split panes and pop-outs showing the same room share its live refresh, and replies reuse indexed member tool activity. Scroll up to read earlier messages. The floating **Scroll to bottom** button counts new bot replies in the current thread and returns you to the latest. The empty composer can offer an Apple Intelligence follow-up based on the open group thread. Press **Tab** to insert it as a draft. When there’s no suggestion, the mention hint appears. Attach files with **+ → Attach File**, by dragging them onto the composer, or by pasting copied files or clipboard images, when the gateway supports room attachments (up to 15 MB each). Review or remove uploaded files before sending. Open rooms restore attachment controls after reconnecting. The composer offers Stop while a send is pending or turns are running; Hermes decides whether it can stop the work. Errors appear as toast notifications. They live on the Bots page beside the bots' main chats; start one with **+** next to the search field. Rooms and their history stay in Hermes. Existing rooms stay listed during a reconnect or while their gateway’s room driver starts. The driver must be ready to send messages or create a room. In a group room, use the inspector’s **Conversation** picker to open a session beside it. **Edit Group** saves roster changes in place for idle groups with local members on supported gateways. Messages with attachments clear from the composer when Hermes accepts them. Member replies show image and video previews and file actions for delivered documents, using the same reply renderer as Chats.
  Sent messages and their list previews show **Pending** until confirmed. If a send fails, the message stays visible and copyable as **Send failed**; a matching room-log message replaces it without a duplicate.
  Long rooms keep their thread history current while you read.
  If remote-bot setup fails after a group is created, **Retry Setup** resumes the unfinished registrations in that room. Closing the sheet leaves the room and confirmed registrations intact.
  Hover a member’s avatar to see their profile and latest reply. Use **Jump to reply** in the preview, **Mention** to add them to your draft, or **Message** to open their bot chat when available.
  - Members' faces show what each is doing: thinking, using a tool, waiting on your approval, up next, offline, or dozing when a turn goes quiet (with Stop). A typing ribbon in the repliers' colors shows words being written, with who is replying to whom, the lead's handoff and the round. Header faces stay aligned while members reply and have space between them so every animation is visible. They perk up when your draft would reach them, hop when a reply lands, and doze after a long quiet. Click a face to jump to its last reply, hover for a card with Mention and Message, or drag it into the composer to insert its handle.
  - Finished messages show who passed, a tally such as "3 replied · 1 passed · 14s", and **Continue** when Hermes paused the discussion at its round cap. Small faces mark how far each member read. Thread tabs show who is working there or an unread dot.
  - If the group preview cannot load, the row keeps its existing preview and retries on the next room-list refresh.
  - A reply that lands while its room is off screen posts a notification with the member's face; clicking it opens the room at that message.
- **Routines** for each bot, backed by Hermes cron jobs.
- The welcome screen shares the voice orb’s animated Herm face and pointer reactions for the selected Bot, only when Hermes reports the `hermes-bots` plugin enabled. Disabled or unconfirmed plugin status keeps the plain orb.
- **Bot appearance** — Open **Chats → Agents & Groups → … → Agent appearance**, the gear menu → **Agent appearance**, or **Settings → Appearance**. Hover over a face to preview it, then click to select its look and motion together. **Classic** is the default. Idle bots keep their original eyes open, smile and give a short wave on hover. **Blink** pairs a softly shaded shape with two white eyes that rest upright in the center and glance ahead of each head turn. It hides profile accessories while keeping your choices saved. **Plush** has a soft fleece finish and round white eyes with dark pupils. Blink and Plush both follow the pointer over the face. Reduce Motion keeps them still.
- **Individual looks** — In **Edit Profile**, enable **Custom appearance on this Mac**, choose a preset and save. Turn it off and save to use the shared preset again. Local choices follow the profile ID across gateways. Uploaded images and saved PNGs stay unchanged.
- **Herm Faces**: Open **Chats → Agents & Groups → … → Generate Herm Faces**. **Fill Missing** saves faces for bots without an avatar on the named gateway. **Regenerate All…** asks before replacing every avatar on that gateway, including uploads. Bots without uploaded art get a face seeded from their profile ID, with nine silhouettes including a capsule, rounded triangle, and rounded hexagon. If a bot has no saved accessory choice, its live Herm Face gets one automatically. Existing Herm Faces don’t need regeneration. Use **Edit Profile → Name** to change how a bot is named in Herm without changing its Hermes profile ID or chats. The large avatar preview updates as you type, and the saved name shapes the live Herm Face in chat and the notch. Uploaded artwork stays unchanged. Clear the field to restore the Hermes name and face. In **Edit Profile**, choose **None**, **Beret**, **Round glasses**, **Bow tie**, **Headphones**, **Beanie**, **Sunglasses**, or **Scarf** and preview it before saving. Herm saves the accessory choice on the bot’s Hermes profile and applies it to live Herm Faces. The **Include Accessories** checkbox in **Generate Herm Faces** includes each bot’s saved choice in its PNG and assigns an accessory to bots without a saved choice. A bot explicitly set to **None** stays plain. Turn it off when generating to remove accessories from the affected live faces and their PNGs. Generate with it on again to restore saved choices. Uploaded artwork keeps its original appearance. Herm Face accessories are black with neutral shading. Eyes move first and the head turns to follow. Faces glance up while thinking, look side to side during tool use, tilt to listen and nod while replying. Working bots also peek sideways and skip, with very little stretch. Each accessory has its own motion. Reduce Motion keeps these effects still. The Clay skin gives live faces a soft fleece finish. Live full-color faces use an approved fill from the seeded face palette, stable by ID and shared with Office. The face shows what Hermes reports: thinking, running a tool, replying, done, failed, stopped, waiting on you, needs your approval, needs your answer, compressing context, queued, and voice listening. Existing faces update immediately when you switch skins. It follows your skin: hued on most skins, gray on E-Ink and Monochrome, accent-tinted on Phosphor and HUD, with ink outlines on Cartoon, Brutalist and E-Ink. Older glossy faces and pre-Herm Faces blobs saved to Hermes are recognized and drawn live; Regenerate All re-saves every Bot's face.
- Choosing a bot in the navigation header limits conversations, projects, and new chats to that bot.

Centered bot dispatch pills have vertical spacing above and below to separate them from conversation activity rows. Live bot steps appear only in the bottom activity area.
Click a **Messaged** pill to read its reply, including after reopening the conversation.

Bot availability follows the Hermes roster API and honors an explicit `hermes-bots` disabled status from `plugins.manage`. Missing bot APIs fall back to the ordinary chat activity indicator. Custom avatars remain uploaded images and are never replaced by Populate avatars. Hermes Desktop currently stores its own Bots toggle in local storage; that desktop-only preference is not exposed to Herm by the gateway.

### Kanban

Switch between **Board** for dragging cards and **List** for scanning tasks in sort order. The list shows task IDs and dependency counts alongside status, priority, assignee, and activity. Use **Copy task ID** in either view to get the original Hermes ID, even in **All gateways**.

Search the loaded tasks by title, description, ID, assignee, board slug, gateway name in All gateways, or current step. Words can match different fields. Use the **All tasks** menu to narrow results to open, review or blocked, unassigned, high priority (80+), or tasks with dependencies. Reset clears this search and menu while keeping your Hermes filters.

Tasks and Kanban share the same inspector. Overview shows the reason a card is blocked when Hermes provides one and links to Activity. Activity opens the event and comment timeline above worker runs. Run dates, steps, and errors appear when Hermes reports them.
On wide windows, details open in a compact pane with an adjustable divider. Click anywhere on a disclosure header to expand or collapse it.
Use **Activity** to read the recorded blocker, post a comment without starting the card, or expand the event and run histories. A separate chat reply isn’t copied into Kanban. An unavailable history is labeled separately from a card with no recorded events. Long descriptions and comments preview in place and expand without leaving the card.
**Needs attention** shows card-level Hermes diagnostics. Dependencies show linked titles, statuses, and available downstream results. **Activity** separates comments from worker events and shows recorded status transitions and attempt references. Overview shows current-run timing, retry details, and attachments when the gateway supplies them.
Dragging a card smoothly fades its source and highlights valid destination lanes, respecting motion preferences.

- **Send to chat** in a Kanban card’s menu opens a new conversation or a Bot chat on the card’s gateway. The removable chip includes the original task ID and board so the chat can look up the full current record.
- Reads and edits the **real Hermes board**: create, complete, block or unblock, archive, comment on, schedule, assign, promote, and reclaim tasks.
- In a Triage, Todo, or Blocked card, use Overview to prepare the task before trying again. Edit the instructions, check its prerequisites, or change the Bot. **Move to Ready** queues eligible Triage and Todo cards. **Retry task** reopens a Blocked card without fixing the underlying cause. Tasks parked by **Create task** use **Start** or **Assign and start** instead.
- Choose **Edit task** in the card inspector or three-dot menu to change its title, description, or priority. Saving does not move the card or restart a running worker.
- Choose **Delete task…** in the card menu or inspector to permanently remove the task and its related Kanban data after confirmation. The card menu works in **All gateways** without opening the card first. Use **Archive** when you want to keep its history.
- Drag eligible cards to Triage, Todo, or Ready, including in **All gateways**. A move stays on the card's original board and gateway. You can also use **Move to** in the three-dot menu. Cards parked by **Create task** use **Assign and start**. Done and Blocked drops require their supported action and confirmation on the gateway board. Running, Review, and Scheduled are managed by Hermes.
- Moving a Blocked card to Ready asks Hermes to unblock it. Hermes can return a card blocked during review to Review. If Herm can't verify the card's state, the move error distinguishes a failed detail read, unverifiable details or history, and a confirmed parked task.
- Dragging lifts the full card under your pointer and leaves a faint placeholder. If a drag is interrupted, the preview clears without moving the card and you can drag again. Confirmed lane updates ease into place.
- Use the lane carets to collapse columns into labeled rails and expand them again. Select a card to read its description and activity in the inspector.
- The board menu in the toolbar switches boards and offers **New board…**. Herm reads and creates boards through the Hermes Kanban dashboard API, the same one that loads the board, and falls back to the Hermes CLI. Herm derives the board's slug from its name, creates it with Hermes, and opens it. Hermes Agent shares boards across every profile, so the menu already lists every profile's boards.
- Filters for status, assignee, "mine", and session are passed to Hermes.
- While open, the board refreshes every five seconds with live work and every fifteen seconds otherwise. Dragging works on a loaded board without opening a card, and a successful refresh restores it after a failed read. Board and filter changes made during a refresh load the latest selection automatically.
- Large boards format card descriptions as cards become visible; refreshes update changed cards without rebuilding unchanged card content.

### Tasks from your tools

Tasks reuses its prepared lists and counts while the task and suggestion data stay the same.

Drag the grip on a row in the Tasks project sidebar to reorder it, including
**No project**. The row follows your pointer and nearby rows slide aside to
show where it will land. Quiet projects reorder within their group, and **All tasks**
stays at the top of the project list. The plan outline follows that order. Herm remembers it for each gateway and profile.
Pinned rail icons can show activity at a glance. GitHub counts updated pull requests, Tasks marks work that needs you, and Kanban marks running tasks.
Type `@` in the inline task editor to pick a Bot, or click **Assign** on an existing task to open its assignment popover.
Tasks checks the gateway’s assignment support when it opens and when you refresh.
Right-click an outline task to see its available assignment, start, and move actions.
The task inspector also puts **Move to** beside **Attach to chat**.

Tasks suggests work from your tools where you already look, and nothing becomes a task until you choose it:

- **Task gateways:** **All gateways** keeps the Tasks sidebar, groups projects by gateway, and shows the owning gateway on each task. Select a gateway heading or project folder to filter the list without leaving **All gateways**. Select **All tasks** to clear the filter. Project folders keep their colors and open-task counts, and quiet projects are collapsed by default. Open a task or use its **Owner** control without leaving **All gateways**. The picker shows Bots from that task’s gateway. The row’s actions menu offers **Move to Ready** when available. **New task** uses the selected gateway or project’s gateway, or lets you choose one. **To plan** and **Sources** are available only for the local gateway.
- **GitHub:** Herm reads open issues and pull requests that are assigned to you, request your review, or mention you.
  - **To plan** in the Tasks sidebar is the one place for items that aren't tasks yet, grouped by project: everything for your projects' repositories (recent mentions and unassigned issues others opened, organisation repositories included), plus what was asked of you anywhere else. A dot on To plan means new items arrived since you last looked.
  - Click a suggestion’s title to open its GitHub issue or pull request in Herm without planning it. The row’s **More** menu offers **Open on GitHub**.
  - In **To plan**, expand a project heading to see its suggestions. Groups start collapsed with prominent folder icons and full-width click targets. Use the **All** menu when it appears to filter by why a suggestion involves you. Group counts follow the selected filter.
  - **Needs you**, **All tasks** and each project show only tasks. Blocker and review cards in Needs you use the same centered column as other Tasks views. A compact arrow marks a project's link to waiting suggestions ("3 to plan from your tools").
  - Select a task and choose **Attach to chat** to stage its details in a new or recent conversation. The same action is available from a task row’s context menu. Nothing is sent until you send the message.
  - For tasks in Review or Done, **Handoff** shows the report and revision from the matching run in both Tasks and Kanban. Worker-reported tests are separate from passing PR checks that Hermes recorded for that exact revision. **View activity** opens run history; when a local submission supports it, **Open Review** opens the pinned diff and gives access to the verified work session if available. Handoff does not change task status.
  - Choose a project to write tasks inline in its **Plan outline**. **Needs you** and **To plan** stay above the project list, even when it scrolls. The view switch stays in place when you open **Current work** to search by title or ID and filter by owner, status, and priority. Use **Filter → Sort by creation date** to show newest or oldest tasks first within each status. **Pin view** saves the filters and sort order on this Mac for reuse in the current scope.
  - **Current work** groups tasks under status pills and shows a Bot's avatar beside its name in the owner column and filter. The Plan outline also uses pills for visible statuses. **Done** starts collapsed alongside open work. Right-click a row to copy its task ID.
  - **Create task** saves a suggestion to Kanban as **Not started**. The small caret beside it opens **Create and assign** to hand it to a Bot immediately. For a task you already created, choose **Assign and start**. If the creation reply is incomplete, Herm checks the board for the original write before reporting it as uncertain. **Retry Plan** reuses the same key. Choose **Hide suggestion** (×) in **More** to dismiss a suggestion until it asks more of you. **Hidden** puts it back.
  - When a suggestion is confirmed, Herm opens **All tasks** on that gateway, scrolls to the new row, and briefly highlights it. The provider icon and name on the right side of the Plan outline open the original item.
  - Imported descriptions open as plain text. **Check GitHub status** checks the linked item on request. Saved snapshots and unverified Kanban notes are separate from that check. Source reads never edit or close a task; completion remains an explicit Kanban action.
- **Sources:** turn GitHub suggestions on or off for this gateway, refresh them without leaving the popover, or retry a failed read. Broad GitHub searches show up to the 1,000 most recently updated matches per search. Herm skips mention searches without project repositories and limits them to those repositories when they fit in one query. Herm reuses recent search pages in memory for the same credential and checks for changes without downloading unchanged pages when GitHub provides an ETag. When GitHub says its search allowance is empty, Herm pauses before the next request and resumes short waits from the same page. If throttling persists, Herm keeps the last suggestions and retries after the cooldown while Tasks is open.
- **Jira Cloud, Asana, ClickUp and GitLab.com:** in **Tasks → To plan → Sources**, choose **Sign in** to approve access in your browser when a [Tasks sign-in service](docs/task-provider-browser-sign-in.md) is configured. Herm opens Chrome if installed, or the default browser otherwise. Jira sites are discovered after sign-in. **Use API token** opens a separate dialog that keeps your draft while you switch apps. These credentials are separate from **Integrations → Connectors** and stored in this Mac’s Keychain for the selected gateway and profile after validation.
- New sources fetch open work assigned to you on entry, while Tasks remains visible, and on manual refresh. They use read requests only, never scheduled jobs. Their suggestions appear under **Others** and open at the provider. Status pills use the same colors across providers. They show Jira and ClickUp workflow statuses, the Asana section when unambiguous (otherwise completion state), or the state reported by GitHub or GitLab. **Disconnect** removes the saved credential from this Mac. Refreshes never open a Keychain prompt. If macOS blocks access, choose **Unlock token** on the affected source.
- The icon-only **Sources** button shows every provider. Dimmed marks are inactive or not configured.
- For one Jira account with multiple Cloud sites, choose **Add site** in the API-token dialog. A scoped token needs a Cloud ID for each site. **Update token** restores saved account details, and leaving the token field blank keeps your current token.
- **Gateways:** GitHub uses this Mac's GitHub sign-in. Project repositories live on the local, remote, SSH or cloud gateway. The GitHub preference and hidden items are saved per gateway.

The optional GitHub watcher `Scripts/watch-task-source.py` is disabled by default; Herm does not install or schedule it. It requires Python 3, `gh` authenticated as the scheduler's OS user, and a running local Hermes dashboard with a currently valid session token supplied securely to `HERMES_DASHBOARD_SESSION_TOKEN`. Set `HERM_TASK_SOURCE_DASHBOARD` to its loopback HTTP origin, `HERM_TASK_SOURCE_BOARD` to the intended board, and `HERM_TASK_SOURCE_REPOS` to an explicit comma-separated `owner/repo` allowlist. Run `python3 -B Scripts/watch-task-source.py` with these variables in the scheduler's environment. Run only one instance for that board; if independently scheduled, use a 15-minute cadence, monitor its exit status, and arrange token renewal without exposing it in arguments or logs. It checks bounded, explicitly linked cards and writes only fixed-format comments, not workflow transitions. A nonzero exit means a partial or complete failure: the last recorded comments remain, and operators should investigate access and retry. A missing source means not found or inaccessible, not proven deletion. This dashboard-session prerequisite means unattended use is not established until the operator has a supported secure token mechanism; no token scraping or live scheduling is provided.

### Activity

Activity navigation uses a pulse waveform icon.

![The Herm activity calendar with a week summary](docs/media/page-activity.webp)

In Activity → Work, switch between Daily and Hourly charts for a week or month.
Select a calendar date or daily bar to open Day. Select a count under Recorded work to filter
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

Work includes a **Recorded work** comparison of PRs, completed tasks, commits, sessions,
and automation runs, with failure counts and an explanation of overlapping records.
Detail titles and timestamps wrap on separate lines. Hours mean hours containing events,
not measured focus time. Spend adds a cumulative daily-cost chart, reported-day average,
and highest-cost day; these use conversation buckets only and exclude background costs.
Tools and Skills offer **Show all** for entries beyond the first ten.

Work shares in-flight month reads, reuses successful reads for one minute, cancels obsolete
month requests, and clears its cache on runtime changes. Selected-period projections are
reused, long lists load lazily, and the detail pane pauses row hover while scrolling.
Spend's refresh stays pending until provider accounting also finishes.
Calendar indexes are prepared away from the main thread, and archive activity reads are
limited to two concurrent requests.

- **Work** shows what shipped each day: sessions, finished tasks, commits, automation runs, and cost. Its scroll content has 16pt trailing space; open Spend from the top Activity tab. A month summary sits above the calendar; teal marks shipped work, blue sessions, violet automation, and amber failed runs.
- On wide windows, the Work calendar column scrolls below the Activity header.
- Today stays visible in every skin with a filled date badge, a stronger cell outline, and a light skin-accent tint, including when another date or range is selected.
- The daily **Pull requests merged** section shows merged PR counts per repository, busiest first, above the individual PR links.
- Day, Week, and Month share the same PR, task, commit, session, automation, and usage details. Week and Month show records and repository counts for their selected range, with dates on each row and Show more for longer lists; usage-only periods remain visible.
- **Spend** shows token usage and cost by model and day, plus a yearly activity heatmap with Tokens, Cost, and API calls. The yearly heatmap appears first, followed by a 30-day cost summary and a **Models / Providers** ranking toggle beside an interactive daily cost area chart. Provider rankings use the actual billing-route records, including background work, and keep unknown providers separate. Hermes currently exposes daily cost only as a combined total, so the daily chart cannot split cost into model/provider lines. Token totals, cache hit rate, token mix, and conversation/background cost bars follow. Switch the daily chart to tokens, cache reads, or API calls; hover for exact daily figures. The layout stacks in narrow windows. Cost is an API estimate; speed-tier costs and cache savings are not reported by Hermes. Tools and skills share the available width and stack in compact windows. There is no date-range picker; hover a heatmap day for details.
- Spend keeps one chart across wide/narrow layouts, isolates chart rendering from unrelated background updates, and uses an in-page heatmap tooltip to avoid opening native popovers during scrolling.
- The yearly heatmap leaves space between month names as the window narrows. Every day remains available for inspection.
- Spend loads the 30-day report before the yearly heatmap, shares ongoing requests across tab changes, and reuses successful reports for one minute. Refresh reloads both; failed refreshes retain the previous figures with a stale indicator.
- **Work summaries with Apple Intelligence** turn recorded activity for the selected day, week, or month into a short overview and bullets. Inputs contain counts and bounded title samples; generated summaries are labeled and can be retried when unavailable. See [Apple Intelligence](#apple-intelligence).

### Calendar

- **Agenda** gives you a scannable week grouped by date. Search titles, calendar/list names, and event locations within the displayed week or month; filter to events, reminders, agent runs, or Kanban. Click the month heading to jump to a date.
- The daily inspector separates all-day items from timed entries and flags overlapping timed events from visible sources, even when a search hides the other event. **Plan in chat** always includes the full selected day from those sources.

- Shows your Mac Calendar events and dated Reminders alongside upcoming Hermes automation runs and Kanban tasks in progress, in Week or Month view. The calendar uses blue event, amber reminder, violet agent-run, and teal Kanban accents, with source colors for connected Mac calendars. A quiet month/week grid shows timed entries above their titles, with a source legend below. The daily agenda aligns times in a separate column and expands rows for actions; controls wrap in compact windows.
- Enable Calendar and Reminders from the Calendar page. Denied access shows a Privacy Settings link. Notch voice uses the same access and asks you to confirm before adding a calendar block or reminder.
- Turn Mac data on or off with **Calendars → Show Calendar & Reminders**; when off, Herm does not read EventKit at all. The same menu hides individual calendars and reminder lists.
- For any item: **Attach to chat**, **Create Kanban task**, or open it in Calendar or Reminders. **Plan this day in chat** starts a chat with the day's agenda. For timed events, **Schedule prep…** creates a one-shot Hermes automation 15, 30, or 60 minutes before the event starts.

### Office Preview

- Choose **All gateways** in the Office header to see every gateway’s roster in one 3D office. Choose **Active work** to hide idle bots, or search by gateway, bot or task. The roster groups bots by gateway and flags offline or unavailable sources. Expand **Idle** to see larger groups of resting bots. Scene labels show a desktop for local bots and a globe for remote bots. Hover for the full gateway name. Use the arrow beside a gateway to open its Office for chat, assignments and task changes.
- At room scale, labels show the bot, status and reported task when space allows. Zoom in for the latest step and elapsed time. Work lists concurrent sessions together. Use the crosshair beside a bot or its Activity entry to move the camera without opening the inspector.
- Look for bright helmets, colored headphones and a floor ring that matches the bot’s work status. A light above a monitor shows when a bot is working there. Low dividers keep seated bots visible. The main session wears gold. When desks fill up, additional bots work standing inside the office. Bots on a break can still visit the patio.
- Each bot has its own mix of bounce, sway and arm swing. Bots lean into a start, balance with their outside arm as they turn, look ahead and bring their hands forward when stopping. When bots meet in an aisle, one can step aside or back up to let the other pass. Free colleagues can wave and nod back, chat across a café table, or meet at the project table. Other breaks include checking mail, visiting the vending machine and reading an open book.
- Idle bots start at randomly chosen, unoccupied activities around the office. Positions are saved locally every ten seconds and when leaving Office, and restored after app relaunch. Active work still determines working bots’ destinations.
- Bots react to the status Hermes reports: a raised hand when blocked, arms up when they finish, and a nod when they start. Their visor eyes open wide when blocked and dim when not current, and the bot you select looks toward you. Each bot's antenna light shows its status. Working bots type in bursts, pause to think and reach for the mouse; reviewers read line by line; resting bots stretch, yawn and sometimes doze off at their desks. Reduce Motion keeps them still.
- Office bots use the same live activity as the notch. A bot can be working or waiting on you without a Kanban assignment, and its bubble and inspector show the reported session or dispatch title and latest step when available. The movement and gestures are only visual.
- The Office desk sits beside the scene. Work puts blocked and running bots first, with each bot's concurrent sessions kept together. Activity combines reported session steps, handoffs, and Kanban events in a filterable chronological feed. Crew is searchable, and Kanban keeps the board out of the scene. Drag the desk’s edge to resize it (double-click resets it), or use the sidebar button in the header to collapse the desk and give the scene the full width. You can work without leaving Office: start a **New task** from the header, chat with a bot in the side panel, send it a quick message (which starts a new session), and use **Task actions** on any task card to mark it done, block or retry it, comment, assign, or reassign. These use the same confirmations as Kanban and appear only when your Hermes supports them.
- Select a bot to see its sessions and focus the camera. Open the existing Timeline for a known stored session. Any bot with running work goes to its assigned workstation and types there, even if another session is blocked.
- Pan or orbit by dragging; the camera glides briefly when you let go. On a trackpad, scroll with two fingers to pan, pinch to zoom, and twist to rotate; with a mouse, scroll to zoom (or hold Command or Option to zoom on any device). Use the keyboard to navigate, or choose a camera preset. Bots plan their walks in the background while you move around the office. The camera and bots support Reduce Motion.
- Office's warm lighting finish keeps the whole scene sharp (no tilt-shift blur) and uses reusable GPU buffers to reduce the rendering cost during longer visits.
- Use the toolbar under the scene to follow the selected bot, show a minimap (click it to move the camera), shade rooms by active work with the heatmap, and copy or save a snapshot. A toast tells you when a bot becomes blocked, with **Show** to jump to it. Dotted arcs link a bot to the bot it handed work to. Drag an unassigned task from the desk's Kanban tab onto a bot to assign it, click a lane on the Kanban wall to open it, and use the replay bar in Activity to step through recent events in the scene.
- Idle bots spread across every room instead of gathering in one. Zoom in to see break activities beside bot names where space allows.
- Hover the lounge record player to see what's playing in the Spotify app, play or pause, and skip tracks. macOS asks once for permission to control Spotify; no Spotify login is needed.

### Control center

- **Today**: your current focus, approvals, failures, due Apple Reminders, active work, and scheduled jobs.
- **Inbox**: approvals, clarifications, failures, and completed work. You can dismiss or snooze items.
- **Activity**: delegated agents that are running, an animated map of handoffs between agents, and background tasks. Session Kanban activity spans all active boards and refreshes every five seconds while visible, with immediate refresh requests when session tools reference a card.
- **Artifacts**: images, files, and links across Hermes profiles and saved, unarchived sessions, including terminal outputs and pre-compaction history. The browser starts with recent sessions and messages, shows outputs as they are found, and continues through the full archive. Parsing runs off the UI thread, and results are published in batches. Search runs in the background and reuses the archive counts. Sidebar activity does not restart the scan. Unreadable profiles or incomplete pagination retain readable results with a warning. Refresh reuses unchanged sessions and caches only artifact records.
- **Core**: token usage, context breakdown, rollback checkpoints, skills, MCP servers, plugins, and Hermes health.

**Memory correction** loads editable entries from the active Hermes profile. Inspect an entry, prepare a correction or deletion, and confirm before saving. Hermes validates the captured entry fingerprint before changing it; unsupported runtimes keep the action unavailable.

Integrations loads each category on first use and keeps its inventory in memory until Refresh or a profile change. Plugins entry and Refresh read only the plugin inventory; its profile picker reads only profile names, and plugin changes refresh only Plugins while invalidating other tabs for their next visit. Plugin catalogs become browsable before optional GitHub star counts finish. Catalog sorting and search text are prepared when source data changes; selection and filtering reuse that index. Empty catalogs are remembered, overlapping catalog reads are coalesced, and Refresh explicitly retries the catalog. Quick-view inspectors show runtime-provided plugin versions, source and pinned revision, toolset setup and tool counts, connector policy and account state, and MCP transport and required key names. Skills show their profile and a rendered SKILL.md preview; versions are shown only where Hermes supplies them.

Plugins and hub-installed skills show **New version available** when Hermes reports one. Plugins read `update_available` from `plugins.manage`, and **Check for update** asks Hermes directly. Skills are checked once per profile with `hermes skills check`, and Installed Skills has a **Check for updates** button. Updating shows an indeterminate progress card because Hermes reports no step progress. Plugin updates that request new capabilities ask for consent first, and updates blocked by Hermes' security scan say so. Locally edited skills are never overwritten. Hermes has no update path for toolsets, connectors or MCP servers. Detail panes close with an icon-only X in the top-right corner.

**Canvas** is built into Herm and updates with the app. In a local chat,
open **+ → Canvas** and pick Desktop, Phone, Square or Letter before sending a
message. **Add → Artboard presets** offers the same sizes later. Each time
you open or return to Canvas, the hand tool lets you drag anywhere to pan.
Press Escape or choose the arrow to select layers. Wider canvases also show text, rectangle and ellipse tools.
The canvas stays in memory with the new chat draft until Hermes creates the
session. Send a message before quitting Herm to save the artwork with that chat.
No plugin setup is needed.
To watch the agent work, ask “Design three editable posters in Herm Design,
one artboard at a time.” Agent editing uses the local terminal tool to call
Herm’s built-in Design command. Approve it if your terminal policy prompts.
The agent uses the conversation to decide when to open Canvas for a visual
draft or a revision. You can follow up with “Try a quieter version” while
working on a design. Canvas opens when the agent runs the local open command
or saves its first edit. As the agent saves, artboards and
layers appear in sequence. A pointer labeled **Herm** follows the saved layers
and fades out. Click, pan or zoom to skip ahead. With macOS Reduce
Motion enabled, each save appears immediately. **Fit Artboards** starts on
and keeps new boards in view. Drag the dotted background to pan or pinch
to zoom. Click **Fit** (⌘0) to resume automatic fitting.
Floating controls keep the canvas visible between tools. Use **−** and **+**
at bottom right to zoom. Open the percentage menu
to jump to a preset, focus the selected layer, bookmark a view or **Follow
Herm’s edits**. Follow fits the artboard of the last changed layer on each
agent save. Pan or zoom to take control. The bookmark lasts while the canvas
is open. Navigate boards with the arrows or the **Layers** menu.
When Design is hidden, Herm stops drawing the animation. Reopen it to see the
current edit without replaying changes that finished while you were away.

Option-click an artboard or choose **Pin feedback** and click a spot to
add its coordinates, layer and revision to the current chat draft. Add your
instructions and send when ready. After an agent update, **Review agent
changes** lets you jump to a changed layer or attach a summary of the latest
observed changes to the chat. Manual editing works even when the terminal
tool is unavailable.

Herm keeps artwork in `~/Library/Application Support/Herm/Design` by local
profile and chat. Opening a canvas from the earlier integration imports its
latest artwork, leaving the original database intact. Undo history starts fresh.

Expand Design for more space. Use **Add** to create an artboard, text, a rectangle
or an ellipse. Select a layer and open the sliders to preview changes to its
fill, size, corners or typography. **Apply** saves the preview. The **…** menu
includes PDF export, refresh and deletion of the selected layer.
With the canvas focused, ⌘Z and ⇧⌘Z undo and redo up to 20 manual edits
in this chat. Each successful agent update starts a fresh history.

In selection mode, drag boards and layers, drop plain text onto a
board, or double-click text to edit. Pan by scrolling, pinch to zoom and use
**Fit** to follow new boards. With the canvas focused, ⌘0 fits, ⌘− and ⌘=
zoom, arrow keys move a selection (Shift for ten pixels), and Return edits text.
**Ask Herm** or ⌘Return adds a removable layer reference to the original draft without changing the typed text. The
paperclip also attaches an image of its board for review before sending.
Use **Copy** to put a board image on the clipboard or drag the icon into another app.
**Export artboards as PDF** saves one page per board in creation order, preserving its dimensions.
This version supports text, rectangles and ellipses. The canvas belongs to the
local Hermes profile and session ID. A new session ID starts a separate canvas.

Choose **Screen** (the monitor icon in narrow chats) beside the gateway name to open **Agent screen** in the active chat’s side panel, including when you’re connected to a secondary gateway. Use the expand button for full screen and press **Esc** to return to chat. You can watch over SSH, through a direct gateway or Cloud, or on a local gateway with a supported sandbox. Viewing starts without keyboard or mouse input. If packages are missing on the gateway, review its setup command, run it in the server terminal, then choose **Reconnect**. Take control only when needed. In remote sessions, **Use this Mac…** lets the session request local commands. Review the working directory, command, and input each time: approved commands run with your Mac account’s permissions.

**Hermes Desktop plugin pages and panes.** Compatible full-page plugins such as [hermes-whiteboard](https://github.com/Adolanium/hermes-whiteboard) appear in the **…** destinations menu and can be pinned to the side rail. Pane plugins such as **Memory** open from the **+** menu or the empty tab picker in a local chat’s inspector. Pane tabs are scoped to the chat, can be reordered and closed like other inspector tabs, and don’t create side-rail destinations on their own. Integrations → Plugins shows which surfaces Herm can open. The host uses Hermes Desktop’s SDK and components in an isolated web view with Herm’s skin. Plugins reach Hermes through Herm’s connection and their own `/api/plugins/<id>` routes, with no direct network access. Themes and composer slots aren’t hosted. A surface that fails to load offers Reload. Release builds bundle the host from a Hermes checkout using `Scripts/build-desktop-plugin-host.sh` (requires `bun`). See [the ADR](docs/adr/0001-desktop-plugin-pages.md).

Herm recognizes pages and panes registered with SDK constants or literal area names, including Home Dashboard’s Home and Boards pages. A plugin can open a new chat with a draft after you click its action. You review and send the draft in Herm.

Plugin pages and panes follow Herm’s skin live wherever they use Desktop’s theme variables. Hard-coded plugin styles keep their original look. Plugins can open a linked local chat in Herm without leaving the plugin. Whiteboard’s linked-chat handoff adds text to that chat’s draft for review. A fresh-chat action such as OSINT Map’s **Brief me** opens a draft that you can review and send in Herm.

Inspector plugin tabs and their pickers show the plugin’s declared Desktop icon when available, with a puzzle piece as the fallback.
Full-page plugin content starts directly below Herm’s title bar.

Standard controls and Desktop UI slots in plugin pages and panes follow Herm’s component styling. This includes buttons, cards, tabs, fields, selectors, menus, dialogs, and progress controls. Herm also maps known custom plugin surfaces, including OSINT Map. See the [plugin component coverage and CSS tokens](docs/desktop-plugin-styles.md).

Settings groups navigation into **App**, **Agent**, **Tools & access**, and **Activity & maintenance**. Find startup and keyboard shortcuts in **General**; backend connections in **Gateway**; themes, sidebar visibility, notch display, and the companion in **Appearance**; alerts in **Notifications**; and app/agent updates in **Updates**. **Files & terminal** brings the working directory, execution backend, and shell settings together. Each page includes a short description, and compact windows use the same grouped category menu.

Shared settings follow the selected gateway and profile. **Manage skills** and **Manage MCP servers** open Integrations for that same profile. Gateway connection status and API controls stay with the connection being edited. Activity previews, group tabs and Office keep bots from different gateways distinct even when their profile IDs match.

Settings shows each configured MCP server once, with its connection details and status when Hermes provides them. Dropdown settings align with the right edge of their preference rows.
Agent updates share one service across the panel and window. Installation progress and failure appear in the notch and companion without creating session tasks or session completion announcements; recovery remains in Settings → Updates.

**Settings → Gateway → Messaging gateway** shows whether the default-profile messaging gateway is running. Status refreshes every 15 seconds while visible, with a manual refresh button. **Restart gateway** runs Hermes' restart command after confirmation and checks status again. This requires a Hermes launchd service; manually launched gateways remain managed in Terminal. Restarting may briefly interrupt messaging channels and scheduled work.

Click the connection indicator at the bottom of the navigation rail for these same gateway controls. Its popover leads with the Hermes Agent backend: whether Herm is connected, which backend it uses (local port or the saved remote, SSH, or cloud connection name), the installed Hermes version for a local backend or the running version for other gateways, and, when offline, the reason from the last failed attempt with a compact **Reconnect** action. The popover shows **Reconnect failed** when a manual attempt fails. Gateway diagnostics wrap and can be copied, including any Hermes CLI startup diagnostic available from that attempt. The local default-profile messaging gateway is shown below it as a separate service.

**Settings → Gateway** offers Local, Remote URL/token or sign-in, SSH, and Hermes Cloud connections. Remote URLs support path prefixes and require HTTPS, except for localhost, 127.0.0.1, and [::1]. Scheme-less remote addresses default to HTTPS; loopback addresses default to HTTP. Use SSH for remote gateways without HTTPS. Native OAuth uses your browser with PKCE when supported, and password or legacy sign-in uses the gateway's page. Cloud sign-in discovers your organizations and agents. SSH gateway connections require the local Hermes Agent Webapp, working key-based SSH, and a current Hermes installation on the Linux or macOS host. Save the SSH connection with Hermes Agent before testing it. **Test connection** checks HTTP and WebSocket access through the same Hermes Agent relay used by the popover. Save for the next restart, or confirm **Save and restart Herm**. Remote, SSH, and Cloud connections keep retrying (backing off to every 30 seconds) when the gateway is unreachable, and signing in to the active gateway reconnects without a restart. Saved connections can be selected, renamed, or removed. Manually entered Remote URL tokens and native OAuth credentials stay in Keychain; browser sessions use Herm's separate WebKit store. `HERMES_DESKTOP_REMOTE_URL` and `HERMES_DESKTOP_REMOTE_TOKEN` override saved settings at launch.

The notch, workspace status bar, and Dock icon include working sessions and pending requests from connected gateways. A disconnected gateway does not hide work on other connections. A compact, padded gateway pill identifies the source of work in the notch and Activity previews when multiple gateways are enabled. The Bots rail icon shows working, needs-attention, and unread badges across gateways. Task rows and notification actions keep their gateway and profile, so opening a result, replying, or answering a request goes back to the original gateway. Quiet mode and notification delivery settings apply across connections. If enabled, Spotlight includes recently loaded sessions from all enabled gateways.

#### Local vs. remote backends

Local mode reuses the Hermes Agent gateway serving the selected profile. If discovery confirms that gateway is stopped, Herm asks Hermes Agent to start it and waits for a verified connection. If the gateway is already starting, Herm retries discovery automatically. Older installations can use a private `hermes serve` backend on a temporary loopback port when discovery confirms absence or a supported compatibility result. Refused or inconclusive discovery leaves the connection unavailable. Closing Herm stops its private backend. Hermes Agent manages the lifecycle of the shared gateway.

Recents, pins, and archives come from profiles the connected gateway can serve. If it cannot read a profile, Herm keeps the readable results and reports incomplete history; an unavailable profile is not an empty one. Local mode retains this Mac’s terminal, browser, and system integrations. Choosing Remote with a loopback address still uses Remote restrictions.

To use your Mac and a remote Hermes instance together, open **Settings → Gateway → Add gateway**. Choose **Remote gateway** for a Tailscale HTTPS URL, **Connect via SSH** for key-based SSH to the Tailscale host, or **Hermes Cloud** for a hosted agent. Choose **Save and connect** to keep the main gateway connected. Herm restores enabled gateways at launch and retries each independently after a disconnect.

Click the connection icon in the sidebar rail to see each enabled gateway’s status, connection type, and Hermes version. The popover also shows the local messaging gateway’s process ID when available, offers a status refresh and confirmed restart, and links directly to **Settings → Gateway**. An unavailable gateway shows a recovery view in the chat with its name and a **Reconnect** button. The sidebar shows a compact status row and hides session results for that gateway until it recovers. Reconnect starts a fresh connection to a disconnected remote gateway immediately, even if an automatic retry is still pending. Other gateways stay visible, and open tabs and drafts are preserved. The rail popover shows the full diagnostic. After an SSH host reboot, reconnect asks Hermes Agent to reopen the tunnel. The connection check can start while a chat is loading.

The connection indicator shows when macOS has no network path or is in Low Data
Mode. Local Hermes remains usable. A remote chat keeps its draft and pauses
queued messages while offline. Use Send when the gateway is available again.

Quitting Herm stops only the local backend it launched. Remote, SSH, and Cloud gateways stay running, so work on them can continue. Herm closes its relay socket and reconnects when reopened.

Hermes Agent owns the SSH tunnel and remote session authentication. Herm uses a private local Webapp session for HTTP and a fresh relay ticket for each WebSocket. When the Agent cannot connect, Herm shows its diagnostic. The Timeline tab shows activity from the open chat’s gateway, including remote gateways.

**Add gateway → Save and connect** registers new gateways with the local Hermes Agent before Herm saves or connects them. This requires the local Agent’s private Webapp. If Agent registration fails, no client-only entry is created. For an existing SSH gateway, use **Manage gateway → Register with Hermes Agent**. Registration saves the connection with Hermes Agent. Testing it or reconnecting opens its relay.

When Hermes Agent already has the same SSH destination, Herm uses that entry and its Agent-managed SSH options. If the name is in use for a different SSH destination, edit the existing entry in the Agent Webapp to match the intended host, user, port and profile.

If your current main gateway is already remote, choose **Use Local and keep this gateway** on its settings. After one restart, Herm opens with Local and the saved remote connection together. You do not need to enter the remote settings again or switch the main mode to open remote chats.

Select a saved connection and open **Manage gateway** to enable, disable, make it main, or remove it. Saving edits to an inactive connection keeps it inactive. **Make main** restarts Herm with that gateway as the main one and keeps the previous main gateway enabled alongside it.

The gateway picker on Activity, Quota, Bots, Kanban, Projects, Automations, Calendar, and Search changes which gateway supplies their Hermes data without disconnecting anything. **All** in Quota and Kanban shows one account list or task board, with a gateway pill on each entry. Remote Activity does not substitute this Mac's Git or GitHub history, and remote Quota does not substitute this Mac's provider accounts. Bot folders and recent selection stay separate per gateway. Mac calendar events and reminders appear only in the local workspace. Remote calendars use their gateway’s tasks and automations. Agent Settings and Office have a gateway picker. Office also has a read-only **All gateways** view. Edits and Office actions stay on the gateway shown. This Mac's source control, file pickers, and system integrations are not remote tools. The Mac messaging-service controls appear only when a local gateway is enabled.

In **Bots → New Group Chat**, select members under their gateway names. The selected gateway hosts the room and supplies at least one bot. Other bots join through Hermes RoomLink and run on their own gateways. Each lending gateway needs to advertise a RoomLink endpoint that the host gateway can reach. If a gateway is missing a RoomLink prerequisite, the member picker names the setup step. For a missing API server, select **Configure API server** in the warning or in **Settings → Gateway** after selecting the connection. Herm enables the authenticated HTTP API on that gateway only and asks separately before starting or restarting its messaging service. Its existing bind address and port stay unchanged. If a join fails after the room is created, **Retry Setup** retries the remaining joins.

Recents, Automations, and session search mix chats from all enabled gateways in newest-first order. Kanban worker transcripts are excluded from the Chats list and unread counts. The gateway pill identifies each row. The Bots list shows the available rosters together in collapsible gateway sections, each with an icon and count. Each gateway's folders stay separate. Use the filter icon beside search to narrow the list to one gateway.

**Show more conversations** reveals ten rows at a time. Herm fetches older
session pages as needed, including over SSH.

Quota, Spend, Bots, and workspace Search show all active gateways by default. Choose a gateway by name to filter, or choose **All** to return to the combined view. Kanban’s All filter shows tasks in one board with gateway labels. Open a task to manage it on its own gateway. **Open chat** in the task details opens its linked session on that gateway. Work Activity, Calendar, Projects, and Automations use a full-width workspace for the selected gateway. A single gateway needs no switcher.

In **Integrations**, choose a gateway before choosing a profile.
Each gateway keeps its own configuration and browsing state. Switching gateways
or leaving a dirty editor through navigation prompts before discarding edits.

When more than one gateway is enabled, **All gateways** in Sessions combines Recents, Projects, pinned conversations and pinned messages. Pinned messages appear directly in **Pinned** and jump to the original message. Choose a gateway to narrow the list and search without switching the open chat. Gateway badges identify the source in the combined list. Use the compose button beside search to start a chat. It asks for a destination in **All gateways** and uses the selected gateway in a filtered list. The compact gateway actions button beside the filter is for refresh and reconnect only. Session activity updates each gateway’s recent chats in the background without switching the open conversation. If a gateway is offline, use the compact retry icon in its sidebar notice. Unread, Needs you, Running, Archived, and bulk mark-read follow the selected gateway filter. The live sections show known activity and disclose unavailable gateways. Each gateway keeps its own split layout, and pop-out windows can stay open across gateways. Remote project chats start in the project's remote directory. The workspace toggle at the far right of the remote chat toolbar opens the inspector with tabs for session data, supported tools, and previews. When SSH is the only gateway, chat files and artifacts come from SSH, and Herm keeps session activity, pins, and project associations separate from the Mac gateway. Drag the divider to resize the inspector in local and remote chats. The live Browser preview scales during the drag and updates its page viewport when you release it. Local and remote chats share the same inspector layout and file tree. The tabs and actions reflect the tools available on each gateway. Files appears when the gateway can list the session folder. Terminal appears on SSH, or on HTTPS when the gateway supports the host terminal. Switching tabs or hiding the inspector leaves the shell running. Closing the Terminal tab ends its shell. The SSH connection and Terminal both accept a pasted `user@host:port` destination. SSH Terminal opens a shell on that gateway's host, in the reported session directory or the remote home if no directory was reported.

To switch gateways, open a chat from its section in **Chats**. Gateway chats use the same **Conversation actions** menu and session rail. Remote chats show the actions and session details their gateway can supply, without including this Mac's Git, GitHub or local plan files.

When a gateway chat has no saved tab choices, its inspector starts empty. Use the **Open a new tab** grid or **+** to open a supported tool. Herm remembers tabs you choose for that chat.

Herm adapts to the saved Gateway mode at launch, so choosing Remote, SSH, or Cloud and restarting is all it takes. Everything Hermes serves follows the backend; features that depend on this Mac's files, Hermes home, or loopback stay local and switch off rather than show this Mac's data as if it were the backend's.

| Feature | Local | Remote, SSH, or Cloud |
|---|---|---|
| Chat, sessions, profiles, configuration, skills, cron, Kanban, messaging platforms | Backend | Backend |
| Attachments (images, PDFs, files) | Sent to the backend | Sent to the backend |
| Runtime info (model, provider, skills, MCP servers, plugins) | Hermes CLI on this Mac | Backend API; the agent name from `SOUL.md` is not shown |
| Hermes Agent updates | Runs `hermes update` here | Run `hermes update` on the remote host |
| Messaging gateway status and restart | This Mac | Manage on the remote host with `hermes gateway` |
| Quota from Hermes-managed Codex logins and `.env` keys | Read from this Mac's Hermes home | Not read; keys pasted into Herm still work |
| Kanban session attribution, delivery questions | Available | Off |
| Agent browser handed to Hermes | Available | Off (the address would point at the remote host); you can still browse |
| `localhost` pages in the Browser tab | This Mac's servers | SSH: forwarded from the remote host on the same port, so the agent's dev server URLs open as printed. Remote URL and Cloud: this Mac's servers |
| iOS Simulator and Android Emulator for the agent | Available | Off; devices run on this Mac, out of the agent's reach |
| Terminals | This Mac | SSH: a shell on the remote host over `ssh`, opened in the project folder (or the remote home). Remote URL and Cloud: this Mac |
| `@` file mentions | Backend (`complete.path`) | Backend (`complete.path`), so they list the remote host's files |
| Projects, Source Control, local previews | This Mac | This Mac only; remote project paths show as unavailable |

Artifact browsing reuses its filtered index and revision groups, and local image
thumbnails decode at bounded sizes. Completed turns refresh only their session's
artifact cache; manual Refresh still rereads the index. Background archive activity
loads independently of core status, and large diff gutters draw from the visible
source rows. Deleting a session also releases its retained browser workspace.

### Integrations workspace

Open **Manage skills** or **Manage MCP servers** from **Settings → Models &
tools** to go directly to that category. Use the gateway and profile selectors
in Integrations to choose which agent’s configuration to manage.

**Integrations** replaces the separate Capabilities and Messaging destinations.
Its categories are Messaging, Skills, Tools, Connectors, Plugins, and MCP servers.
The first visit opens Skills; later visits restore the last category. Search,
selection, discovery scope, and plugin filters stay separate per category in memory.
Only the category preference is persisted; Hermes owns all inventories and settings.

**Automatic Herm integration updates.** After updating Herm, connect to your
local Hermes Agent as usual. Herm automatically refreshes its installed
`herm` integration for rules, tool guards and MCP Apps. Your enabled or
disabled setting stays the same. Herm leaves newer versions, local edits
and copies from other sources alone. Start a new session to load updated
tools. The Canvas inspector works independently.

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

The inventory uses a responsive card grid. Cards group the name, short description,
status, source and available update, with a visible selection contour. Connector
cards and details show the HTTPS logo supplied by the Hermes catalog when it can
be displayed; otherwise they show a known service glyph or the category icon.
Messaging uses platform glyphs. Other entries use their category icon. Image
failures never prevent browsing or invent integration state.

Selecting an entry opens a resizable detail pane beside the grid when the work area
is at least 800pt wide; the library stays active without dimming. Smaller windows
show details with Back navigation. The title and search controls stay stable above
both panes at wide sizes. Pending edits block selection and closing. Details retain
existing management actions, metadata, secure credential fields and messaging
setup. Search, discovery and status filters remain independent per category.

Headers and diagnostic slots remain stable across loading, empty, unavailable, and
stale states. Cards open details; management actions belong to the detail pane. Counts
appear only after reads.

Unsaved forms offer Save and Discard and lock category, profile, search, and item
changes. Navigation away offers Keep editing or Discard changes. Failed saves retain
inputs; blank saved-secret fields preserve their value. Same-scope refresh failures
retain stale inventories and disable actions requiring current data. Superseded reads
cannot replace a newer profile. Pairing and authorization work is cancelled when its
owning context closes. Existing profile-scoped bot/routine repair dialogs are retained.

### Compact workspace controls

Chat and inspector tabs keep their close buttons in a fixed spot. Hover over
a message action or composer tool to highlight it. Message search, suggestions,
and floating tools use the same panel style across the workspace.

Common toolbar actions show their names on hover. Use the clear icon in search
fields to clear the query and keep typing. In Calendar, the reset arrow also
clears the type filter. Document and plan tools float above the preview.

Floating panels expose chat-list collapse/restore and Switch to window; the side navigation omits Expand panel.
Side-attached workspaces use 24pt vertical and 12pt trailing clearance; the navigation
rail owns its leading padding. The top island retains its menu-bar clearance. The sidebar surface fills the side panel’s outer clearance,
so decorative gutters do not surround the navigation and conversation list. Navigation destinations scroll on short displays while
connection and window actions remain reachable. When a desktop chat cannot fit its list,
conversation, and inspector, the list temporarily collapses. Restoring it hides the
inspector if necessary; resizing wider restores the list unless it was manually hidden.
Window title-row drag regions occupy empty space only, outside action and menu targets.

The workspace status bar is off by default. Turn on **Show status bar** in Settings › Status bar
or in the rail’s gear menu under **Status bar**. The bar uses regular-weight labels and
highlights work that needs attention with an amber count badge. It also shows the next
meeting or routine if it starts within 30 minutes. Click the countdown to open the
scheduled item. Calendar events appear when Herm already has Calendar access.
**Gateway resources** is on by default when the status bar is enabled and has its own toggle.
The pill shows peak usage across connected gateways. Hover or click it to see which resource
has the highest current usage. Each gateway has its own section with full-width meters for CPU,
RAM, and storage. The numbers beside RAM and storage show used and total capacity.
Status badges use green for Connected,
amber for stale or unavailable readings, and red for Disconnected.
Amber starts at 80% and red at 95%, with compact badges for High, Near limit, and At limit. The preview
distinguishes unavailable stats from previous readings that are no longer current.
The **Tasks summary** shows Needs you and To plan counts without opening Tasks.
The local counts update in the background and combine with the latest counts from connected gateways.
While the summary is visible, Herm refreshes Tasks and connected local sources every five minutes.
GitHub automatic refresh reads up to 300 matches per search to reduce rate limit use. Manual refresh
can read up to 1,000. When connecting an API token, choose **Use until Herm quits** to keep it in
memory and avoid Keychain prompts for that connection.
Hover over a status item for its own preview. Running work and items ready for review show Bot avatars
when Herm can resolve the Bot’s identity. Running work includes active Bots from other profiles.
Click the attention, held, or running count to keep that preview open.
Click **Activity** or press ⌘J to open the Activity popover. It shows up to two items that need attention,
or one running or recently finished item. Click a linked item to open it, or choose
**Open Activity** for the workspace page. When the bar is hidden, ⌘J opens that page directly.
Quiet hours, reconnects, and a summary when you come back use the same strip. Use **End quiet**
in the bar to resume notifications. End quiet uses the same capsule size as Gateway resources.
Turn on optional shortcuts such as a reachable local dev server, unpushed commits, or a failed
terminal test in Settings › Status bar or by right-clicking
the bar. The rail’s gear menu also opens the same controls under **Status bar**, with changes
applying across open windows. The chat’s
model picker shows the selected model.

### Pinned navigation destinations

The side rail keeps Chats and pinned destinations visible. Bots starts pinned directly below Chats with a two-eyed robot icon,
followed by Automation, Calendar, and Tasks. Saved rail arrangements stay unchanged.
Bots, Kanban, and GitHub are available in the **…** menu. The Bots shortcut and existing Bots pins open the bot chats page.
Each destination has a separate pin button. Opening a destination closes the menu, and pinning keeps it open. Right-click a pinned
icon to unpin it. Pins persist locally and are shared by floating and window mode.
Existing visibility settings still hide disabled destinations without erasing their pins.
The menu indicates an active unpinned destination, and Settings update badges remain
visible through More. Connection and window-switch actions stay directly accessible.

### Settings organization

- **Updates** groups Herm and Hermes Agent under Software updates, followed by Agent compatibility.
- **Quick updates:** Open **Updates** from the rail’s gear menu to see installed and available versions, download and install Herm, or confirm a Hermes Agent update without opening Settings.
  The Hermes Agent section aligns installed and latest versions side by side, with release notes beside the update status.
- **Other Herm builds:** Quick Updates and Settings → Updates both show the current build and offer **Download** for the other channel. Dev and Stable offer the latest Nightly from `main`, and Nightly offers the latest Stable. Each option shows its version or commit and last update date when available. The verified DMG goes to Downloads without installing or changing your current build.
  In Quick Updates, hover over the shortened timestamp for the full date and time.
- **Updates → Herm changelog** shows offline release highlights. Choose a version to read what changed or open its full release notes on GitHub.
- **General:** startup, global keyboard shortcuts, keep-awake behavior, and app restart.
- **Gateway:** backend connections and the local messaging gateway service.
- **Chat:** autocorrect, suggested follow-ups, visual replies, reply summaries, session naming, quota display, personality, and attachments.
- **Appearance** includes themes, density, bot looks and gestures, notch style, and the companion.
- **Notifications:** completion and repository alerts.
- **Privacy & safety:** screen-sharing privacy, window capture, Spotlight indexing, approvals, and checkpoints.
- **Providers** manages accounts, credentials and rotation. **Models & tools** holds defaults and links to skills and MCP servers. **Subagents** controls delegation routes and limits.
- **Files & terminal** includes execution backends reported by the gateway, output limits and, when available, Hermes Desktop’s project discovery folders and exclusions. Discovery settings affect the next scan in Hermes Desktop. Herm’s project list stays unchanged.
- **Memory & Context** controls memory and compression. **Advanced** covers agent limits and retries. **Voice** groups speech input, output and call settings.
- **Browser** controls browser access. **Passwords & Logins** manages saved logins. **Integrations** covers connected services and permissions.
- **Status bar** controls the workspace footer. **Active session** shows session controls and context. **Diagnostics** shows health and storage.

### Native macOS integration

- **Answer from the banner.** Approval notifications have **Approve once** and **Deny** buttons. Clarification notifications have an inline **Reply** field (single-question clarifications only). Stale requests are ignored. Clicking the banner body opens Herm.
- **Touch ID for broad approvals** (Settings → Privacy & safety, off by default). Requires Touch ID or your password before "always" or "session" approvals, from the banner or in the app. If authentication is unavailable, the approval is not sent.
- **Explain approvals with Apple Intelligence** (Settings → Privacy & safety, off by default). See [Apple Intelligence](#apple-intelligence).
- **Send to Herm service.** Select text in any app, then choose **Services → Send to Herm**. The text is added to the composer as a draft and is never sent automatically.
- **Shortcuts and Siri.** The **Ask Herm** App Intent (and an **Open Herm** phrase) stages text in the composer from Shortcuts or Spotlight. It never sends on its own. Start Project Session creates a session in a local project and keeps any prompt in the composer. Create Kanban Task and Answer Approval ask for confirmation. Get Herm Agent Status reports running agents, active sessions, and pending approvals observed in Herm.
- **Summarize replies with Apple Intelligence** (Settings → Chat, off by default). See [Apple Intelligence](#apple-intelligence).
- **Name new sessions with Apple Intelligence** (Settings → Chat, on by default). See [Apple Intelligence](#apple-intelligence).
- **Translate a reply.** In the notch reply view, **More → Translate reply** opens Apple's Translation sheet. Translation runs on your Mac once a language is downloaded. Needs macOS 15 or later.
- **Trackpad haptics.** On a Force Touch trackpad, Herm can provide drag alignment feedback and a cue for completions or approvals when the pointer is over the notch or floating workspace. Turn it off in Settings → Chat → Typing.
- **Native typing assistance.** Chat composers use macOS autocorrect and spell checking, with an immediate toggle in Settings → Chat → Typing. See [Chat composer](#chat-composer).
- **Spotlight search of sessions** (Settings → Privacy & safety, off by default). Session titles and short previews go into Spotlight's index on this Mac, and choosing a result opens that session. Turning it off removes them.
- **Dock badge and ring.** While the workspace window is open, the Dock icon badges the number of requests waiting on you and shows a ring while an agent works.
- **Text from images.** Right-click an attached image and choose **Add Text from Image to Message** to read its text into the draft. This uses Apple's Vision text recognition on your Mac, not Apple Intelligence. The image stays attached.
- **Hide from screen sharing** (Settings → Privacy & safety). Excludes the notch and Herm windows from screen sharing and screenshots.
- **Keep Mac awake while working.** Prevents idle system sleep only while an agent session is running.

App Intents metadata is generated by `Scripts/appintents.sh` during `package-app.sh` and `run-debug-app.sh`, so no Xcode project is needed. Shortcuts discovery depends on macOS indexing the bundle, so run the packaged or debug app bundle rather than `swift run`.

### Apple Intelligence

Herm uses Apple's on-device language model (the Foundation Models framework) for automation workflow outlines, Activity summaries, optional approval explanations and reply summaries, automatic titles for untitled sessions, and suggested follow-ups. Everything else in Herm, including the agent itself, works without it.

Generated summaries carry an Apple Intelligence badge with the info icon centered beside the label.

![A notch reply summary labeled Generated by Apple Intelligence](docs/media/notch-top-summary.webp)

| Feature | What the model receives | What you see |
|---|---|---|
| **Activity summary** | Counts and bounded title samples from the selected day, week, or month; no transcripts or tool output. | A short Markdown overview and 2–3 bullets below the calendar, with bottom spacing from the window edge, labeled “Generated by Apple Intelligence,” with a tooltip explaining that it runs locally and can be inaccurate. Weeks crossing a month boundary include only the loaded month. |
| **Explain approvals** | The approval's title and its first 800 characters of detail, for approval banners and voice prompts that need an explanation. | The banner keeps the original text and adds a labeled explanation. Voice reads a short explanation locally. Say “Yes, I allow it” for one-time approval. The exact action and scope stay in chat. |
| **Summarize replies** | The first 3,000 characters of a finished reply longer than 200 characters, for the notch's "Latest update". | A one-line summary, titled "Latest update · Apple Intelligence summary". The full reply is unchanged in the chat. |
| **Name new sessions** | Short excerpts from the first request and reply. For a slash command, the model sees the task instead of the command name. | A short title about the work, saved to Hermes so other apps show it too. Herm names untitled chats and can improve an automatic title that just describes the command. Existing meaningful titles and manual renames are kept. |
| **Suggest follow-ups** | Bounded excerpts from up to eight recent messages, with more room for the latest reply’s conclusion. | One optional follow-up in the empty composer. On by default. The **Tab** pill shows how to insert it as a draft. Copied transcript text is rejected. The normal placeholder stays when there is no suggestion. |

- **Requirements.** macOS 26 or later, a Mac that supports Apple Intelligence, and Apple Intelligence turned on in System Settings. Settings shows whether it is available on your Mac, and the toggles say so when it isn't.
- **Privacy.** The model runs locally. Summary and follow-up inputs stay on this Mac. Suggestions are not sent to Hermes unless you submit them as messages. Generated session titles are saved to Hermes, as described above.
- **Labeled.** Activity and notch summaries share a compact, content-width badge with an orange icon and neutral text. The same component explains automatic titles and Apple Intelligence settings. System approval notifications carry a text attribution and accuracy notice. Session title help explains automatic naming. Generated text can be inaccurate.
- **Safe fallback.** If the model is unavailable or takes too long (4 seconds for approvals and titles, 6 for replies, 15 for Activity), existing features retain their original text; Activity shows an unavailable message with retry after a failed generation.
- **Treat it as a hint.** The model can be wrong. Read the original approval before allowing anything, and note that it is instructed to ignore any instructions inside the request.
- **Other native Mac features.** Composer autocorrect uses macOS spelling services, "Add Text from Image to Message" uses Apple's Vision text recognition, and Touch ID uses the system authentication prompt. These work independently of Apple Intelligence.

### Automations and quota

Confirmed automation runs show Starting immediately, then Running only when Hermes reports an active execution. The selected automation refreshes its status and history automatically; uncertain submissions require review before another run.

- **Automations**: view, create, edit, pause, resume, run, and remove Hermes cron jobs. The schedule table defaults to Everyone on the selected gateway. Filter by Main agent, All bots, or a specific owner; search by owner, name, or job ID. Select a schedule to open a resizable right panel with details and run history. **View workflow** maps the schedule, request and delivery. Apple Intelligence can outline steps and an explicit yes/no branch on this Mac. If no verified outline is available, Herm shows steps directly from the instructions and keeps ambiguous requests together. **Last run** shows recorded data, not inferred steps. Short history marks include unconfirmed runs and do not imply success. Violet schedule accents complement green successes, amber warnings, and red failures, with theme-aware colors in every skin. Creation and editing include delivery, working directory, and model/provider overrides. Run history uses Hermes-recorded session identities; agent reports and script-only output previews stay attached to their owning job and profile. Failed reads and rejected changes remain visible.
- The Quota page, chat composer, and notch Quota tab share one quota inventory, including provider names, readings, and reset times. The composer uses the active provider’s short window when available, then another specific window, then overall quota. For pooled accounts, compact session readings use the account marked Active by Hermes; if its reading is unavailable, they do not substitute another account. Session model responses do not supply a separate quota reading.
- **Quota**: remaining allowance for Codex, OpenCode Go, GLM Coding Plan, Claude, and Antigravity. In **All gateways**, compare remaining quota and reset times in aligned account rows. Wide windows show forecasts and daily budgets beside the meters. In narrow windows, readings move below the account name. Choose **Manage** to open the account’s gateway. Its toolbar keeps the last update time visible and offers Refresh, Sync peak hours, and Add account. Controls stack in narrow windows. The toolbar’s options menu contains **Show in sidebar**, **Quota in chat**, **Auto-refresh**, and **Account rotation**. In Account rotation, choose a strategy per provider and hover its picker for an explanation. **Show in sidebar**, **Show quota beside the composer**, and **Quota drop banner** are on by default and can be toggled independently. The sidebar pins provider icons for reported limits and credit balances above Connection. Percentage windows have rings, and a short tick marks the daily budget when available. An accent dot marks the account Hermes is using. Hover an icon to see quota or credit details. Drag icons to reorder them and their matching Quota cards. The Add account dialog keeps provider names readable, shows readable sign-in instructions in a stable layout, and offers Done after Hermes confirms success.
  When enabled, the composer’s quota control opens the provider list in regular and group chats. A regular chat shows its provider icon inside a compact quota ring. The arc turns amber at 20% remaining and red at 10% remaining. The tooltip and VoiceOver label include the exact percentage.
  The Quota page and sidebar hover popover show an orange warning with the amount over today's estimated budget when usage passes the daily marker.
- To disconnect a local provider, select its Hermes profile and open **Settings → Providers**. Remote Quota cards also offer **Disconnect** when the reading belongs to the selected profile, including over SSH. If you change the gateway or profile after opening Disconnect, reopen it to confirm. Herm clears the affected readings after Hermes confirms the disconnect. Use **Remove Saved Quota Key** to remove a separate key saved in Herm on this Mac.
- On a local backend, Quota can use keys from Herm’s launch environment for DeepSeek, OpenRouter, OpenCode Go, GLM, and Moonshot. OpenCode Go and GLM also support local account files. These fallbacks are read-only and appear as **Quota only**. Moonshot balances require an international platform key. Herm skips Kimi Code plan keys when choosing a balance credential.
- With a remote backend, Herm shows quota reported by Hermes and, when the backend permits the supported usage command, OpenRouter credits. Claude Code and Antigravity readings remain local to this Mac. Backend device sign-in requires an advertised device-code flow; otherwise sign in on the backend host. Recorded Spend is not a remaining balance.
- **Herm updates**: the installed app checks [GitHub Releases](https://github.com/chryzxc/herm/releases) at startup, every hour, and when Herm becomes active or Settings opens (at most once per 15 minutes), with a badge on the Settings rail icon and its menu row when an update is available. Stable builds check stable releases; nightly builds also check the rolling nightly by commit. In **Settings → Updates**, supported builds can **Download**, then **Install and restart**; Herm waits for the current turn to finish and rolls back if the swap or relaunch fails. In-app installation verifies the SHA-256 checksum and, for ad-hoc builds, a detached Ed25519 signature against the public key built into Herm. Developer ID builds continue to require the same Apple publisher. Install the first version with signing-key support manually once; subsequent signed stable and nightly updates install in-app. Copies Herm cannot write to still require manual installation. The release-page button stays available for recovery. Ad-hoc updates do not provide notarization or a stable macOS privacy identity, so macOS can ask for permissions again. The top toolbar shows a violet **Dev** pill for development builds or a blue **Nightly** pill for nightly builds; stable releases show no build pill. Settings uses the same label and includes the short commit when supplied.
- **Hermes updates**: runs `hermes update` only after you confirm. Settings shows the current activity and elapsed time; expand Output to inspect the streamed log. It never updates automatically.

Automation uses consistent compact actions, quieter two-line schedule titles,
and an inset run summary. Select a run in History to see its output.
Close the output to return to the schedule details and history.
The inspector shows readable, selectable script output with Copy and Close actions;
agent reports retain Markdown formatting and technical run details are expandable. Create and edit sheets share schedule explanations
and delivery/execution settings.

## Requirements

- macOS 14 or later (built and tested on Apple Silicon)
- Swift 6 toolchain (Xcode 16 or later)
- [Hermes Agent](https://github.com/NousResearch/hermes-agent) installed, with the `hermes` executable on your `PATH`
- Optional: Google Chrome, Brave, Edge or Chromium, for the agentic browser
- Optional: Xcode with iOS runtimes and `idb-companion`, or the Android SDK Emulator with an AVD, plus the [simulator bridge](docs/direct-simulators.md), for simulator tabs
- Optional: the [GitHub CLI](https://cli.github.com/), signed in, for pull requests and issues
- Optional: macOS 26 or later with Apple Intelligence supported, enabled, and available, for on-device summaries and session naming. Composer autocorrect works without it.

## Getting started

1. **Install Hermes Agent** by following the [Hermes setup guide](https://github.com/NousResearch/hermes-agent), then check that `hermes` runs in your terminal.
2. **Clone Herm and run it:**

   ```sh
   git clone https://github.com/chryzxc/herm.git
   cd herm
   swift run
   ```

3. **Find the notch** on the edge of your screen. Hover over it, click it, or double-tap ⌘ to open the workspace.

The notch appears while Herm loads local workspace preferences and activity archives.
If workspace preferences cannot be read or decoded, Herm leaves the original file untouched;
changes to that workspace are temporary until it can be loaded again. On normal quit,
Herm waits up to one second for pending workspace saves, without guaranteeing disk completion.
Clicking it or using the workspace shortcut during launch opens the workspace as soon as it is ready.
On first opening the workspace, a loading screen covers the panes until
the first session rows, an empty list, or a connection error is available. Older
sessions continue to load in the background. The mint period hops onto the H, presses its crossbar, and springs home above “Opening workspace…”. Reduce Motion keeps the mark still.

To build and open the signed debug app bundle with its icon, run:

```sh
Scripts/run-debug-app.sh
```

The debug launcher refreshes the Desktop plugin host before building the app when
the host’s sources change. Building the host requires Bun and the Hermes Desktop
checkout’s installed dependencies.

> [!NOTE]
> Any DMGs in `dist/` are local developer builds. They're ad-hoc signed and not notarized, so macOS Gatekeeper will warn you about them.

### First launch

Herm opens a four-step welcome guide on first launch. Connection status and
recovery actions are grouped together, with a fixed navigation footer and a compact
layout that stays readable when resized. It checks the configured Hermes connection,
offers an adaptive bot grid with Refresh and Create bot actions, previews notch
preferences and a clickable skin gallery, and explains optional Apple Intelligence
features. Herm keeps using your current Hermes configuration. Bot creation, plugin enablement, and
saved faces are explicit Hermes changes; notch and skin choices are local.
Session titles generated on-device are saved back to Hermes. The bot step includes a required Hermes Bots section with explicit plugin
enablement and verified status before Continue becomes available. Built-in Hermes
bot support satisfies this requirement. Orange information banners explain on-device assistance; default bot profiles have a visible pill.

Close the guide to resume next launch, or choose **Set up later** to dismiss it.
Reopen it at **Settings → General → Set up Herm**. Missing runtimes and unavailable
plugin contracts show recovery guidance; setup never installs or resets Hermes.

## How it works

```text
 notch / workspace ─SwiftUI─► Herm services ─WebSocket /api/ws─► local Hermes gateway
                                    │                             (loopback-only, authenticated)
                                    └── Hermes CLI (kanban, cron, update), when supported
```

- **Backend connection.** Local mode attaches to a verified running Hermes Agent gateway when one is available and uses a private loopback backend when discovery allows it. Gateway settings can instead select a remote or Cloud backend, or an SSH tunnel. HTTP and WebSocket requests follow the same selected gateway.
- **Hermes stays in charge.** Sessions, models, skills, profiles, MCP servers, and cron jobs are owned by Hermes. Herm keeps local UI state such as preferences, queued drafts, and file-review notes; it does not maintain a second agent session database.
- **Features turn off safely.** Herm checks each optional feature against the installed Hermes version when it runs. If a check fails, that feature stays unavailable. Herm never guesses support from a version number.

For more detail, see [ARCHITECTURE.md](ARCHITECTURE.md).

## Privacy

- The private Local gateway only accepts connections from your machine and requires authentication. Remote and Cloud modes send agent requests to the configured backend; SSH forwards them through the selected host.
- Hermes owns agent configuration and memory. Herm keeps local UI state, including queued drafts and file-review notes.
- Optional Apple Intelligence summaries, approval explanations, and session titles use Apple's system model locally. Summary inputs stay on this Mac; generated titles are saved to the selected Hermes backend.
- **No telemetry.**
- Provider keys for OpenCode Go and GLM are saved in a local config file that only your user account can read. Antigravity quota is read from its local language server without credentials.
- **Local-first does not mean every request stays offline.** Hermes may send prompts, attachments, or audio to the model and voice providers you configure; supported quota checks also contact provider services. The local gateway connection is separate from those provider requests.

## Current limitations

- Herm accepts up to 50 MiB of attachments per message. Images and PDFs are limited to 25 MiB each and composer file contexts to 8 MiB each. If a file is too large, remove it from the draft or choose a smaller file.
- If GitHub search is incomplete or unavailable, the work calendar keeps the last known pull requests for that month. Retry the refresh to update them.
- If workspace changes cannot be saved, choose **Retry Save** before quitting. The warning clears once the latest changes are saved.

Herm doesn't yet support everything Hermes can do. Some features require additional frontend work or stable runtime support; others are deliberately left out for now:

- Custom generated surfaces use the supported `herm-ui` format. Written chats use ordinary Markdown, while generated voice previews can be disabled in Settings → Chat → Replies. Connected native records are limited to registered readers and existing actions; MCP App views run offline and cannot call tools or send messages; Hermes inline widgets run offline and can only send chat prompts; A2UI and connected HTML apps are not included.
- Directly invoking arbitrary third-party MCP tools from Herm (catalog/setup, credentials, authorization, connection tests and removal are available through supported Hermes lifecycle methods)
- Structured cron report contracts and more detailed diagnostics (recorded chat-backed run output can already be read)
- A provider-independent, full-duplex realtime audio transport (continuous Voice mode is available through Hermes' transcription and speech pipeline)
- Native Mail and Messages clients and a Calendar page editor
- Force-pushing and dispatching GitHub workflows; native conflict editing
- With a remote backend: browsing remote project files and git, reconnecting a dropped SSH tunnel automatically, and a different backend per profile (see [Local vs. remote backends](#local-vs-remote-backends))

Project management and bot **@mention autocomplete** are already implemented; runtime-dependent features remain unavailable on installations that do not expose their required methods. The remaining limitations are not a promise of future feature parity. The feature descriptions above reflect the current frontend.

## Development

Window toolbar icons remain clickable without dragging the window; drag the blank title row to move it.

Forward to Bot restores your unsent note when you reopen it for the same message and bot.
A successful send clears the submitted note and closes the popover. Failures keep the note and show an error for retry.

```sh
make build    # build
make test     # run the test suite
make guard    # fast strict lint, color, and conflict/whitespace checks
make check    # everything CI runs
```

Local Makefile builds, the debug launcher, and the packaging script default to
four concurrent build jobs. Set `HERM_BUILD_JOBS=2 make build` to use fewer jobs.
The same environment variable works with `make run` and `make package`.
Fewer jobs can lengthen a clean build, and release optimization can still
use multiple threads within a single job.
CI uses the toolchain default unless you set `HERM_BUILD_JOBS` explicitly.

CI runs on every pull request and on every push to `main`.
Run `make guard` before review and `make format` to fix mechanical Swift
formatting. The shared formatter uses four-space indentation; lint findings
fail CI. See [Contributing](CONTRIBUTING.md) for the focused development loop.

Local attachment previews decode off the UI thread and reuse bounded thumbnails;
attachment uploads also prepare file data in the background. Explorer syntax
scanning, review diffs and saves, and notch delivery-file polling also run in the
background. Explorer search cancels superseded work, and restoring expanded folders
reuses complete listings from the initial scan. Local and remote terminal output
uses a shared queue that yields between slices and gives each shell a turn during bursts.
Tool activity from concurrent sessions updates the edge dock independently of
the open workspace, so background tool bursts do not rebuild the conversation.

| Document | Purpose |
|---|---|
| [DESIGN.md](DESIGN.md) | The reference for UI behavior and styling |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the code is structured |
| [STANDARDS.md](STANDARDS.md) | Coding standards |
| [Chat scroll verification](docs/chat-performance.md) | Production-path regressions and opt-in Release benchmarks |
| [AGENTS.md](AGENTS.md) | Guidance for AI-assisted contributions |
| [Interactive controls](docs/interactive-controls.md) | Clickable-text audit, shared treatments, and verification scope |

Text buttons now share one sizing system across Herm. Ordinary actions use 28pt,
modal footers 36pt, and approval decisions 44pt. Primary and secondary actions in
a group keep matching heights, including pending and disabled states. The
[button sizing contract](docs/button-sizing.md) is checked by `make guard`.
Gateway test/save/restart, connection sign-in, companion settings, bot editor,
and quota sync actions also use these shared metrics, including legacy action
groups that previously rendered smaller buttons.

### Browser release acceptance

At the next manual release test, reserve a quiet window with no active Herm agents.
Launch two successive ad-hoc builds with `HERM_CODESIGN_IDENTITY=-`, checking
existing sign-ins, reopening profiles, and switching between profiles on each build.
Herm must not request its former browser Keychain item. Verify that Sign Out of All
Sites clears open browsers and a profile reopened after sign-out. Gateway credential
prompts and Gatekeeper remain separate from this browser check.

### Debug builds and macOS permission identity

The debug launcher and packaging script accept `HERM_CODESIGN_IDENTITY`, passed
as one quoted argument to `codesign`. Set it to the name or SHA-1 fingerprint of
a valid code-signing certificate listed by `security find-identity -v -p codesigning`.
Use the same certificate for successive builds. When the variable is unset, the
debug launcher prefers a valid `Herm Development` identity, then an
`Apple Development` identity from Xcode’s Settings → Accounts → Manage Certificates.
If no valid identity is available, the launcher uses ad-hoc signing and prints a
warning. An explicitly configured identity still stops the script if it fails
signing or verification.

The designated requirement for an ad-hoc build is tied to the code hash, so an enabled Herm entry in
System Settings can refer to a previous build. This affects Screen Recording and
Accessibility independently for features that use these permissions. Direct simulator
tabs do not use these macOS grants.

For a stale grant, finish active work and quit Herm, remove the old Herm entry in
the affected Privacy & Security pane, then add the current Herm.app and enable it.
Reopen that same app and retry. The debug bundle lives under
`.build/debug-cache/scratch/arm64-apple-macosx/debug/Herm.app` on Apple Silicon;
use the actual bundle produced by the launcher if the build path differs.
Ad-hoc rebuilds can require this again. Configuring a stable certificate prevents
the code-hash identity from changing on each rebuild; it does not grant permissions
or remove the need for initial user consent.

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Two rules matter most:

1. **Herm is only a frontend.** Build on the RPCs, events, and CLI commands Hermes already provides. Don't add a second source of truth.
2. **Keep this README accurate.** Any change that users will notice should update the matching section here. Label unfinished work as planned, and never describe mock data as a working feature.

## FAQ

**How is this different from Hermes Agent Desktop?**
Hermes Agent Desktop is the official, cross-platform desktop app. Herm is an unofficial, native macOS companion centered on the notch: monitor work and quota, send a quick message, speak with an agent, and inspect results when needed. Many underlying capabilities overlap; Herm's difference is its interaction model and Mac-specific presentation, not a claim that every feature is exclusive. You can use both at the same time. See [Why Herm](#why-herm).

**Does it run the agent’s AI model itself?**
No. Agent models and providers are configured in Hermes. Optional Apple Intelligence summaries and session naming use Apple's on-device system model; see [Apple Intelligence](#apple-intelligence).

**Which AI providers work?**
Any provider Hermes supports. The quota view also tracks Codex, OpenCode Go, GLM Coding Plan, Claude, and Antigravity.

**Why doesn't it have feature X from Hermes?**
Herm doesn't have every Hermes feature yet, and each feature is added only once Hermes provides a stable interface for it. Please open an issue if there's something you'd like to see.

**Is my data sent anywhere?**
Herm has no telemetry. It connects to a local Hermes gateway by default; Gateway settings can select a remote, SSH, or Cloud backend. Hermes can send your prompts, attachments, and audio to configured providers, and quota checks can contact provider services. See [Privacy](#privacy).

**Does it cost anything?**
Herm is free. You use your own Hermes install and provider accounts.

## Acknowledgements

- [Hermes Agent](https://github.com/NousResearch/hermes-agent) by Nous Research, which does all the agent work
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), used for the embedded terminal

## Disclaimer

Herm is an unofficial, community-built app. It is not affiliated with or endorsed by Nous Research. "Hermes" and "Hermes Agent" are the names of their project.

## License

[MIT](LICENSE) © 2026 Christian Rey Villablanca

The MIT license covers the code, not the Herm name or icon. Forks and redistributed builds are welcome, but please give them a different name and icon so people can tell them apart from official Herm releases.

If Herm is useful to you, consider [sponsoring its development](https://github.com/sponsors/chryzxc).


### Generative visualization refinements

Native generated charts use the shared categorical palette, unit-aware legends,
and distinct line/point symbols. A row picker supports keyboard inspection and
shares selection with the dataset table. Version-2 chart payloads now accept
`area` (one series) and `point` alongside `bar` and `line`; categories retain
supplied row order. Area charts do not imply a forecast or combine unrelated series.
Metrics emphasize values with small identity-colored markers. Comparisons retain
a visible selection outline, timelines use connected markers, and checklists show
the count of local selections, never an execution/completion claim. Tree branches
retain their supplied values when expandable. All colors follow Herm's shared
palette across all skins.

Streaming visual replies keep their pending content mounted while appended chunks
are parsed. One leading-aligned loading row reserves the spinner's size; parsing
does not alternate labels or remove preceding prose. Replaced content and different
message/session identities invalidate the retained presentation.

Generated charts reserve space for horizontal scrollbars and separate the plot,
wrapping legend, inspection control, and selected values with consistent gaps.
Dense chart labels remain inside the scroll viewport. Tables, code, commands,
graphs, and image comparisons include trailing/bottom clearance for scrollbars.

Compact stateful icons (session rail visibility, sidebar destination pins, session
pins, and message pins) use filled icons when active and outline icons when
inactive, without persistent boxes or borders. All Phosphor icons include both
weights so this distinction works across skins. Pin labels describe the available action.

The simulator plugin now supports direct agent navigation through
`herm_simulator_interact`: capture, inspect, tap, swipe, device buttons, and
navigation keys against the exact launched device. The existing simulator tab
shows the device live. Herm ships the [plugin](Sources/Herm/Resources/HermesPlugins/herm-simulator/README.md)
and installs or updates it, with the device bridge, when it connects to Hermes Agent on this Mac. Start a
new Hermes session to expose the tool. Desktop computer use is not required.

Generated HTML defaults inherit the selected skin's font family, light/dark control
appearance, and motion preference, with font and corner-radius CSS variables for
authored controls. Open-layout skins keep generated native toolbar backgrounds clear.
HTML artwork with explicitly authored styles may override defaults; theme variables
remain the supported way to match Herm. Switching skins reloads an open HTML preview
and resets its interactive inputs.

Settings → Density offers Default and Compact. Compact tightens density-aware margins and padding across workspace and floating presentations without reducing text size. Previously saved Small scales open as Compact; Large and Larger open as Default.

The desktop chat list and inspector crossfade into their new layout. Switching directly between single panes slides toward the pane being opened. During a divider drag, the divider follows the pointer and the sidebar and conversation reflow as you move it.

Expand/collapse keeps the current workspace mounted: chat-list and inspector
switches, shared list/detail layouts, and shared disclosure sections preserve
local view state when reopened. This retention lasts for the mounted workspace;
it does not add restoration of live UI state across an app restart.

### File and credential safety

Removing or sending a selected image preserves its original file, including images
in the system temporary folder. Herm cleans up only its own pasted/captured copies.
Repository staging works from project subfolders. Editor saves reject changed disk
contents and keep text typed while a save is pending. Failed Git reads show an
unavailable state, and unreadable `.gitignore` files are preserved.

Git commands have a two-minute deadline, cancellation, and bounded output. Explorer
reads are bounded before loading file data. Browser annotations require real input;
page-generated clicks cannot attach content. Android diagnostics use the same SDK
resolver as device discovery, including tools found on PATH.

Gateway credentials use native Keychain access off the UI thread. The first access
may request macOS consent to replace legacy helper authorization; ad-hoc rebuilds
can require renewed consent. Browser sign-ins use the browser's native per-profile
stores and never access Herm's former browser Keychain item. Browser sign-out saves
only a reset identifier, waits for pending cookie transfers, and reports failures
instead of claiming that uncleared sign-ins were removed.

User-message bubbles follow the selected text size, including when it changes while a chat is open. Short prompts hug their text from the first layout, without briefly stretching across the chat.
Wrapped prompts grow their bubbles to fit every line when the chat pane resizes.

Generated HTML previews inherit the selected text size and update without resetting interactive inputs; authored styles may override the default.

The model chip shows the provider mark, current thinking effort, and a lightning icon when Fast is enabled. Its picker groups models by provider, marks the active model with a check inside a matching circle, offers catalog search, and includes thinking effort and fast controls alongside model selection, with the selected effort marked by a check. The speed switch responds immediately while Hermes confirms the change; the icon reflects the confirmed setting. The picker stays open while changing models or refreshing the catalog.

Within each provider, model names appear in descending natural order, including in search results and the model editor. This is name order, not a verified release-date order.

Automation opens with a searchable schedule overview; select a schedule to inspect its history, configuration, and run output.

The windowed session list offers Back and Forward buttons (⌘[ and ⌘]) for revisiting recent workspace destinations.

History controls follow the visible page header, including collapsed lists. Model switches keep effort choices visible while refreshing and restore the previous model if Hermes rejects the change. Group chats use the conversation's reading width, and automation delivery choices show bot avatars where available.

### Hermes compatibility tracker

**Settings → Updates → Compatibility** checks public Hermes Agent contracts against
this Herm build’s reviewed upstream snapshot. It lists known integration work,
changed or removed contracts Herm uses, and newly added API feature candidates.
The installed CLI version is shown separately; it is not proof of the running
backend’s version or compatibility. Reopen the tracker to refresh after six hours,
or use **Check upstream** at any time. Failed checks retain the last successful
result with an explicit stale message. Nothing updates or restarts automatically.

The **Hermes compatibility tracker** GitHub Actions workflow also runs daily and
on demand, publishing a checklist in its run summary and a downloadable Markdown
artifact. See [the maintainer workflow](docs/hermes-compatibility.md) for coverage,
local checks, and advancing the reviewed baseline after fixes and tests.

GitHub navigation uses a compact toolbar switcher for pull requests, issues, and repositories, leaving more room for browsing and details.
Discussion comments reuse prepared HTML conversions when scrolling back through a thread.

Settings → Models & tools groups model defaults, execution limits, skills, MCP servers, and command permissions into separate sections. Model controls follow the workspace density setting.
# Pointer behavior

Herm's browser reflects webpage cursors for links, controls, text, and editable fields. Markdown links use a pointing hand, and draggable provider and Kanban items use grab cursors.

The chat composer shows goal, loop, and heartbeat status when the connected Hermes session exposes it. Expand a row to inspect its details; unavailable or stale state is labeled. Small icons on each row pause or resume it, clear a goal or heartbeat, or stop a loop.
