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

  test('Android keeps the plugin defaults', () {
    expect(
      symudolSecureStorage.aOptions.toMap(),
      const FlutterSecureStorage().aOptions.toMap(),
    );
  });
}
