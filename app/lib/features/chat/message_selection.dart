import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Keeps line breaks in text copied from a selection. Flutter joins the selected paragraphs with
/// nothing in between ("…reported.Three questions"); this puts back the breaks seen on screen.
class SelectionLines extends StatefulWidget {
  const SelectionLines({super.key, required this.child, this.trailingBreak = false});
  final Widget child;

  /// Ends the text with a blank line, so a selection running into the next message stays apart.
  final bool trailingBreak;
  @override
  State<SelectionLines> createState() => _SelectionLinesState();
}

class _SelectionLinesState extends State<SelectionLines> {
  late final _delegate = _LinesDelegate(widget.trailingBreak);

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer(delegate: _delegate, child: widget.child);
}

class _LinesDelegate extends StaticSelectionContainerDelegate {
  _LinesDelegate(this.trailingBreak);
  final bool trailingBreak;

  static final _marker = RegExp(r'^(?:•|\d+\.)$');

  Rect _rect(Selectable s) => MatrixUtils.transformRect(getTransformFrom(s), Offset.zero & s.size);

  @override
  SelectedContent? getSelectedContent() {
    final out = StringBuffer();
    Rect? last;
    for (final s in selectables) {
      final text = s.getSelectedContent()?.plainText ?? '';
      if (text.isEmpty) continue;
      final rect = _rect(s);
      if (last != null) {
        final gap = rect.top - last.bottom;
        out.write(gap < -2 ? ' ' : gap < 4 || _marker.hasMatch(text.trim()) ? '\n' : '\n\n');
      }
      out.write(text);
      last = rect;
    }
    if (last == null) return null;
    if (trailingBreak) out.write('\n\n');
    return SelectedContent(plainText: out.toString());
  }
}

/// The chat's text selection: one area for the whole conversation, with a long-press menu that can
/// also copy the whole message under the finger.
class MessageSelectionArea extends StatefulWidget {
  const MessageSelectionArea({super.key, required this.child, required this.message});
  final Widget child;

  /// The full text of the message last touched, or null when it isn't a message.
  final String? Function() message;
  @override
  State<MessageSelectionArea> createState() => _MessageSelectionAreaState();
}

class _MessageSelectionAreaState extends State<MessageSelectionArea> {
  String _selected = '';

  Widget _menu(BuildContext context, SelectableRegionState region) {
    final message = widget.message();
    final items = <ContextMenuButtonItem>[];
    for (final item in region.contextMenuButtonItems) {
      switch (item.type) {
        case ContextMenuButtonType.copy:
          items.add(item.copyWith(onPressed: () {
            final text = _selected.trim();
            item.onPressed?.call();
            // Replaces what the default copy wrote, which ends with the message's trailing break.
            if (text.isNotEmpty) Clipboard.setData(ClipboardData(text: text));
          }));
          if (message != null) {
            items.add(ContextMenuButtonItem(
              label: 'Copy message',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: message));
                HapticFeedback.selectionClick();
                region.hideToolbar();
                region.clearSelection();
              },
            ));
          }
        // It would select every message loaded so far, not this one.
        case ContextMenuButtonType.selectAll:
          break;
        default:
          items.add(item);
      }
    }
    return AdaptiveTextSelectionToolbar.buttonItems(anchors: region.contextMenuAnchors, buttonItems: items);
  }

  @override
  Widget build(BuildContext context) => SelectionArea(
        onSelectionChanged: (c) => _selected = c?.plainText ?? '',
        contextMenuBuilder: _menu,
        child: widget.child,
      );
}
