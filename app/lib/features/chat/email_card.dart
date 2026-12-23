import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/theme.dart';
import 'chat_controller.dart';

/// An email Claude sent, replied to, forwarded or drafted through a mail connector (Gmail),
/// read from the tool call's input and result. The chat webview has the same card (`emailInfo`).
class EmailInfo {
  EmailInfo._({required this.kind, required this.to, required this.cc, required this.bcc, required this.subject, required this.body, required this.attachments});

  /// "Sent", "Reply", "Reply all", "Forward", "Draft", "Sent draft".
  final String kind;
  final List<String> to, cc, bcc;
  final String subject, body;
  final List<({String name, int? size})> attachments;

  static final _tool = RegExp(r'^mcp__[^_].*gmail[^_]*__(send_message|reply|forward|create_draft|update_draft)$', caseSensitive: false);

  static EmailInfo? from(ChatItem it) {
    final m = _tool.firstMatch(it.text);
    if (m == null || it.data['_truncated'] == true) return null;
    final d = it.data;
    List<String> list(String k) => [for (final v in (d[k] is List ? d[k] as List : const [])) if ('$v'.isNotEmpty) '$v'];
    final op = m.group(1)!.toLowerCase();
    final kind = switch (op) {
      'reply' => d['replyAll'] == true ? 'Reply all' : 'Reply',
      'forward' => 'Forward',
      'create_draft' || 'update_draft' => 'Draft',
      _ => d['draftId'] != null ? 'Sent draft' : (d['replyThreadId'] ?? d['replyToMessageId']) != null ? 'Reply' : 'Sent',
    };
    final text = '${d['body'] ?? d['forwardText'] ?? ''}'.trim();
    return EmailInfo._(
      kind: kind,
      to: list('to'),
      cc: list('cc'),
      bcc: list('bcc'),
      subject: '${d['subject'] ?? ''}'.trim(),
      body: text.isNotEmpty ? text : htmlToText('${d['htmlBody'] ?? ''}'),
      attachments: [
        for (final a in (d['attachments'] is List ? d['attachments'] as List : const []).whereType<Map>())
          (name: '${a['filename'] ?? 'attachment'}', size: (a['size'] as num?)?.toInt()),
      ],
    );
  }

}

/// Plain text of an HTML email body: block tags become line breaks, the rest is dropped.
String htmlToText(String html) => html
    .replaceAll(RegExp(r'<(script|style)[^>]*>[\s\S]*?</\1>', caseSensitive: false), '')
    .replaceAll(RegExp(r'<br\s*/?>|</(p|div|li|h\d|tr)>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<li[^>]*>', caseSensitive: false), '• ')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&')
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();

String fileSize(int bytes) => bytes < 1024 ? '$bytes B' : bytes < 1024 * 1024 ? '${(bytes / 1024).toStringAsFixed(0)} KB' : '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';

/// Mail-style card for an [EmailInfo]: status, To/Cc/Bcc, subject, body preview, attachments, 
class EmailCard extends StatefulWidget {
  const EmailCard({super.key, required this.item, required this.email, required this.chat});
  final ChatItem item;
  final EmailInfo email;
  final ChatController chat;
  @override
  State<EmailCard> createState() => _EmailCardState();
}

