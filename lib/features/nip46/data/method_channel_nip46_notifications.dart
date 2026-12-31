import 'dart:async';

import 'package:flutter/services.dart';
import 'package:symudol/app/diogel_log.dart';

import '../application/nip46_notification_handler.dart';

/// Notifications over the `io.diogel.symudol/nip46_notifications` channel,
/// answered by `NotificationTaps` in `PushRegistration.swift` (#62).
///
/// Where nothing answers the channel, as in tests, there are none.
class MethodChannelNip46Notifications implements Nip46Notifications {
  static const _channel = MethodChannel(
    'io.diogel.symudol/nip46_notifications',
  );

  final _opened = StreamController<void>.broadcast();

  MethodChannelNip46Notifications() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'opened') _opened.add(null);
    });
  }

  @override
  Stream<void> get opened => _opened.stream;

  @override
  Future<bool> takeOpened() async => await _invoke<bool>('takeOpened') ?? false;

  @override
  Future<void> clear() => _invoke<void>('clear');

  Future<T?> _invoke<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      diogelLog('NIP-46 notifications: $method failed', error: e);
      return null;
    }
  }
}
