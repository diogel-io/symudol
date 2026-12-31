// The first-run flow on an iOS simulator, against the real plugins: the
// Keychain through flutter_secure_storage, Argon2id and secp256k1
// (diogel-io/symudol#47), then a reinstall, which must wipe the vault the
// Keychain kept (#51). CI runs it in the ios-simulator job of
// .github/workflows/ios.yml. To run it locally, boot a simulator and run:
//
//   flutter test integration_test/ios_smoke_test.dart -d <simulator id>
//
// It erases the app's stored vault first, so never point it at a device
// that holds a vault you want to keep.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symudol/app/app.dart';
import 'package:symudol/features/accounts/presentation/widgets/create_identity_dialog.dart';
import 'package:symudol/features/accounts/presentation/widgets/identity_tile.dart';
import 'package:symudol/features/navigation/presentation/main_navigation_screen.dart';
import 'package:symudol/features/nip46/application/nip46_push.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_push.dart';
import 'package:symudol/features/nip46/presentation/nip46_connections_screen.dart';
import 'package:symudol/features/profile/application/own_relay_list.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/unlock/presentation/unlock_vault_screen.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/data/install_marker.dart';
import 'package:symudol/features/vault/data/secure_storage_vault_store.dart';
import 'package:symudol/features/vault/presentation/setup_vault_screen.dart';

const _pin = '123456';
const _name = 'Simulator smoke';

