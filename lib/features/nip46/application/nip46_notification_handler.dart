import 'dart:async';

/// The notifications iOS is showing for Symudol, and taps on them (#62).
abstract interface class Nip46Notifications {
  /// Whether one was tapped since this was last asked.
  Future<bool> takeOpened();

  /// Fires when one is tapped while Symudol is running.
  Stream<void> get opened;

  /// Removes the ones still showing.
  Future<void> clear();
}

/// Follows a tapped notification to its request (#62).
///
/// The request is shown as any other is, once the vault is unlocked and the
/// relay has sent it. This only covers the case where none comes, which would
/// leave the user wondering what the tap was for.
class Nip46NotificationHandler {
  Nip46NotificationHandler({
    required Nip46Notifications notifications,
    required bool Function() isUnlocked,
    required bool Function() hasPendingRequest,
    required void Function(String message) showMessage,
    this.patience = const Duration(seconds: 15),
  }) : _notifications = notifications,
       _isUnlocked = isUnlocked,
       _hasPendingRequest = hasPendingRequest,
       _showMessage = showMessage;

  final Nip46Notifications _notifications;
  final bool Function() _isUnlocked;
  final bool Function() _hasPendingRequest;
  final void Function(String message) _showMessage;

  /// How long the relays get to connect and send the request.
  final Duration patience;

  StreamSubscription<void>? _subscription;
  Timer? _waiting;

  Future<void> start() async {
    _subscription = _notifications.opened.listen((_) => unawaited(onShown()));
    await onShown();
  }

  /// Symudol came to the foreground or was unlocked. While it is locked a tap
  /// waits for the unlock, and the notifications stay.
  Future<void> onShown() async {
    if (!_isUnlocked()) return;
    unawaited(_notifications.clear());
    if (!await _notifications.takeOpened()) return;
    if (!_isUnlocked() || _hasPendingRequest()) return;
    _waiting?.cancel();
    _waiting = Timer(patience, () {
      _showMessage(
        'Nothing is waiting for you. The request may already have been '
        'answered, or the app that asked gave up.',
      );
    });
  }

  /// A request is waiting for the user, so nothing needs explaining.
  void onRequestPending() => _waiting?.cancel();

  /// The vault locked: nothing about requests is said over the PIN screen.
  void onLocked() => _waiting?.cancel();

  void dispose() {
    unawaited(_subscription?.cancel());
    _waiting?.cancel();
  }
}
