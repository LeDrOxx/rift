# Security policy

Rift gives a paired phone access to a shell, files and Claude Code on your computer, so security reports are taken seriously.

## Report a vulnerability

**Please don't open a public issue.** Use GitHub's private reporting instead: open this repository's **Security** tab and choose **Report a vulnerability**.

Include, if you can:
- the part affected (agent, phone app, Rift Desktop, VS Code or JetBrains) and its version
- your operating system
- steps to reproduce, and what an attacker could do

Remove tokens, pairing codes and private file contents from logs and screenshots first.

## Supported versions

Rift is in early access. Fixes go into the latest version only, so update before you report.

## What to look for

Especially useful:
- reaching the agent without a paired device, or using a revoked one
- weaknesses in pairing codes or device tokens
- opening a project outside the allowed folders, including through symlinks
- running commands through crafted project files, file names or messages
- the agent listening on anything other than `127.0.0.1`
- running an action through the widget route that isn't marked for the widget, asks first, or is an unreviewed draft, or learning more there than whether the widget's own actions run or failed
- code, commands or file paths leaking into notifications

Expected behavior, not a vulnerability:
- A paired phone can open a terminal and run commands as you. Pair only devices you trust, and revoke lost ones with `rift revoke <id>`.
- Software already running under your user account can reach the agent's local files.

Report problems in Claude Code, Tailscale or other third-party software to their own maintainers.
