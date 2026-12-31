import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether this build shows NIP-46 remote signing (#26).
///
/// Android 1.0 hides it in release builds until review, saved permissions,
/// background running and vault-protected session keys land (#27, #28, #29,
/// #32). Debug and profile builds keep it for development. A release build
/// can opt in with `--dart-define=SYMUDOL_ENABLE_NIP46=true`.
const bool kNip46Enabled =
    !kReleaseMode || bool.fromEnvironment('SYMUDOL_ENABLE_NIP46');

/// Whether NIP-46 shows on [platform]: [buildFlag] (this build's
/// [kNip46Enabled]) on Android, and always on iOS, where NIP-46 is the only way
/// to sign for another app (#49).
bool nip46EnabledOn(TargetPlatform platform, {bool buildFlag = kNip46Enabled}) =>
    buildFlag || platform == TargetPlatform.iOS;

/// Whether NIP-46 shows in this build, by [nip46EnabledOn]. A provider so tests
/// can check both states.
final nip46EnabledProvider = Provider<bool>(
  (ref) => nip46EnabledOn(defaultTargetPlatform),
);

/// Whether this build offers notifications about signing requests (#59). Off
/// until Diogel's push service runs and new connections use its relay; a
/// build turns it on with `--dart-define=SYMUDOL_ENABLE_PUSH=true`.
const bool kNip46PushEnabled = bool.fromEnvironment('SYMUDOL_ENABLE_PUSH');

/// The relay Diogel's push service watches. A connection that doesn't use it
/// can't cause a notification.
const String kDiogelRelay = 'wss://relay.diogel.io';

/// Where phones register with Diogel's push service.
final Uri kDiogelPushService = Uri.https('push.diogel.io');

/// Whether the notification setting shows: on iOS, in a build that offers it.
/// Android keeps its own connection instead (#29).
final nip46PushSupportedProvider = Provider<bool>(
  (ref) => kNip46PushEnabled && defaultTargetPlatform == TargetPlatform.iOS,
);

/// Whether NIP-46 can keep running in the background: Android's foreground
/// service (#29). iOS has none, so its switch is hidden there (#49, #54).
final nip46BackgroundSupportedProvider = Provider<bool>(
  (ref) => defaultTargetPlatform == TargetPlatform.android,
);
