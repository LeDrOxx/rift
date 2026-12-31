import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'core/app_lock.dart';
import 'core/biometrics.dart';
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
  final _lock = AppLock(
    // Off until the user turns it on (they're asked once on the home screen).
    enabled: () async => await Prefs.faceIdLock() == true,
    prompt: Biometrics.ask,
    ready: Biometrics.ready,
    dismiss: Biometrics.dismiss,
  );
  bool _floating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Keep the iPhone from dimming/locking while Rift is open (iOS only honours this in the foreground).
    WakelockPlus.enable();
    ref.read(widgetBridgeProvider);
    PipService.instance.addListener(_onPip);
    _lock.start(WidgetsBinding.instance.lifecycleState);
    // The latest one: Android can start Rift with an old link, then deliver the one just tapped.
    _links.getLatestLink().then((u) => u != null ? _openLink(u) : null);
    _linkSub = _links.uriLinkStream.listen(_openLink);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PipService.instance.removeListener(_onPip);
    _linkSub?.cancel();
    _lock.dispose();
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
    final floating = PipService.instance.active;
    // Only when it starts: the service also notifies for other changes, just after coming back.
    if (floating && !_floating) _lock.onFloating();
    _floating = floating;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    final client = ref.read(clientProvider);
    if (s == AppLifecycleState.resumed) {
      WakelockPlus.enable();
      client?.setForeground(true);
      unawaited(PipService.instance.refreshSupported());
    } else {
      client?.setForeground(false);
    }
    _lock.onLifecycle(s);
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
          Positioned.fill(child: LockScreen(lock: _lock)),
        ],
      ))),
    );
  }

  /// Only Android shows Rift itself in the floating window; iOS draws it natively.
  Widget _pipHost(Widget app) => Platform.isAndroid ? PipHost(child: app) : app;
}

/// Covers Rift while it's locked.
class LockScreen extends StatelessWidget {
  const LockScreen({super.key, required this.lock});
  final AppLock lock;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: lock,
        builder: (context, _) => !lock.locked
            ? const SizedBox.shrink()
            : ColoredBox(
                color: RiftColors.bg,
                child: !lock.canAsk
                    ? const SizedBox.expand()
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            const AppIcon(AppIcons.lock, size: 48, color: RiftColors.textDim),
                            const SizedBox(height: 16),
                            FilledButton.icon(onPressed: lock.unlock, icon: const AppIcon(AppIcons.scanFace), label: const Text('Unlock Rift')),
                            if (lock.problem != null) ...[
                              const SizedBox(height: 12),
                              Text(lock.problem!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, height: 1.4, color: RiftColors.textDim)),
                            ],
                          ]),
                        ),
                      ),
              ),
      );
}

/// Dragging any scroll view (chat, lists, sheets) closes the keyboard, like Messages.
class _DismissKeyboardOnScroll extends MaterialScrollBehavior {
  const _DismissKeyboardOnScroll();
  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(BuildContext context) => ScrollViewKeyboardDismissBehavior.onDrag;
}
