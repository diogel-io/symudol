import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:symudol/app/diogel_log.dart';

import '../application/nip46_push_registration.dart';
import '../domain/nip46_session.dart';
import 'dart_nip46_crypto.dart';

/// Diogel's push service over HTTPS (diogel-io/workspace#42).
///
/// Every request is signed with the connection's own key (NIP-98), so the
/// service never learns the user's public key.
class HttpNip46PushService implements Nip46PushService {
  HttpNip46PushService({
    required this.baseUrl,
    required DartNip46Crypto crypto,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _crypto = crypto,
       _client = client ?? http.Client();

  final Uri baseUrl;
  final DartNip46Crypto _crypto;
  final http.Client _client;

  /// How long the service gets to answer.
  final Duration timeout;

  @override
  Future<bool> register(Nip46Session session, String token) => _send(
    session,
    'PUT',
    '/v1/registration',
    body: utf8.encode(
      jsonEncode({
        'platform': 'apns',
        'token': token,
        'client': session.clientPubkey,
      }),
    ),
  );

  @override
  Future<bool> unregister(Nip46Session session) =>
      _send(session, 'POST', '/v1/unregister');

  Future<bool> _send(
    Nip46Session session,
    String method,
    String path, {
    List<int>? body,
  }) async {
    final url = baseUrl.resolve(path);
    final abort = Completer<void>();
    try {
      final request =
          http.AbortableRequest(method, url, abortTrigger: abort.future)
            // The signature is for this address only.
            ..followRedirects = false
            ..headers['Authorization'] = _crypto.buildHttpAuthorization(
              sessionPrivkey: session.remoteSignerPrivkey,
              url: url,
              method: method,
              body: body,
            );
      if (body != null) {
        request
          ..headers['Content-Type'] = 'application/json'
          ..bodyBytes = body;
      }
      final response = await _client.send(request).timeout(timeout);
      unawaited(response.stream.listen(null, onError: (_) {}).cancel());
      if (response.statusCode == 204) return true;
      diogelLog('NIP-46 push: $method $path answered ${response.statusCode}');
    } catch (e) {
      diogelLog('NIP-46 push: $method $path failed', error: e);
    } finally {
      abort.complete();
    }
    return false;
  }
}
