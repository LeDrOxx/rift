import 'host.dart';
import 'rpc_client.dart';

/// "Make sure Rift is running on your Mac…" — the usual fix when the phone can't reach it.
String get setupHint => 'Make sure the Rift desktop app is installed and running on your ${Host.word}, its setup is complete, and Tailscale is on on both devices.';

/// "5-hour session limit", "weekly limit"… from the SDK's rate-limit type.
String limitName(String? type) => switch (type) {
      'five_hour' => '5-hour session limit',
      'seven_day' => 'weekly limit',
      'seven_day_opus' => 'weekly Opus limit',
      'seven_day_sonnet' => 'weekly Sonnet limit',
      _ => 'plan limit',
    };

bool isWeekly(String? type) => type != null && type.startsWith('seven_day');

String capitalize(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Plain-language text for an error shown to the user. Codes whose agent message is already
/// specific (git, devices, paths…) pass through unchanged.
String friendlyError(Object e) {
  if (e is! RpcException) {
    final s = e.toString();
    if (s.contains('SocketException') || s.contains('TimeoutException') || s.contains('Failed host lookup')) {
      return "Can't reach your ${Host.word}. $setupHint";
    }
    return s.replaceFirst(RegExp(r'^(Exception|Error): '), '');
  }
  return switch (e.code) {
    'OFFLINE' => "Not connected to your ${Host.word}. $setupHint",
    'DISCONNECTED' => 'Lost the connection to your ${Host.word}. Reconnecting — try again in a moment.',
    'TIMEOUT' => 'Your ${Host.word} took too long to answer. Try again; if it keeps happening, restart Rift from the desktop app.',
    'NO_CLAUDE' => "Claude Code isn't installed or signed in on your ${Host.word}. Finish setup in the Rift desktop app to chat; devices and previews work without it.",
    'CLAUDE_FAILED' => "Claude Code couldn't start on your ${Host.word}. Open the Rift desktop app and run Setup to check it.",
    'UNAUTHENTICATED' || 'BAD_TOKEN' => 'This phone is no longer paired. Open the Rift desktop app on your ${Host.word} and scan a new pairing code.',
    'PROTOCOL' => 'This app and the Rift desktop app are different versions. Update both to the latest.',
    'QUOTA_EXHAUSTED' => 'Your Claude limit is used up — prompting is paused until it resets. Previews and devices keep working.',
    'SESSION_CLOSED' => 'This session has ended. Start a new one or pick one from history.',
    'RATE_LIMITED' => 'Too many attempts. Wait a minute and try again.',
    'NO_CHROME' => 'Web previews need Google Chrome on your ${Host.word}. Install it and try again.',
    // Not picked on this phone or the computer yet, or an older Rift on the computer. Other refusals explain themselves.
    'FORBIDDEN' when e.message.startsWith('Outside allowed') => 'Rift hasn\'t opened this folder before. Pick it with "Open folder" on the home screen first.',
    'NO_METHOD' => 'Rift on your ${Host.word} is out of date for this. Update the Rift desktop app and try again.',
    'INTERNAL' =>'Something went wrong on your ${Host.word}. Try again; if it keeps happening, restart Rift from the desktop app.',
    _ => e.message,
  };
}
