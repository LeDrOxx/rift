# Third-party components

| Component | Use | License |
|---|---|---|
| scrcpy-server v5.0.1 (Genymobile) | Pushed to Android emulators for H.264 video and input. Vendored jar, SHA-256 `764eb6f7…3bc536`, not committed (downloaded by `scripts/setup.sh --install`) | Apache-2.0 |
| idb `idb.proto` (Meta) | gRPC definitions for idb_companion (iOS Simulator video and HID). Vendored at `agent/vendor/idb/idb.proto` | MIT |
| idb_companion (Meta) | Installed via Homebrew, run as a subprocess | MIT |
| @anthropic-ai/claude-agent-sdk | Claude sessions (runs the Claude Code engine with your subscription login) | Anthropic Commercial Terms (see package LICENSE.md) |
| node-datachannel / libdatachannel | WebRTC sender (H.264 RTP packetizer, NACK, SR) | MIT / MPL-2.0 |
| ws, @grpc/grpc-js, @grpc/proto-loader, zod, qrcode-terminal | Agent runtime | MIT / Apache-2.0 |
| flutter_webrtc, mobile_scanner, flutter_secure_storage, local_auth, web_socket_channel, flutter_riverpod, go_router, re_highlight, flutter_markdown_plus | App runtime | MIT / BSD-3-Clause |
| IconMCP outline icons (iconmcp.com) | UI icons in the app, Desktop and the chat webview. SVGs vendored in `app/assets/icons/`, generated into `shared/icons.ts` | MIT |
| VS Code Dark+/Light+ colors | Diff and code view palette (reference) | MIT |

Reference only (no code copied): the scrcpy client (`app/src`), ws-scrcpy.

Check each license again when bumping versions.
