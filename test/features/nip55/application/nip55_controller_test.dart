import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:symudol/features/nip55/application/nip55_controller.dart';
import 'package:symudol/features/nip55/application/nip55_permission_controller.dart';
import 'package:symudol/features/nip55/data/nip55_method_channel_gateway.dart';
import 'package:symudol/features/nip55/data/nip55_native_mirror_sync.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/nip55/domain/nip55_client_permission.dart';
import 'package:symudol/features/nip55/domain/nip55_incoming_request.dart';
import 'package:symudol/features/nip55/domain/nip55_intent_parser.dart';
import 'package:symudol/features/nip55/domain/nip55_method.dart';
import 'package:symudol/features/permissions/domain/permission_decision.dart';
import 'package:symudol/features/permissions/domain/permission_scope.dart';
import 'package:symudol/features/requests/application/request_controller.dart';
import 'package:symudol/features/requests/application/request_providers.dart';
import 'package:symudol/features/requests/data/real_signer_service.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';
import 'package:symudol/features/signing/domain/nostr_event_serialisation.dart';
import 'package:symudol/features/requests/domain/signing_request_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/requests/domain/nostr_event_draft.dart';
import 'package:symudol/features/requests/domain/signed_nostr_event.dart';
import 'package:symudol/features/vault/domain/vault_exceptions.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';
import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:dart_nostr/dart_nostr.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../fakes/fake_vault_store.dart';
import '../../../fakes/fake_nip55_permission_store.dart';

class SlowNip55PermissionStore extends FakeNip55PermissionStore {
  final allowListGrants = Completer<void>();

  @override
  Future<List<Nip55PermissionGrant>> listGrants() async {
    await allowListGrants.future;
    return super.listGrants();
  }
}

class FakeNip55Gateway implements Nip55Gateway {
  Map<String, Object?>? initial;
  Map<String, Object?>? latest;
  Map<String, Object?>? completedExtras;
  String? completedToken;
  final completedTokens = <String>[];
  final completedExtrasByToken = <String, Map<String, Object?>>{};
  String? rejectedError;
  String? rejectedToken;
  final rejectedTokens = <String>[];
  final rejectedErrorsByToken = <String, String?>{};
  final rejectedFlagsByToken = <String, bool>{};

  /// Runs as a rejection is sent, before [throwOnReject] applies.
  Future<void> Function()? onReject;
  bool throwOnReject = false;
  void Function(Map<String, Object?> raw)? handler;
  Future<Map<String, Object?>?> Function(Map<String, Object?> raw)?
  providerQueryHandler;

  @override
  void setIncomingIntentHandler(
    void Function(Map<String, Object?> raw)? handler,
  ) {
    this.handler = handler;
  }

  @override
  void setProviderQueryHandler(
    Future<Map<String, Object?>?> Function(Map<String, Object?> raw)? handler,
  ) {
    providerQueryHandler = handler;
  }

  @override
  Future<Map<String, Object?>?> getInitialNip55Intent() async {
    final value = initial;
    initial = null;
    return value;
  }

  @override
  Future<Map<String, Object?>?> consumeLatestNip55Intent() async {
    final value = latest;
    latest = null;
    return value;
  }

  @override
  Future<void> completeNip55Intent({
    required String requestToken,
    required Map<String, Object?> extras,
  }) async {
    completedToken = requestToken;
    completedExtras = extras;
    completedTokens.add(requestToken);
    completedExtrasByToken[requestToken] = extras;
  }

  @override
  Future<void> rejectNip55Intent({
    required String requestToken,
    String? error,
    bool rejected = false,
  }) async {
    rejectedToken = requestToken;
    rejectedError = error;
    rejectedTokens.add(requestToken);
    rejectedErrorsByToken[requestToken] = error;
    rejectedFlagsByToken[requestToken] = rejected;
    await onReject?.call();
    if (throwOnReject) throw StateError('the client could not be answered');
  }

  @override
  Future<Uint8List?> getAppIcon(String packageName) async => null;
}

