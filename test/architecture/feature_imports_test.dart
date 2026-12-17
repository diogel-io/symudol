import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The import directives of every Dart file under [dir], as `path:line: text`,
/// that [isOffender] picks out.
List<String> _offendingImports(String dir, bool Function(String) isOffender) {
  final files = Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();
  expect(files, isNotEmpty, reason: 'run from the repository root');

  final offenders = <String>[];
  for (final file in files) {
    final lines = file.readAsLinesSync();
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      final isDirective =
          line.startsWith('import ') ||
          line.startsWith('export ') ||
          line.startsWith('part ');
      if (isDirective && isOffender(line)) {
        offenders.add('${file.path}:${i + 1}: $line');
      }
    }
  }
  return offenders;
}

void main() {
  /// NIP-46 runs on iOS, where NIP-55 doesn't exist, so it must not depend on
  /// the NIP-55 feature. Shared permission types live in
  /// `features/permissions/` (#50).
  test('features/nip46 does not import features/nip55', () {
    expect(
      _offendingImports(
        'lib/features/nip46',
        (line) => line.contains('nip55/'),
      ),
      isEmpty,
    );
  });

  /// The Approval screen and the home shell serve whichever protocols are
  /// registered, so they read no protocol's controller: requests come through
  /// the approval sources in `lib/app/approval_sources.dart` (#49).
  for (final dir in ['lib/features/requests', 'lib/features/navigation']) {
    test('$dir does not import a protocol\'s application layer', () {
      expect(
        _offendingImports(
          dir,
          (line) =>
              line.contains('nip55/application/') ||
              line.contains('nip46/application/'),
        ),
        isEmpty,
      );
    });
  }

  /// Settings shows NIP-55 screens only where NIP-55 exists, by its feature
  /// flag, and reads nothing else of NIP-55's application layer (#49).
  /// NIP-46 is not restricted here: the wipe dialog counts its sessions in
  /// its store (`nip46_providers.dart`) so the controller never starts
  /// relays (#32).
  test('features/settings reads only the NIP-55 feature flag', () {
    expect(
      _offendingImports(
        'lib/features/settings',
        (line) =>
            line.contains('nip55/application/') &&
            !line.contains('nip55/application/nip55_feature.dart'),
      ),
      isEmpty,
    );
  });
}
