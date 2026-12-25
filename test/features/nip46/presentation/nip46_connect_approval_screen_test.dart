import 'dart:async';

import 'package:dart_nostr/dart_nostr.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/nip46/application/nip46_controller.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/nip46/data/dart_nip46_crypto.dart';
import 'package:symudol/features/nip46/presentation/nip46_connect_approval_screen.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/profile/application/own_relay_list.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/profile/data/relay_profile_service.dart';
import 'package:symudol/features/profile/domain/profile_network_settings.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/requests/presentation/widgets/remember_row.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';
import 'package:symudol/theme/tokens.dart';
import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../fakes/fake_nip46_session_store.dart';
import '../../../fakes/fake_profile_network_store.dart';
import '../../../fakes/fake_profile_relay_client.dart';
import '../../../fakes/fake_vault_store.dart';
import '../data/fake_nip46_relay_service.dart';

/// Records the timeframe the connect approval is given (#28).
class _RecordingController extends Nip46Controller {
  _RecordingController(VaultServiceImpl vaultService, VaultController vault)
    : super(
        sessionStore: FakeNip46SessionStore([]),
        vaultService: vaultService,
        vaultController: vault,
        relayService: FakeNip46RelayService(),
        crypto: DartNip46Crypto(const DartNostrCryptoService()),
        ownRelays: (_) => const [RelayListEntry('wss://relay.example.com')],
      );

  final List<ApprovalTimeframe> approvedWith = [];

  @override
  Future<void> approveConnection({
    ApprovalTimeframe timeframe = ApprovalTimeframe.justOnce,
  }) async => approvedWith.add(timeframe);
}

const _nostrconnect =
    'nostrconnect://a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1'
    '?secret=testsecret123&relay=wss%3A%2F%2Frelay.example.com&name=Test%20client';

Nip46Controller _buildController() {
  final vaultService = VaultServiceImpl(FakeVaultStore());
  return Nip46Controller(
    sessionStore: FakeNip46SessionStore([]),
    vaultService: vaultService,
    vaultController: VaultController(vaultService),
    relayService: FakeNip46RelayService(),
    crypto: DartNip46Crypto(const DartNostrCryptoService()),
    ownRelays: (_) => const [RelayListEntry('wss://relay.example.com')],
  );
}

/// A vault with a selected identity, whose relay list decides the relays.
Future<(VaultServiceImpl, VaultController)> _vaultWithIdentity() async {
  ConcurrencyUtils.useSynchronousTasks = true;
  addTearDown(() => ConcurrencyUtils.useSynchronousTasks = false);
  final service = VaultServiceImpl(FakeVaultStore());
  await service.createVault('123456');
  await service.createIdentity(displayName: 'Test');
  final controller = VaultController(service);
  await controller.initialize();
  await controller.unlock('123456');
  return (service, controller);
}

NostrEvent _relayListEvent(String author, List<String> relays) => NostrEvent(
  id: 'list',
  kind: 10002,
  content: '',
  sig: 'sig',
  pubkey: author,
  createdAt: DateTime.fromMillisecondsSinceEpoch(10000),
  tags: [
    for (final relay in relays) ['r', relay],
  ],
);

