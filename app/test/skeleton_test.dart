import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rift/core/skeleton.dart';

const _all = <String, Widget>{
  'list': SkeletonList(rows: 14, leading: 20, subtitle: true),
  'code': SkeletonCode(),
  'document': SkeletonDocument(),
  'chat': SkeletonChat(),
};

void main() {
  for (final MapEntry(key: name, value: skeleton) in _all.entries) {
    testWidgets('$name fits a short space and a scrolling list', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(height: 120, child: skeleton))));
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ListView(children: [skeleton]))));
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
      expect(find.byType(Bone), findsWidgets);
    });
  }

  testWidgets('list lines start right after the leading shape', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SkeletonList(rows: 3, leading: 20, gap: 16, inset: 16, subtitle: true))));
    final lefts = {for (final e in find.byType(Bone).evaluate()) tester.getTopLeft(find.byWidget(e.widget)).dx};
    expect(lefts, {16.0, 52.0});
  });

  testWidgets('stands still when animations are turned off', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: const Scaffold(body: SkeletonList()),
        ),
      ),
    );
    // Times out if something keeps animating.
    await tester.pumpAndSettle();
    expect(find.byType(ShaderMask), findsNothing);
  });
}
