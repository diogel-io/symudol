import 'dart:async';

import 'package:symudol/app/diogel_log.dart';

import '../domain/nip46_session.dart';
import 'nip46_controller.dart';
import 'nip46_push.dart';

/// Diogel's push service, which notifies this phone about requests on the
/// connections registered with it. Neither call throws; each says whether the
/// service accepted it.
abstract interface class Nip46PushService {
  /// Registers [session] for the phone with push token [token], or refreshes
  /// it.
  Future<bool> register(Nip46Session session, String token);

  /// Removes [session]. Accepted too when it isn't registered.
  Future<bool> unregister(Nip46Session session);
}

/// Keeps the push service's registrations in step with the connections (#59).
///
/// While the user wants notifications, every active connection that uses
/// Diogel's relay is registered. One is removed as soon as it is revoked, and
/// all of them when the setting is turned off or the vault is wiped. The
/// service drops a registration that isn't refreshed for 30 days, so [refresh]
/// runs after each unlock. What failed is tried again by [retry], when Symudol
/// comes back to the foreground.
class Nip46PushRegistration {
  Nip46PushRegistration({
    required Nip46Push push,
    required Nip46PushService service,
    required String relay,
  }) : _push = push,
       _service = service,
       _relayHost = Uri.parse(relay).host;

  final Nip46Push _push;
  final Nip46PushService _service;
  final String _relayHost;

  bool _on = false;

  /// The connections that should be registered, by id. They keep their keys
  /// here because removing one is signed with a key the vault no longer has.
  Map<String, Nip46Session> _wanted = const {};

  /// Revoked connections the service couldn't be told about, tried again by
  /// [refresh] and [retry]. Lost when Symudol closes; the service then drops them itself.
  final Map<String, Nip46Session> _unremoved = {};

  /// Whether the last registration of some connection failed: no token, no
  /// answer, or notifications turned off in iOS Settings.
  bool _incomplete = false;

  // One job at a time, so a removal can't overtake the registration it undoes.
  Future<void> _queue = Future.value();

  /// Follows the controller. Call it with every state.
  void update(Nip46State state) {
    final wasOn = _on;
    _on = state.notifyAboutRequests;
    final before = _wanted;
    _wanted = {
      if (_on)
        for (final session in state.sessions)
          if (_canNotify(session)) session.id: session,
    };
    final added = [
      for (final session in _wanted.values)
        if (before[session.id]?.clientPubkey != session.clientPubkey) session,
    ];
    final removed = [
      for (final session in before.values)
        if (!_wanted.containsKey(session.id)) session,
    ];
    if (wasOn && !_on) {
      _unremoved.clear();
      // First, as it works offline too, when the service can't be told.
      _run(() async {
        if (!_on) await _push.unregister();
      });
    }
    if (added.isNotEmpty) _run(() => _register(added));
    if (removed.isNotEmpty) _run(() => _remove(removed));
  }

  /// Registers every connection again, with the phone's current token.
  void refresh() {
    if (!_on) return;
    _run(() async {
      await _remove(_unremoved.values.toList());
      _incomplete = false;
      await _register(_wanted.values.toList());
    });
  }

  /// Runs [refresh] if something failed last time.
  void retry() {
    if (_incomplete || _unremoved.isNotEmpty) refresh();
  }

  /// Completes when the work asked for so far is done.
  Future<void> get idle => _queue;

  bool _canNotify(Nip46Session session) =>
      session.status == Nip46SessionStatus.active &&
      session.clientPubkey.isNotEmpty &&
      session.relays.any((relay) => Uri.tryParse(relay)?.host == _relayHost);

  Future<void> _register(List<Nip46Session> sessions) async {
    if (sessions.isEmpty) return;
    // Turned off in iOS Settings: notifications would never show, so the
    // service has no need to keep watching.
    if (await _push.permission() != Nip46PushPermission.allowed) {
      _incomplete = true;
      return _remove(sessions);
    }
    final token = await _push.register();
    if (token == null) {
      _incomplete = true;
      return;
    }
    for (final session in sessions) {
      // Revoked, or turned off, while this waited.
      if (!_wanted.containsKey(session.id)) continue;
      if (!await _service.register(session, token)) _incomplete = true;
    }
  }

  Future<void> _remove(List<Nip46Session> sessions) async {
    for (final session in sessions) {
      if (await _service.unregister(session)) {
        _unremoved.remove(session.id);
      } else if (_on) {
        _unremoved[session.id] = session;
      }
    }
  }

  void _run(Future<void> Function() job) {
    _queue = _queue.then((_) => job()).catchError((Object e) {
      diogelLog('NIP-46 push: could not update registrations', error: e);
    });
  }
}
