import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';

import 'package:symudol/app/app.dart';
import 'package:symudol/app/system_picker.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/nip55/application/nip55_providers.dart';
import 'package:symudol/features/nip55/data/nip55_method_channel_gateway.dart';
import 'package:symudol/features/nip55/data/nip55_native_mirror_sync.dart';
import 'package:symudol/features/nip55/domain/nip55_client_permission.dart';
import 'package:symudol/features/nip55/domain/nip55_permission_store.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/profile/data/relay_profile_service.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/domain/vault_key_envelope.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../../fakes/fake_vault_store.dart';

/// Records what Dart asks of the native key bridge.
class RecordingNativeSync extends Nip55NativeMirrorSync {
  final deadlines = <Duration>[];
  int deadlinesCleared = 0;
  int keysCleared = 0;

  @override
  Future<void> setLockDeadline(Duration delay) async => deadlines.add(delay);

  @override
  Future<void> clearLockDeadline() async => deadlinesCleared++;

  @override
  Future<void> clearActiveKey() async => keysCleared++;

  @override
  Future<void> setActiveKey({
    required String privateKey,
    required String publicKey,
    required String localId,
  }) async {}

  @override
  Future<void> setActiveIdentityPubkey(String? pubkey) async {}

  @override
  Future<void> syncGrants(List<Nip55PermissionGrant> grants) async {}
}

class _Gateway implements Nip55Gateway {
  final rejectedErrors = <String?>[];

  @override
  void setIncomingIntentHandler(
    void Function(Map<String, Object?> raw)? handler,
  ) {}

  @override
  void setProviderQueryHandler(
    Future<Map<String, Object?>?> Function(Map<String, Object?> raw)? handler,
  ) {}

  @override
  Future<Map<String, Object?>?> getInitialNip55Intent() async => null;

  @override
  Future<Map<String, Object?>?> consumeLatestNip55Intent() async => null;

  @override
  Future<void> completeNip55Intent({
    required String requestToken,
    required Map<String, Object?> extras,
  }) async {}

  @override
  Future<void> rejectNip55Intent({
    required String requestToken,
    String? error,
    bool rejected = false,
  }) async => rejectedErrors.add(error);

  @override
  Future<Uint8List?> getAppIcon(String packageName) async => null;
}

/// Avoids real relay connections from the identity's avatar.
class _RelayProfileService extends RelayProfileService {
  @override
  Future<ProfileLookup> fetchProfile(String pubkeyHex) async =>
      const ProfileLookup();
}

class _PermissionStore implements Nip55PermissionStore {
  @override
  Future<List<Nip55PermissionGrant>> listGrants() async => const [];

  @override
  Future<void> saveGrant(Nip55PermissionGrant grant) async {}

  @override
  Future<void> deleteGrant(String id) async {}

  @override
  Future<void> deleteAllForPackage(String packageName) async {}

  @override
  Future<void> clearAll() async {}
}

/// Holds an unlock until [hold] completes, as a slow PIN check does.
class _SlowUnlockStore extends FakeVaultStore {
  Completer<void>? hold;

  @override
  Future<VaultKeyEnvelope?> getKeyEnvelope() async {
    await hold?.future;
    return super.getKeyEnvelope();
  }
}

