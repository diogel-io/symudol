import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/vault/data/platform_biometric_vault.dart';
import 'package:symudol/features/vault/data/platform_monotonic_clock.dart';
import 'package:symudol/features/vault/domain/biometric_vault.dart';
import 'package:symudol/features/vault/domain/vault_exceptions.dart';

/// The clock and biometric channels as `AppDelegate.swift` answers them
/// (#58).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const clockChannel = MethodChannel('io.diogel.symudol/clock');
  const biometricChannel = MethodChannel('io.diogel.symudol/biometric');

  tearDown(() {
    messenger.setMockMethodCallHandler(clockChannel, null);
    messenger.setMockMethodCallHandler(biometricChannel, null);
  });

  group('PlatformMonotonicClock on iOS', () {
    test('reads time since boot and the boot id', () async {
      messenger.setMockMethodCallHandler(clockChannel, (call) async {
        expect(call.method, 'now');
        return {
          'elapsedRealtimeMs': 123456,
          'bootCount': 0,
          'bootId': 'session:abc',
        };
      });

      final now = await const PlatformMonotonicClock(
        platform: TargetPlatform.iOS,
      ).now();

      expect(now.elapsedMs, 123456);
      expect(now.bootCount, 0);
      expect(now.bootId, 'session:abc');
    });

    test("reads Android's answer, which has no boot id", () async {
      messenger.setMockMethodCallHandler(
        clockChannel,
        (call) async => {'elapsedRealtimeMs': 7, 'bootCount': 4},
      );

      final now = await const PlatformMonotonicClock(
        platform: TargetPlatform.android,
      ).now();

      expect(now.bootCount, 4);
      expect(now.bootId, '');
    });

    test(
      'an iOS answer with no boot id is an error, not one long boot',
      () async {
        messenger.setMockMethodCallHandler(
          clockChannel,
          (call) async => {'elapsedRealtimeMs': 7, 'bootCount': 0},
        );

        await expectLater(
          const PlatformMonotonicClock(platform: TargetPlatform.iOS).now(),
          throwsStateError,
        );
      },
    );

    test('off the phones it falls back to wall time', () async {
      final now = await const PlatformMonotonicClock().now();
      expect(now.bootCount, 0);
      expect(now.bootId, '');
    });
  });

  group('PlatformBiometricVault on iOS', () {
    const vault = PlatformBiometricVault(platform: TargetPlatform.iOS);
    final calls = <MethodCall>[];

    void answer(Object? Function(MethodCall call) reply) {
      calls.clear();
      messenger.setMockMethodCallHandler(biometricChannel, (call) async {
        calls.add(call);
        return reply(call);
      });
    }

    test('reads availability and kind', () async {
      answer(
        (call) => switch (call.method) {
          'availability' => 'available',
          'kind' => 'faceId',
          _ => null,
        },
      );
      expect(await vault.availability(), BiometricAvailability.available);
      expect(await vault.kind(), BiometricKind.faceId);
    });

    test('an unknown kind falls back to the generic wording', () async {
      answer((call) => 'opticId');
      expect(await vault.kind(), BiometricKind.fingerprintOrFace);
    });

    test('a failed kind read falls back to the generic wording', () async {
      answer((call) => throw PlatformException(code: 'failed'));
      expect(await vault.kind(), BiometricKind.fingerprintOrFace);
    });

    test('a wrap names the Keychain item, with no iv or ciphertext', () async {
      answer(
        (call) => {
          'alias': 'symudol_biometric_dek.1',
          'iv': Uint8List(0),
          'ciphertext': Uint8List(0),
        },
      );
      final wrap = await vault.wrap(Uint8List.fromList([1, 2, 3]));
      expect(wrap.alias, 'symudol_biometric_dek.1');
      expect(wrap.iv, '');
      expect(wrap.ciphertext, '');
      expect(calls.single.method, 'wrap');
    });

    test('an unwrap sends the alias and returns the key', () async {
      answer((call) => Uint8List.fromList([9, 9]));
      final dek = await vault.unwrap(
        const BiometricWrap(
          alias: 'symudol_biometric_dek.1',
          iv: '',
          ciphertext: '',
        ),
      );
      expect(dek, [9, 9]);
      expect(calls.single.method, 'unwrap');
      expect(
        (calls.single.arguments as Map)['alias'],
        'symudol_biometric_dek.1',
      );
    });

    for (final (code, matcher) in [
      ('cancelled', isA<BiometricCancelledException>()),
      ('lockedOut', isA<BiometricLockedOutException>()),
      ('keyInvalidated', isA<BiometricKeyInvalidatedException>()),
      ('unavailable', isA<BiometricUnavailableException>()),
      ('failed', isA<BiometricFailedException>()),
    ]) {
      test('maps the $code error', () async {
        answer((call) => throw PlatformException(code: code));
        await expectLater(
          vault.unwrap(
            const BiometricWrap(
              alias: 'symudol_biometric_dek.1',
              iv: '',
              ciphertext: '',
            ),
          ),
          throwsA(matcher),
        );
      });
    }

    test('deleteKey reaches the native side', () async {
      answer((call) => null);
      await vault.deleteKey();
      expect(calls.single.method, 'deleteKey');
    });
  });

  test("Android's kind needs no native call", () async {
    var called = false;
    messenger.setMockMethodCallHandler(biometricChannel, (call) async {
      called = true;
      return null;
    });
    expect(
      await const PlatformBiometricVault(
        platform: TargetPlatform.android,
      ).kind(),
      BiometricKind.fingerprintOrFace,
    );
    expect(called, isFalse);
  });
}
