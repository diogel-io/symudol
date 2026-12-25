import 'package:dart_nostr/dart_nostr.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/profile/application/own_relay_list.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/profile/data/relay_profile_service.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';

import '../../../fakes/fake_profile_relay_client.dart';
import '../../../fakes/fake_vault_store.dart';

void main() {
  final pubkey = 'a' * 64;
  const listed = RelayListEntry('wss://a.example.com');
  const saved = RelayListEntry('wss://b.example.com');

  late FakeProfileRelayClient relays;
  late ProviderContainer container;

  setUp(() {
    relays = FakeProfileRelayClient()
      ..held['wss://purplepag.es'] = [
        NostrEvent(
          id: 'list',
          kind: 10002,
          content: '',
          sig: 'sig',
          pubkey: pubkey,
          createdAt: DateTime.fromMillisecondsSinceEpoch(10000),
          tags: [
            ['r', listed.url],
          ],
        ),
      ];
    container = ProviderContainer(
      overrides: [
        vaultStoreProvider.overrideWithValue(FakeVaultStore()),
        relayProfileServiceProvider.overrideWithValue(
          RelayProfileService(client: relays),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  OwnRelayList list() => container.read(ownRelayListProvider(pubkey));
  OwnRelayListNotifier notifier() =>
      container.read(ownRelayListProvider(pubkey).notifier);

  test('reaches no relay until it is loaded', () async {
    expect(list().phase, OwnRelayListPhase.notLoaded);
    expect(relays.queries, isEmpty);

    await notifier().load();

    expect(list().entries, [listed]);
  });

  test('a lookup that ends after a save keeps the saved list', () async {
    relays.queryDelay = const Duration(milliseconds: 20);
    final loading = notifier().load();
    notifier().known(const [saved]);
    await loading;

    expect(list().entries, [saved]);
  });

  test('a lookup that fails can be tried again', () async {
    relays.failRelays.add('wss://purplepag.es');
    await notifier().load();
    expect(list().phase, OwnRelayListPhase.failed);
    expect(list().knownEntries, isNull);

    relays.failRelays.clear();
    await notifier().load();
    expect(list().knownEntries, [listed]);
  });

  test('is forgotten when the vault is wiped', () async {
    final source = NotifierProvider<_Vault, VaultState>(_Vault.new);
    final wiped = ProviderContainer(
      overrides: [
        vaultStateProvider.overrideWith((ref) => ref.watch(source)),
      ],
    );
    addTearDown(wiped.dispose);
    wiped.listen(ownRelayListProvider(pubkey), (_, _) {});
    wiped.read(ownRelayListProvider(pubkey).notifier).known(const [saved]);

    wiped.read(source.notifier).wipe();
    await wiped.pump();

    expect(
      wiped.read(ownRelayListProvider(pubkey)).phase,
      OwnRelayListPhase.notLoaded,
    );
  });
}

class _Vault extends Notifier<VaultState> {
  @override
  VaultState build() => const VaultLocked();

  void wipe() => state = const NoVault();
}
