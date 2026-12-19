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

  /// Whether a native clock answers: on Android and iOS, unless a test says
  /// otherwise.
  final bool? hasNativeClock;

  const PlatformMonotonicClock({this.hasNativeClock});

  @override
  Future<MonotonicInstant> now() async {
    if (!(hasNativeClock ?? (Platform.isAndroid || Platform.isIOS))) {
      return MonotonicInstant(
        elapsedMs: DateTime.now().millisecondsSinceEpoch,
        bootCount: 0,
      );
    }
    // No fallback to wall time on a phone: a lockout started on one clock
    // cannot be measured on the other.
    final reading = await _channel.invokeMapMethod<String, Object?>('now');
    return MonotonicInstant(
      elapsedMs: reading!['elapsedRealtimeMs'] as int,
      bootCount: reading['bootCount'] as int,
      bootId: reading['bootId'] as String? ?? '',
    );
  }
}
