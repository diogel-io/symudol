import 'dart:async';

import 'package:dart_nostr/dart_nostr.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/profile/application/own_relay_list.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/profile/data/relay_profile_service.dart';
import 'package:symudol/features/profile/domain/profile_network_settings.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/nip46/application/nip46_controller.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/nip46/data/dart_nip46_crypto.dart';
import 'package:symudol/features/nip46/presentation/nip46_connection_qr_sheet.dart';
import 'package:symudol/features/nip46/presentation/nip46_qr_scan_screen.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';
import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';

import '../../../fakes/fake_nip46_session_store.dart';
import '../../../fakes/fake_profile_network_store.dart';
import '../../../fakes/fake_profile_relay_client.dart';
import '../../../fakes/fake_vault_store.dart';
import '../data/fake_nip46_relay_service.dart';

const _clientPubkey =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _nostrconnect =
    'nostrconnect://$_clientPubkey?relay=wss%3A%2F%2Frelay.example.com'
    '&secret=s1&name=Scanned';

/// Returns [result] from a scan, or reports no camera (#31).
class _FakeScanner implements Nip46QrScanner {
  final bool available;
  final String? result;
  int scans = 0;

  _FakeScanner({this.available = true, this.result});

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<String?> scan(BuildContext context) async {
    scans++;
    return result;
  }
}

