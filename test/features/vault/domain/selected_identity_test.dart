import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/requests/domain/nostr_event_draft.dart';
import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/vault/data/secure_storage_vault_store.dart';
import 'package:symudol/features/vault/domain/vault_exceptions.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';

import '../../../fakes/fake_monotonic_clock.dart';
import '../../../fakes/fake_vault_store.dart';

/// A store whose selection can fail to read or save, or save slowly.
class _SelectionStore extends FakeVaultStore {
  bool failRead = false;
  bool failSave = false;
  Completer<void>? holdSave;

  @override
  Future<String?> getActiveIdentityId() async {
    if (failRead) throw const VaultStorageException('read failed');
    return super.getActiveIdentityId();
  }

  @override
  Future<void> setActiveIdentityId(String id) async {
    if (failSave) throw const VaultStorageException('save failed');
    await holdSave?.future;
    await super.setActiveIdentityId(id);
  }
}

// The selection lives in storage. Nothing in memory may outlive or outvote it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => ConcurrencyUtils.useSynchronousTasks = true);
  tearDown(() => ConcurrencyUtils.useSynchronousTasks = false);

  final draft = NostrEventDraft(
    kind: 1,
    content: 'hello',
    tags: const [],
    createdAt: DateTime.utc(2026),
  );

  group('with the app\'s own storage', () {
    // A new service and store each time, as after the app was closed.
    Future<VaultController> start() async {
      final controller = VaultController(
        VaultServiceImpl(
          SecureStorageVaultStore(storage: const FlutterSecureStorage()),
          clock: FakeMonotonicClock(),
        ),
      );
      await controller.initialize();
      return controller;
    }

    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      test('the selection survives a lock and a restart on ${platform.name}',
          () async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        FlutterSecureStorage.setMockInitialValues({});
        final first = await start();
        await first.createVault('123456');
        await first.createIdentity(displayName: 'Alice');
        await first.createIdentity(displayName: 'Bob');
        final bob = first.state.identities.firstWhere(
          (i) => i.displayName == 'Bob',
        );

        await first.setActiveIdentity(bob.localId);
        expect(first.state.activeIdentity, bob);

        await first.lock();
        expect(first.state.activeIdentity, isNull);
        await first.unlock('123456');
        expect(first.state.activeIdentity, bob);

        final second = await start();
        expect(second.state.activeIdentity, isNull);
        await second.unlock('123456');
        expect(second.state.activeIdentity, bob);
        expect(
          second.state.identities.where((i) => i.isActive).single,
          bob,
        );
      });
    }
  });

  group('storage decides', () {
    late _SelectionStore store;
    late VaultServiceImpl service;
    late String alice;
    late String bob;

    setUp(() async {
      store = _SelectionStore();
      service = VaultServiceImpl(store, clock: FakeMonotonicClock());
      await service.createVault('123456');
      alice = (await service.createIdentity(displayName: 'Alice')).localId;
      bob = (await service.createIdentity(displayName: 'Bob')).localId;
    });

    test('signing goes by the stored selection', () async {
      // Memory still says Alice.
      await store.setActiveIdentityId(bob);
      expect(service.activeIdentity?.localId, alice);

      await expectLater(
        service.signNostrEvent(identityLocalId: alice, draft: draft),
        throwsA(isA<IdentityMismatchException>()),
      );
      expect(await service.getActivePrivateKey(), isNull);

      // Listing the identities, as the Accounts screen does, catches up.
      final listed = await service.listIdentities();
      expect(listed.singleWhere((i) => i.isActive).localId, bob);
      expect(service.activeIdentity?.localId, bob);
    });

    test('a switch that is not saved leaves the old selection', () async {
      store.failSave = true;

      await expectLater(
        service.setActiveIdentity(bob),
        throwsA(isA<VaultStorageException>()),
      );

      expect(service.activeIdentity?.localId, alice);
      expect(await store.getActiveIdentityId(), alice);
    });

    test('an unlock that cannot read the selection stays locked', () async {
      await service.setActiveIdentity(bob);
      await service.lock();
      store.failRead = true;

      await expectLater(
        service.unlock('123456'),
        throwsA(isA<VaultStorageException>()),
      );
      expect(service.state, isA<VaultLocked>());

      store.failRead = false;
      await service.unlock('123456');
      expect(service.activeIdentity?.localId, bob);
    });

    test('a new identity never replaces the selection', () async {
      await service.setActiveIdentity(bob);

      final carol = await service.createIdentity(displayName: 'Carol');

      expect(carol.isActive, isFalse);
      expect(await store.getActiveIdentityId(), bob);
    });

    test('of two quick switches the last one is kept', () async {
      store.holdSave = Completer();
      final toBob = service.setActiveIdentity(bob);
      final toAlice = service.setActiveIdentity(alice);
      store.holdSave!.complete();
      await Future.wait([toBob, toAlice]);

      expect(service.activeIdentity?.localId, alice);
      expect(await store.getActiveIdentityId(), alice);
    });

    test('a lock during a switch leaves none selected until unlock', () async {
      store.holdSave = Completer();
      final toBob = service.setActiveIdentity(bob);
      await Future<void>.delayed(Duration.zero);
      await service.lock();
      store.holdSave!.complete();
      await toBob;

      expect(service.activeIdentity, isNull);

      await service.unlock('123456');
      expect(service.activeIdentity?.localId, bob);
    });
  });
}
