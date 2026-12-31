import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_icons.dart';
import '../../core/host.dart';
import '../../core/sheets.dart';
import '../../core/theme.dart';

/// Getting pushes on this phone: install ntfy, subscribe to the private topic, send a test.
class NotificationsSheet extends StatefulWidget {
  const NotificationsSheet({super.key, required this.server, required this.topic});
  final String server;
  final String topic;
  @override
  State<NotificationsSheet> createState() => _NotificationsSheetState();
}

class _NotificationsSheetState extends State<NotificationsSheet> {
  bool _sending = false, _copied = false;

  /// The last test: null before the first one.
  ({bool ok, String text})? _result;

  static final _store = Uri.parse(Platform.isIOS ? 'https://apps.apple.com/app/ntfy/id1625396347' : 'https://play.google.com/store/apps/details?id=io.heckel.ntfy');

  Future<bool> _launch(Uri u) async {
    try {
      return await launchUrl(u, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  Future<void> _subscribe() async {
    if (!await _launch(Uri.parse('ntfy://${Uri.parse(widget.server).authority}/${widget.topic}'))) await _launch(_store);
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.topic));
    if (mounted) setState(() => _copied = true);
  }

  Future<void> _test() async {
    setState(() {
      _sending = true;
      _result = null;
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    ({bool ok, String text}) result;
    try {
      final req = await client.postUrl(Uri.parse('${widget.server.replaceAll(RegExp(r'/+$'), '')}/${widget.topic}'));
      req.headers.set('Title', 'Rift Test');
      req.headers.set('Priority', '4');
      req.headers.set('Tags', 'bell');
      req.add(utf8.encode('Test notification from Rift! Push notifications are working.'));
      final res = await req.close().timeout(const Duration(seconds: 15));
      result = res.statusCode >= 200 && res.statusCode < 300
          ? (ok: true, text: 'Sent. It should arrive in a few seconds.')
          : (ok: false, text: 'The ntfy server answered with an error (HTTP ${res.statusCode}).');
    } catch (_) {
      result = (ok: false, text: "Couldn't reach the ntfy server. Check your connection and try again.");
    } finally {
      client.close(force: true);
    }
    if (mounted) {
      setState(() {
        _sending = false;
        _result = result;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.parse(widget.server).authority;
    final r = _result;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SheetHeader(title: 'Set up on this $phoneWord', description: 'Rift sends pushes through ntfy, a free app. They never include code, commands or file paths.'),
          _Step(
            number: 1,
            title: 'Install ntfy',
            child: OutlinedButton.icon(
              onPressed: () => _launch(_store),
              icon: const AppIcon(AppIcons.externalLink, size: 16),
              label: Text(Platform.isIOS ? 'Open App Store' : 'Open Google Play'),
            ),
          ),
          _Step(
            number: 2,
            title: 'Subscribe to your private topic',
            detail: 'If ntfy opens without it, add the topic by hand${host == 'ntfy.sh' ? '' : ' with the server $host'}.',
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                padding: const EdgeInsets.only(left: 12),
                decoration: BoxDecoration(color: RiftColors.panel, borderRadius: BorderRadius.circular(10), border: Border.all(color: RiftColors.border)),
                child: Row(children: [
                  Expanded(child: Text(widget.topic, style: const TextStyle(fontFamily: monoFont, fontSize: 12.5))),
                  IconButton(
                    tooltip: _copied ? 'Copied' : 'Copy topic',
                    onPressed: _copy,
                    icon: AppIcon(_copied ? AppIcons.check : AppIcons.copy, size: 18, color: _copied ? RiftColors.added : null),
                  ),
                ]),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: _subscribe, icon: const AppIcon(AppIcons.bell, size: 16), label: const Text('Open in ntfy')),
            ]),
          ),
          _Step(
            number: 3,
            title: 'Check that it works',
            last: true,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FilledButton.icon(
                onPressed: _sending ? null : _test,
                icon: _sending ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const AppIcon(AppIcons.send, size: 16),
                label: Text(_sending ? 'Sending…' : 'Send a test'),
              ),
              if (r != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(r.text, style: TextStyle(fontSize: 12.5, height: 1.35, color: r.ok ? RiftColors.added : RiftColors.error)),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.title, this.detail, required this.child, this.last = false});
  final int number;
  final String title;
  final String? detail;
  final Widget child;
  final bool last;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(12, 4, 12, last ? 0 : 18),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 26,
            height: 26,
            decoration: const BoxDecoration(color: RiftColors.accentSoft, shape: BoxShape.circle),
            child: Center(child: Text('$number', textScaler: TextScaler.noScaling, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RiftColors.accentText))),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 3), child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
              if (detail != null)
                Padding(padding: const EdgeInsets.only(top: 2), child: Text(detail!, style: const TextStyle(fontSize: 12.5, height: 1.35, color: RiftColors.textDim))),
              const SizedBox(height: 8),
              child,
            ]),
          ),
        ]),
      );
}
