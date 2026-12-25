import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:symudol/app/route_pop.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/requests/presentation/widgets/remember_row.dart';
import 'package:symudol/theme/tokens.dart';
import '../application/nip46_controller.dart';
import '../application/nip46_providers.dart';
import '../domain/nip46_permission_scope.dart';
import '../domain/nip46_session.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'nip46_identity.dart';
import 'nip46_own_relays.dart';

// The open approval, so a link and the Connections screen don't both push
// it (#31).
Route<void>? _approvalRoute;

/// Opens the approval for the pending connection, unless it is already open
/// on [navigator].
void openNip46ConnectApproval(NavigatorState navigator) {
  final open = _approvalRoute;
  if (open != null && open.isActive && open.navigator == navigator) return;
  final route = MaterialPageRoute<void>(
    builder: (_) => const Nip46ConnectApprovalScreen(),
  );
  _approvalRoute = route;
  navigator.push(route);
}

class Nip46ConnectApprovalScreen extends ConsumerWidget {
  const Nip46ConnectApprovalScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(nip46ControllerProvider);
    final controller = ref.read(nip46ControllerProvider.notifier);
    final session = state.pendingApproval;

    // Close when approval is cleared (approved or rejected). A vault lock in
    // the background starts popping this route without finishing, and a NIP-55
    // approval can cover it, so a plain pop could remove the route below or
    // the one above (diogel-io/symudol#125).
    ref.listen(nip46ControllerProvider, (previous, next) {
      if (previous?.pendingApproval != null && next.pendingApproval == null) {
        popIfCurrent(context);
      }
    });

    // Opened from Remote Signer after the request ended, for example timed
    // out between the tap and this build: the listener above needs a pending
    // request to go away, so it would never pop (diogel-io/symudol#125).
    if (session == null) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Remote Signer Request'),
          automaticallyImplyLeading: false,
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'This connection request has ended.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('nip46RequestEndedClose'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final canConnect =
        session.initiatedBy != Nip46ConnectionInitiator.nostrconnect ||
        offeredRelaysInList(
          session.relays,
          watchOwnRelays(ref) ?? const [],
        ).isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote Signer Request'),
        automaticallyImplyLeading: false,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _ScrollWithBar(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _metadataWarningBanner(context),
                    const SizedBox(height: 20),
                    _ClientInfoSection(session: session),
                    const SizedBox(height: 20),
                    const _IdentitySection(),
                    const SizedBox(height: 20),
                    _RelaysSection(session: session),
                    if (session.requestedScopes.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      _PermissionsSection(scopes: session.requestedScopes),
                    ],
                  ],
                ),
              ),
            ),
            _ActionBar(
              // Something to remember: a broad sign_event is never kept (#28).
              canApprove: canConnect,
              canRemember: session.requestedScopes.any((s) => !s.isBroad),
              onApprove: (timeframe) async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  await controller.approveConnection(timeframe: timeframe);
                } on Nip46NoOwnRelayException catch (error) {
                  // The relay list changed as the user tapped.
                  messenger.showSnackBar(
                    SnackBar(content: Text(error.toString())),
                  );
                }
              },
              onReject: () => controller.rejectConnection(),
              isLoading: state.isLoading,
            ),
          ],
        ),
      ),
    );
  }

  Widget _metadataWarningBanner(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_outlined,
            color: Theme.of(context).colorScheme.onErrorContainer,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Identity unverified — client name, URL, and image are '
              'unauthenticated metadata and cannot be trusted.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ClientInfoSection extends StatelessWidget {
  final Nip46Session session;
  const _ClientInfoSection({required this.session});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Requesting client',
          style: Theme.of(
            context,
          ).textTheme.labelLarge?.copyWith(color: DiogelColors.textSecondary),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.lan_outlined, color: DiogelColors.textTertiary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    session.clientName ?? 'Unknown client',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (session.clientUrl != null)
                    Text(
                      session.clientUrl!,
                      style: Theme.of(context).textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Client pubkey: ${_shortPubkey(session.clientPubkey)}',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: DiogelColors.textSecondary),
        ),
      ],
    );
  }

  String _shortPubkey(String pubkey) {
    if (pubkey.isEmpty) return 'unknown';
    if (pubkey.length <= 12) return pubkey;
    return '${pubkey.substring(0, 6)}…${pubkey.substring(pubkey.length - 6)}';
  }
}

