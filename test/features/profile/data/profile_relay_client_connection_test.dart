import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/profile/data/profile_relay_client.dart';
import 'package:symudol/features/requests/domain/nostr_event_draft.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';

/// A relay on this machine. After [goSilent] its open connections stay open
/// but are never answered, as when a phone's connection dies unnoticed; new
/// connections still are.
class _LocalRelay {
  _LocalRelay._(this._server) : url = 'ws://127.0.0.1:${_server.port}';

  final HttpServer _server;
  final String url;
  final Set<WebSocket> _open = {};
  final Set<WebSocket> _silent = {};
  int connections = 0;

  int get openConnections => _open.length;

  void goSilent() => _silent.addAll(_open);

  static Future<_LocalRelay> start() async {
    final relay = _LocalRelay._(await HttpServer.bind('127.0.0.1', 0));
    relay._server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      relay.connections++;
      relay._open.add(socket);
      socket.listen((data) {
        if (relay._silent.contains(socket)) return;
        final message = jsonDecode(data as String) as List;
        if (message[0] == 'REQ') {
          socket.add(jsonEncode(['EOSE', message[1]]));
        } else if (message[0] == 'EVENT') {
          final id = (message[1] as Map)['id'];
          socket.add(jsonEncode(['OK', id, true, '']));
        }
      }, onDone: () => relay._open.remove(socket));
    });
    return relay;
  }

  Future<void> stop() => _server.close(force: true);
}

void main() {
  const crypto = DartNostrCryptoService();
  final key = '1'.padLeft(64, '0');
  final author = crypto.derivePublicKey(key);
  final event = crypto.signEvent(
    privateKeyHex: key,
    draft: NostrEventDraft(
      kind: 0,
      content: '{"name":"alice"}',
      tags: const [],
      createdAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    ),
  );

  late _LocalRelay relay;
  late DartNostrProfileRelayClient client;

  setUp(() async {
    relay = await _LocalRelay.start();
    client = DartNostrProfileRelayClient();
  });
  tearDown(() => relay.stop());

  Future<RelayQueryResult> query() => client.query(
    kinds: const [0],
    author: author,
    relays: [relay.url],
    timeout: const Duration(seconds: 1),
  );

  Future<RelayPublishResult?> publish() async => (await client.publish(
    event: event,
    relays: [relay.url],
    timeout: const Duration(seconds: 1),
  ))[relay.url];

  test('a connection that died silently is not used again', () async {
    expect((await query()).answered, {relay.url});
    relay.goSilent();

    expect((await query()).answered, {relay.url});
    relay.goSilent();
    expect((await publish())?.status, RelayPublishStatus.accepted);
  });

  test('connections are closed after each request', () async {
    await query();
    await publish();

    for (var i = 0; i < 100 && relay.openConnections > 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(relay.connections, 2);
    expect(relay.openConnections, 0);
  });

  test('a relay that cannot be reached is reported, not thrown', () async {
    await relay.stop();

    expect((await query()).answered, isEmpty);
    expect((await publish())?.status, RelayPublishStatus.noAnswer);
  });

  test('two requests at once do not close each other', () async {
    final results = await Future.wait([query(), query(), query()]);

    for (final result in results) {
      expect(result.answered, {relay.url});
    }
  });

  group('publishFailureReason', () {
    test('gives the first relay that said why', () {
      expect(
        publishFailureReason(const {
          'wss://a.example': RelayPublishResult(
            RelayPublishStatus.noAnswer,
            "Couldn't connect",
          ),
          'wss://b.example': RelayPublishResult(
            RelayPublishStatus.rejected,
            'blocked: not\nallowed',
          ),
        }),
        ' b.example said: blocked: not allowed',
      );
    });

    test('says when no relay answered', () {
      expect(
        publishFailureReason(const {
          'wss://a.example': RelayPublishResult(RelayPublishStatus.noAnswer),
        }),
        ' None of them answered.',
      );
    });

    test('is empty when a relay refused without a reason', () {
      expect(
        publishFailureReason(const {
          'wss://a.example': RelayPublishResult(RelayPublishStatus.rejected),
        }),
        '',
      );
    });
  });
}
