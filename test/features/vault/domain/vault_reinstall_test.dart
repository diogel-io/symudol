import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';

import '../../../fakes/fake_install_marker.dart';
import '../../../fakes/fake_nip46_session_store.dart';
import '../../../fakes/fake_nip55_permission_store.dart';
import '../../../fakes/fake_vault_store.dart';

/// On iOS the Keychain outlives an uninstall, so a vault found with no install
/// marker is from an earlier install and is wiped (diogel-io/symudol#51).
void main() {
  setUp(() => ConcurrencyUtils.useSynchronousTasks = true);
  tearDown(() => ConcurrencyUtils.useSynchronousTasks = false);

  /// A store holding a vault with one identity, as an earlier install left it.
  Future<FakeVaultStore> storeWithVault() async {
    final store = FakeVaultStore();
    final earlier = VaultServiceImpl(store);
    await earlier.createVault('123456');
    await earlier.createIdentity(displayName: 'Earlier');
    return store;
  }

  VaultServiceImpl serviceFor(
    FakeVaultStore store,
    FakeInstallMarker marker, {
    required bool ios,
    FakeNip55PermissionStore? nip55,
  }) {
    return VaultServiceImpl(
      store,
      installMarker: marker,
      detectReinstall: ios,
      nip55PermissionStore: nip55 ?? FakeNip55PermissionStore(),
      nip46SessionStore: FakeNip46SessionStore(),
    );
  }

  test('iOS: a vault with no marker is wiped and the marker made', () async {
    final store = await storeWithVault();
    final marker = FakeInstallMarker();

    final service = serviceFor(store, marker, ios: true);
    await service.init();

    expect(service.state, isA<NoVault>());
    expect(await store.getWrappedDek(), isNull);
    expect(await store.getKeyEnvelope(), isNull);
    expect(await store.getIdentities(), isEmpty);
    expect(marker.present, isTrue);
  });

  test('iOS: a first install with no vault only makes the marker', () async {
    final store = FakeVaultStore();
    final marker = FakeInstallMarker();

    final service = serviceFor(store, marker, ios: true);
    await service.init();

    expect(service.state, isA<NoVault>());
    expect(marker.present, isTrue);
    // The marker is in place before setup, so the new vault is kept.
    await service.createVault('123456');
    await serviceFor(store, marker, ios: true).init();
    expect(await store.getWrappedDek(), isNotNull);
  });

  test('iOS: with the marker, the vault is kept', () async {
    final store = await storeWithVault();
    final marker = FakeInstallMarker(present: true);

    final service = serviceFor(store, marker, ios: true);
    await service.init();

    expect(service.state, isA<VaultLocked>());
    expect(await store.getIdentities(), hasLength(1));
  });

  test(
    'Android: a vault with no marker is kept and the marker unread',
    () async {
      final store = await storeWithVault();
      final marker = FakeInstallMarker();

      final service = serviceFor(store, marker, ios: false);
      await service.init();

      expect(service.state, isA<VaultLocked>());
      expect(await store.getIdentities(), hasLength(1));
      expect(marker.reads, 0);
      expect(marker.present, isFalse);
    },
  );

  test(
    'without a marker the check never runs, whatever the platform',
    () async {
      final store = await storeWithVault();

      final service = VaultServiceImpl(store, detectReinstall: true);
      await service.init();

      expect(service.state, isA<VaultLocked>());
    },
  );

  test('iOS: a marker that cannot be read wipes nothing', () async {
    final store = await storeWithVault();
    final marker = FakeInstallMarker()..throwOnRead = true;

    final service = serviceFor(store, marker, ios: true);
    await service.init();

    expect(service.state, isA<VaultLocked>());
    expect(await store.getWrappedDek(), isNotNull);
  });

  test(
    'iOS: a wipe that fails makes no marker, so it is tried again',
    () async {
      final store = await storeWithVault();
      store.shouldThrowOnClearAll = true;
      final marker = FakeInstallMarker();

      await serviceFor(store, marker, ios: true).init();
      expect(marker.present, isFalse);

      store.shouldThrowOnClearAll = false;
      final next = serviceFor(store, marker, ios: true);
      await next.init();
      expect(next.state, isA<NoVault>());
      expect(await store.getWrappedDek(), isNull);
      expect(marker.present, isTrue);
    },
  );

  test('iOS: a check that storage cut short runs again on a retry', () async {
    final store = await storeWithVault();
    store.shouldThrowStorageError = true;
    final marker = FakeInstallMarker();
    final service = serviceFor(store, marker, ios: true);
    await expectLater(service.init(), throwsA(anything));
    expect(marker.present, isFalse);

    store.shouldThrowStorageError = false;
    await service.init();

    expect(service.state, isA<NoVault>());
    expect(marker.present, isTrue);
  });

  test('iOS: a vault made after the check failed is kept', () async {
    final store = FakeVaultStore();
    final marker = FakeInstallMarker()..throwOnRead = true;
    final service = serviceFor(store, marker, ios: true);
    await service.init();
    await service.createVault('123456');

    marker.throwOnRead = false;
    final next = serviceFor(store, marker, ios: true);
    await next.init();

    expect(next.state, isA<VaultLocked>());
  });

  test('iOS: the check runs once per process', () async {
    final store = FakeVaultStore();
    final marker = FakeInstallMarker();

    final service = serviceFor(store, marker, ios: true);
    await service.init();
    await service.init();

    expect(marker.reads, 1);
  });
}
