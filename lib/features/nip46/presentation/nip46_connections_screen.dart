import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/nip46_feature.dart';
import '../application/nip46_providers.dart';
import '../application/nip46_push.dart';
import '../domain/nip46_permission_grant.dart';
import '../domain/nip46_session.dart';
import 'package:symudol/features/permissions/domain/permission_decision.dart';
import 'nip46_connection_qr_sheet.dart';
import 'nip46_connect_approval_screen.dart';
import 'nip46_identity.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';

class Nip46ConnectionsScreen extends ConsumerWidget {
  const Nip46ConnectionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(nip46ControllerProvider);
    final controller = ref.read(nip46ControllerProvider.notifier);
    // Android only: iOS has no foreground service (#49).
    final showBackgroundSwitch = ref.watch(nip46BackgroundSupportedProvider);
    // iOS only (#59).
    final showNotifySwitch = ref.watch(nip46PushSupportedProvider);
    final notifySwitch = _NotifySwitch(
      value: state.notifyAboutRequests,
      onChanged: (value) => _setNotify(context, ref, value),
    );
    final settings = [
      if (showBackgroundSwitch)
        _BackgroundSwitch(
          value: state.runInBackground,
          onChanged: (value) => _setRunInBackground(context, ref, value),
        ),
      if (showNotifySwitch) notifySwitch,
    ];

    // Navigate to approval screen when a session is pending approval.
    ref.listen(nip46ControllerProvider, (previous, next) {
      if (next.pendingApproval != null &&
          previous?.pendingApproval == null &&
          context.mounted) {
        _openApproval(context);
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote Signer (NIP-46)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'New connection',
            onPressed: () => _showConnectionSheet(context),
          ),
        ],
      ),
      body: Builder(
        builder: (context) {
          if (state.isLoading) {
            return const Center(child: CircularProgressIndicator());
          }

          if (state.failure != null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Error: ${state.failure}',
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error),
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }

          final activeSessions = state.sessions
              .where(
                (s) =>
                    s.status == Nip46SessionStatus.active ||
                    s.status == Nip46SessionStatus.pending,
              )
              .toList();

          if (activeSessions.isEmpty) {
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.lan_outlined,
                      size: 64,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No remote signer connections',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Tap + to generate a bunker:// token or import a '
                      'nostrconnect:// token from a client app.',
                      style: Theme.of(context).textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      icon: const Icon(Icons.add),
                      label: const Text('New connection'),
                      onPressed: () => _showConnectionSheet(context),
                    ),
                    // Before the first connection too: only connections made
                    // with it on can notify.
                    if (showNotifySwitch) ...[
                      const SizedBox(height: 32),
                      notifySwitch,
                    ],
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            // The sessions, then the settings: a request waiting on a session
            // matters more than a setting.
            itemCount: activeSessions.length + settings.length,
            separatorBuilder: (context, index) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              if (index >= activeSessions.length) {
                return settings[index - activeSessions.length];
              }
              final session = activeSessions[index];
              return _SessionTile(
                session: session,
                isAwaitingApproval: state.pendingApproval?.id == session.id,
                onReview: () => _openApproval(context),
                onRevoke: () async {
                  final confirmed = await _confirmRevoke(context, session);
                  if (confirmed == true) {
                    await controller.revokeSession(session.id);
                  }
                },
              );
            },
          );
        },
      ),
    );
  }

  /// Turns background running on or off, asking for the notification
  /// permission when it is turned on (#29).
  Future<void> _setRunInBackground(
    BuildContext context,
    WidgetRef ref,
    bool value,
  ) async {
    await ref.read(nip46ControllerProvider.notifier).setRunInBackground(value);
    if (!value) return;
    final background = ref.read(nip46BackgroundProvider);
    await background.requestNotificationPermission();
    if (await background.notificationsAllowed() || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Notifications are off, so Symudol cannot tell you about requests '
          'while it is locked.',
        ),
      ),
    );
  }

  /// Turns notifications about requests on or off (#59). They stay off when
  /// the user doesn't allow Symudol's notifications.
  Future<void> _setNotify(
    BuildContext context,
    WidgetRef ref,
    bool value,
  ) async {
    final controller = ref.read(nip46ControllerProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    if (value) {
      final allowed = await ref.read(nip46PushProvider).requestPermission();
      if (!context.mounted) return;
      ref.invalidate(nip46PushPermissionProvider);
      if (!allowed) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Notifications are off for Symudol. Turn them on in iOS '
              'Settings, then try again.',
            ),
          ),
        );
        return;
      }
    }
    if (!await controller.setNotifyAboutRequests(value)) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not save the setting, so it has not changed.'),
        ),
      );
    }
  }

  /// Opens the approval for the pending connection. Also reached from the
  /// pending tile, since a vault lock or Back closes the approval while the
  /// request stays pending (diogel-io/symudol#125).
  void _openApproval(BuildContext context) {
    openNip46ConnectApproval(Navigator.of(context));
  }

  void _showConnectionSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const Nip46ConnectionQrSheet(),
    );
  }

  Future<bool?> _confirmRevoke(
    BuildContext context,
    Nip46Session session,
  ) {
    // A bunker session has no client key until its client connects.
    final name = session.clientName ??
        (session.clientPubkey.isNotEmpty
            ? '${session.clientPubkey.substring(0, 8)}…'
            : null);
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke connection?'),
        content: Text(
          name == null
              ? 'Revoke this pending connection? Its bunker:// token will stop '
                  'working.'
              : 'Revoke the remote signer connection for "$name"? '
                  'This client will no longer be able to request signing.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
  }
}