void main() {
  late RecordingNativeSync nativeSync;
  late _Gateway gateway;

  setUp(() {
    nativeSync = RecordingNativeSync();
    gateway = _Gateway();
    // Unlocking and key generation stay inside the test's fake time.
    ConcurrencyUtils.useSynchronousTasks = true;
  });

  tearDown(() => ConcurrencyUtils.useSynchronousTasks = false);

  Future<ProviderContainer> pumpUnlockedApp(
    WidgetTester tester,
    FakeVaultStore store,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultStoreProvider.overrideWithValue(store),
          nip55NativeSyncProvider.overrideWithValue(nativeSync),
          nip55GatewayProvider.overrideWithValue(gateway),
          nip55PermissionStoreProvider.overrideWithValue(_PermissionStore()),
          relayProfileServiceProvider.overrideWithValue(_RelayProfileService()),
        ],
        child: const DiogelApp(),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('Symudol'), findsOneWidget);

    for (var i = 1; i <= 6; i++) {
      await tester.tap(find.text('$i'));
      await tester.pump();
    }
    for (var i = 1; i <= 6; i++) {
      await tester.tap(find.text('$i'));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('Accounts'), findsWidgets);
    return ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  }

  testWidgets('background delay 0 locks immediately', (tester) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    final state = container.read(vaultStateProvider);
    expect(state, isA<VaultLocked>());
  });

  testWidgets('background delay 5 does not lock before delay', (tester) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(5);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 4, seconds: 59));

    final state = container.read(vaultStateProvider);
    expect(state, isA<VaultUnlocked>());
  });

  testWidgets('background delay 5 expires session after delay', (tester) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(5);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    await tester.pumpAndSettle();

    final state = container.read(vaultStateProvider);
    expect(state, isA<SessionExpired>());
  });

  testWidgets('hidden schedules background lock', (tester) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();

    final state = container.read(vaultStateProvider);
    expect(state, isA<VaultLocked>());
  });

  testWidgets('background delay -1 does not lock on background', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(-1);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(hours: 2));
    await tester.pumpAndSettle();

    final state = container.read(vaultStateProvider);
    expect(state, isA<VaultUnlocked>());
  });

  testWidgets('resume before delay cancels background lock timer', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(5);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 2));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(minutes: 4));

    final state = container.read(vaultStateProvider);
    expect(state, isA<VaultUnlocked>());
  });

  testWidgets('inactive alone does not immediately lock', (tester) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();

    final state = container.read(vaultStateProvider);
    expect(state, isA<VaultUnlocked>());
  });

  // ── An unlock that finishes in the background (GHSA-r5rw-vx4p-jj56) ───────

  /// Locks the vault, types the PIN, leaves Symudol before the PIN check has
  /// finished, then lets it finish.
  Future<ProviderContainer> unlockWhileLeaving(
    WidgetTester tester, {
    required int delayMinutes,
    Future<void> Function(ProviderContainer container)? beforeUnlock,
  }) async {
    final store = _SlowUnlockStore();
    await store.setBackgroundLockDelayMinutes(delayMinutes);
    final container = await pumpUnlockedApp(tester, store);
    // An identity, so that there is a key to sync.
    await container
        .read(vaultControllerProvider.notifier)
        .createIdentity(displayName: 'Test');
    await container.read(vaultControllerProvider.notifier).lock();
    await tester.pumpAndSettle();
    expect(container.read(vaultStateProvider), isA<VaultLocked>());
    if (beforeUnlock != null) await beforeUnlock(container);
    nativeSync.deadlines.clear();

    store.hold = Completer<void>();
    unawaited(
      container.read(vaultControllerProvider.notifier).unlock('123456'),
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(container.read(vaultStateProvider), isA<VaultLocked>());

    store.hold!.complete();
    store.hold = null;
    // Not pumpAndSettle: a review on screen counts down.
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    return container;
  }

  testWidgets('an unlock that finishes in the background locks at once', (
    tester,
  ) async {
    final container = await unlockWhileLeaving(tester, delayMinutes: 0);
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<VaultLocked>());
  });

  testWidgets('the PIN pad still works after an unlock that finished in the '
      'background was locked again', (tester) async {
    final store = _SlowUnlockStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);
    await container.read(vaultControllerProvider.notifier).lock();
    await tester.pumpAndSettle();

    Future<void> typePin() async {
      for (final digit in '123456'.split('')) {
        await tester.tap(find.text(digit));
        await tester.pump();
      }
    }

    final hold = store.hold = Completer<void>();
    await typePin();
    // No frames are drawn in the background, so the unlock screen stays.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    store.hold = null;
    hold.complete();
    await tester.pumpAndSettle();
    expect(container.read(vaultStateProvider), isA<VaultLocked>());

    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    await typePin();
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
  });

  testWidgets('an unlock that finishes in the background locks after the '
      'delay', (tester) async {
    final container = await unlockWhileLeaving(tester, delayMinutes: 5);

    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
    expect(nativeSync.deadlines, [const Duration(minutes: 5)]);

    await tester.pump(const Duration(minutes: 4, seconds: 59));
    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(container.read(vaultStateProvider), isA<SessionExpired>());
  });

  testWidgets('an unlock that finishes in the background locks on a resume '
      'after a freeze', (tester) async {
    final container = await unlockWhileLeaving(tester, delayMinutes: 5);

    final resumedAt = clock.now().add(const Duration(minutes: 6));
    withClock(Clock.fixed(resumedAt), () {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    });
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<SessionExpired>());
  });

  testWidgets('never locking in the background still applies to it', (
    tester,
  ) async {
    final container = await unlockWhileLeaving(tester, delayMinutes: -1);
    await tester.pump(const Duration(hours: 2));

    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
    expect(nativeSync.deadlines, isEmpty);
  });

  testWidgets('a request waiting for that unlock is still reviewed first', (
    tester,
  ) async {
    final container = await unlockWhileLeaving(
      tester,
      delayMinutes: 0,
      beforeUnlock: (container) =>
          container.read(nip55ControllerProvider.notifier).handleRawIntent({
            'requestToken': 'waiting-token',
            'type': 'sign_message',
            'content': 'hello',
            'callingPackage': 'com.example.client',
          }),
    );

    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
    expect(
      container.read(nip55ControllerProvider).pendingCryptoRequest,
      isNotNull,
    );

    await container.read(nip55ControllerProvider.notifier).rejectCryptoRequest();
    await tester.pumpAndSettle();
    expect(container.read(vaultStateProvider), isA<VaultLocked>());
  });

  testWidgets('the inactivity timer starts on unlock, whatever was touched', (
    tester,
  ) async {
    // Typing the PIN counts as a touch moments before the unlock.
    final container = await pumpUnlockedApp(tester, FakeVaultStore());

    await tester.pump(const Duration(minutes: 5, seconds: 1));
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<SessionExpired>());
  });

  // ── Timers that do not fire in the background (#128) ─────────────────────

  /// Resumes [after] the app went to the background, as if Android froze
  /// Symudol meanwhile: the clock moves on but no timer fires. Coming back
  /// from paused passes through hidden and inactive, as on a device.
  void sendResumeAfterFreeze(WidgetTester tester, Duration after) {
    final resumedAt = clock.now().add(after);
    withClock(Clock.fixed(resumedAt), () {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    });
  }

  Future<void> resumeAfterFreeze(WidgetTester tester, Duration after) async {
    sendResumeAfterFreeze(tester, after);
    await tester.pump();
  }

  testWidgets(
    'a resume after the delay expires the session though no timer fired',
    (tester) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(5);
      final container = await pumpUnlockedApp(tester, store);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());

      await resumeAfterFreeze(tester, const Duration(minutes: 5, seconds: 1));
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<SessionExpired>());
    },
  );

  testWidgets('a late resume clears the native key before its deadline', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(5);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final keysClearedBefore = nativeSync.keysCleared;
    final deadlinesClearedBefore = nativeSync.deadlinesCleared;

    sendResumeAfterFreeze(tester, const Duration(minutes: 5, seconds: 1));

    // The key goes at once, not after the lock's awaits, and the deadline
    // stays until then.
    expect(nativeSync.keysCleared, greaterThan(keysClearedBefore));
    expect(nativeSync.deadlinesCleared, deadlinesClearedBefore);
    await tester.pumpAndSettle();
    expect(container.read(vaultStateProvider), isA<SessionExpired>());
  });

  testWidgets('a resume before the delay leaves the vault unlocked', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(5);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await resumeAfterFreeze(tester, const Duration(minutes: 4, seconds: 59));
    await tester.pumpAndSettle();
    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
  });

  testWidgets('never locking in the background stays unlocked after a freeze', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(-1);
    final container = await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await resumeAfterFreeze(tester, const Duration(hours: 2));
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
  });

  // ── The native key and pending reviews (#9) ──────────────────────────────

  /// Opens a sign_message review, as a client app would.
  Future<void> openReview(WidgetTester tester, ProviderContainer container) async {
    await container
        .read(vaultControllerProvider.notifier)
        .createIdentity(displayName: 'Test');
    await tester.pump();
    final pubkey = container.read(vaultControllerProvider).activeIdentity!.publicKey;
    await container.read(nip55ControllerProvider.notifier).handleRawIntent({
      'requestToken': 'review-token',
      'type': 'sign_message',
      'content': 'hello',
      'currentUser': pubkey,
      'callingPackage': 'com.example.client',
    });
    await tester.pump();
    expect(container.read(nip55ControllerProvider).pendingCryptoRequest, isNotNull);
  }

  testWidgets('background gives the native key a deadline; resume removes it', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(5);
    await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(nativeSync.deadlines, [const Duration(minutes: 5)]);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(nativeSync.deadlinesCleared, greaterThan(0));
  });

  testWidgets('never locking in the background sets no native deadline', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(-1);
    await pumpUnlockedApp(tester, store);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    expect(nativeSync.deadlines, isEmpty);
  });

  testWidgets('detaching locks the vault and clears the native key', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(-1);
    final container = await pumpUnlockedApp(tester, store);
    final clearedBefore = nativeSync.keysCleared;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<VaultLocked>());
    expect(nativeSync.keysCleared, greaterThan(clearedBefore));
  });

  testWidgets('a pending review defers the lock until it is settled', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);
    await openReview(tester, container);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
    // The review's remaining time plus the (zero) lock delay.
    expect(nativeSync.deadlines.single.inSeconds, inInclusiveRange(290, 300));

    await container.read(nip55ControllerProvider.notifier).rejectCryptoRequest();
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<VaultLocked>());
  });

  testWidgets('an abandoned review times out, then the vault locks', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);
    await openReview(tester, container);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 4, seconds: 59));
    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(
      gateway.rejectedErrors,
      contains('NIP-55 request timed out waiting for review'),
    );
    expect(container.read(vaultStateProvider), isA<VaultLocked>());
  });

  testWidgets('a resume after a deferred review\'s deadline locks the vault', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(0);
    final container = await pumpUnlockedApp(tester, store);
    await openReview(tester, container);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());

    // Past the review's timeout plus the (zero) lock delay.
    await resumeAfterFreeze(tester, const Duration(minutes: 5, seconds: 1));

    expect(container.read(vaultStateProvider), isA<VaultLocked>());
  });

  testWidgets('a review settled in the background starts the delay from then', (
    tester,
  ) async {
    final store = FakeVaultStore();
    await store.setBackgroundLockDelayMinutes(1);
    final container = await pumpUnlockedApp(tester, store);
    await openReview(tester, container);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await container
        .read(nip55ControllerProvider.notifier)
        .rejectCryptoRequest();
    await tester.pump();
    expect(container.read(vaultStateProvider), isA<VaultUnlocked>());

    await resumeAfterFreeze(tester, const Duration(minutes: 1, seconds: 1));
    await tester.pumpAndSettle();

    expect(container.read(vaultStateProvider), isA<SessionExpired>());
  });

  group('picking a profile image (#43)', () {
    /// Starts a pick that ends when the returned completer completes.
    Completer<void> startPick(ProviderContainer container) {
      final pick = Completer<void>();
      unawaited(
        container
            .read(systemPickerOpenProvider.notifier)
            .during(() => pick.future),
      );
      return pick;
    }

    testWidgets('defers an immediate lock while the picker is open', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(0);
      // No in-app timeout, so only the background lock could lock it.
      await store.setInactivityTimeout(0);
      final container = await pumpUnlockedApp(tester, store);
      final pick = startPick(container);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
      expect(nativeSync.deadlines.single, const Duration(minutes: 5));

      // Back from the picker: no lock, and the deadline is removed.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      pick.complete();
      await tester.pump(const Duration(minutes: 10));

      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
      expect(nativeSync.deadlinesCleared, greaterThan(0));
    });

    testWidgets('a pick that ends in the background locks then', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(0);
      final container = await pumpUnlockedApp(tester, store);
      final pick = startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      pick.complete();
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<VaultLocked>());
    });

    testWidgets('a pick left open locks after the delay plus five minutes', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(1);
      final container = await pumpUnlockedApp(tester, store);
      startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);

      await tester.pump(const Duration(minutes: 5, seconds: 59));
      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
      expect(nativeSync.deadlines.single, const Duration(minutes: 6));

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<SessionExpired>());
    });

    testWidgets('a pick that ends after the delay locks at once', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(1);
      final container = await pumpUnlockedApp(tester, store);
      final pick = startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 3));
      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());

      // The delay ran out during the pick, so it does not start again.
      pick.complete();
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<SessionExpired>());
    });

    testWidgets('a pick that ends before the delay keeps the delay', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(1);
      final container = await pumpUnlockedApp(tester, store);
      final pick = startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));

      pick.complete();
      await tester.pump(const Duration(seconds: 29));
      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
      // The native key loses the grace too: at most the usual delay.
      expect(nativeSync.deadlines.first, const Duration(minutes: 6));
      expect(nativeSync.deadlines.last, const Duration(seconds: 30));

      // One minute after going to the background, not after the pick.
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(container.read(vaultStateProvider), isA<SessionExpired>());
    });

    testWidgets('never locking in the background stays so while picking', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(-1);
      final container = await pumpUnlockedApp(tester, store);
      startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);

      await tester.pump(const Duration(hours: 1));

      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
      expect(nativeSync.deadlines, isEmpty);
    });

    testWidgets('a pick left open past its grace locks on a late resume', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(1);
      final container = await pumpUnlockedApp(tester, store);
      startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      // Past the delay plus five minutes, with no timer fired (#128).
      await resumeAfterFreeze(tester, const Duration(minutes: 6, seconds: 1));
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<SessionExpired>());
    });

    testWidgets('a pick back within its grace stays unlocked on a late resume', (
      tester,
    ) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(1);
      await store.setInactivityTimeout(0);
      final container = await pumpUnlockedApp(tester, store);
      final pick = startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      await resumeAfterFreeze(tester, const Duration(minutes: 5));
      pick.complete();
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());
    });

    testWidgets('a pick that ended in the background keeps the usual delay '
        'on a late resume', (tester) async {
      final store = FakeVaultStore();
      await store.setBackgroundLockDelayMinutes(5);
      final container = await pumpUnlockedApp(tester, store);
      final pick = startPick(container);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));
      pick.complete();
      await tester.pump();
      expect(container.read(vaultStateProvider), isA<VaultUnlocked>());

      // Five and a half minutes after the pick began: past the usual delay,
      // though within the grace the pick no longer has (#128).
      await resumeAfterFreeze(tester, const Duration(minutes: 5));
      await tester.pumpAndSettle();

      expect(container.read(vaultStateProvider), isA<SessionExpired>());
    });
  });
}
