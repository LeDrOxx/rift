import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/errors.dart';
import '../../core/rpc_client.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

/// Scan the QR printed by `rift pair` on the Mac (or paste the rift://pair link).
class PairScreen extends ConsumerStatefulWidget {
  const PairScreen({super.key, this.initialLink});
  final String? initialLink;
  @override
  ConsumerState<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends ConsumerState<PairScreen> {
  final _scanner = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  final _paste = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialLink != null) WidgetsBinding.instance.addPostFrameCallback((_) => _handle(widget.initialLink!));
  }

  /// A pairing link opened while this screen was already showing.
  @override
  void didUpdateWidget(PairScreen old) {
    super.didUpdateWidget(old);
    final link = widget.initialLink;
    if (link != null && link != old.initialLink) WidgetsBinding.instance.addPostFrameCallback((_) => _handle(link));
  }

  @override
  void dispose() {
    _scanner.dispose();
    _paste.dispose();
    super.dispose();
  }

  Future<void> _handle(String raw) async {
    if (_busy) return;
    final uri = Uri.tryParse(raw.trim());
    final host = uri?.queryParameters['host'];
    final code = uri?.queryParameters['code'];
    if (uri == null || uri.scheme != 'rift' || uri.host != 'pair' || host == null || code == null) {
      setState(() => _error = "That isn't a Rift pairing code. Scan the QR code in the Rift desktop app (or run `rift pair`) on your computer.");
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    await _scanner.stop();
    try {
      final ip = uri.queryParameters['ip'];
      await ref.read(pairingProvider.notifier).pair(host, code, Platform.isIOS ? 'iPhone' : 'Android phone', ip: ip != null && RegExp(r'^100\.\d+\.\d+\.\d+$').hasMatch(ip) ? ip : null);
      if (mounted) context.go('/home');
    } catch (e) {
      final msg = e.toString();
      final hint = msg.contains('host lookup')
          ? "This $phoneWord can't resolve $host. In the Tailscale app: VPN on and \"Use Tailscale DNS\" enabled."
          : msg.contains('Timeout') || msg.contains('Socket')
              ? "Can't reach $host. Make sure the computer is awake, the Rift desktop app is running and its setup is complete, and Tailscale is on here with the same account."
              : e is RpcException
                  ? friendlyError(e)
                  : null;
      if (!mounted) return;
      // Always show the underlying error too, so problems are diagnosable from the phone.
      setState(() => _error = hint == null ? msg : e is RpcException ? hint : '$hint\n\nDetails: $msg');
      await _scanner.start();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pair with your computer')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('1. On your computer, install the Rift desktop app and follow its setup.\n2. Make sure Tailscale is on here, signed in to the same account.\n3. Scan the QR code it shows.',
              style: TextStyle(color: RiftColors.text, height: 1.5)),
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 1,
              child: Stack(fit: StackFit.expand, children: [
                MobileScanner(
                  controller: _scanner,
                  onDetect: (capture) {
                    final v = capture.barcodes.firstOrNull?.rawValue;
                    if (v != null) _handle(v);
                  },
                ),
                if (_busy) const ColoredBox(color: Colors.black54, child: Center(child: CircularProgressIndicator())),
              ]),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: RiftColors.error)),
          ],
          const SizedBox(height: 20),
          TextField(
            controller: _paste,
            decoration: const InputDecoration(hintText: 'or paste rift://pair?… link'),
            onSubmitted: _handle,
          ),
          const SizedBox(height: 8),
          Row(children: [
            FilledButton(onPressed: _busy ? null : () => _handle(_paste.text), child: const Text('Pair')),
            const Spacer(),
            TextButton.icon(
              onPressed: () => launchUrl(Uri.parse('https://apps.apple.com/app/tailscale/id1470499037'), mode: LaunchMode.externalApplication),
              icon: const AppIcon(AppIcons.externalLink, size: 16),
              label: const Text('Get Tailscale'),
            ),
          ]),
        ],
      ),
    );
  }
}
