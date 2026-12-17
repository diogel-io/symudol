import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/requests/application/approval_source.dart';
import 'package:symudol/features/requests/domain/approval_context.dart';

/// A request from a NIP-46 client over a remote signer connection, oldest
/// first (diogel-io/symudol#27, #49).
///
/// It reads [nip46ReviewQueueProvider], never [nip46ControllerProvider] while
/// building: creating the controller opens its relays (#26). A request is only
/// queued once the controller exists, so answering one can read it.
class Nip46ApprovalSource extends ApprovalSource {
  const Nip46ApprovalSource();

  @override
  ApprovalContext? pending(Ref ref) {
    final queue = ref.watch(nip46ReviewQueueProvider);
    if (queue.isEmpty) return null;
    return RemoteSignerApprovalContext.fromPending(queue.first);
  }

  @override
  bool owns(ApprovalContext approval) =>
      approval is RemoteSignerApprovalContext;

  @override
  Future<void> approve(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    return ref
        .read(nip46ControllerProvider.notifier)
        .approveMethodRequest(approval.requestKey, timeframe: timeframe);
  }

  @override
  Future<void> reject(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) {
    checkOwns(approval);
    return ref
        .read(nip46ControllerProvider.notifier)
        .rejectMethodRequest(approval.requestKey, timeframe: timeframe);
  }

  // The client gets any failure as its answer: nothing to show here.
}
