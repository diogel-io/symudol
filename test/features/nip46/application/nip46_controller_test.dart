import 'dart:async';
import 'dart:convert';

import 'package:symudol/features/nip46/application/nip46_background.dart';
import 'package:symudol/features/nip46/application/nip46_controller.dart';
import 'package:symudol/features/nip46/data/dart_nip46_crypto.dart';
import 'package:symudol/features/nip46/data/dart_nip46_relay_service.dart';
import 'package:symudol/features/nip46/domain/nip46_connection_token.dart';
import 'package:symudol/features/nip46/domain/nip46_relay_event.dart';
import 'package:symudol/features/nip46/domain/nip46_session.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/profile/domain/relay_list.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';
import 'package:symudol/features/vault/application/vault_controller.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../fakes/fake_vault_store.dart';
import '../data/fake_nip46_relay_service.dart';
import '../../../fakes/fake_nip46_session_store.dart';

/// Records the held-request notices the controller shows and clears (#29).
class _RecordingNotifier implements Nip46Notifier {
  final List<String> shown = [];
  final List<String> cancelled = [];

  @override
  Future<void> showHeldRequest(String sessionId) async => shown.add(sessionId);

  @override
  Future<void> cancelHeldRequest(String sessionId) async =>
      cancelled.add(sessionId);
}

