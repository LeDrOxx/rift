import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'core/deep_link.dart';
import 'core/widget_bridge.dart';
import 'core/speech.dart';
import 'core/pip.dart';
import 'core/providers.dart';
import 'core/storage.dart';
import 'core/theme.dart';
import 'features/actions/actions_model.dart';
import 'features/actions/actions_screen.dart';
import 'features/chat/general_chat_screen.dart';
import 'features/chat/pip_view.dart';
import 'features/home/home_screen.dart';
import 'features/onboarding/role_screen.dart';
import 'features/pair/pair_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/terminal/terminal_screen.dart';
import 'features/workspace/workspace_screen.dart';
import 'core/host.dart';
import 'core/app_icons.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(Host.load());
  unawaited(SpeechService.instance.init());
  unawaited(PipService.instance.init());
  runApp(const ProviderScope(child: RiftApp()));
}

/// A Material page, so the theme's page transitions (slide, iOS swipe-back) apply.
Page<void> routePage(GoRouterState s, Widget child) => MaterialPage<void>(key: s.pageKey, name: s.name, restorationId: s.pageKey.value, child: child);

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/home',
    redirect: (context, state) {
      final pairing = ref.read(pairingProvider);
      if (pairing.isLoading) return null;
      final paired = pairing.value != null;
      final atPair = state.matchedLocation == '/pair';
      if (!paired && !atPair) return '/pair${state.uri.hasQuery ? '?${state.uri.query}' : ''}';
      if (paired && atPair) return '/home';
      // First connection after pairing (or an existing install meeting preview modes): ask once.
      final atRole = state.matchedLocation == '/onboarding';
      if (paired && ref.read(needsOnboardingProvider) && !atRole) return '/onboarding';
      if (atRole && !ref.read(needsOnboardingProvider)) return '/home';
      return null;
    },
    routes: [
      GoRoute(path: '/pair', pageBuilder: (_, s) => routePage(s, PairScreen(initialLink: s.uri.queryParameters['link']))),
      GoRoute(path: '/home', pageBuilder: (_, s) => routePage(s, const HomeScreen())),
      GoRoute(path: '/onboarding', pageBuilder: (_, s) => routePage(s, const RoleScreen())),
      GoRoute(path: '/settings', pageBuilder: (_, s) => routePage(s, const SettingsScreen())),
      GoRoute(path: '/terminal', pageBuilder: (_, s) => routePage(s, const TerminalScreen())),
      GoRoute(path: '/actions', pageBuilder: (_, s) => routePage(s, ActionsScreen(startNew: s.uri.queryParameters['new'] == '1'))),
      // Free chat in the computer's home folder; `extra` is a first message to send.
      GoRoute(
        path: '/chat',
        pageBuilder: (_, s) => routePage(s, GeneralChatScreen(
          key: ValueKey(s.uri.toString()),
          sessionId: s.uri.queryParameters['session'],
          fresh: s.uri.queryParameters['new'] == '1',
          firstMessage: s.extra is String ? s.extra as String : null,
        )),
      ),
      GoRoute(
        path: '/w',
        pageBuilder: (_, s) => routePage(s, WorkspaceScreen(
          project: s.uri.queryParameters['p'] ?? '',
          initialTab: s.uri.queryParameters['tab'] ?? 'chat',
          sessionId: s.uri.queryParameters['session'],
        )),
      ),
    ],
  );
  ref.listen(pairingProvider, (_, _) => router.refresh());
  ref.listen(needsOnboardingProvider, (_, _) => router.refresh());
  return router;
});

class RiftApp extends ConsumerStatefulWidget {
  const RiftApp({super.key});
  @override
  ConsumerState<RiftApp> createState() => _RiftAppState();
}

