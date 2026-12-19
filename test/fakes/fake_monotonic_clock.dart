import 'package:symudol/features/vault/domain/monotonic_clock.dart';

/// A [MonotonicClock] the test moves by hand (#16).
class FakeMonotonicClock implements MonotonicClock {
  int elapsedMs;
  int bootCount;
  String bootId;

  FakeMonotonicClock({
    this.elapsedMs = 1000000,
    this.bootCount = 1,
    this.bootId = '',
  });

  void advance(Duration by) => elapsedMs += by.inMilliseconds;

  /// A reboot: the elapsed clock starts again near zero.
  void reboot({int elapsedMs = 5000}) {
    bootCount++;
    this.elapsedMs = elapsedMs;
  }

  /// An iPhone restart (#58): no boot count, so only the boot id changes.
  void rebootIos(String newBootId, {int elapsedMs = 5000}) {
    bootId = newBootId;
    this.elapsedMs = elapsedMs;
  }

  @override
  Future<MonotonicInstant> now() async => MonotonicInstant(
    elapsedMs: elapsedMs,
    bootCount: bootCount,
    bootId: bootId,
  );
}
