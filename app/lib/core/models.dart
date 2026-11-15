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
  ProjectInfo({required this.path, required this.name, required this.kind, this.branch, this.dirty, this.lastOpened, this.source});
  final String path;
  final String name;
  final String kind;
  final String? branch;
  final bool? dirty;
  final int? lastOpened;
  final String? source;

  factory ProjectInfo.fromJson(Map<String, dynamic> j) => ProjectInfo(
        path: j['path'] as String,
        name: j['name'] as String,
        kind: j['kind'] as String? ?? 'folder',
        branch: j['branch'] as String?,
        dirty: j['dirty'] as bool?,
        lastOpened: (j['lastOpened'] as num?)?.toInt(),
        source: j['source'] as String?,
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
  RunningApp({required this.deviceId, required this.state, this.dtdUri});
  final String deviceId;
  final String state; // starting running reloading stopped failed
  final String? dtdUri;

  factory RunningApp.fromJson(Map<String, dynamic> j) => RunningApp(deviceId: j['deviceId'] as String, state: j['state'] as String, dtdUri: j['dtdUri'] as String?);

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
