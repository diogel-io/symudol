import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip46/application/nip46_controller.dart';
import 'package:symudol/features/nip46/application/nip46_feature.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/nip46/application/nip46_push.dart';
import 'package:symudol/features/nip46/application/nip46_push_registration.dart';
import 'package:symudol/features/nip46/domain/nip46_session.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';

import '../../../fakes/fake_install_marker.dart';
import '../../../fakes/fake_nip46_push.dart';
import '../../../fakes/fake_nip46_session_store.dart';
import '../../../fakes/fake_vault_store.dart';
import '../data/fake_nip46_relay_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeNip46Push push;
  late FakeNip46PushService service;
  late Nip46PushRegistration registration;

  setUp(() {
    push = FakeNip46Push();
    service = FakeNip46PushService();
    registration = Nip46PushRegistration(
      push: push,
      service: service,
      relay: kDiogelRelay,
    );
  });

  Future<void> update(List<Nip46Session> sessions, {bool on = true}) {
    registration.update(
      Nip46State(sessions: sessions, notifyAboutRequests: on),
    );
    return registration.idle;
  }

  test('does nothing while the setting is off', () async {
    await update([_session('a')], on: false);
    registration.refresh();
    await registration.idle;
    expect(service.calls, isEmpty);
    expect(push.calls, isEmpty);
  });

  test('registers a connection once, however often the state changes', () async {
    await update([_session('a')]);
    await update([_session('a').copyWith(lastUsedAt: DateTime(2026, 2))]);
    expect(service.calls, ['register a token']);
  });

  test('leaves out connections that cannot notify', () async {
    await update([
      _session('other relay', relays: ['wss://relay.example.com']),
      _session('look-alike', relays: ['wss://relay.diogel.io.example.com']),
      _session('pending', status: Nip46SessionStatus.pending),
      _session('no client', client: ''),
      _session('slash', relays: ['wss://relay.diogel.io/']),
    ]);
    expect(service.calls, ['register slash token']);
  });

  test('refreshes every connection with the current token', () async {
    await update([_session('a'), _session('b')]);
    service.calls.clear();
    push.token = 'new';
    registration.refresh();
    await registration.idle;
    expect(service.calls, ['register a new', 'register b new']);
  });

  test('a revoked connection is removed, with its own key', () async {
    await update([_session('a'), _session('b')]);
    service.calls.clear();
    await update([_session('b')]);
    expect(service.calls, ['unregister a']);
    expect(service.keys.last, _session('a').remoteSignerPrivkey);
    expect(push.calls, isNot(contains('unregister')));
  });

  test('a removal that failed is tried again, then forgotten', () async {
    await update([_session('a'), _session('b')]);
    service.accepts = false;
    await update([_session('b')]);
    service
      ..accepts = true
      ..calls.clear();
    registration.refresh();
    await registration.idle;
    expect(service.calls, ['unregister a', 'register b token']);

    service.calls.clear();
    registration.refresh();
    await registration.idle;
    expect(service.calls, ['register b token']);
  });

  test('revoking while it registers ends with it removed', () async {
    final hold = service.hold = Completer<void>();
    unawaited(update([_session('a')]));
    await pumpEventQueue();
    unawaited(update([]));
    hold.complete();
    await registration.idle;
    expect(service.calls, ['register a token', 'unregister a']);
  });

  test('a connection revoked before its turn is not registered', () async {
    final hold = service.hold = Completer<void>();
    unawaited(update([_session('a'), _session('b')]));
    await pumpEventQueue();
    unawaited(update([_session('a')]));
    hold.complete();
    await registration.idle;
    expect(service.calls, ['register a token', 'unregister b']);
  });

  test('turning it off stops the phone first, then every connection', () async {
    await update([_session('a'), _session('b')]);
    service.accepts = false;
    service.calls.clear();
    service.onUnregister = () => expect(push.calls, contains('unregister'));
    await update([_session('a'), _session('b')], on: false);
    expect(service.calls, ['unregister a', 'unregister b']);

    // Nothing is kept to try again: iOS now refuses the phone's notifications.
    service.calls.clear();
    await update([], on: true);
    registration.refresh();
    await registration.idle;
    expect(service.calls, isEmpty);
  });

  test('refused in iOS Settings, it removes instead of registering', () async {
    await update([_session('a')]);
    service.calls.clear();
    push.allowed = Nip46PushPermission.denied;
    registration.refresh();
    await registration.idle;
    expect(service.calls, ['unregister a']);
  });

  test('without a token it waits for the next refresh', () async {
    push.token = null;
    await update([_session('a')]);
    expect(service.calls, isEmpty);
    push.token = 'late';
    registration.refresh();
    await registration.idle;
    expect(service.calls, ['register a late']);
  });

  test('retry tries again only after a failure', () async {
    await update([_session('a')]);
    registration.retry();
    await registration.idle;
    expect(service.calls, ['register a token']);

    service.accepts = false;
    registration.refresh();
    await registration.idle;
    service
      ..accepts = true
      ..calls.clear();
    registration
      ..retry()
      ..retry();
    await registration.idle;
    registration.retry();
    await registration.idle;
    expect(service.calls, everyElement('register a token'));
    expect(service.calls, hasLength(2));
  });

  test('retry registers once iOS Settings allows notifications', () async {
    push.allowed = Nip46PushPermission.denied;
    await update([_session('a')]);
    service.calls.clear();
    push.allowed = Nip46PushPermission.allowed;
    registration.retry();
    await registration.idle;
    expect(service.calls, ['register a token']);
  });

  test('a connection with a new client is registered again', () async {
    await update([_session('a')]);
    await update([_session('a', client: 'c2')]);
    expect(service.calls, ['register a token', 'register a token']);
  });

  group('in the app', () {
    late ProviderContainer container;
    late FakeNip46SessionStore store;

    Future<void> start({bool supported = true}) async {
      store = FakeNip46SessionStore([_session('a'), _session('b')])
        ..notifyAboutRequests = true;
      container = ProviderContainer(
        overrides: [
          vaultStoreProvider.overrideWithValue(FakeVaultStore()),
          installMarkerProvider.overrideWithValue(FakeInstallMarker()),
          nip46RelayServiceProvider.overrideWithValue(FakeNip46RelayService()),
          nip46SessionStoreProvider.overrideWithValue(store),
          nip46PushProvider.overrideWithValue(push),
          nip46PushServiceProvider.overrideWithValue(service),
          nip46PushSupportedProvider.overrideWithValue(supported),
        ],
      );
      addTearDown(container.dispose);
      await container.read(vaultServiceProvider).createVault('1234');
      await container.read(vaultControllerProvider.notifier).initialize();
      container.listen(nip46ControllerProvider, (_, _) {});
      await pumpEventQueue();
    }

    test('registers on start, and again after each unlock', () async {
      await start();
      expect(service.calls, ['register a token', 'register b token']);

      service.calls.clear();
      final vault = container.read(vaultControllerProvider.notifier);
      await vault.lock();
      await pumpEventQueue();
      expect(service.calls, isEmpty);
      await vault.unlock('1234');
      await pumpEventQueue();
      expect(service.calls, ['register a token', 'register b token']);
    });

    test('revoking removes one, and a wipe removes the rest', () async {
      await start();
      service.calls.clear();
      await container.read(nip46ControllerProvider.notifier).revokeSession('a');
      await pumpEventQueue();
      expect(service.calls, ['unregister a']);

      await container.read(vaultControllerProvider.notifier).wipe();
      await pumpEventQueue();
      expect(service.calls, ['unregister a', 'unregister b']);
      expect(push.calls, contains('unregister'));
      expect(
        container.read(nip46ControllerProvider).notifyAboutRequests,
        isFalse,
      );
    });

    test('coming back to the foreground tries again', () async {
      service.accepts = false;
      await start();
      service
        ..accepts = true
        ..calls.clear();
      final binding = TestWidgetsFlutterBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(service.calls, ['register a token', 'register b token']);
    });

    test('registers nothing in a build without notifications', () async {
      await start(supported: false);
      expect(service.calls, isEmpty);
      expect(push.calls, isEmpty);
    });

    test('a setting that could not be saved does not change', () async {
      await start();
      store.failNotifySaves = true;
      await container
          .read(nip46ControllerProvider.notifier)
          .setNotifyAboutRequests(false);
      expect(
        container.read(nip46ControllerProvider).notifyAboutRequests,
        isTrue,
      );
    });
  });

  test('a build offers no notifications unless it asks for them', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(nip46PushSupportedProvider), isFalse);
  });
}

Nip46Session _session(
  String id, {
  List<String> relays = const [kDiogelRelay],
  Nip46SessionStatus status = Nip46SessionStatus.active,
  String client = 'c1',
}) => Nip46Session(
  id: id,
  clientPubkey: client,
  remoteSignerPubkey: 'pub $id',
  remoteSignerPrivkey: 'key $id',
  relays: relays,
  status: status,
  createdAt: DateTime(2026),
);
