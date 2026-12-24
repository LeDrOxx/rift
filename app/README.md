# Rift phone app

The Flutter app for iPhone and Android. It connects to the Rift agent on your computer over your own Tailscale network. For the product overview, see the [main README](../README.md).

## Run it

You need Flutter with Dart 3.13.7 or newer, and a running Rift agent to pair with ([setup](../docs/DEVELOPMENT.md)).

```sh
cd app
flutter pub get
flutter run
```

- **iPhone:** open `ios/Runner.xcworkspace` in Xcode once and choose your own team under Runner → Signing.
- **Simulator:** start debug builds with `flutter run`. Opened any other way, they show a white screen.

Then scan the pairing code from Rift Desktop or `rift pair`.

## Check it

```sh
flutter analyze
flutter test
```

## Layout

| Path | What it is |
|---|---|
| `lib/core/` | Agent connection, models, storage, theme and shared widgets |
| `lib/features/` | One folder per screen or area: chat, changes, device, preview, terminal and more |
| `assets/icons/` | The icon set, also used by Rift Desktop and the editor chat |
| `test/` | Unit and widget tests |

The app and agent speak the protocol in [PROTOCOL.md](../protocol/PROTOCOL.md).
