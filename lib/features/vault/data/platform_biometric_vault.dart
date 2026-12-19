import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:symudol/app/diogel_log.dart';
import 'package:symudol/features/vault/domain/biometric_vault.dart';
import 'package:symudol/features/vault/domain/vault_exceptions.dart';

/// [BiometricVault] over `BiometricVault.kt`, through `MainActivity` (#23),
/// and over the Face ID Keychain item in `AppDelegate.swift` on iOS (#58).
///
/// Holds no state, so it is safe in the vault service that is copied into
/// background isolates. On other platforms biometric unlock is unavailable.
class PlatformBiometricVault implements BiometricVault {
  static const MethodChannel _channel = MethodChannel(
    'io.diogel.symudol/biometric',
  );

  /// The phone platform to answer for. Unset, it is the platform Symudol runs
  /// on, and anything but Android and iOS has no native side.
  final TargetPlatform? platform;

  const PlatformBiometricVault({this.platform});

  TargetPlatform? get _native {
    if (platform != null) return platform;
    if (Platform.isAndroid) return TargetPlatform.android;
    if (Platform.isIOS) return TargetPlatform.iOS;
    return null;
  }

  bool get _hasNativeSide => _native != null;

  @override
  Future<BiometricAvailability> availability() async {
    if (!_hasNativeSide) return BiometricAvailability.unavailable;
    try {
      final value = await _channel.invokeMethod<String>('availability');
      return BiometricAvailability.values.firstWhere(
        (a) => a.name == value,
        orElse: () => BiometricAvailability.unavailable,
      );
    } on MissingPluginException {
      return BiometricAvailability.unavailable;
    }
  }

  @override
  Future<BiometricKind> kind() async {
    // Android's prompt accepts a fingerprint or a face, whichever is set up.
    if (_native != TargetPlatform.iOS) return BiometricKind.fingerprintOrFace;
    try {
      final value = await _channel.invokeMethod<String>('kind');
      return BiometricKind.values.firstWhere(
        (k) => k.name == value,
        orElse: () => BiometricKind.fingerprintOrFace,
      );
    } on MissingPluginException {
      return BiometricKind.fingerprintOrFace;
    } on PlatformException catch (e) {
      // Only the wording depends on it, so fall back to the generic words.
      diogelLog('PlatformBiometricVault: could not read the kind: ${e.code}');
      return BiometricKind.fingerprintOrFace;
    }
  }

  @override
  Future<BiometricWrap> wrap(Uint8List dek) async {
    final result = await _call(
      () => _channel.invokeMapMethod<String, Object?>('wrap', {'dek': dek}),
    );
    return BiometricWrap(
      alias: result!['alias'] as String,
      iv: base64Encode(result['iv'] as Uint8List),
      ciphertext: base64Encode(result['ciphertext'] as Uint8List),
    );
  }

  @override
  Future<Uint8List> unwrap(BiometricWrap wrap) async {
    final dek = await _call(
      () => _channel.invokeMethod<Uint8List>('unwrap', {
        'alias': wrap.alias,
        'iv': base64Decode(wrap.iv),
        'ciphertext': base64Decode(wrap.ciphertext),
      }),
    );
    return dek!;
  }

  @override
  Future<void> deleteKey() async {
    if (!_hasNativeSide) return;
    try {
      await _channel.invokeMethod<void>('deleteKey');
    } on MissingPluginException {
      // No native side: no key.
    }
  }

  Future<T> _call<T>(Future<T> Function() call) async {
    if (!_hasNativeSide) throw const BiometricUnavailableException();
    try {
      return await call();
    } on MissingPluginException {
      throw const BiometricUnavailableException();
    } on PlatformException catch (e) {
      throw switch (e.code) {
        'cancelled' => const BiometricCancelledException(),
        'lockedOut' => const BiometricLockedOutException(),
        'keyInvalidated' => const BiometricKeyInvalidatedException(),
        'unavailable' => const BiometricUnavailableException(),
        _ => BiometricFailedException(e.message ?? e.code),
      };
    }
  }
}
