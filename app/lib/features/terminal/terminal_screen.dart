import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';

import '../../core/errors.dart';
import '../../core/host.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/skeleton.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../../core/app_icons.dart';

/// One shell on the computer, mirrored into an xterm view.
class _Shell {
  _Shell(this.id, this.title);
  final String id;
  String title;
  bool exited = false;
  final terminal = Terminal(maxLines: 5000);

  /// Selection made by long-pressing (a word) and dragging; copied with the Copy button.
  final controller = TerminalController();
}

/// Shells on the computer (`term.*`). They keep running on the computer while the phone is away;
/// coming back reattaches and redraws them from the agent's scrollback.
class TerminalScreen extends ConsumerStatefulWidget {
  const TerminalScreen({super.key});
  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> with WidgetsBindingObserver {
  final _shells = <_Shell>[];
  int _current = 0;
  bool _loading = true;
  String? _error;
  bool _ctrl = false;
  StreamSubscription? _notes;
  RiftClient? _client;
  final _focus = FocusNode();

  _Shell? get _shell => _shells.isEmpty ? null : _shells[_current.clamp(0, _shells.length - 1)];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notes?.cancel();
    _client?.removeListener(_onConn);
    for (final sh in _shells) {
      sh.controller.dispose();
    }
    _focus.dispose();
    super.dispose();
  }

  bool _wasConnected = false;
  void _onConn() {
    final c = _client;
    if (c == null) return;
    if (c.connected && !_wasConnected) unawaited(_attachAll());
    _wasConnected = c.connected;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Output that arrived while suspended may be lost: redraw from the agent's scrollback.
    if (s == AppLifecycleState.resumed && (_client?.connected ?? false)) unawaited(_attachAll());
  }

