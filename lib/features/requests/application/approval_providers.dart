import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:symudol/app/approval_sources.dart';
import 'package:symudol/app/diogel_log.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/requests/application/approval_source.dart';
import 'package:symudol/features/requests/domain/approval_context.dart';

/// The request on the Approval screen: the first pending request of the
/// registered sources, in their order (diogel-io/symudol#49).
final pendingApprovalProvider = Provider<ApprovalContext?>((ref) {
  for (final source in ref.watch(approvalSourcesProvider)) {
    final approval = source.pending(ref);
    if (approval != null) return approval;
  }
  return null;
});

/// Whether a request is waiting on the Approval screen. The home shell brings
/// the approval to the front when this turns true (#121).
final hasPendingApprovalProvider = Provider<bool>(
  (ref) => ref.watch(pendingApprovalProvider) != null,
);

/// The status shown with the pending request, or, when none is waiting, the
/// first status a source has to show.
final approvalStatusProvider = Provider<ApprovalStatus>((ref) {
  final approval = ref.watch(pendingApprovalProvider);
  final sources = ref.watch(approvalSourcesProvider);
  if (approval != null) {
    return _ownerOf(sources, approval).status(ref, approval);
  }
  for (final source in sources) {
    final status = source.idleStatus(ref);
    if (!status.isNone) return status;
  }
  return ApprovalStatus.none;
});

/// Answers a request through the source that produced it.
final approvalActionsProvider = Provider<ApprovalActions>(ApprovalActions.new);

/// The launcher icon of a requesting app, from the first source that has one.
final requestingAppIconProvider = FutureProvider.family<Uint8List?, String>((
  ref,
  packageName,
) async {
  // appIcon watches, so every source is asked before the first await. Each
  // lookup catches its own error, so none is left unhandled, and a failed one
  // counts as no icon: the card then shows its fallback, as before. The first
  // source in order with an icon wins (#49).
  final icons = [
    for (final source in ref.watch(approvalSourcesProvider))
      _iconOrNull(() => source.appIcon(ref, packageName), packageName),
  ];
  for (final icon in icons) {
    final bytes = await icon;
    if (bytes != null) return bytes;
  }
  return null;
});

/// The icon [lookup] finds, or null when it throws, synchronously or not.
Future<Uint8List?> _iconOrNull(
  Future<Uint8List?> Function() lookup,
  String packageName,
) {
  return Future.sync(lookup).catchError((Object error) {
    diogelLog('App icon lookup failed for $packageName', error: error);
    return null;
  });
}

class ApprovalActions {
  ApprovalActions(this._ref);

  final Ref _ref;

  Future<void> approve(ApprovalContext approval, ApprovalTimeframe timeframe) =>
      _owner(approval).approve(_ref, approval, timeframe);

  Future<void> reject(ApprovalContext approval, ApprovalTimeframe timeframe) =>
      _owner(approval).reject(_ref, approval, timeframe);

  void dismissFailure(ApprovalContext approval) =>
      _owner(approval).dismissFailure(_ref, approval);

  void clearIdleMessages() {
    for (final source in _ref.read(approvalSourcesProvider)) {
      source.clearIdleMessages(_ref);
    }
  }

  ApprovalSource _owner(ApprovalContext approval) =>
      _ownerOf(_ref.read(approvalSourcesProvider), approval);
}

/// The source that produced [approval]. Never another one: a request is only
/// ever answered by its own protocol.
ApprovalSource _ownerOf(
  List<ApprovalSource> sources,
  ApprovalContext approval,
) {
  for (final source in sources) {
    if (source.owns(approval)) return source;
  }
  throw StateError('No approval source owns ${approval.runtimeType}');
}