/// The longest one step may take. A PIN step runs Argon2id at the default
/// parameters in a debug build, which is slow on a CI simulator.
const _stepTimeout = Duration(minutes: 5);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await SecureStorageVaultStore().clearAll();
  });

  tearDownAll(() async {
    await SecureStorageVaultStore().clearAll();
  });

  // Asking for a token would show nothing, but a simulator may not get one.
  testWidgets('iOS answers whether notifications are allowed', (_) async {
    expect(
      await const MethodChannelNip46Push().permission(),
      Nip46PushPermission.notAsked,
    );
  });

  // The channel itself: the Dart side answers for a missing one (#62).
  testWidgets('iOS answers whether a notification was tapped', (_) async {
    const channel = MethodChannel('io.diogel.symudol/nip46_notifications');
    expect(await channel.invokeMethod<bool>('takeOpened'), isFalse);
    await channel.invokeMethod<void>('clear');
  });

  testWidgets(
    'set up a vault, add an identity, lock and unlock',
    (tester) async {
      await tester.pumpWidget(const ProviderScope(child: DiogelApp()));
      await _pumpUntil(tester, find.byType(SetupVaultScreen));

      // Set up the vault: the PIN, then the same PIN to confirm it.
      expect(find.text('Create a security PIN'), findsOneWidget);
      await _enterPin(tester);
      await _pumpUntil(tester, find.text('Confirm your PIN'));
      await _enterPin(tester);
      await _pumpUntil(tester, find.byType(MainNavigationScreen));
      expect(tester.takeException(), isNull);

      // Add an identity from the Accounts tab.
      await tester.tap(find.text('Add New'));
      await _pumpUntil(tester, find.byType(CreateIdentityDialog));
      await tester.enterText(find.byType(TextField), _name);
      await tester.tap(find.text('Create'));
      await _pumpUntil(tester, find.byType(IdentityTile));
      // The dialog closes with an animation after the tile appears.
      await _pumpUntil(tester, find.byType(CreateIdentityDialog), gone: true);
      expect(find.text(_name), findsWidgets);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainNavigationScreen)),
      );
      final identity = container.read(vaultControllerProvider).activeIdentity;
      expect(identity, isNotNull);
      expect(identity!.publicKey, matches(RegExp(r'^[0-9a-f]{64}$')));

      // "Identity created successfully" would cover Lock Vault and take the
      // tap meant for it.
      await _pumpUntil(tester, find.byType(SnackBar), gone: true);

      // Lock from Settings.
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await _pumpUntil(tester, find.byIcon(Icons.settings));
      await tester.scrollUntilVisible(
        find.text('Lock Vault'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Lock Vault'));
      await _pumpUntil(tester, find.byType(UnlockVaultScreen));

      // Unlock with the PIN: the same identity is back.
      await _enterPin(tester);
      await _pumpUntil(tester, find.byType(MainNavigationScreen));
      final unlocked = container.read(vaultControllerProvider).activeIdentity;
      expect(unlocked?.publicKey, identity.publicKey);
      expect(unlocked?.displayName, _name);
      expect(tester.takeException(), isNull);

      // Generate a bunker:// token (#56): Settings, Remote Signer, New
      // connection, Generate. The token's QR code and text must show.
      // Unlocking returns to the first tab: open Settings again, from the top.
      if (find.byIcon(Icons.settings_outlined).evaluate().isNotEmpty) {
        await tester.tap(find.byIcon(Icons.settings_outlined));
      }
      await _pumpUntil(tester, find.byIcon(Icons.settings));
      await tester.fling(
        find.byType(Scrollable).first,
        const Offset(0, 3000),
        3000,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.scrollUntilVisible(
        find.text('Remote Signer (NIP-46)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Remote Signer (NIP-46)'));
      await _pumpUntil(tester, find.byType(Nip46ConnectionsScreen));
      // Let the page finish sliding in before tapping its app bar.
      await tester.pump(const Duration(seconds: 1));
      // The token names relays from the identity's relay list. Give it one
      // here: a new identity has none, and a lookup would need the network.
      container.read(ownRelayListProvider(identity.publicKey).notifier).known(
        const [RelayListEntry('wss://relay.example.com')],
      );
      await tester.tap(find.byTooltip('New connection'));
      await _pumpUntil(tester, find.text('wss://relay.example.com'));
      // Let the sheet finish sliding up, then bring the button into view.
      await tester.pump(const Duration(seconds: 1));
      await tester.ensureVisible(find.text('Generate bunker:// token'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Generate bunker:// token'));
      await _pumpUntil(tester, find.byKey(const Key('nip46BunkerQrCode')));
      expect(find.textContaining('bunker://'), findsWidgets);
      expect(tester.takeException(), isNull);

      // A reinstall (#51): the app's container is new, so the install marker
      // is gone, while the Keychain still holds the vault. A fresh start of
      // the app must wipe it and show setup.
      final support = await tester.runAsync(getApplicationSupportDirectory);
      await tester.runAsync(
        () => File('${support!.path}/${FileInstallMarker.fileName}').delete(),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(key: UniqueKey(), child: const DiogelApp()),
      );
      await _pumpUntil(tester, find.byType(SetupVaultScreen));
      final wrappedDek = await tester.runAsync(
        () => SecureStorageVaultStore().getWrappedDek(),
      );
      expect(wrappedDek, isNull);
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

Future<void> _enterPin(WidgetTester tester) async {
  for (final digit in _pin.split('')) {
    await tester.tap(find.text(digit).last);
    await tester.pump();
  }
}

/// Pumps frames until [finder] matches, or with [gone] until it matches
/// nothing, rather than pumpAndSettle: profile lookups over the network can
/// keep a spinner running.
Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  bool gone = false,
}) async {
  final what = '${gone ? 'gone: ' : ''}${finder.describeMatch(Plurality.one)}';
  final started = DateTime.now();
  final deadline = started.add(_stepTimeout);
  var lastReport = started;
  debugPrint('smoke: waiting for $what');
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isEmpty == gone) {
      debugPrint(
        'smoke: done after ${DateTime.now().difference(started).inSeconds}s',
      );
      return;
    }
    if (DateTime.now().difference(lastReport) > const Duration(seconds: 30)) {
      lastReport = DateTime.now();
      debugPrint(
        'smoke: still waiting for $what, '
        '${lastReport.difference(started).inSeconds}s',
      );
    }
  }
  fail(
    'Timed out after $_stepTimeout waiting for $finder'
    '${gone ? ' to go' : ''}',
  );
}
