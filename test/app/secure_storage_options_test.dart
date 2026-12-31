import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/secure_storage_options.dart';

/// Keychain items stay on this device and never sync (diogel-io/symudol#51).
void main() {
  test('iOS items are this-device-only and not synchronizable', () {
    final options = symudolSecureStorage.iOptions;

    expect(
      options.accessibility,
      KeychainAccessibility.first_unlock_this_device,
    );
    expect(options.synchronizable, isFalse);
    expect(options.toMap()['accessibility'], 'first_unlock_this_device');
  });

  // By default the plugin deletes what it can't read, which would erase the
  // vault (GHSA-qgvj-2c7p-3wm7). Everything else must stay the default, or an
  // existing vault may not be found.
  test('Android never deletes on an error, and keeps the other defaults', () {
    expect(symudolSecureStorage.aOptions.toMap(), {
      ...const FlutterSecureStorage().aOptions.toMap(),
      'resetOnError': 'false',
    });
  });

  test('only erasing broken storage lets the plugin delete on an error', () {
    expect(
      eraseBrokenStorageOptions.toMap(),
      const FlutterSecureStorage().aOptions.toMap(),
    );
    expect(eraseBrokenStorageOptions.toMap()['resetOnError'], 'true');
  });
}
