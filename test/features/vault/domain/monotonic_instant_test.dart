import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/vault/domain/monotonic_clock.dart';
import 'package:symudol/features/vault/domain/vault_lockout.dart';

/// The boot identifier iOS adds to clock readings (#58).
void main() {
  group('MonotonicInstant', () {
    test('a reading saved before #58 has no boot id', () {
      final instant = MonotonicInstant.fromJson({
        'elapsedMs': 5,
        'bootCount': 3,
      });
      expect(instant.bootId, '');
      expect(instant.toJson(), {'elapsedMs': 5, 'bootCount': 3});
    });

    test('keeps the boot id through JSON', () {
      const instant = MonotonicInstant(
        elapsedMs: 5,
        bootCount: 0,
        bootId: 'session:a',
      );
      final back = MonotonicInstant.fromJson(instant.toJson());
      expect(back.bootId, 'session:a');
      expect(back.isSameBootAs(instant), isTrue);
    });

    test('another boot id is another boot', () {
      const a = MonotonicInstant(elapsedMs: 5, bootCount: 0, bootId: 'x');
      const b = MonotonicInstant(elapsedMs: 9, bootCount: 0, bootId: 'y');
      const c = MonotonicInstant(elapsedMs: 9, bootCount: 1, bootId: 'x');
      expect(a.isSameBootAs(b), isFalse);
      expect(a.isSameBootAs(c), isFalse);
    });
  });

  group('VaultLockout', () {
    test('is measured only on the boot it started on', () {
      final lockout = VaultLockout.startingAt(
        const MonotonicInstant(elapsedMs: 1000, bootCount: 0, bootId: 'x'),
        const Duration(seconds: 30),
      );
      expect(
        lockout.remainingAt(
          const MonotonicInstant(elapsedMs: 21000, bootCount: 0, bootId: 'x'),
        ),
        const Duration(seconds: 10),
      );
      expect(
        lockout.remainingAt(
          const MonotonicInstant(elapsedMs: 21000, bootCount: 0, bootId: 'y'),
        ),
        const Duration(seconds: 30),
      );
    });

    test('keeps the boot id through JSON, and reads one saved before #58', () {
      final lockout = VaultLockout.startingAt(
        const MonotonicInstant(elapsedMs: 1000, bootCount: 0, bootId: 'x'),
        const Duration(seconds: 30),
      );
      expect(VaultLockout.fromJson(lockout.toJson()), lockout);
      expect(
        VaultLockout.fromJson({
          'bootCount': 2,
          'startElapsedMs': 1,
          'durationMs': 3,
        }).bootId,
        '',
      );
    });
  });
}
