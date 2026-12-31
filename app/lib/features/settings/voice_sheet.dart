import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/skeleton.dart';
import '../../core/speech.dart';
import '../../core/sheets.dart';
import '../../core/theme.dart';

/// Speaks a sample right away, cutting off the one before.
Future<void> sampleVoice(SpeechService sp) async {
  await sp.stop();
  sp.say('This is how replies will sound.');
}

/// The phone's voices for its language. Tapping one picks it and plays a sample; the sheet stays
/// open to compare. The first entry follows the phone's own setting.
class VoiceSheet extends StatefulWidget {
  const VoiceSheet({super.key});
  @override
  State<VoiceSheet> createState() => _VoiceSheetState();
}

class _VoiceSheetState extends State<VoiceSheet> {
  final _sp = SpeechService.instance;
  late final Future<List<Map<String, String>>> _voices = _sp.voices();

  Future<void> _choose(Map<String, String>? v) async {
    await _sp.setVoice(v);
    await sampleVoice(_sp);
  }

  static String _detail(Map<String, String> v) => [v['locale'], if ((v['quality'] ?? '') != '' && v['quality'] != 'default') v['quality']].join(' · ');

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        maxChildSize: 0.95,
        builder: (context, scroll) => FutureBuilder(
          future: _voices,
          builder: (context, snap) => ListenableBuilder(
            listenable: _sp,
            builder: (context, _) {
              final voices = snap.data ?? const <Map<String, String>>[];
              final current = _sp.voice;
              return ListView.builder(
                controller: scroll,
                padding: EdgeInsets.fromLTRB(12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
                itemCount: voices.length + 3,
                itemBuilder: (context, i) {
                  if (i == 0) return const SheetHeader(title: 'Voice', description: 'Tap a voice to pick it and hear a sample.');
                  if (i == 1) {
                    return OptionTile(
                      title: 'Phone voice',
                      subtitle: Platform.isIOS ? 'The voice set in Accessibility > Spoken Content' : 'The system text-to-speech voice',
                      selected: current == null,
                      onTap: () => _choose(null),
                    );
                  }
                  if (i == voices.length + 2) {
                    if (snap.hasError) {
                      return const Padding(padding: EdgeInsets.all(12), child: Text("Couldn't load this phone's voices.", style: TextStyle(color: RiftColors.textDim)));
                    }
                    return snap.hasData ? const SizedBox.shrink() : const SkeletonList(rows: 5, rowHeight: 58, subtitle: true, inset: 12);
                  }
                  final v = voices[i - 2];
                  return OptionTile(
                    title: v['name']!,
                    subtitle: _detail(v),
                    selected: current != null && v['name'] == current['name'] && v['locale'] == current['locale'],
                    onTap: () => _choose(v),
                  );
                },
              );
            },
          ),
        ),
      );
}
