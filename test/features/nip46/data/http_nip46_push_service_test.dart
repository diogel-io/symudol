import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:symudol/features/nip46/data/dart_nip46_crypto.dart';
import 'package:symudol/features/nip46/data/http_nip46_push_service.dart';
import 'package:symudol/features/nip46/domain/nip46_session.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';

void main() {
  const crypto = DartNip46Crypto(DartNostrCryptoService());
  final key = '1'.padLeft(64, '0');
  final session = Nip46Session(
    id: 'a',
    clientPubkey: 'c' * 64,
    remoteSignerPubkey: crypto.derivePublicKey(key),
    remoteSignerPrivkey: key,
    relays: const ['wss://relay.diogel.io'],
    status: Nip46SessionStatus.active,
    createdAt: DateTime(2026),
    identityPubkey: 'e' * 64,
  );

  late http.Request sent;
  HttpNip46PushService service(
    FutureOr<http.Response> Function() answer, {
    Duration timeout = const Duration(seconds: 5),
  }) => HttpNip46PushService(
    baseUrl: Uri.parse('https://push.example.com'),
    crypto: crypto,
    timeout: timeout,
    client: MockClient((request) async {
      sent = request;
      return answer();
    }),
  );

  /// The signed event, as the service reads it.
  Map<String, dynamic> authorization() {
    final header = sent.headers['Authorization']!;
    expect(header, startsWith('Nostr '));
    return jsonDecode(utf8.decode(base64Decode(header.substring(6))))
        as Map<String, dynamic>;
  }

  test('registers with a request signed by the connection key', () async {
    final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final accepted = await service(
      () => http.Response('', 204),
    ).register(session, 'ab' * 32);

    expect(accepted, isTrue);
    expect(sent.method, 'PUT');
    expect(sent.url.toString(), 'https://push.example.com/v1/registration');
    expect(sent.followRedirects, isFalse);
    expect(jsonDecode(sent.body), {
      'platform': 'apns',
      'token': 'ab' * 32,
      'client': 'c' * 64,
    });

    final event = authorization();
    expect(event['kind'], 27235);
    expect(event['pubkey'], session.remoteSignerPubkey);
    expect(event['content'], '');
    expect(event['created_at'], greaterThanOrEqualTo(before));
    expect(event['tags'], [
      ['u', 'https://push.example.com/v1/registration'],
      ['method', 'PUT'],
      ['payload', sha256.convert(sent.bodyBytes).toString()],
    ]);
    // The user's own public key goes nowhere.
    expect('${sent.body}$event', isNot(contains(session.identityPubkey!)));
  });

  test('unregisters with no body', () async {
    final accepted = await service(
      () => http.Response('', 204),
    ).unregister(session);

    expect(accepted, isTrue);
    expect(sent.method, 'POST');
    expect(sent.bodyBytes, isEmpty);
    expect(authorization()['tags'], [
      ['u', 'https://push.example.com/v1/unregister'],
      ['method', 'POST'],
    ]);
    expect(authorization()['pubkey'], session.remoteSignerPubkey);
    expect(
      '${authorization()}',
      isNot(contains(session.identityPubkey!)),
    );
  });

  test('every other answer is a refusal, not an exception', () async {
    for (final status in [200, 302, 401, 409, 429, 500]) {
      final refused = service(() => http.Response('', status));
      expect(await refused.unregister(session), isFalse, reason: '$status');
    }
    final offline = service(() => throw http.ClientException('offline'));
    expect(await offline.unregister(session), isFalse);
    final silent = service(
      () => Completer<http.Response>().future,
      timeout: const Duration(milliseconds: 10),
    );
    expect(await silent.unregister(session), isFalse);
  });
}
