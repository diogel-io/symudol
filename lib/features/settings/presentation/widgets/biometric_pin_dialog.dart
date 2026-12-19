import 'package:flutter/material.dart';

import '../../../vault/domain/biometric_vault.dart';
import '../../../vault/presentation/biometric_wording.dart';
import 'confirm_pin_dialog.dart';

/// Asks for the current PIN before biometric unlock is turned on (#23).
///
/// Pops the 6-digit PIN, or `null` if cancelled. The PIN is checked by the
/// vault like an unlock, so a wrong one counts towards the lockout.
class BiometricPinDialog extends StatelessWidget {
  /// Which biometric the phone has, for the wording (#58).
  final BiometricKind kind;

  const BiometricPinDialog({
    super.key,
    this.kind = BiometricKind.fingerprintOrFace,
  });

  @override
  Widget build(BuildContext context) {
    return ConfirmPinDialog(
      title: 'Turn on biometric unlock',
      message:
          'Enter your PIN, then confirm with ${biometricName(kind)}. '
          'Symudol still asks for the PIN after a restart or every 72 hours.',
      fieldKey: const Key('biometricPinField'),
    );
  }
}