/// Keeps remote signing running in the background (#29). Signing there
/// still needs the vault unlocked.
class _BackgroundSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _BackgroundSwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: SwitchListTile(
        key: const Key('nip46RunInBackground'),
        value: value,
        onChanged: onChanged,
        title: const Text('Keep running in the background'),
        subtitle: const Text(
          'Keeps these connections open while Symudol is in the background. '
          'Requests are only signed while the vault is unlocked: set the '
          'background lock delay to allow it.',
        ),
      ),
    );
  }
}

/// Notifies the user about requests that arrive while Symudol is suspended
/// (#59). Says which relay it adds, as Symudol otherwise uses only the user's
/// own, and what Diogel learns.
class _NotifySwitch extends ConsumerWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _NotifySwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final blocked =
        value &&
        ref.watch(nip46PushPermissionProvider).value ==
            Nip46PushPermission.denied;
    return Card(
      child: SwitchListTile(
        key: const Key('nip46NotifyAboutRequests'),
        value: value,
        onChanged: onChanged,
        title: const Text('Notify me about signing requests'),
        subtitle: Text(
          blocked
              ? 'Notifications are off for Symudol in iOS Settings, so none '
                    'will show.'
              : "New connections also use Diogel's relay "
                    '(${Uri.parse(kDiogelRelay).host}), beside your own. It '
                    "isn't added to your public relay list, and connections "
                    "you already have don't change. Diogel can see this "
                    "phone's push token and IP address, and when requests "
                    'arrive, but not your npub or what you sign.',
        ),
      ),
    );
  }
}

class _SessionTile extends ConsumerWidget {
  final Nip46Session session;

  /// Whether this is the connection waiting for the user's approval.
  final bool isAwaitingApproval;
  final VoidCallback onReview;
  final VoidCallback onRevoke;

