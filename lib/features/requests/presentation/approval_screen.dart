import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../theme/tokens.dart';
import '../../identity/domain/vault_identity.dart';
import '../../nip46/domain/nip46_method.dart';
import '../../permissions/domain/approval_timeframe.dart';
import '../../vault/application/vault_providers.dart';
import '../application/approval_providers.dart';
import '../application/request_providers.dart';
import '../domain/approval_context.dart';
import '../domain/request_trust_status.dart';
import '../domain/signed_nostr_event.dart';
import 'widgets/approval_context_section.dart';
import 'widgets/approval_details_section.dart';
import 'widgets/provenance_warning.dart';
import 'widgets/remember_row.dart' show TimeframeRow;
import 'widgets/request_summary_card.dart';

class ApprovalScreen extends ConsumerStatefulWidget {
  const ApprovalScreen({super.key});

  @override
  ConsumerState<ApprovalScreen> createState() => _ApprovalScreenState();
}

class _ApprovalScreenState extends ConsumerState<ApprovalScreen> {
  @override
  Widget build(BuildContext context) {
    // The first request of the registered approval sources (#49): this screen
    // reads no protocol's controller.
    final approval = ref.watch(pendingApprovalProvider);

    if (approval == null) {
      final status = ref.watch(approvalStatusProvider);
      return _EmptyApprovalState(
        isLoading: status.isLoading,
        successMessage: status.successMessage,
        failureMessage: status.failureMessage,
        activeIdentity: ref.watch(vaultControllerProvider).activeIdentity,
        onDismissMessages: () =>
            ref.read(approvalActionsProvider).clearIdleMessages(),
      );
    }

    return _ApprovalContent(
      key: ValueKey(approval.requestKey),
      approval: approval,
    );
  }
}

// ---------------------------------------------------------------------------
// Empty / idle state
// ---------------------------------------------------------------------------

class _EmptyApprovalState extends ConsumerWidget {
  const _EmptyApprovalState({
    required this.isLoading,
    required this.successMessage,
    required this.failureMessage,
    required this.activeIdentity,
    required this.onDismissMessages,
  });

  final bool isLoading;
  final String? successMessage;
  final String? failureMessage;
  final VaultIdentity? activeIdentity;
  final VoidCallback onDismissMessages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      key: const ValueKey('approval-empty'),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (successMessage != null) ...[
              _StatusBanner(
                icon: Icons.check_circle_outline,
                color: DiogelColors.stateSuccess,
                message: successMessage!,
                onDismiss: onDismissMessages,
              ),
              const SizedBox(height: DiogelSpacing.space6),
            ],
            if (failureMessage != null) ...[
              _StatusBanner(
                icon: Icons.error_outline,
                color: DiogelColors.stateError,
                message: failureMessage!,
                onDismiss: onDismissMessages,
              ),
              const SizedBox(height: DiogelSpacing.space6),
            ],
            const Icon(
              Icons.receipt_long_outlined,
              size: 64,
              color: DiogelColors.textTertiary,
            ),
            const SizedBox(height: DiogelSpacing.space4),
            Text(
              'No active requests',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: DiogelColors.textSecondary,
              ),
            ),
            if (activeIdentity == null) ...[
              const SizedBox(height: DiogelSpacing.space6),
              const Text(
                'Create an identity first',
                style: TextStyle(
                  color: DiogelColors.textTertiary,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.icon,
    required this.color,
    required this.message,
    required this.onDismiss,
  });

  final IconData icon;
  final Color color;
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: DiogelSpacing.space4),
      padding: const EdgeInsets.all(DiogelSpacing.space4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(DiogelRadius.medium),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color),
          const SizedBox(width: DiogelSpacing.space3),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color),
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, size: 20, color: color),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Active approval content — keyed per request so state resets automatically
// ---------------------------------------------------------------------------

class _ApprovalContent extends ConsumerStatefulWidget {
  const _ApprovalContent({required super.key, required this.approval});

  final ApprovalContext approval;

  @override
  ConsumerState<_ApprovalContent> createState() => _ApprovalContentState();
}

