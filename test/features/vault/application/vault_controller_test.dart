import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/vault/data/vault_identity_record.dart';
import 'package:symudol/features/vault/domain/vault_exceptions.dart';
import 'package:symudol/features/vault/domain/vault_failure.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../../fakes/fake_biometric_vault.dart';
import '../../../fakes/fake_vault_store.dart';

/// Can fail only the read of every identity, which follows an unlock.
class _UnreadableIdentitiesStore extends FakeVaultStore {
  bool failIdentities = false;

  @override
  Future<List<VaultIdentityRecord>> getIdentities() async {
    if (failIdentities) {
      throw const VaultStorageException('Simulated readAll error');
    }
    return super.getIdentities();
  }
}

void main() {
  late FakeVaultStore store;
  late VaultServiceImpl service;
  late VaultController controller;

  setUp(() async {
    store = FakeVaultStore();
    service = VaultServiceImpl(store);
    await service.init();
    controller = VaultController(service);
  });

  group('VaultController', () {
    test('initial state should be NoVault if store is empty', () {
      expect(controller.state.vaultState, isA<NoVault>());
      expect(controller.state.identities, isEmpty);
      expect(controller.state.activeIdentity, isNull);
    });

    // The app would show it locked, so no timer would ever lock it
    // (GHSA-qgvj-2c7p-3wm7).
    group('a vault that opens but cannot be read is locked again', () {
      late _UnreadableIdentitiesStore unreadable;

      setUp(() async {
        unreadable = _UnreadableIdentitiesStore();
        service = VaultServiceImpl(unreadable);
        await service.init();
        controller = VaultController(service);
      });

      test('after an unlock', () async {
        await controller.createVault('1234');
        await controller.lock();
        unreadable.failIdentities = true;

        await controller.unlock('1234');

        expect(service.state, isA<VaultLocked>());
        expect(controller.state.vaultState, isA<VaultLocked>());
        expect(controller.state.failure, isA<SecureStorageFailure>());

        unreadable.failIdentities = false;
        await controller.unlock('1234');
        expect(controller.state.vaultState, isA<VaultUnlocked>());
      });

      test('after it is created, and setup is not offered again', () async {
        unreadable.failIdentities = true;

        await controller.createVault('1234');

        expect(service.state, isA<VaultLocked>());
        expect(controller.state.storageUnreadable, isTrue);

        unreadable.failIdentities = false;
        await controller.initialize();
        expect(controller.state.vaultState, isA<VaultLocked>());
        expect(controller.state.storageUnreadable, isFalse);
      });
    });

    test('createVault should transition state to Unlocked', () async {
      await controller.createVault('1234');

      expect(controller.state.vaultState, isA<VaultUnlocked>());
      expect(await store.getWrappedDek(), isNotNull);
    });

    test(
      'lock and unlock should update state correctly and lock should clear identities',
      () async {
        await controller.createVault('1234');
        await controller.createIdentity(displayName: 'Test');
        expect(controller.state.vaultState, isA<VaultUnlocked>());
        expect(controller.state.identities, isNotEmpty);

        await controller.lock();
        expect(controller.state.vaultState, isA<VaultLocked>());
        expect(controller.state.identities, isEmpty);

        await controller.unlock('1234');
        expect(controller.state.vaultState, isA<VaultUnlocked>());
        expect(controller.state.identities, isNotEmpty);
      },
    );

    test(
      'createIdentity should update identities list and activeIdentity',
      () async {
        await controller.createVault('1234');

        await controller.createIdentity(displayName: 'Test Identity');

        expect(controller.state.identities, hasLength(1));
        expect(
          controller.state.identities.first.displayName,
          equals('Test Identity'),
        );
        expect(controller.state.activeIdentity, isNotNull);
        expect(
          controller.state.activeIdentity?.displayName,
          equals('Test Identity'),
        );
      },
    );

    test('setActiveIdentity should update activeIdentity', () async {
      await controller.createVault('1234');

      await controller.createIdentity(displayName: 'Id 1');
      final firstIdentity = controller.state.activeIdentity!;
      expect(firstIdentity.displayName, equals('Id 1'));

      await controller.createIdentity(displayName: 'Id 2');
      // In VaultServiceImpl, creating a second identity does NOT automatically change activeIdentity
      // if one is already set. Let's verify this assumption.

      await controller.setActiveIdentity(
        controller.state.identities
            .firstWhere((i) => i.displayName == 'Id 2')
            .localId,
      );
      final secondIdentity = controller.state.activeIdentity!;

      expect(secondIdentity.displayName, equals('Id 2'));

      await controller.setActiveIdentity(firstIdentity.localId);
      expect(
        controller.state.activeIdentity?.localId,
        equals(firstIdentity.localId),
      );
      expect(controller.state.activeIdentity?.displayName, equals('Id 1'));
    });

    test(
      'active identity flag in identities list should be correct in controller state',
      () async {
        await controller.createVault('1234');
        await controller.createIdentity(displayName: 'Id 1');
        await controller.createIdentity(displayName: 'Id 2');

        final id1 = controller.state.identities.firstWhere(
          (i) => i.displayName == 'Id 1',
        );
        final id2 = controller.state.identities.firstWhere(
          (i) => i.displayName == 'Id 2',
        );

        // Id 1 should be active (first created)
        expect(id1.isActive, isTrue);
        expect(id2.isActive, isFalse);

        // Switch to Id 2
        await controller.setActiveIdentity(id2.localId);

        final updatedId1 = controller.state.identities.firstWhere(
          (i) => i.displayName == 'Id 1',
        );
        final updatedId2 = controller.state.identities.firstWhere(
          (i) => i.displayName == 'Id 2',
        );

        expect(updatedId1.isActive, isFalse);
        expect(updatedId2.isActive, isTrue);
      },
    );

    test(
      'mutation operations should be blocked when locked and set failure',
      () async {
        await controller.createVault('1234');
        await controller.lock();

        expect(controller.state.vaultState, isA<VaultLocked>());

        await controller.createIdentity(displayName: 'Should fail');
        expect(controller.state.identities, isEmpty);
        expect(controller.state.failure, isA<VaultLockedFailure>());

        controller.clearFailure();
        expect(controller.state.failure, isNull);

        await controller.importIdentity('nsec1...', displayName: 'Should fail');
        expect(controller.state.identities, isEmpty);
        expect(controller.state.failure, isA<VaultLockedFailure>());
      },
    );

    test(
      'importIdentity should map VaultStorageException to UI-safe failure',
      () async {
        await controller.createVault('1234');

        // Attempt to import an invalid key
        await controller.importIdentity('invalid-key');

        expect(controller.state.failure, isA<UnsupportedKeyFormatFailure>());

        // Create an identity then try to import it again (duplicate)
        await service.createIdentity();
        // We need a real private key for a successful import first to then fail on duplicate,
        // but VaultServiceImpl.createIdentity doesn't expose the private key easily here.
        // Let's use a known private key.
        const privateKey =
            '0000000000000000000000000000000000000000000000000000000000000001';
        await controller.importIdentity(privateKey);
        expect(controller.state.failure, isNull);

        await controller.importIdentity(privateKey);
        expect(controller.state.failure, isA<DuplicateIdentityFailure>());
      },
    );
  });

  group('VaultController biometric status reads (#108)', () {
    test('only a vault state change or a biometric action reads it', () async {
      final biometric = FakeBiometricVault();
      controller = VaultController(
        VaultServiceImpl(FakeVaultStore(), biometricVault: biometric),
      );
      await controller.createVault('123456');
      final afterCreate = biometric.availabilityReads;
      expect(afterCreate, greaterThan(0));

      await controller.setInactivityTimeout(10);
      await controller.createIdentity(displayName: 'Test');
      expect(biometric.availabilityReads, afterCreate);

      await controller.enableBiometricUnlock('123456');
      expect(controller.state.biometricUnlock.enabled, isTrue);
      final afterEnable = biometric.availabilityReads;

      await controller.lock();
      expect(biometric.availabilityReads, greaterThan(afterEnable));
      expect(controller.state.biometricUnlock.enabled, isTrue);
    });
  });

  group('VaultController wipe', () {
    test('wipe returns to NoVault with no failure', () async {
      await controller.createVault('1234');
      await controller.createIdentity(displayName: 'Test');

      final failure = await controller.wipe();

      expect(failure, isNull);
      expect(controller.state.vaultState, isA<NoVault>());
      expect(controller.state.identities, isEmpty);
      expect(controller.state.activeIdentity, isNull);
      expect(controller.state.isLoading, isFalse);
      expect(await store.getWrappedDek(), isNull);
    });

    test('an incomplete wipe reports a failure', () async {
      final wiping = VaultServiceImpl(
        store,
        wipeNativeState: () async => throw Exception('native failed'),
      );
      await wiping.createVault('1234');
      final wipingController = VaultController(wiping);
      addTearDown(wipingController.dispose);
      // Let the constructor's initialize() finish first.
      await Future<void>.delayed(Duration.zero);

      final failure = await wipingController.wipe();

      expect(failure, isA<VaultWipeIncompleteFailure>());
      expect(wipingController.state.failure, isA<VaultWipeIncompleteFailure>());
      expect(wipingController.state.vaultState, isA<NoVault>());
    });
  });

  backgroundLockDelayControllerTests();

  group('exportPrivateKey (#24)', () {
    test('returns the nsec for the right PIN', () async {
      await controller.createVault('123456');
      await controller.createIdentity(displayName: 'Work');
      final identity = controller.state.activeIdentity!;

      final (nsec, failure) = await controller.exportPrivateKey(
        pin: '123456',
        identityLocalId: identity.localId,
      );

      expect(failure, isNull);
      expect(nsec, startsWith('nsec1'));
      expect(controller.state.isLoading, isFalse);
    });

    test('maps a wrong PIN to InvalidPinFailure and returns no key', () async {
      await controller.createVault('123456');
      await controller.createIdentity();
      final identity = controller.state.activeIdentity!;

      final (nsec, failure) = await controller.exportPrivateKey(
        pin: '654321',
        identityLocalId: identity.localId,
      );

      expect(nsec, isNull);
      expect(failure, isA<InvalidPinFailure>());
      expect(controller.state.vaultState, isA<VaultUnlocked>());
    });
  });
}

