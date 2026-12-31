// Plain data classes for the Rift protocol (see protocol/PROTOCOL.md).

class RiftEvent {
  RiftEvent({required this.seq, required this.ts, required this.type, this.sessionId, this.project, required this.data});
  final int seq;
  final int ts;
  final String type;
  final String? sessionId;
  final String? project;
  final dynamic data;

  Map<String, dynamic> get map => (data is Map) ? Map<String, dynamic>.from(data as Map) : const {};

  factory RiftEvent.fromJson(Map<String, dynamic> j) => RiftEvent(
        seq: (j['seq'] as num?)?.toInt() ?? 0,
        ts: (j['ts'] as num?)?.toInt() ?? 0,
        type: j['type'] as String,
        sessionId: j['sessionId'] as String?,
        project: j['project'] as String?,
        data: j['data'],
      );
}

class ProjectInfo {
  ProjectInfo({required this.path, required this.name, required this.kind, this.branch, this.dirty, this.lastOpened, this.source, this.lastSessionId});
  final String path;
  final String name;
  final String kind;
  final String? branch;
  final bool? dirty;
  final int? lastOpened;
  final String? source;
  final String? lastSessionId;

  factory ProjectInfo.fromJson(Map<String, dynamic> j) => ProjectInfo(
        path: j['path'] as String,
        name: j['name'] as String,
        kind: j['kind'] as String? ?? 'folder',
        branch: j['branch'] as String?,
        dirty: j['dirty'] as bool?,
        lastOpened: (j['lastOpened'] as num?)?.toInt(),
        source: j['source'] as String?,
        lastSessionId: j['lastSessionId'] as String?,
      );

  String get shortPath => path.replaceFirst(RegExp(r'^/Users/[^/]+'), '~');
}

class ChangedFile {
  ChangedFile({required this.path, required this.status, this.oldPath, this.added, this.removed});
  final String path;
  final String status; // M A D R T U ?
  final String? oldPath;
  final int? added;
  final int? removed;

  factory ChangedFile.fromJson(Map<String, dynamic> j) => ChangedFile(
        path: j['path'] as String,
        status: j['status'] as String,
        oldPath: j['oldPath'] as String?,
        added: (j['added'] as num?)?.toInt(),
        removed: (j['removed'] as num?)?.toInt(),
      );

  String get label => status == '?' ? 'U' : status;
}

/// Lane layout of one history row (see "History graph" in protocol/PROTOCOL.md).
class GraphRow {
  const GraphRow({required this.col, required this.ins, required this.pass, required this.outs});
  final int col;
  final List<int> ins;
  final List<int> pass;
  final List<int> outs;

  factory GraphRow.fromJson(Map<String, dynamic> j) => GraphRow(
        col: (j['col'] as num).toInt(),
        ins: [for (final i in (j['ins'] as List? ?? const [])) (i as num).toInt()],
        pass: [for (final i in (j['pass'] as List? ?? const [])) (i as num).toInt()],
        outs: [for (final i in (j['outs'] as List? ?? const [])) (i as num).toInt()],
      );

  /// Rightmost lane this row touches.
  int get maxLane => [col, ...ins, ...pass, ...outs].reduce((a, b) => a > b ? a : b);
}

class CommitRef {
  const CommitRef({required this.name, required this.kind, this.current = false});
  final String name;
  final String kind; // branch | remote | tag
  final bool current;

  factory CommitRef.fromJson(Map<String, dynamic> j) => CommitRef(name: j['name'] as String, kind: j['kind'] as String? ?? 'branch', current: j['current'] == true);
}

class Commit {
  const Commit({required this.sha, required this.parents, required this.author, required this.ts, required this.subject, required this.refs, required this.graph});
  final String sha;
  final List<String> parents;
  final String author;
  final int ts;
  final String subject;
  final List<CommitRef> refs;
  final GraphRow graph;

  String get shortSha => sha.substring(0, 7);
  bool get isMerge => parents.length > 1;

  factory Commit.fromJson(Map<String, dynamic> j) => Commit(
        sha: j['sha'] as String,
        parents: [for (final p in (j['parents'] as List? ?? const [])) p as String],
        author: j['author'] as String? ?? '',
        ts: (j['ts'] as num?)?.toInt() ?? 0,
        subject: j['subject'] as String? ?? '',
        refs: [for (final r in (j['refs'] as List? ?? const [])) CommitRef.fromJson(Map<String, dynamic>.from(r as Map))],
        graph: GraphRow.fromJson(Map<String, dynamic>.from(j['graph'] as Map)),
      );
}

