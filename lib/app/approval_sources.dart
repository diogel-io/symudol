import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:symudol/features/nip46/application/nip46_approval_source.dart';
import 'package:symudol/features/nip46/application/nip46_feature.dart';
import 'package:symudol/features/nip55/application/nip55_approval_source.dart';
import 'package:symudol/features/nip55/application/nip55_feature.dart';
import 'package:symudol/features/requests/application/approval_source.dart';

/// The protocols that bring requests to the Approval screen, in the order the
/// screen shows them (diogel-io/symudol#49):
///
/// 1. a NIP-55 signing request, then one made in the app;
/// 2. a NIP-55 public-key or crypto request: an app on this phone is waiting
///    in the foreground;
/// 3. a NIP-46 request from a remote client.
///
/// NIP-55 is registered only where it exists (Android), and NIP-46 only where
/// it is enabled.
final approvalSourcesProvider = Provider<List<ApprovalSource>>((ref) {
  final nip55 = ref.watch(nip55SupportedProvider);
  return [
    if (nip55) const Nip55SigningApprovalSource(),
    const LocalSigningApprovalSource(),
    if (nip55) const Nip55AppRequestApprovalSource(),
    if (ref.watch(nip46EnabledProvider)) const Nip46ApprovalSource(),
  ];
});
