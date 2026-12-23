import 'package:material_ui/material_ui.dart';

import '../../core/app_icons.dart';
import '../../core/host.dart';
import '../../core/rift_orbit.dart';
import '../../core/theme.dart';
import 'chat_controller.dart';

typedef _Starter = (AppIconData icon, String title, String detail, String prompt);

/// A new chat: the Rift logo in orbit, a greeting and a few ways to start. The moons speed up while
/// typing, and tapping the logo sends out a ripple.
class EmptyChat extends StatefulWidget {
  const EmptyChat({super.key, required this.chat, required this.input});
  final ChatController chat;
  final TextEditingController input;
  @override
  State<EmptyChat> createState() => _EmptyChatState();
}

class _EmptyChatState extends State<EmptyChat> with SingleTickerProviderStateMixin {
  final _orbit = OrbitController();
  late final _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  late String _text = widget.input.text;

  @override
  void initState() {
    super.initState();
    widget.input.addListener(_onType);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _intro.value = 1;
    } else if (_intro.value == 0) {
      _intro.forward();
    }
  }

  void _onType() {
    if (widget.input.text == _text) return;
    _text = widget.input.text;
    _orbit.nudge();
  }

  @override
  void dispose() {
    widget.input.removeListener(_onType);
    _intro.dispose();
    _orbit.dispose();
    super.dispose();
  }

  static String _greeting() {
    final h = DateTime.now().hour;
    return h < 5 ? 'Up late?' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
  }

  List<_Starter> get _starters => widget.chat.general
      ? [
          (AppIcons.aiSparkle, 'Think something through', 'Talk over an idea or a plan', 'Help me think through an idea: '),
          (AppIcons.folder, 'Find a file', 'Somewhere on your ${Host.word}', 'Help me find a file on this computer: '),
          (AppIcons.terminal, 'Explain a command', 'What it does, and if it is safe', 'Explain what this command does: '),
        ]
      : [
          (AppIcons.map, 'Tour this project', 'What it does and where things live', 'Give me a quick tour of this project'),
          (AppIcons.gitDiff, 'Review my changes', 'A second look before you commit', 'Review my uncommitted changes'),
          (AppIcons.play, 'Run the app', 'Start it and show me the preview', 'Run the app and show me the preview'),
        ];

  /// Fades and lifts [child] in, [i] steps after the logo.
  Widget _rise(int i, Widget child) {
    final a = CurveTween(curve: Interval(0.15 + i * 0.1, (0.6 + i * 0.1).clamp(0, 1), curve: Curves.easeOutCubic)).animate(_intro);
    return FadeTransition(
      opacity: a,
      child: AnimatedBuilder(
        animation: a,
        builder: (_, c) => Transform.translate(offset: Offset(0, 14 * (1 - a.value)), child: c),
        child: child,
      ),
    );
  }

  void _use(String prompt) {
    widget.input.value = TextEditingValue(text: prompt, selection: TextSelection.collapsed(offset: prompt.length));
    _orbit.nudge(7);
  }

  @override
  Widget build(BuildContext context) {
    final general = widget.chat.general;
    return LayoutBuilder(builder: (context, box) {
      // With the keyboard up there's little room: a smaller logo.
      final compact = box.maxHeight < 440;
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: (box.maxHeight - 32).clamp(0, double.infinity)),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _orbit.ping,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOutCubic,
                    width: compact ? 72 : 132,
                    height: compact ? 72 : 132,
                    child: FittedBox(child: RiftOrbit(size: 132, controller: _orbit, intro: true)),
                  ),
                ),
                SizedBox(height: compact ? 14 : 30),
                _rise(0, Text(_greeting(), style: const TextStyle(fontSize: 13, color: RiftColors.textDim))),
                const SizedBox(height: 4),
                _rise(
                  1,
                  Text(
                    general ? "What's on your mind?" : 'What should we build in ${baseName(widget.chat.project).replaceAll('-', '\u2011')}?',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 20, height: 1.3, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 20),
                for (final (i, s) in _starters.indexed) ...[
                  if (i > 0) const SizedBox(height: 8),
                  _rise(i + 2, _StarterCard(starter: s, onTap: () => _use(s.$4))),
                ],
              ]),
            ),
          ),
        ),
      );
    });
  }
}

class _StarterCard extends StatelessWidget {
  const _StarterCard({required this.starter, required this.onTap});
  final _Starter starter;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final (icon, title, detail, _) = starter;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: RiftColors.border));
    return Material(
      color: RiftColors.sidebar,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: RiftColors.accentSoft, borderRadius: BorderRadius.circular(9)),
              child: AppIcon(icon, size: 18, color: RiftColors.accentText),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 1),
                Text(detail, style: const TextStyle(fontSize: 12.5, color: RiftColors.textDim)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