void main() {
  late FakeVaultStore vaultStore;
  // The selected identity's relay list; null while it is not known.
  List<RelayListEntry>? ownRelays;
  late _RecordingNotifier notifier;
  late VaultController vaultController;
  late FakeNip46RelayService relayService;
  late FakeNip46SessionStore sessionStore;
  late Nip46Controller controller;
  late VaultServiceImpl vaultService;

  setUp(() async {
    ownRelays = const [
      RelayListEntry('wss://relay.example.com'),
      RelayListEntry('wss://r.example.com'),
    ];
    vaultStore = FakeVaultStore();
    vaultService = VaultServiceImpl(vaultStore);
    await vaultService.init();
    vaultController = VaultController(vaultService);
    relayService = FakeNip46RelayService();
    sessionStore = FakeNip46SessionStore();
    notifier = _RecordingNotifier();
    final crypto = DartNip46Crypto(const DartNostrCryptoService());
    controller = Nip46Controller(
      sessionStore: sessionStore,
      vaultService: vaultService,
      vaultController: vaultController,
      relayService: relayService,
      crypto: crypto,
      ownRelays: (_) => ownRelays,
      notifier: notifier,
    );
    // Allow the async _initialize() to complete.
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() {
    controller.dispose();
    relayService.dispose();
    vaultController.dispose();
  });

  /// Replaces the controller with one whose review timeout is [timeout], on a
  /// fresh relay, so a timeout test needn't wait the real 60 s.
  Future<void> useRequestTimeout(
    Duration timeout, {
    DateTime Function()? now,
    bool backgroundSupported = true,
    String? notifyRelay,
  }) async {
    controller.dispose();
    relayService = FakeNip46RelayService();
    controller = Nip46Controller(
      sessionStore: sessionStore,
      vaultService: vaultService,
      vaultController: vaultController,
      relayService: relayService,
      crypto: DartNip46Crypto(const DartNostrCryptoService()),
      ownRelays: (_) => ownRelays,
      requestTimeout: timeout,
      notifier: notifier,
      now: now,
      backgroundSupported: backgroundSupported,
      notifyRelay: notifyRelay,
    );
    await Future<void>.delayed(Duration.zero);
  }

  group('initiateBunkerSession', () {
    test('returns a valid bunker token', () async {
      final token = await controller.initiateBunkerSession();
      expect(token, isA<Nip46BunkerToken>());
      expect(token.remoteSignerPubkey, hasLength(64));
      expect(token.relays, isNotEmpty);
      expect(token.secret, hasLength(64));
    });

    test('creates a pending session in state', () async {
      await controller.initiateBunkerSession();
      expect(controller.state.sessions, hasLength(1));
      expect(controller.state.sessions.first.status, Nip46SessionStatus.pending);
    });

    test('persists session to store', () async {
      await controller.initiateBunkerSession();
      final stored = await sessionStore.listSessions();
      expect(stored, hasLength(1));
    });

    test('starts relay subscription', () async {
      await controller.initiateBunkerSession();
      expect(relayService.connectedSessions, hasLength(1));
    });

    test('uses the relays in the relay list, read and write ones first', () async {
      ownRelays = const [
        RelayListEntry('wss://read.example', write: false),
        RelayListEntry('wss://both.example'),
      ];
      final token = await controller.initiateBunkerSession();
      expect(token.relays, ['wss://both.example', 'wss://read.example']);
      expect(controller.state.sessions.single.relays, token.relays);
    });

    for (final (name, list) in [
      ('unknown', null),
      ('empty', const <RelayListEntry>[]),
    ]) {
      test('falls back to no relay when the relay list is $name', () async {
        ownRelays = list;
        await expectLater(
          controller.initiateBunkerSession(),
          throwsA(isA<Nip46NoOwnRelayException>()),
        );
        expect(controller.state.sessions, isEmpty);
        expect(await sessionStore.listSessions(), isEmpty);
        expect(relayService.connectedSessions, isEmpty);
      });
    }
  });

  // The client listens only on the relays in its code.
  test('a nostrconnect connection uses the relays in the code, whatever the '
      'relay list says', () async {
    const client =
        'a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1';
    for (final list in [null, const [RelayListEntry('wss://mine.example')]]) {
      ownRelays = list;
      await controller.importNostrconnectToken(
        'nostrconnect://$client?secret=s&relay=wss%3A%2F%2Fone.example'
        '&relay=wss%3A%2F%2Ftwo.example',
      );
      await controller.approveConnection();

      final session = controller.state.sessions.single;
      expect(session.status, Nip46SessionStatus.active);
      expect(session.relays, ['wss://one.example', 'wss://two.example']);
      expect(relayService.relaysBySession[session.id], session.relays);
      await controller.revokeSession(session.id);
    }
  });

  group('importNostrconnectToken', () {
    const validClientPubkey =
        'a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1';

    String buildNostrconnect({
      String? pubkey,
      String secret = 'testsecret123',
      String? name,
      String? perms,
    }) {
      final p = pubkey ?? validClientPubkey;
      var uri = 'nostrconnect://$p?secret=$secret';
      uri += '&relay=${Uri.encodeComponent("wss://relay.example.com")}';
      if (name != null) uri += '&name=${Uri.encodeComponent(name)}';
      if (perms != null) uri += '&perms=${Uri.encodeComponent(perms)}';
      return uri;
    }

    test('sets pendingApproval in state', () async {
      await controller.importNostrconnectToken(buildNostrconnect());
      expect(controller.state.pendingApproval, isNotNull);
    });

    test('creates a pending session with correct client pubkey', () async {
      await controller.importNostrconnectToken(buildNostrconnect());
      expect(controller.state.sessions, hasLength(1));
      expect(
        controller.state.sessions.first.clientPubkey,
        validClientPubkey,
      );
    });

    test('parses client metadata from perms and name', () async {
      await controller.importNostrconnectToken(
        buildNostrconnect(name: 'Test Client'),
      );
      expect(controller.state.sessions.first.clientName, 'Test Client');
    });

    test('opens no relay until the connection is approved (#31)', () async {
      // A real point, so the connect response can be encrypted to it.
      final client = const DartNostrCryptoService().derivePublicKey('11' * 32);
      await controller.importNostrconnectToken(
        buildNostrconnect(pubkey: client),
      );
      expect(relayService.connectedSessions, isEmpty);

      await controller.approveConnection();

      expect(relayService.connectedSessions, hasLength(1));
      // The connect response, carrying the secret, goes out on them.
      expect(relayService.capturedPublishes, hasLength(1));
    });

    test('a rejected connection never opens a relay (#31)', () async {
      await controller.importNostrconnectToken(buildNostrconnect());

      await controller.rejectConnection();

      expect(relayService.connectedSessions, isEmpty);
      expect(relayService.capturedPublishes, isEmpty);
    });

    test('refuses a client that has used its session (#31)', () async {
      await vaultController.createVault('1234');
      await controller.importNostrconnectToken(buildNostrconnect());
      await controller.approveConnection();
      // The client has made a request since, so it got its connect response.
      final used = sessionStore.sessions.single.copyWith(
        lastUsedAt: DateTime.utc(2026, 11, 3),
      );
      sessionStore.sessions
        ..clear()
        ..add(used);
      await useRequestTimeout(Nip46Controller.defaultRequestTimeout);
      expect(controller.state.sessions.single.lastUsedAt, isNotNull);

      await expectLater(
        controller.importNostrconnectToken(buildNostrconnect(secret: 'again')),
        throwsA(isA<Nip46AlreadyConnectedException>()),
      );
      expect(controller.state.sessions.single.id, used.id);
      expect(controller.state.pendingApproval, isNull);
    });

    test(
      'pairing again replaces a session the client never used (#31)',
      () async {
        await controller.importNostrconnectToken(buildNostrconnect());
        await controller.approveConnection();
        final first = controller.state.sessions.single;

        // The connect response may never have reached the client.
        await controller.importNostrconnectToken(
          buildNostrconnect(secret: 'again'),
        );
        expect(controller.state.pendingApproval?.pendingSecret, 'again');
        // Kept until the user approves: a link alone removes nothing.
        expect(sessionStore.sessions.map((s) => s.id), contains(first.id));

        await controller.approveConnection();

        expect(controller.state.sessions.map((s) => s.id), isNot(contains(first.id)));
        expect(sessionStore.sessions.map((s) => s.id), isNot(contains(first.id)));
        expect(relayService.connectedSessions, isNot(contains(first.id)));
        expect(controller.state.sessions, hasLength(1));
      },
    );

    test(
      'a failed approval save still replaces the old session on retry (#31)',
      () async {
        await controller.importNostrconnectToken(buildNostrconnect());
        await controller.approveConnection();
        final first = controller.state.sessions.single;
        await controller.importNostrconnectToken(
          buildNostrconnect(secret: 'again'),
        );

        sessionStore.failNextSaves = 1;
        await expectLater(controller.approveConnection(), throwsStateError);
        expect(sessionStore.sessions.map((s) => s.id), contains(first.id));

        await controller.approveConnection();

        expect(controller.state.sessions.map((s) => s.id), isNot(contains(first.id)));
        expect(sessionStore.sessions.map((s) => s.id), isNot(contains(first.id)));
        expect(controller.state.sessions, hasLength(1));
      },
    );

    test(
      'a failed removal of the old session still completes the pairing (#31)',
      () async {
        final client = const DartNostrCryptoService().derivePublicKey('22' * 32);
        await controller.importNostrconnectToken(
          buildNostrconnect(pubkey: client),
        );
        await controller.approveConnection();
        await controller.importNostrconnectToken(
          buildNostrconnect(pubkey: client, secret: 'again'),
        );
        final second = controller.state.pendingApproval!;
        relayService.capturedPublishes.clear();

        sessionStore.failNextDeletes = 1;
        await controller.approveConnection();

        expect(controller.state.pendingApproval, isNull);
        expect(relayService.connectedSessions, contains(second.id));
        // The connect response with the new secret still goes out.
        expect(
          relayService.capturedPublishes.map((p) => p['sessionId']),
          contains(second.id),
        );
      },
    );

    test(
      'rejecting a pairing again keeps the session it would replace (#31)',
      () async {
        await controller.importNostrconnectToken(buildNostrconnect());
        await controller.approveConnection();
        final first = controller.state.sessions.single;

        await controller.importNostrconnectToken(
          buildNostrconnect(secret: 'again'),
        );
        await controller.rejectConnection();

        expect(controller.state.sessions.single.id, first.id);
        expect(sessionStore.sessions.single.id, first.id);
        expect(relayService.connectedSessions, contains(first.id));
      },
    );

    test('throws on malformed URI', () async {
      await expectLater(
        controller.importNostrconnectToken('not-a-uri'),
        throwsException,
      );
    });
  });

  group('approveConnection', () {
    test('activates pending session and clears pendingApproval', () async {
      await controller.importNostrconnectToken(
        'nostrconnect://a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1?secret=abc&relay=${Uri.encodeComponent("wss://r.example.com")}',
      );
      expect(controller.state.pendingApproval, isNotNull);

      await controller.approveConnection();

      expect(controller.state.pendingApproval, isNull);
      expect(
        controller.state.sessions.first.status,
        Nip46SessionStatus.active,
      );
    });

    test('persists approved session', () async {
      await controller.importNostrconnectToken(
        'nostrconnect://a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1?secret=abc&relay=${Uri.encodeComponent("wss://r.example.com")}',
      );
      await controller.approveConnection();

      final stored = await sessionStore.listSessions();
      expect(stored.first.status, Nip46SessionStatus.active);
    });

    test('no-ops when nothing is pending', () async {
      // Should not throw.
      await controller.approveConnection();
      expect(controller.state.sessions, isEmpty);
    });
  });

  group('rejectConnection', () {
    test('removes session and clears pendingApproval', () async {
      await controller.importNostrconnectToken(
        'nostrconnect://a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1?secret=abc&relay=${Uri.encodeComponent("wss://r.example.com")}',
      );
      expect(controller.state.sessions, hasLength(1));

      await controller.rejectConnection();

      expect(controller.state.sessions, isEmpty);
      expect(controller.state.pendingApproval, isNull);
    });

    test('stops relay for the rejected session', () async {
      await controller.importNostrconnectToken(
        'nostrconnect://a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1?secret=abc&relay=${Uri.encodeComponent("wss://r.example.com")}',
      );
      final sessionId = controller.state.sessions.first.id;

      await controller.rejectConnection();

      expect(relayService.connectedSessions, isNot(contains(sessionId)));
    });
  });

  group('revokeSession', () {
    test('removes session from state and store', () async {
      await controller.initiateBunkerSession();
      final sessionId = controller.state.sessions.first.id;

      await controller.revokeSession(sessionId);

      expect(controller.state.sessions, isEmpty);
      expect(await sessionStore.listSessions(), isEmpty);
    });

    test('stops relay for revoked session', () async {
      await controller.initiateBunkerSession();
      final sessionId = controller.state.sessions.first.id;

      await controller.revokeSession(sessionId);

      expect(relayService.connectedSessions, isNot(contains(sessionId)));
    });
  });

  group('deduplication', () {
    test('duplicate inbound event IDs are ignored', () async {
      // Simulate two inbound events with the same ID.
      // Even if we can't decrypt them (vault locked), the dedup cache
      // ensures only one is processed.
      final fakeEvent = Nip46InboundRelayEvent(
        eventId: 'dup-event-1',
        senderPubkey: 'sender',
        recipientPubkey: 'recipient',
        encryptedContent: 'junk',
        relay: 'wss://relay.example.com',
        createdAt: 0,
      );

      relayService.simulateInbound(fakeEvent);
      relayService.simulateInbound(fakeEvent);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // No relay publishes from the controller (junk content fails decryption),
      // and importantly no exception thrown for the duplicate.
      expect(relayService.capturedPublishes, isEmpty);
    });
  });

  group('vault wipe', () {
    test('stops every relay session and forgets them', () async {
      await vaultController.createVault('1234');
      await controller.initiateBunkerSession();
      expect(controller.state.sessions, hasLength(1));
      expect(relayService.connectedSessions, hasLength(1));

      await vaultController.wipe();
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.sessions, isEmpty);
      expect(controller.state.pendingApproval, isNull);
      expect(relayService.connectedSessions, isEmpty);
    });

    test('a wipe while a link is being saved drops it (#31)', () async {
      await vaultController.createVault('1234');
      sessionStore.holdSaves = Completer<void>();
      final import = controller.importNostrconnectToken(
        'nostrconnect://${'c' * 64}?secret=s1'
        '&relay=${Uri.encodeComponent('wss://r.example.com')}',
      );
      await sessionStore.saveHeld.future;

      await vaultController.wipe();
      await Future<void>.delayed(Duration.zero);
      sessionStore.holdSaves!.complete();

      await expectLater(import, throwsA(isA<Nip46VaultWipedException>()));
      expect(controller.state.pendingApproval, isNull);
      expect(controller.state.sessions, isEmpty);
      expect(sessionStore.sessions, isEmpty);
      expect(relayService.connectedSessions, isEmpty);
    });

    test('locking keeps sessions running', () async {
      await vaultController.createVault('1234');
      await controller.initiateBunkerSession();

      await vaultController.lock();
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.sessions, hasLength(1));
      expect(relayService.connectedSessions, hasLength(1));
    });
  });

  group('protocol (#30)', () {
    const nostrCrypto = DartNostrCryptoService();
    // Throwaway client keys, generated for these tests only.
    const clientPrivkey =
        '7f3b2c1d0e9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c';
    const strangerPrivkey =
        '1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b';
    final clientPubkey = nostrCrypto.derivePublicKey(clientPrivkey);
    final strangerPubkey = nostrCrypto.derivePublicKey(strangerPrivkey);
    var eventCounter = 0;

    /// Sends [method] from the key [fromPrivkey] to [session], as a relay would.
    Future<void> send(
      Nip46Session session,
      String method, {
      String? id,
      List<String> params = const [],
      String fromPrivkey = clientPrivkey,
    }) async {
      final content = nostrCrypto.nip44Encrypt(
        privateKeyHex: fromPrivkey,
        peerPubkeyHex: session.remoteSignerPubkey,
        plaintext: jsonEncode({
          'id': id ?? 'req-${eventCounter + 1}',
          'method': method,
          'params': params,
        }),
      );
      relayService.simulateInbound(
        Nip46InboundRelayEvent(
          eventId: 'event-${++eventCounter}',
          senderPubkey: nostrCrypto.derivePublicKey(fromPrivkey),
          recipientPubkey: session.remoteSignerPubkey,
          encryptedContent: content,
          relay: 'wss://relay.example.com',
          createdAt: 0,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    /// The decrypted responses published so far, oldest first.
    List<Map<String, Object?>> responses() => [
      for (final event in relayService.capturedPublishes)
        (jsonDecode(
                  nostrCrypto.nip44Decrypt(
                    privateKeyHex: clientPrivkey,
                    peerPubkeyHex: event['pubkey'] as String,
                    ciphertext: event['content'] as String,
                  ),
                )
                as Map)
            .cast<String, Object?>(),
    ];

    /// A bunker session that [clientPrivkey] connected to and the user
    /// approved, remembering [perms] (NIP-46 `perms`) for [timeframe].
    Future<Nip46Session> activeBunkerSession({
      String? perms,
      ApprovalTimeframe timeframe = ApprovalTimeframe.always,
    }) async {
      final token = await controller.initiateBunkerSession();
      final session = controller.state.sessions.single;
      await send(
        session,
        'connect',
        id: 'connect-1',
        params: [session.remoteSignerPubkey, token.secret, ?perms],
      );
      await controller.approveConnection(timeframe: timeframe);
      relayService.capturedPublishes.clear();
      return controller.state.sessions.single;
    }

    test('a nostrconnect approval replies with the URI secret', () async {
      await controller.importNostrconnectToken(
        'nostrconnect://$clientPubkey?secret=s3cr3t'
        '&relay=${Uri.encodeComponent("wss://relay.example.com")}',
      );

      await controller.approveConnection();

      final reply = responses().single;
      expect(reply['result'], 's3cr3t');
      expect(reply['error'], isNull);
      expect(reply['id'], isNot('connect'));
      expect(reply['id'], hasLength(16));
    });

    test('a bunker approval replies ack to the connect request', () async {
      final token = await controller.initiateBunkerSession();
      final session = controller.state.sessions.single;
      await send(
        session,
        'connect',
        id: 'connect-1',
        params: [session.remoteSignerPubkey, token.secret],
      );
      expect(controller.state.pendingApproval?.clientPubkey, clientPubkey);

      await controller.approveConnection();

      expect(responses().single, {
        'id': 'connect-1',
        'result': 'ack',
        'error': null,
      });
      expect(controller.state.sessions.single.pendingSecret, isNull);
    });

    test('a bunker connect without the secret is ignored', () async {
      await controller.initiateBunkerSession();
      final session = controller.state.sessions.single;

      await send(session, 'connect', params: [session.remoteSignerPubkey]);

      // The session has no client yet, so there is no one to answer.
      expect(controller.state.pendingApproval, isNull);
      expect(controller.state.sessions.single.clientPubkey, isEmpty);
      expect(relayService.capturedPublishes, isEmpty);
    });

    test('another key cannot take over a connect awaiting approval', () async {
      final token = await controller.initiateBunkerSession();
      final session = controller.state.sessions.single;
      await send(
        session,
        'connect',
        params: [session.remoteSignerPubkey, token.secret],
      );

      await send(
        session,
        'connect',
        params: [session.remoteSignerPubkey, token.secret],
        fromPrivkey: strangerPrivkey,
      );

      expect(controller.state.pendingApproval?.clientPubkey, clientPubkey);
      expect(relayService.capturedPublishes, isEmpty);
    });

    test('an approved client connecting again gets ack and keeps its grants',
        () async {
      await vaultController.createVault('1234');
      await vaultController.createIdentity();
      final session = await activeBunkerSession(perms: 'nip44_encrypt');

      await send(
        session,
        'connect',
        id: 'reconnect-1',
        params: [session.remoteSignerPubkey],
      );

      expect(responses().single, {
        'id': 'reconnect-1',
        'result': 'ack',
        'error': null,
      });
      expect(controller.state.pendingApproval, isNull);
      final after = controller.state.sessions.single;
      expect(after.status, Nip46SessionStatus.active);
      expect(after.grants, hasLength(1));
    });

    test('events from a key other than the session client are dropped',
        () async {
      final session = await activeBunkerSession();

      await send(
        session,
        'connect',
        params: [session.remoteSignerPubkey],
        fromPrivkey: strangerPrivkey,
      );

      expect(relayService.capturedPublishes, isEmpty);
      expect(strangerPubkey, isNot(clientPubkey));
    });

    test('switch_relays replies with the connection\'s relays', () async {
      await vaultController.createVault('1234');
      await vaultController.createIdentity();
      final session = await activeBunkerSession();

      await send(session, 'switch_relays', id: 'switch-1');

      expect(responses().single, {
        'id': 'switch-1',
        'result': jsonEncode(session.relays),
        'error': null,
      });
      expect(controller.state.sessions.single.relays, session.relays);
    });

    group("Diogel's relay for notifications (#59)", () {
      const diogel = 'wss://relay.diogel.io';
      const own = ['wss://relay.example.com', 'wss://r.example.com'];

      Future<void> start({bool on = true, String? relay = diogel}) async {
        await useRequestTimeout(
          Nip46Controller.defaultRequestTimeout,
          notifyRelay: relay,
        );
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        await controller.setNotifyAboutRequests(on);
      }

      Future<Nip46Session> qrSession() async {
        await controller.importNostrconnectToken(
          'nostrconnect://$clientPubkey?secret=s3cr3t'
          '&relay=${Uri.encodeComponent("wss://client.example.com")}',
        );
        await controller.approveConnection();
        relayService.capturedPublishes.clear();
        return controller.state.sessions.single;
      }

      test('a bunker token names it first while they are on', () async {
        await start();
        final token = await controller.initiateBunkerSession();
        expect(token.relays, [diogel, ...own]);
        final session = controller.state.sessions.single;
        expect(session.relays, token.relays);
        expect(relayService.relaysBySession[session.id], token.relays);
      });

      test('a bunker token leaves it out while they are off, or where there '
          'are none', () async {
        await start(on: false);
        expect((await controller.initiateBunkerSession()).relays, own);
        await start(relay: null);
        expect((await controller.initiateBunkerSession()).relays, own);
      });

      test('it is not named twice, nor used alone', () async {
        await start();
        ownRelays = const [RelayListEntry('$diogel/')];
        expect((await controller.initiateBunkerSession()).relays, ['$diogel/']);
        ownRelays = const [];
        await expectLater(
          controller.initiateBunkerSession(),
          throwsA(isA<Nip46NoOwnRelayException>()),
        );
      });

      test('a QR connection gets it only when its app asks', () async {
        await start();
        final session = await qrSession();
        expect(session.relays, ['wss://client.example.com']);

        await send(session, 'switch_relays', id: 'switch-1');

        const moved = [diogel, 'wss://client.example.com'];
        expect(responses().single['result'], jsonEncode(moved));
        expect(controller.state.sessions.single.relays, moved);
        expect((await sessionStore.listSessions()).single.relays, moved);
        expect(relayService.relaysBySession[session.id], moved);

        // Asked again on its next start: the same answer.
        relayService.capturedPublishes.clear();
        await send(session, 'switch_relays', id: 'switch-2');
        expect(responses().single['result'], jsonEncode(moved));
      });

      test('a connection made before they were on keeps its relays', () async {
        await start(on: false);
        final session = await qrSession();
        await controller.setNotifyAboutRequests(true);
        await send(session, 'switch_relays', id: 'switch-1');
        expect(
          responses().single['result'],
          jsonEncode(['wss://client.example.com']),
        );
      });

      test('an app that asks after they are off is not moved', () async {
        await start();
        final session = await qrSession();
        await controller.setNotifyAboutRequests(false);
        await send(session, 'switch_relays', id: 'switch-1');
        expect(controller.state.sessions.single.relays, session.relays);
      });

      test('a move that cannot be saved is not announced', () async {
        await start();
        final session = await qrSession();
        // Failing for good: the last-used time is saved around it too.
        sessionStore.failNextSaves = 10;
        await send(session, 'switch_relays', id: 'switch-1');
        for (final reply in responses()) {
          expect('${reply['result']}', isNot(contains(diogel)));
        }
        expect(controller.state.sessions.single.relays, session.relays);
      });
    });

    test('relays start from just before the session was last used', () async {
      await controller.initiateBunkerSession();
      final session = controller.state.sessions.single;

      expect(
        relayService.sinceBySession[session.id],
        session.createdAt.subtract(DartNip46RelayService.sinceSkew),
      );
    });

    test('relay AUTH is signed with the session key', () async {
      await controller.initiateBunkerSession();
      final session = controller.state.sessions.single;
      final signer = relayService.authSignerBySession[session.id]!;

      final auth = signer('wss://relay.example.com', 'challenge-1');

      expect(auth['kind'], 22242);
      expect(auth['pubkey'], session.remoteSignerPubkey);
      expect(auth['content'], '');
      expect(auth['tags'], [
        ['relay', 'wss://relay.example.com'],
        ['challenge', 'challenge-1'],
      ]);
    });

    // Requests that need review wait in a queue, and each gets one answer
    // (diogel-io/symudol#27). Uses the client helpers above.
    group('requests under review (#27)', () {
      Future<Nip46Session> unlockedSession() async {
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        return activeBunkerSession();
      }

      Future<void> sendNote(Nip46Session session, String id) => send(
        session,
        'sign_event',
        id: id,
        params: [
          jsonEncode({
            'kind': 1,
            'content': 'hello',
            'tags': <Object>[],
            'created_at': 1700000000,
          }),
        ],
      );

      Future<void> sendEncrypt(Nip46Session session, String id) => send(
        session,
        'nip44_encrypt',
        id: id,
        // A real key: encrypting to an invalid one fails.
        params: [strangerPubkey, 'secret text'],
      );

      String keyOf(String requestId) => controller.state.pendingMethodRequests
          .singleWhere((p) => p.request.id == requestId)
          .key;

      test('a sign_event waits for review and approve signs it', () async {
        final session = await unlockedSession();

        await sendNote(session, 'sign-1');

        expect(relayService.capturedPublishes, isEmpty);
        final pending = controller.state.pendingMethodRequests.single;
        expect(pending.request.id, 'sign-1');
        expect(
          pending.identityPubkey,
          vaultController.state.activeIdentity!.publicKey,
        );

        await controller.approveMethodRequest(pending.key);

        expect(controller.state.pendingMethodRequests, isEmpty);
        final response = responses().single;
        expect(response['id'], 'sign-1');
        expect(response['error'], isNull);
        final signed = (jsonDecode(response['result'] as String) as Map)
            .cast<String, Object?>();
        expect(signed['kind'], 1);
        expect(signed['content'], 'hello');
        expect(signed['pubkey'], pending.identityPubkey);
        expect(signed['sig'], isA<String>());
      });

      test('reject answers with an error', () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');

        await controller.rejectMethodRequest(keyOf('sign-1'));

        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(responses().single, {
          'id': 'sign-1',
          'result': null,
          'error': 'User rejected the request',
        });
      });

      test('two concurrent requests both get answers', () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');
        await sendEncrypt(session, 'encrypt-1');

        expect(
          controller.state.pendingMethodRequests.map((p) => p.request.id),
          ['sign-1', 'encrypt-1'],
        );

        // The second first: answering by key leaves the other queued.
        await controller.approveMethodRequest(keyOf('encrypt-1'));
        expect(
          controller.state.pendingMethodRequests.single.request.id,
          'sign-1',
        );
        await controller.rejectMethodRequest(keyOf('sign-1'));

        final answers = {for (final r in responses()) r['id']: r};
        expect(answers.keys, unorderedEquals(['encrypt-1', 'sign-1']));
        expect(answers['encrypt-1']!['error'], isNull);
        expect(answers['encrypt-1']!['result'], isA<String>());
        expect(answers['sign-1']!['error'], 'User rejected the request');
      });

      test('each request times out on its own, from when it arrived', () async {
        await useRequestTimeout(const Duration(milliseconds: 400));
        final session = await unlockedSession();

        await sendNote(session, 'sign-1');
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await sendEncrypt(session, 'encrypt-1');
        await Future<void>.delayed(const Duration(milliseconds: 250));

        // The first is past 400 ms, the second isn't.
        expect(
          controller.state.pendingMethodRequests.single.request.id,
          'encrypt-1',
        );
        expect(responses().single, {
          'id': 'sign-1',
          'result': null,
          'error': 'Request timed out',
        });

        await Future<void>.delayed(const Duration(milliseconds: 250));

        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(responses().last, {
          'id': 'encrypt-1',
          'result': null,
          'error': 'Request timed out',
        });
      });

      test('approving a request that already timed out does nothing', () async {
        await useRequestTimeout(const Duration(milliseconds: 100));
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');
        final key = keyOf('sign-1');
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(responses(), hasLength(1));

        await controller.approveMethodRequest(key);

        expect(responses().single['error'], 'Request timed out');
      });

      test('approving under another identity is refused', () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');
        final pending = controller.state.pendingMethodRequests.single;

        await vaultController.createIdentity();
        final other = vaultController.state.identities.firstWhere(
          (i) => i.localId != pending.identityLocalId,
        );
        await vaultController.setActiveIdentity(other.localId);

        await controller.approveMethodRequest(pending.key);

        expect(responses().single, {
          'id': 'sign-1',
          'result': null,
          'error': 'Active identity changed',
        });
      });

      test('a request beyond the per-session limit is refused at once',
          () async {
        final session = await unlockedSession();
        const limit = Nip46Controller.maxPendingRequestsPerSession;
        for (var i = 0; i < limit; i++) {
          await sendEncrypt(session, 'encrypt-$i');
        }
        expect(relayService.capturedPublishes, isEmpty);

        await sendEncrypt(session, 'one-too-many');

        expect(controller.state.pendingMethodRequests, hasLength(limit));
        expect(responses().single, {
          'id': 'one-too-many',
          'result': null,
          'error': 'Too many pending requests',
        });
      });

      test('a sign_event that can only fail is refused, not queued', () async {
        final session = await unlockedSession();

        await send(session, 'sign_event', id: 'no-json', params: ['not json']);
        await send(
          session,
          'sign_event',
          id: 'other-key',
          params: [
            jsonEncode({'pubkey': strangerPubkey, 'kind': 1, 'content': 'x'}),
          ],
        );

        await send(
          session,
          'sign_event',
          id: 'far-future',
          params: [
            jsonEncode({'kind': 1, 'created_at': 9000000000000000}),
          ],
        );

        // Beyond an int, so jsonDecode reads it as a double.
        await send(
          session,
          'sign_event',
          id: 'as-double',
          params: ['{"kind": 1, "created_at": 9223372036854775808}'],
        );

        expect(controller.state.pendingMethodRequests, isEmpty);
        expect({for (final r in responses()) r['id']: r['error']}, {
          'far-future': 'sign_event: invalid created_at',
          'as-double': 'sign_event: invalid created_at',
          'no-json': 'sign_event: invalid event JSON',
          'other-key':
              'sign_event: event pubkey does not match active identity',
        });
      });

      test('the same request sent again is queued once', () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');
        await sendNote(session, 'sign-1');

        expect(controller.state.pendingMethodRequests, hasLength(1));
        expect(relayService.capturedPublishes, isEmpty);
      });

      test('a wipe answers every queued request', () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');
        await sendEncrypt(session, 'encrypt-1');

        await vaultController.wipe();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(relayService.connectedSessions, isEmpty);
        expect(
          {for (final r in responses()) r['id']: r['error']},
          {
            'sign-1': 'The Symudol vault was erased',
            'encrypt-1': 'The Symudol vault was erased',
          },
        );
      });

      test('revoking a session answers and drops its queued requests',
          () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');

        await controller.revokeSession(session.id);

        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(responses().single, {
          'id': 'sign-1',
          'result': null,
          'error': 'Session has been revoked.',
        });
      });

      test('a lock keeps the queue', () async {
        final session = await unlockedSession();
        await sendNote(session, 'sign-1');

        await vaultController.lock();
        await Future<void>.delayed(Duration.zero);

        expect(controller.state.pendingMethodRequests, hasLength(1));
        expect(relayService.capturedPublishes, isEmpty);
      });
    });

    // Remembered decisions: from the connect approval and from review,
    // matched by kind (diogel-io/symudol#28).
    group('remembered decisions (#28)', () {
      Future<void> unlock() async {
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
      }

      Future<void> sendKind(Nip46Session session, String id, int kind) => send(
        session,
        'sign_event',
        id: id,
        params: [
          jsonEncode({'kind': kind, 'content': 'k$kind', 'tags': <Object>[]}),
        ],
      );

      Map<String, Object?> answer(String id) =>
          responses().lastWhere((r) => r['id'] == id);

      test('approved connect perms sign their kind without review', () async {
        await unlock();
        final session = await activeBunkerSession(
          perms: 'sign_event:1,nip44_encrypt',
        );
        expect(
          session.grants.map((g) => g.scope.wire),
          unorderedEquals(['sign_event:1', 'nip44_encrypt']),
        );
        expect(
          session.grants.map((g) => g.identityPubkey).toSet(),
          {vaultController.state.activeIdentity!.publicKey},
        );
        expect(session.requestedScopes, isEmpty);

        await sendKind(session, 'note', 1);
        await sendKind(session, 'reaction', 7);

        expect(answer('note')['error'], isNull);
        expect(answer('note')['result'], contains('"kind":1'));
        expect(
          controller.state.pendingMethodRequests.single.request.id,
          'reaction',
        );
      });

      test('approving the connect just once remembers nothing', () async {
        await unlock();
        final session = await activeBunkerSession(
          perms: 'sign_event:1',
          timeframe: ApprovalTimeframe.justOnce,
        );
        expect(session.grants, isEmpty);

        await sendKind(session, 'note', 1);

        expect(controller.state.pendingMethodRequests, hasLength(1));
      });

      test('a broad sign_event in perms is never remembered', () async {
        await unlock();
        final session = await activeBunkerSession(
          perms: 'sign_event,nip44_encrypt',
        );

        expect(session.grants.map((g) => g.scope.wire), ['nip44_encrypt']);
        await sendKind(session, 'note', 1);
        expect(controller.state.pendingMethodRequests, hasLength(1));
      });

      test('8 hours expires eight hours from approval', () async {
        await unlock();
        final before = DateTime.now();
        final session = await activeBunkerSession(
          perms: 'sign_event:1',
          timeframe: ApprovalTimeframe.eightHours,
        );

        final expiry = session.grants.single.expiresAt!;
        expect(
          expiry.difference(before).inSeconds,
          inInclusiveRange(8 * 3600, 8 * 3600 + 60),
        );
      });

      test("a nostrconnect URI's perms are offered and remembered", () async {
        await unlock();
        await controller.importNostrconnectToken(
          'nostrconnect://$clientPubkey?secret=s3cr3t'
          '&relay=${Uri.encodeComponent("wss://relay.example.com")}'
          '&perms=${Uri.encodeComponent("sign_event:1,nip04_decrypt")}',
        );
        expect(
          controller.state.pendingApproval!.requestedScopes.map((s) => s.wire),
          ['sign_event:1', 'nip04_decrypt'],
        );

        await controller.approveConnection(
          timeframe: ApprovalTimeframe.always,
        );

        expect(
          controller.state.sessions.single.grants.map((g) => g.scope.wire),
          ['sign_event:1', 'nip04_decrypt'],
        );
      });

      test('a sign_event with no kind is refused, not queued', () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');

        await send(
          session,
          'sign_event',
          id: 'no-kind',
          params: [jsonEncode({'content': 'x', 'tags': <Object>[]})],
        );

        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(answer('no-kind')['error'], 'sign_event: missing kind');
      });

      test('remembering an approval signs that kind next time', () async {
        await unlock();
        final session = await activeBunkerSession();
        await sendKind(session, 'first', 7);

        await controller.approveMethodRequest(
          controller.state.pendingMethodRequests.single.key,
          timeframe: ApprovalTimeframe.always,
        );
        await sendKind(session, 'second', 7);
        await sendKind(session, 'other', 1);

        expect(answer('first')['error'], isNull);
        expect(answer('second')['error'], isNull);
        expect(
          controller.state.pendingMethodRequests.single.request.id,
          'other',
        );
        final grant = controller.state.sessions.single.grants.single;
        expect(grant.scope.wire, 'sign_event:7');
        expect(
          grant.identityPubkey,
          vaultController.state.activeIdentity!.publicKey,
        );
      });

      group('a decrypt of the account\'s own data (GHSA-3626-rh3h-mqfg)', () {
        const selfPrivate =
            '0000000000000000000000000000000000000000000000000000000000000001';

        Future<String> unlockKnown() async {
          await vaultController.createVault('1234');
          await vaultController.importIdentity(selfPrivate, displayName: 'Me');
          return vaultController.state.activeIdentity!.publicKey;
        }

        String selfCiphertext(String self, String plaintext) =>
            const DartNostrCryptoService().nip44Encrypt(
              privateKeyHex: selfPrivate,
              peerPubkeyHex: self,
              plaintext: plaintext,
            );

        test('a decrypt permission granted at connect does not answer it',
            () async {
          final self = await unlockKnown();
          final session = await activeBunkerSession(perms: 'nip44_decrypt');
          expect(session.grants.map((g) => g.scope.wire), ['nip44_decrypt']);

          await send(
            session,
            'nip44_decrypt',
            id: 'self-1',
            params: [self, selfCiphertext(self, 'backup')],
          );
          await send(
            session,
            'nip44_decrypt',
            id: 'other-1',
            params: [strangerPubkey, 'not-a-real-ciphertext'],
          );

          expect(responses().where((r) => r['id'] == 'self-1'), isEmpty);
          expect(
            controller.state.pendingMethodRequests.map((p) => p.request.id),
            ['self-1'],
          );
          // The other peer is still answered by the grant, without review.
          expect(responses().where((r) => r['id'] == 'other-1'), hasLength(1));
        });

        test('a zap event wrapping it is refused (GHSA-m88f-hm7g-65wr)',
            () async {
          final self = await unlockKnown();
          final session = await activeBunkerSession(perms: 'nip44_decrypt');

          await send(
            session,
            'decrypt_zap_event',
            id: 'zap-1',
            params: [
              jsonEncode({
                'kind': 9734,
                'pubkey': self,
                'tags': <Object?>[],
                'content': selfCiphertext(self, 'backup'),
              }),
            ],
          );

          expect(answer('zap-1')['error'], isNotNull);
          expect('${answer('zap-1')}', isNot(contains('backup')));
        });

        test('approving it with a timeframe answers once and saves no grant',
            () async {
          final self = await unlockKnown();
          final session = await activeBunkerSession();

          await send(
            session,
            'nip44_decrypt',
            id: 'self-1',
            params: [self, selfCiphertext(self, 'backup')],
          );
          await controller.approveMethodRequest(
            controller.state.pendingMethodRequests.single.key,
            timeframe: ApprovalTimeframe.always,
          );

          expect(answer('self-1')['error'], isNull);
          expect(answer('self-1')['result'], 'backup');
          expect(controller.state.sessions.single.grants, isEmpty);

          await send(
            session,
            'nip44_decrypt',
            id: 'self-2',
            params: [self, selfCiphertext(self, 'again')],
          );

          expect(responses().where((r) => r['id'] == 'self-2'), isEmpty);
          expect(
            controller.state.pendingMethodRequests.single.request.id,
            'self-2',
          );
        });

        test('rejecting it with a timeframe saves no grant', () async {
          final self = await unlockKnown();
          final session = await activeBunkerSession();

          await send(
            session,
            'nip44_decrypt',
            id: 'self-1',
            params: [self, selfCiphertext(self, 'backup')],
          );
          await controller.rejectMethodRequest(
            controller.state.pendingMethodRequests.single.key,
            timeframe: ApprovalTimeframe.always,
          );

          expect(answer('self-1')['error'], isNotNull);
          expect(controller.state.sessions.single.grants, isEmpty);
        });
      });

      test('a decision that cannot be stored still answers the client',
          () async {
        await unlock();
        final session = await activeBunkerSession();
        await sendKind(session, 'first', 7);
        // Only the save that remembers the decision fails.
        sessionStore.failNextSaves = 1;

        await controller.approveMethodRequest(
          controller.state.pendingMethodRequests.single.key,
          timeframe: ApprovalTimeframe.always,
        );

        expect(responses().where((r) => r['id'] == 'first'), hasLength(1));
        expect(answer('first')['error'], isNull);
        expect(controller.state.sessions.single.grants, isEmpty);
      });

      test('a failed lastUsedAt save does not send a second answer', () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');
        // The save after signing, which records lastUsedAt, fails.
        sessionStore.failNextSaves = 1;

        await sendKind(session, 'note', 1);

        final answers = responses().where((r) => r['id'] == 'note').toList();
        expect(answers, hasLength(1));
        expect(answers.single['error'], isNull);
      });

      test('a rejection remembered while a request is signed is kept',
          () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');
        await sendKind(session, 'reaction', 7);
        final reaction = controller.state.pendingMethodRequests.single.key;

        // The kind 1 is signed from its grant, then waits on the relay
        // before it records lastUsedAt.
        relayService.holdPublishes = Completer<void>();
        await sendKind(session, 'note', 1);
        await relayService.publishHeld.future.timeout(
          const Duration(seconds: 5),
        );
        final rejecting = controller.rejectMethodRequest(
          reaction,
          timeframe: ApprovalTimeframe.always,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        relayService.holdPublishes!.complete();
        relayService.holdPublishes = null;
        await rejecting;
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final kept = controller.state.sessions.single;
        expect(kept.lastUsedAt, isNotNull);
        expect(
          kept.grants.map((g) => '${g.decision.name} ${g.scope.wire}'),
          unorderedEquals(['allow sign_event:1', 'reject sign_event:7']),
        );
        final stored = (await sessionStore.listSessions()).single;
        expect(stored.grants, hasLength(2));
      });

      test('a request is in flight until its response is published', () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');
        expect(controller.hasResponseInFlight, isFalse);

        relayService.holdPublishes = Completer<void>();
        await sendKind(session, 'note', 1);
        await relayService.publishHeld.future.timeout(
          const Duration(seconds: 5),
        );
        expect(controller.hasResponseInFlight, isTrue);

        relayService.holdPublishes!.complete();
        relayService.holdPublishes = null;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(controller.hasResponseInFlight, isFalse);
      });

      test('a save in flight cannot bring a revoked session back', () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');

        // The note is answered, and its lastUsedAt save waits on storage.
        sessionStore.holdSaves = Completer<void>();
        await sendKind(session, 'note', 1);
        await sessionStore.saveHeld.future.timeout(const Duration(seconds: 5));
        final revoking = controller.revokeSession(session.id);
        sessionStore.holdSaves!.complete();
        sessionStore.holdSaves = null;
        await revoking;
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(answer('note')['error'], isNull);
        expect(controller.state.sessions, isEmpty);
        expect(await sessionStore.listSessions(), isEmpty);
      });

      test('a revoked session is deleted even if its relays fail to stop',
          () async {
        await unlock();
        final session = await activeBunkerSession();
        relayService.failStopSession = true;

        await expectLater(controller.revokeSession(session.id), throwsStateError);

        expect(controller.state.sessions, isEmpty);
        expect(await sessionStore.listSessions(), isEmpty);
      });

      test('logout does not bring the revoked session back', () async {
        await unlock();
        final session = await activeBunkerSession();

        await send(session, 'logout', id: 'bye');

        expect(answer('bye')['result'], 'ack');
        expect(controller.state.sessions, isEmpty);
        expect(await sessionStore.listSessions(), isEmpty);
      });

      test('a rejection that cannot be stored still overrides an allow',
          () async {
        await unlock();
        final session = await activeBunkerSession();
        await sendKind(session, 'first', 7);
        await sendKind(session, 'second', 7);
        final queued = controller.state.pendingMethodRequests;
        await controller.approveMethodRequest(
          queued.first.key,
          timeframe: ApprovalTimeframe.always,
        );
        // The save that would remember the rejection fails.
        sessionStore.failNextSaves = 1;
        await controller.rejectMethodRequest(
          queued.last.key,
          timeframe: ApprovalTimeframe.always,
        );

        await sendKind(session, 'third', 7);

        expect(answer('second')['error'], 'User rejected the request');
        expect(answer('third')['error'], 'Rejected by a remembered decision.');
        expect(controller.state.pendingMethodRequests, isEmpty);
      });

      test('remembering a rejection refuses that kind next time', () async {
        await unlock();
        final session = await activeBunkerSession();
        await sendKind(session, 'first', 7);

        await controller.rejectMethodRequest(
          controller.state.pendingMethodRequests.single.key,
          timeframe: ApprovalTimeframe.always,
        );
        await sendKind(session, 'second', 7);

        expect(answer('second')['error'], 'Rejected by a remembered decision.');
        expect(controller.state.pendingMethodRequests, isEmpty);
      });

      test('a grant applies only under the identity it was made under',
          () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');
        final first = vaultController.state.activeIdentity!.localId;
        await vaultController.createIdentity();
        final other = vaultController.state.identities.firstWhere(
          (i) => i.localId != first,
        );
        await vaultController.setActiveIdentity(other.localId);

        // As one approved before connections kept their identity: with it,
        // the request is refused before any grant is looked at.
        final untied = Nip46Session.fromJson(
          session.toJson()..remove('identityPubkey'),
        );
        sessionStore.sessions
          ..clear()
          ..add(untied);
        await useRequestTimeout(Nip46Controller.defaultRequestTimeout);

        await sendKind(untied, 'note', 1);

        expect(controller.state.pendingMethodRequests, hasLength(1));
      });

      test('grants are stored with the session and go when it is revoked',
          () async {
        await unlock();
        final session = await activeBunkerSession(perms: 'sign_event:1');
        final stored = await sessionStore.listSessions();
        expect(stored.single.grants.single.scope.wire, 'sign_event:1');

        await controller.revokeSession(session.id);

        expect(await sessionStore.listSessions(), isEmpty);
      });
    });

    // A connection stays with the identity it was approved with.
    group('the approved identity', () {
      late String first;

      Future<Nip46Session> connected({String? perms}) async {
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        first = vaultController.state.activeIdentity!.publicKey;
        return activeBunkerSession(perms: perms);
      }

      /// Selects an identity other than [first] and returns its public key.
      Future<String> selectAnother() async {
        await vaultController.createIdentity();
        final other = vaultController.state.identities.firstWhere(
          (i) => i.publicKey != first,
        );
        await vaultController.setActiveIdentity(other.localId);
        return other.publicKey;
      }

      Future<void> selectFirst() async {
        final identity = vaultController.state.identities.firstWhere(
          (i) => i.publicKey == first,
        );
        await vaultController.setActiveIdentity(identity.localId);
      }

      Future<void> sendNote(Nip46Session session, String id) => send(
        session,
        'sign_event',
        id: id,
        params: [
          jsonEncode({'kind': 1, 'content': 'hello', 'tags': <Object>[]}),
        ],
      );

      /// Restarts the controller with [session] as a version before this
      /// stored it.
      Future<Nip46Session> restartUntied(Nip46Session session) async {
        final untied = Nip46Session.fromJson(
          session.toJson()..remove('identityPubkey'),
        );
        sessionStore.sessions
          ..clear()
          ..add(untied);
        await useRequestTimeout(Nip46Controller.defaultRequestTimeout);
        return controller.state.sessions.single;
      }

      test('is stored on approval', () async {
        final session = await connected();

        expect(session.identityPubkey, first);
        expect(sessionStore.sessions.single.identityPubkey, first);
      });

      test('answers get_public_key while another is selected', () async {
        final session = await connected();
        await selectAnother();

        await send(session, 'get_public_key', id: 'pubkey-1');

        expect(responses().single['result'], first);
        expect(controller.state.identityRefusal, isNull);
      });

      for (final (method, params) in [
        (
          'sign_event',
          [
            jsonEncode({'kind': 1, 'content': 'hello', 'tags': <Object>[]}),
          ],
        ),
        ('nip04_encrypt', [strangerPubkey, 'hello']),
        ('nip04_decrypt', [strangerPubkey, 'hello']),
        ('nip44_encrypt', [strangerPubkey, 'hello']),
        ('nip44_decrypt', [strangerPubkey, 'hello']),
        ('decrypt_zap_event', ['{}']),
      ]) {
        test('refuses $method while another is selected', () async {
          final session = await connected();
          final other = await selectAnother();

          await send(session, method, id: 'request-1', params: params);

          final reply = responses().single;
          expect(reply['result'], isNull);
          expect(reply['error'], contains('not selected in Symudol'));
          // The client learns nothing about the user's other identities.
          expect(reply['error'], isNot(contains(other)));
          expect(controller.state.pendingMethodRequests, isEmpty);
          final refusal = controller.state.identityRefusal!;
          expect(refusal.sessionId, session.id);
          expect(refusal.identityPubkey, first);
        });
      }

      test('a remembered allow signs again once it is selected', () async {
        final session = await connected(perms: 'sign_event:1');
        await selectAnother();
        await sendNote(session, 'note-1');
        expect(responses().single['error'], isNotNull);
        relayService.capturedPublishes.clear();

        await selectFirst();
        await sendNote(session, 'note-2');

        final signed =
            jsonDecode(responses().single['result']! as String) as Map;
        expect(signed['pubkey'], first);
      });

      test('an older connection takes the one selected at its next request',
          () async {
        final session = await restartUntied(await connected());
        expect(session.identityPubkey, isNull);
        final other = await selectAnother();

        await send(session, 'ping', id: 'ping-1');
        expect(controller.state.sessions.single.identityPubkey, isNull);

        await send(session, 'get_public_key', id: 'pubkey-1');
        expect(responses().last['result'], other);
        expect(sessionStore.sessions.single.identityPubkey, other);

        await selectFirst();
        await send(session, 'get_public_key', id: 'pubkey-2');
        expect(responses().last['result'], other);
        await sendNote(session, 'note-1');
        expect(responses().last['error'], contains('not selected'));
      });

      test('an older connection used while locked waits for the unlock',
          () async {
        final session = await restartUntied(await connected());
        await vaultController.lock();
        await Future<void>.delayed(Duration.zero);

        await send(session, 'get_public_key', id: 'pubkey-1');
        expect(sessionStore.sessions.single.identityPubkey, isNull);

        await vaultController.unlock('1234');
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(responses().single['result'], first);
        expect(sessionStore.sessions.single.identityPubkey, first);
      });

      test('a failed save still answers, and the next request saves it',
          () async {
        final session = await restartUntied(await connected());

        // The identity, then lastUsedAt.
        sessionStore.failNextSaves = 2;
        await send(session, 'get_public_key', id: 'pubkey-1');
        expect(responses().single['result'], first);
        expect(sessionStore.sessions.single.identityPubkey, isNull);

        await send(session, 'get_public_key', id: 'pubkey-2');
        expect(sessionStore.sessions.single.identityPubkey, first);
      });
    });

    // A request that arrives while the vault is locked is held, never
    // signed while locked, and decided after unlock (diogel-io/symudol#29).
    group('requests while locked (#29)', () {
      Future<Nip46Session> lockedSession({String? perms}) async {
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        final session = await activeBunkerSession(perms: perms);
        await vaultController.lock();
        await Future<void>.delayed(Duration.zero);
        return session;
      }

      Future<void> unlockVault() async {
        await vaultController.unlock('1234');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      Future<void> sendKind(Nip46Session session, String id, int kind) => send(
        session,
        'sign_event',
        id: id,
        params: [
          jsonEncode({'kind': kind, 'content': 'k$kind', 'tags': <Object>[]}),
        ],
      );

      Map<String, Object?>? answerTo(String id) {
        for (final r in responses().reversed) {
          if (r['id'] == id) return r;
        }
        return null;
      }

      test('is held, not answered, and the user is notified', () async {
        final session = await lockedSession();

        await sendKind(session, 'note', 1);

        expect(relayService.capturedPublishes, isEmpty);
        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(notifier.shown, [session.id]);
      });

      test('with a grant, is signed after unlock without review', () async {
        final session = await lockedSession(perms: 'sign_event:1');
        await sendKind(session, 'note', 1);
        expect(relayService.capturedPublishes, isEmpty);

        await unlockVault();

        expect(answerTo('note')!['error'], isNull);
        expect(answerTo('note')!['result'], contains('"kind":1'));
        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(notifier.cancelled, [session.id]);
      });

      test('without a grant, is queued for review after unlock', () async {
        final session = await lockedSession();
        await sendKind(session, 'reaction', 7);

        await unlockVault();

        expect(relayService.capturedPublishes, isEmpty);
        final pending = controller.state.pendingMethodRequests.single;
        expect(pending.request.id, 'reaction');
        expect(
          pending.identityPubkey,
          vaultController.state.activeIdentity!.publicKey,
        );
      });

      test('times out from when it arrived, without being signed', () async {
        await useRequestTimeout(const Duration(milliseconds: 300));
        final session = await lockedSession();
        await sendKind(session, 'note', 1);

        await Future<void>.delayed(const Duration(milliseconds: 400));

        expect(answerTo('note'), {
          'id': 'note',
          'result': null,
          'error': 'Request timed out',
        });
        expect(notifier.cancelled, [session.id]);
        await unlockVault();
        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(responses().where((r) => r['id'] == 'note'), hasLength(1));
      });

      test('keeps the time it has left when queued after unlock', () async {
        // A clock the test moves, so the unlock's own duration doesn't count.
        var clock = DateTime.utc(2026, 11, 2, 12);
        await useRequestTimeout(const Duration(seconds: 30), now: () => clock);
        final session = await lockedSession();
        final arrivedAt = clock;
        await sendKind(session, 'reaction', 7);

        // Unlocked 29.8 s after it arrived: 200 ms are left.
        clock = arrivedAt.add(const Duration(seconds: 29, milliseconds: 800));
        await unlockVault();
        final pending = controller.state.pendingMethodRequests.single;
        expect(pending.receivedAt, arrivedAt);

        await Future<void>.delayed(const Duration(milliseconds: 400));

        // Refused 30 s after it arrived, not 30 s after the unlock.
        expect(controller.state.pendingMethodRequests, isEmpty);
        expect(answerTo('reaction')!['error'], 'Request timed out');
      });

      test('a wipe answers held requests', () async {
        final session = await lockedSession();
        await sendKind(session, 'note', 1);

        await vaultController.wipe();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(answerTo('note')!['error'], 'The Symudol vault was erased');
        expect(notifier.cancelled, [session.id]);
      });

      test('revoking a session answers its held requests', () async {
        final session = await lockedSession();
        await sendKind(session, 'note', 1);

        await controller.revokeSession(session.id);

        expect(answerTo('note')!['error'], 'Session has been revoked.');
        expect(notifier.cancelled, [session.id]);
      });

      test('a timeout during revoke does not stop the revoke', () async {
        await useRequestTimeout(const Duration(milliseconds: 300));
        final session = await lockedSession();
        await sendKind(session, 'first', 1);
        await sendKind(session, 'second', 1);

        // The first answer waits on the relay while the second would time out.
        relayService.holdPublishes = Completer<void>();
        final revoking = controller.revokeSession(session.id);
        await relayService.publishHeld.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 400));
        relayService.holdPublishes!.complete();
        relayService.holdPublishes = null;
        await revoking;

        expect(relayService.connectedSessions, isEmpty);
        expect(await sessionStore.listSessions(), isEmpty);
        expect(answerTo('second')!['error'], 'Session has been revoked.');
      });

      test('a queued request sent again while locked is not held too', () async {
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        final session = await activeBunkerSession();
        await send(
          session,
          'sign_event',
          id: 'again',
          params: [
            jsonEncode({'kind': 7, 'content': '+', 'tags': <Object>[]}),
          ],
        );
        await vaultController.lock();
        await Future<void>.delayed(Duration.zero);

        // The client sends it again, as a new event with the same id.
        await send(
          session,
          'sign_event',
          id: 'again',
          params: [
            jsonEncode({'kind': 7, 'content': '+', 'tags': <Object>[]}),
          ],
        );
        await unlockVault();

        expect(notifier.shown, isEmpty);
        expect(controller.state.pendingMethodRequests, hasLength(1));
        await controller.rejectMethodRequest(
          controller.state.pendingMethodRequests.single.key,
        );
        expect(responses().where((r) => r['id'] == 'again'), hasLength(1));
      });

      test('a revoke answers queued and held requests once each', () async {
        await useRequestTimeout(const Duration(milliseconds: 300));
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        final session = await activeBunkerSession();
        await sendKind(session, 'queued', 7);
        expect(controller.state.pendingMethodRequests, hasLength(1));
        await vaultController.lock();
        await Future<void>.delayed(Duration.zero);
        await sendKind(session, 'held', 1);

        // The first answer waits on the relay while both would time out.
        relayService.holdPublishes = Completer<void>();
        final revoking = controller.revokeSession(session.id);
        await relayService.publishHeld.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 400));
        relayService.holdPublishes!.complete();
        relayService.holdPublishes = null;
        await revoking;

        for (final id in ['queued', 'held']) {
          final answers = responses().where((r) => r['id'] == id).toList();
          expect(answers, hasLength(1), reason: id);
          expect(answers.single['error'], 'Session has been revoked.');
        }
      });

      test('a timeout during a wipe does not stop the wipe', () async {
        await useRequestTimeout(const Duration(milliseconds: 300));
        final session = await lockedSession();
        await sendKind(session, 'first', 1);
        await sendKind(session, 'second', 1);

        relayService.holdPublishes = Completer<void>();
        await vaultController.wipe();
        await relayService.publishHeld.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 400));
        relayService.holdPublishes!.complete();
        relayService.holdPublishes = null;
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(relayService.connectedSessions, isEmpty);
        expect(answerTo('second')!['error'], 'The Symudol vault was erased');
        expect(session.id, isNotEmpty);
      });

      test('held requests count towards the per-session limit', () async {
        final session = await lockedSession();
        const limit = Nip46Controller.maxPendingRequestsPerSession;
        for (var i = 0; i < limit; i++) {
          await sendKind(session, 'held-$i', 1);
        }
        expect(relayService.capturedPublishes, isEmpty);

        await sendKind(session, 'one-too-many', 1);

        expect(answerTo('one-too-many')!['error'], 'Too many pending requests');
      });

      test('with no identity, is refused at once as before', () async {
        await vaultController.createVault('1234');
        final session = await activeBunkerSession();

        await sendKind(session, 'note', 1);

        expect(answerTo('note')!['error'], startsWith('Unlock Symudol'));
        expect(notifier.shown, isEmpty);
      });

      test('the background setting is stored and a wipe resets it', () async {
        await lockedSession();
        await controller.setRunInBackground(true);
        expect(controller.state.runInBackground, isTrue);
        expect(await sessionStore.getRunInBackground(), isTrue);
        expect(controller.wantsBackgroundService, isTrue);

        await vaultController.wipe();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(controller.state.runInBackground, isFalse);
        expect(controller.wantsBackgroundService, isFalse);
      });

      test('without a background service, as on iOS, it is never wanted',
          () async {
        await useRequestTimeout(
          Nip46Controller.defaultRequestTimeout,
          backgroundSupported: false,
        );
        await lockedSession();
        await controller.setRunInBackground(true);

        expect(controller.state.runInBackground, isTrue);
        expect(controller.wantsBackgroundService, isFalse);
      });
    });

    group('session keys under the vault (#32)', () {
      Future<Nip46Session> storedSession() async {
        await vaultController.createVault('1234');
        await vaultController.createIdentity();
        final session = await activeBunkerSession(perms: 'sign_event:1');
        await vaultController.lock();
        await Future<void>.delayed(Duration.zero);
        return session;
      }

      test(
        'a controller made while locked starts nothing until unlock',
        () async {
          final session = await storedSession();
          // A restart: the store has no key until the vault unlocks.
          sessionStore
            ..requireKey = true
            ..storageKey = null;
          await useRequestTimeout(Nip46Controller.defaultRequestTimeout);

          expect(controller.state.sessions, isEmpty);
          expect(controller.state.isLoading, isFalse);
          expect(relayService.connectedSessions, isEmpty);

          await vaultController.unlock('1234');
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(sessionStore.storageKey, isNotNull);
          expect(controller.state.sessions.single.id, session.id);
          expect(relayService.connectedSessions, {session.id});
        },
      );

      test(
        'after unlock then lock, requests are still held and saved (#29)',
        () async {
          await useRequestTimeout(const Duration(milliseconds: 300));
          sessionStore.requireKey = true;
          final session = await storedSession();

          // Held, then refused once it times out.
          await send(
            session,
            'sign_event',
            id: 'note',
            params: [
              jsonEncode({'kind': 7, 'content': '+', 'tags': <Object>[]}),
            ],
          );
          expect(notifier.shown, [session.id]);
          await Future<void>.delayed(const Duration(milliseconds: 400));
          expect(responses().last['error'], 'Request timed out');

          // A NIP-04 request is held too, and the session's NIP-04 flag is
          // still saved, under the key the store kept.
          relayService.simulateInbound(
            Nip46InboundRelayEvent(
              eventId: 'event-nip04',
              senderPubkey: nostrCrypto.derivePublicKey(clientPrivkey),
              recipientPubkey: session.remoteSignerPubkey,
              encryptedContent: nostrCrypto.nip04Encrypt(
                privateKeyHex: clientPrivkey,
                peerPubkeyHex: session.remoteSignerPubkey,
                plaintext: jsonEncode({
                  'id': 'old-client',
                  'method': 'ping',
                  'params': <String>[],
                }),
              ),
              relay: 'wss://relay.example.com',
              createdAt: 0,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(sessionStore.sessions.single.usesNip04, isTrue);
        },
      );

      test(
        'a nostrconnect:// link imported as the controller starts is saved (#31)',
        () async {
          final session = await storedSession();
          await vaultController.unlock('1234');
          // A cold start from a link: the controller is made unlocked, and the
          // link imported before its sessions have been read.
          sessionStore
            ..requireKey = true
            ..storageKey = null;
          controller.dispose();
          relayService = FakeNip46RelayService();
          controller = Nip46Controller(
            sessionStore: sessionStore,
            vaultService: vaultService,
            vaultController: vaultController,
            relayService: relayService,
            crypto: DartNip46Crypto(const DartNostrCryptoService()),
            ownRelays: (_) => ownRelays,
            notifier: notifier,
          );

          await controller.importNostrconnectToken(
            'nostrconnect://${'c' * 64}?secret=s1'
            '&relay=${Uri.encodeComponent('wss://r.example.com')}',
          );

          expect(sessionStore.sessions, hasLength(2));
          expect(controller.state.pendingApproval?.clientPubkey, 'c' * 64);
          // The stored session is loaded too, not dropped.
          expect(
            controller.state.sessions.map((s) => s.id),
            contains(session.id),
          );
        },
      );
    });
  });
}