/// Branch, upstream, a stopped merge/rebase and stashes (`git.state`).
class RepoState {
  const RepoState({this.branch, this.head, this.upstream, this.ahead = 0, this.behind = 0, this.op, this.conflicts = const [], this.stashes = const []});
  final String? branch;
  final String? head;
  final String? upstream;
  final int ahead;
  final int behind;
  final String? op; // merge | rebase | cherry-pick | revert
  final List<String> conflicts;
  final List<({int index, String message, int ts})> stashes;

  factory RepoState.fromJson(Map<String, dynamic> j) => RepoState(
        branch: j['branch'] as String?,
        head: j['head'] as String?,
        upstream: j['upstream'] as String?,
        ahead: (j['ahead'] as num?)?.toInt() ?? 0,
        behind: (j['behind'] as num?)?.toInt() ?? 0,
        op: j['op'] as String?,
        conflicts: [for (final c in (j['conflicts'] as List? ?? const [])) '$c'],
        stashes: [
          for (final s in (j['stashes'] as List? ?? const []))
            (index: ((s as Map)['index'] as num).toInt(), message: '${s['message']}', ts: (s['ts'] as num?)?.toInt() ?? 0),
        ],
      );
}

class DeviceInfo {
  DeviceInfo({required this.id, required this.platform, required this.name, required this.state, this.os, this.serial, this.avd});
  final String id;
  final String platform; // ios | android
  final String name;
  final String state; // booted | booting | shutdown
  final String? os;
  final String? serial;
  final String? avd;

  bool get booted => state == 'booted';

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
        id: j['id'] as String,
        platform: j['platform'] as String,
        name: j['name'] as String,
        state: j['state'] as String,
        os: j['os'] as String?,
        serial: j['serial'] as String?,
        avd: j['avd'] as String?,
      );
}

class QuotaState {
  QuotaState({required this.status, this.resetsAt, this.limitType, this.utilization, this.reason});
  final String status; // ok | warning | exhausted
  final int? resetsAt;
  final String? limitType;
  final double? utilization;
  final String? reason;

  static final ok = QuotaState(status: 'ok');
  bool get exhausted => status == 'exhausted';

  factory QuotaState.fromJson(Map<String, dynamic>? j) => j == null
      ? ok
      : QuotaState(
          status: j['status'] as String? ?? 'ok',
          resetsAt: (j['resetsAt'] as num?)?.toInt(),
          limitType: j['limitType'] as String?,
          utilization: (j['utilization'] as num?)?.toDouble(),
          reason: j['reason'] as String?,
        );
}

class SessionSummary {
  SessionSummary({required this.id, required this.project, required this.state, required this.origin, this.title, this.sdkSessionId, required this.updatedAt});
  final String id;
  final String project;
  final String state;
  final String origin; // rift | desk
  final String? title;
  final String? sdkSessionId;
  final int updatedAt;

