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
  <a href="https://github.com/LeDrOxx/rift/releases/latest">Download</a> ·
  <a href="https://t.me/+Q_OYy5QShwtkYWI8">Telegram</a> ·
  <a href="https://marketplace.visualstudio.com/items?itemName=RiftAssistant.rift-assistant">VS Code extension</a> ·
  <a href="docs/DEVELOPMENT.md">Development</a>
</p>

<p align="center">
  <img alt="Phone: iOS and Android" src="https://img.shields.io/badge/phone-iOS%20%7C%20Android-6e72bd">
  <img alt="Computer: macOS and Windows" src="https://img.shields.io/badge/computer-macOS%20%7C%20Windows-6e72bd">
  <a href="LICENSE"><img alt="License: source-available" src="https://img.shields.io/badge/license-source--available-1b1227"></a>
</p>

> **Early access.** [Download the latest release](https://github.com/LeDrOxx/rift/releases/latest): the desktop app (Mac and Windows) and the phone app (APK for Android, IPA for iPhone). [Join the Telegram channel](https://t.me/+Q_OYy5QShwtkYWI8) for release news. The App Store and Google Play versions are coming soon.

## See it

<p align="center">
  <img src="docs/images/phone-chat-approve.jpg" width="32%" alt="Chat: Claude asks for approval before running a command">
  <img src="docs/images/phone-floating-chat.jpg" width="32%" alt="Rift's floating window over walking directions on a map, showing Claude's edits and the test command it is running">
  <img src="docs/images/phone-device.jpg" width="32%" alt="Device tab streaming a live Android emulator">
</p>
<p align="center">
  <img src="docs/images/phone-graph.jpg" width="32%" alt="Git graph with branches, a merge and a tag">
  <img src="docs/images/phone-terminal.jpg" width="32%" alt="Terminal running git status and tests on the computer">
  <img src="docs/images/phone-action-run.jpg" width="32%" alt="A deploy script running on the computer, waiting for an answer from the phone">
</p>

<details>
<summary>More screens</summary>
<br>
<p align="center">
  <img src="docs/images/phone-home.jpg" width="32%" alt="Home: the computer's stats, running devices, shortcuts and one-tap actions">
  <img src="docs/images/phone-chat-edits.jpg" width="32%" alt="Chat: Claude's file edits shown as inline diffs">
  <img src="docs/images/phone-diff.jpg" width="32%" alt="Full-file diff with word-level highlights">
</p>
<p align="center">
  <img src="docs/images/phone-branches.jpg" width="32%" alt="Branch list: switch to a local or remote branch, or start a new one">
  <img src="docs/images/phone-browser.jpg" width="32%" alt="Web preview of a local dev server at laptop size">
  <img src="docs/images/phone-files.jpg" width="32%" alt="Downloading a zip file from the computer to the phone, with its progress">
</p>
</details>

**The same chat in VS Code** · [Install from the Marketplace](https://marketplace.visualstudio.com/items?itemName=RiftAssistant.rift-assistant)

<p>
  <img src="docs/images/vscode-chat.jpg" width="67.5%" alt="Rift chat beside the editor in VS Code, asking before it runs a command">
  <img src="docs/images/vscode-diffs.jpg" width="30.5%" alt="Rift chat panel in VS Code showing Claude's edits as diffs">
</p>

**Rift Desktop runs the agent and sets everything up**

<p>
  <img src="docs/images/desktop-overview.jpg" width="49%" alt="Rift Desktop overview: the agent is running, with two clients connected">
  <img src="docs/images/desktop-setup.jpg" width="49%" alt="Rift Desktop setup: each step checks itself, from the agent to the phone connection">
</p>
<p>
  <img src="docs/images/desktop-actions.jpg" width="100%" alt="Rift Desktop actions: computer controls and your own scripts">
</p>

## What you can do

- **Chat with Claude Code.** Approve tools, answer questions, attach photos and files, and pick the model, effort and permission mode.
- **Use simulators and emulators.** Watch and touch an iOS Simulator or Android emulator live. Run and hot reload Flutter, React Native and native apps. See which devices are running from the home screen, and close them there.
- **Preview web projects.** Start your dev servers and see the page at phone, tablet, laptop or desktop size.
- **Do real git work.** Review diffs, commit, push, merge, rebase and stash from a live graph. Tap the branch name to switch branches or start a new one.
- **Open a terminal.** It's your own shell, and it keeps running when you close the app.
- **Run actions with one tap.** Lock your computer, change the volume, open an app, or run your own scripts, from Rift or a home screen widget. Follow a script live and answer when it asks something. Claude can write a script for you; it runs only after you approve it.
- **Browse your computer.** Open any folder as a project, or download files to your phone. A dropped download picks up where it stopped.
- **Keep an eye on Claude in other apps.** Leave Rift while it's working and the chat floats in a small window with the live reply.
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

1. **Install Rift Desktop** on your computer, from the [latest release](https://github.com/LeDrOxx/rift/releases/latest). It installs the agent and walks you through Tailscale and secure access.
2. **Install Rift and Tailscale on your phone**, signed in to the same Tailscale account.
   - **Android:** open the APK and allow installs from that source when asked.
   - **iPhone:** the IPA has to be signed with your own Apple ID, using a sideloading tool such as Sideloadly or AltStore. With a free Apple ID it expires after 7 days, then you install it again.
3. **Scan the pairing code** and open a project.
4. **Optional:** install the [VS Code extension](https://marketplace.visualstudio.com/items?itemName=RiftAssistant.rift-assistant) to chat beside your editor.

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
- **Limited folders.** Projects open only in folders you've allowed or picked yourself, and symlink escapes are blocked. The file browser on your phone can also read the rest of your home folder (every drive on Windows). The only change it can make there is a new folder.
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
