import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/requests/application/request_providers.dart';
import 'package:symudol/features/requests/domain/approval_context.dart';
import 'package:symudol/features/requests/domain/nostr_event_payload_parser.dart';

/// What the Approval screen shows around a request: a spinner while it is
/// being answered, and the last outcome.
class ApprovalStatus {
  const ApprovalStatus({
    this.isLoading = false,
    this.successMessage,
    this.failureMessage,
  });

  static const none = ApprovalStatus();

  final bool isLoading;
  final String? successMessage;
  final String? failureMessage;

  bool get isNone =>
      !isLoading && successMessage == null && failureMessage == null;
}

/// A protocol that brings requests to the Approval screen
/// (diogel-io/symudol#49).
///
/// The screen and the home shell never read a protocol's controller: they
/// read the first pending request of the registered sources, in order
/// (`approvalSourcesProvider` in `lib/app/approval_sources.dart`), and answer
/// it through the source that produced it. A source answers only a request it
/// [owns].
abstract class ApprovalSource {
  const ApprovalSource();

  /// The request this source has waiting, or null. Called while a provider
  /// builds, so a source watches what it reads.
  ApprovalContext? pending(Ref ref);

  /// Whether [approval] is a request this source produced.
  bool owns(ApprovalContext approval);

  Future<void> approve(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  );

  Future<void> reject(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  );

  /// The status shown with [approval], one of this source's requests.
  ApprovalStatus status(Ref ref, ApprovalContext approval) =>
      ApprovalStatus.none;

  /// The status shown when no request is waiting, such as the outcome of the
  /// last one.
  ApprovalStatus idleStatus(Ref ref) => ApprovalStatus.none;

  /// Clears the failure shown with [approval].
  void dismissFailure(Ref ref, ApprovalContext approval) {}

  /// Clears what [idleStatus] shows.
  void clearIdleMessages(Ref ref) {}

  /// Throws unless this source [owns] [approval]: a source answers only the
  /// requests it produced, in release builds too (#49).
  void checkOwns(ApprovalContext approval) {
    if (!owns(approval)) {
      throw ArgumentError.value(
        approval.runtimeType,
        'approval',
        'not a request of $runtimeType',
      );
    }
  }

  /// The launcher icon of the app with [packageName], when this source can
  /// look one up. Called while a provider builds: watch before any await.
  Future<Uint8List?> appIcon(Ref ref, String packageName) async => null;
}

/// A signing request made inside the app rather than by a NIP-55 app. It is
/// never remembered.
class LocalSigningApprovalSource extends ApprovalSource {
  const LocalSigningApprovalSource();

  @override
  ApprovalContext? pending(Ref ref) {
    final request = ref.watch(activeRequestProvider);
    if (request == null) return null;
    return SigningApprovalContext(
      request: request,
      eventReview: const NostrEventPayloadParser().review(request.eventPayload),
      isNip55Request: false,
      canRemember: false,
      signedEvent: ref
          .watch(requestControllerProvider)
          .signedEvents[request.id],
    );
  }

  @override
  bool owns(ApprovalContext approval) =>
      approval is SigningApprovalContext && !approval.isNip55Request;

  @override
  Future<void> approve(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    final signing = approval as SigningApprovalContext;
    return ref
        .read(requestControllerProvider.notifier)
        .approveRequest(signing.request.id);
  }

  @override
  Future<void> reject(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    final signing = approval as SigningApprovalContext;
    return ref
        .read(requestControllerProvider.notifier)
        .rejectRequest(signing.request.id);
  }

  @override
  ApprovalStatus status(Ref ref, ApprovalContext approval) {
    final state = ref.watch(requestControllerProvider);
    return ApprovalStatus(
      isLoading: state.isLoading,
      failureMessage: state.failure?.message,
    );
  }

  @override
  void dismissFailure(Ref ref, ApprovalContext approval) {
    ref.read(requestControllerProvider.notifier).clearFailure();
  }
}
