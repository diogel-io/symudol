import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../vault/application/vault_providers.dart';
import '../../vault/domain/vault_state.dart';
import '../domain/relay_list.dart';
import 'profile_providers.dart';

/// Where the lookup of an identity's own relay list stands.
enum OwnRelayListPhase { notLoaded, loading, failed, loaded }

/// What Symudol knows of an identity's relay list (NIP-65 kind 10002).
@immutable
class OwnRelayList {
  const OwnRelayList(this.phase, [this.entries = const []]);

  final OwnRelayListPhase phase;

  /// The relays listed, once [phase] is loaded; empty when no list exists.
  final List<RelayListEntry> entries;

  /// [entries], or null while the list is not known.
  List<RelayListEntry>? get knownEntries =>
      phase == OwnRelayListPhase.loaded ? entries : null;
}

/// The relay list of a hex public key, which decides the relays its remote
/// signing connections use. Like [nostrProfileProvider], watching it makes no
/// network request: [OwnRelayListNotifier.load] does, and only after the user
/// has asked (diogel-io/symudol#83). Kept in memory until the app closes or
/// the vault is wiped, and never stored.
final ownRelayListProvider =
    NotifierProvider.family<OwnRelayListNotifier, OwnRelayList, String>(
      OwnRelayListNotifier.new,
    );

class OwnRelayListNotifier extends Notifier<OwnRelayList> {
  OwnRelayListNotifier(this.pubkeyHex);

  final String pubkeyHex;

  // Bumped whenever the list is set or dropped, so a slower lookup can't
  // overwrite a list the user has saved meanwhile, or outlive a wipe.
  int _changes = 0;

  @override
  OwnRelayList build() {
    _changes++;
    ref.listen(vaultStateProvider, (previous, next) {
      if (next is NoVault && previous is! NoVault) ref.invalidateSelf();
    });
    return const OwnRelayList(OwnRelayListPhase.notLoaded);
  }

  /// Looks the list up on the profile and indexer relays chosen in Settings.
  Future<void> load() async {
    if (state.phase == OwnRelayListPhase.loading) return;
    final changes = ++_changes;
    state = const OwnRelayList(OwnRelayListPhase.loading);
    OwnRelayList next;
    try {
      final lookup = await ref
          .read(relayProfileServiceProvider)
          .fetchRelayList(pubkeyHex);
      next = OwnRelayList(OwnRelayListPhase.loaded, lookup.entries);
    } catch (_) {
      // Whatever failed, the user can try again.
      next = const OwnRelayList(OwnRelayListPhase.failed);
    }
    if (ref.mounted && changes == _changes) state = next;
  }

  /// Records the list the relay list editor has just read or published.
  void known(List<RelayListEntry> entries) {
    _changes++;
    state = OwnRelayList(OwnRelayListPhase.loaded, entries);
  }
}
