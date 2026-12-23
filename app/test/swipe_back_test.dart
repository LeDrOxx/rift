import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:rift/core/swipe_back.dart';
import 'package:rift/core/theme.dart';
import 'package:rift/main.dart' show routePage;

Widget _app(Widget page) {
  final router = GoRouter(initialLocation: '/a', routes: [
    GoRoute(path: '/a', pageBuilder: (_, s) => routePage(s, const Scaffold(body: Text('HOME')))),
    GoRoute(path: '/b', pageBuilder: (_, s) => routePage(s, page)),
  ]);
  return MaterialApp.router(theme: riftTheme(), routerConfig: router);
}

/// Pushes [page], drags right from x = [from], and returns whether it popped.
Future<bool> _swipe(WidgetTester t, Widget page, {required double from}) async {
  await t.pumpWidget(_app(page));
  GoRouter.of(t.element(find.text('HOME'))).push('/b');
  await t.pumpAndSettle();
  expect(find.text('HOME'), findsNothing);
  await t.dragFrom(Offset(from, 300), const Offset(600, 0));
  await t.pumpAndSettle();
  return find.text('HOME').evaluate().isNotEmpty;
}

const _list = Scaffold(body: _Rows());

class _Rows extends StatelessWidget {
  const _Rows();
  @override
  Widget build(BuildContext context) => ListView(children: [for (var i = 0; i < 40; i++) ListTile(title: Text('row $i'), onTap: () {})]);
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  // go_router pages built by routePage get the iOS edge swipe (they had no transition before).
  testWidgets('edge swipe goes back', (t) async => expect(await _swipe(t, _list, from: 5), isTrue), variant: ios);
  testWidgets('swipe from the middle does nothing', (t) async => expect(await _swipe(t, _list, from: 150), isFalse), variant: ios);
  testWidgets('NoSwipeBack blocks the edge swipe', (t) async => expect(await _swipe(t, const NoSwipeBack(child: _list), from: 5), isFalse), variant: ios);

  testWidgets('NoSwipeBack still lets the back button leave', (t) async {
    await t.pumpWidget(_app(const NoSwipeBack(child: Scaffold(appBar: _Bar()))));
    GoRouter.of(t.element(find.text('HOME'))).push('/b');
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  }, variant: ios);
}

class _Bar extends StatelessWidget implements PreferredSizeWidget {
  const _Bar();
  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);
  @override
  Widget build(BuildContext context) => AppBar(title: const Text('B'));
}
