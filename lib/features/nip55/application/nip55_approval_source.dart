import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:symudol/features/nip55/application/nip55_providers.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/permissions/domain/permission_parser.dart';
import 'package:symudol/features/requests/application/approval_source.dart';
import 'package:symudol/features/requests/application/request_providers.dart';
import 'package:symudol/features/requests/domain/approval_context.dart';
import 'package:symudol/features/requests/domain/nostr_event_payload_parser.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';

/// A sign_event request from an app on this phone (diogel-io/symudol#49).
/// Shown before any other request.
class Nip55SigningApprovalSource extends ApprovalSource {
  const Nip55SigningApprovalSource();

  @override
  ApprovalContext? pending(Ref ref) {
    final request = ref.watch(activeRequestProvider);
    if (request == null) return null;
    if (ref.watch(nip55ControllerProvider).pendingSigningRequestId !=
        request.id) {
      return null;
    }
    return SigningApprovalContext(
      request: request,
      eventReview: const NostrEventPayloadParser().review(request.eventPayload),
      isNip55Request: true,
      canRemember: ref
          .read(nip55ControllerProvider.notifier)
          .canRememberPendingSigningRequest(request.id),
      signedEvent: ref
          .watch(requestControllerProvider)
          .signedEvents[request.id],
    );
  }

  @override
  bool owns(ApprovalContext approval) =>
      approval is SigningApprovalContext && approval.isNip55Request;

  @override
  Future<void> approve(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    final signing = approval as SigningApprovalContext;
    return ref
        .read(nip55ControllerProvider.notifier)
        .approveSigningRequest(signing.request.id, timeframe: timeframe);
  }

  @override
  Future<void> reject(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) async {
    checkOwns(approval);
    final signing = approval as SigningApprovalContext;
    await ref
        .read(requestControllerProvider.notifier)
        .rejectRequest(signing.request.id);
    await ref
        .read(nip55ControllerProvider.notifier)
        .rejectSigningRequest(signing.request.id, timeframe: timeframe);
  }

  @override
  ApprovalStatus status(Ref ref, ApprovalContext approval) {
    final requests = ref.watch(requestControllerProvider);
    return ApprovalStatus(
      isLoading: requests.isLoading,
      failureMessage:
          requests.failure?.message ??
          ref.watch(nip55ControllerProvider).failure?.message,
    );
  }

  /// Clears both failures [status] can show: the NIP-55 one stayed after a
  /// dismissal when it was the one shown.
  @override
  void dismissFailure(Ref ref, ApprovalContext approval) {
    ref.read(requestControllerProvider.notifier).clearFailure();
    ref.read(nip55ControllerProvider.notifier).clearMessages();
  }

  @override
  Future<Uint8List?> appIcon(Ref ref, String packageName) =>
      ref.watch(appIconProvider(packageName).future);
}

/// A get_public_key, encrypt, decrypt or sign_message request from an app on
/// this phone, which waits in the foreground (diogel-io/symudol#49).
class Nip55AppRequestApprovalSource extends ApprovalSource {
  const Nip55AppRequestApprovalSource();

  @override
  ApprovalContext? pending(Ref ref) {
    final state = ref.watch(nip55ControllerProvider);
    final controller = ref.read(nip55ControllerProvider.notifier);
    final activePubkey = ref
        .watch(vaultControllerProvider)
        .activeIdentity
        ?.publicKey;

    final publicKeyRequest = state.pendingPublicKeyRequest;
    if (publicKeyRequest != null) {
      return PublicKeyApprovalContext(
        request: publicKeyRequest,
        parsedPermissions: const PermissionParser().parse(
          publicKeyRequest.permissions,
        ),
        canRemember: controller.canRememberPendingPublicKeyRequest(),
        publicKeyToShare: activePubkey,
      );
    }

    final cryptoRequest = state.pendingCryptoRequest;
    if (cryptoRequest != null) {
      return CryptoApprovalContext(
        request: cryptoRequest,
        canRemember: controller.canRememberPendingCryptoRequest(),
        activeIdentityPubkey: activePubkey,
      );
    }
    return null;
  }

  @override
  bool owns(ApprovalContext approval) =>
      approval is PublicKeyApprovalContext || approval is CryptoApprovalContext;

  @override
  Future<void> approve(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    final controller = ref.read(nip55ControllerProvider.notifier);
    return switch (approval) {
      PublicKeyApprovalContext() => controller.approvePublicKeyRequest(
        timeframe: timeframe,
      ),
      CryptoApprovalContext() => controller.approveCryptoRequest(
        timeframe: timeframe,
      ),
      _ => throw ArgumentError.value(approval, 'approval', 'not NIP-55'),
    };
  }

  @override
  Future<void> reject(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    final controller = ref.read(nip55ControllerProvider.notifier);
    return switch (approval) {
      PublicKeyApprovalContext() => controller.rejectPublicKeyRequest(
        timeframe: timeframe,
      ),
      CryptoApprovalContext() => controller.rejectCryptoRequest(
        timeframe: timeframe,
      ),
      _ => throw ArgumentError.value(approval, 'approval', 'not NIP-55'),
    };
  }

  @override
  ApprovalStatus status(Ref ref, ApprovalContext approval) {
    final state = ref.watch(nip55ControllerProvider);
    return ApprovalStatus(
      isLoading: state.isLoading,
      failureMessage: state.failure?.message,
    );
  }

  /// The outcome of the last NIP-55 request, shown once it has gone.
  @override
  ApprovalStatus idleStatus(Ref ref) {
    final state = ref.watch(nip55ControllerProvider);
    return ApprovalStatus(
      isLoading: state.isLoading,
      successMessage: state.lastSuccessMessage,
      failureMessage: state.failure?.message,
    );
  }

  @override
  void dismissFailure(Ref ref, ApprovalContext approval) {
    ref.read(nip55ControllerProvider.notifier).clearMessages();
  }

  @override
  void clearIdleMessages(Ref ref) {
    ref.read(nip55ControllerProvider.notifier).clearMessages();
  }

  @override
  Future<Uint8List?> appIcon(Ref ref, String packageName) =>
      ref.watch(appIconProvider(packageName).future);
}