  factory SessionSummary.fromJson(Map<String, dynamic> j) => SessionSummary(
        id: j['id'] as String,
        project: j['project'] as String,
        state: j['state'] as String? ?? 'closed',
        origin: j['origin'] as String? ?? 'rift',
        title: j['title'] as String?,
        sdkSessionId: j['sdkSessionId'] as String?,
        updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

class RunningApp {
  RunningApp({required this.deviceId, required this.state, this.kind = 'flutter', this.dtdUri});
  final String deviceId;
  final String state; // starting running reloading stopped failed
  /// flutter | react-native | ios | android (older agents only ran Flutter and omit it).
  final String kind;
  final String? dtdUri;

  factory RunningApp.fromJson(Map<String, dynamic> j) =>
      RunningApp(deviceId: j['deviceId'] as String, state: j['state'] as String, kind: j['kind'] as String? ?? 'flutter', dtdUri: j['dtdUri'] as String?);

  bool get active => state == 'starting' || state == 'running' || state == 'reloading';
}

class UsageWindow {
  UsageWindow({required this.key, required this.label, required this.usedPercent, this.resetsAt, this.severity});
  final String key;
  final String label;
  final int usedPercent;
  final int? resetsAt;
  final String? severity;

  int get leftPercent => (100 - usedPercent).clamp(0, 100);

  factory UsageWindow.fromJson(Map<String, dynamic> j) => UsageWindow(
        key: j['key'] as String,
        label: j['label'] as String,
        usedPercent: (j['usedPercent'] as num).round(),
        resetsAt: (j['resetsAt'] as num?)?.toInt(),
        severity: j['severity'] as String?,
      );
}

/// The plan's display name. Claude Code says "pro" or "Claude Pro" depending on its version.
String planName(String? plan) {
  final p = (plan ?? '').trim().replaceFirst(RegExp(r'^claude\b\s*', caseSensitive: false), '');
  return p.isEmpty ? 'Claude' : 'Claude ${p[0].toUpperCase()}${p.substring(1)}';
}

class UsageSnapshot {
  UsageSnapshot({required this.available, required this.windows, this.subscription, this.extraUsageEnabled, required this.fetchedAt, this.error, this.stale = false});
  final bool available;
  final List<UsageWindow> windows;
  final String? subscription;
  final bool? extraUsageEnabled;
  final int fetchedAt;
  final String? error;

  /// Some numbers were carried over because the latest read looked degraded (e.g. network change).
  final bool stale;

  /// The window closest to its limit — the one that will stop you first.
  UsageWindow? get tightest => windows.isEmpty ? null : (List.of(windows)..sort((a, b) => b.usedPercent.compareTo(a.usedPercent))).first;

  factory UsageSnapshot.fromJson(Map<String, dynamic> j) => UsageSnapshot(
        available: j['available'] == true,
        windows: ((j['windows'] as List?) ?? []).map((w) => UsageWindow.fromJson(Map<String, dynamic>.from(w as Map))).toList(),
        subscription: j['subscription'] as String?,
        extraUsageEnabled: j['extraUsageEnabled'] as bool?,
        fetchedAt: (j['fetchedAt'] as num?)?.toInt() ?? 0,
        error: j['error'] as String?,
        stale: j['stale'] == true,
      );
}

/// A dev server or backend the agent runs for a web project (`services.*`).
class ServiceInfo {
  ServiceInfo({required this.name, required this.cwd, required this.command, required this.state, required this.source, this.url, this.exitCode});
  final String name;
  final String cwd;
  final List<String> command;
  final String state; // starting | running | stopped | crashed
  final String source; // rift | package | launch
  final String? url;
  final int? exitCode;

  bool get active => state == 'starting' || state == 'running';

  /// `localhost:5173` for chips.
  String? get shortUrl {
    final u = url == null ? null : Uri.tryParse(url!);
    return u == null ? null : '${u.host}:${u.port}';
  }

  factory ServiceInfo.fromJson(Map<String, dynamic> j) => ServiceInfo(
        name: j['name'] as String,
        cwd: j['cwd'] as String? ?? '',
        command: [for (final a in (j['command'] as List?) ?? const []) a.toString()],
        state: j['state'] as String? ?? 'stopped',
        source: j['source'] as String? ?? 'package',
        url: j['url'] as String?,
        exitCode: (j['exitCode'] as num?)?.toInt(),
      );
}

/// Size of the web preview page (CSS pixels).
class PageSize {
  const PageSize(this.width, this.height, {this.dpr = 1, this.mobile = false});
  final int width;
  final int height;
  final double dpr;
  final bool mobile;

  static const presets = <String, PageSize>{
    'phone': PageSize(390, 844, dpr: 3, mobile: true),
    'tablet': PageSize(820, 1180, dpr: 2, mobile: true),
    'laptop': PageSize(1280, 800),
    'desktop': PageSize(1440, 900),
  };

  /// The preset this size matches, in either orientation.
  String? get preset {
    for (final e in presets.entries) {
      final p = e.value;
      if ((p.width == width && p.height == height) || (p.width == height && p.height == width)) return e.key;
    }
    return null;
  }

  String get label => '$width×$height';

  Map<String, dynamic> toJson() => {'width': width, 'height': height, 'dpr': dpr, 'mobile': mobile};

  factory PageSize.fromJson(Map<String, dynamic>? j) => j == null
      ? presets['laptop']!
      : PageSize(
          (j['width'] as num?)?.toInt() ?? 1280,
          (j['height'] as num?)?.toInt() ?? 800,
          dpr: (j['dpr'] as num?)?.toDouble() ?? 1,
          mobile: j['mobile'] == true,
        );
}

/// The project's page in Rift's Chrome (`browser.state`).
class BrowserState {
  BrowserState({required this.url, required this.title, required this.canGoBack, required this.loading, required this.viewport});
  final String url;
  final String title;
  final bool canGoBack;
  final bool loading;
  final PageSize viewport;

  factory BrowserState.fromJson(Map<String, dynamic> j) => BrowserState(
        url: j['url'] as String? ?? 'about:blank',
        title: j['title'] as String? ?? '',
        canGoBack: j['canGoBack'] == true,
        loading: j['loading'] == true,
        viewport: PageSize.fromJson((j['viewport'] as Map?)?.cast<String, dynamic>()),
      );
}
