import 'dart:async';

import 'package:symudol/features/nip46/application/nip46_push.dart';
import 'package:symudol/features/nip46/application/nip46_push_registration.dart';
import 'package:symudol/features/nip46/domain/nip46_session.dart';

/// A phone's notification permission and push token.
class FakeNip46Push implements Nip46Push {
  Nip46PushPermission allowed = Nip46PushPermission.allowed;
  String? token = 'token';

  /// Every call but [permission], which changes nothing.
  final List<String> calls = [];

  @override
  Future<Nip46PushPermission> permission() async => allowed;

  @override
  Future<bool> requestPermission() async {
    calls.add('requestPermission');
    return allowed == Nip46PushPermission.allowed;
  }

  @override
  Future<String?> register() async {
    calls.add('register');
    return token;
  }

  @override
  Future<void> unregister() async => calls.add('unregister');
}

/// Records what the push service is asked to do.
class FakeNip46PushService implements Nip46PushService {
  final List<String> calls = [];

  /// The key each call was signed with.
  final List<String> keys = [];

  /// Whether the service accepts calls, or can't be reached.
  bool accepts = true;

  /// While set, each call waits for it before it is answered.
  Completer<void>? hold;

  void Function()? onUnregister;

  Future<bool> _call(String call, Nip46Session session) async {
    calls.add(call);
    keys.add(session.remoteSignerPrivkey);
    await hold?.future;
    return accepts;
  }

  @override
  Future<bool> register(Nip46Session session, String token) =>
      _call('register ${session.id} $token', session);

  @override
  Future<bool> unregister(Nip46Session session) {
    onUnregister?.call();
    return _call('unregister ${session.id}', session);
  }
}
