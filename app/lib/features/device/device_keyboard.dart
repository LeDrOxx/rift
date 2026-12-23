import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import 'video_client.dart';
import '../../core/app_icons.dart';

/// Hardware keys forwarded to the device as named `key` events.
final _namedKeys = <LogicalKeyboardKey, String>{
  LogicalKeyboardKey.backspace: 'backspace',
  LogicalKeyboardKey.enter: 'enter',
  LogicalKeyboardKey.numpadEnter: 'enter',
  LogicalKeyboardKey.tab: 'tab',
  LogicalKeyboardKey.escape: 'escape',
  LogicalKeyboardKey.arrowLeft: 'left',
  LogicalKeyboardKey.arrowRight: 'right',
  LogicalKeyboardKey.arrowUp: 'up',
  LogicalKeyboardKey.arrowDown: 'down',
  LogicalKeyboardKey.delete: 'delete',
  LogicalKeyboardKey.space: 'space',
};

/// Routes hardware keyboard events directly to the simulator over the video client.
KeyEventResult handleHardwareKey(KeyEvent event, VideoClient video) {
  // KeyRepeatEvent lets held keys (backspace, arrows) repeat on the device.
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;

  final key = event.logicalKey;
  final hw = HardwareKeyboard.instance;
  final shortcutMod = hw.isMetaPressed || hw.isControlPressed;

  // Cmd+V / Ctrl+V pastes the phone clipboard into the device.
  if (shortcutMod && key == LogicalKeyboardKey.keyV) {
    if (event is KeyDownEvent) {
      Clipboard.getData(Clipboard.kTextPlain).then((data) {
        final text = data?.text;
        if (text != null && text.isNotEmpty) video.input({'type': 'text', 'text': text});
      });
    }
    return KeyEventResult.handled;
  }
  // Other Cmd/Ctrl shortcuts aren't forwarded (they'd otherwise type their letter).
  if (shortcutMod) return KeyEventResult.ignored;

  final named = _namedKeys[key];
  if (named != null) {
    video.input({'type': 'key', 'key': named});
    return KeyEventResult.handled;
  }

  // Printable characters (letters, numbers, symbols, Alt/Option-composed characters).
  final char = event.character;
  if (char != null && char.isNotEmpty && char.codeUnitAt(0) >= 32 && char.codeUnitAt(0) != 127) {
    video.input({'type': 'text', 'text': char});
    return KeyEventResult.handled;
  }

  return KeyEventResult.ignored;
}

/// An interactive accessory bar for direct keyboard control from the phone/tablet to the simulator.
///
/// Features:
/// - Quick keys: Esc, Tab, Arrow keys (← → ↑ ↓), Backspace (with hold-to-repeat), Enter, Paste, and Hide.
/// - Live text conduit: each character typed streams immediately over the WebRTC data channel,
///   with instant diffing for deletions and multi-character pastes/autocorrect.
class DeviceKeyboardBar extends StatefulWidget {
  const DeviceKeyboardBar({super.key, required this.video, required this.onClose, this.focusNode});

  final VideoClient video;
  final VoidCallback onClose;
  final FocusNode? focusNode;

  @override
  State<DeviceKeyboardBar> createState() => _DeviceKeyboardBarState();
}

