import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../theme/tokens.dart';
import '../../settings/presentation/widgets/wipe_vault_dialog.dart';
import '../application/vault_providers.dart';

/// Shown when start-up can't read the phone's secure storage
/// (GHSA-qgvj-2c7p-3wm7).
///
/// There may be a vault, so setup is not offered. Nothing is deleted unless
/// the user erases it here, through the same confirmation as Settings.
class StorageErrorScreen extends ConsumerWidget {
  const StorageErrorScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(DiogelSpacing.space6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline,
                  size: 48,
                  color: DiogelColors.stateError,
                ),
                const SizedBox(height: DiogelSpacing.space6),
                Text(
                  "Symudol can't open its storage",
                  style: textTheme.headlineSmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: DiogelSpacing.space4),
                Text(
                  "Your phone didn't let Symudol read the storage that holds "
                  'your keys. Nothing has been deleted. Try again, or restart '
                  'your phone and open Symudol again.',
                  style: textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: DiogelSpacing.space8),
                FilledButton(
                  onPressed: () =>
                      ref.read(vaultControllerProvider.notifier).initialize(),
                  child: const Text('Try again'),
                ),
                const SizedBox(height: DiogelSpacing.space8),
                Text(
                  'If it never opens, you can erase Symudol and set it up '
                  "again. Any key you haven't backed up elsewhere will be "
                  "lost. If erasing doesn't work, uninstall Symudol and "
                  'install it again.',
                  style: textTheme.bodySmall?.copyWith(
                    color: DiogelColors.textSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: DiogelSpacing.space2),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: DiogelColors.stateError,
                  ),
                  onPressed: () => confirmAndWipeVault(context, ref),
                  child: const Text('Erase and start again'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
