import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/pointycastle_vault_crypto_service.dart';
import '../domain/vault_crypto_service.dart';

/// Whether this build shows the "Measure unlock speed" screen (#57).
///
/// Off unless built with `--dart-define=SYMUDOL_KDF_BENCHMARK=true`, which the
/// TestFlight workflow's `kdf_benchmark` input adds. A build made that way is
/// for measuring only and is never submitted to the App Store
/// (`documentation/releasing.md`).
const bool kKdfBenchmarkEnabled = bool.fromEnvironment('SYMUDOL_KDF_BENCHMARK');

/// [kKdfBenchmarkEnabled], as a provider so tests can check both states.
final kdfBenchmarkEnabledProvider = Provider<bool>(
  (ref) => kKdfBenchmarkEnabled,
);

/// The Argon2id settings timed, strongest first (#16, #57). The first is
/// [VaultKdfParams.defaultParams]; the rest are the steps down
/// `documentation/pin-protection.md` names.
const kdfBenchmarkLadder = [
  VaultKdfParams(memory: 64 * 1024, iterations: 3),
  VaultKdfParams(memory: 46 * 1024, iterations: 2),
  VaultKdfParams(memory: 32 * 1024, iterations: 3),
  VaultKdfParams(memory: 19 * 1024, iterations: 2),
];

/// Derivations timed per setting; the median is reported.
const kdfBenchmarkRuns = 5;

/// Times one key derivation with the given params, in milliseconds.
typedef KdfTimer = Future<int> Function(VaultKdfParams params);

/// "64 MiB / 3 passes".
String kdfParamsLabel(VaultKdfParams params) =>
    '${params.memory ~/ 1024} MiB / ${params.iterations} '
    '${params.iterations == 1 ? 'pass' : 'passes'}';

/// One setting's timings.
class KdfBenchmarkResult {
  KdfBenchmarkResult(this.params, List<int> runsMs)
    : runsMs = List.unmodifiable([...runsMs]..sort());

  final VaultKdfParams params;

  /// Every run, in milliseconds, fastest first.
  final List<int> runsMs;

  /// The middle run (the upper middle for an even count).
  int get medianMs => runsMs[runsMs.length ~/ 2];
}

/// Derives a KEK in a background isolate, as unlock does, and returns the
/// milliseconds it took.
///
/// The PIN and salt are fixed dummies: nothing here reads the vault, secure
/// storage or any key.
Future<int> timeKdfDerivation(VaultKdfParams params) {
  return Isolate.run(() {
    const crypto = PointyCastleVaultCryptoService();
    final salt = Uint8List(16);
    final watch = Stopwatch()..start();
    crypto.deriveKek('123456', salt, params);
    return watch.elapsedMilliseconds;
  });
}

/// Times [runs] derivations of each setting in [ladder], one after another.
///
/// [onRun] is called before each derivation with its setting and its 1-based
/// run number.
Future<List<KdfBenchmarkResult>> runKdfBenchmark({
  KdfTimer timer = timeKdfDerivation,
  List<VaultKdfParams> ladder = kdfBenchmarkLadder,
  int runs = kdfBenchmarkRuns,
  void Function(VaultKdfParams params, int run)? onRun,
}) async {
  final results = <KdfBenchmarkResult>[];
  for (final params in ladder) {
    final timings = <int>[];
    for (var run = 1; run <= runs; run++) {
      onRun?.call(params, run);
      timings.add(await timer(params));
    }
    results.add(KdfBenchmarkResult(params, timings));
  }
  return results;
}

/// The timer the benchmark screen uses; tests replace it.
final kdfTimerProvider = Provider<KdfTimer>((ref) => timeKdfDerivation);
