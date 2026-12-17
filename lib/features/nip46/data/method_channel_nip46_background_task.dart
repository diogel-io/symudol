import 'package:flutter/services.dart';
import 'package:symudol/app/diogel_log.dart';

import '../application/nip46_background.dart';

/// The iOS background task, over the `io.diogel.symudol/nip46_background_task`
/// channel, answered in `AppDelegate.swift` with
/// `UIApplication.beginBackgroundTask` (#54).
///
/// Where nothing answers the channel, as in tests, no task is begun.
class MethodChannelNip46BackgroundTask implements Nip46BackgroundTask {
  static const _channel = MethodChannel(
    'io.diogel.symudol/nip46_background_task',
  );

  const MethodChannelNip46BackgroundTask();

  @override
  Future<bool> begin() async {
    try {
      return await _channel.invokeMethod<bool>('begin') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      diogelLog('NIP-46 background task: begin failed', error: e);
      return false;
    }
  }

  @override
  Future<void> end() async {
    try {
      await _channel.invokeMethod<void>('end');
    } on MissingPluginException {
      // Nothing answers, as in tests.
    } on PlatformException catch (e) {
      diogelLog('NIP-46 background task: end failed', error: e);
    }
  }
}
