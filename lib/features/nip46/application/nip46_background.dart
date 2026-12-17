/// Tells the user a NIP-46 request is waiting while the vault is locked
/// (diogel-io/symudol#29). Shows no client name, kind or content: the name is
/// unverified and the content is private, including on the lock screen.
abstract interface class Nip46Notifier {
  /// Shows, or keeps showing, the notice for [sessionId]'s held requests.
  Future<void> showHeldRequest(String sessionId);

  /// Removes it once that session has no held request left.
  Future<void> cancelHeldRequest(String sessionId);
}

/// Shows nothing: tests, and platforms without the Android service.
class NoopNip46Notifier implements Nip46Notifier {
  const NoopNip46Notifier();

  @override
  Future<void> showHeldRequest(String sessionId) async {}

  @override
  Future<void> cancelHeldRequest(String sessionId) async {}
}

/// The Android foreground service that keeps Symudol, and so its relay
/// connections, alive while it is in the background (#29). It holds no keys
/// and does no signing.
abstract interface class Nip46BackgroundService {
  Future<void> start();
  Future<void> stop();

  /// Fires when the user taps Stop on the service's notification.
  Stream<void> get stopRequests;
}

/// Does nothing: tests, and platforms without the Android service.
class NoopNip46BackgroundService implements Nip46BackgroundService {
  const NoopNip46BackgroundService();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Stream<void> get stopRequests => const Stream.empty();
}

/// A short iOS background task, so a response being answered when Symudol
/// leaves the foreground can still reach its relay before iOS freezes the
/// app (#54). It runs nothing new: it only delays the freeze.
abstract interface class Nip46BackgroundTask {
  /// Asks the system for time to finish. Returns whether it was given.
  Future<bool> begin();

  /// Hands the time back. Safe to call when no task is running.
  Future<void> end();
}

/// Does nothing: Android, which has its foreground service instead, and
/// tests.
class NoopNip46BackgroundTask implements Nip46BackgroundTask {
  const NoopNip46BackgroundTask();

  @override
  Future<bool> begin() async => false;

  @override
  Future<void> end() async {}
}

/// Keeps a [Nip46BackgroundTask] while [isBusy] says a response is in flight,
/// for at most [limit] (#54).
class Nip46PublishGrace {
  /// Well inside the roughly 30 seconds iOS allows a background task.
  static const Duration defaultLimit = Duration(seconds: 10);
  static const Duration _poll = Duration(milliseconds: 250);

  final Nip46BackgroundTask _task;
  final bool Function() _isBusy;
  final Duration _limit;
  bool _running = false;

  Nip46PublishGrace({
    required Nip46BackgroundTask task,
    required bool Function() isBusy,
    Duration limit = defaultLimit,
  }) : _task = task,
       _isBusy = isBusy,
       _limit = limit;

  /// Whether a task is held now.
  bool get running => _running;

  /// Begins a task if a response is in flight, and ends it once nothing is,
  /// or after [defaultLimit]. Does nothing while a task is already held.
  Future<void> finishInFlight() async {
    if (_running || !_isBusy()) return;
    _running = true;
    try {
      if (!await _task.begin()) return;
      // Counted in polls rather than by a clock, so time spent frozen does
      // not count, and tests can run it on fake time.
      var waited = Duration.zero;
      while (_isBusy() && waited < _limit) {
        await Future<void>.delayed(_poll);
        waited += _poll;
      }
    } finally {
      _running = false;
      await _task.end();
    }
  }
}
