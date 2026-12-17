import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/approval_sources.dart';
import 'package:symudol/features/nip46/application/nip46_approval_source.dart';
import 'package:symudol/features/nip46/application/nip46_feature.dart';
import 'package:symudol/features/nip55/application/nip55_approval_source.dart';
import 'package:symudol/features/nip55/application/nip55_feature.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/requests/application/approval_providers.dart';
import 'package:symudol/features/requests/application/approval_source.dart';
import 'package:symudol/features/requests/domain/approval_context.dart';
import 'package:symudol/features/requests/domain/request_provenance.dart';
import 'package:symudol/features/requests/domain/request_trust_status.dart';
import 'package:symudol/features/requests/domain/signing_action_type.dart';
import 'package:symudol/features/requests/domain/signing_request.dart';
import 'package:symudol/features/requests/domain/signing_request_status.dart';

/// A request whose id starts with the name of the [_FakeSource] that owns it.
SigningApprovalContext _approval(String id, {bool nip55 = false}) =>
    SigningApprovalContext(
      request: SigningRequest(
        id: id,
        provenance: const RequestProvenance(
          sourceDisplayName: 'Example App',
          trustStatus: RequestTrustStatus.unknown,
        ),
        actionType: SigningActionType.signEvent,
        eventKind: 1,
        eventPayload: const {'content': 'hello'},
        targetIdentityPublicKey: 'a' * 64,
        targetIdentityLocalId: 'local',
        createdAt: DateTime(2026),
        status: SigningRequestStatus.pending,
      ),
      eventReview: null,
      isNip55Request: nip55,
      canRemember: false,
    );

class _FakeSource extends ApprovalSource {
  _FakeSource(this.name, this.request);

  final String name;
  final StateProvider<ApprovalContext?> request;
  final calls = <String>[];
  ApprovalStatus idle = ApprovalStatus.none;
  Uint8List? icon;
  Object? iconError;
  int iconLookups = 0;

  @override
  ApprovalContext? pending(Ref ref) => ref.watch(request);

  @override
  bool owns(ApprovalContext approval) => approval.requestKey.startsWith(name);

  @override
  Future<void> approve(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) async => calls.add('approve ${approval.requestKey} ${timeframe.name}');

  @override
  Future<void> reject(
    Ref ref,
    ApprovalContext approval,
    ApprovalTimeframe timeframe,
  ) async => calls.add('reject ${approval.requestKey} ${timeframe.name}');

  @override
  ApprovalStatus status(Ref ref, ApprovalContext approval) =>
      ApprovalStatus(failureMessage: '$name failed');

  @override
  ApprovalStatus idleStatus(Ref ref) => idle;

  @override
  void dismissFailure(Ref ref, ApprovalContext approval) =>
      calls.add('dismiss ${approval.requestKey}');

  @override
  void clearIdleMessages(Ref ref) => calls.add('clear');

  @override
  Future<Uint8List?> appIcon(Ref ref, String packageName) async {
    iconLookups += 1;
    if (iconError != null) throw iconError!;
    return icon;
  }
}

