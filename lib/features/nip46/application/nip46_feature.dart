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

/// Whether NIP-46 can keep running in the background: Android's foreground
/// service (#29). iOS has none, so its switch is hidden there (#49, #54).
final nip46BackgroundSupportedProvider = Provider<bool>(
  (ref) => defaultTargetPlatform == TargetPlatform.android,
);
