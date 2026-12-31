import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../theme/tokens.dart';
import '../../vault/application/kdf_benchmark.dart';
import '../../vault/domain/vault_crypto_service.dart';

/// Times the PIN's Argon2id derivation at each setting in
/// [kdfBenchmarkLadder], so its cost can be measured on an iPhone without a
/// Mac (#57). Only in builds made with `SYMUDOL_KDF_BENCHMARK`.
///
/// It uses a fixed dummy PIN and salt, and never reads the vault or any key.
/// The results are meant to be screenshotted and recorded in
/// `documentation/pin-protection.md`.
class KdfBenchmarkScreen extends ConsumerStatefulWidget {
  const KdfBenchmarkScreen({super.key});

  @override
  ConsumerState<KdfBenchmarkScreen> createState() => _KdfBenchmarkScreenState();
}

class _KdfBenchmarkScreenState extends ConsumerState<KdfBenchmarkScreen> {
  bool _running = false;
  String? _progress;
  List<KdfBenchmarkResult>? _results;
  String? _error;

  Future<void> _start() async {
    setState(() {
      _running = true;
      _results = null;
      _error = null;
      _progress = null;
    });
    try {
      final results = await runKdfBenchmark(
        timer: ref.read(kdfTimerProvider),
        onRun: (params, run) {
          if (!mounted) return;
          setState(() {
            _progress =
                '${kdfParamsLabel(params)}, run $run of $kdfBenchmarkRuns';
          });
        },
      );
      if (!mounted) return;
      setState(() => _results = results);
    } catch (e) {
      // SR-21: the type only, never the message.
      if (!mounted) return;
      setState(() => _error = 'The measurement failed (${e.runtimeType}).');
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final results = _results;
    return Scaffold(
      appBar: AppBar(title: const Text('Measure unlock speed')),
      body: ListView(
        padding: const EdgeInsets.all(DiogelSpacing.space4),
        children: [
          Text(
            'Times the PIN key derivation (Argon2id) $kdfBenchmarkRuns times at '
            'each setting and shows the median. It uses a dummy PIN and does '
            'not touch your vault. Keep Symudol open until it finishes; it '
            'can take a minute or two.',
            style: textTheme.bodyMedium,
          ),
          const SizedBox(height: DiogelSpacing.space2),
          Text(
            'Default for new vaults: '
            '${kdfParamsLabel(VaultKdfParams.defaultParams)}. '
            'Target: a median of 1.5 s or less.',
            key: const Key('kdfBenchmarkDefault'),
            style: textTheme.bodySmall?.copyWith(
              color: DiogelColors.textSecondary,
            ),
          ),
          const SizedBox(height: DiogelSpacing.space4),
          FilledButton(
            key: const Key('kdfBenchmarkStart'),
            onPressed: _running ? null : _start,
            child: Text(results == null ? 'Start' : 'Run again'),
          ),
          if (_running) ...[
            const SizedBox(height: DiogelSpacing.space4),
            const LinearProgressIndicator(),
            const SizedBox(height: DiogelSpacing.space2),
            Text(
              _progress ?? 'Starting…',
              key: const Key('kdfBenchmarkProgress'),
              style: textTheme.bodySmall,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: DiogelSpacing.space4),
            Text(
              _error!,
              style: textTheme.bodyMedium?.copyWith(
                color: DiogelColors.stateError,
              ),
            ),
          ],
          if (results != null) ...[
            const SizedBox(height: DiogelSpacing.space4),
            for (final result in results) _ResultRow(result),
          ],
        ],
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow(this.result);

  final KdfBenchmarkResult result;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: DiogelSpacing.space3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${kdfParamsLabel(result.params)}: median ${result.medianMs} ms',
            style: textTheme.titleSmall,
          ),
          Text(
            'Runs: ${result.runsMs.join(', ')} ms',
            style: textTheme.bodySmall?.copyWith(
              color: DiogelColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
