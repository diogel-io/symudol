import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The secure storage every Symudol store uses by default.
///
/// On iOS, items are readable after the phone's first unlock since boot and
/// stay on this device: an encrypted backup restores them only to the same
/// phone, and iCloud Keychain never syncs them (#51). On Android the manifest
/// excludes backups (#15).
///
/// `resetOnError: false`: by default the Android plugin answers a read it
/// can't decrypt by deleting the entry, every entry or the storage key, which
/// would erase the vault without asking (GHSA-qgvj-2c7p-3wm7). The error is
/// reported instead, and only the user erases a vault that can't be read.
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
  aOptions: AndroidOptions(resetOnError: false),
);

/// Android options for erasing storage whose key is broken: without them the
/// plugin fails before it deletes anything. Only for a wipe, and only once
/// the ordinary delete has failed: the plugin keeps the options it first
/// succeeds with until the app restarts.
const eraseBrokenStorageOptions = AndroidOptions(resetOnError: true);