void main() {
  // Remote Signer can open this after the request has ended, for example
  // when it times out between the tap on Review request and the first build
  // (diogel-io/symudol#125).
  testWidgets('says a request that has ended has ended, and Close pops it', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          nip46ControllerProvider.overrideWith((ref) => _buildController()),
          vaultStoreProvider.overrideWithValue(FakeVaultStore()),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const Nip46ConnectApprovalScreen(),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('This connection request has ended.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Approve'), findsNothing);

    await tester.tap(find.byKey(const Key('nip46RequestEndedClose')));
    await tester.pumpAndSettle();

    expect(find.byType(Nip46ConnectApprovalScreen), findsNothing);
    expect(find.text('Open'), findsOneWidget);
  });

  // The permissions a client asks for are listed, and remembered only for
  // the timeframe the user picks (#28).
  group('relays', () {
    late FakeProfileRelayClient lookups;
    late String pubkey;

    /// Opens the approval of a client offering relay.example.com and
    /// relay.nsec.app, for an identity whose relay list holds [own].
    Future<_RecordingController> pumpRelays(
      WidgetTester tester,
      List<String>? own, {
      Future<void>? holdSettings,
    }) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final (service, vault) = await _vaultWithIdentity();
      pubkey = vault.state.activeIdentity!.publicKey;
      lookups = FakeProfileRelayClient();
      if (own != null) {
        lookups.held['wss://purplepag.es'] = [_relayListEvent(pubkey, own)];
      }
      final controller = _RecordingController(service, vault);
      await controller.importNostrconnectToken(
        '$_nostrconnect&relay=wss%3A%2F%2Frelay.nsec.app',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            nip46ControllerProvider.overrideWith((ref) => controller),
            vaultControllerProvider.overrideWith((ref) => vault),
            relayProfileServiceProvider.overrideWithValue(
              RelayProfileService(client: lookups),
            ),
            profileNetworkStoreProvider.overrideWithValue(
              FakeProfileNetworkStore(ProfileNetworkSettings.defaults())
                ..hold = holdSettings,
            ),
          ],
          child: const MaterialApp(home: Nip46ConnectApprovalScreen()),
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    bool canApprove(WidgetTester tester) =>
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Approve'))
            .onPressed !=
        null;

    Future<void> lookUp(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('nip46LookUpRelays')));
      await tester.pumpAndSettle();
    }

    testWidgets('are looked up only when asked, then only shared ones used', (
      tester,
    ) async {
      final controller = await pumpRelays(tester, ['wss://relay.example.com']);

      expect(lookups.queries, isEmpty);
      expect(find.textContaining('purplepag.es'), findsOneWidget);
      expect(canApprove(tester), isFalse);

      await lookUp(tester);

      expect(lookups.queries.single.author, pubkey);
      final used = find.byKey(const Key('nip46UsedRelays'));
      expect(
        find.descendant(of: used, matching: find.text('wss://relay.example.com')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: used, matching: find.text('wss://relay.nsec.app')),
        findsNothing,
      );
      expect(canApprove(tester), isTrue);
      await controller.rejectConnection();
    });

    testWidgets('are not looked up before the relays asked are named', (
      tester,
    ) async {
      final settings = Completer<void>();
      final controller = await pumpRelays(tester, const [
        'wss://relay.example.com',
      ], holdSettings: settings.future);
      await lookUp(tester);
      expect(lookups.queries, isEmpty);

      settings.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('purplepag.es'), findsOneWidget);
      await lookUp(tester);
      expect(canApprove(tester), isTrue);
      await controller.rejectConnection();
    });

    testWidgets('that are all outside the list refuse the connection', (
      tester,
    ) async {
      final controller = await pumpRelays(tester, ['wss://mine.example.com']);
      await lookUp(tester);

      expect(find.byKey(const Key('nip46NoSharedRelay')), findsOneWidget);
      expect(canApprove(tester), isFalse);
      await controller.rejectConnection();
    });

    testWidgets('with no relay list offer to set one up', (tester) async {
      final controller = await pumpRelays(tester, null);
      await lookUp(tester);

      expect(find.byKey(const Key('nip46SetUpRelays')), findsOneWidget);
      expect(canApprove(tester), isFalse);
      await controller.rejectConnection();
    });

    testWidgets('that cannot be looked up can be tried again', (tester) async {
      final controller = await pumpRelays(tester, ['wss://relay.example.com']);
      lookups.failRelays.add('wss://purplepag.es');
      await lookUp(tester);
      expect(canApprove(tester), isFalse);

      lookups.failRelays.clear();
      await lookUp(tester);
      expect(canApprove(tester), isTrue);
      await controller.rejectConnection();
    });
  });

  group('requested permissions (#28)', () {
    Future<_RecordingController> pumpRequest(
      WidgetTester tester,
      String perms, {
      Size size = const Size(1080, 2400),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final (service, vault) = await _vaultWithIdentity();
      final controller = _RecordingController(service, vault);
      await controller.importNostrconnectToken(
        '$_nostrconnect&perms=${Uri.encodeComponent(perms)}',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            nip46ControllerProvider.overrideWith((ref) => controller),
            vaultControllerProvider.overrideWith((ref) => vault),
            profileNetworkStoreProvider.overrideWithValue(
              FakeProfileNetworkStore(ProfileNetworkSettings.defaults()),
            ),
          ],
          child: const MaterialApp(home: Nip46ConnectApprovalScreen()),
        ),
      );
      ProviderScope.containerOf(
            tester.element(find.byType(Nip46ConnectApprovalScreen)),
          )
          .read(
            ownRelayListProvider(vault.state.activeIdentity!.publicKey).notifier,
          )
          .known(const [RelayListEntry('wss://relay.example.com')]);
      await tester.pump();
      return controller;
    }

    testWidgets('lists them, flags broad signing, and passes the timeframe', (
      tester,
    ) async {
      final controller = await pumpRequest(
        tester,
        'sign_event:1,sign_event,nip44_encrypt',
      );

      expect(find.text('Requested permissions'), findsOneWidget);
      expect(find.text('Sign: Text note (kind 1)'), findsOneWidget);
      expect(
        find.text(
          'Sign any event kind (reviewed every time, never remembered)',
        ),
        findsOneWidget,
      );
      expect(find.text('NIP-44 encrypt'), findsOneWidget);
      expect(find.byType(TimeframeRow), findsOneWidget);

      await tester.tap(find.text('Always'));
      await tester.pump();
      await tester.tap(find.text('Approve'));
      await tester.pump();

      expect(controller.approvedWith, [ApprovalTimeframe.always]);
      await controller.rejectConnection();
    });

    testWidgets('offers no timeframe when nothing can be remembered', (
      tester,
    ) async {
      final controller = await pumpRequest(tester, 'sign_event');

      expect(find.byType(TimeframeRow), findsNothing);
      await tester.tap(find.text('Approve'));
      await tester.pump();

      expect(controller.approvedWith, [ApprovalTimeframe.justOnce]);
      await controller.rejectConnection();
    });

    // A list cut off at the bottom edge shows it continues (#192).
    testWidgets(
      'always shows the scrollbar, and the last one scrolls into view',
      (tester) async {
        final controller = await pumpRequest(
          tester,
          'sign_event:0,sign_event:1,sign_event:3,sign_event:7,sign_event:1111,'
          'nip44_encrypt,nip44_decrypt,nip04_encrypt',
          size: const Size(390, 700),
        );

        final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar));
        expect(scrollbar.thumbVisibility, isTrue);

        // The last permission starts below the edge.
        expect(find.text('NIP-04 encrypt').hitTestable(), findsNothing);
        await tester.scrollUntilVisible(
          find.text('NIP-04 encrypt'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('NIP-04 encrypt').hitTestable(), findsOneWidget);
        await controller.rejectConnection();
      },
    );

    // Readable on the dark background: WCAG AA, 4.5:1 (#192).
    testWidgets('draws the section headings in the secondary text colour', (
      tester,
    ) async {
      final controller = await pumpRequest(tester, 'sign_event:1');

      for (final heading in ['Requesting client', 'Requested permissions']) {
        final text = tester.widget<Text>(find.text(heading));
        expect(text.style?.color, DiogelColors.textSecondary, reason: heading);
      }
      final relays = tester.widget<Text>(find.text('Relays'));
      expect(relays.style?.color, DiogelColors.textSecondary);
      await controller.rejectConnection();
    });
  });
}
