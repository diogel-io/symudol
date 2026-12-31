import 'dart:async';

import 'package:symudol/features/nip46/data/dart_nip46_crypto.dart';
import 'package:symudol/features/nip46/data/dart_nip46_relay_service.dart';
import 'package:symudol/features/nip46/data/http_nip46_push_service.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_background.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_background_task.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_links.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_notifications.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_push.dart';
import 'package:symudol/features/nip46/data/secure_storage_nip46_session_store.dart';
import 'package:symudol/features/nip46/domain/nip46_pending_method_request.dart';
import 'package:symudol/features/nip46/domain/nip46_session_store.dart';
import 'package:symudol/features/profile/application/own_relay_list.dart';
import 'package:symudol/features/signing/data/dart_nostr_crypto_service.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/domain/vault_state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'nip46_background.dart';
import 'nip46_controller.dart';
import 'nip46_feature.dart';
import 'nip46_link_handler.dart';
import 'nip46_notification_handler.dart';
import 'nip46_push.dart';
import 'nip46_push_registration.dart';

final nip46RelayServiceProvider = Provider<Nip46RelayService>((ref) {
  final service = DartNip46RelayService();
  ref.onDispose(service.dispose);
  return service;
});

final nip46SessionStoreProvider = Provider<Nip46SessionStore>((ref) {
  return SecureStorageNip46SessionStore();
});

final nip46CryptoProvider = Provider<DartNip46Crypto>((ref) {
  return const DartNip46Crypto(DartNostrCryptoService());
});

/// The Android foreground service and request notices (#29). A no-op where
/// nothing answers its channel.
final nip46BackgroundProvider = Provider<MethodChannelNip46Background>(
  (ref) => MethodChannelNip46Background(),
);

/// The iOS background task that lets a response in flight finish when
/// Symudol leaves the foreground (#54). A no-op elsewhere: Android keeps
/// running through its foreground service instead.
final nip46BackgroundTaskProvider = Provider<Nip46BackgroundTask>(
  (ref) => defaultTargetPlatform == TargetPlatform.iOS
      ? const MethodChannelNip46BackgroundTask()
      : const NoopNip46BackgroundTask(),
);

/// iOS notifications about waiting requests (#53). A no-op on Android, which
/// keeps its own connection.
final nip46PushProvider = Provider<Nip46Push>(
  (ref) => defaultTargetPlatform == TargetPlatform.iOS
      ? const MethodChannelNip46Push()
      : const NoopNip46Push(),
);

/// Taps on iOS notifications (#62).
final nip46NotificationsProvider = Provider<Nip46Notifications>(
  (ref) => MethodChannelNip46Notifications(),
);

/// Whether iOS lets Symudol show notifications, read when the setting shows.
final nip46PushPermissionProvider =
    FutureProvider.autoDispose<Nip46PushPermission>(
      (ref) => ref.watch(nip46PushProvider).permission(),
    );

/// Diogel's push service (#59).
final nip46PushServiceProvider = Provider<Nip46PushService>(
  (ref) => HttpNip46PushService(
    baseUrl: kDiogelPushService,
    crypto: ref.watch(nip46CryptoProvider),
  ),
);

/// nostrconnect: links from other apps (#31). Never has a link where nothing
/// answers its channel.
final nip46LinksProvider = Provider<Nip46Links>(
  (ref) => MethodChannelNip46Links(),
);

final nip46ControllerProvider =
    StateNotifierProvider<Nip46Controller, Nip46State>((ref) {
      final background = ref.watch(nip46BackgroundProvider);
      final controller = Nip46Controller(
        sessionStore: ref.watch(nip46SessionStoreProvider),
        vaultService: ref.watch(vaultServiceProvider),
        vaultController: ref.watch(vaultControllerProvider.notifier),
        relayService: ref.watch(nip46RelayServiceProvider),
        crypto: ref.watch(nip46CryptoProvider),
        ownRelays: (pubkey) => pubkey == null
            ? null
            : ref.read(ownRelayListProvider(pubkey)).knownEntries,
        notifier: background,
        backgroundSupported: ref.watch(nip46BackgroundSupportedProvider),
        notifyRelay: ref.watch(nip46PushSupportedProvider)
            ? kDiogelRelay
            : null,
      );
      // Stop on the service's notification turns the setting off: the user
      // no longer wants remote signing in the background.
      final stops = background.stopRequests.listen(
        (_) => controller.setRunInBackground(false),
      );
      ref.onDispose(stops.cancel);
      // The service stops once nothing needs it, such as when a client logs
      // out of the last session while Symudol is in the background.
      var wanted = controller.wantsBackgroundService;
      final removeServiceWatch = controller.addListener((_) {
        final now = controller.wantsBackgroundService;
        if (wanted && !now) unawaited(background.stop());
        wanted = now;
      }, fireImmediately: false);
      ref.onDispose(removeServiceWatch);
      final queue = ref.read(nip46ReviewQueueProvider.notifier);
      final removeListener = controller.addListener(
        (state) => queue.state = state.pendingMethodRequests,
        fireImmediately: false,
      );
      ref.onDispose(() {
        removeListener();
        queue.state = const [];
      });
      if (ref.watch(nip46PushSupportedProvider)) {
        final registration = Nip46PushRegistration(
          push: ref.watch(nip46PushProvider),
          service: ref.watch(nip46PushServiceProvider),
          relay: kDiogelRelay,
        );
        ref.onDispose(controller.addListener(registration.update));
        // The phone may be online again, or notifications allowed in iOS
        // Settings.
        final lifecycle = AppLifecycleListener(
          onResume: () {
            ref.invalidate(nip46PushPermissionProvider);
            registration.retry();
          },
        );
        ref.onDispose(lifecycle.dispose);
        ref.listen(vaultControllerProvider, (previous, next) {
          if (next.vaultState is VaultUnlocked &&
              previous?.vaultState is! VaultUnlocked) {
            registration.refresh();
          }
        });
      }
      final refusal = ref.read(nip46IdentityRefusalProvider.notifier);
      ref.onDispose(
        controller.addListener(
          (state) => refusal.state = state.identityRefusal,
          fireImmediately: false,
        ),
      );
      return controller;
    });

/// The NIP-46 requests waiting for review, oldest first, as the controller
/// last published them (diogel-io/symudol#27).
///
/// The home shell and the Approval screen watch this, never
/// [nip46ControllerProvider]: creating the controller opens its relays, which
/// must only happen once Remote Signer is used (#26). A request can only be
/// queued once the controller exists, so approving one can read it.
final nip46ReviewQueueProvider = StateProvider<List<Nip46PendingMethodRequest>>(
  (ref) => const [],
);

/// The latest request refused because another identity is selected, as the
/// controller last published it. The app watches this to tell the user, for
/// the same reason as [nip46ReviewQueueProvider].
final nip46IdentityRefusalProvider = StateProvider<Nip46IdentityRefusal?>(
  (ref) => null,
);