void backgroundLockDelayControllerTests() {
  group('VaultController background lock delay', () {
    late FakeVaultStore store;
    late VaultServiceImpl service;
    late VaultController controller;

    setUp(() async {
      store = FakeVaultStore();
      service = VaultServiceImpl(store);
      await service.init();
      controller = VaultController(service);
    });

    test('defaults to 5 minutes when unset', () async {
      await controller.createVault('1234');

      expect(controller.state.backgroundLockDelayMinutes, 5);
    });

    test('persists updates and refreshes locked state', () async {
      await controller.createVault('1234');
      await controller.setBackgroundLockDelayMinutes(15);

      expect(controller.state.backgroundLockDelayMinutes, 15);
      expect(await store.getBackgroundLockDelayMinutes(), 15);

      await controller.lock();
      expect(controller.state.backgroundLockDelayMinutes, 15);
    });

    test('rejects unsupported values', () async {
      await controller.createVault('1234');
      await controller.setBackgroundLockDelayMinutes(-2);

      expect(controller.state.backgroundLockDelayMinutes, 5);
      expect(controller.state.failure, isA<SecureStorageFailure>());
    });
  });

  group('VaultController.changePin (#21)', () {
    late VaultController controller;

    setUp(() async {
      final service = VaultServiceImpl(FakeVaultStore());
      await service.init();
      controller = VaultController(service);
    });

    test('returns null and the new PIN unlocks', () async {
      await controller.createVault('123456');

      expect(await controller.changePin('123456', '654321'), isNull);
      expect(controller.state.failure, isNull);
      expect(controller.state.isLoading, isFalse);

      await controller.lock();
      await controller.unlock('654321');
      expect(controller.state.vaultState, isA<VaultUnlocked>());
    });

    test('a wrong current PIN returns InvalidPinFailure and is counted', () async {
      await controller.createVault('123456');

      final failure = await controller.changePin('000000', '654321');

      expect(failure, isA<InvalidPinFailure>());
      // Only the Change PIN screen shows it; it is not left for others.
      expect(controller.state.failure, isNull);
      expect(controller.state.failedUnlockAttempts, 1);
      expect(controller.state.vaultState, isA<VaultUnlocked>());
    });
  });
}