void main() {
  late FakeVaultStore store;
  late VaultServiceImpl vaultService;
  late VaultController vaultController;
  late RequestController requestController;
  late FakeNip55Gateway gateway;
  late Nip55Controller controller;

  setUp(() async {
    store = FakeVaultStore();
    vaultService = VaultServiceImpl(store);
    vaultController = VaultController(vaultService);
    await vaultController.createVault('1234');
    await vaultController.importIdentity(
      '0000000000000000000000000000000000000000000000000000000000000001',
      displayName: 'User',
    );
    requestController = RequestController(
      vaultController,
      RealSignerService(vaultService),
    );
    gateway = FakeNip55Gateway();
    controller = Nip55Controller(
      gateway: gateway,
      vaultController: vaultController,
      vaultService: vaultService,
      requestController: requestController,
    );
  });

  Map<String, Object?> signEventRaw({
    String? id = 'external-id',
    int kind = 1,
  }) => {
    'requestToken': 'token-$id',
    'type': 'sign_event',
    'content': '{"kind":$kind,"content":"hello","tags":[]}',
    'id': id,
    'currentUser': vaultController.state.activeIdentity!.publicKey,
    'sourceHint': 'com.example.app',
  };

  group('Nip55Controller', () {
    test('initial sign_event is accepted into request controller', () async {
      gateway.initial = signEventRaw();

      await controller.consumePendingNativeIntent();

      expect(requestController.state.requests, hasLength(1));
      expect(
        requestController.state.requests.single.provenance.sourceDisplayName,
        'Source hint: com.example.app',
      );
      expect(
        controller.state.pendingSigningRequestId,
        requestController.state.requests.single.id,
      );
    });

    test('approval completes gateway with signature id and event', () async {
      await controller.handleRawIntent(signEventRaw());
      final request = requestController.state.requests.single;

      await requestController.approveRequest(request.id);
      await controller.completeApprovedSigningRequest(request.id);

      expect(gateway.completedExtras?['result'], isNotEmpty);
      expect(gateway.completedToken, 'token-external-id');
      expect(gateway.completedExtras?['id'], 'external-id');
      expect(gateway.completedExtras?['event'], contains('"sig"'));
    });

    test(
      'sign_event approve and remember persists scoped allow grant',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await permissionController.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(permissionStore.grants, hasLength(1));
        final grant = permissionStore.grants.single;
        expect(grant.packageName, 'com.example.app');
        expect(grant.certificateSha256, 'AA:BB');
        expect(grant.decision, PermissionDecision.allow);
        expect(grant.scope, isA<SignEventScope>());
        expect((grant.scope as SignEventScope).kind, 1);
        expect(grant.expiresAt, isNull);
        expect(gateway.completedExtras?['event'], contains('"sig"'));
      },
    );

    test(
      'a caller without a certificate is never remembered (#17)',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
        });
        final request = requestController.state.requests.single;

        // A grant without the certificate would match no caller, so no
        // timeframe is offered and "Always" saves nothing.
        expect(
          permissionController.canRememberPendingSigningRequest(request.id),
          isFalse,
        );
        await permissionController.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(permissionStore.grants, isEmpty);
        expect(gateway.completedExtras?['event'], contains('"sig"'));
      },
    );

    test(
      'sign_event reject and remember persists scoped reject grant',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await requestController.rejectRequest(request.id);
        await permissionController.rejectSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(permissionStore.grants, hasLength(1));
        expect(
          permissionStore.grants.single.decision,
          PermissionDecision.reject,
        );
        expect(gateway.rejectedToken, 'token-external-id');
      },
    );

    test(
      'failed sign_event approve and remember does not persist allow grant',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'token-fail',
          'type': 'sign_event',
          'content': '{"kind":1,"content":42,"tags":[]}',
          'id': 'fail',
          'currentUser': vaultController.state.activeIdentity!.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await permissionController.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(permissionStore.grants, isEmpty);
        expect(gateway.rejectedToken, 'token-fail');
      },
    );

    test(
      'remembered allow grant auto-approves without review',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-1',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(1),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        // A saved grant alone is enough to auto-approve.
        expect(gateway.completedExtras?['event'], contains('"sig"'));
        expect(permissionController.state.pendingSigningRequestId, isNull);
      },
    );

    test(
      'remembered kind 22242 signs immediately',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-client-auth',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(22242),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(gateway.completedToken, 'token-auth');
        expect(gateway.completedExtras?['event'], contains('"kind":22242'));
        expect(permissionController.state.pendingSigningRequestId, isNull);
        expect(
          requestController.state.requests.where(
            (request) => request.status == SigningRequestStatus.pending,
          ),
          isEmpty,
        );
      },
    );

    test(
      'busy controller auto-completes remembered kind 22242 burst request',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-client-auth',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(22242),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'interactive', kind: 1),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(permissionController.state.pendingSigningRequestId, isNotNull);

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-one', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-two', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(
          gateway.completedTokens,
          containsAll(['token-auth-one', 'token-auth-two']),
        );
        expect(gateway.rejectedTokens, isNot(contains('token-auth-one')));
        expect(gateway.rejectedTokens, isNot(contains('token-auth-two')));
        expect(permissionController.state.pendingSigningRequestId, isNotNull);
      },
    );

    test(
      'kind 22242 burst waits for first sign and remember instead of busy rejecting',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-first', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final first = requestController.state.requests.single;

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-second', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-third', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(gateway.rejectedTokens, isEmpty);
        expect(gateway.completedTokens, isEmpty);

        await permissionController.approveSigningRequest(
          first.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(
          gateway.completedTokens,
          containsAll([
            'token-auth-first',
            'token-auth-second',
            'token-auth-third',
          ]),
        );
        expect(gateway.rejectedTokens, isEmpty);
        expect(
          gateway.completedExtrasByToken['token-auth-second']?['event'],
          contains('"kind":22242'),
        );
      },
    );

    test(
      'kind 22242 burst rejects deferred auth when approval is not remembered',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-first', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final first = requestController.state.requests.single;

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-second', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'auth-third', kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        await permissionController.approveSigningRequest(first.id);

        expect(gateway.completedTokens, contains('token-auth-first'));
        expect(
          gateway.rejectedTokens,
          containsAll(['token-auth-second', 'token-auth-third']),
        );
        expect(
          gateway.rejectedErrorsByToken['token-auth-second'],
          'Client authentication request was not remembered.',
        );
      },
    );

    test(
      'an Always approval auto-approves the next matching request',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'first'),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final first = requestController.state.requests.single;
        await permissionController.approveSigningRequest(
          first.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(permissionStore.grants, hasLength(1));
        gateway.completedExtras = null;
        gateway.completedToken = null;

        await permissionController.handleRawIntent({
          ...signEventRaw(id: 'second'),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(gateway.completedToken, 'token-second');
        expect(gateway.completedExtras?['event'], contains('"sig"'));
        expect(permissionController.state.pendingSigningRequestId, isNull);
        expect(permissionStore.grants.single.lastUsedAt, isNotNull);
      },
    );

    test('browser-style requests cannot be remembered', () async {
      final permissionController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        permissionStore: FakeNip55PermissionStore(),
      );

      await permissionController.handleRawIntent({
        ...signEventRaw(id: 'browser'),
        'callingPackage': 'com.android.chrome',
        'callerCertificateSha256': 'AA:BB',
        'callbackUrl': 'https://example.com/callback',
        'returnType': 'event',
      });
      final request = requestController.state.requests.single;

      expect(
        permissionController.canRememberPendingSigningRequest(request.id),
        isFalse,
      );
    });

    test('callback-less browser requests cannot be remembered', () async {
      final permissionController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        permissionStore: FakeNip55PermissionStore(),
      );

      await permissionController.handleRawIntent({
        ...signEventRaw(id: 'browser-no-callback'),
        'callingPackage': 'com.android.chrome',
        'callerCertificateSha256': 'AA:BB',
        'isBrowserFlow': true,
      });
      final request = requestController.state.requests.single;

      expect(
        permissionController.canRememberPendingSigningRequest(request.id),
        isFalse,
      );
    });

    test('signing failure rejects external caller safely', () async {
      await controller.handleRawIntent({
        'requestToken': 'token-fail',
        'type': 'sign_event',
        'content': '{"kind":1,"content":42,"tags":[]}',
        'id': 'fail',
        'currentUser': vaultController.state.activeIdentity!.publicKey,
        'sourceHint': 'com.example.app',
      });
      final request = requestController.state.requests.single;

      await requestController.approveRequest(request.id);
      await controller.completeApprovedSigningRequest(request.id);

      expect(gateway.completedExtras, isNull);
      expect(gateway.rejectedToken, 'token-fail');
      expect(gateway.rejectedError, 'Signing failed. No event was returned.');
      expect(gateway.rejectedFlagsByToken['token-fail'], isFalse);
      expect(controller.state.pendingSigningRequestId, isNull);
      expect(requestController.state.requests.single.status.name, 'rejected');
    });

    test(
      'settled NIP-55 signing failure reveals next pending request',
      () async {
        await controller.handleRawIntent({
          'requestToken': 'token-fail',
          'type': 'sign_event',
          'content': '{"kind":1,"content":42,"tags":[]}',
          'id': 'fail',
          'currentUser': vaultController.state.activeIdentity!.publicKey,
        });
        final failedRequest = requestController.state.requests.single;

        await requestController.approveRequest(failedRequest.id);
        await controller.completeApprovedSigningRequest(failedRequest.id);
        await requestController.acceptRequest(
          failedRequest.copyWith(
            id: 'next-pending',
            status: SigningRequestStatus.pending,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            requestControllerProvider.overrideWith((ref) => requestController),
          ],
        );
        addTearDown(container.dispose);

        expect(container.read(activeRequestProvider)?.id, 'next-pending');
      },
    );

    test('rejection calls gateway reject', () async {
      await controller.handleRawIntent(signEventRaw());
      final request = requestController.state.requests.single;

      await requestController.rejectRequest(request.id);
      await controller.rejectSigningRequest(request.id);

      expect(gateway.rejectedError, contains('rejected'));
      expect(gateway.rejectedToken, 'token-external-id');
      // NIP-55: a user rejection is RESULT_OK with `rejected`, not a failure.
      expect(gateway.rejectedFlagsByToken['token-external-id'], isTrue);
    });

    test('malformed intent calls gateway reject', () async {
      await controller.handleRawIntent({
        'requestToken': 'bad-token',
        'type': 'sign_event',
        'content': '{bad',
      });

      expect(gateway.rejectedError, isNotNull);
      expect(requestController.state.requests, isEmpty);
    });

    test('multiple sequential requests preserve id/result pairing', () async {
      await controller.handleRawIntent(signEventRaw(id: 'first'));
      final firstRequestId = controller.state.pendingSigningRequestId!;
      await requestController.approveRequest(firstRequestId);
      await controller.completeApprovedSigningRequest(firstRequestId);

      expect(gateway.completedToken, 'token-first');
      expect(gateway.completedExtras?['id'], 'first');
      final firstResult = gateway.completedExtras?['result'];
      expect(firstResult, isA<String>());

      await controller.handleRawIntent(signEventRaw(id: 'second'));
      final secondRequestId = controller.state.pendingSigningRequestId!;
      await requestController.approveRequest(secondRequestId);
      await controller.completeApprovedSigningRequest(secondRequestId);

      expect(gateway.completedToken, 'token-second');
      expect(gateway.completedExtras?['id'], 'second');
      expect(gateway.completedExtras?['result'], isA<String>());
      expect(gateway.completedExtras?['result'], isNot(firstResult));
    });

    test('concurrent intent is rejected as busy', () async {
      await controller.handleRawIntent(signEventRaw());
      await controller.handleRawIntent(signEventRaw(id: 'second'));

      expect(gateway.rejectedToken, 'token-second');
      expect(gateway.rejectedError, contains('already reviewing'));
      expect(gateway.rejectedFlagsByToken['token-second'], isFalse);
      expect(requestController.state.requests, hasLength(1));
    });

    test(
      'concurrent busy rejection does not poison first request result',
      () async {
        final isolatedGateway = FakeNip55Gateway();
        final isolatedController = Nip55Controller(
          gateway: isolatedGateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
        );

        await isolatedController.handleRawIntent(signEventRaw(id: 'first'));
        final firstRequestId =
            isolatedController.state.pendingSigningRequestId!;

        await isolatedController.handleRawIntent(signEventRaw(id: 'second'));
        expect(isolatedGateway.rejectedToken, 'token-second');

        await requestController.approveRequest(firstRequestId);
        await isolatedController.completeApprovedSigningRequest(firstRequestId);

        expect(isolatedGateway.completedToken, 'token-first');
        expect(isolatedGateway.completedExtras?['id'], 'first');
        expect(isolatedGateway.completedExtras?['event'], contains('"sig"'));
      },
    );

    test(
      'in-flight intent is rejected as busy before pending UI exists',
      () async {
        final slowStore = SlowNip55PermissionStore();
        final localGateway = FakeNip55Gateway();
        final localVaultService = VaultServiceImpl(FakeVaultStore());
        final localVaultController = VaultController(localVaultService);
        await localVaultController.createVault('1234');
        await localVaultController.importIdentity(
          '0000000000000000000000000000000000000000000000000000000000000001',
        );
        final localRequestController = RequestController(
          localVaultController,
          RealSignerService(localVaultService),
        );

        final slowController = Nip55Controller(
          gateway: localGateway,
          vaultController: localVaultController,
          vaultService: localVaultService,
          requestController: localRequestController,
          permissionStore: slowStore,
        );

        final firstRaw = {
          'requestToken': 'token-first',
          'type': 'sign_event',
          'content': '{"kind":1,"content":"first","tags":[]}',
          'id': 'first',
          'currentUser': localVaultController.state.activeIdentity!.publicKey,
        };
        final secondRaw = {
          'requestToken': 'token-second',
          'type': 'sign_event',
          'content': '{"kind":1,"content":"second","tags":[]}',
          'id': 'second',
          'currentUser': localVaultController.state.activeIdentity!.publicKey,
        };

        final first = slowController.handleRawIntent(firstRaw);

        // Since handleRawIntent is async but starts synchronously,
        // we check state immediately.
        expect(slowController.state.isLoading, isTrue);

        await slowController.handleRawIntent(secondRaw);

        expect(localGateway.rejectedToken, 'token-second');
        expect(localGateway.rejectedError, contains('already reviewing'));
        expect(localRequestController.state.requests, isEmpty);

        slowStore.allowListGrants.complete();
        await first;
        expect(localRequestController.state.requests, hasLength(1));
        expect(
          localRequestController.state.requests.single.id,
          isNot('second'),
        );
      },
    );

    test('get_public_key approval returns pubkey', () async {
      await controller.handleRawIntent({
        'requestToken': 'pk-token',
        'type': 'get_public_key',
        'permissions': '["sign_event"]',
        'sourceHint': 'com.example.app',
      });

      await controller.approvePublicKeyRequest();

      expect(
        gateway.completedExtras?['result'],
        vaultController.state.activeIdentity!.publicKey,
      );
      expect(gateway.completedToken, 'pk-token');
      expect(gateway.completedExtras?['package'], 'io.diogel.symudol');
    });

    test('get_public_key approve and remember persists grant', () async {
      final permissionStore = FakeNip55PermissionStore();
      final permissionController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        permissionStore: permissionStore,
      );

      await permissionController.handleRawIntent({
        'requestToken': 'pk-token',
        'type': 'get_public_key',
        'callingPackage': 'com.example.app',
        'callerCertificateSha256': 'AA:BB',
      });

      await permissionController.approvePublicKeyRequest(
        timeframe: ApprovalTimeframe.always,
      );

      expect(permissionStore.grants, hasLength(1));
      expect(permissionStore.grants.single.scope, isA<GetPublicKeyScope>());
      expect(
        permissionStore.grants.single.decision,
        PermissionDecision.allow,
      );
      expect(permissionStore.grants.single.expiresAt, isNull);
      expect(gateway.completedToken, 'pk-token');
    });

    group('Trusted apps sees grants remembered here (#99)', () {
      late FakeNip55PermissionStore permissionStore;
      late Nip55PermissionController trustedApps;

      setUp(() async {
        permissionStore = FakeNip55PermissionStore();
        trustedApps = Nip55PermissionController(store: permissionStore);
        // Trusted apps was opened once, while nothing was remembered.
        await trustedApps.load();
        expect(trustedApps.state.grants, isEmpty);
      });

      Nip55Controller remembering({Future<void> Function()? onGrantsChanged}) =>
          Nip55Controller(
            gateway: gateway,
            vaultController: vaultController,
            vaultService: vaultService,
            requestController: requestController,
            permissionStore: permissionStore,
            onGrantsChanged: onGrantsChanged ?? trustedApps.load,
          );

      test('a remembered sign_event shows without a restart', () async {
        final nip55 = remembering();
        await nip55.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await nip55.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(trustedApps.state.grants, hasLength(1));
        expect(trustedApps.state.grants.single.scope, isA<SignEventScope>());
      });

      test('a remembered get_public_key shows without a restart', () async {
        final nip55 = remembering();
        await nip55.handleRawIntent({
          'requestToken': 'pk-token',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        await nip55.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.always,
        );

        expect(trustedApps.state.grants, hasLength(1));
        expect(trustedApps.state.grants.single.scope, isA<GetPublicKeyScope>());
      });

      test('using a remembered grant updates its last use', () async {
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-1',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(1),
            decision: PermissionDecision.allow,
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        await trustedApps.load();
        expect(trustedApps.state.grants.single.lastUsedAt, isNull);
        final nip55 = remembering();

        await nip55.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(gateway.completedExtras?['event'], contains('"sig"'));
        expect(trustedApps.state.grants.single.lastUsedAt, isNotNull);
      });

      test('a failed refresh still answers the app', () async {
        final nip55 = remembering(
          onGrantsChanged: () async => throw StateError('screen gone'),
        );
        await nip55.handleRawIntent({
          'requestToken': 'pk-token',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        await nip55.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.always,
        );

        expect(gateway.completedToken, 'pk-token');
        expect(permissionStore.grants, hasLength(1));
      });
    });

    group('a broad sign_event is never remembered (#5)', () {
      Nip55Controller withStore(FakeNip55PermissionStore store) =>
          Nip55Controller(
            gateway: gateway,
            vaultController: vaultController,
            vaultService: vaultService,
            requestController: requestController,
            permissionStore: store,
          );

      for (final permissions in [
        'sign_event,sign_event:1',
        '[{"type":"sign_event"},{"type":"sign_event","kind":1}]',
      ]) {
        test(
          'connect-time permissions keep specific kinds only: $permissions',
          () async {
            final store = FakeNip55PermissionStore();
            final controller = withStore(store);
            await controller.handleRawIntent({
              'requestToken': 'pk-token',
              'type': 'get_public_key',
              'callingPackage': 'com.example.app',
              'callerCertificateSha256': 'AA:BB',
              'permissions': permissions,
            });

            await controller.approvePublicKeyRequest(
              timeframe: ApprovalTimeframe.always,
            );

            final signScopes = store.grants
                .map((grant) => grant.scope)
                .whereType<SignEventScope>()
                .toList();
            expect(signScopes.map((scope) => scope.kind), [1]);
            expect(store.grants.where((grant) => grant.scope.isBroad), isEmpty);
            expect(gateway.completedToken, 'pk-token');
          },
        );
      }

      test(
        'a signing request with no kind is rejected before review (#10)',
        () async {
          final store = FakeNip55PermissionStore();
          final controller = withStore(store);
          await controller.handleRawIntent({
            ...signEventRaw(),
            'content': '{"content":"hello","tags":[]}',
            'callingPackage': 'com.example.app',
            'callerCertificateSha256': 'AA:BB',
          });

          expect(requestController.state.requests, isEmpty);
          expect(controller.state.pendingSigningRequestId, isNull);
          expect(gateway.rejectedToken, 'token-external-id');
          expect(gateway.rejectedError, 'NIP-55 event kind is invalid');
          expect(store.grants, isEmpty);
        },
      );

      test('no timeframe is offered for a pending event with no kind (#10)', () {
        final controller = withStore(FakeNip55PermissionStore());
        Nip55IncomingRequest pending(String content) =>
            const Nip55IntentParser().parse({
              ...signEventRaw(),
              'content': content,
              'callingPackage': 'com.example.app',
              'callerCertificateSha256': 'AA:BB',
            });

        controller.state = controller.state.copyWith(
          pendingIncoming: pending('{"kind":1,"content":"hello","tags":[]}'),
          pendingSigningRequestId: 'request-1',
        );
        expect(
          controller.canSelectTimeframeForPendingSigningRequest('request-1'),
          isTrue,
        );

        for (final content in [
          '{"content":"hello","tags":[]}',
          '{"kind":"1","content":"hello","tags":[]}',
          '{"kind":1.5,"content":"hello","tags":[]}',
        ]) {
          controller.state = controller.state.copyWith(
            pendingIncoming: pending(content),
            pendingSigningRequestId: 'request-1',
          );
          expect(
            controller.canSelectTimeframeForPendingSigningRequest('request-1'),
            isFalse,
            reason: content,
          );
        }
      });

      test('a provider query for another account is not answered (#10)', () async {
        final store = FakeNip55PermissionStore();
        final controller = withStore(store);
        final identity = vaultController.state.activeIdentity!;
        await store.saveGrant(
          Nip55PermissionGrant(
            id: 'allow-kind-1',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(1),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 5, 1),
          ),
        );
        final query = {
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        };

        final other = await controller.handleProviderQuery({
          ...query,
          'currentUser':
              'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5',
        });

        expect(other, isNull);
        final same = await controller.handleProviderQuery(query);
        expect(same?['result'], isNotNull, reason: 'the active account is answered');
      });

      test('a broad rejection is still remembered', () async {
        final grant = Nip55PermissionGrant(
          id: 'g',
          identityPubkey: 'pk',
          packageName: 'com.example.app',
          scope: const SignEventScope(),
          decision: PermissionDecision.reject,
          createdAt: DateTime(2026),
        );
        expect(grant.isRememberable, isTrue);
        expect(
          Nip55PermissionGrant(
            id: 'g',
            identityPubkey: 'pk',
            packageName: 'com.example.app',
            scope: const SignEventScope(),
            decision: PermissionDecision.allow,
            createdAt: DateTime(2026),
          ).isRememberable,
          isFalse,
        );
      });
    });

    group('a request from an unknown caller is never remembered (#11)', () {
      for (final caller in <String, Map<String, Object?>>{
        'no calling package': {'intentPackage': 'io.diogel.symudol'},
        'Symudol as its own caller': {
          'callingPackage': 'io.diogel.symudol',
          'callerCertificateSha256': 'AA:BB',
        },
      }.entries) {
        test('${caller.key}: no timeframe, and approving saves nothing', () async {
          final store = FakeNip55PermissionStore();
          final controller = Nip55Controller(
            gateway: gateway,
            vaultController: vaultController,
            vaultService: vaultService,
            requestController: requestController,
            permissionStore: store,
          );
          final pubkey = vaultController.state.activeIdentity!.publicKey;

          await controller.handleRawIntent({
            'requestToken': 'pk-unknown',
            'type': 'get_public_key',
            ...caller.value,
          });
          expect(controller.canSelectTimeframeForPendingPublicKeyRequest(), isFalse);
          await controller.approvePublicKeyRequest(
            timeframe: ApprovalTimeframe.always,
          );

          await controller.handleRawIntent({
            'requestToken': 'msg-unknown',
            'type': 'sign_message',
            'content': 'hello',
            'currentUser': pubkey,
            ...caller.value,
          });
          expect(controller.canSelectTimeframeForPendingCryptoRequest(), isFalse);
          await controller.approveCryptoRequest(
            timeframe: ApprovalTimeframe.always,
          );

          await controller.handleRawIntent({
            ...signEventRaw(id: 'unknown'),
            ...caller.value,
          });
          final requestId = controller.state.pendingSigningRequestId!;
          expect(
            controller.canSelectTimeframeForPendingSigningRequest(requestId),
            isFalse,
          );
          await controller.approveSigningRequest(
            requestId,
            timeframe: ApprovalTimeframe.always,
          );

          expect(store.grants, isEmpty);
        });
      }
    });

    group('a rejection remembered for 8 hours expires (#5)', () {
      test('public key', () async {
        final store = FakeNip55PermissionStore();
        final controller = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: store,
        );
        await controller.handleRawIntent({
          'requestToken': 'pk-token',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final before = DateTime.now();

        await controller.rejectPublicKeyRequest(
          timeframe: ApprovalTimeframe.eightHours,
        );

        final expiresAt = store.grants.single.expiresAt;
        expect(store.grants.single.decision, PermissionDecision.reject);
        expect(expiresAt, isNotNull);
        expect(
          expiresAt!.isAfter(before.add(const Duration(hours: 7))),
          isTrue,
        );
        expect(
          expiresAt.isBefore(before.add(const Duration(hours: 9))),
          isTrue,
        );
      });

      test('signing', () async {
        final store = FakeNip55PermissionStore();
        final controller = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: store,
        );
        await controller.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;
        await requestController.rejectRequest(request.id);

        await controller.rejectSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.eightHours,
        );

        expect(store.grants.single.expiresAt, isNotNull);
      });

      test('"Always" still never expires', () async {
        final store = FakeNip55PermissionStore();
        final controller = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: store,
        );
        await controller.handleRawIntent({
          'requestToken': 'pk-token',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        await controller.rejectPublicKeyRequest(
          timeframe: ApprovalTimeframe.always,
        );

        expect(store.grants.single.expiresAt, isNull);
      });
    });

    test('get_public_key rejection completes as rejected', () async {
      await controller.handleRawIntent({
        'requestToken': 'pk-token',
        'type': 'get_public_key',
      });

      await controller.rejectPublicKeyRequest();

      expect(gateway.rejectedError, contains('rejected'));
      expect(gateway.rejectedToken, 'pk-token');
      expect(gateway.rejectedFlagsByToken['pk-token'], isTrue);
    });

    test('get_public_key with no identity fails safely', () async {
      final emptyVaultService = VaultServiceImpl(FakeVaultStore());
      final emptyVaultController = VaultController(emptyVaultService);
      await emptyVaultController.createVault('1234');
      final emptyRequestController = RequestController(
        emptyVaultController,
        RealSignerService(emptyVaultService),
      );
      final emptyGateway = FakeNip55Gateway();
      final emptyController = Nip55Controller(
        gateway: emptyGateway,
        vaultController: emptyVaultController,
        vaultService: emptyVaultService,
        requestController: emptyRequestController,
      );

      await emptyController.handleRawIntent({
        'requestToken': 'pk-token',
        'type': 'get_public_key',
      });

      expect(emptyGateway.rejectedError, contains('Select an identity'));
      expect(emptyController.state.pendingPublicKeyRequest, isNull);
    });

    test('get_public_key current_user mismatch rejects immediately', () async {
      await controller.handleRawIntent({
        'requestToken': 'pk-token-mismatch',
        'type': 'get_public_key',
        'currentUser': 'b' * 64,
      });

      expect(gateway.rejectedToken, 'pk-token-mismatch');
      expect(gateway.rejectedError, contains('does not match active identity'));
      expect(controller.state.pendingPublicKeyRequest, isNull);
    });

    test('nip44_encrypt can be manually approved', () async {
      final bob = NostrKeyPairs(
        private:
            '0000000000000000000000000000000000000000000000000000000000000002',
      );

      await controller.handleRawIntent({
        'requestToken': 'crypto-token',
        'type': 'nip44_encrypt',
        'content': 'hello encrypted world',
        'pubkey': bob.public,
        'currentUser': vaultController.state.activeIdentity!.publicKey,
      });

      expect(
        controller.state.pendingCryptoRequest?.method.wireName,
        'nip44_encrypt',
      );

      await controller.approveCryptoRequest();

      expect(gateway.completedToken, 'crypto-token');
      final ciphertext = gateway.completedExtras?['result'] as String?;
      expect(ciphertext, isNotNull);
      expect(
        const DartNostrCryptoService().nip44Decrypt(
          privateKeyHex: bob.private,
          peerPubkeyHex: vaultController.state.activeIdentity!.publicKey,
          ciphertext: ciphertext!,
        ),
        'hello encrypted world',
      );
      expect(controller.state.pendingCryptoRequest, isNull);
    });

    test('sign_message can be manually approved', () async {
      final identity = vaultController.state.activeIdentity!;
      await controller.handleRawIntent({
        'requestToken': 'sign-message-token',
        'type': 'sign_message',
        'content': 'hello message',
        'currentUser': identity.publicKey,
      });

      expect(
        controller.state.pendingCryptoRequest?.method,
        Nip55Method.signMessage,
      );

      await controller.approveCryptoRequest();

      final signature = gateway.completedExtras?['result'] as String?;
      final digest = crypto_hash.sha256
          .convert(utf8.encode('hello message'))
          .toString();
      expect(gateway.completedToken, 'sign-message-token');
      expect(signature, isNotNull);
      expect(
        NostrKeyPairs.verify(identity.publicKey, digest, signature!),
        isTrue,
      );
    });

    test(
      'sign_message of an event serialisation is rejected without review (#8)',
      () async {
        final identity = vaultController.state.activeIdentity!;
        await controller.handleRawIntent({
          'requestToken': 'sign-message-event-token',
          'type': 'sign_message',
          'content': '[0,"${identity.publicKey}",1700000000,1,[],"hi"]',
          'currentUser': identity.publicKey,
        });

        expect(controller.state.pendingCryptoRequest, isNull);
        expect(gateway.completedToken, isNull);
        expect(gateway.rejectedToken, 'sign-message-event-token');
        expect(gateway.rejectedError, refusedEventSerialisationMessage);
      },
    );

    group('review timeout (#9)', () {
      Nip55Controller timedController() => Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        reviewTimeout: const Duration(milliseconds: 50),
      );

      Future<void> openReview(Nip55Controller controller) =>
          controller.handleRawIntent({
            'requestToken': 'review-token',
            'type': 'sign_message',
            'content': 'hello message',
            'currentUser': vaultController.state.activeIdentity!.publicKey,
          });

      test('an abandoned review is rejected when it times out', () async {
        final controller = timedController();
        await openReview(controller);
        expect(controller.state.pendingCryptoRequest, isNotNull);
        expect(controller.pendingReviewExpiresAt, isNotNull);

        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(gateway.rejectedToken, 'review-token');
        expect(
          gateway.rejectedError,
          'NIP-55 request timed out waiting for review',
        );
        expect(gateway.rejectedFlagsByToken['review-token'], isFalse);
        expect(controller.state.hasPendingExternalRequest, isFalse);
        expect(controller.pendingReviewExpiresAt, isNull);
      });

      test('a settled review is not timed out', () async {
        final controller = timedController();
        await openReview(controller);

        await controller.approveCryptoRequest();
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(gateway.completedToken, 'review-token');
        expect(gateway.rejectedToken, isNull);
        expect(controller.pendingReviewExpiresAt, isNull);
      });

      test('a signing review that times out is dismissed', () async {
        final controller = timedController();
        await controller.handleRawIntent({
          'requestToken': 'sign-review-token',
          'type': 'sign_event',
          'content': '{"kind":1,"content":"hello","tags":[]}',
          'currentUser': vaultController.state.activeIdentity!.publicKey,
        });
        final requestId = controller.state.pendingSigningRequestId;
        expect(requestId, isNotNull);

        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(gateway.rejectedToken, 'sign-review-token');
        expect(
          requestController.state.requests
              .singleWhere((r) => r.id == requestId)
              .status,
          SigningRequestStatus.rejected,
        );
      });
    });

    test('peer-scoped decrypt requests can be remembered', () async {
      final bob = NostrKeyPairs(
        private:
            '0000000000000000000000000000000000000000000000000000000000000002',
      );
      final ciphertext = const DartNostrCryptoService().nip44Encrypt(
        privateKeyHex: bob.private,
        peerPubkeyHex: vaultController.state.activeIdentity!.publicKey,
        plaintext: 'secret',
      );

      final permissionStore = FakeNip55PermissionStore();
      final permissionController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        permissionStore: permissionStore,
      );

      await permissionController.handleRawIntent({
        'requestToken': 'decrypt-token',
        'type': 'nip44_decrypt',
        'content': ciphertext,
        'pubkey': bob.public,
        'currentUser': vaultController.state.activeIdentity!.publicKey,
        'callingPackage': 'com.example.app',
        'callerCertificateSha256': 'AA:BB',
      });

      expect(permissionController.canRememberPendingCryptoRequest(), isTrue);

      await permissionController.approveCryptoRequest(
        timeframe: ApprovalTimeframe.always,
      );

      expect(gateway.completedExtras?['result'], 'secret');
      expect(permissionStore.grants.single.scope, isA<Nip44DecryptScope>());
    });

    group('a decrypt of the account\'s own data (GHSA-3626-rh3h-mqfg)', () {
      const selfPrivate =
          '0000000000000000000000000000000000000000000000000000000000000001';
      final bob = NostrKeyPairs(
        private:
            '0000000000000000000000000000000000000000000000000000000000000002',
      );

      Nip55PermissionGrant decryptGrant(
        PermissionScope scope, {
        PermissionDecision decision = PermissionDecision.allow,
      }) => Nip55PermissionGrant(
        id: 'grant-${scope.runtimeType}-${decision.name}',
        identityPubkey: vaultController.state.activeIdentity!.publicKey,
        packageName: 'com.example.app',
        certificateSha256: 'AA:BB',
        scope: scope,
        decision: decision,
        createdAt: DateTime.now(),
      );

      Nip55Controller withStore(FakeNip55PermissionStore store) =>
          Nip55Controller(
            gateway: gateway,
            vaultController: vaultController,
            vaultService: vaultService,
            requestController: requestController,
            permissionStore: store,
          );

      Map<String, Object?> decryptRaw({
        required String type,
        required String ciphertext,
        required String peer,
        String token = 'self-decrypt-token',
        String transport = 'intent',
      }) => {
        'requestToken': token,
        'type': type,
        'content': ciphertext,
        'pubkey': peer,
        'currentUser': vaultController.state.activeIdentity!.publicKey,
        'callingPackage': 'com.example.app',
        'callerCertificateSha256': 'AA:BB',
        if (transport != 'intent') 'transport': transport,
      };

      String selfNip44(String plaintext) =>
          const DartNostrCryptoService().nip44Encrypt(
            privateKeyHex: selfPrivate,
            peerPubkeyHex: vaultController.state.activeIdentity!.publicKey,
            plaintext: plaintext,
          );

      String selfNip04(String plaintext) =>
          const DartNostrCryptoService().nip04Encrypt(
            privateKeyHex: selfPrivate,
            peerPubkeyHex: vaultController.state.activeIdentity!.publicKey,
            plaintext: plaintext,
          );

      for (final (type, scope, encrypt) in [
        (
          'nip44_decrypt',
          const Nip44DecryptScope(null) as PermissionScope,
          selfNip44,
        ),
        (
          'nip04_decrypt',
          const Nip04DecryptScope(null) as PermissionScope,
          selfNip04,
        ),
      ]) {
        test('$type: a remembered decrypt grant does not answer it', () async {
          final store = FakeNip55PermissionStore()
            ..grants.add(decryptGrant(scope));
          final c = withStore(store);
          final self = vaultController.state.activeIdentity!.publicKey;

          await c.handleRawIntent(
            decryptRaw(type: type, ciphertext: encrypt('backup'), peer: self),
          );

          expect(gateway.completedExtras, isNull);
          expect(c.state.pendingCryptoRequest?.method.wireName, type);
          expect(c.canRememberPendingCryptoRequest(), isFalse);
        });

        test('$type: the ContentProvider gives no answer', () async {
          final store = FakeNip55PermissionStore()
            ..grants.add(decryptGrant(scope));
          final c = withStore(store);
          final self = vaultController.state.activeIdentity!.publicKey;

          final result = await c.handleProviderQuery(
            decryptRaw(
              type: type,
              ciphertext: encrypt('backup'),
              peer: self,
              transport: 'content_provider',
            ),
          );

          expect(result, isNull);
        });

        test('$type: a remembered reject still answers it', () async {
          final store = FakeNip55PermissionStore()
            ..grants.addAll([
              decryptGrant(scope, decision: PermissionDecision.reject),
              decryptGrant(scope),
            ]);
          final c = withStore(store);
          final self = vaultController.state.activeIdentity!.publicKey;

          final result = await c.handleProviderQuery(
            decryptRaw(
              type: type,
              ciphertext: encrypt('backup'),
              peer: self,
              transport: 'content_provider',
            ),
          );

          expect(result?['rejected'], isNotNull);
        });

        test('$type: the same grant still answers another peer', () async {
          final store = FakeNip55PermissionStore()
            ..grants.add(decryptGrant(scope));
          final c = withStore(store);
          final self = vaultController.state.activeIdentity!.publicKey;
          final ciphertext = type == 'nip44_decrypt'
              ? const DartNostrCryptoService().nip44Encrypt(
                  privateKeyHex: bob.private,
                  peerPubkeyHex: self,
                  plaintext: 'dm',
                )
              : const DartNostrCryptoService().nip04Encrypt(
                  privateKeyHex: bob.private,
                  peerPubkeyHex: self,
                  plaintext: 'dm',
                );

          final result = await c.handleProviderQuery(
            decryptRaw(
              type: type,
              ciphertext: ciphertext,
              peer: bob.public,
              transport: 'content_provider',
            ),
          );

          expect(result?['result'], 'dm');
        });
      }

      // The caller builds the zap event, so it could wrap self-encrypted data
      // (GHSA-m88f-hm7g-65wr). Any of these grants covers a zap.
      for (final scope in <PermissionScope>[
        const Nip04DecryptScope(null),
        const Nip44DecryptScope(null),
        const DecryptZapEventScope(),
      ]) {
        for (final transport in ['content_provider', 'intent']) {
          test('a zap does not read it: ${scope.wire}, $transport', () async {
            final c = withStore(
              FakeNip55PermissionStore()..grants.add(decryptGrant(scope)),
            );
            final self = vaultController.state.activeIdentity!.publicKey;
            final raw = {
              'requestToken': 'zap',
              'type': 'decrypt_zap_event',
              'content': jsonEncode({
                'kind': 9734,
                'pubkey': self,
                'tags': <Object?>[],
                'content': selfNip44('wallet backup'),
              }),
              'currentUser': self,
              'callingPackage': 'com.example.app',
              'callerCertificateSha256': 'AA:BB',
              'transport': transport,
            };

            if (transport == 'intent') {
              await c.handleRawIntent(raw);
              expect(gateway.completedExtras, isNull);
              expect(gateway.rejectedTokens, ['zap']);
            } else {
              // The error reaches the provider as no answer, so the client
              // falls back to the intent, which is refused too.
              await expectLater(
                c.handleProviderQuery(raw),
                throwsA(isA<VaultSigningException>()),
              );
            }
          });
        }
      }

      test('a refused zap that waited for the unlock ends the request', () async {
        final c = withStore(
          FakeNip55PermissionStore()
            ..grants.add(decryptGrant(const Nip44DecryptScope(null))),
        );
        final self = vaultController.state.activeIdentity!.publicKey;
        final content = selfNip44('wallet backup');
        await vaultController.lock();
        await c.handleRawIntent({
          'requestToken': 'zap-waiting',
          'type': 'decrypt_zap_event',
          'content': jsonEncode({
            'kind': 9734,
            'pubkey': self,
            'tags': <Object?>[],
            'content': content,
          }),
          'currentUser': self,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'transport': 'intent',
        });
        expect(c.state.isWaitingForUnlock, isTrue);

        await vaultController.unlock('1234');
        await c.resumePendingAfterUnlock();

        expect(c.state.hasPendingExternalRequest, isFalse);
        expect(gateway.completedExtras, isNull);
        expect(gateway.rejectedTokens, ['zap-waiting']);
      });

      test('approving with a timeframe answers once and saves no grant', () async {
        final store = FakeNip55PermissionStore();
        final c = withStore(store);
        final self = vaultController.state.activeIdentity!.publicKey;

        await c.handleRawIntent(
          decryptRaw(
            type: 'nip44_decrypt',
            ciphertext: selfNip44('first'),
            peer: self,
          ),
        );
        await c.approveCryptoRequest(timeframe: ApprovalTimeframe.always);

        expect(gateway.completedExtras?['result'], 'first');
        expect(store.grants, isEmpty);

        gateway.completedExtras = null;
        await c.handleRawIntent(
          decryptRaw(
            type: 'nip44_decrypt',
            ciphertext: selfNip44('second'),
            peer: self,
            token: 'self-decrypt-token-2',
          ),
        );

        expect(gateway.completedExtras, isNull);
        expect(c.state.pendingCryptoRequest, isNotNull);
      });

      test('rejecting with a timeframe saves no grant', () async {
        final store = FakeNip55PermissionStore();
        final c = withStore(store);
        final self = vaultController.state.activeIdentity!.publicKey;

        await c.handleRawIntent(
          decryptRaw(
            type: 'nip04_decrypt',
            ciphertext: selfNip04('x'),
            peer: self,
          ),
        );
        await c.rejectCryptoRequest(timeframe: ApprovalTimeframe.always);

        expect(gateway.rejectedToken, 'self-decrypt-token');
        expect(store.grants, isEmpty);
      });

      test('encrypt to self is unchanged', () async {
        final store = FakeNip55PermissionStore();
        final c = withStore(store);
        final self = vaultController.state.activeIdentity!.publicKey;

        await c.handleRawIntent({
          'requestToken': 'self-encrypt-token',
          'type': 'nip44_encrypt',
          'content': 'note to self',
          'pubkey': self,
          'currentUser': self,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(c.canRememberPendingCryptoRequest(), isTrue);
      });
    });

    test(
      'remembered peer-scoped decrypt grant works through provider',
      () async {
        final bob = NostrKeyPairs(
          private:
              '0000000000000000000000000000000000000000000000000000000000000002',
        );
        final ciphertext = const DartNostrCryptoService().nip04Encrypt(
          privateKeyHex: bob.private,
          peerPubkeyHex: vaultController.state.activeIdentity!.publicKey,
          plaintext: 'secret nip04',
        );
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-nip04-decrypt',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: Nip04DecryptScope(bob.public),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        final result = await permissionController.handleProviderQuery({
          'requestToken': 'provider-decrypt-token',
          'type': 'nip04_decrypt',
          'content': ciphertext,
          'pubkey': bob.public,
          'currentUser': vaultController.state.activeIdentity!.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'transport': 'content_provider',
        });

        expect(result?['result'], 'secret nip04');
      },
    );

    test('decrypt_zap_event requests can be remembered', () async {
      final bob = NostrKeyPairs(
        private:
            '0000000000000000000000000000000000000000000000000000000000000002',
      );
      final identity = vaultController.state.activeIdentity!;
      // NIP-57 zap receipt: legacy format has NIP-44 ciphertext in the
      // event content field, signed by the zapper's pubkey.
      final ciphertext = const DartNostrCryptoService().nip44Encrypt(
        privateKeyHex: bob.private,
        peerPubkeyHex: identity.publicKey,
        plaintext: 'zap-content',
      );
      final zapEventJson = jsonEncode({
        'kind': 9734,
        'pubkey': bob.public,
        'content': ciphertext,
        'tags': [
          ['p', identity.publicKey],
        ],
        'created_at': 1700000000,
      });

      final permissionStore = FakeNip55PermissionStore();
      final permissionController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        permissionStore: permissionStore,
      );

      await permissionController.handleRawIntent({
        'requestToken': 'zap-token',
        'type': 'decrypt_zap_event',
        'content': zapEventJson,
        'currentUser': identity.publicKey,
        'callingPackage': 'com.example.app',
        'callerCertificateSha256': 'AA:BB',
      });

      expect(permissionController.canRememberPendingCryptoRequest(), isTrue);

      await permissionController.approveCryptoRequest(
        timeframe: ApprovalTimeframe.always,
      );

      expect(gateway.completedExtras?['result'], isNotNull);
      expect(
        permissionStore.grants.single.scope,
        isA<DecryptZapEventScope>(),
      );
    });

    test(
      'remembered decrypt_zap_event grant works through provider',
      () async {
        final bob = NostrKeyPairs(
          private:
              '0000000000000000000000000000000000000000000000000000000000000002',
        );
        final identity = vaultController.state.activeIdentity!;
        final ciphertext = const DartNostrCryptoService().nip44Encrypt(
          privateKeyHex: bob.private,
          peerPubkeyHex: identity.publicKey,
          plaintext: 'zap-from-provider',
        );
        final zapEventJson = jsonEncode({
          'kind': 9734,
          'pubkey': bob.public,
          'content': ciphertext,
          'tags': [
            ['p', identity.publicKey],
          ],
          'created_at': 1700000000,
        });
        final permissionStore = FakeNip55PermissionStore();
        // Pre-existing decrypt_zap_event grant.
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-zap-decrypt',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const DecryptZapEventScope(),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        final result = await permissionController.handleProviderQuery({
          'requestToken': 'provider-zap-token',
          'type': 'decrypt_zap_event',
          'content': zapEventJson,
          'currentUser': identity.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'transport': 'content_provider',
        });

        expect(result?['result'], isNotNull);
      },
    );

    test(
      'remembered nip04_decrypt grant satisfies decrypt_zap_event through provider',
      () async {
        final bob = NostrKeyPairs(
          private:
              '0000000000000000000000000000000000000000000000000000000000000002',
        );
        final identity = vaultController.state.activeIdentity!;
        final ciphertext = const DartNostrCryptoService().nip44Encrypt(
          privateKeyHex: bob.private,
          peerPubkeyHex: identity.publicKey,
          plaintext: 'cross-scope-zap',
        );
        final zapEventJson = jsonEncode({
          'kind': 9734,
          'pubkey': bob.public,
          'content': ciphertext,
          'tags': [
            ['p', identity.publicKey],
          ],
          'created_at': 1700000000,
        });
        final permissionStore = FakeNip55PermissionStore();
        // Pre-existing nip04_decrypt grant (no specific peer — wildcard).
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'grant-nip04-decrypt-wildcard',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const Nip04DecryptScope(null),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        final result = await permissionController.handleProviderQuery({
          'requestToken': 'provider-cross-scope-zap',
          'type': 'decrypt_zap_event',
          'content': zapEventJson,
          'currentUser': identity.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'transport': 'content_provider',
        });

        expect(result?['result'], isNotNull);
      },
    );

    test(
      'crypto approval failure rejects caller instead of escaping',
      () async {
        await controller.handleRawIntent({
          'requestToken': 'bad-nip04-token',
          'type': 'nip04_decrypt',
          'content': 'ciphertext-without-iv',
          'pubkey': 'b' * 64,
          'currentUser': vaultController.state.activeIdentity!.publicKey,
        });

        await controller.approveCryptoRequest();

        expect(gateway.rejectedToken, 'bad-nip04-token');
        expect(gateway.rejectedError, 'Unable to complete NIP-55 operation');
        expect(controller.state.pendingCryptoRequest, isNull);
      },
    );

    test(
      'provider sign_event defers to foreground without a remembered grant',
      () async {
        final result = await controller.handleProviderQuery(signEventRaw());

        expect(result, isNull);
        expect(requestController.state.requests, isEmpty);
      },
    );

    test(
      'provider get_public_key current_user mismatch defers to foreground',
      () async {
        final result = await controller.handleProviderQuery({
          'requestToken': 'provider-pk-mismatch',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'currentUser': 'b' * 64,
          'transport': 'content_provider',
        });

        expect(result, isNull);
      },
    );

    test(
      'provider sign_event returns signed event for a remembered grant',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final providerController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );
        final identity = vaultController.state.activeIdentity!;
        await permissionStore.saveGrant(
          Nip55PermissionGrant(
            id: 'allow-sign-1',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(1),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 5, 1),
          ),
        );

        final result = await providerController.handleProviderQuery({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(result, isNotNull);
        expect(result?['result'], isA<String>());
        expect(result?['event'], isA<String>());
        expect(requestController.state.requests, isEmpty);
        // The ContentProvider passes background signing here (#12): the signature verifies.
        final event = jsonDecode(result!['event']! as String) as Map<String, Object?>;
        expect(event['sig'], result['result']);
        expect(
          const DartNostrCryptoService().verifySignedEvent(
            SignedNostrEvent(
              id: event['id']! as String,
              pubkey: event['pubkey']! as String,
              createdAt: event['created_at']! as int,
              kind: event['kind']! as int,
              tags: [
                for (final tag in event['tags']! as List<Object?>)
                  [for (final value in tag! as List<Object?>) value! as String],
              ],
              content: event['content']! as String,
              sig: event['sig']! as String,
            ),
          ),
          isTrue,
        );
      },
    );

    test(
      'provider sign_event never returns a signature that fails verification (#12)',
      () async {
        final forgingVaultService = VaultServiceImpl(
          FakeVaultStore(),
          cryptoService: const _ForgingCryptoService(),
        );
        final forgingVaultController = VaultController(forgingVaultService);
        await forgingVaultController.createVault('1234');
        await forgingVaultController.importIdentity(
          '0000000000000000000000000000000000000000000000000000000000000001',
          displayName: 'User',
        );
        final permissionStore = FakeNip55PermissionStore();
        final providerController = Nip55Controller(
          gateway: gateway,
          vaultController: forgingVaultController,
          vaultService: forgingVaultService,
          requestController: RequestController(
            forgingVaultController,
            RealSignerService(forgingVaultService),
          ),
          permissionStore: permissionStore,
        );
        final identity = forgingVaultController.state.activeIdentity!;
        await permissionStore.saveGrant(
          Nip55PermissionGrant(
            id: 'allow-sign-1',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(1),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 5, 1),
          ),
        );

        // An error reaches the ContentProvider as no answer: the client falls back to the
        // intent, and no signature is returned.
        await expectLater(
          providerController.handleProviderQuery({
            ...signEventRaw(),
            'currentUser': identity.publicKey,
            'callingPackage': 'com.example.app',
            'callerCertificateSha256': 'AA:BB',
          }),
          throwsA(isA<VaultSigningException>()),
        );
      },
    );

    test(
      'provider nip44_encrypt returns result for a remembered grant',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final providerController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );
        final identity = vaultController.state.activeIdentity!;
        final bob = NostrKeyPairs(
          private:
              '0000000000000000000000000000000000000000000000000000000000000002',
        );
        await permissionStore.saveGrant(
          Nip55PermissionGrant(
            id: 'allow-nip44-1',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const Nip44EncryptScope(),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 5, 1),
          ),
        );

        final result = await providerController.handleProviderQuery({
          'requestToken': 'provider-token',
          'type': 'nip44_encrypt',
          'content': 'hello provider',
          'pubkey': bob.public,
          'currentUser': identity.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(result?['result'], isA<String>());
        expect(
          const DartNostrCryptoService().nip44Decrypt(
            privateKeyHex: bob.private,
            peerPubkeyHex: identity.publicKey,
            ciphertext: result!['result']! as String,
          ),
          'hello provider',
        );
      },
    );

    test(
      'provider sign_message returns signature for a remembered grant',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final providerController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );
        final identity = vaultController.state.activeIdentity!;
        await permissionStore.saveGrant(
          Nip55PermissionGrant(
            id: 'allow-sign-message-1',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignMessageScope(),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 5, 1),
          ),
        );

        final result = await providerController.handleProviderQuery({
          'requestToken': 'provider-sign-message-token',
          'type': 'sign_message',
          'content': 'provider message',
          'currentUser': identity.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        final digest = crypto_hash.sha256
            .convert(utf8.encode('provider message'))
            .toString();
        final signature = result?['result'] as String?;
        expect(signature, isNotNull);
        expect(
          NostrKeyPairs.verify(identity.publicKey, digest, signature!),
          isTrue,
        );
      },
    );

    test(
      'provider sign_message of an event serialisation is rejected (#8)',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final providerController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );
        final identity = vaultController.state.activeIdentity!;
        await permissionStore.saveGrant(
          Nip55PermissionGrant(
            id: 'allow-sign-message-1',
            identityPubkey: identity.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignMessageScope(),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 5, 1),
          ),
        );

        final result = await providerController.handleProviderQuery({
          'requestToken': 'provider-sign-message-event-token',
          'type': 'sign_message',
          'content': '[0,"${identity.publicKey}",1700000000,1,[],"hi"]',
          'currentUser': identity.publicKey,
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        expect(result, {'rejected': refusedEventSerialisationMessage});
      },
    );

    test('a request held for unlock asks to unlock Symudol (#38)', () async {
      final activePubkey = vaultController.state.activeIdentity!.publicKey;
      await vaultController.lock();

      await controller.handleRawIntent({
        'requestToken': 'token-unlock-wording',
        'type': 'sign_message',
        'content': 'hello',
        'currentUser': activePubkey,
      });

      // The wording and the check that recognises it share one prefix.
      expect(controller.state.failure?.message, startsWith('Unlock Symudol'));
      expect(controller.state.isWaitingForUnlock, isTrue);
      expect(gateway.rejectedError, isNull);
    });

    test('locked vault keeps request pending until unlock', () async {
      final activePubkey = vaultController.state.activeIdentity!.publicKey;
      await vaultController.lock();

      await controller.handleRawIntent({
        'requestToken': 'token-locked',
        'type': 'sign_event',
        'content': '{"kind":1,"content":"hello","tags":[]}',
        'id': 'locked',
        'currentUser': activePubkey,
        'sourceHint': 'com.example.app',
      });

      expect(gateway.rejectedError, isNull);
      expect(controller.state.isWaitingForUnlock, isTrue);

      await vaultController.unlock('1234');
      await controller.resumePendingAfterUnlock();

      expect(requestController.state.requests, hasLength(1));
      expect(controller.state.pendingSigningRequestId, isNotNull);
    });

    test('locked pending request can be cancelled', () async {
      final activePubkey = vaultController.state.activeIdentity!.publicKey;
      await vaultController.lock();

      await controller.handleRawIntent({
        'requestToken': 'token-cancel',
        'type': 'sign_event',
        'content': '{"kind":1,"content":"hello","tags":[]}',
        'id': 'cancel',
        'currentUser': activePubkey,
      });

      await controller.cancelPendingExternalRequest();

      expect(gateway.rejectedToken, 'token-cancel');
      expect(gateway.rejectedError, contains('cancelled'));
      expect(gateway.rejectedFlagsByToken['token-cancel'], isTrue);
      expect(controller.state.pendingIncoming, isNull);
    });

    test(
      'a cancel the client cannot receive still ends the request (#104)',
      () async {
        await vaultController.lock();
        await controller.handleRawIntent({
          'requestToken': 'token-cancel-fails',
          'type': 'sign_message',
          'content': 'hello',
        });
        gateway.throwOnReject = true;

        await expectLater(
          controller.cancelPendingExternalRequest(),
          throwsA(isA<StateError>()),
        );

        expect(gateway.rejectedTokens, ['token-cancel-fails']);
        expect(controller.state.pendingIncoming, isNull);
        expect(controller.state.hasPendingExternalRequest, isFalse);
      },
    );

    // -------------------------------------------------------------------------
    // Timeframe-based approval tests
    // -------------------------------------------------------------------------

    test(
      'justOnce leaves no grant in the store',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await permissionController.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.justOnce,
        );

        expect(permissionStore.grants, isEmpty);
        expect(gateway.completedExtras?['event'], contains('"sig"'));
      },
    );

    test(
      'eightHours stores grant with expiresAt approximately now + 8h',
      () async {
        final now = DateTime.utc(2026, 6, 1, 12);
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
          now: () => now,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await permissionController.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.eightHours,
        );

        expect(permissionStore.grants, hasLength(1));
        final grant = permissionStore.grants.single;
        expect(grant.expiresAt, isNotNull);
        expect(
          grant.expiresAt!.difference(now).inMinutes,
          closeTo(480, 1),
        );
        expect(gateway.completedExtras?['event'], contains('"sig"'));
      },
    );

    test(
      'always stores grant with null expiresAt',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
        final request = requestController.state.requests.single;

        await permissionController.approveSigningRequest(
          request.id,
          timeframe: ApprovalTimeframe.always,
        );

        expect(permissionStore.grants, hasLength(1));
        expect(permissionStore.grants.single.expiresAt, isNull);
      },
    );

    test(
      'non-expired saved grant auto-approves',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'saved-grant',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const GetPublicKeyScope(),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
            expiresAt: DateTime.now().add(const Duration(hours: 8)),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'pk-auto',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        // The remembered grant alone is enough.
        expect(gateway.completedToken, 'pk-auto');
        expect(permissionController.state.pendingPublicKeyRequest, isNull);
      },
    );

    test(
      'expired 8-hour grant does not auto-approve',
      () async {
        final past = DateTime.utc(2026, 6, 1, 3);
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'expired-grant',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(1),
            decision: PermissionDecision.allow,
            createdAt: DateTime.utc(2026, 6, 1),
            // Saved 9 hours ago, already expired.
            expiresAt: past,
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        // Expired grant — must show review UI.
        expect(gateway.completedExtras, isNull);
        expect(permissionController.state.pendingSigningRequestId, isNotNull);
      },
    );

    test(
      'a broad sign_event (null kind) allow still goes to review',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        permissionStore.grants.add(
          Nip55PermissionGrant(
            id: 'broad-grant',
            identityPubkey: vaultController.state.activeIdentity!.publicKey,
            packageName: 'com.example.app',
            certificateSha256: 'AA:BB',
            scope: const SignEventScope(null),
            decision: PermissionDecision.allow,
            createdAt: DateTime.now(),
          ),
        );
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          ...signEventRaw(),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });

        // A broad allow is never used, even if one got into the store (#5).
        expect(gateway.completedExtras, isNull);
        expect(permissionController.state.pendingSigningRequestId, isNotNull);
      },
    );

    // ── Connect-time permission persistence ────────────────────────────

    test(
      'remembered get_public_key approval saves requested sign_event and crypto grants',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'token-connect',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'permissions':
              '[{"type":"sign_event","kind":1},{"type":"sign_event","kind":4},'
              '{"type":"sign_event","kind":22242},'
              '{"type":"nip04_encrypt"},{"type":"nip04_decrypt"},'
              '{"type":"nip44_encrypt"},{"type":"nip44_decrypt"},'
              '{"type":"decrypt_zap_event"}]',
        });

        await permissionController.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.eightHours,
        );

        // One get_public_key grant + 8 connect-time permission grants
        expect(permissionStore.grants.length, greaterThanOrEqualTo(9));

        final scopes = permissionStore.grants.map((g) => g.scope).toList();
        expect(scopes.whereType<GetPublicKeyScope>(), hasLength(1));
        expect(scopes.whereType<SignEventScope>().map((s) => s.kind),
            containsAll(<int>[1, 4, 22242]));
        expect(scopes.whereType<Nip04EncryptScope>(), hasLength(1));
        expect(scopes.whereType<Nip04DecryptScope>(), hasLength(1));
        expect(scopes.whereType<Nip44EncryptScope>(), hasLength(1));
        expect(scopes.whereType<Nip44DecryptScope>(), hasLength(1));
        expect(scopes.whereType<DecryptZapEventScope>(), hasLength(1));

        // All grants must have the same expiry window (eightHours)
        final nonExpiring = permissionStore.grants.where((g) => g.expiresAt == null);
        expect(nonExpiring, isEmpty);
      },
    );

    test(
      'remembered get_public_key with justOnce does not save connect-time grants',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'token-connect-once',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'permissions': '[{"type":"sign_event","kind":1}]',
        });

        await permissionController.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.justOnce,
        );

        expect(permissionStore.grants, isEmpty);
      },
    );

    test(
      'connect-time grants have same expiry and package as get_public_key grant',
      () async {
        final fixedNow = DateTime.utc(2026, 7, 1, 12);
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
          now: () => fixedNow,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'token-expiry',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'permissions': '[{"type":"sign_event","kind":1},{"type":"nip44_decrypt"}]',
        });

        await permissionController.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.eightHours,
        );

        final expectedExpiry = fixedNow.add(const Duration(hours: 8));
        for (final grant in permissionStore.grants) {
          expect(grant.packageName, 'com.example.app');
          expect(grant.certificateSha256, 'AA:BB');
          expect(grant.expiresAt, expectedExpiry);
        }
      },
    );

    test(
      'connect-time permissions with ping are silently ignored',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'token-ping',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'permissions': 'ping get_public_key',
        });

        await permissionController.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.always,
        );

        // Only get_public_key is saved; ping is stateless and ignored
        expect(permissionStore.grants, hasLength(1));
        expect(permissionStore.grants.single.scope, isA<GetPublicKeyScope>());
      },
    );

    test(
      'connect-time unsupported permissions produce no grant and no crash',
      () async {
        final permissionStore = FakeNip55PermissionStore();
        final permissionController = Nip55Controller(
          gateway: gateway,
          vaultController: vaultController,
          vaultService: vaultService,
          requestController: requestController,
          permissionStore: permissionStore,
        );

        await permissionController.handleRawIntent({
          'requestToken': 'token-unknown',
          'type': 'get_public_key',
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
          'permissions': 'unknown_token get_public_key',
        });

        await permissionController.approvePublicKeyRequest(
          timeframe: ApprovalTimeframe.always,
        );

        // unknown_token is not saved; get_public_key is
        final scopes = permissionStore.grants.map((g) => g.scope).toList();
        expect(scopes.whereType<GetPublicKeyScope>(), hasLength(1));
        expect(scopes.whereType<UnsupportedScope>(), isEmpty);
      },
    );

    test('locked pending request times out', () async {
      final activePubkey = vaultController.state.activeIdentity!.publicKey;
      await vaultController.lock();
      final timeoutGateway = FakeNip55Gateway();
      final timeoutController = Nip55Controller(
        gateway: timeoutGateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        pendingUnlockTimeout: const Duration(milliseconds: 1),
      );

      await timeoutController.handleRawIntent({
        'requestToken': 'token-timeout',
        'type': 'sign_event',
        'content': '{"kind":1,"content":"hello","tags":[]}',
        'id': 'timeout',
        'currentUser': activePubkey,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(timeoutGateway.rejectedToken, 'token-timeout');
      expect(timeoutGateway.rejectedError, contains('timed out'));
      expect(timeoutController.state.pendingIncoming, isNull);
      timeoutController.dispose();
    });
  });

  group('native key sync (#13)', () {
    late _GatedVaultService gatedService;
    late VaultController gatedVaultController;
    late _MirrorNativeSync mirror;
    late Nip55Controller syncController;

    setUp(() async {
      gatedService = _GatedVaultService(FakeVaultStore());
      gatedVaultController = VaultController(gatedService);
      await gatedVaultController.createVault('1234');
      await gatedVaultController.importIdentity(
        '0000000000000000000000000000000000000000000000000000000000000001',
      );
      mirror = _MirrorNativeSync();
      syncController = Nip55Controller(
        gateway: FakeNip55Gateway(),
        vaultController: gatedVaultController,
        vaultService: gatedService,
        requestController: RequestController(
          gatedVaultController,
          RealSignerService(gatedService),
        ),
        nativeSync: mirror,
      );
      await pumpEventQueue();
    });

    tearDown(() => syncController.dispose());

    test('an unlocked vault puts its key in the native mirror', () {
      expect(
        mirror.publicKey,
        gatedVaultController.state.activeIdentity!.publicKey,
      );
    });

    test('locking clears the native mirror', () async {
      await gatedVaultController.lock();
      await pumpEventQueue();

      expect(mirror.publicKey, isNull);
    });

    test(
      'a lock that follows unlock immediately leaves no key in the mirror',
      () async {
        await gatedVaultController.lock();
        await pumpEventQueue();

        // The unlock's key has been decrypted (an isolate holds its own copy
        // of the DEK) but not yet handed back when the lock lands.
        final decrypting = Completer<void>();
        gatedService.gate = decrypting;
        await gatedVaultController.unlock('1234');
        await pumpEventQueue();
        await gatedVaultController.lock();
        await pumpEventQueue();
        final keysSetBeforeRelease = mirror.keysSet;
        decrypting.complete();
        await pumpEventQueue();

        expect(mirror.publicKey, isNull);
        // Not even briefly: the stale key is never handed to native.
        expect(mirror.keysSet, keysSetBeforeRelease);
      },
    );

    test('an unlock after a lock puts the key back', () async {
      await gatedVaultController.lock();
      await gatedVaultController.unlock('1234');
      await pumpEventQueue();

      expect(
        mirror.publicKey,
        gatedVaultController.state.activeIdentity!.publicKey,
      );
    });
  });

  group('a wipe answers a request waiting for unlock (#104)', () {
    Map<String, Object?> waitingRaw(String token) => {
      'requestToken': token,
      'type': 'sign_message',
      'content': 'hello',
    };

    test('answers it once the vault has been erased', () async {
      await vaultController.lock();
      await controller.handleRawIntent(waitingRaw('token-wipe'));
      expect(controller.state.isWaitingForUnlock, isTrue);
      bool? vaultGoneWhenAnswered;
      gateway.onReject = () async =>
          vaultGoneWhenAnswered = await store.getWrappedDek() == null;

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expect(gateway.rejectedTokens, ['token-wipe']);
      expect(gateway.rejectedFlagsByToken['token-wipe'], isFalse);
      expect(
        gateway.rejectedErrorsByToken['token-wipe'],
        'The Symudol vault was erased',
      );
      expect(vaultGoneWhenAnswered, isTrue);
      expect(controller.state.isWaitingForUnlock, isFalse);
    });

    test('answers it when too many failed PINs erase the vault', () async {
      await vaultService.setWipeAfterFailures(10);
      await vaultController.lock();
      await store.setFailedUnlockAttempts(9);
      await controller.handleRawIntent(waitingRaw('token-failed-pins'));
      expect(controller.state.isWaitingForUnlock, isTrue);

      await vaultController.unlock('0000');
      await pumpEventQueue();

      expect(vaultController.state.vaultState, isA<NoVault>());
      expect(gateway.rejectedTokens, ['token-failed-pins']);
      expect(gateway.rejectedFlagsByToken['token-failed-pins'], isFalse);
      expect(controller.state.isWaitingForUnlock, isFalse);
    });

    test('keeps a request that arrived before any vault existed', () async {
      final noVaultService = VaultServiceImpl(FakeVaultStore());
      final noVaultController = VaultController(noVaultService);
      await pumpEventQueue();
      final noVaultNip55 = Nip55Controller(
        gateway: gateway,
        vaultController: noVaultController,
        vaultService: noVaultService,
        requestController: RequestController(
          noVaultController,
          RealSignerService(noVaultService),
        ),
      );
      await noVaultNip55.handleRawIntent({
        'requestToken': 'token-before-setup',
        'type': 'get_public_key',
      });
      expect(noVaultNip55.state.isWaitingForUnlock, isTrue);

      // More NoVault states, as setup emits while loading.
      await noVaultController.initialize();
      await pumpEventQueue();

      expect(gateway.rejectedTokens, isEmpty);
      expect(noVaultNip55.state.isWaitingForUnlock, isTrue);
      noVaultNip55.dispose();
      noVaultController.dispose();
    });

    test('a client that cannot be answered leaves the wipe done', () async {
      await vaultController.lock();
      await controller.handleRawIntent(waitingRaw('token-unanswerable'));
      gateway.throwOnReject = true;

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expect(gateway.rejectedTokens, ['token-unanswerable']);
      expect(vaultController.state.vaultState, isA<NoVault>());
      expect(await store.getWrappedDek(), isNull);
      // The request ends anyway: kept, it would refuse every later request
      // as busy and be resumed against the next vault.
      expect(controller.state.pendingIncoming, isNull);
      expect(controller.state.hasPendingExternalRequest, isFalse);
    });

    test('a failed wipe that leaves the vault keeps the request', () async {
      await vaultController.lock();
      await controller.handleRawIntent(waitingRaw('token-kept'));
      store.shouldThrowOnClearAll = true;

      expect(await vaultController.wipe(), isNotNull);
      await pumpEventQueue();

      expect(vaultController.state.vaultState, isNot(isA<NoVault>()));
      expect(gateway.rejectedTokens, isEmpty);
      expect(controller.state.isWaitingForUnlock, isTrue);
    });
  });

  // An uncaught async error fails the test, so the failing answers below also
  // check that nothing escapes the controller.
  group('a wipe answers a request under review (#106)', () {
    const erased = 'The Symudol vault was erased';

    void expectAnsweredAfterWipe(String token) {
      expect(gateway.rejectedTokens, [token]);
      expect(gateway.rejectedFlagsByToken[token], isFalse);
      expect(gateway.rejectedErrorsByToken[token], erased);
      expect(controller.state.hasPendingExternalRequest, isFalse);
    }

    SigningRequestStatus statusOf(String requestId) => requestController
        .state
        .requests
        .singleWhere((r) => r.id == requestId)
        .status;

    test('answers and dismisses a sign_event under review', () async {
      await controller.handleRawIntent(signEventRaw(id: 'wipe-sign'));
      final requestId = controller.state.pendingSigningRequestId;
      expect(requestId, isNotNull);

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expectAnsweredAfterWipe('token-wipe-sign');
      expect(statusOf(requestId!), SigningRequestStatus.rejected);
    });

    test('answers a get_public_key under review', () async {
      await controller.handleRawIntent({
        'requestToken': 'token-wipe-pubkey',
        'type': 'get_public_key',
        'callingPackage': 'com.example.app',
        'callerCertificateSha256': 'AA:BB',
      });
      expect(controller.state.pendingPublicKeyRequest, isNotNull);

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expectAnsweredAfterWipe('token-wipe-pubkey');
    });

    test('answers a sign_message under review', () async {
      await controller.handleRawIntent({
        'requestToken': 'token-wipe-crypto',
        'type': 'sign_message',
        'content': 'hello message',
        'currentUser': vaultController.state.activeIdentity!.publicKey,
      });
      expect(controller.state.pendingCryptoRequest, isNotNull);

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expectAnsweredAfterWipe('token-wipe-crypto');
    });

    test('dismisses the request when the client cannot be answered', () async {
      await controller.handleRawIntent(signEventRaw(id: 'wipe-unanswerable'));
      final requestId = controller.state.pendingSigningRequestId!;
      gateway.throwOnReject = true;

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expect(gateway.rejectedTokens, ['token-wipe-unanswerable']);
      expect(vaultController.state.vaultState, isA<NoVault>());
      expect(controller.state.hasPendingExternalRequest, isFalse);
      expect(statusOf(requestId), SigningRequestStatus.rejected);
    });

    test('answers every deferred request after a failed answer', () async {
      final permissionController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        permissionStore: FakeNip55PermissionStore(),
      );
      for (final id in ['auth-first', 'auth-second', 'auth-third']) {
        await permissionController.handleRawIntent({
          ...signEventRaw(id: id, kind: 22242),
          'callingPackage': 'com.example.app',
          'callerCertificateSha256': 'AA:BB',
        });
      }
      gateway.throwOnReject = true;

      expect(await vaultController.wipe(), isNull);
      await pumpEventQueue();

      expect(gateway.rejectedTokens, [
        'token-auth-first',
        'token-auth-second',
        'token-auth-third',
      ]);
      expect(gateway.rejectedErrorsByToken['token-auth-third'], erased);
      expect(permissionController.state.hasPendingExternalRequest, isFalse);
      permissionController.dispose();
    });

    test('an unanswerable review timeout is still dismissed', () async {
      final timedController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        reviewTimeout: const Duration(milliseconds: 50),
      );
      await timedController.handleRawIntent(signEventRaw(id: 'expired'));
      final requestId = timedController.state.pendingSigningRequestId!;
      gateway.throwOnReject = true;

      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(gateway.rejectedTokens, ['token-expired']);
      expect(timedController.state.hasPendingExternalRequest, isFalse);
      expect(statusOf(requestId), SigningRequestStatus.rejected);
      timedController.dispose();
    });

    test('an unlock timeout that cannot be answered ends quietly', () async {
      await vaultController.lock();
      final timedController = Nip55Controller(
        gateway: gateway,
        vaultController: vaultController,
        vaultService: vaultService,
        requestController: requestController,
        pendingUnlockTimeout: const Duration(milliseconds: 1),
      );
      gateway.throwOnReject = true;
      await timedController.handleRawIntent({
        'requestToken': 'token-unlock-timeout-fails',
        'type': 'sign_message',
        'content': 'hello',
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(gateway.rejectedTokens, ['token-unlock-timeout-fails']);
      expect(timedController.state.pendingIncoming, isNull);
      timedController.dispose();
    });
  });
}

