import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/rpc_client.dart';
import '../../core/storage.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../device/device_keyboard.dart';
import '../device/mirror_view.dart';
import '../device/video_client.dart';
import 'services_panel.dart';
import '../../core/host.dart';
import '../../core/app_icons.dart';

const _presetLabels = {'phone': ('Phone', AppIcons.smartphone), 'tablet': ('Tablet', AppIcons.tablet), 'laptop': ('Laptop', AppIcons.laptop), 'desktop': ('Desktop', AppIcons.monitor)};

/// Web preview: a page in Rift's headless Chrome on the Mac, streamed live, with a URL bar, a
/// size picker for responsive checks and the project's dev servers. No simulator or emulator UI.
class BrowserTab extends ConsumerStatefulWidget {
  const BrowserTab({super.key, required this.project});
  final String project;
  @override
  ConsumerState<BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends ConsumerState<BrowserTab> with AutomaticKeepAliveClientMixin {
  BrowserState? _page;
  bool _streaming = false;
  bool _busy = false;
  bool _keyboardOpen = false;
  String _quality = 'balanced';
  late final VideoClient _video;
  late final ServicesModel _services;
  final _url = TextEditingController();
  final _urlFocus = FocusNode();
  StreamSubscription? _sub;

  @override
  bool get wantKeepAlive => true;

  RiftClient get _c => ref.read(clientProvider)!;

  @override
  void initState() {
    super.initState();
    _video = VideoClient(_c);
    _services = ServicesModel(_c, widget.project);
    Prefs.quality().then((q) => _quality = q);
    _sub = _c.events.listen((e) {
      _services.onEvent(e);
      switch (e.type) {
        case 'browser.state' when e.project == widget.project:
          _setPage(BrowserState.fromJson(e.map));
        case 'stream.state':
          final mine = e.map['kind'] == 'browser' && e.map['project'] == widget.project;
          final err = e.map['error'];
          if (mine && err is String && mounted) showError(context, err);
          if (mine != _streaming) setState(() => _streaming = mine);
          if (mine && _video.state == 'idle') _video.connect().catchError((_) {});
          if (mine) _video.knownSize((e.map['width'] as num?)?.toInt() ?? 0, (e.map['height'] as num?)?.toInt() ?? 0);
      }
    });
    _refresh();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _video.dispose();
    _services.dispose();
    _url.dispose();
    _urlFocus.dispose();
    super.dispose();
  }

  void _setPage(BrowserState s) {
    setState(() => _page = s);
    if (!_urlFocus.hasFocus) _url.text = s.url == 'about:blank' ? '' : s.url;
  }

  Future<void> _refresh() async {
    try {
      await _services.refresh();
      final page = await _c.call('browser.get', {'project': widget.project});
      final stream = await _c.call('stream.get') as Map;
      if (!mounted) return;
      if (page != null) _setPage(BrowserState.fromJson(Map<String, dynamic>.from(page as Map)));
      setState(() => _streaming = stream['kind'] == 'browser' && stream['project'] == widget.project);
      if (_streaming) {
        _video.knownSize((stream['width'] as num?)?.toInt() ?? 0, (stream['height'] as num?)?.toInt() ?? 0);
        if (_video.state == 'idle') await _video.connect();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _guard(Future<void> Function() fn) async {
    setState(() => _busy = true);
    try {
      await fn();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Opens (or re-shows) the project's page and streams it. Also used to load a URL.
  Future<void> _open({String? url, PageSize? viewport, bool restart = false}) => _guard(() async {
        final r = await _c.call('browser.open', {
          'project': widget.project,
          'url': ?url,
          'viewport': ?viewport?.toJson(),
          'quality': _quality,
          'restart': restart,
        }, const Duration(seconds: 60)) as Map;
        _setPage(BrowserState.fromJson(Map<String, dynamic>.from(r)));
        setState(() => _streaming = true);
        await _video.connect(force: restart);
      });

  Future<void> _navigate(String url) async {
    if (url.trim().isEmpty) return;
    _urlFocus.unfocus();
    if (!_streaming) return _open(url: url);
    await _guard(() async {
      final r = await _c.call('browser.navigate', {'project': widget.project, 'url': url}) as Map;
      _setPage(BrowserState.fromJson(Map<String, dynamic>.from(r)));
    });
  }

  Future<void> _pageCall(String method) => _guard(() async {
        HapticFeedback.selectionClick();
        await _c.call(method, {'project': widget.project});
      });

  Future<void> _setViewport(PageSize v) async {
    if (!_streaming) return _open(viewport: v);
    await _guard(() async {
      final r = await _c.call('browser.viewport', {'project': widget.project, 'viewport': v.toJson()}) as Map;
      _setPage(BrowserState.fromJson(Map<String, dynamic>.from(r)));
    });
  }

  Future<void> _customSize() async {
    final cur = _page?.viewport ?? PageSize.presets['laptop']!;
    final size = await showRiftSheet<PageSize>(context, builder: (_) => _SizeSheet(current: cur));
    if (size != null && mounted) await _setViewport(size);
  }

  void _rotate() {
    final v = _page?.viewport;
    if (v == null) return;
    _setViewport(PageSize(v.height, v.width, dpr: v.dpr, mobile: v.mobile));
  }

  Future<void> _setQuality(String q) async {
    setState(() => _quality = q);
    await Prefs.setQuality(q);
    if (_streaming) await _open(restart: false);
  }

  Future<void> _close() => _guard(() async {
        await _video.disconnect();
        await _c.call('browser.close', {'project': widget.project});
        setState(() {
          _streaming = false;
          _page = null;
          _url.clear();
        });
      });

  Widget _menu() => PopupMenuButton<String>(
        tooltip: 'More',
        icon: const AppIcon(AppIcons.moreVertical),
        onSelected: (v) {
          if (v == 'refresh') {
            _open(restart: true);
          } else if (v == 'close') {
            _close();
          } else if (v.startsWith('q:')) {
            _setQuality(v.substring(2));
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(enabled: false, height: 32, child: Text('Video quality', style: TextStyle(fontSize: 12, color: RiftColors.textDim))),
          for (final (q, label) in const [('low', 'Low (cellular)'), ('balanced', 'Balanced'), ('sharp', 'Sharp')])
            CheckedPopupMenuItem(value: 'q:$q', checked: _quality == q, child: Text(label)),
          if (_streaming) ...[
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'refresh', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: AppIcon(AppIcons.video), title: Text('Refresh video'))),
            const PopupMenuItem(value: 'close', child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: AppIcon(AppIcons.close), title: Text('Close page'))),
          ],
        ],
      );

  Widget _urlBar() {
    final p = _page;
    return Material(
      color: RiftColors.sidebar,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
        child: Row(children: [
          IconButton(
            tooltip: 'Back',
            icon: const AppIcon(AppIcons.arrowLeft),
            onPressed: _busy || !_streaming || p?.canGoBack != true ? null : () => _pageCall('browser.back'),
          ),
          Expanded(
            child: SizedBox(
              height: 38,
              child: TextField(
                controller: _url,
                focusNode: _urlFocus,
                keyboardType: TextInputType.url,
                autocorrect: false,
                textInputAction: TextInputAction.go,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'localhost:3000',
                  isDense: true,
                  filled: true,
                  fillColor: RiftColors.bg,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(19), borderSide: BorderSide.none),
                  prefixIcon: p?.loading == true
                      ? const Padding(padding: EdgeInsets.all(11), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)))
                      : const AppIcon(AppIcons.globe, size: 18, color: RiftColors.textDim),
                  prefixIconConstraints: const BoxConstraints(minWidth: 38),
                ),
                onSubmitted: _navigate,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Reload',
            icon: const AppIcon(AppIcons.refresh),
            onPressed: _busy || !_streaming ? null : () => _pageCall('browser.reload'),
          ),
          _menu(),
        ]),
      ),
    );
  }

  Widget _sizeBar() {
    final v = _page?.viewport;
    final preset = v?.preset;
    return Material(
      color: RiftColors.bg,
      child: SizedBox(
        height: 44,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          children: [
            for (final e in _presetLabels.entries)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  avatar: AppIcon(e.value.$2, size: 16),
                  label: Text(e.value.$1, style: const TextStyle(fontSize: 12)),
                  selected: preset == e.key,
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  onSelected: _busy ? null : (_) => _setViewport(PageSize.presets[e.key]!),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                avatar: const AppIcon(AppIcons.cropRatio, size: 16),
                label: Text(v != null && preset == null ? v.label : 'Custom', style: const TextStyle(fontSize: 12)),
                selected: v != null && preset == null,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: _busy ? null : (_) => _customSize(),
              ),
            ),
            IconButton(
              tooltip: 'Rotate',
              visualDensity: VisualDensity.compact,
              icon: const AppIcon(AppIcons.smartphoneRotate, size: 20),
              onPressed: _busy || v == null ? null : _rotate,
            ),
            if (v != null)
              Center(child: Padding(padding: const EdgeInsets.only(left: 4, right: 8), child: Text(v.label, style: const TextStyle(fontSize: 12, color: RiftColors.textDim)))),
          ],
        ),
      ),
    );
  }

  Widget _idle() {
    return ListenableBuilder(
      listenable: _services,
      builder: (context, _) {
        final running = _services.services.where((s) => s.state == 'running' && s.url != null).toList();
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const AppIcon(AppIcons.browser, size: 44, color: RiftColors.textDim),
              const SizedBox(height: 12),
              Text(
                running.isEmpty ? 'Start a dev server below, then open the preview.' : 'Preview ${running.first.shortUrl} in Chrome on your ${Host.word}.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: RiftColors.textDim),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy ? null : () => _open(url: running.firstOrNull?.url),
                icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const AppIcon(AppIcons.play),
                label: const Text('Open preview'),
              ),
            ]),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final available = ref.watch(settingsProvider)['browserAvailable'] != false;
    return Column(children: [
      _urlBar(),
      _sizeBar(),
      const Divider(height: 1),
      Expanded(
        child: !available
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Google Chrome is not installed on the ${Host.word}. Install it to use the web preview.', textAlign: TextAlign.center, style: const TextStyle(color: RiftColors.textDim)),
                ),
              )
            : ListenableBuilder(
                listenable: _video,
                builder: (context, _) => _streaming ? ColoredBox(color: Colors.black, child: MirrorSurface(video: _video)) : _idle(),
              ),
      ),
      if (_streaming && _keyboardOpen) DeviceKeyboardBar(video: _video, onClose: () => setState(() => _keyboardOpen = false)),
      Material(
        color: RiftColors.sidebar,
        child: SafeArea(
          top: false,
          child: Row(children: [
            Expanded(child: ServicesStrip(model: _services, onOpenUrl: (u) => _streaming ? _navigate(u) : _open(url: u))),
            if (_streaming) ...[
              IconButton(
                tooltip: _keyboardOpen ? 'Hide keyboard' : 'Type into the page',
                icon: AppIcon(_keyboardOpen ? AppIcons.keyboard : AppIcons.keyboard, color: _keyboardOpen ? RiftColors.accentText : null),
                onPressed: () => setState(() => _keyboardOpen = !_keyboardOpen),
              ),
              IconButton(
                tooltip: 'Full screen',
                icon: const AppIcon(AppIcons.maximize),
                onPressed: () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(fullscreenDialog: true, builder: (_) => FullscreenMirror(video: _video, platform: 'web', onRefresh: () => _open(restart: true))),
                ),
              ),
            ],
          ]),
        ),
      ),
    ]);
  }
}

