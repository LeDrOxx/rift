<p align="center">
  <a href="https://www.riftassistant.com"><img src="docs/images/banner.png" alt="Rift: code on your computer from your phone" width="100%"></a>
</p>

<p align="center">
  <b>Run Claude Code, a real terminal, git, and live simulators on your computer, from your phone.</b>
</p>

<p align="center">
  <a href="https://www.riftassistant.com">Website</a> ·
  <a href="https://www.riftassistant.com/setup">Setup guide</a> ·
  <a href="https://www.riftassistant.com/faq">FAQ</a> ·
  <a href="https://t.me/+Q_OYy5QShwtkYWI8">Telegram</a> ·
  <a href="docs/DEVELOPMENT.md">Development</a>
</p>

<p align="center">
  <img alt="Phone: iOS and Android" src="https://img.shields.io/badge/phone-iOS%20%7C%20Android-6e72bd">
  <img alt="Computer: macOS and Windows" src="https://img.shields.io/badge/computer-macOS%20%7C%20Windows-6e72bd">
  <a href="LICENSE"><img alt="License: source-available" src="https://img.shields.io/badge/license-source--available-1b1227"></a>
</p>

> **Early access.** The phone app is coming soon to the App Store and Google Play. [Get early access](https://www.riftassistant.com).

## See it

| Approve from anywhere | Edits as diffs | Live simulators and emulators |
|:---:|:---:|:---:|
| <img src="docs/images/chat-approve.jpg" width="250" alt="Chat: Claude asks for approval before running a command"> | <img src="docs/images/chat-edits.jpg" width="250" alt="Chat: Claude's file edits shown as inline diffs"> | <img src="docs/images/device.jpg" width="250" alt="Device tab streaming a live Android emulator"> |
| **Git graph** | **Real terminal** | **Web preview** |
| <img src="docs/images/graph.jpg" width="250" alt="Git graph with branches, a merge and a tag"> | <img src="docs/images/terminal.jpg" width="250" alt="Terminal running git status and tests on the computer"> | <img src="docs/images/browser.jpg" width="250" alt="Web preview of a local dev server at laptop size"> |

<details>
<summary>More screens</summary>
<br>

| Home | Full-file diff |
|:---:|:---:|
| <img src="docs/images/home.jpg" width="250" alt="Home: the computer's battery, network, CPU and temperature, shortcuts and recent chats"> | <img src="docs/images/diff.jpg" width="250" alt="Full-file diff with word-level highlights"> |

</details>

## What you can do

- **Chat with Claude Code.** Approve tools, answer questions, attach photos and files, and pick the model, effort and permission mode.
- **Use simulators and emulators.** Watch and touch an iOS Simulator or Android emulator live. Run and hot reload Flutter, React Native and native apps.
- **Preview web projects.** Start your dev servers and see the page at phone, tablet, laptop or desktop size.
- **Do real git work.** Review diffs, commit, push, branch, merge, rebase and stash from a live graph.
- **Open a terminal.** It's your own shell, and it keeps running when you close the app.
- **Switch screens mid-chat.** VS Code, JetBrains IDEs and Rift Desktop share the same live session as your phone.

It works with your computer's screen locked: video comes from the simulator or emulator itself.

## How it works

```mermaid
flowchart LR
    P["Rift app<br/>iPhone or Android"] <-->|"Tailscale<br/>HTTPS + WebRTC"| A
    subgraph C["Your computer"]
        A["Rift agent"] --> CC["Claude Code<br/>your own login"]
        A --> G["Git · terminal · dev servers"]
        A --> S["Simulators · emulators · Chrome"]
        E["VS Code · JetBrains · Rift Desktop"] <--> A
    end
```

There are no Rift servers in the middle. Your phone talks straight to your computer over your own Tailscale network.

## Get started

1. **Install Rift Desktop** on your computer. It installs the agent and walks you through Tailscale and secure access.
2. **Install Rift and Tailscale on your phone**, signed in to the same Tailscale account.
3. **Scan the pairing code** and open a project.

**You need:**
- A Mac or Windows PC that stays awake. iOS simulators need a Mac.
- [Tailscale](https://tailscale.com) on both devices.
- Claude Code, installed and signed in, for chat. Everything else works without it.
- For what you build: Xcode, the Android SDK, or Google Chrome and ffmpeg for web previews.

The [setup guide](https://www.riftassistant.com/setup) covers each step. To build from source, see [Development](docs/DEVELOPMENT.md).

## Bonus: replies that fit a phone

Long replies are hard to follow on a small screen, and harder still if you have ADHD. Rift uses your own Claude Code instructions, so you can fix that once for every project. Add this to `~/.claude/CLAUDE.md` on your computer:

```markdown
## Response style

Shape every reply so it's easy to follow:

1. Answer or result first, details after.
2. Keep replies short. Use bullets, not paragraphs.
3. End multi-step work with a short "Done / Next" summary.
4. Bold the one thing I need to act on.
5. No tangents. Mention side issues in one line at the end.
```

It applies to new chats, on your phone and in your editor.

## Security

- **Local only.** The agent listens on `127.0.0.1`. Your phone reaches it through `tailscale serve` inside your tailnet, never Funnel.
- **Revocable devices.** Each phone gets a random 256-bit token. Only its hash is stored.
- **Limited folders.** Projects open only inside folders you allow, and symlink escapes are blocked.
- **You choose what Claude can do.** Ask before each edit, accept edits, plan first, or auto, where Claude Code approves safe actions and asks about the rest. New installs start in auto.
- **No API keys.** Rift runs the Claude Code you signed in to yourself, and refuses to run if an API key would be used.
- **Quota guard.** Prompting stops when you reach your plan limit or would start using paid extra usage.
- **Quiet notifications.** They pass through ntfy.sh and never contain code, commands or file paths.

## Repository

| Folder | What it is |
|---|---|
| [`agent/`](agent) | The daemon on your computer (TypeScript) |
| [`app/`](app) | The phone app (Flutter) |
| [`desktop/`](desktop) | Rift Desktop: installs and controls the agent (Electron) |
| [`vscode/`](vscode) · [`jetbrains/`](jetbrains) | Chat inside your editor |
| [`protocol/`](protocol/PROTOCOL.md) | The wire protocol |

## Contributing

Bug reports, ideas and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Rift is free to use, including at work. The source is public, but it is **not open source**: you may not sell it, redistribute it or reuse its code in other projects. See [LICENSE](LICENSE). Third-party components keep their own licenses ([THIRD_PARTY.md](THIRD_PARTY.md)).

<sub>Rift is an independent product and is not affiliated with or endorsed by Anthropic. Claude and Claude Code are trademarks of Anthropic. Tailscale is a trademark of Tailscale Inc.</sub>