  Future<void> _start() async {
    final c = ref.read(clientProvider);
    if (c == null) return;
    _client = c;
    _wasConnected = c.connected;
    c.addListener(_onConn);
    _notes = c.notifications.listen((n) {
      final id = n.params['id'];
      final sh = _shells.where((s) => s.id == id).firstOrNull;
      if (sh == null) return;
      if (n.method == 'term.data') {
        sh.terminal.write(n.params['data'] as String? ?? '');
      } else if (n.method == 'term.exit') {
        setState(() => sh.exited = true);
        sh.terminal.write('\r\n\x1b[2m[process exited with code ${n.params['code']}]\x1b[0m\r\n');
      }
    });
    try {
      final list = await c.call('term.list') as List;
      for (final raw in list) {
        final m = Map<String, dynamic>.from(raw as Map);
        if (m['exited'] != null) continue;
        _shells.add(_wire(_Shell(m['id'] as String, m['title'] as String? ?? 'shell')));
      }
      if (_shells.isEmpty) {
        await _open();
      } else {
        await _attachAll();
      }
    } catch (e) {
      _error = friendlyError(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  _Shell _wire(_Shell sh) {
    sh.terminal.onOutput = (data) => _send(sh, data);
    // Rebuild so the Copy bar shows while there's a selection.
    sh.controller.addListener(() {
      if (mounted && sh == _shell) setState(() {});
    });
    sh.terminal.onResize = (w, h, _, _) {
      final c = _client;
      if (c != null && c.connected && !sh.exited) unawaited(c.call('term.resize', {'id': sh.id, 'cols': w, 'rows': h}).catchError((_) => null));
    };
    return sh;
  }

  /// Keyboard input to the shell. A sticky Ctrl turns the next letter into its control character.
  void _send(_Shell sh, String data) {
    if (_ctrl && data.length == 1) {
      final c = data.toLowerCase().codeUnitAt(0);
      if (c >= 0x61 && c <= 0x7a) data = String.fromCharCode(c - 0x60);
      setState(() => _ctrl = false);
    }
    final client = _client;
    if (client == null || sh.exited) return;
    unawaited(
      client.call('term.input', {'id': sh.id, 'data': data}).catchError((Object e) {
        if (mounted) showError(context, e);
        return null;
      }),
    );
  }

  Future<void> _attachAll() async {
    final c = _client;
    if (c == null) return;
    for (final sh in List.of(_shells)) {
      try {
        final r = await c.call('term.attach', {'id': sh.id, 'cols': sh.terminal.viewWidth, 'rows': sh.terminal.viewHeight}) as Map;
        // Full reset, then the scrollback: the screen looks exactly as it does on the computer.
        sh.terminal.write('\x1bc');
        sh.terminal.write(r['buffer'] as String? ?? '');
        if (r['exited'] != null) sh.exited = true;
      } on RpcException catch (e) {
        if (e.code == 'NOT_FOUND') _shells.remove(sh);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _open() async {
    final c = _client;
    if (c == null) return;
    try {
      final r = await c.call('term.open', {'cols': 80, 'rows': 30}) as Map;
      final sh = _wire(_Shell(r['id'] as String, r['title'] as String? ?? 'shell'));
      setState(() {
        _shells.add(sh);
        _current = _shells.length - 1;
      });
      // The view sizes itself after layout; tell the shell its real size.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (sh.terminal.viewWidth > 0) unawaited(c.call('term.resize', {'id': sh.id, 'cols': sh.terminal.viewWidth, 'rows': sh.terminal.viewHeight}).catchError((_) => null));
      });
      _focus.requestFocus();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _close(_Shell sh) async {
    if (!sh.exited && !await confirm(context, 'Close this terminal?', 'The shell and anything running in it on your ${Host.word} will stop.', ok: 'Close', destructive: true)) return;
    try {
      await _client?.call('term.close', {'id': sh.id});
    } catch (_) {}
    setState(() {
      _shells.remove(sh);
      _current = _current.clamp(0, _shells.isEmpty ? 0 : _shells.length - 1);
    });
    sh.controller.dispose();
  }

  /// Pastes the clipboard into the shell (bracketed when the shell asks for it, so a multi-line
  /// paste isn't run line by line).
  Future<void> _paste() async {
    final sh = _shell;
    if (sh == null || sh.exited) return;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Clipboard is empty'), duration: Duration(seconds: 2)));
      return;
    }
    HapticFeedback.selectionClick();
    sh.controller.clearSelection();
    sh.terminal.paste(text);
  }

  Future<void> _copy() async {
    final sh = _shell;
    final range = sh?.controller.selection;
    if (sh == null || range == null) return;
    final text = sh.terminal.buffer.getText(range).trimRight();
    await Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.selectionClick();
    sh.controller.clearSelection();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied'), duration: Duration(seconds: 1)));
  }

  void _selectAll() {
    final sh = _shell;
    if (sh == null) return;
    final b = sh.terminal.buffer;
    sh.controller.setSelection(b.createAnchor(0, 0), b.createAnchor(sh.terminal.viewWidth, b.height - 1));
  }

  void _key(TerminalKey k) {
    final sh = _shell;
    if (sh == null) return;
    HapticFeedback.selectionClick();
    sh.terminal.keyInput(k, ctrl: _ctrl);
    if (_ctrl) setState(() => _ctrl = false);
  }

  void _text(String t) {
    final sh = _shell;
    if (sh == null) return;
    HapticFeedback.selectionClick();
    _send(sh, t);
  }

  @override
  Widget build(BuildContext context) {
    final sh = _shell;
    return Scaffold(
      appBar: AppBar(
        title: Text('Terminal · ${Host.word}'),
        actions: [
          if (sh != null) IconButton(tooltip: 'Close terminal', icon: const AppIcon(AppIcons.close), onPressed: () => _close(sh)),
          IconButton(tooltip: 'New terminal', icon: const AppIcon(AppIcons.plus), onPressed: _open),
        ],
        bottom: _shells.length > 1
            ? PreferredSize(
                preferredSize: const Size.fromHeight(40),
                child: SizedBox(
                  height: 40,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      for (var i = 0; i < _shells.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(right: 6, bottom: 6),
                          child: ChoiceChip(
                            label: Text('${i + 1} · ${_shells[i].title}${_shells[i].exited ? ' (exited)' : ''}'),
                            selected: i == _current,
                            onSelected: (_) => setState(() => _current = i),
                          ),
                        ),
                    ],
                  ),
                ),
              )
            : null,
      ),
      body: Column(
        children: [
          const ConnectionBanner(),
          Expanded(
            child: _loading
                ? const ColoredBox(color: Color(0xFF101014), child: SkeletonCode())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: RiftColors.error),
                      ),
                    ),
                  )
                : sh == null
                ? Center(
                    child: FilledButton.icon(onPressed: _open, icon: const AppIcon(AppIcons.terminal), label: const Text('Open a terminal')),
                  )
                : Container(
                    color: const Color(0xFF101014),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: TerminalView(
                            sh.terminal,
                            key: ValueKey(sh.id),
                            controller: sh.controller,
                            focusNode: _focus,
                            autofocus: true,
                            keyboardType: TextInputType.visiblePassword,
                            deleteDetection: true,
                            padding: const EdgeInsets.all(6),
                            textStyle: const TerminalStyle(fontSize: 12.5, fontFamily: monoFont),
                            backgroundOpacity: 0,
                          ),
                        ),
                        if (sh.controller.selection != null)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: _SelectionBar(onCopy: _copy, onSelectAll: _selectAll, onClear: sh.controller.clearSelection),
                          ),
                      ],
                    ),
                  ),
          ),
          if (sh != null) _KeyBar(ctrl: _ctrl, onCtrl: () => setState(() => _ctrl = !_ctrl), onKey: _key, onText: _text, onPaste: _paste, onHideKeyboard: () => _focus.unfocus()),
        ],
      ),
    );
  }
}

