import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/vault/application/kdf_benchmark.dart';
import 'package:symudol/features/vault/domain/vault_crypto_service.dart';

// The in-app Argon2id benchmark (#57).
void main() {
  test('the benchmark is off unless the build turns it on', () {
    expect(kKdfBenchmarkEnabled, isFalse);
  });

  test('the ladder starts at the default params', () {
    expect(kdfBenchmarkLadder.first, VaultKdfParams.defaultParams);
  });

  test('labels params in MiB and passes', () {
    expect(kdfParamsLabel(VaultKdfParams.defaultParams), '64 MiB / 3 passes');
    expect(
      kdfParamsLabel(const VaultKdfParams(memory: 1024, iterations: 1)),
      '1 MiB / 1 pass',
    );
  });

  test(
    'times each setting the given number of times and keeps the median',
    () async {
      const ladder = [
        VaultKdfParams(memory: 2048, iterations: 2),
        VaultKdfParams(memory: 1024, iterations: 1),
      ];
      final timings = {
        ladder[0]: [50, 10, 40, 20, 30],
        ladder[1]: [9, 7, 8, 6, 5],
      };
      final calls = <String>[];

      final results = await runKdfBenchmark(
        ladder: ladder,
        timer: (params) async => timings[params]!.removeAt(0),
        onRun: (params, run) => calls.add('${params.memory}/$run'),
      );

      expect(results.map((r) => r.params), ladder);
      expect(results[0].runsMs, [10, 20, 30, 40, 50]);
      expect(results[0].medianMs, 30);
      expect(results[1].runsMs, [5, 6, 7, 8, 9]);
      expect(results[1].medianMs, 7);
      expect(calls, [
        for (final m in [2048, 1024])
          for (var run = 1; run <= kdfBenchmarkRuns; run++) '$m/$run',
      ]);
    },
  );

  test('a real derivation runs in an isolate and reports its time', () async {
    final ms = await timeKdfDerivation(
      const VaultKdfParams(memory: 64, iterations: 1),
    );
    expect(ms, greaterThanOrEqualTo(0));
  });
}
