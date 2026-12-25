# Herm

[![CI](https://github.com/chryzxc/herm/actions/workflows/ci.yml/badge.svg)](https://github.com/chryzxc/herm/actions/workflows/ci.yml)
[![Stable release](https://img.shields.io/github/v/release/chryzxc/herm)](https://github.com/chryzxc/herm/releases/latest)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-1f6feb)](#getting-started)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138)](#development)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**Herm is a native macOS workspace for [Hermes Agent](https://github.com/NousResearch/hermes-agent).** Start a conversation from the screen edge, return to your work, and let the notch tell you when a run needs approval or has a result to review.

[Download for Mac](https://github.com/chryzxc/herm/releases/latest) · [Nightly build](https://github.com/chryzxc/herm/releases/tag/nightly) · [User guide](docs/guide.md) · [All 26 skins](docs/skins.md)

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/media/skins/glass.webp">
  <img src="docs/media/workspace-glass-dark.webp" alt="Herm in Glass with Agents &amp; Groups on the left, an offline map comparison in chat and two parallel workers in Timeline">
</picture>

[Dark Glass](docs/media/workspace-glass-dark.webp) · [Light Glass](docs/media/skins/glass.webp) · [Explore the workspace](docs/workspace.md)

*The screenshots use fictional sessions and sample data. This tour follows the development build. Stable releases and earlier recordings may look different.*

## Getting started

1. On **macOS 14 or later**, [install Hermes Agent](https://github.com/NousResearch/hermes-agent) and check that `hermes` runs in Terminal for a local setup.
2. Download **Herm.dmg** from [Releases](https://github.com/chryzxc/herm/releases/latest), open it and drag Herm into Applications.
3. Open Herm and follow the welcome guide to check your connection, choose a bot and customize the notch. To connect another backend, open **Settings → Gateway → Add gateway**. [Compare local, remote, SSH and Cloud connections](docs/guide.md#local-vs-remote-backends).

Double-tap **⌘** to open or close the workspace. Press **⌥ Space** for a quick message or **⌥ ⇧ Space** to talk. Change shortcuts in **Settings → General**.

Herm keeps visible workspace and notch animations moving on battery. It requests fewer frames in Low Power Mode and when another app has focus. Animation timing and agent work stay independent of the frame rate.

## The notch

Hover over the side notch or top island to see which sessions need a decision, which are running and which have replies you haven’t opened. Pick a session to answer it, or switch to **Quota** for provider limits and reset times. **Quick message** keeps your workspace draft intact.

| Tasks | Quota |
| --- | --- |
| ![Top island showing bots working on two gateways](docs/media/notch-tasks.webp) | ![Top island showing provider allowances and reset times](docs/media/notch-quota.webp) |

[See the side notch in Tasks and Quota](docs/workspace.md#the-notch) · [Watch the side notch](docs/media/notch-side.mp4) · [Set up Voice mode](docs/voice-native.md) · [Customize the companion](docs/guide.md#hermes-companion)

## Chats and inspector tabs

In **All**, each section scrolls beneath its own fixed header. Choose **Agents & Groups** above the chat list to see group conversations and expand each agent’s sessions. Its **…** menu shows every agent as a grid in the conversation area, with each agent’s model, fallback, skills and MCP servers; right-click an agent for **Agent settings**. An agent’s main chat shows the agent’s avatar and name in the toolbar, with **Agent settings** in its **…** menu. Use **Chat tiles** in the sidebar title row to scan active conversations, or filter the list by bot, project or unread replies. Session rows show the provider mark of the model each chat used. Drag a chat into the conversation area to work in up to three columns. Each column keeps its own tabs and composer. The inspector follows the selected conversation. Click **Maximize workspace** beside the inspector toggle, or drag the divider all the way toward the chat, to fill the window with the inspector; the chat floats at the bottom right, and **Restore chat** brings the side-by-side layout back.

A finished response shows its message first, then one line with its steps, pull requests, commits and test result. On the latest reply that line also says what is still running in the background, or the last step taken. Messages to other bots stay visible above it. Click the line for when each step ran, lines changed, anything that failed and the sites a web search found. Subagents appear under the step that started them, with their latest activity, model, tokens and time on a shared timeline. Click one to open its activity.

| Open an inspector tab | Follow a run in Timeline |
| --- | --- |
| ![Inspector tab choices including Talk, Conversation, Browser and Canvas](docs/media/workspace-tools.webp) | ![Timeline showing overlapping tool calls and subagent work](docs/media/workspace-trace.webp) |

| To do this | Open |
| --- | --- |
| Find out where a run spent its time | **Timeline** for tool calls and delegated work |
| Check a file or send a line of feedback | **Explorer** for previews and revision notes |
| Revisit a chart, table or interactive reply | **Artifacts** for [generated content](docs/generative-ui.md) |
| Sketch a layout and pin feedback to the board | **Canvas** in a local chat |
| Send command output back to the agent | **Terminal**, select the text and choose **Attach to chat** |
| Inspect staged and working changes | **Show more → Source Control** |

<details>
<summary>See a Canvas artboard and a generated chart</summary>

Select an object in **Canvas** to edit it or ask Herm for a change. In a generated chart, choose a row to inspect the corresponding data point.

![Canvas with a selected title and the Ask Herm action](docs/media/canvas.webp)

![A generated chart and its selectable source table](docs/media/generated-chart.webp)

</details>

[Chat layouts](docs/guide.md#chat-views) · [Message pins](docs/message-pins.md) · [Bots and group chats](docs/guide.md#bots) · [Generated replies demo](docs/media/genui-demo.mp4)

## Bots and voice

Open a bot’s main chat for a one-on-one conversation, or bring several bots into a group and use `@` to address a member. In **Voice mode**, you can interrupt a spoken reply, steer the conversation and follow along with captions.

| [Watch a group chat](docs/media/bots-demo.mp4) | [Choose a voice](docs/voice-native.md#choose-a-voice) |
| --- | --- |
| [![Several bots replying in a group chat](docs/media/bots-demo-poster.webp)](docs/media/bots-demo.mp4) | ![Voice mode with live captions](docs/media/voice-speaking.webp) |

## Browser and devices

Share a Chromium browser with the agent. Follow its cursor, take over to explore, then annotate an element and send it back to the conversation.

[![Watch Herm and an agent share a browser beside a conversation](docs/media/browser-demo-poster.webp)](docs/media/browser-demo.mp4)

Open **iOS Simulator** or **Android Emulator** to test an app and attach screenshots, annotations or logs. See [device setup](docs/direct-simulators.md) for the required tools and bridge.

<details>
<summary>See a simulator annotation and a source control review</summary>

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

**Calendar** puts scheduled runs and active Kanban work beside optional Mac events and reminders. Select a day to plan it in chat.

| Tasks grouped by status | Calendar in Week view |
| --- | --- |
| ![Current work with the active step and its owner](docs/media/tasks.webp) | ![Scheduled agent runs and a day agenda](docs/media/workspace-week.webp) |

**Automation** lists schedules by owner. Open one to inspect its instructions, delivery and recorded output, or pause it before the next run.

![Searchable automation schedules with run history](docs/media/automation.webp)

**Activity** shows recorded work and usage. Compare daily costs or switch to tokens and API calls. For remaining provider allowance, open **Quota**.

![Activity showing the yearly usage grid, daily cost and token totals](docs/media/page-activity.webp)

## Appearance

Choose a skin in **Settings → Appearance**. See the workspace in [dark and light Glass](docs/workspace.md) or compare [Brutalist and Cartoon](docs/skins.md#paper-and-print) with [Storm](docs/media/skins/storm.webp). **Compact** density reduces spacing while keeping text at the same size. You can also [import a T3Code palette](docs/guide.md#appearance).

| Cartoon | Brutalist | Storm |
| --- | --- | --- |
| [![Cartoon with ink outlines](docs/media/skins/cartoon.webp)](docs/media/skins/cartoon.webp) | [![Brutalist with yellow accents](docs/media/skins/brutalist.webp)](docs/media/skins/brutalist.webp) | [![Storm with a dark blue workspace](docs/media/skins/storm.webp)](docs/media/skins/storm.webp) |

[Compare the same conversation in every skin](docs/skins.md) · [Watch a skin change](docs/media/skins-demo.mp4)

## How it works

On battery, in Low Power Mode, or with remote gateways, Herm checks rosters and session lists less often. Live replies, approvals and animations continue while agents run.

Hermes Agent runs the agents and owns sessions, profiles, memory and schedules. Herm keeps local preferences, queued drafts and review notes. Controls depend on what the connected gateway supports. See [Integrations](docs/guide.md#integrations-workspace), [compatibility checks](docs/guide.md#hermes-compatibility-tracker) and [current limitations](docs/guide.md#current-limitations).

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
