import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// NIP-46 runs on iOS, where NIP-55 doesn't exist, so it must not depend on the
/// NIP-55 feature. Shared permission types live in `features/permissions/`
/// (#50).
void main() {
  test('features/nip46 does not import features/nip55', () {
    final offenders = <String>[];
    final files = Directory('lib/features/nip46')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();

    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        final isDirective = line.startsWith('import ') ||
            line.startsWith('export ') ||
            line.startsWith('part ');
        if (isDirective && line.contains('nip55/')) {
          offenders.add('${file.path}:${i + 1}: $line');
        }
      }
    }

    expect(files, isNotEmpty, reason: 'run from the repository root');
    expect(offenders, isEmpty);
  });
}
