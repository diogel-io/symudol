import 'dart:async';

import 'package:flutter/services.dart';
import 'package:symudol/app/diogel_log.dart';

import '../application/nip46_push.dart';

/// Push over the `io.diogel.symudol/nip46_push` channel, answered by
/// `PushRegistration.swift` (#53).
///
/// Where nothing answers the channel, as in tests, there is no push.
class MethodChannelNip46Push implements Nip46Push {
  static const _channel = MethodChannel('io.diogel.symudol/nip46_push');

  /// iOS doesn't answer at all while it can't reach Apple.
  static const registerTimeout = Duration(seconds: 20);

  const MethodChannelNip46Push();

  @override
  Future<Nip46PushPermission> permission() async {
    final name = await _invoke<String>('permission');
    return Nip46PushPermission.values.asNameMap()[name] ??
        Nip46PushPermission.denied;
  }

  @override
  Future<bool> requestPermission() async =>
      await _invoke<bool>('requestPermission') ?? false;

  @override
  Future<String?> register() => _invoke<String>('register').timeout(
    registerTimeout,
    onTimeout: () {
      diogelLog('NIP-46 push: iOS gave no token in time');
      return null;
    },
  );

  @override
  Future<void> unregister() => _invoke<void>('unregister');

  Future<T?> _invoke<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      diogelLog('NIP-46 push: $method failed', error: e);
      return null;
    }
  }
}
