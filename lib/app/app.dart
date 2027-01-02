import 'dart:async';
import 'diogel_log.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../features/unlock/presentation/unlock_vault_screen.dart';
import '../features/vault/presentation/setup_vault_screen.dart';
import '../features/vault/presentation/storage_error_screen.dart';
import '../features/navigation/presentation/main_navigation_screen.dart';
import '../features/nip55/application/nip55_controller.dart';
import '../features/nip55/application/nip55_providers.dart';
import '../features/nip46/application/nip46_background.dart';
import '../features/nip46/application/nip46_feature.dart';
import '../features/nip46/application/nip46_link_handler.dart';
import '../features/nip46/application/nip46_notification_handler.dart';
import '../features/nip46/application/nip46_providers.dart';
import '../features/nip46/presentation/nip46_connect_approval_screen.dart';
import '../features/nip46/presentation/nip46_identity.dart';
import '../features/nip46/application/nip46_controller.dart';
import '../features/requests/application/approval_providers.dart';
import '../features/vault/application/vault_providers.dart';
import '../features/vault/application/vault_controller.dart';
import '../features/vault/domain/vault_state.dart';
import 'system_picker.dart';
import '../theme/app_theme.dart';

class DiogelApp extends ConsumerStatefulWidget {
  const DiogelApp({super.key});

  @override
  ConsumerState<DiogelApp> createState() => DiogelAppState();
}