void main() {
  late VaultServiceImpl vaultService;
  late VaultController vaultController;
  late Nip46Controller controller;

  // The sheet is only shown with the vault unlocked (#32).
  setUp(() async {
    ConcurrencyUtils.useSynchronousTasks = true;
    vaultService = VaultServiceImpl(FakeVaultStore());
    await vaultService.createVault('1234');
    await vaultService.createIdentity(displayName: 'Test');
    vaultController = VaultController(vaultService);
    await vaultController.initialize();
  });

  tearDown(() => ConcurrencyUtils.useSynchronousTasks = false);

  /// Opens the sheet as Remote Signer does, so an import closes it.
  Future<void> openSheet(
    WidgetTester tester, {
    Nip46QrScanner? scanner,
    bool notify = false,
    FakeProfileRelayClient? lookups,
    Future<void>? holdSettings,
  }) async {
    controller = Nip46Controller(
      sessionStore: FakeNip46SessionStore([]),
      vaultService: vaultService,
      vaultController: vaultController,
      relayService: FakeNip46RelayService(),
      crypto: const DartNip46Crypto(DartNostrCryptoService()),
      ownRelays: (_) => const [RelayListEntry('wss://relay.example.com')],
      notifyRelay: 'wss://relay.diogel.io',
    );
    if (notify) await controller.setNotifyAboutRequests(true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          nip46ControllerProvider.overrideWith((ref) => controller),
          vaultControllerProvider.overrideWith((ref) => vaultController),
          profileNetworkStoreProvider.overrideWithValue(
            FakeProfileNetworkStore(ProfileNetworkSettings.defaults())
              ..hold = holdSettings,
          ),
          relayProfileServiceProvider.overrideWithValue(
            RelayProfileService(client: lookups ?? FakeProfileRelayClient()),
          ),
          nip46QrScannerProvider.overrideWithValue(scanner ?? _FakeScanner()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => const Nip46ConnectionQrSheet(),
                ),
                child: const Text('Open sheet'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open sheet'));
    await tester.pumpAndSettle();
  }

  testWidgets('the nostrconnect:// field offers no Copy or Cut (#96)', (tester) async {
    await openSheet(tester);
    await tester.tap(find.text('Connect to a client'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'nostrconnect://abc?secret=xyz');

    // Select the URI and open the toolbar; the sheet sits in a small test view.
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    field.userUpdateTextEditingValue(
      field.textEditingValue.copyWith(
        selection: const TextSelection(baseOffset: 0, extentOffset: 29),
      ),
      SelectionChangedCause.longPress,
    );
    field.showToolbar();
    await tester.pumpAndSettle();

    expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
    expect(find.text('Copy'), findsNothing);
    expect(find.text('Cut'), findsNothing);
  });

  testWidgets("the token's list shows Diogel's relay with notifications on "
      '(#59)', (tester) async {
    await openSheet(tester, notify: true);
    final pubkey = vaultController.state.activeIdentity!.publicKey;
    ProviderScope.containerOf(
          tester.element(find.byType(Nip46ConnectionQrSheet)),
        )
        .read(ownRelayListProvider(pubkey).notifier)
        .known(const [RelayListEntry('wss://relay.example.com')]);
    await tester.pumpAndSettle();
    expect(find.text('wss://relay.diogel.io'), findsOneWidget);
    expect(find.text('wss://relay.example.com'), findsOneWidget);
    expect(find.textContaining('for notifications'), findsOneWidget);
  });

  // A bunker:// token names only relays in the user's own relay list, which
  // is looked up only when the user asks (#83).
  group('the relay list a token needs', () {
    late FakeProfileRelayClient lookups;

    setUp(() => lookups = FakeProfileRelayClient());

    void holdList() {
      final pubkey = vaultController.state.activeIdentity!.publicKey;
      lookups.held['wss://purplepag.es'] = [
        NostrEvent(
          id: 'list',
          kind: 10002,
          content: '',
          sig: 'sig',
          pubkey: pubkey,
          createdAt: DateTime.fromMillisecondsSinceEpoch(10000),
          tags: const [
            ['r', 'wss://mine.example.com'],
          ],
        ),
      ];
    }

    bool canGenerate(WidgetTester tester) =>
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Generate bunker:// token'),
            )
            .onPressed !=
        null;

    Future<void> lookUp(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('nip46LookUpRelays')));
      await tester.pumpAndSettle();
    }

    testWidgets('is looked up only when asked', (tester) async {
      holdList();
      await openSheet(tester, lookups: lookups);
      expect(lookups.queries, isEmpty);
      expect(canGenerate(tester), isFalse);

      await lookUp(tester);

      expect(lookups.queries, hasLength(1));
      expect(find.text('wss://mine.example.com'), findsOneWidget);
      expect(canGenerate(tester), isTrue);
    });

    testWidgets('is not looked up before the relays asked are named', (
      tester,
    ) async {
      final settings = Completer<void>();
      holdList();
      await openSheet(tester, lookups: lookups, holdSettings: settings.future);
      await lookUp(tester);
      expect(lookups.queries, isEmpty);

      settings.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('purplepag.es'), findsOneWidget);
      await lookUp(tester);
      expect(canGenerate(tester), isTrue);
    });

    testWidgets('can be set up when there is none', (tester) async {
      await openSheet(tester, lookups: lookups);
      await lookUp(tester);

      expect(find.byKey(const Key('nip46SetUpRelays')), findsOneWidget);
      expect(canGenerate(tester), isFalse);
    });

    testWidgets('can be looked up again after a failure', (tester) async {
      holdList();
      lookups.failRelays.add('wss://purplepag.es');
      await openSheet(tester, lookups: lookups);
      await lookUp(tester);
      expect(find.text('Try again'), findsOneWidget);
      expect(canGenerate(tester), isFalse);

      lookups.failRelays.clear();
      await lookUp(tester);
      expect(canGenerate(tester), isTrue);
    });
  });

  group('QR codes (#31)', () {
    testWidgets('shows the generated bunker:// token as a QR code', (tester) async {
      await openSheet(tester);
      expect(find.byType(QrImageView), findsNothing);

      // Nothing to generate with until the relay list is known.
      final generate = find.widgetWithText(
        FilledButton,
        'Generate bunker:// token',
      );
      expect(tester.widget<FilledButton>(generate).onPressed, isNull);
      final pubkey = vaultController.state.activeIdentity!.publicKey;
      ProviderScope.containerOf(tester.element(generate))
          .read(ownRelayListProvider(pubkey).notifier)
          .known(const [RelayListEntry('wss://relay.example.com')]);
      await tester.pumpAndSettle();
      expect(find.text('wss://relay.example.com'), findsOneWidget);
      expect(find.textContaining('diogel.io'), findsNothing);

      await tester.ensureVisible(generate);
      await tester.tap(find.text('Generate bunker:// token'));
      await tester.pumpAndSettle();

      final session = controller.state.sessions.single;
      expect(find.byKey(const Key('nip46BunkerQrCode')), findsOneWidget);
      // The text and Copy stay beside it.
      expect(
        find.textContaining('bunker://${session.remoteSignerPubkey}'),
        findsOneWidget,
      );
      expect(find.text('Copy'), findsOneWidget);
    });

    testWidgets('a scanned nostrconnect:// code is imported for approval', (tester) async {
      final scanner = _FakeScanner(result: _nostrconnect);
      await openSheet(tester, scanner: scanner);
      await tester.tap(find.text('Connect to a client'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('nip46ScanQrCode')));
      await tester.pumpAndSettle();

      expect(scanner.scans, 1);
      final pending = controller.state.pendingApproval;
      expect(pending?.clientPubkey, _clientPubkey);
      expect(pending?.clientName, 'Scanned');
      expect(pending?.pendingSecret, 's1');
    });

    testWidgets('leaving the scanner imports nothing', (tester) async {
      await openSheet(tester, scanner: _FakeScanner());
      await tester.tap(find.text('Connect to a client'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('nip46ScanQrCode')));
      await tester.pumpAndSettle();

      expect(controller.state.pendingApproval, isNull);
      expect(controller.state.sessions, isEmpty);
    });

    testWidgets('with no camera there is no Scan button, and paste still works', (tester) async {
      await openSheet(tester, scanner: _FakeScanner(available: false));
      await tester.tap(find.text('Connect to a client'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('nip46ScanQrCode')), findsNothing);

      await tester.enterText(find.byType(TextField), _nostrconnect);
      await tester.tap(find.text('Import and connect'));
      await tester.pumpAndSettle();

      expect(controller.state.pendingApproval?.clientPubkey, _clientPubkey);
    });
  });
}
