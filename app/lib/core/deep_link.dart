import 'package:go_router/go_router.dart';

/// The in-app location for a notification link: `rift://w/PROJECT/chat?session=…` or
/// `rift://chat?session=…` (a free chat). Null for anything else.
String? chatLocation(Uri link) {
  if (link.scheme != 'rift') return null;
  final session = link.queryParameters['session'];
  if (link.host == 'chat') return Uri(path: '/chat', queryParameters: {'session': ?session}).toString();
  if (link.host == 'w' && link.pathSegments.isNotEmpty) {
    // pathSegments are already decoded.
    final tab = link.pathSegments.length > 1 ? link.pathSegments[1] : 'chat';
    return Uri(path: '/w', queryParameters: {'p': link.pathSegments.first, 'tab': tab, 'session': ?session}).toString();
  }
  return null;
}

/// The action a `rift://action/ID` link names, or null for any other link.
String? linkedAction(Uri link) => link.scheme == 'rift' && link.host == 'action' ? link.pathSegments.firstOrNull : null;

/// Opens [location] on top of the current screen, so Back leads somewhere (home, at least). An open
/// chat or project is replaced rather than stacked: two would compete for the one video connection.
void openOnTop(GoRouter router, String location) {
  final stack = router.routerDelegate.currentConfiguration;
  final top = stack.isEmpty ? null : stack.last;
  final uri = top is ImperativeRouteMatch ? top.matches.uri : stack.uri;
  // The launch link can be delivered twice, and the chat may already be on screen.
  final target = Uri.parse(location);
  if (uri.path == target.path && uri.queryParameters['p'] == target.queryParameters['p'] && uri.queryParameters['session'] == target.queryParameters['session']) return;
  bool streams(Uri u) => u.path == '/w' || u.path == '/chat';
  if (top is ImperativeRouteMatch && streams(uri) && streams(target)) {
    router.pushReplacement(location);
  } else {
    router.push(location);
  }
}
