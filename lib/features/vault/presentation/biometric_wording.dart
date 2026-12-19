import 'package:flutter/material.dart';

import '../domain/biometric_vault.dart';

// What biometric unlock is called on screen, by what the phone has (#58):
// Android's prompt takes a fingerprint or a face, an iPhone has Face ID or
// Touch ID.

/// The biometric as the object of a sentence: "confirm with Face ID".
String biometricName(BiometricKind kind) => switch (kind) {
  BiometricKind.fingerprintOrFace => 'your fingerprint or face',
  BiometricKind.faceId => 'Face ID',
  BiometricKind.touchId => 'Touch ID',
};

/// The unlock button's label for a screen reader.
String biometricUnlockLabel(BiometricKind kind) => switch (kind) {
  BiometricKind.fingerprintOrFace => 'Unlock with fingerprint or face',
  BiometricKind.faceId => 'Unlock with Face ID',
  BiometricKind.touchId => 'Unlock with Touch ID',
};

/// What to do when nothing is enrolled.
String biometricEnrolHint(BiometricKind kind) => switch (kind) {
  BiometricKind.fingerprintOrFace =>
    'Add a fingerprint or face in Android settings first',
  BiometricKind.faceId => 'Set up Face ID in Settings first',
  BiometricKind.touchId => 'Set up Touch ID in Settings first',
};

/// Why a biometric key stopped working: what changed on the phone.
String biometricChangedReason(BiometricKind kind) => switch (kind) {
  BiometricKind.fingerprintOrFace =>
    "this phone's fingerprints or face changed",
  BiometricKind.faceId => 'Face ID changed on this phone',
  BiometricKind.touchId => 'Touch ID changed on this phone',
};

IconData biometricIcon(BiometricKind kind) => switch (kind) {
  BiometricKind.faceId => Icons.face,
  BiometricKind.fingerprintOrFace || BiometricKind.touchId => Icons.fingerprint,
};
