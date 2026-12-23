import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import '../changes/code_view.dart';

/// A file-editing tool call's change, as sent by the agent (`patch` on tool events).
class FilePatch {
  FilePatch.fromJson(Map j)
      : path = '${j['path'] ?? ''}',
        added = (j['added'] as num?)?.toInt() ?? 0,
        removed = (j['removed'] as num?)?.toInt() ?? 0,
        created = j['created'] == true,
        deleted = j['deleted'] == true,
        truncated = j['truncated'] == true,
        hunks = [for (final h in (j['hunks'] as List? ?? const []).cast<Map>()) (oldStart: (h['oldStart'] as num?)?.toInt() ?? 0, newStart: (h['newStart'] as num?)?.toInt() ?? 0, lines: (h['lines'] as List? ?? const []).cast<String>())];

  static FilePatch? tryParse(Object? j) => j is Map && j['hunks'] is List ? FilePatch.fromJson(j) : null;

  final String path;
  final int added;
  final int removed;
  final bool created;
  final bool deleted;
  final bool truncated;
  final List<({int oldStart, int newStart, List<String> lines})> hunks;

  /// Line numbers are known only for Claude Code's real patch (not one rebuilt from the input).
  bool get numbered => hunks.any((h) => h.oldStart > 0 || h.newStart > 0);

  List<DiffLine> toDiffLines() {
    final out = <DiffLine>[];
    final nums = numbered;
    for (var i = 0; i < hunks.length; i++) {
      final h = hunks[i];
      if (i > 0) out.add(DiffLine(DiffLineType.hunk, nums ? '@@ -${h.oldStart} +${h.newStart} @@' : '⋯'));
      var o = h.oldStart, n = h.newStart;
      for (final raw in h.lines) {
        final t = raw.isEmpty ? '' : raw.substring(1);
        if (raw.startsWith('+')) {
          out.add(DiffLine(DiffLineType.add, t, newNo: nums ? n++ : null));
        } else if (raw.startsWith('-')) {
          out.add(DiffLine(DiffLineType.del, t, oldNo: nums ? o++ : null));
        } else {
          out.add(DiffLine(DiffLineType.ctx, t, oldNo: nums ? o++ : null, newNo: nums ? n++ : null));
        }
      }
    }
    return markInlineChanges(out);
  }

  /// New-file line numbers this change added (empty when the patch carries no line numbers).
  Set<int> get addedLines {
    if (!numbered) return const {};
    final out = <int>{};
    for (final h in hunks) {
      var n = h.newStart;
      for (final raw in h.lines) {
        if (raw.startsWith('+')) {
          out.add(n++);
        } else if (!raw.startsWith('-')) {
          n++;
        }
      }
    }
    return out;
  }
}

/// "+12 −3" in diff colours.
class DiffCounts extends StatelessWidget {
  const DiffCounts(this.patch, {super.key});
  final FilePatch patch;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        if (patch.added > 0 || patch.removed == 0) Text('+${patch.added}', style: const TextStyle(color: RiftColors.added, fontFamily: monoFont, fontSize: 12)),
        if (patch.added > 0 && patch.removed > 0) const SizedBox(width: 5),
        if (patch.removed > 0) Text('−${patch.removed}', style: const TextStyle(color: RiftColors.removed, fontFamily: monoFont, fontSize: 12)),
      ]);
}

/// A diff drawn inline (not virtualised): the first [maxLines] lines, one horizontal scroll.
class InlineDiff extends StatelessWidget {
  const InlineDiff({super.key, required this.patch, this.maxLines, this.onMore});
  final FilePatch patch;
  final int? maxLines;
  /// Tapping "N more lines".
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final all = patch.toDiffLines();
    final shown = maxLines == null || all.length <= maxLines! ? all : all.sublist(0, maxLines!);
    final hidden = all.length - shown.length;
    final nums = patch.numbered;
    final lang = languageFor(patch.path);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: RiftColors.sidebar, borderRadius: BorderRadius.circular(8), border: Border.all(color: RiftColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: diffWidth(shown, numbers: nums).clamp(box.maxWidth, 20000.0),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final l in shown) diffRow(l, lang, numbers: nums)]),
              ),
            ),
          ),
        ),
        if (hidden > 0 || (maxLines == null && patch.truncated))
          InkWell(
            onTap: hidden > 0 ? onMore : null,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: RiftColors.border))),
              child: Text(
                hidden > 0 ? 'Show $hidden more line${hidden == 1 ? '' : 's'}' : 'Diff shortened. Open the file to see everything.',
                style: TextStyle(fontSize: 12, color: hidden > 0 ? RiftColors.accentText : RiftColors.textDim),
              ),
            ),
          ),
      ]),
    );
  }
}
