import 'dart:io';

import 'package:flutter/services.dart';
import 'package:symudol/features/vault/domain/monotonic_clock.dart';

/// [MonotonicClock] over the phone's time since boot, read through
/// `MainActivity` on Android (#16) and `AppDelegate` on iOS (#58).
///
/// Android answers with `elapsedRealtime` and the boot count. iOS answers
/// with time since boot, sleep included, and an identifier for the boot.
///
/// Other platforms fall back to wall time with a fixed boot id, so changing
/// the clock there can still shorten a lockout. Symudol ships on neither.
class PlatformMonotonicClock implements MonotonicClock {
  static const MethodChannel _channel = MethodChannel('io.diogel.symudol/clock');

  /// The phone platform to answer for. Unset, it is the platform Symudol runs
  /// on, and anything but Android and iOS has no native clock.
  final TargetPlatform? platform;

  const PlatformMonotonicClock({this.platform});

  TargetPlatform? get _native {
    if (platform != null) return platform;
    if (Platform.isAndroid) return TargetPlatform.android;
    if (Platform.isIOS) return TargetPlatform.iOS;
    return null;
  }

  @override
  Future<MonotonicInstant> now() async {
    final native = _native;
    if (native == null) {
      return MonotonicInstant(
        elapsedMs: DateTime.now().millisecondsSinceEpoch,
        bootCount: 0,
      );
    }
    // No fallback to wall time on a phone: a lockout started on one clock
    // cannot be measured on the other.
    final reading = await _channel.invokeMapMethod<String, Object?>('now');
    final bootId = reading!['bootId'] as String? ?? '';
    // iOS has no boot count, so without a boot id every boot would look the
    // same and a restart would neither ask for the PIN nor restart a
    // lockout. Fail instead, as a missing clock does on Android.
    if (native == TargetPlatform.iOS && bootId.isEmpty) {
      throw StateError('The iOS clock gave no boot id');
    }
    return MonotonicInstant(
      elapsedMs: reading['elapsedRealtimeMs'] as int,
      bootCount: reading['bootCount'] as int,
      bootId: bootId,
    );
  }
}