class _DeviceKeyboardBarState extends State<DeviceKeyboardBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _ownsFocus = false;
  String _lastText = '';
  Timer? _repeatTimer;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController()..addListener(_pinCursorToEnd);
    if (widget.focusNode != null) {
      _focusNode = widget.focusNode!;
    } else {
      _focusNode = FocusNode();
      _ownsFocus = true;
    }

    // Auto-focus so the OS soft keyboard slides up immediately.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    _controller.dispose();
    if (_ownsFocus) _focusNode.dispose();
    super.dispose();
  }

  /// The device's cursor always sits after the last character we sent, so keep the
  /// local cursor at the end too; otherwise mid-text edits would land in the wrong place.
  void _pinCursorToEnd() {
    final v = _controller.value;
    final end = v.text.length;
    if (v.composing.isValid) return; // let IME composition (e.g. CJK) finish first
    if (v.selection.isCollapsed && v.selection.baseOffset == end) return;
    _controller.selection = TextSelection.collapsed(offset: end);
  }

  void _onTextChanged(String newText) {
    if (newText == _lastText) return;

    // Diff by code points so an emoji (surrogate pair) counts as one backspace.
    final oldR = _lastText.runes.toList();
    final newR = newText.runes.toList();

    // Find common prefix
    int p = 0;
    final minLen = min(oldR.length, newR.length);
    while (p < minLen && oldR[p] == newR[p]) {
      p++;
    }

    // Find non-overlapping common suffix
    int s = 0;
    while (s < (minLen - p) && oldR[oldR.length - 1 - s] == newR[newR.length - 1 - s]) {
      s++;
    }

    final deletedCount = oldR.length - p - s;
    final inserted = String.fromCharCodes(newR.sublist(p, newR.length - s));

    for (int i = 0; i < deletedCount; i++) {
      widget.video.input({'type': 'key', 'key': 'backspace'});
    }

    if (inserted.isNotEmpty) {
      widget.video.input({'type': 'text', 'text': inserted});
    }

    final hadText = _lastText.isNotEmpty;
    _lastText = newText;
    if (hadText != newText.isNotEmpty) setState(() {}); // show/hide the clear button
  }

  /// Hardware keys pressed while the text field has focus: keys that would only move the
  /// local cursor or focus are sent to the device instead. Typing and backspace go through
  /// the field (and [_onTextChanged]) so the two stay in sync.
  KeyEventResult _onFieldKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    if (hw.isMetaPressed || hw.isControlPressed || hw.isAltPressed) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.tab) {
      _tab();
    } else if (k == LogicalKeyboardKey.escape) {
      _esc();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _arrow('left');
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _arrow('right');
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _arrow('up');
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _arrow('down');
    } else if (k == LogicalKeyboardKey.delete) {
      widget.video.input({'type': 'key', 'key': 'delete'});
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _submit() {
    HapticFeedback.selectionClick();
    widget.video.input({'type': 'key', 'key': 'enter'});
    _reset();
  }

  void _tab() {
    HapticFeedback.selectionClick();
    widget.video.input({'type': 'key', 'key': 'tab'});
    _reset();
  }

  /// Empties the local field without touching the device's text.
  void _reset() {
    final hadText = _lastText.isNotEmpty;
    _lastText = '';
    _controller.clear();
    if (hadText) setState(() {});
  }

  void _esc() {
    HapticFeedback.selectionClick();
    widget.video.input({'type': 'key', 'key': 'escape'});
  }

  void _arrow(String dir) {
    HapticFeedback.selectionClick();
    widget.video.input({'type': 'key', 'key': dir});
  }

  void _backspace() {
    HapticFeedback.selectionClick();
    widget.video.input({'type': 'key', 'key': 'backspace'});
    if (_controller.text.isNotEmpty) {
      final r = _controller.text.runes.toList();
      final newT = String.fromCharCodes(r.sublist(0, r.length - 1));
      final hadText = _lastText.isNotEmpty;
      _lastText = newT;
      if (hadText != newT.isNotEmpty) setState(() {});
      _controller.value = TextEditingValue(
        text: newT,
        selection: TextSelection.collapsed(offset: newT.length),
      );
    }
  }

  void _startBackspaceRepeat() {
    _backspace();
    _repeatTimer?.cancel();
    _repeatTimer = Timer.periodic(const Duration(milliseconds: 85), (_) => _backspace());
  }

  void _stopBackspaceRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  Future<void> _paste() async {
    HapticFeedback.selectionClick();
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) {
      widget.video.input({'type': 'text', 'text': text});
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(duration: Duration(milliseconds: 600), content: Text('Pasted to device')));
      }
    }
  }

  void _clear() {
    HapticFeedback.selectionClick();
    _reset();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: RiftColors.sidebar,
        border: Border(top: BorderSide(color: RiftColors.border)),
      ),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Quick actions row
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _KeyBtn(label: 'Esc', onTap: _esc),
                const SizedBox(width: 6),
                _KeyBtn(label: 'Tab', onTap: _tab),
                const SizedBox(width: 6),
                _KeyBtn(icon: AppIcons.arrowLeft, tooltip: 'Left arrow', onTap: () => _arrow('left')),
                const SizedBox(width: 6),
                _KeyBtn(icon: AppIcons.arrowRight, tooltip: 'Right arrow', onTap: () => _arrow('right')),
                const SizedBox(width: 6),
                _KeyBtn(icon: AppIcons.arrowUp, tooltip: 'Up arrow', onTap: () => _arrow('up')),
                const SizedBox(width: 6),
                _KeyBtn(icon: AppIcons.arrowDown, tooltip: 'Down arrow', onTap: () => _arrow('down')),
                const SizedBox(width: 6),
                _BackspaceBtn(
                  onTap: _backspace,
                  onLongPressStart: _startBackspaceRepeat,
                  onLongPressEnd: _stopBackspaceRepeat,
                ),
                const SizedBox(width: 6),
                _KeyBtn(label: '↵ Enter', onTap: _submit),
                const SizedBox(width: 6),
                _KeyBtn(icon: AppIcons.paste, label: 'Paste', onTap: _paste),
                const SizedBox(width: 6),
                _KeyBtn(icon: AppIcons.keyboardHide, label: 'Hide', onTap: widget.onClose),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // Live typing conduit
          Container(
            height: 38,
            decoration: BoxDecoration(
              color: RiftColors.panel,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: RiftColors.border),
            ),
            child: Row(
              children: [
                const SizedBox(width: 8),
                const AppIcon(AppIcons.chevronRight, size: 18, color: RiftColors.accentText),
                const SizedBox(width: 4),
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onFieldKey,
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      onChanged: _onTextChanged,
                      onSubmitted: (_) => _submit(),
                      autocorrect: false,
                      enableSuggestions: false,
                      style: const TextStyle(fontSize: 14, color: RiftColors.text),
                      decoration: const InputDecoration(
                        hintText: 'Direct typing to device…',
                        hintStyle: TextStyle(fontSize: 13, color: RiftColors.textDim),
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(vertical: 8),
                      ),
                    ),
                  ),
                ),
                if (_controller.text.isNotEmpty)
                  IconButton(
                    icon: const AppIcon(AppIcons.close, size: 16, color: RiftColors.textDim),
                    tooltip: 'Clear input',
                    onPressed: _clear,
                  ),
                IconButton(
                  icon: const AppIcon(AppIcons.send, size: 18, color: RiftColors.accentText),
                  tooltip: 'Send Enter',
                  onPressed: _submit,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyBtn extends StatelessWidget {
  const _KeyBtn({this.label, this.icon, this.tooltip, required this.onTap});

  final String? label;
  final AppIconData? icon;
  final String? tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    Widget child = Material(
      color: RiftColors.panel,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                AppIcon(icon, size: 15, color: RiftColors.text),
                if (label != null) const SizedBox(width: 4),
              ],
              if (label != null)
                Text(
                  label!,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RiftColors.text),
                ),
            ],
          ),
        ),
      ),
    );
    if (tooltip != null) child = Tooltip(message: tooltip!, child: child);
    return child;
  }
}

class _BackspaceBtn extends StatelessWidget {
  const _BackspaceBtn({required this.onTap, required this.onLongPressStart, required this.onLongPressEnd});

  final VoidCallback onTap;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Backspace (hold to repeat)',
      child: Material(
        color: RiftColors.panel,
        borderRadius: BorderRadius.circular(6),
        child: GestureDetector(
          onTap: onTap,
          onLongPressStart: (_) => onLongPressStart(),
          onLongPressEnd: (_) => onLongPressEnd(),
          onLongPressCancel: onLongPressEnd,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(AppIcons.deleteKey, size: 14, color: RiftColors.text),
                SizedBox(width: 4),
                Text(
                  '⌫',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RiftColors.text),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
