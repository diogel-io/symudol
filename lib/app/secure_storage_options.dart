import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The secure storage every Symudol store uses by default.
///
/// On iOS, items are readable after the phone's first unlock since boot and
/// stay on this device: an encrypted backup restores them only to the same
/// phone, and iCloud Keychain never syncs them (#51). Android keeps the
/// plugin's defaults; there backups are excluded by the manifest (#15).
///
/// `first_unlock_this_device` rather than `unlocked_this_device`: the items
/// are already encrypted under the PIN-derived key, and the stricter level
/// would block any work while the phone is locked, which the iOS background
/// design (diogel-io/workspace#41) may need.
const symudolSecureStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
    synchronizable: false,
  ),
);