class _RiftAppState extends ConsumerState<RiftApp> with WidgetsBindingObserver {
  final _links = AppLinks();
  StreamSubscription<Uri>? _linkSub;
  bool _locked = true;
  bool _authing = false;
  DateTime? _backgroundedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Keep the iPhone from dimming/locking while Rift is open (iOS only honours this in the foreground).
    WakelockPlus.enable();
    ref.read(widgetBridgeProvider);
    PipService.instance.addListener(_onPip);
    _unlock();
    // The latest one: Android can start Rift with an old link, then deliver the one just tapped.
    _links.getLatestLink().then((u) => u != null ? _openLink(u) : null);
    _linkSub = _links.uriLinkStream.listen(_openLink);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PipService.instance.removeListener(_onPip);
    _linkSub?.cancel();
    super.dispose();
  }

  /// Handles `rift://pair?host=…&code=…`, `rift://w/PROJECT/chat?session=…` and
  /// `rift://chat?session=…` (free chats; both from notifications), `rift://action/ID` (an
  /// action's sheet, from the home screen widget or a notification) and `rift://actions`.
  Future<void> _openLink(Uri u) async {
    if (u.scheme != 'rift') return;
    // Launched by the link: wait until home is there to open the chat on top of it.
    if (ref.read(routerProvider).routerDelegate.currentConfiguration.isEmpty) await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final router = ref.read(routerProvider);
    if (u.host == 'pair') {
      // Already paired: this is an old link Android replayed (its code is used), or nothing to do.
      if (await ref.read(pairingProvider.future) != null || !mounted) return;
      router.go('/pair?link=${Uri.encodeComponent(u.toString())}');
      return;
    }
    final pairing = ref.read(pairingProvider);
    if (u.host == 'actions') {
      if (pairing.isLoading || pairing.value != null) openOnTop(router, '/actions');
      return;
    }
    final action = linkedAction(u);
    if (action != null) {
      if (!pairing.isLoading && pairing.value == null) return;
      // The Actions screen shows it (never runs it); open that screen unless it's already there.
      ref.read(linkedActionProvider.notifier).open(action);
      openOnTop(router, '/actions');
      return;
    }
    final location = chatLocation(u);
    if (location == null || (!pairing.isLoading && pairing.value == null)) return;
    openOnTop(router, location);
  }

  /// Time in the floating window counts as time away: Android never reports `paused` for it.
  void _onPip() {
    if (PipService.instance.active) _backgroundedAt ??= DateTime.now();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    final client = ref.read(clientProvider);
    if (s == AppLifecycleState.resumed) {
      WakelockPlus.enable();
      client?.setForeground(true);
      final away = _backgroundedAt == null ? Duration.zero : DateTime.now().difference(_backgroundedAt!);
      _backgroundedAt = null;
      unawaited(PipService.instance.refreshSupported());
      if (away > const Duration(seconds: 60)) {
        setState(() => _locked = true);
        _unlock();
      }
    } else {
      // Only `paused` starts the away timer: coming back to the foreground passes through
      // hidden → inactive, which would otherwise reset it and skip the Face ID lock.
      if (s == AppLifecycleState.paused) _backgroundedAt ??= DateTime.now();
      client?.setForeground(false);
    }
  }

  Future<void> _unlock() async {
    if (_authing) return;
    // Off until the user turns it on (they're asked once on the home screen).
    if (await Prefs.faceIdLock() != true) {
      if (mounted) setState(() => _locked = false);
      return;
    }
    _authing = true;
    try {
      final auth = LocalAuthentication();
      final can = await auth.isDeviceSupported();
      final ok = !can || await auth.authenticate(localizedReason: 'Unlock Rift — it can run code on your ${Host.word}');
      if (mounted && ok) setState(() => _locked = false);
    } catch (_) {
      // No biometrics/passcode configured: don't lock the user out.
      if (mounted) setState(() => _locked = false);
    } finally {
      _authing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'Rift',
      debugShowCheckedModeBanner: false,
      theme: riftTheme(),
      scrollBehavior: const _DismissKeyboardOnScroll(),
      routerConfig: router,
      builder: (context, child) => LegacyMaterialBridge(child: _pipHost(Stack(
        children: [
          child ?? const SizedBox(),
          if (_locked)
            Positioned.fill(
              child: ColoredBox(
                color: RiftColors.bg,
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const AppIcon(AppIcons.lock, size: 48, color: RiftColors.textDim),
                    const SizedBox(height: 16),
                    FilledButton.icon(onPressed: _unlock, icon: const AppIcon(AppIcons.scanFace), label: const Text('Unlock Rift')),
                  ]),
                ),
              ),
            ),
        ],
      ))),
    );
  }

  /// Only Android shows Rift itself in the floating window; iOS draws it natively.
  Widget _pipHost(Widget app) => Platform.isAndroid ? PipHost(child: app) : app;
}

/// Dragging any scroll view (chat, lists, sheets) closes the keyboard, like Messages.
class _DismissKeyboardOnScroll extends MaterialScrollBehavior {
  const _DismissKeyboardOnScroll();
  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(BuildContext context) => ScrollViewKeyboardDismissBehavior.onDrag;
}