class _EmailCardState extends State<EmailCard> {
  bool _expanded = false;
  static const _previewLines = 4;

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final e = widget.email;
    final running = !it.done;
    final status = running ? (e.kind.startsWith('Draft') ? 'Saving…' : 'Sending…') : it.isError ? 'Failed' : e.kind;
    final statusColor = running ? RiftColors.accentText : it.isError ? RiftColors.error : e.kind == 'Draft' ? RiftColors.textDim : RiftColors.added;
    final long = e.body.split('\n').length > _previewLines || e.body.length > 280;


    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: RiftColors.sidebar,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: it.isError ? RiftColors.error.withValues(alpha: .5) : RiftColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Status bar: icon, kind, full-screen button.
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 6, 0),
          child: Row(children: [
            AppIcon(e.kind == 'Draft' ? AppIcons.noteEdit : AppIcons.send, size: 15, color: statusColor),
            const SizedBox(width: 6),
            Text(status, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: statusColor)),
            const Spacer(),
            IconButton(
              tooltip: 'Open full screen',
              visualDensity: VisualDensity.compact,
              icon: const AppIcon(AppIcons.maximize, size: 16, color: RiftColors.textDim),
              onPressed: () => EmailScreen.open(context, item: it, email: e, chat: widget.chat),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (e.subject.isNotEmpty) Text(e.subject, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: RiftColors.text)),
            const SizedBox(height: 4),
            ..._recipients(e),
          ]),
        ),
        if (e.body.isNotEmpty) ...[
          const Divider(height: 1),
          InkWell(
            onTap: long ? () => setState(() => _expanded = !_expanded) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SelectableText.rich(
                  TextSpan(text: _expanded || !long ? e.body : _preview(e.body)),
                  style: const TextStyle(fontSize: 13.5, height: 1.4, color: RiftColors.text),
                  onTap: long ? () => setState(() => _expanded = !_expanded) : null,
                ),
                if (long)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(_expanded ? 'Show less' : 'Show more', style: const TextStyle(fontSize: 12, color: RiftColors.accentText)),
                  ),
              ]),
            ),
          ),
        ],
        if (e.attachments.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 10), child: _Attachments(e)),
        if (it.isError && (it.output ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Text(it.output!, style: const TextStyle(fontSize: 12.5, color: RiftColors.error)),
          ),
      ]),
    );
  }

  String _preview(String body) {
    final lines = body.split('\n').take(_previewLines).join('\n');
    return lines.length > 280 ? '${lines.substring(0, 280).trimRight()}…' : '$lines…';
  }
}

List<Widget> _recipients(EmailInfo e, {double size = 12.5}) => [
      for (final (label, who) in [('To', e.to), ('Cc', e.cc), ('Bcc', e.bcc)])
        if (who.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: size * 2.8, child: Text(label, style: TextStyle(fontSize: size, color: RiftColors.textDim))),
              Expanded(child: SelectableText(who.join(', '), style: TextStyle(fontSize: size, color: RiftColors.text))),
            ]),
          ),
    ];

class _Attachments extends StatelessWidget {
  const _Attachments(this.email);
  final EmailInfo email;
  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, children: [
        for (final a in email.attachments)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(6), border: Border.all(color: RiftColors.border)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const AppIcon(AppIcons.file, size: 13, color: RiftColors.textDim),
              const SizedBox(width: 5),
              Text(a.name, style: const TextStyle(fontSize: 12, color: RiftColors.text)),
              if (a.size != null) Text('  ${fileSize(a.size!)}', style: const TextStyle(fontSize: 11.5, color: RiftColors.textDim)),
            ]),
          ),
      ]);
}

/// The email on its own screen, like the plan: easier to read than inside a chat card.
class EmailScreen extends StatelessWidget {
  const EmailScreen({super.key, required this.item, required this.email, required this.chat});
  final ChatItem item;
  final EmailInfo email;
  final ChatController chat;

  static Future<void> open(BuildContext context, {required ChatItem item, required EmailInfo email, required ChatController chat}) =>
      Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => EmailScreen(item: item, email: email, chat: chat)));

  @override
  Widget build(BuildContext context) {
    final e = email;
    final status = !item.done ? (e.kind.startsWith('Draft') ? 'Saving…' : 'Sending…') : item.isError ? 'Failed' : e.kind;
    return Scaffold(
      appBar: AppBar(
        title: Text(status),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(18, 8, 18, 32), children: [
        if (e.subject.isNotEmpty) SelectableText(e.subject, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: RiftColors.text)),
        const SizedBox(height: 8),
        ..._recipients(e, size: 14),
        if (e.attachments.isNotEmpty) ...[const SizedBox(height: 12), _Attachments(e)],
        const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: Divider(height: 1)),
        SelectableText(e.body.isEmpty ? '(no body)' : e.body, style: TextStyle(fontSize: 15, height: 1.5, color: e.body.isEmpty ? RiftColors.textDim : RiftColors.text)),
        if (item.isError && (item.output ?? '').isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(item.output!, style: const TextStyle(fontSize: 13, color: RiftColors.error)),
        ],
      ]),
    );
  }
}