/// The identity the connection will be kept to: the selected one.
class _IdentitySection extends ConsumerWidget {
  const _IdentitySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider);
    final active = vault.activeIdentity;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Connects as',
          style: Theme.of(
            context,
          ).textTheme.labelLarge?.copyWith(color: DiogelColors.textSecondary),
        ),
        const SizedBox(height: 8),
        Text(
          active == null
              ? 'No identity selected'
              : nip46IdentityLabel(active.publicKey, vault.identities),
          key: const Key('nip46ConnectIdentity'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          'This connection stays with this identity. To use another one, '
          'reject this, select the other in Accounts and connect again.',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: DiogelColors.textSecondary),
        ),
      ],
    );
  }
}

/// The relays the connection will use: those the client offers that are also
/// in the user's relay list. A bunker connection already uses only those.
class _RelaysSection extends StatelessWidget {
  final Nip46Session session;
  const _RelaysSection({required this.session});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Relays',
          style: Theme.of(
            context,
          ).textTheme.labelLarge?.copyWith(color: DiogelColors.textSecondary),
        ),
        const SizedBox(height: 8),
        if (session.initiatedBy == Nip46ConnectionInitiator.nostrconnect) ...[
          const Nip46RelayNote('This client offers:'),
          for (final relay in session.relays) Nip46RelayRow(relay),
          const SizedBox(height: 8),
          Nip46OwnRelays(
            builder: (context, own) {
              final used = offeredRelaysInList(session.relays, own);
              if (used.isEmpty) {
                return const Nip46RelayNote(
                  "None of these is in your relay list, so Symudol can't "
                  'connect. Add one of them to your relay list, or have the '
                  'client use one of your relays.',
                  key: Key('nip46NoSharedRelay'),
                  isError: true,
                );
              }
              return Column(
                key: const Key('nip46UsedRelays'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Nip46RelayNote(
                    'Symudol will use only those in your relay list:',
                  ),
                  for (final relay in used) Nip46RelayRow(relay),
                ],
              );
            },
          ),
        ] else
          for (final relay in session.relays) Nip46RelayRow(relay),
      ],
    );
  }
}

class _PermissionsSection extends StatelessWidget {
  final List<Nip46PermissionScope> scopes;
  const _PermissionsSection({required this.scopes});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Requested permissions',
          style: Theme.of(
            context,
          ).textTheme.labelLarge?.copyWith(color: DiogelColors.textSecondary),
        ),
        const SizedBox(height: 8),
        for (final scope in scopes)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Icon(
                  scope.isSensitive ? Icons.lock_outlined : Icons.check_circle_outline,
                  size: 14,
                  color: scope.isSensitive
                      ? Theme.of(context).colorScheme.error
                      : DiogelColors.textTertiary,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    // Never remembered: each such request is reviewed (#28).
                    scope.isBroad
                        ? '${scope.label} (reviewed every time, never remembered)'
                        : scope.label,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scope.isSensitive
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ActionBar extends StatefulWidget {
  // False until a relay of the user's own can carry the connection.
  final bool canApprove;
  final bool canRemember;
  final ValueChanged<ApprovalTimeframe> onApprove;
  final VoidCallback onReject;
  final bool isLoading;

  const _ActionBar({
    required this.canApprove,
    required this.canRemember,
    required this.onApprove,
    required this.onReject,
    required this.isLoading,
  });

  @override
  State<_ActionBar> createState() => _ActionBarState();
}

class _ActionBarState extends State<_ActionBar> {
  ApprovalTimeframe _timeframe = ApprovalTimeframe.justOnce;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // How long to remember the requested permissions. Just once keeps
          // none, so each request is reviewed (#28).
          if (widget.canRemember)
            TimeframeRow(
              value: _timeframe,
              onChanged: (v) => setState(() => _timeframe = v),
            ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: widget.isLoading ? null : widget.onReject,
                  child: const Text('Reject'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: widget.isLoading || !widget.canApprove
                      ? null
                      : () => widget.onApprove(
                          widget.canRemember
                              ? _timeframe
                              : ApprovalTimeframe.justOnce,
                        ),
                  child: const Text('Approve'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The approval's scrolling area, with its scrollbar always showing, so a
/// list cut off at the edge visibly continues (#192).
class _ScrollWithBar extends StatefulWidget {
  final Widget child;
  const _ScrollWithBar({required this.child});

  @override
  State<_ScrollWithBar> createState() => _ScrollWithBarState();
}

class _ScrollWithBarState extends State<_ScrollWithBar> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
      controller: _controller,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _controller,
        padding: const EdgeInsets.all(24),
        child: widget.child,
      ),
    );
  }
}
