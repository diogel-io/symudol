import 'dart:async';

import 'package:dart_nostr/dart_nostr.dart';
import 'package:dart_nostr/nostr/instance/relays/relays.dart';
import 'package:dart_nostr/nostr/model/debug_options.dart';
import 'package:flutter/foundation.dart';

import '../../requests/domain/signed_nostr_event.dart';
import '../domain/profile_relays.dart';

/// Asks relays for one author's events of some kinds. A seam so the profile
/// lookup can be tested without a network (diogel-io/symudol#42).
abstract class ProfileRelayClient {
  /// The newest event of each of [kinds] by [author] that [relays] return,
  /// and which relays answered, waiting at most [timeout] once connected.
  /// Each relay learns [author] and the device's IP address.
  Future<RelayQueryResult> query({
    required List<int> kinds,
    required String author,
    required List<String> relays,
    Duration timeout,
  });

  /// Sends [event] to each of [relays] and reports how each answered,
  /// waiting at most [timeout] for each once connected.
  Future<Map<String, RelayPublishResult>> publish({
    required SignedNostrEvent event,
    required List<String> relays,
    Duration timeout,
  });
}

/// How one relay answered a published event.
enum RelayPublishStatus { accepted, rejected, noAnswer }

/// One relay's answer to a published event (diogel-io/symudol#41).
class RelayPublishResult {
  const RelayPublishResult(this.status, [this.message = '']);

  final RelayPublishStatus status;

  /// The relay's own message, such as why it rejected the event; may be
  /// empty.
  final String message;

  bool get accepted => status == RelayPublishStatus.accepted;
}

/// Why no relay accepted an event, to follow the editors' own message: the
/// first refusal with a reason, or that none answered. Empty when a relay
/// refused without saying why.
String publishFailureReason(Map<String, RelayPublishResult> results) {
  for (final MapEntry(key: relay, value: result) in results.entries) {
    if (result.status != RelayPublishStatus.rejected) continue;
    // The relay's own words, on one line and kept short.
    final reason = result.message.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (reason.isEmpty) continue;
    final short = reason.length > 120
        ? '${reason.substring(0, 120)}…'
        : reason;
    return ' ${relayHost(relay)} said: $short';
  }
  final answered = results.values.any(
    (result) => result.status != RelayPublishStatus.noAnswer,
  );
  return answered ? '' : ' None of them answered.';
}

/// What a relay query returned.
class RelayQueryResult {
  const RelayQueryResult({this.events = const [], this.answered = const {}});

  /// The events returned, each of a requested kind by the requested author.
  final List<NostrEvent> events;

  /// The relays that sent everything they store (EOSE). A relay that could
  /// not be reached or never finished is not here.
  final Set<String> answered;
}

/// Queries relays over connections opened for each request and closed after
/// it. dart_nostr treats a connection as open until it is told otherwise, so
/// one that died silently, as when iOS suspends the app or the network
/// changes, would be used again by every later request, and none would be
/// answered until the app restarts.
class DartNostrProfileRelayClient implements ProfileRelayClient {
  /// Runs [request] with relay connections of its own, then closes them.
  Future<T> _withRelays<T>(
    Future<T> Function(NostrRelays service) request,
  ) async {
    final service = Nostr(
      debugOptions: NostrDebugOptions(tag: 'Nostr', isLogsEnabled: false),
    ).services.relays;
    try {
      return await request(service);
    } finally {
      // Not waited for: closing a dead connection can take seconds.
      unawaited(
        service.disconnectFromRelays().then<void>(
          (_) {},
          onError: (Object _) {},
        ),
      );
    }
  }

  /// Connects to [relays] and returns those that are connected. Connecting
  /// first means a timeout counts from when the request is sent, not from the
  /// start of a connection wait of up to 5 s per relay. dart_nostr would
  /// otherwise hold the request until every listed relay has connected or
  /// given up, then try the unreachable ones again.
  Future<List<String>> _connect(
    NostrRelays service,
    List<String> relays,
  ) async {
    bool connected(String relay) =>
        service.nostrRegistry.isRelayRegisteredAndConnectedSuccesfully(relay);
    if (relays.isEmpty) return const [];
    await service.init(relaysUrl: relays, ignoreConnectionException: true);
    return relays.where(connected).toList();
  }

