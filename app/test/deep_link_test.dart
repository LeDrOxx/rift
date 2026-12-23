import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/deep_link.dart';

void main() {
  const a = '/w?p=%2Fx%2Fshop&tab=chat&session=a';
  const b = '/w?p=%2Fx%2Fshop&tab=chat&session=b';

  Future<GoRouter> start(WidgetTester t) async {
    final router = GoRouter(initialLocation: '/home', routes: [
      GoRoute(path: '/home', builder: (_, _) => const Scaffold(body: Text('HOME'))),
      GoRoute(path: '/settings', builder: (_, _) => const Scaffold(body: Text('SETTINGS'))),
      GoRoute(path: '/w', builder: (_, s) => Scaffold(appBar: AppBar(), body: Text('CHAT ${s.uri.queryParameters['session']}'))),
    ]);
    await t.pumpWidget(MaterialApp.router(routerConfig: router));
    await t.pumpAndSettle();
    return router;
  }

  test('notification links map to chats', () {
    expect(chatLocation(Uri.parse('rift://w/${Uri.encodeComponent('/x/my shop')}/chat?session=a')), '/w?p=%2Fx%2Fmy+shop&tab=chat&session=a');
    expect(chatLocation(Uri.parse('rift://chat?session=a')), '/chat?session=a');
    expect(chatLocation(Uri.parse('rift://pair?host=x')), isNull);
  });

  testWidgets('a chat opened from a notification has a way back', (t) async {
    final router = await start(t);
    // The launch link arrives twice.
    openOnTop(router, a);
    await t.pumpAndSettle();
    openOnTop(router, a);
    await t.pumpAndSettle();
    expect(find.text('CHAT a'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('another chat replaces the open one; other screens stay underneath', (t) async {
    final router = await start(t);
    router.push('/settings');
    await t.pumpAndSettle();
    openOnTop(router, a);
    await t.pumpAndSettle();
    openOnTop(router, b);
    await t.pumpAndSettle();
    expect(find.text('CHAT b'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('SETTINGS'), findsOneWidget);
  });
}
