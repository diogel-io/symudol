/// A reading of a clock that the user cannot change (#16).
///
/// [elapsedMs] only counts up within one boot, so [bootCount] and [bootId]
/// say which boot the reading belongs to. Readings from different boots
/// cannot be compared.
///
/// Android gives a boot count and no [bootId]. iOS gives an identifier for
/// the boot and a [bootCount] of 0 (#58). A reading saved before [bootId]
/// existed has an empty one.
class MonotonicInstant {
  final int elapsedMs;
  final int bootCount;
  final String bootId;

  const MonotonicInstant({
    required this.elapsedMs,
    required this.bootCount,
    this.bootId = '',
  });

  /// Whether [other] was read during the same boot as this reading.
  bool isSameBootAs(MonotonicInstant other) =>
      other.bootCount == bootCount && other.bootId == bootId;

  Map<String, dynamic> toJson() => {
    'elapsedMs': elapsedMs,
    'bootCount': bootCount,
    if (bootId.isNotEmpty) 'bootId': bootId,
  };

  factory MonotonicInstant.fromJson(Map<String, dynamic> json) =>
      MonotonicInstant(
        elapsedMs: json['elapsedMs'] as int,
        bootCount: json['bootCount'] as int,
        bootId: json['bootId'] as String? ?? '',
      );

  @override
  String toString() =>
      'MonotonicInstant(elapsedMs: $elapsedMs, bootCount: $bootCount, '
      'bootId: $bootId)';
}

/// Times PIN lockouts without the wall clock, so changing the date or time in
/// Settings cannot shorten them (#16).
abstract interface class MonotonicClock {
  Future<MonotonicInstant> now();
}