  @override
  Future<RelayQueryResult> query({
    required List<int> kinds,
    required String author,
    required List<String> relays,
    Duration timeout = const Duration(seconds: 8),
  }) => _withRelays((service) async {
    final reachable = await _connect(service, relays);
    if (reachable.isEmpty) return const RelayQueryResult();

    final request = NostrRequest(
      filters: [
        for (final kind in kinds)
          NostrFilter(kinds: [kind], authors: [author], limit: 1),
      ],
    );

    final events = <NostrEvent>[];
    final completer = Completer<void>();
    final requested = reachable.toSet();
    final finished = <String>{};

    // Wait until every relay has sent everything it stores (EOSE), so a
    // slower relay holding a newer event is not cut off; [timeout] covers
    // relays that never finish.
    final subscription = service.startEventsSubscription(
      request: request,
      relays: reachable,
      onEose: (relay, _) {
        finished.add(relay);
        if (finished.containsAll(requested) && !completer.isCompleted) {
          completer.complete();
        }
      },
    );

    final streamSubscription = subscription.stream.listen((event) {
      // dart_nostr does not check what relays send, so drop any event that
      // does not match the request, or whose id or signature is wrong.
      if (!kinds.contains(event.kind) || event.pubkey != author) return;
      if (!isAuthentic(event)) return;
      events.add(event);
    });

    final timeoutTimer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete();
    });

    await completer.future;
    timeoutTimer.cancel();
    await streamSubscription.cancel();
    subscription.close();

    return RelayQueryResult(events: events, answered: {...finished});
  });

  @override
  Future<Map<String, RelayPublishResult>> publish({
    required SignedNostrEvent event,
    required List<String> relays,
    Duration timeout = const Duration(seconds: 8),
  }) => _withRelays((service) async {
    final reachable = (await _connect(service, relays)).toSet();
    final nostrEvent = NostrEvent(
      id: event.id,
      kind: event.kind,
      content: event.content,
      sig: event.sig,
      pubkey: event.pubkey,
      createdAt: DateTime.fromMillisecondsSinceEpoch(event.createdAt * 1000),
      tags: event.tags,
    );

    // dart_nostr's sendEventToRelaysAsync resolves on the first relay's OK
    // when given several, so send to each relay on its own to hear from all.
    Future<MapEntry<String, RelayPublishResult>> send(String relay) async {
      if (!reachable.contains(relay)) {
        return MapEntry(
          relay,
          const RelayPublishResult(
            RelayPublishStatus.noAnswer,
            "Couldn't connect",
          ),
        );
      }
      try {
        final ok = await service.sendEventToRelaysAsync(
          nostrEvent,
          relays: [relay],
          timeout: timeout,
        );
        return MapEntry(
          relay,
          RelayPublishResult(
            ok.isEventAccepted == true
                ? RelayPublishStatus.accepted
                : RelayPublishStatus.rejected,
            ok.message ?? '',
          ),
        );
      } catch (_) {
        return MapEntry(
          relay,
          const RelayPublishResult(RelayPublishStatus.noAnswer),
        );
      }
    }

    return Map.fromEntries(await Future.wait(relays.map(send)));
  });

  /// Whether [event]'s id matches its content and its signature is valid.
  @visibleForTesting
  static bool isAuthentic(NostrEvent event) {
    final kind = event.kind;
    final createdAt = event.createdAt;
    if (kind == null || createdAt == null || event.id == null) return false;
    try {
      final expectedId = NostrEvent.getEventId(
        kind: kind,
        content: event.content ?? '',
        createdAt: createdAt,
        tags: event.tags ?? const [],
        pubkey: event.pubkey,
      );
      return expectedId == event.id && event.isVerified();
    } catch (_) {
      // A malformed key or signature.
      return false;
    }
  }
}
