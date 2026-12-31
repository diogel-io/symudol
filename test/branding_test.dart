import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The app is Symudol (#38). "Diogel" is the suite: it stays in identifiers
/// (`DiogelColors`, `DiogelApp`), the `io.diogel.symudol` id and log tags,
/// but never in text a user can see, except where it names who runs the
/// notification relay and push service: the user has to know that before
/// agreeing to them (#59).
const _operator = [
  "Diogel's relay",
  'Diogel can see',
  'kDiogelRelay',
  'wss://relay.diogel.io',
  'push.diogel.io',
];

void main() {
  test('no string literal in lib/ names the app Diogel', () {
    final literal = RegExp(r'''('[^'\n]*'|"[^"\n]*")''');
    final offending = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('import ')) continue;
        for (final match in literal.allMatches(line)) {
          final text = _operator.fold(
            match.group(0)!,
            (text, phrase) => text.replaceAll(phrase, ''),
          );
          if (!text.contains('Diogel') && !text.contains('diogel')) continue;
          // Log tags and the application id aren't shown to users.
          if (line.contains("name: 'Diogel'")) continue;
          if (text.contains('io.diogel.symudol')) continue;
          // Nor is the website's address, such as the privacy policy (#39).
          if (text.startsWith("'https://diogel.io/")) continue;
          offending.add('${file.path}:${i + 1}: $text');
        }
      }
    }
    expect(offending, isEmpty);
  });

  test('the launcher label is Symudol', () {
    final strings = File(
      'android/app/src/main/res/values/strings.xml',
    ).readAsStringSync();
    expect(strings, contains('<string name="app_name">Symudol</string>'));
  });
}
