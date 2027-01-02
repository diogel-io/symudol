import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/app.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/nip55/application/nip55_providers.dart';
import 'package:symudol/features/nip55/data/nip55_native_mirror_sync.dart';
import 'package:symudol/features/unlock/presentation/unlock_vault_screen.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/presentation/setup_vault_screen.dart';
import 'package:symudol/features/vault/presentation/storage_error_screen.dart';

import '../../../fakes/fake_nip46_session_store.dart';
import '../../../fakes/fake_nip55_permission_store.dart';
import '../../../fakes/fake_vault_store.dart';

class _NativeSync extends Nip55NativeMirrorSync {
  @override
  Future<void> wipeNativeState() async {}

  @override
  Future<void> setActiveIdentityPubkey(String? pubkey) async {}

  @override
  Future<void> clearActiveKey() async {}
}

/// Start-up with storage that can't be read (GHSA-qgvj-2c7p-3wm7): the vault
/// may still be there, so it is neither set up again nor erased unasked.
void main() {
  late FakeVaultStore store;

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultStoreProvider.overrideWithValue(store),
          nip55PermissionStoreProvider.overrideWithValue(
            FakeNip55PermissionStore(),
          ),
          nip55NativeSyncProvider.overrideWithValue(_NativeSync()),
          nip46SessionStoreProvider.overrideWithValue(FakeNip46SessionStore()),
        ],
        child: const DiogelApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> eraseAndConfirm(WidgetTester tester) async {
    final erase = find.text('Erase and start again');
    await tester.ensureVisible(erase);
    await tester.tap(erase);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('wipeVaultConfirmationField')),
      'WIPE',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Wipe vault'));
    await tester.pumpAndSettle();
  }

  setUp(() async {
    store = FakeVaultStore();
    await store.setWrappedDek('wrapped-dek-placeholder');
    store.shouldThrowStorageError = true;
  });

  testWidgets('says so rather than offering setup', (tester) async {
    await pumpApp(tester);

    expect(find.byType(StorageErrorScreen), findsOneWidget);
    expect(find.byType(SetupVaultScreen), findsNothing);
  });

  testWidgets('trying again opens the vault once storage works', (
    tester,
  ) async {
    await pumpApp(tester);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byType(StorageErrorScreen), findsOneWidget);

    store.shouldThrowStorageError = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.byType(UnlockVaultScreen), findsOneWidget);
    expect(await store.getWrappedDek(), 'wrapped-dek-placeholder');
  });

  testWidgets('erasing needs WIPE typed, then offers setup', (tester) async {
    await pumpApp(tester);
    store.shouldThrowStorageError = false;

    await eraseAndConfirm(tester);

    expect(find.byType(SetupVaultScreen), findsOneWidget);
    expect(await store.getWrappedDek(), isNull);
  });

  testWidgets('erasing is followed up as any other wipe', (tester) async {
    await pumpApp(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(StorageErrorScreen)),
    );
    final before = container.read(nip55PermissionControllerProvider.notifier);
    store.shouldThrowStorageError = false;

    await eraseAndConfirm(tester);

    // Trusted apps starts again rather than showing what was erased.
    expect(
      container.read(nip55PermissionControllerProvider.notifier),
      isNot(same(before)),
    );
  });

  testWidgets('an erase that fails says so and can be tried again', (
    tester,
  ) async {
    await pumpApp(tester);

    await eraseAndConfirm(tester);

    expect(tester.takeException(), isNull);
    expect(find.byType(StorageErrorScreen), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.text('The wipe did not finish. Please try again.'),
      findsOneWidget,
    );
  });
}