class DiogelAppState extends ConsumerState<DiogelApp>
    with WidgetsBindingObserver {
  /// The app's only navigator: screens pushed from Settings or Accounts, and
  /// dialogs, sit above `home` on it.
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();

  /// nostrconnect: links from other apps (#31).
  Nip46LinkHandler? _nip46Links;
  Nip46NotificationHandler? _nip46Notifications;
  Timer? _inactivityTimer;
  Timer? _backgroundLockTimer;

  /// When the background lock is due. Android can freeze or delay Symudol
  /// in the background, so the timer may not have fired by the time it
  /// resumes; resuming checks this too (#128). Wall time, which keeps
  /// counting while the phone sleeps.
  DateTime? _backgroundLockDueAt;

  /// An overdue background lock is under way: the native deadline stays
  /// until the vault has locked (#128).
  bool _overdueLockPending = false;

  /// Locks at the usual delay plus [pickingLockGrace] while an image pick is
  /// still open (#43).
  Timer? _pickingGraceTimer;

  /// The background lock delay ran out while an image was being picked, so
  /// the lock applies as soon as the pick ends (#43).
  bool _lockDueAfterPick = false;

  /// When the lock was deferred for an image pick, so a pick that ends
  /// early can give the native key the rest of the usual delay (#43).
  DateTime? _pickDeferredAt;
  bool _inBackground = false;

  /// Symudol reached `paused` since it last resumed. iOS freezes a paused
  /// app's sockets, so resuming then replaces every relay connection (#54).
  /// A return from `inactive` alone, such as from the Face ID sheet, does
  /// not.
  bool _pausedSinceResume = false;

  /// The Android foreground service was started for this time in the
  /// background, so the relay connections stayed alive (#29, #54).
  bool _serviceKeptRelaysAlive = false;

  /// Keeps an iOS background task while a NIP-46 response is in flight (#54).
  Nip46PublishGrace? _nip46PublishGrace;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Off Android the NIP-55 gateway is a no-op, so this returns at once (#48).
      ref.read(nip55ControllerProvider.notifier).consumePendingNativeIntent();
      _startNip46Links();
      _startNip46Notifications();
    });
  }

  /// Handles nostrconnect: links, in a build that shows NIP-46 (#26, #31).
  void _startNip46Links() {
    final handler = Nip46LinkHandler(
      links: ref.read(nip46LinksProvider),
      enabled: ref.read(nip46EnabledProvider),
      isUnlocked: () =>
          mounted &&
          ref.read(vaultControllerProvider).vaultState is VaultUnlocked,
      // Read only once a link is handled: creating the controller opens its
      // relays (#26).
      hasPendingApproval: () =>
          ref.exists(nip46ControllerProvider) &&
          ref.read(nip46ControllerProvider).pendingApproval != null,
      importLink: (uri) => ref
          .read(nip46ControllerProvider.notifier)
          .importNostrconnectToken(uri),
      openApproval: () {
        final navigator = _navigatorKey.currentState;
        if (navigator != null) openNip46ConnectApproval(navigator);
      },
      showMessage: (message) => _messengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(message)),
      ),
    );
    _nip46Links = handler;
    unawaited(handler.start());
  }

  /// Follows taps on notifications, in a build that has them (#62).
  void _startNip46Notifications() {
    if (!ref.read(nip46PushSupportedProvider)) return;
    final handler = Nip46NotificationHandler(
      notifications: ref.read(nip46NotificationsProvider),
      isUnlocked: () =>
          mounted &&
          ref.read(vaultControllerProvider).vaultState is VaultUnlocked,
      hasPendingRequest: () => ref.read(hasPendingApprovalProvider),
      showMessage: (message) => _messengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(message)),
      ),
    );
    _nip46Notifications = handler;
    unawaited(handler.start());
  }

  /// Says which identity a refused NIP-46 request needs: the client only
  /// learns that another one is selected.
  void _handleNip46IdentityRefusal(
    Nip46IdentityRefusal? previous,
    Nip46IdentityRefusal? refusal,
  ) {
    if (refusal == null || identical(previous, refusal)) return;
    String? clientName;
    for (final session in ref.read(nip46ControllerProvider).sessions) {
      if (session.id == refusal.sessionId) clientName = session.clientName;
    }
    // Replaces the last one, so a client that keeps asking can't queue them.
    _messengerKey.currentState
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            nip46IdentityRefusalMessage(
              clientName: clientName,
              identityPubkey: refusal.identityPubkey,
              identities: ref.read(vaultControllerProvider).identities,
            ),
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
  }

  @override
  void dispose() {
    _inactivityTimer?.cancel();
    _backgroundLockTimer?.cancel();
    _pickingGraceTimer?.cancel();
    _nip46Links?.dispose();
    _nip46Notifications?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @visibleForTesting
  void resetInactivityTimerThrottled() {
    _resetInactivityTimer(force: true);
  }

  DateTime _lastInactivityReset = DateTime.fromMillisecondsSinceEpoch(0);

  /// Restarts the inactivity timer. A touch does so at most every 5 s;
  /// [force] is for anything else, which must not be dropped because the
  /// user touched the screen just before, as entering the PIN does
  /// (GHSA-r5rw-vx4p-jj56).
  void _resetInactivityTimer({bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        now.difference(_lastInactivityReset) < const Duration(seconds: 5)) {
      return;
    }
    _lastInactivityReset = now;

    _inactivityTimer?.cancel();
    final vaultControllerState = ref.read(vaultControllerProvider);
    if (vaultControllerState.vaultState is VaultUnlocked) {
      final timeoutMinutes = vaultControllerState.inactivityTimeoutMinutes;
      if (timeoutMinutes > 0) {
        diogelLog('Resetting inactivity timer: $timeoutMinutes minutes');
        _inactivityTimer = Timer(Duration(minutes: timeoutMinutes), () {
          if (!mounted) return;
          diogelLog('Inactivity timer expired');
          ref.read(vaultControllerProvider.notifier).expireSession();
        });
      }
    }
  }

  /// Starts NIP-46 on unlock when a client is connected, so it runs without
  /// Remote Signer being opened first (#29). Never in a build that hides it
  /// (#26), and not with no session, so no relay is opened for nothing.
  Future<void> _startNip46IfConnected() async {
    if (!ref.read(nip46EnabledProvider) ||
        ref.exists(nip46ControllerProvider)) {
      return;
    }
    try {
      // Counted without the vault key, which the controller hands over (#32).
      final count = await ref.read(nip46SessionStoreProvider).countSessions();
      if (!mounted || count == 0) return;
      ref.read(nip46ControllerProvider);
    } catch (e) {
      diogelLog('Could not start NIP-46 on unlock', error: e);
    }
  }

  void _scheduleBackgroundLock() {
    _backgroundLockTimer?.cancel();
    _backgroundLockDueAt = null;
    _pickingGraceTimer?.cancel();
    _inactivityTimer?.cancel();

    final vaultControllerState = ref.read(vaultControllerProvider);
    if (vaultControllerState.vaultState is! VaultUnlocked) {
      return;
    }

    final delayMinutes = vaultControllerState.backgroundLockDelayMinutes;
    final nativeSync = ref.read(nip55NativeSyncProvider);

    // A NIP-55 approval flow intentionally bounces between another app,
    // Symudol's bridge Activity, and Flutter. Treat that as active work, not
    // ordinary backgrounding, otherwise an "immediate" background-lock setting
    // can lock the vault halfway through a signing request. The deferral is
    // bounded: a review times out, and once the request settles the lock is
    // scheduled again (_handleNip55Changed). The native key gets a deadline
    // covering both, in case the engine goes before then (#9).
    if (ref.read(nip55ControllerProvider).hasPendingExternalRequest) {
      diogelLog('Deferring background lock while NIP-55 request is active');
      if (delayMinutes >= 0) {
        final nip55 = ref.read(nip55ControllerProvider.notifier);
        final expiresAt = nip55.pendingReviewExpiresAt;
        final reviewLeft = expiresAt == null
            ? nip55.reviewTimeout
            : expiresAt.difference(DateTime.now());
        final deadline =
            (reviewLeft.isNegative ? Duration.zero : reviewLeft) +
            Duration(minutes: delayMinutes);
        _backgroundLockDueAt = clock.now().add(deadline);
        unawaited(nativeSync.setLockDeadline(deadline));
      }
      return;
    }

    diogelLog('Scheduling background lock: $delayMinutes minutes');
    if (delayMinutes == -1) {
      return;
    }

    // The photo picker or camera the user opened from Edit profile sends
    // Symudol to the background; locking then would close Edit profile and
    // lose the edit (#43). The usual delay still runs from now: if it ends
    // during the pick, the lock applies when the pick ends. A pick still
    // open [pickingLockGrace] after the delay locks anyway, and the native
    // key gets that deadline.
    if (ref.read(systemPickerOpenProvider)) {
      final delay = Duration(minutes: delayMinutes);
      diogelLog('Deferring background lock while an image is picked');
      _lockDueAfterPick = false;
      _pickDeferredAt = clock.now();
      _backgroundLockDueAt = clock.now().add(delay + pickingLockGrace);
      unawaited(nativeSync.setLockDeadline(delay + pickingLockGrace));
      _backgroundLockTimer = Timer(delay, () {
        if (!mounted) return;
        if (ref.read(systemPickerOpenProvider)) {
          _lockDueAfterPick = true;
        } else {
          _lockInBackground(delayMinutes);
        }
      });
      _pickingGraceTimer = Timer(delay + pickingLockGrace, () {
        if (!mounted) return;
        diogelLog('Image pick outlasted the background lock');
        ref.read(vaultControllerProvider.notifier).expireSession();
      });
      return;
    }

    if (delayMinutes == 0) {
      diogelLog('Background lock delay is 0, locking immediately');
      ref.read(vaultControllerProvider.notifier).lock();
      return;
    }

    unawaited(nativeSync.setLockDeadline(Duration(minutes: delayMinutes)));
    _backgroundLockDueAt = clock.now().add(Duration(minutes: delayMinutes));
    _backgroundLockTimer = Timer(Duration(minutes: delayMinutes), () {
      if (!mounted) return;
      diogelLog('Background lock timer expired');
      ref.read(vaultControllerProvider.notifier).expireSession();
    });
  }

  /// How much longer than the background lock delay the vault stays
  /// unlocked while the user picks an image (#43).
  static const Duration pickingLockGrace = Duration(minutes: 5);

  /// Applies the background lock: a zero delay locks, a timed one expires
  /// the session, as when no pick deferred it.
  void _lockInBackground(int delayMinutes) {
    final vault = ref.read(vaultControllerProvider.notifier);
    if (delayMinutes == 0) {
      vault.lock();
    } else {
      vault.expireSession();
    }
  }

  /// Locks on resume if the background lock fell due while its timer did
  /// not fire (#128).
  ///
  /// The lock reaches the native key only after a few awaits, so the native
  /// key is cleared here first.
  void _applyOverdueBackgroundLock() {
    final dueAt = _backgroundLockDueAt;
    _backgroundLockDueAt = null;
    if (dueAt == null || clock.now().isBefore(dueAt)) return;
    final vaultControllerState = ref.read(vaultControllerProvider);
    if (vaultControllerState.vaultState is! VaultUnlocked) return;
    final delayMinutes = vaultControllerState.backgroundLockDelayMinutes;
    if (delayMinutes < 0) return;
    diogelLog('Background lock fell due while in the background');
    _overdueLockPending = true;
    unawaited(ref.read(nip55NativeSyncProvider).clearActiveKey());
    _lockInBackground(delayMinutes);
  }

  void _cancelLockTimers() {
    _inactivityTimer?.cancel();
    _backgroundLockTimer?.cancel();
    _backgroundLockDueAt = null;
    _overdueLockPending = false;
    _pickingGraceTimer?.cancel();
    _lockDueAfterPick = false;
  }

  void _handleVaultControllerChanged(
    VaultControllerState? previous,
    VaultControllerState next,
  ) {
    final previousWasUnlocked = previous?.vaultState is VaultUnlocked;
    final isUnlocked = next.vaultState is VaultUnlocked;

    // The vault was wiped (#20): Trusted apps must not show stale grants. One
    // that couldn't be read was never seen as a vault, so erasing it shows only
    // as the storage error ending.
    if (next.vaultState is NoVault &&
        !next.storageUnreadable &&
        previous != null &&
        (previous.vaultState is! NoVault || previous.storageUnreadable)) {
      ref.invalidate(nip55PermissionControllerProvider);
      _nip46Links?.onVaultWiped();
      // Here too, not only in Nip46PushRegistration: a wipe from Forgot PIN can
      // come before any unlock, with no connection's key read to remove it with
      // (#59).
      if (ref.read(nip46PushSupportedProvider)) {
        unawaited(ref.read(nip46PushProvider).unregister());
      }
    }

    if (!isUnlocked) {
      _nip46Notifications?.onLocked();
      _cancelLockTimers();
      // Swapping `home` only replaces the root route: anything pushed while
      // unlocked would stay above the unlock screen (#123). A lock overrides
      // PopScope (popUntil skips it), so unsaved edits are dropped.
      if (previousWasUnlocked) {
        _navigatorKey.currentState?.popUntil((route) => route.isFirst);
      }
      return;
    }

    if (!previousWasUnlocked) {
      unawaited(_startNip46IfConnected());
      unawaited(_nip46Links?.onUnlocked());
      unawaited(_nip46Notifications?.onShown());
    }

    // Handle NIP-55 resume after unlock
    final nip55State = ref.read(nip55ControllerProvider);
    if (nip55State.isWaitingForUnlock) {
      diogelLog('Vault unlocked while NIP-55 request is pending. Resuming...');
      ref.read(nip55ControllerProvider.notifier).resumePendingAfterUnlock();
    }

    final timeoutChanged =
        previous != null &&
        previous.inactivityTimeoutMinutes != next.inactivityTimeoutMinutes;

    // An unlock can finish after Symudol went to the background, as checking
    // the PIN takes a moment. Leaving found the vault locked and scheduled
    // nothing, so the background lock starts now (GHSA-r5rw-vx4p-jj56).
    // After the resume above, so a request waiting for this unlock still
    // defers it.
    if (_inBackground) {
      if (!previousWasUnlocked) _scheduleBackgroundLock();
      return;
    }

    if (!previousWasUnlocked || timeoutChanged) {
      _resetInactivityTimer(force: true);
    }
  }

  /// An image pick ended while still in the background: the lock applies
  /// now if the delay already ran out, or when its timer ends (#43).
  void _handlePickingChanged(bool? previous, bool next) {
    if (!_inBackground || previous != true || next) return;
    _pickingGraceTimer?.cancel();
    final delayMinutes = ref
        .read(vaultControllerProvider)
        .backgroundLockDelayMinutes;
    if (_lockDueAfterPick) {
      _lockDueAfterPick = false;
      _lockInBackground(delayMinutes);
      return;
    }
    // The grace no longer applies: the native key, and a resume after a
    // freeze (#128), get only what is left of the usual delay, as the Dart
    // timer does.
    final since = _pickDeferredAt;
    if (since != null && delayMinutes >= 0) {
      _backgroundLockDueAt = since.add(Duration(minutes: delayMinutes));
    }
    if (since != null && delayMinutes > 0) {
      final left =
          Duration(minutes: delayMinutes) - clock.now().difference(since);
      unawaited(
        ref
            .read(nip55NativeSyncProvider)
            .setLockDeadline(left.isNegative ? Duration.zero : left),
      );
    }
  }

  /// A NIP-55 request settled (or its review timed out) while in the
  /// background: the deferred background lock applies now.
  void _handleNip55Changed(Nip55State? previous, Nip55State next) {
    if (_inBackground &&
        previous?.hasPendingExternalRequest == true &&
        !next.hasPendingExternalRequest) {
      _scheduleBackgroundLock();
    }
  }

  Nip46PublishGrace _publishGrace() => _nip46PublishGrace ??= Nip46PublishGrace(
    task: ref.read(nip46BackgroundTaskProvider),
    isBusy: () =>
        mounted &&
        ref.exists(nip46ControllerProvider) &&
        (ref.read(nip46ControllerProvider.notifier).hasResponseInFlight ||
            ref.read(nip46RelayServiceProvider).hasUnacknowledgedPublishes),
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    diogelLog('App lifecycle state changed: $state');

    if (state == AppLifecycleState.detached) {
      diogelLog('App is detaching: locking the vault');
      _cancelLockTimers();
      // Without the engine nothing would lock later; locking also clears the
      // native key. MainActivity.onDestroy clears it too, as the guarantee (#9).
      if (ref.read(vaultControllerProvider).vaultState is VaultUnlocked) {
        ref.read(vaultControllerProvider.notifier).lock();
      }
      return;
    }

    if (state == AppLifecycleState.paused) _pausedSinceResume = true;

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // Leaving passes through hidden then paused, and coming back from
      // paused through hidden again: only the first starts the delay, or a
      // return would restart it just before resuming checks it (#128).
      if (_inBackground) return;
      _inBackground = true;
      _scheduleBackgroundLock();
      // Keeps the relays open while Symudol is away, if the user wants it
      // (#29). Only if NIP-46 has started.
      if (ref.exists(nip46ControllerProvider) &&
          ref.read(nip46ControllerProvider.notifier).wantsBackgroundService) {
        _serviceKeptRelaysAlive = true;
        unawaited(ref.read(nip46BackgroundProvider).start());
      }
      // On iOS, a response being answered may still reach its relay before
      // the app is frozen (#54).
      if (ref.exists(nip46ControllerProvider)) {
        unawaited(_publishGrace().finishInFlight());
      }
    } else if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive) {
      _inBackground = false;
      _applyOverdueBackgroundLock();
      _backgroundLockTimer?.cancel();
      _pickingGraceTimer?.cancel();
      _lockDueAfterPick = false;
      // An overdue lock keeps the native deadline, which has passed or
      // soon will; locking removes it with the key.
      if (!_overdueLockPending) {
        unawaited(ref.read(nip55NativeSyncProvider).clearLockDeadline());
      }
      // A fingerprint may have been added in Android settings meanwhile, so
      // Settings and the unlock screen show what the phone can do now (#23).
      unawaited(
        ref.read(vaultControllerProvider.notifier).refreshBiometricUnlock(),
      );
      // Relays dropped while in the background reconnect now rather than
      // after their back-off (#30). Only if NIP-46 has started at all. After
      // `paused` every connection is replaced, as iOS leaves frozen sockets
      // looking open, unless Android's service kept them alive (#54).
      if (state == AppLifecycleState.resumed) {
        unawaited(_nip46Notifications?.onShown());
        final force = _pausedSinceResume && !_serviceKeptRelaysAlive;
        _pausedSinceResume = false;
        _serviceKeptRelaysAlive = false;
        if (ref.exists(nip46RelayServiceProvider)) {
          unawaited(
            ref.read(nip46RelayServiceProvider).reconnectAll(force: force),
          );
        }
      }
      // In the foreground the app keeps itself running (#29).
      if (ref.exists(nip46BackgroundProvider)) {
        unawaited(ref.read(nip46BackgroundProvider).stop());
      }
      // Force reset on resume regardless of throttle
      _resetInactivityTimer(force: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    diogelLog('App build');
    ref.listen(vaultControllerProvider, _handleVaultControllerChanged);
    ref.listen(nip55ControllerProvider, _handleNip55Changed);
    ref.listen(systemPickerOpenProvider, _handlePickingChanged);
    ref.listen(hasPendingApprovalProvider, (_, pending) {
      if (pending) _nip46Notifications?.onRequestPending();
    });
    ref.listen<Nip46IdentityRefusal?>(
      nip46IdentityRefusalProvider,
      _handleNip46IdentityRefusal,
    );

    final controllerState = ref.watch(vaultControllerProvider);
    final vaultState = controllerState.vaultState;
    final isLoading = controllerState.isLoading;

    return Listener(
      onPointerDown: (_) => _resetInactivityTimer(),
      onPointerMove: (_) => _resetInactivityTimer(),
      child: MaterialApp(
        navigatorKey: _navigatorKey,
        scaffoldMessengerKey: _messengerKey,
        title: 'Symudol',
        theme: DiogelTheme.darkTheme,
        home: isLoading && vaultState is NoVault
            ? const Scaffold(body: Center(child: CircularProgressIndicator()))
            : _getHome(
                vaultState,
                storageUnreadable: controllerState.storageUnreadable,
              ),
      ),
    );
  }

  Widget _getHome(VaultState state, {required bool storageUnreadable}) {
    return switch (state) {
      NoVault() when storageUnreadable => const StorageErrorScreen(),
      NoVault() => const SetupVaultScreen(),
      VaultLocked() || SessionExpired() => const UnlockVaultScreen(),
      VaultUnlocked() => const MainNavigationScreen(),
    };
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const DiogelApp();
  }
}