/// Width, height and mobile mode for the previewed page.
class _SizeSheet extends StatefulWidget {
  const _SizeSheet({required this.current});
  final PageSize current;
  @override
  State<_SizeSheet> createState() => _SizeSheetState();
}

class _SizeSheetState extends State<_SizeSheet> {
  late final _w = TextEditingController(text: '${widget.current.width}');
  late final _h = TextEditingController(text: '${widget.current.height}');
  late bool _mobile = widget.current.mobile;

  @override
  void dispose() {
    _w.dispose();
    _h.dispose();
    super.dispose();
  }

  static int? _side(TextEditingController c) {
    final v = int.tryParse(c.text.trim());
    return v != null && v >= 240 && v <= 2560 ? v : null;
  }

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SheetHeader(title: 'Custom size', description: '240 to 2560 CSS pixels'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            Expanded(child: TextField(controller: _w, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Width'))),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('×')),
            Expanded(child: TextField(controller: _h, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Height'))),
          ]),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          title: const Text('Mobile'),
          subtitle: const Text('Mobile user agent and meta viewport', style: TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
          value: _mobile,
          onChanged: (v) => setState(() => _mobile = v),
        ),
        ListenableBuilder(
          listenable: Listenable.merge([_w, _h]),
          builder: (context, _) {
            final w = _side(_w), h = _side(_h);
            return SheetButtons([
              (
                label: 'Apply',
                onPressed: w == null || h == null ? null : () => Navigator.pop(context, PageSize(w, h, dpr: _mobile ? 2 : 1, mobile: _mobile)),
                style: SheetActionStyle.primary,
              ),
            ]);
          },
        ),
      ]);
}
