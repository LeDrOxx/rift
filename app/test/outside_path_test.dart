import 'package:flutter_test/flutter_test.dart';
import 'package:rift/core/host.dart';

void main() {
  test('project files stay project files', () {
    expect(outsidePath('lib/a.dart', project: '/u/me/app', home: '/u/me'), isNull);
    expect(outsidePath('/u/me/app/lib/a.dart', project: '/u/me/app', home: '/u/me'), isNull);
    expect(outsidePath(r'c:\src\App\a.dart', project: r'C:\src\app'), isNull);
  });

  test('files elsewhere give their absolute path', () {
    expect(outsidePath('/tmp/shot.png', project: '/u/me/app', home: '/u/me'), '/tmp/shot.png');
    expect(outsidePath('/u/me/app2/a.dart', project: '/u/me/app', home: '/u/me'), '/u/me/app2/a.dart');
    expect(outsidePath('~/app/a.dart', project: '/u/me/app', home: '/u/me'), '/u/me/app/a.dart');
    expect(outsidePath('~/shot.png', project: '/u/me/app', home: '/u/me'), '/u/me/shot.png');
    expect(outsidePath(r'C:\Temp\shot.png', project: r'C:\src\app'), r'C:\Temp\shot.png');
  });

  test('a free chat reads everything from the computer', () {
    expect(outsidePath('notes.md', project: '/u/me', home: '/u/me'), '/u/me/notes.md');
    expect(outsidePath('/tmp/shot.png', project: '/u/me', home: '/u/me'), '/tmp/shot.png');
  });
}
