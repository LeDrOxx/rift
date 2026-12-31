import 'dart:io' show Platform;

import 'package:shared_preferences/shared_preferences.dart';

/// What the paired computer is (from `hello.host.os`) and what its agent supports, so the UI says
/// "your PC" or "your Mac" and hides iOS Simulator features on Windows/Linux. Remembered across
/// launches so offline messages use the right word too.
class Host {
  static String _os = '';
  static List<String>? _caps;
  static String? _claude;
  static String? _home;
  static String _name = '';

  /// Loads the last known host OS (call once at startup).
  static Future<void> load() async => _os = (await SharedPreferences.getInstance()).getString('hostOs') ?? '';

  /// Updates from a `hello` reply.
  static void fromHello(Map<String, dynamic> hello) {
    final host = hello['host'];
    final os = host is Map ? host['os'] as String? : null;
    final caps = hello['capabilities'];
    _caps = caps is List ? caps.cast<String>() : null;
    _claude = hello['claude'] as String?;
    _home = host is Map ? host['home'] as String? : null;
    _name = host is Map ? host['name'] as String? ?? '' : '';
    if (os != null && os != _os) {
      _os = os;
      SharedPreferences.getInstance().then((p) => p.setString('hostOs', os));
    }
  }

  static void clear() {
    _os = '';
    _caps = null;
    _claude = null;
    SharedPreferences.getInstance().then((p) => p.remove('hostOs'));
  }

  /// "Mac", "PC" or "computer" (unknown or Linux).
  static String get word => switch (_os) { 'darwin' => 'Mac', 'win32' => 'PC', _ => 'computer' };

  /// An agent without a `capabilities` list predates it and supports everything.
  static bool has(String cap) => _caps == null || _caps!.contains(cap);

  /// Features added after capabilities existed: an agent must list them.
  static bool supports(String cap) => _caps?.contains(cap) ?? false;

  static bool get iosSim => has('ios-sim');

  /// The computer's home folder, where free chats run (null on agents without them).
  static String? get home => supports('home-chat') ? _home : null;

  /// The computer's name ("droxx-mbp"), empty until connected.
  static String get name => _name;

  static String get os => _os;

  /// Claude Code on the computer: `missing` (not installed) or `signed-out`. Chat needs it; devices
  /// and previews don't. Older agents don't say, and a check still running (`unknown`) counts as ready.
  static String? get claudeProblem => (_claude == 'missing' || _claude == 'signed-out') ? _claude : null;

  static bool get claudeReady => claudeProblem == null;
}

/// "iPhone" on iOS, "phone" elsewhere.
String get phoneWord => Platform.isIOS ? 'iPhone' : 'phone';

/// Last path segment, for both `/` and Windows `\` paths.
String baseName(String path) {
  final parts = path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? path : parts.last;
}

/// Path segments for both separators.
List<String> pathParts(String path) => path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).toList();

/// `/Users/me/Workspace` → `~/Workspace`; Windows paths stay as they are, '' is the list of drives.
String hostPathLabel(String path) {
  if (path.isEmpty) return 'This PC';
  final home = Host.home;
  if (home == null || (path != home && !path.startsWith('$home/'))) return path;
  return path == home ? 'Home' : '~${path.substring(home.length)}';
}

/// The absolute path of a file named in a chat when it isn't in [project] (a temporary image,
/// another repo), or null for a project file. [home] is the computer's home folder: `~/`
/// paths always count as outside, and a free chat ([project] == [home]) has no project files at all.
String? outsidePath(String path, {required String project, String? home}) {
  if (home != null && path.startsWith('~/')) return '$home${path.substring(1)}';
  final drive = RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
  final absolute = drive || path.startsWith('/') || path.startsWith(r'\\');
  if (home != null && project == home) return absolute ? path : '$home/$path';
  if (!absolute) return null;
  // Windows paths mix separators and ignore case.
  String norm(String p) => drive ? p.replaceAll(r'\', '/').toLowerCase() : p;
  final root = norm(project);
  return norm(path).startsWith(root.endsWith('/') ? root : '$root/') ? null : path;
}