  const _SessionTile({
    required this.session,
    required this.isAwaitingApproval,
    required this.onReview,
    required this.onRevoke,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider);
    final identity = session.identityPubkey;
    final otherSelected =
        identity != null &&
        vault.activeIdentity != null &&
        vault.activeIdentity!.publicKey != identity;
    final isPending = session.status == Nip46SessionStatus.pending;
    final name = session.clientName ??
        (session.clientPubkey.isNotEmpty
            ? '${session.clientPubkey.substring(0, 8)}…'
            : 'Awaiting connection…');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: Theme.of(context).textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _StatusChip(isPending: isPending),
                        ],
                      ),
                      if (session.clientUrl != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          session.clientUrl!,
                          style: Theme.of(context).textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: onRevoke,
                  child: const Text('Revoke'),
                ),
              ],
            ),
            // On its own row: beside Revoke it overflows the header on a
            // narrow phone.
            if (isAwaitingApproval) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonal(
                  key: const Key('nip46ReviewRequest'),
                  onPressed: onReview,
                  child: const Text('Review request'),
                ),
              ),
            ],
            if (identity != null) ...[
              const SizedBox(height: 8),
              Text(
                'Connected as ${nip46IdentityLabel(identity, vault.identities)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (otherSelected)
                Text(
                  'Another identity is selected, so its requests are refused.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
            ],
            if (_notificationNote(ref) case final note?) ...[
              const SizedBox(height: 8),
              Text(note, style: Theme.of(context).textTheme.bodySmall),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.cell_tower,
                  size: 14,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(width: 4),
                Text(
                  '${session.relays.length} relay${session.relays.length == 1 ? '' : 's'}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(width: 16),
                if (session.lastUsedAt != null) ...[
                  Icon(
                    Icons.access_time,
                    size: 14,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Last used ${_formatTime(session.lastUsedAt!)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
            if (_grantsSummary(session) case final summary?) ...[
              const SizedBox(height: 4),
              Text(
                summary,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.outline,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Why this connection can't notify the user though they asked for it, or
  /// null (#59).
  String? _notificationNote(WidgetRef ref) {
    ref.watch(nip46ControllerProvider.select((s) => s.notifyAboutRequests));
    final relay = ref
        .read(nip46ControllerProvider.notifier)
        .relayForNewConnections;
    if (relay == null ||
        session.status != Nip46SessionStatus.active ||
        session.usesRelay(relay)) {
      return null;
    }
    if (!session.madeWithNotifications) {
      return 'No notifications: it was made before you turned them on. '
          'Revoke it and connect again to get them.';
    }
    return "No notifications: this app hasn't moved to Diogel's relay. If "
        'that stays, revoke it and connect with a bunker:// token instead.';
  }

  /// The session's remembered decisions still in force, such as
  /// "Allowed: sign_event:1 · Rejected: nip04_decrypt until 18:30" (#28).
  String? _grantsSummary(Nip46Session session) {
    final now = DateTime.now();
    String describe(Nip46PermissionGrant grant) {
      final expiry = grant.expiresAt?.toLocal();
      if (expiry == null) return grant.scope.wire;
      final time =
          '${expiry.hour.toString().padLeft(2, '0')}:'
          '${expiry.minute.toString().padLeft(2, '0')}';
      return '${grant.scope.wire} until $time';
    }

    final live = session.grants.where((g) => !g.isExpiredAt(now));
    final allowed = [
      for (final g in live)
        if (g.decision == PermissionDecision.allow) describe(g),
    ];
    final rejected = [
      for (final g in live)
        if (g.decision == PermissionDecision.reject) describe(g),
    ];
    final parts = [
      if (allowed.isNotEmpty) 'Allowed: ${allowed.join(', ')}',
      if (rejected.isNotEmpty) 'Rejected: ${rejected.join(', ')}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String _formatTime(DateTime t) {
    final diff = DateTime.now().difference(t);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

class _StatusChip extends StatelessWidget {
  final bool isPending;
  const _StatusChip({required this.isPending});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isPending
            ? Theme.of(context).colorScheme.tertiaryContainer
            : Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        isPending ? 'Pending' : 'Active',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: isPending
              ? Theme.of(context).colorScheme.onTertiaryContainer
              : Theme.of(context).colorScheme.onPrimaryContainer,
        ),
      ),
    );
  }
}