/// Holds [getActivePrivateKey] until [gate] completes, as a slow decrypt would.
class _GatedVaultService extends VaultServiceImpl {
  _GatedVaultService(super.store);

  Completer<void>? gate;

  @override
  Future<String?> getActivePrivateKey() async {
    final key = await super.getActivePrivateKey();
    await gate?.future;
    return key;
  }
}

/// Mirrors the native key bridge: what it would hold after each call.
class _MirrorNativeSync extends Nip55NativeMirrorSync {
  String? publicKey;
  int keysSet = 0;

  @override
  Future<void> setActiveKey({
    required String privateKey,
    required String publicKey,
    required String localId,
  }) async {
    keysSet++;
    this.publicKey = publicKey;
  }

  @override
  Future<void> clearActiveKey() async => publicKey = null;

  @override
  Future<void> setActiveIdentityPubkey(String? pubkey) async {}

  @override
  Future<void> syncGrants(List<Nip55PermissionGrant> grants) async {}
}

/// Signs, then corrupts the signature, as broken curve code would (#12).
class _ForgingCryptoService extends DartNostrCryptoService {
  const _ForgingCryptoService();

  @override
  SignedNostrEvent signEvent({
    required String privateKeyHex,
    required NostrEventDraft draft,
  }) {
    final signed = super.signEvent(privateKeyHex: privateKeyHex, draft: draft);
    final flipped = signed.sig.endsWith('0') ? '1' : '0';
    return SignedNostrEvent(
      id: signed.id,
      pubkey: signed.pubkey,
      createdAt: signed.createdAt,
      kind: signed.kind,
      tags: signed.tags,
      content: signed.content,
      sig: signed.sig.substring(0, signed.sig.length - 1) + flipped,
    );
  }
}
