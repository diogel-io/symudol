/// Whether the user lets Symudol show notifications.
enum Nip46PushPermission { notAsked, denied, allowed }

/// Notifications about signing requests that arrive while iOS has Symudol
/// suspended (#53). This is only the phone's side: iOS's permission, and the
/// token Diogel's push service needs to reach the phone.
abstract class Nip46Push {
  /// What the user has allowed. Shows nothing.
  Future<Nip46PushPermission> permission();

  /// Shows iOS's question the first time, and says whether notifications are
  /// allowed. After a refusal only iOS Settings can change the answer.
  Future<bool> requestPermission();

  /// This phone's push token in lowercase hex, or null when iOS gives none, as
  /// it may while offline. It can change, so ask again at each use and never
  /// store it.
  Future<String?> register();

  /// Stops this phone from receiving notifications until [register].
  Future<void> unregister();
}

/// Where there is no push: Android keeps its own connection (#29).
class NoopNip46Push implements Nip46Push {
  const NoopNip46Push();

  @override
  Future<Nip46PushPermission> permission() async => Nip46PushPermission.denied;

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<String?> register() async => null;

  @override
  Future<void> unregister() async {}
}