/// Keys a phone keyboard doesn't have: Esc, Tab, a sticky Ctrl, arrows and shell punctuation.
class _KeyBar extends StatelessWidget {
  const _KeyBar({required this.ctrl, required this.onCtrl, required this.onKey, required this.onText, required this.onPaste, required this.onHideKeyboard});
  final bool ctrl;
  final VoidCallback onCtrl;
  final void Function(TerminalKey) onKey;
  final void Function(String) onText;
  final VoidCallback onPaste;
  final VoidCallback onHideKeyboard;

  @override
  Widget build(BuildContext context) {
    Widget key(String label, VoidCallback onTap, {bool on = false, AppIconData? icon}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Material(
        color: on ? RiftColors.accent : RiftColors.panel,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minWidth: 40),
            height: 38,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: icon != null
                ? AppIcon(icon, size: 18, color: on ? Colors.white : RiftColors.text)
                : Text(
                    label,
                    style: TextStyle(fontFamily: monoFont, fontSize: 13.5, color: on ? Colors.white : RiftColors.text),
                  ),
          ),
        ),
      ),
    );
    return Container(
      decoration: const BoxDecoration(
        color: RiftColors.sidebar,
        border: Border(top: BorderSide(color: RiftColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 50,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            children: [
              key('', onPaste, icon: AppIcons.paste),
              key('esc', () => onKey(TerminalKey.escape)),
              key('tab', () => onKey(TerminalKey.tab)),
              key('ctrl', onCtrl, on: ctrl),
              key('', () => onKey(TerminalKey.arrowUp), icon: AppIcons.chevronUp),
              key('', () => onKey(TerminalKey.arrowDown), icon: AppIcons.chevronDown),
              key('', () => onKey(TerminalKey.arrowLeft), icon: AppIcons.chevronLeft),
              key('', () => onKey(TerminalKey.arrowRight), icon: AppIcons.chevronRight),
              for (final t in ['|', '~', '/', '-', '_', '\$', '>', '&', '*']) key(t, () => onText(t)),
              key('^C', () => onText('\x03')),
              key('', onHideKeyboard, icon: AppIcons.keyboardHide),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown while text is selected (long-press a word, then drag): Copy, Select all, clear.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({required this.onCopy, required this.onSelectAll, required this.onClear});
  final VoidCallback onCopy;
  final VoidCallback onSelectAll;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    Widget btn(String label, AppIconData icon, VoidCallback onTap) => InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(icon, size: 16, color: RiftColors.text),
            if (label.isNotEmpty) ...[const SizedBox(width: 5), Text(label, style: const TextStyle(fontSize: 13, color: RiftColors.text))],
          ],
        ),
      ),
    );
    return Material(
      color: RiftColors.panel,
      elevation: 4,
      borderRadius: BorderRadius.circular(10),
      child: Row(mainAxisSize: MainAxisSize.min, children: [btn('Copy', AppIcons.copy, onCopy), btn('All', AppIcons.listChecks, onSelectAll), btn('', AppIcons.close, onClear)]),
    );
  }
}
