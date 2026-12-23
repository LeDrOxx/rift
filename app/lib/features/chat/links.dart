import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme.dart';
import 'chat_controller.dart';
import 'preview_sheet.dart';

/// Href scheme for file names Rift turned into links in Claude's text.
const fileScheme = 'riftfile:';

/// Opens a link from the chat. Web and app links go to the installed app or the browser
/// (universal links / App Links open e.g. ClickUp when it's installed); file references open a
/// preview sheet over the chat.
/// Without a [chat] (a Markdown file shown outside a conversation) file references do nothing.
Future<void> openLink(BuildContext context, ChatController? chat, String href) async {
  href = href.trim();
  if (href.isEmpty) return;
  if (href.startsWith(fileScheme)) return chat == null ? null : openFileRef(context, chat, Uri.decodeComponent(href.substring(fileScheme.length)));
  final uri = Uri.tryParse(href);
  final scheme = uri?.scheme.toLowerCase() ?? '';
  // No scheme (or a one-letter "scheme" like C:): a path in the project.
  // `main.dart:12` parses with scheme "main.dart".
  if (uri == null || scheme.length < 2 || scheme.contains('.')) return chat == null ? null : openFileRef(context, chat, href);
  if (scheme == 'file') return chat == null ? null : openFileRef(context, chat, uri.toFilePath());
  if (scheme == 'javascript' || scheme == 'data' || scheme == 'blob') return;
  var ok = false;
  try {
    ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text("Couldn't open that link")));
  }
}

final _url = RegExp(r'''https?://[^\s<>"'`\]\[)(}{]+''');

/// Text with its http(s) URLs as tappable spans. The caller owns [recognizers] and disposes them.
TextSpan linkifySpans(String text, TextStyle style, void Function(String url) onTap, List<TapGestureRecognizer> recognizers) {
  final spans = <InlineSpan>[];
  var at = 0;
  for (final m in _url.allMatches(text)) {
    var url = m.group(0)!;
    // Trailing punctuation is almost always the sentence's, not the URL's.
    while (url.isNotEmpty && '.,;:!?'.contains(url[url.length - 1])) {
      url = url.substring(0, url.length - 1);
    }
    if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
    final r = TapGestureRecognizer()..onTap = () => onTap(url);
    recognizers.add(r);
    spans.add(TextSpan(text: url, recognizer: r, style: const TextStyle(color: RiftColors.accentText, decoration: TextDecoration.underline, decorationColor: RiftColors.accentText)));
    at = m.start + url.length;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return TextSpan(style: style, children: spans);
}