class _ApprovalContentState extends ConsumerState<_ApprovalContent> {
  bool _showDetails = false;
  ApprovalTimeframe _timeframe = ApprovalTimeframe.justOnce;

  @override
  Widget build(BuildContext context) {
    final approval = widget.approval;
    final vaultState = ref.watch(vaultControllerProvider);
    final activeIdentity = vaultState.activeIdentity;
    final status = ref.watch(approvalStatusProvider);

    // Derive the trust status and source info based on context type.
    final (trustStatus, sourceName, packageName, sourceVerified) = _sourceInfo(approval);

    // For signing: check for failure or completed state.
    // From the source that produced the request. A NIP-46 client gets any
    // failure as its answer, so its source shows none.
    final displayFailureMsg = status.failureMessage;
    final isLoading = status.isLoading;

    // Signing-specific: signed event and failed state.
    final signingCtx = approval is SigningApprovalContext ? approval : null;
    final signedEvent = signingCtx?.signedEvent;

    return Scaffold(
      appBar: AppBar(
        // Shown as its own route above a pushed screen, Back is blocked until
        // the request is approved or rejected (#121): no close button.
        automaticallyImplyLeading: false,
        title: const Text('Approval Request'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          DiogelSpacing.space4,
          DiogelSpacing.space4,
          DiogelSpacing.space4,
          140,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (displayFailureMsg != null) ...[
              _FailureBanner(
                message: displayFailureMsg,
                onDismiss: () => _dismissFailure(approval),
              ),
              const SizedBox(height: DiogelSpacing.space4),
            ],
            if (signedEvent != null) ...[
              _SignedEventBanner(event: signedEvent),
              const SizedBox(height: DiogelSpacing.space4),
            ],
            ProvenanceWarning(trustStatus: trustStatus),
            const SizedBox(height: DiogelSpacing.space6),
            RequestSummaryCard(
              icon: _iconFor(approval),
              iconColor: DiogelColors.actionPrimary,
              packageName: packageName,
              sourceName: sourceName,
              sourceVerified: sourceVerified,
            ),
            const SizedBox(height: DiogelSpacing.space6),
            ApprovalContextSection(approval: approval),
            const SizedBox(height: DiogelSpacing.space6),
            Center(
              child: TextButton.icon(
                onPressed: () => setState(() => _showDetails = !_showDetails),
                icon: Icon(
                  _showDetails ? Icons.expand_less : Icons.expand_more,
                  color: DiogelColors.actionPrimary,
                  size: 16,
                ),
                label: Text(
                  _showDetails ? 'Hide details' : 'Show details',
                  style: const TextStyle(
                    color: DiogelColors.actionPrimary,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
            if (_showDetails) ...[
              const SizedBox(height: DiogelSpacing.space2),
              ApprovalDetailsSection(approval: approval),
            ],
          ],
        ),
      ),
      bottomSheet: _buildBottomSheet(
        context,
        approval: approval,
        activeIdentity: activeIdentity,
        isLoading: isLoading,
        signedEvent: signedEvent,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Bottom sheet
  // ---------------------------------------------------------------------------

  Widget? _buildBottomSheet(
    BuildContext context, {
    required ApprovalContext approval,
    required VaultIdentity? activeIdentity,
    required bool isLoading,
    SignedNostrEvent? signedEvent,
  }) {
    // Signing: no bottom sheet once the event is signed.
    if (signedEvent != null) return null;

    // Scaffold drops the bottom inset before it lays out a bottom sheet, so
    // it is read here, above the Scaffold, and added to the sheet's padding.
    // It keeps the buttons above the home indicator on an iPhone (#58).
    final padding = _sheetPadding(context);

    // Signing failed: only show dismiss button.
    if (approval is SigningApprovalContext && approval.isFailed) {
      return _DismissFailedSheet(
        padding: padding,
        onDismiss: () => ref
            .read(requestControllerProvider.notifier)
            .dismissRequest(approval.request.id),
      );
    }

    final canRemember = switch (approval) {
      SigningApprovalContext(:final canRemember) => canRemember,
      PublicKeyApprovalContext(:final canRemember) => canRemember,
      CryptoApprovalContext(:final canRemember) => canRemember,
      RemoteSignerApprovalContext(:final canRemember) => canRemember,
    };

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: DiogelColors.surfaceBackground.withValues(alpha: 0.8),
        border: const Border(top: BorderSide(color: DiogelColors.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canRemember)
            TimeframeRow(
              value: _timeframe,
              onChanged: (v) => setState(() => _timeframe = v),
            ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: isLoading ? null : () => _onReject(approval),
                  icon: const Icon(Icons.close),
                  label: const Text('Reject'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: DiogelSpacing.space4),
                    side: const BorderSide(color: DiogelColors.borderStrong, width: 2),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(DiogelRadius.medium),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: DiogelSpacing.space4),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _approveDisabled(approval, activeIdentity, isLoading)
                      ? null
                      : () => _onApprove(approval),
                  icon: isLoading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Icon(_approveIconFor(approval)),
                  label: Text(
                    isLoading
                        ? 'Processing...'
                        : _approveLabelFor(approval),
                  ),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: DiogelSpacing.space4),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(DiogelRadius.medium),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  Future<void> _onApprove(ApprovalContext approval) => ref
      .read(approvalActionsProvider)
      .approve(approval, _timeframeFor(approval));

  Future<void> _onReject(ApprovalContext approval) => ref
      .read(approvalActionsProvider)
      .reject(approval, _timeframeFor(approval));

  /// The chosen timeframe when the request can be remembered, so a rejection
  /// remembered for "8 hours" expires (#5); otherwise just this once.
  ApprovalTimeframe _timeframeFor(ApprovalContext approval) {
    final canRemember = switch (approval) {
      SigningApprovalContext(:final canRemember) => canRemember,
      PublicKeyApprovalContext(:final canRemember) => canRemember,
      CryptoApprovalContext(:final canRemember) => canRemember,
      RemoteSignerApprovalContext(:final canRemember) => canRemember,
    };
    return canRemember ? _timeframe : ApprovalTimeframe.justOnce;
  }

  void _dismissFailure(ApprovalContext approval) =>
      ref.read(approvalActionsProvider).dismissFailure(approval);

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  (RequestTrustStatus, String, String?, bool) _sourceInfo(ApprovalContext approval) {
    return switch (approval) {
      SigningApprovalContext() => (
        approval.request.provenance.trustStatus,
        approval.request.provenance.sourceDisplayName,
        approval.request.provenance.sourceIdentifier,
        approval.request.provenance.trustStatus == RequestTrustStatus.knownTrusted,
      ),
      PublicKeyApprovalContext() => (
        approval.request.clientIdentity.provenanceVerified
            ? RequestTrustStatus.knownTrusted
            : RequestTrustStatus.unknown,
        approval.request.clientIdentity.displayName,
        approval.request.clientIdentity.packageName,
        approval.request.clientIdentity.provenanceVerified,
      ),
      CryptoApprovalContext() => (
        approval.request.clientIdentity.provenanceVerified
            ? RequestTrustStatus.knownTrusted
            : RequestTrustStatus.unknown,
        approval.request.clientIdentity.displayName,
        approval.request.clientIdentity.packageName,
        approval.request.clientIdentity.provenanceVerified,
      ),
      // The name is the client's own unauthenticated claim. Its URL is never
      // passed as a package name: the card would look that up and show an
      // installed app's description and icon for it.
      RemoteSignerApprovalContext() => (
        RequestTrustStatus.unknown,
        approval.clientDisplayName,
        null,
        false,
      ),
    };
  }

  IconData _iconFor(ApprovalContext approval) {
    return switch (approval) {
      SigningApprovalContext() => Icons.edit_note,
      PublicKeyApprovalContext() => Icons.key,
      CryptoApprovalContext() =>
        approval.request.isSignMessage
            ? Icons.draw_outlined
            : approval.request.method.isDecrypt
            ? Icons.visibility_outlined
            : Icons.lock_outline,
      RemoteSignerApprovalContext() =>
        approval.method == Nip46Method.signEvent
            ? Icons.edit_note
            : approval.method.isDecrypt
            ? Icons.visibility_outlined
            : Icons.lock_outline,
    };
  }

  IconData _approveIconFor(ApprovalContext approval) {
    return switch (approval) {
      SigningApprovalContext() => Icons.check,
      PublicKeyApprovalContext() => Icons.key,
      CryptoApprovalContext() =>
        approval.request.isSignMessage
            ? Icons.check
            : approval.request.method.isDecrypt
            ? Icons.visibility
            : Icons.lock,
      RemoteSignerApprovalContext() =>
        approval.method == Nip46Method.signEvent
            ? Icons.check
            : approval.method.isDecrypt
            ? Icons.visibility
            : Icons.lock,
    };
  }

  bool _approveDisabled(
    ApprovalContext approval,
    VaultIdentity? activeIdentity,
    bool isLoading,
  ) {
    if (isLoading) return true;
    // Signing lets the controller handle locked/no-identity errors so the user
    // sees a clear failure message rather than a silently disabled button.
    if (approval is SigningApprovalContext) return false;
    return activeIdentity == null;
  }

  String _approveLabelFor(ApprovalContext approval) {
    return switch (approval) {
      SigningApprovalContext() => 'Sign event',
      PublicKeyApprovalContext() => 'Share public key',
      CryptoApprovalContext() =>
        approval.request.isSignMessage
            ? 'Sign'
            : approval.request.method.isDecrypt
            ? 'Decrypt'
            : 'Encrypt',
      RemoteSignerApprovalContext() =>
        approval.method == Nip46Method.signEvent
            ? 'Sign event'
            : approval.method.isDecrypt
            ? 'Decrypt'
            : 'Encrypt',
    };
  }
}

// ---------------------------------------------------------------------------
// Inline banner widgets
// ---------------------------------------------------------------------------

class _FailureBanner extends StatelessWidget {
  const _FailureBanner({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(DiogelSpacing.space4),
      decoration: BoxDecoration(
        color: DiogelColors.stateError.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(DiogelRadius.medium),
        border: Border.all(color: DiogelColors.stateError.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: DiogelColors.stateError),
          const SizedBox(width: DiogelSpacing.space3),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: DiogelColors.stateError,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 20, color: DiogelColors.stateError),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

class _SignedEventBanner extends StatelessWidget {
  const _SignedEventBanner({required this.event});

  final SignedNostrEvent event;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(DiogelSpacing.space4),
      decoration: BoxDecoration(
        color: DiogelColors.stateSuccess.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(DiogelRadius.medium),
        border: Border.all(color: DiogelColors.stateSuccess.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.verified_outlined, color: DiogelColors.stateSuccess),
          const SizedBox(width: DiogelSpacing.space3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Event signed',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: DiogelColors.stateSuccess,
                  ),
                ),
                const SizedBox(height: DiogelSpacing.space1),
                const Text(
                  'The event was signed locally with your selected identity. '
                  'It has not been published by Symudol.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: DiogelSpacing.space2),
                Text(
                  'ID: ${_short(event.id)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
                Text(
                  'SIG: ${_short(event.sig)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _short(String value) {
    if (value.length <= 16) return value;
    return '${value.substring(0, 8)}...${value.substring(value.length - 8)}';
  }
}

/// A bottom sheet's padding, with the bottom inset read from [context],
/// which must be above the Scaffold (#58).
EdgeInsets _sheetPadding(BuildContext context) =>
    const EdgeInsets.all(DiogelSpacing.space4).copyWith(
      bottom: DiogelSpacing.space4 + MediaQuery.paddingOf(context).bottom,
    );

class _DismissFailedSheet extends StatelessWidget {
  const _DismissFailedSheet({required this.padding, required this.onDismiss});

  final EdgeInsets padding;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: DiogelColors.surfaceBackground.withValues(alpha: 0.8),
        border: const Border(top: BorderSide(color: DiogelColors.borderSubtle)),
      ),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: onDismiss,
          icon: const Icon(Icons.done),
          label: const Text('Dismiss failed request'),
        ),
      ),
    );
  }
}
