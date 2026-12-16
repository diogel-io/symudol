import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/accounts/presentation/accounts_screen.dart';
import 'package:symudol/features/accounts/presentation/widgets/identity_tile.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/profile/domain/nostr_profile.dart';
import 'package:symudol/features/profile/domain/profile_network_settings.dart';
import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';

import '../../../fakes/fake_profile_network_store.dart';
import '../../../fakes/fake_relay_profile_service.dart';
import '../../../fakes/fake_vault_store.dart';

/// Profiles are fetched only when the user asks (diogel-io/symudol#83).
void main() {
  late VaultServiceImpl service;
  late VaultController controller;
  late FakeRelayProfileService profiles;
  late FakeProfileNetworkStore network;

  setUp(() async {
    service = VaultServiceImpl(FakeVaultStore());
    await service.createVault('1234');
    await service.createIdentity(displayName: 'Account 1');
    await service.createIdentity(displayName: 'Account 2');
    controller = VaultController(service);
    await controller.initialize();
    await controller.unlock('1234');
    profiles = FakeRelayProfileService();
    network = FakeProfileNetworkStore();
  });

  Future<void> pumpAccounts(
    WidgetTester tester, {
    Size physicalSize = const Size(1080, 2400),
    double devicePixelRatio = 1.0,
  }) async {
    tester.view.physicalSize = physicalSize;
    tester.view.devicePixelRatio = devicePixelRatio;
    addTearDown(() => tester.view.reset());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultServiceProvider.overrideWithValue(service),
          vaultControllerProvider.overrideWith((ref) => controller),
          profileNetworkStoreProvider.overrideWithValue(network),
          relayProfileServiceProvider.overrideWithValue(profiles),
        ],
        child: const MaterialApp(home: AccountsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('opening the Accounts screen fetches no profile', (tester) async {
    await pumpAccounts(tester);

    expect(find.byTooltip('Load profile'), findsNWidgets(2));
    expect(profiles.requested, isEmpty);
  });

  testWidgets('only the active identity offers its relays (#88)', (
    tester,
  ) async {
    await pumpAccounts(tester);

    expect(find.byTooltip('Relays'), findsOneWidget);
    expect(find.byTooltip('Edit profile'), findsOneWidget);
    expect(profiles.requested, isEmpty);
  });

  testWidgets('the confirmation names the relays chosen in Settings (#45)', (
    tester,
  ) async {
    network.settings = ProfileNetworkSettings.defaults().copyWith(
      profileRelays: ['wss://chosen.example.com'],
      indexerRelays: ['wss://index.example.com'],
    );
    await pumpAccounts(tester);

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Symudol will ask chosen.example.com, index.example.com, and the '
        'relays this identity lists as its own',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('relay.damus.io'), findsNothing);
  });

  testWidgets('Load waits until the relay settings are read (#45)', (
    tester,
  ) async {
    final settingsRead = Completer<void>();
    network.hold = settingsRead.future;
    await pumpAccounts(tester);

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();

    FilledButton load() => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Load profile'),
    );
    expect(find.text('Reading your relay settings…'), findsOneWidget);
    expect(load().onPressed, isNull);

    settingsRead.complete();
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Symudol will ask relay.damus.io'),
      findsOneWidget,
    );
    expect(load().onPressed, isNotNull);
    expect(profiles.requested, isEmpty);
  });

  testWidgets('the confirmation names the relays and indexers', (tester) async {
    await pumpAccounts(tester);

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(
        of: dialog,
        matching: find.textContaining(
          'relay.damus.io, nos.lol, relay.primal.net, purplepag.es, '
          'profiles.nostr1.com, relay.nos.social, and the relays this '
          'identity lists as its own',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('IP address')),
      findsOneWidget,
    );
  });

  testWidgets('cancelling the confirmation fetches nothing', (tester) async {
    await pumpAccounts(tester);

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(profiles.requested, isEmpty);
  });

  testWidgets('confirming fetches only that identity', (tester) async {
    profiles.profile = const NostrProfile(name: 'one');
    await pumpAccounts(tester);
    final first = controller.state.identities.first.publicKey;

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Load profile'));
    await tester.pumpAndSettle();

    expect(profiles.requested, [first]);
    expect(find.text('Profile loaded'), findsOneWidget);
  });

  testWidgets('no avatar in the app bar, even with a picture (#146)', (
    tester,
  ) async {
    profiles.profile = const NostrProfile(
      name: 'one',
      picture: 'https://example.com/one.png',
    );
    await pumpAccounts(tester);

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Load profile'));
    await tester.pumpAndSettle();
    expect(find.text('Profile loaded'), findsOneWidget);

    final appBar = find.byType(AppBar);
    expect(
      find.descendant(of: appBar, matching: find.byType(CircleAvatar)),
      findsNothing,
    );
    expect(
      find.descendant(of: appBar, matching: find.byIcon(Icons.person)),
      findsNothing,
    );
    expect(
      find.descendant(of: appBar, matching: find.byType(Image)),
      findsOneWidget, // the Symudol logo
    );
    // The loaded identity's tile still shows its picture.
    final account1Image = find.descendant(
      of: find.ancestor(
        of: find.text('Account 1'),
        matching: find.byType(IdentityTile),
      ),
      matching: find.byType(Image),
    );
    expect(account1Image, findsOneWidget);
    expect(
      (tester.widget<Image>(account1Image).image as NetworkImage).url,
      'https://example.com/one.png',
    );
  });

  testWidgets('no profile and a failure are reported differently', (
    tester,
  ) async {
    await pumpAccounts(tester);

    await tester.tap(find.byTooltip('Load profile').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Load profile'));
    await tester.pumpAndSettle();
    expect(find.text('No profile found'), findsOneWidget);
    expect(find.text('relay.damus.io'), findsOneWidget);
    expect(find.text('purplepag.es'), findsOneWidget);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    profiles.fail = true;

    await tester.tap(find.byTooltip('Load profile').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Load profile'));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't reach the relays"), findsOneWidget);
  });

  // The iOS simulator smoke test found the active tile's name overflowing on
  // a phone-width screen, behind its four buttons (diogel-io/symudol#47).
  testWidgets('a long name fits on a phone-width screen', (tester) async {
    await controller.createIdentity(
      displayName: 'A rather long display name for a phone',
    );
    // An iPhone's 390 by 844 points, at 3x.
    await pumpAccounts(
      tester,
      physicalSize: const Size(1170, 2532),
      devicePixelRatio: 3.0,
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(IdentityTile), findsNWidgets(3));
  });
}
