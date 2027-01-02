# Herm — Native macOS app for Hermes Agent

[![CI](https://github.com/chryzxc/herm/actions/workflows/ci.yml/badge.svg)](https://github.com/chryzxc/herm/actions/workflows/ci.yml)
[![Stable release](https://img.shields.io/github/v/release/chryzxc/herm)](https://github.com/chryzxc/herm/releases/latest)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-1f6feb)](#getting-started)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138)](#development)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**Herm is an open-source desktop client for [Hermes Agent](https://github.com/NousResearch/hermes-agent) on Mac.** Start a chat by voice or text from the menu bar, then return to your work. The notch shows you when an agent needs approval or has a result to review.

Built with SwiftUI, Herm gives you a native GUI for local and remote agents. [Compare chats side by side](#chats-and-inspector-tabs), [review GitHub pull requests](#github) or [schedule recurring tasks](#tasks-calendar-and-automation) from the same workspace.

[Download for Mac](https://github.com/chryzxc/herm/releases/latest) · [Nightly build](https://github.com/chryzxc/herm/releases/tag/nightly) · [User guide](docs/guide.md) · [All 26 skins](docs/skins.md)

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/media/skins/glass.webp">
  <img src="docs/media/workspace-glass-dark.webp" alt="Herm on macOS showing Hermes Agent chats in the sidebar, an offline map comparison and two parallel workers in Timeline">
</picture>

[Dark Glass](docs/media/workspace-glass-dark.webp) · [Light Glass](docs/media/skins/glass.webp) · [Explore the workspace](docs/workspace.md)

*The screenshots use fictional sessions and sample data. This tour follows the development build. Stable releases and earlier recordings may look different.*

<a id="getting-started"></a>

## Install Herm for Hermes Agent on macOS

1. On **macOS 14 or later**, [install Hermes Agent](https://github.com/NousResearch/hermes-agent) and check that `hermes` runs in Terminal for a local setup.
2. Download **Herm.dmg** from [Releases](https://github.com/chryzxc/herm/releases/latest), open it and drag Herm into Applications.
3. Open Herm and follow the welcome guide to check your connection, choose a bot and customize the notch. To connect another backend, open **Settings → Gateway → Add gateway**. [Compare local, remote, SSH and Cloud connections](docs/guide.md#local-vs-remote-backends).

Before you send the first message in a new chat, choose its bot above the composer. With several gateways connected, you can choose the gateway there too. Your text and attachments move with it.

After a restart, Herm shows when it’s connecting to Hermes Agent, waiting for the local gateway to start, or loading chats. If the connection fails or startup takes longer than 45 seconds, the workspace opens so you can check **Settings → Gateway**.

Open **Settings → Updates** to check Herm and Hermes Agent separately. Settings and the Updates popover highlight **Current build**. Nightly updates show the installed and available commits even when the version stays the same. Hover over the small line below for details about the other channel. Its download icon saves the DMG without changing the running app.

Double-tap **⌘** to open or close the workspace. Press **⌥ Space** for a quick message or **⌥ ⇧ Space** to talk. Change shortcuts in **Settings → General**.

Herm keeps visible workspace and notch animations moving on battery and while you resize panes. It requests fewer frames in Low Power Mode and when another app has focus. Animation timing and agent work stay independent of the frame rate. Hiding the Office scene or status bar pauses their music or simulator checks. Playback and running simulators continue.

## Follow work across chats, plans and files

**Trace a conversation**

In **Artifacts**, choose **Open Map**. Pan across branches, zoom in on a result or use the minimap to find your way back. Solid links come from recorded work. Dashed links are connections you draw.

![Conversation branches with a selected output and a minimap](docs/media/artifact-map.webp)

**Compare two moments**

In **Find a message**, open **Time Machine** and choose **Compare from here**. Drag the playhead or use the arrow keys. Follow the same column across chat, agents, tools, files and outputs. Scrubbing never runs a command.

![Time Machine comparing two replies across five tracks](docs/media/time-machine.webp)

**Go from a file to a changed line**

Select a file by change volume, then use the ruler beside the diff to jump between edits.

![Change volume beside the selected patch and its overview ruler](docs/media/change-map.webp)

<details>
<summary>More examples: planning, research, chat and browser review</summary>

![Roadmap with scheduling dependencies and a proposed date](docs/media/roadmap-schedule.webp)

![Workflow draft with a condition, parallel paths and an approval](docs/media/workflow-studio.webp)

![Knowledge graph with a selected study and its connections](docs/media/knowledge-network.webp)

![Repository imports with the selected source file and working changes](docs/media/repository-network.webp)

![Two selected outputs and a note on the canvas](docs/media/artifact-canvas.webp)

![Agent handoffs beside terminal commands and exit codes](docs/media/agent-workspace.webp)

![Command search with a preview of the selected conversation](docs/media/command-preview.webp)

![Reviewing a quote and attachments before sending](docs/media/chat-review.webp)

![Browser filmstrip with an excluded step and an annotated capture](docs/media/web-storyboard.webp)

</details>

*These native views use sample data and stand-ins for some surrounding controls and themes. They are not screenshots of a running Herm window.*

In **Plan actions**, open **Project roadmap** to switch between dependencies, schedule, board and milestones without losing the selected task. In chat, move a queued message back into the composer to edit it, or pause the local queue while the current turn continues. Use **⌘K** to return to open work.

<details>
<summary>Explore ten existing screens: from task dependencies to settings previews</summary>

**Card dependencies.** Select a Kanban card to follow its prerequisites and dependent work across columns.

![Card dependencies](docs/media/kanban-board-trace.webp)

**Weekly workload.** Compare seven days of events in Calendar. Overlaps count once toward occupied time.

![Weekly workload](docs/media/calendar-workload.webp)

**Usage and provider comparisons.** Drag across dates to inspect spend. Compare providers across the full report, not just those dates.

![Usage and provider comparisons](docs/media/usage-comparison.webp)

**Run history.** Jump to a failed run and inspect its recorded output without running it again.

![Run history](docs/media/automation-history.webp)

**Shared workspaces.** Expand an agent profile to see which other agents share its folders and groups.

![Shared workspaces](docs/media/agent-connections.webp)

**Skill requirements.** Choose a requirement to see where the skill declares it and what the selected profile reports.

![Skill requirements](docs/media/skill-requirements.webp)

**Connection paths.** Follow a machine to its gateway and open a chat on that connection.

![Connection paths](docs/media/gateway-routes.webp)

**Review history.** Scrub from a review to the next commit in the pull request summary.

![Review history](docs/media/review-history.webp)

**Memory sources.** Select a source to explore related memories, then return to the graph.

![Memory sources](docs/media/memory-sources.webp)

**Preview before applying.** Compare spacing and chat layouts before applying a change.

![Preview before applying](docs/media/settings-preview.webp)

*Native component examples use sample records. Some use simplified theme colors, icons or surrounding controls. These are not full application captures.*

</details>

## Office

Open **Office** and select a gateway to monitor its bots beside the 3D scene.
Click **1 active** to center the only working or blocked bot. With several active bots,
choose one from the count menu or step through them with the arrows.
**Work** shows current assignments, open Kanban lanes and recent activity. Select a lane to inspect its tasks.

| Office overview | At the desks |
| --- | --- |
| ![Office floor plan with work areas, meeting rooms and the garden](docs/media/office-overview.webp) | ![Bots working at their desks beside the Office café](docs/media/office-workers.webp) |

In **Chats**, open a bot’s main chat, expand **Sessions** for its loaded conversations, or select a group chat.
Search by bot, session title, group or member. Use **Load older sessions** to search further back.
Opening a bot chat or session also selects it in the gateway’s workspace. **All gateways** provides a read-only overview.

## Workspace status bar

Turn on **Settings → Status bar** to see task counts, upcoming events and peak gateway usage. The gear menu’s **Enabled only** filter shows your current choices. On a local gateway, enable **Git branch**, **Changed files** or **Behind upstream** to open Source Control from the bar. Hover for details, including staged and untracked counts. In a narrow window, **+N** opens the remaining items.

![Workspace status bar with an attention request, two unpushed commits, four changed files and the overflow menu](docs/media/status-bar.webp)

## The notch

Use the bell in **Tasks** to start a quiet period. Choose **Review digest** from the bell menu to see updates by chat, profile and time. Select a completed chat to read its reply. In the digest, the smaller lines below each title identify the source and gateway.

Hover over the side notch or top island to see which sessions need a decision, which are running and which have replies you haven’t opened. The preview fits its content and scrolls when it reaches its maximum height. Pick a session to answer it, or switch to **Quota** for provider limits and reset times. **Quick message** keeps your workspace draft intact.

| Tasks | Quota |
| --- | --- |
| ![Top island showing bots working on two gateways](docs/media/notch-tasks.webp) | ![Top island showing provider allowances and reset times](docs/media/notch-quota.webp) |

[See the side notch in Tasks and Quota](docs/workspace.md#the-notch) · [Watch the side notch](docs/media/notch-side.mp4) · [Set up Voice mode](docs/voice-native.md) · [Customize the companion](docs/guide.md#hermes-companion)

Select a finished chat to inspect a generated chart in the notch. Pick a point to read its exact values or switch to **Table** to see the same data six rows at a time.

| Inspect a value | Read a table |
| --- | --- |
| ![Trail visits in the notch with Monday selected at 117 visits and a Sunday peak of 318](docs/media/notch-result-chart.webp) | ![Table preview of the first six days of trail visits with controls to page through the rows](docs/media/notch-result-table.webp) |

## Build workflows in chat

Select **+** in the composer, then **Workflows** > **Open workflows**. In the inspector, describe the work and choose **Preview plan**, start from a template, or choose **Blank** to build it step by step. To start from a chat draft, type “Gather sources, then compare the findings, then write a brief” and choose **Build from message** in the same menu. Review the steps before using them in chat.

| Describe the work or start from a template | Edit the steps and assign agents |
| --- | --- |
| ![Workflow library with a goal field, template buttons, and recent, draft and saved workflows drawn as agent faces](docs/media/workflow-library.webp) | ![Workflow editor with a planning step, two agents working at the same time and a final summary](docs/media/workflow-builder.webp) |

Choose **Add step** to run another instruction next, or **Add two at once** to have two agents work in parallel. Edit any step in place. Its **…** menu inserts, moves, duplicates or removes steps. **Save version** keeps a reusable copy on this Mac. **Use in chat** selects it for one message. Remove the selection with **×** to send a normal message instead.

Unassigned, sequential steps go to the current assistant as one prompt. Assigned work and parallel branches open for review before Hermes creates Kanban tasks. Check the gateway, project and agents, then choose **Start work**. The latest confirmed run appears above the composer. Conditions and approval gates remain draft-only.

## Chats and inspector tabs

Right-click an inspector tab to pin it or close other eligible tabs. In Files,
search by path or enter a file and line number, such as `App.swift:42`.
The inspector’s + menu accepts web addresses. Start a query with `?` and
press Return to search Google.

Open **Workspace overview** from the navigation rail to search your chats or filter them by state, host or model. Select **+** on two chats, then pick a layout to open them side by side.

![Workspace overview with chats grouped by day and two selected for a split](docs/media/workspace-picker.webp)

<details>
<summary>See Inbox, session history, individual steps and Artifacts</summary>

| Find a reply in Inbox | Return to an earlier session |
| --- | --- |
| ![Inbox with the agent filter set to All](docs/media/workspace-inbox.webp) | ![Sessions grouped by day in the sidebar](docs/media/workspace-sessions.webp) |
| **Inspect the steps in a reply** | **Reopen a file in Artifacts** |
| ![Eight timed steps above the offline map results](docs/media/workspace-steps.webp) | ![Artifacts beside the chat that produced field-notes.md](docs/media/workspace-artifacts.webp) |

</details>

Open an HTML file in the inspector to see the rendered page. Choose **Source** to inspect the markup or edit it in Files. The offline preview supports inline styles, scripts and embedded images. It cannot load neighboring files or network resources. Local HTML previews support up to 2 MiB. Gateway HTML has the same limit. Other gateway text files support up to 256 KiB, and images and PDFs up to 16 MiB. PDFs, office documents and media use macOS Quick Look; for a gateway file, Herm first downloads a temporary copy. Images delivered in a remote chat appear in the reply, and videos play there after you choose **Load video**. Use **Download** to save a gateway file to this Mac, up to the gateway's download limit.

Herm prepares recent and pinned chats while you're idle. Reopening the window reuses unchanged messages and picks up edits made while it was hidden. When you switch chats, you can read cached messages while Herm checks for updates. If a reply is still streaming, Herm shows your prompt and its images once as the reply continues. Session actions become available once Hermes Agent confirms the conversation. Herm prepares older messages ahead of your scroll and adds them in small batches to keep your place. Message icons stay visible and their controls activate when scrolling stops.

If Herm loses contact with a chat’s automation, its goal, loop or heartbeat shows **Last known** in amber. Controls become available again when Herm confirms the current status.

In **All**, each section scrolls beneath its own fixed header. Choose **Agents & Groups** above the chat list to see group conversations and expand each agent’s sessions. Its **…** menu shows every agent as a grid in the conversation area, with each agent’s model, fallback, skills and MCP servers; right-click an agent for **Agent settings**. An agent’s main chat shows the agent’s avatar and name in the toolbar, with **Agent settings** in its **…** menu. Use **Chat tiles** in the sidebar title row to scan active conversations, or filter the list by bot, project or unread replies. Unread badges appear only when Herm confirms at least one unread reply. Session rows show the provider mark of the model each chat used. They show the last activity age in readable minutes, hours or days, refreshed while displayed. Drag a chat into the conversation area to work in up to three columns. To open two group chats together, drag the second group from **Agents & Groups** onto the first and choose **Add as tab** or **New column**. Each column keeps its own tabs and composer. The inspector follows the selected conversation. Click **Maximize workspace** beside the inspector toggle, or drag the divider all the way toward the chat, to give the inspector the chat’s space; the chat list stays, the chat floats at the bottom right, and **Restore chat** brings the side-by-side layout back.

A finished response shows its message first, then one line with its steps, pull requests, commits and test result. On the latest reply that line also says what is still running in the background, or the last step taken. Messages to other bots stay visible above it. Click the line for when each step ran, lines changed, anything that failed and the sites a web search found. Subagents appear under the step that started them, with their latest activity, model, tokens and time on a shared timeline. Click one to open its activity.

| Open an inspector tab | Follow a run in Timeline |
| --- | --- |
| ![Inspector tab choices including Talk, Conversation, Browser and Canvas](docs/media/workspace-tools.webp) | ![Timeline showing overlapping tool calls and subagent work](docs/media/workspace-trace.webp) |

| To do this | Open |
| --- | --- |
| Find out where a run spent its time | **Timeline** for tool calls and delegated work |
| See which workers read or wrote the same path | **Subagents → Files** from an open work journal |
| Check a file or send a line of feedback | **Explorer** for previews and revision notes |
| Revisit a chart, table or interactive reply | **Artifacts** for [generated content](docs/generative-ui.md) |
| Sketch a layout and pin feedback to the board | **Canvas** in a local chat |
| Send command output back to the agent | **Terminal**, select the text and choose **Attach to chat** |
| Inspect staged and working changes | **Show more → Source Control** |

In **Subagents → Files**, select a path to see which workers touched it. Solid lines show reported writes and dashed lines show reads alone. Select a worker and choose **Open worker** to return to its journal.

<img src="docs/media/worker-file-map.webp" width="560" alt="Files by worker with two writers and one reader connected to MapRow.swift">

<details>
<summary>See a Canvas artboard and a generated chart</summary>

Select an object in **Canvas** to edit it or ask Herm for a change. In a generated chart, choose a row to inspect the corresponding data point.

![Canvas with a selected title and the Ask Herm action](docs/media/canvas.webp)

![A generated chart and its selectable source table](docs/media/generated-chart.webp)

</details>

[Chat layouts](docs/guide.md#chat-views) · [Message pins](docs/message-pins.md) · [Bots and group chats](docs/guide.md#bots) · [Generated replies demo](docs/media/genui-demo.mp4)

### Visual replies

Herm fetches website icons over HTTPS without sending the linked page’s path,
query or saved credentials. GitHub uses a built-in icon. For `.local` links or
icons larger than 256 KiB, Herm shows a globe instead.

Ask Herm to compare options, outline dependencies or summarize a test run. These examples show [native generated replies](docs/generative-ui.md) with sample trail data.

Try “How did we split our time between reading, practice and review?” with your
minutes, “Compare the travel time ranges for these routes” or “Which hours are
busiest each day?” with hourly counts. Herm can show a donut chart, an interval
plot or a heatmap. Select a row to highlight it in a linked table. Ordinary
Markdown tables can also show small bars beside measurements. These bars,
single-series plots, ranges and heatmaps follow your selected skin. Donut
slices and multiple series keep consistent category colors.

For an editable reply, try “Plan my week by day” or “Make a to-do list from
these notes.” Add items, star priorities, move work between groups, and filter
by **Open** or **Done**. The planner keeps edits with the reply on this Mac.
Use **Copy plan** to take the edited list elsewhere. Checking a box leaves
Herm Tasks, calendars and reminders unchanged.

| Compare downloads | Inspect checks and findings |
| --- | --- |
| ![Three map packs compared by download size, coverage and use, with size bars below](docs/media/generated-comparison.webp) | ![A failed offline launch test, the affected line and a suggested fix](docs/media/generated-workflow.webp) |

<details>
<summary>See a dependency graph and dated release steps</summary>

![A three-step graph with a failed launch check above a selectable release timeline](docs/media/generated-graph.webp)

</details>

## Bots and voice

Open **Agents & Groups → …** to compare agents, their models and their available tools. Select a card to open that agent’s main chat.

![Four agent cards with different roles, models, fallback settings and tool counts](docs/media/agents-grid.webp)

Open a bot’s main chat for a one-on-one conversation, or bring several bots into a group and use `@` to address a member. In **Voice mode**, you can interrupt a spoken reply, steer the conversation and follow along with captions.

| [Watch a group chat](docs/media/bots-demo.mp4) | [Choose a voice](docs/voice-native.md#choose-a-voice) |
| --- | --- |
| [![Several bots replying in a group chat](docs/media/bots-demo-poster.webp)](docs/media/bots-demo.mp4) | ![Voice mode with live captions](docs/media/voice-speaking.webp) |

<details>
<summary>Follow a handoff between bots</summary>

![A bot handing off work in a conversation](docs/media/bot-handoff.webp)

</details>

## Browser and devices

Share a Chromium browser with the agent. Follow its cursor and take over to explore.

Choose **Annotate** to pin notes to up to eight elements on the page. Open **Review pins** to edit notes and choose which ones to add to your chat draft. Herm includes cropped screenshots when available. You decide when to send.

![Two numbered pins on a trail page, with the note for the Download GPX button open for editing before both pins go into a draft](docs/media/browser-review-pins.webp)

[![Watch Herm and an agent share a browser beside a conversation](docs/media/browser-demo-poster.webp)](docs/media/browser-demo.mp4)

Open **iOS Simulator** or **Android Emulator** to test an app and attach screenshots, annotations or logs. See [device setup](docs/direct-simulators.md) for the required tools and bridge.

<details>
<summary>See the device tabs and a source control review</summary>

The Android Emulator tab shows a sample trail app frame. The tools beside the device include annotation, diagnostics, Back and Home.

<img src="docs/media/android-emulator.webp" width="360" alt="Android Emulator tab showing a sample list of saved trails and the device toolbar">

![Annotating a control in the iOS Simulator tab](docs/media/workspace-annotate-ios.webp)

![A local repository’s changed files, stash and commit history beside chat](docs/media/source-control.webp)

</details>

## GitHub

Switch between **Pull requests**, **Issues** and **Repositories** in the toolbar. Review a discussion, check the changed files and open a split diff. Available actions depend on your GitHub access and repository rules. [GitHub setup and workflows](docs/github-workspace.md)

![Pull request details and review controls in Herm](docs/media/page-pull-requests.webp)

<details>
<summary>See Issues and a split diff</summary>

![Issue details and discussion](docs/media/page-issues.webp)

![Comparing two revisions side by side](docs/media/pr-split.webp)

</details>

## Tasks, Calendar and Automation

Turn a suggestion from **Tasks → To plan** into a task when you’re ready. Assign it to a bot on its gateway, track it on [Kanban](docs/guide.md#kanban), or attach it to a chat. Pin frequently used pages from the sidebar’s **…** menu.

To add a card, choose **Add task** in Kanban. With **All gateways** selected, choose **New task** and pick the gateway.

Kanban tasks display their Hermes tenant as a pill wherever task metadata is shown, when a tenant is available.

Open a Kanban card to read or copy the full description in **Overview**, reply and follow runs in **Activity**, or check the board, branch, model and timing in **Details**. Use the pencil to edit, the chat icon to attach the card, and the status dropdown to move it between available lanes. You can switch tabs without losing an unsent comment. Completed cards show lead time from creation to completion when both dates are available.

In **Tasks** or **Kanban**, follow the arrows in **Dependencies** to see what a card waits on and which tasks need it. Select a linked card to preview its details, then choose **Open task** when available.

<img src="docs/media/kanban-dependencies.webp" width="700" alt="Publish guide waits on Approve copy and Test routes. The selected prerequisite shows its latest update and the Open task link.">

Hover over toolbar icons for their action names. In Issues, the paired bubbles open the issue chat menu and the single bubble attaches the issue to a chat. Calendar uses the same attachment icon. The copy icon beside a commit, message, trace field or automation output confirms with a checkmark.

**Calendar** puts scheduled runs and active Kanban work beside optional Mac events and reminders. Select a day to plan it in chat.

In **Tasks → Current work**, the bar shows how matching tasks are distributed. Select **Blocked** to see just the blockers. Select it again to return to the same search, owner, priority and sort order.

| Tasks grouped by status | Calendar in Week view |
| --- | --- |
| ![Current work with the active step and its owner](docs/media/tasks.webp) | ![Scheduled agent runs and a day agenda](docs/media/workspace-week.webp) |

**Automation** lists schedules by owner. Open one to inspect its instructions, delivery and recorded output, or pause it before the next run.

![Searchable automation schedules with run history](docs/media/automation.webp)

**Activity** shows recorded work and usage. Compare daily costs or switch to tokens and API calls. For remaining provider allowance, open **Quota**.

![Activity showing the yearly usage grid, daily cost and token totals](docs/media/page-activity.webp)

<details>
<summary>See the day’s agenda and check progress in the side notch</summary>

![Calendar Agenda listing tasks and scheduled checks for the day](docs/media/workspace-agenda.webp)

| Side notch with work in progress | Provider reset times |
| --- | --- |
| ![Running sessions and Quick Message in the side notch](docs/media/notch-side-tasks.webp) | ![Provider allowances and reset times in the side notch](docs/media/notch-side-quota.webp) |

</details>

## Appearance

Choose a skin in **Settings → Appearance**. See the workspace in [dark and light Glass](docs/workspace.md) or compare [Brutalist and Cartoon](docs/skins.md#paper-and-print) with [Storm](docs/media/skins/storm.webp). **Compact** density reduces spacing while keeping text at the same size. You can also [import a T3Code palette](docs/guide.md#appearance).

Menus, selects, alerts, date pickers and other controls follow your skin in every window. File panels and the edit menu inside text stay standard macOS.

**Blink** is the default Herm Face. Choose **Blink**, **Wave** or **Plush** in **Settings → Appearance** to update faces across Herm, including running subagents. Custom agent appearances and uploaded portraits stay in place.

If you used Classic as your shared appearance, Herm switches to Blink once on upgrade. Choose **Wave** to get the original face back. Hover over its info icon to see where to choose accessories.

| Cartoon | Brutalist | Storm |
| --- | --- | --- |
| [![Cartoon with ink outlines](docs/media/skins/cartoon.webp)](docs/media/skins/cartoon.webp) | [![Brutalist with yellow accents](docs/media/skins/brutalist.webp)](docs/media/skins/brutalist.webp) | [![Storm with a dark blue workspace](docs/media/skins/storm.webp)](docs/media/skins/storm.webp) |

[Compare the same conversation in every skin](docs/skins.md) · [Watch a skin change](docs/media/skins-demo.mp4)

## How it works

On battery, in Low Power Mode, or with remote gateways, Herm checks rosters and session lists less often. Live replies, approvals and animations continue while agents run. Stopped workers leave the collapsed activity list and their clocks stop. Expand the turn to see the duration when available.

You can press Send as soon as you paste an image. Herm waits for the attachment to finish preparing. In a group, Send waits for uploads to the selected room. If an upload fails, the draft stays available.

In **Quota**, choose **Auto-refresh** to check every 1, 5 or 15 minutes while the page is visible. **Off** stops the page timer. Opening Quota still loads the report, and **Refresh** checks immediately. The notch and post-turn checks run independently. Automatic checks space out retries for absent providers.

Hermes Agent runs the agents and owns sessions, profiles, memory and schedules. Herm keeps local preferences, queued drafts and review notes. Controls depend on what the connected gateway supports. See [Integrations](docs/guide.md#integrations-workspace), [compatibility checks](docs/guide.md#hermes-compatibility-tracker) and [current limitations](docs/guide.md#current-limitations).

In **Integrations**, use **Discover** to install skills and plugins or add MCP servers. Herm opens the installed entry once Hermes Agent confirms it in the inventory. Filter by **Updates available** to review new versions. Plugin updates that request more permissions show the changes before approval.

### Privacy

Herm has no telemetry. Remote connections send requests to the selected backend. Hermes may send prompts, files and audio to configured providers. Quota checks can contact provider services. [Privacy details](docs/guide.md#privacy)

## Development

With a Swift 6 toolchain and the [development prerequisites](docs/guide.md#requirements), build and run from source.

```sh
git clone https://github.com/chryzxc/herm.git
cd herm
swift run
```

See [Contributing](CONTRIBUTING.md), [architecture](ARCHITECTURE.md), [design](DESIGN.md) and the [changelog](CHANGELOG.md).

## License

Herm is an unofficial community project, independent of Nous Research and the official Hermes Agent Desktop app. Thanks to [Hermes Agent](https://github.com/NousResearch/hermes-agent) and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

[MIT](LICENSE) © 2026 Christian Rey Villablanca. The license covers the code. Please give redistributed builds a different name and icon.

[Support Herm](https://github.com/sponsors/chryzxc)
