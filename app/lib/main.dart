import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'core/speech.dart';
import 'core/providers.dart';
import 'core/storage.dart';
import 'core/theme.dart';
import 'features/chat/general_chat_screen.dart';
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
  runApp(const ProviderScope(child: RiftApp()));
}

/// go_router 18 only recognises `material_ui`'s MaterialApp, not Flutter's, so its
/// default pages have no transition at all (no slide, no iOS swipe-back). Build
/// Flutter MaterialPages ourselves so the theme's page transitions apply.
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
    _unlock();
    _links.getInitialLink().then((u) => u != null ? _openLink(u) : null);
    _linkSub = _links.uriLinkStream.listen(_openLink);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _linkSub?.cancel();
    super.dispose();
  }

  /// Handles `rift://pair?host=…&code=…`, `rift://w/PROJECT/chat?session=…` and
  /// `rift://chat?session=…` (free chats; both from notifications).
  void _openLink(Uri u) {
    if (u.scheme != 'rift') return;
    final router = ref.read(routerProvider);
    if (u.host == 'pair') {
      router.go('/pair?link=${Uri.encodeComponent(u.toString())}');
    } else if (u.host == 'chat') {
      final session = u.queryParameters['session'];
      router.go('/home');
      router.push(Uri(path: '/chat', queryParameters: {'session': ?session}).toString());
    } else if (u.host == 'w' && u.pathSegments.isNotEmpty) {
      final project = Uri.decodeComponent(u.pathSegments.first);
      final tab = u.pathSegments.length > 1 ? u.pathSegments[1] : 'chat';
      final session = u.queryParameters['session'];
      router.go(Uri(path: '/w', queryParameters: {'p': project, 'tab': tab, 'session': ?session}).toString());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    final client = ref.read(clientProvider);
    if (s == AppLifecycleState.resumed) {
      WakelockPlus.enable();
      client?.setForeground(true);
      final away = _backgroundedAt == null ? Duration.zero : DateTime.now().difference(_backgroundedAt!);
      if (away > const Duration(seconds: 60)) {
        setState(() => _locked = true);
        _unlock();
      }
    } else {
      // Only `paused` starts the away timer: coming back to the foreground passes through
      // hidden → inactive, which would otherwise reset it and skip the Face ID lock.
      if (s == AppLifecycleState.paused) _backgroundedAt = DateTime.now();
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
      builder: (context, child) => Stack(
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
      ),
    );
  }
}

/// Dragging any scroll view (chat, lists, sheets) closes the keyboard, like Messages.
class _DismissKeyboardOnScroll extends MaterialScrollBehavior {
  const _DismissKeyboardOnScroll();
  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(BuildContext context) => ScrollViewKeyboardDismissBehavior.onDrag;
}
