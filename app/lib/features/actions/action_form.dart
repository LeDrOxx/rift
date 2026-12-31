import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/host.dart' show baseName;
import '../../core/providers.dart';
import 'actions_model.dart';

/// What the user wants an action to do: the first question when adding one.
enum ActionGoal { control, open, script, shortcut }

typedef PickItem = ({String id, String name});

/// The answers given so far for a new action, or the changes to an existing one. Kept apart from the
/// screens, so going back and forth between steps loses nothing.
class ActionForm extends ChangeNotifier {
  ActionForm({this.action}) {
    final a = action;
    name = TextEditingController(text: a?.name)..addListener(notifyListeners);
    script = TextEditingController(text: a?.script)..addListener(notifyListeners);
    url = TextEditingController(text: a?.control == 'openUrl' ? a?.arg : null)..addListener(notifyListeners);
    if (a != null) {
      goal = switch (a.kind) {
        'script' => ActionGoal.script,
        'shortcut' => ActionGoal.shortcut,
        _ => a.control == 'openApp' || a.control == 'openUrl' ? ActionGoal.open : ActionGoal.control,
      };
      control = a.control;
      if (a.control == 'openApp') app = a.arg;
      if (a.control == 'volume') volume = double.tryParse(a.arg ?? '') ?? volume;
      shortcut = a.shortcut;
      cwd = a.cwd;
      file = a.file;
      icon = a.icon;
      timeoutSec = a.timeoutSec;
      window = a.window;
      confirm = a.confirm;
      pinned = a.draft || a.pinned;
      widget = a.widget;
    }
    _before = '${toFields()}';
  }

  /// Null for a new one.
  final RiftAction? action;
  late final TextEditingController name, script, url;
  ActionGoal? goal;
  String? control;
  double volume = 30;
  String? app;
  String? _appName;
  String? shortcut;
  String? cwd;
  String? file;
  String icon = 'bolt';

  /// Seconds; null for no limit.
  int? timeoutSec;

  /// Run a script in a terminal window on the computer, where it can be answered.
  bool window = true;
  bool confirm = false;
  bool pinned = true;
  bool widget = false;
  late final String _before;

  /// A name or icon the user chose isn't replaced when they pick something else to do.
  late bool _named = action != null;
  late bool _iconPicked = action != null;

  /// Asked for once per form: a PC can take a while to list its apps.
  Future<List<PickItem>>? _apps, _shortcuts;

  bool get draft => action?.draft ?? false;
  bool get changed => '${toFields()}' != _before;

  /// The computer always asks first before these.
  bool get asks => goal == ActionGoal.control && cutsConnection(control);

  void update(VoidCallback change) {
    change();
    notifyListeners();
  }

  void _suggest(String text, String i) {
    if (!_named) name.text = text;
    if (!_iconPicked) icon = i;
  }

  /// The user typed a name; an emptied field takes suggestions again.
  void renamed() => _named = name.text.trim().isNotEmpty;

  void pickIcon(String i) => update(() {
        icon = i;
        _iconPicked = true;
      });

  void pickGoal(ActionGoal g, List<String> controls) => update(() {
        // The same answer again keeps what came after it.
        if (g == goal) return;
        goal = g;
        control = g == ActionGoal.open ? (controls.contains('openApp') ? 'openApp' : 'openUrl') : null;
        app = _appName = shortcut = null;
        _suggest('', switch (g) { ActionGoal.script => 'terminal', ActionGoal.open => 'external-link', _ => 'bolt' });
      });

  void pickControl(String c) => update(() {
        control = c;
        _suggest(controlInfo(c).label, controlInfo(c).icon);
      });

  /// An app or a website.
  void pickOpens(String c) => update(() {
        control = c;
        if (c == 'openUrl') {
          urlTyped();
        } else {
          _suggest(_appName ?? '', 'external-link');
        }
      });

  void pickApp(PickItem a) => update(() {
        app = a.id;
        _appName = a.name;
        _suggest(a.name, 'external-link');
      });

  void pickShortcut(PickItem s) => update(() {
        shortcut = s.id;
        _suggest(s.name, 'layers');
      });

  void urlTyped() => _suggest((Uri.tryParse(address)?.host ?? '').replaceFirst(RegExp(r'^www\.'), ''), 'globe');

  /// "example.com" is what people type.
  String get address {
    final s = url.text.trim();
    return s.isEmpty || s.contains('://') ? s : 'https://$s';
  }

  bool get _addressOk {
    final u = Uri.tryParse(address);
    return u != null && !address.contains(RegExp(r'\s')) && (u.isScheme('http') || u.isScheme('https')) && u.host.isNotEmpty;
  }

  /// Whether it is settled what the action does.
  bool get targetOk => switch (goal) {
        null => false,
        ActionGoal.control => control != null,
        ActionGoal.open => control == 'openUrl' ? _addressOk : app != null,
        ActionGoal.script => file != null || script.text.trim().isNotEmpty,
        ActionGoal.shortcut => shortcut != null,
      };
  bool get nameOk => name.text.trim().isNotEmpty;

  /// What it does, in a few words.
  String get target => switch (goal) {
        null => '',
        ActionGoal.control => control == 'volume' ? 'Set the volume to ${volume.round()}%' : controlInfo(control).label,
        // Windows knows apps by an id nobody recognizes.
        ActionGoal.open => control == 'openUrl' ? address : 'Open ${_appName ?? (app == null || app!.contains('!') ? 'an app' : app)}',
        ActionGoal.script => file != null ? baseName(file!) : 'Your script',
        ActionGoal.shortcut => shortcut ?? '',
      };

  Future<List<PickItem>> apps(WidgetRef ref) => _apps ??= _load(ref, 'actions.apps', (a) => (id: (a as Map)['id'] as String, name: a['name'] as String));
  Future<List<PickItem>> shortcuts(WidgetRef ref) => _shortcuts ??= _load(ref, 'actions.shortcuts', (s) => (id: '$s', name: '$s'));
  void forgetLists() => update(() => _apps = _shortcuts = null);

  Future<List<PickItem>> _load(WidgetRef ref, String method, PickItem Function(Object?) item) async =>
      [for (final x in await ref.read(clientProvider)!.call(method) as List) item(x)];

  Map<String, dynamic> toFields() => {
        'id': ?action?.id,
        'name': name.text.trim(),
        'icon': icon,
        ...switch (goal) {
          ActionGoal.script => {'kind': 'script', 'script': script.text, 'file': file, 'cwd': cwd, 'timeoutSec': timeoutSec, 'window': window},
          ActionGoal.shortcut => {'kind': 'shortcut', 'shortcut': shortcut},
          _ => {
              'kind': 'control',
              'control': control,
              'arg': switch (control) { 'volume' => '${volume.round()}', 'openApp' => app, 'openUrl' => address, _ => null },
            },
        },
        'confirm': confirm,
        'pinned': pinned,
        'widget': widget,
        'draft': false,
      };

  @override
  void dispose() {
    name.dispose();
    script.dispose();
    url.dispose();
    super.dispose();
  }
}
