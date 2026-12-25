import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:symudol/features/profile/application/own_relay_list.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/profile/domain/profile_relays.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/profile/presentation/relay_list_screen.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/theme/tokens.dart';

/// The selected identity's relay list, or null while it is not known.
List<RelayListEntry>? watchOwnRelays(WidgetRef ref) {
  final identity = ref.watch(vaultControllerProvider).activeIdentity;
  if (identity == null) return null;
  final list = ref.watch(ownRelayListProvider(identity.publicKey));
  return list.phase == OwnRelayListPhase.loaded ? list.entries : null;
}

/// Gets the selected identity's relay list, the only relays a connection may
/// use, and shows [builder]'s result once it holds any. The lookup names the
/// relays it asks and runs only when the user taps (diogel-io/symudol#83).
class Nip46OwnRelays extends ConsumerWidget {
  const Nip46OwnRelays({super.key, required this.builder});

  final Widget Function(BuildContext context, List<RelayListEntry> own) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final identity = ref.watch(vaultControllerProvider).activeIdentity;
    if (identity == null) {
      return const Nip46RelayNote('Select an identity in Accounts first.');
    }
    final provider = ownRelayListProvider(identity.publicKey);
    final list = ref.watch(provider);

    Widget lookup(String label) => Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton(
        key: const Key('nip46LookUpRelays'),
        onPressed: () => ref.read(provider.notifier).load(),
        child: Text(label),
      ),
    );

    final children = switch (list.phase) {
      OwnRelayListPhase.notLoaded => [
        Nip46RelayNote(_lookupNote(ref)),
        lookup('Look up my relays'),
      ],
      OwnRelayListPhase.loading => const [
        Center(child: CircularProgressIndicator()),
      ],
      OwnRelayListPhase.failed => [
        const Nip46RelayNote(
          "Couldn't reach any relay to look up your relay list.",
          isError: true,
        ),
        lookup('Try again'),
      ],
      OwnRelayListPhase.loaded when list.entries.isEmpty => [
        const Nip46RelayNote(
          'This identity has no relay list. Add the relays you want to use, '
          'then connect.',
          isError: true,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            key: const Key('nip46SetUpRelays'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RelayListScreen(identity: identity),
              ),
            ),
            child: const Text('Set up my relays'),
          ),
        ),
      ],
      OwnRelayListPhase.loaded => [
        builder(context, list.entries),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const Key('nip46LookUpRelays'),
            onPressed: () => ref.read(provider.notifier).load(),
            child: const Text('Look up my relays again'),
          ),
        ),
      ],
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  String _lookupNote(WidgetRef ref) {
    const rule = 'Symudol connects only through relays in your relay list.';
    final settings = ref.watch(profileNetworkSettingsProvider).value;
    if (settings == null) return rule;
    final asked = profileRelays(
      const [],
      settings.profileRelays,
      settings.indexerRelays,
    ).map(relayHost).join(', ');
    return '$rule To find it, Symudol will ask $asked. They will see this '
        'public key and your IP address.';
  }
}

/// A line of explanation about a connection's relays.
class Nip46RelayNote extends StatelessWidget {
  const Nip46RelayNote(this.text, {super.key, this.isError = false});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: isError
              ? Theme.of(context).colorScheme.error
              : DiogelColors.textSecondary,
        ),
      ),
    );
  }
}

/// One relay's address.
class Nip46RelayRow extends StatelessWidget {
  const Nip46RelayRow(this.relay, {super.key});

  final String relay;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Icon(Icons.cell_tower, size: 14, color: DiogelColors.textTertiary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              relay,
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