void main() {
  late StateProvider<ApprovalContext?> firstRequest;
  late StateProvider<ApprovalContext?> secondRequest;
  late _FakeSource first;
  late _FakeSource second;
  late ProviderContainer container;

  setUp(() {
    firstRequest = StateProvider<ApprovalContext?>((ref) => null);
    secondRequest = StateProvider<ApprovalContext?>((ref) => null);
    first = _FakeSource('first', firstRequest);
    second = _FakeSource('second', secondRequest);
    container = ProviderContainer(
      overrides: [
        approvalSourcesProvider.overrideWithValue([first, second]),
      ],
    );
  });

  tearDown(() => container.dispose());

  group('pendingApprovalProvider', () {
    test('is null, and nothing is pending, while no source has a request', () {
      expect(container.read(pendingApprovalProvider), isNull);
      expect(container.read(hasPendingApprovalProvider), isFalse);
    });

    test('is the first source\'s request, in source order', () {
      container.read(secondRequest.notifier).state = _approval('second-b');
      expect(container.read(pendingApprovalProvider)?.requestKey, 'second-b');

      container.read(firstRequest.notifier).state = _approval('first-a');
      expect(container.read(pendingApprovalProvider)?.requestKey, 'first-a');
      expect(container.read(hasPendingApprovalProvider), isTrue);

      container.read(firstRequest.notifier).state = null;
      expect(container.read(pendingApprovalProvider)?.requestKey, 'second-b');
    });
  });

  group('approvalActionsProvider', () {
    test('answers a request through the source that produced it', () async {
      final approval = _approval('second-b');
      final actions = container.read(approvalActionsProvider);

      await actions.approve(approval, ApprovalTimeframe.always);
      await actions.reject(approval, ApprovalTimeframe.eightHours);
      actions.dismissFailure(approval);

      expect(first.calls, isEmpty);
      expect(second.calls, [
        'approve second-b always',
        'reject second-b eightHours',
        'dismiss second-b',
      ]);
    });

    test('never answers a request no source owns', () {
      final actions = container.read(approvalActionsProvider);

      expect(
        () => actions.approve(
          _approval('unregistered-x'),
          ApprovalTimeframe.justOnce,
        ),
        throwsStateError,
      );
      expect(
        () => actions.reject(
          _approval('unregistered-x'),
          ApprovalTimeframe.justOnce,
        ),
        throwsStateError,
      );
      expect(
        () => actions.dismissFailure(_approval('unregistered-x')),
        throwsStateError,
      );
      expect(first.calls, isEmpty);
      expect(second.calls, isEmpty);
    });

    test('clears every source\'s idle messages', () {
      container.read(approvalActionsProvider).clearIdleMessages();

      expect(first.calls, ['clear']);
      expect(second.calls, ['clear']);
    });
  });

  group('approvalStatusProvider', () {
    test('is the owning source\'s status while a request waits', () {
      container.read(secondRequest.notifier).state = _approval('second-b');

      expect(
        container.read(approvalStatusProvider).failureMessage,
        'second failed',
      );
    });

    test('is the first idle status otherwise', () {
      second.idle = const ApprovalStatus(successMessage: 'done');

      expect(container.read(approvalStatusProvider).successMessage, 'done');
    });
  });

  test('the app icon comes from the first source that has one', () async {
    second.icon = Uint8List.fromList([1, 2, 3]);

    expect(
      await container.read(requestingAppIconProvider('com.example').future),
      [1, 2, 3],
    );
  });

  test('the first source in order with an icon wins', () async {
    first.icon = Uint8List.fromList([1]);
    second.icon = Uint8List.fromList([2]);

    expect(
      await container.read(requestingAppIconProvider('com.example').future),
      [1],
    );
  });

  // The platform channel can throw; the card then shows its fallback icon.
  test('a failed icon lookup does not hide another source\'s icon', () async {
    first.iconError = Exception('no such package');
    second.icon = Uint8List.fromList([4, 5]);

    expect(
      await container.read(requestingAppIconProvider('com.example').future),
      [4, 5],
    );
  });

  test('an icon lookup that fails everywhere gives no icon', () async {
    first.iconError = Exception('no such package');
    second.iconError = Exception('no such package');

    expect(
      await container.read(requestingAppIconProvider('com.example').future),
      isNull,
    );
  });

  // A swapped predicate would answer a local request over NIP-55, or the
  // reverse, so each source's share is pinned, and it refuses the rest.
  group('which source owns a signing request', () {
    final local = _approval('local');
    final nip55 = _approval('nip55', nip55: true);

    for (final (source, owned) in <(ApprovalSource, SigningApprovalContext?)>[
      (const LocalSigningApprovalSource(), local),
      (const Nip55SigningApprovalSource(), nip55),
      (const Nip55AppRequestApprovalSource(), null),
      (const Nip46ApprovalSource(), null),
    ]) {
      test('${source.runtimeType}', () {
        for (final approval in [local, nip55]) {
          final owns = identical(approval, owned);
          expect(source.owns(approval), owns, reason: approval.requestKey);
          if (!owns) {
            expect(() => source.checkOwns(approval), throwsArgumentError);
          }
        }
      });
    }
  });

  group('approvalSourcesProvider', () {
    List<Type> sourcesFor({required bool nip55, required bool nip46}) {
      final container = ProviderContainer(
        overrides: [
          nip55SupportedProvider.overrideWithValue(nip55),
          nip46EnabledProvider.overrideWithValue(nip46),
        ],
      );
      addTearDown(container.dispose);
      return [
        for (final source in container.read(approvalSourcesProvider))
          source.runtimeType,
      ];
    }

    test('orders NIP-55 signing, app signing, NIP-55 apps, then NIP-46', () {
      expect(sourcesFor(nip55: true, nip46: true), [
        Nip55SigningApprovalSource,
        LocalSigningApprovalSource,
        Nip55AppRequestApprovalSource,
        Nip46ApprovalSource,
      ]);
    });

    // As on iOS (#49).
    test('leaves NIP-55 out where it does not exist', () {
      expect(sourcesFor(nip55: false, nip46: true), [
        LocalSigningApprovalSource,
        Nip46ApprovalSource,
      ]);
    });

    test('leaves NIP-46 out where it is hidden (#26)', () {
      expect(sourcesFor(nip55: true, nip46: false), [
        Nip55SigningApprovalSource,
        LocalSigningApprovalSource,
        Nip55AppRequestApprovalSource,
      ]);
    });
  });
}
