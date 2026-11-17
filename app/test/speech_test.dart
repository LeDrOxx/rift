import 'package:flutter_test/flutter_test.dart';
import 'package:rift/core/speech.dart';

void main() {
  test('keeps plain prose', () {
    expect(speakable('I found the bug. Fixing it now.'), 'I found the bug. Fixing it now.');
  });

  test('drops fenced code blocks and tables', () {
    const md = 'Here is the fix:\n\n```dart\nfinal x = 1;\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nDone';
    expect(speakable(md), 'Here is the fix: Done.');
  });

  test('drops inline code, paths and URLs', () {
    expect(speakable('I updated `parse()` in lib/core/speech.dart:12 and /Users/me/x/y.'), 'I updated in and.');
    expect(speakable('See https://example.com/docs for details.'), 'See for details.');
    expect(speakable('Use and/or here.'), 'Use and or here.');
  });

  test('unwraps links and strips markdown', () {
    expect(speakable('## Summary\n- **Fixed** the [parser](https://x.y)\n- Added tests'), 'Summary. Fixed the parser. Added tests.');
  });

  test('a code-only reply says nothing', () {
    expect(speakable('```\nls -la\n```'), '');
    expect(speakableChunks('`npm test`'), isEmpty);
  });

  test('long replies are split for the Android engine', () {
    final long = List.filled(400, 'This is a sentence.').join(' ');
    final chunks = speakableChunks(long);
    expect(chunks.length, greaterThan(1));
    expect(chunks.every((c) => c.length <= 3000), isTrue);
  });

  test('speaks symbols the way a person would', () {
    expect(speakable(r'It costs $5 or $1.2k a month.'), 'It costs 5 dollars or 1.2 thousand dollars a month.');
    expect(speakable(r'Set $HOME and run it.'), 'Set and run it.');
    expect(speakable('Tap A -> B, e.g. Settings & Voice.'), 'Tap A to B, for example Settings and Voice.');
    expect(speakable('Fixed #42 in v5.0.1 (finally) 🎉'), 'Fixed number 42 in version 5.0.1, finally.');
    expect(speakable('Works on iOS/Android — 3-5 times faster.'), 'Works on iOS or Android, 3 to 5 times faster.');
  });

  test('lists voices for the language, best quality first', () {
    final voices = [
      {'name': 'Samantha', 'locale': 'en-US', 'quality': 'default'},
      {'name': 'Ava', 'locale': 'en-US', 'quality': 'premium'},
      {'name': 'Evan', 'locale': 'en-US', 'quality': 'enhanced'},
      {'name': 'Thomas', 'locale': 'fr-FR', 'quality': 'premium'},
      {'name': 'Bubbles', 'locale': 'en-US', 'identifier': 'com.apple.speech.synthesis.voice.Bubbles.novelty'},
    ];
    expect(sortVoices(voices, 'en').map((v) => v['name']), ['Ava', 'Evan', 'Samantha']);
  });
}
