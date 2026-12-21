// Times the PIN key derivation on a device, to choose
// VaultKdfParams.defaultParams (#16). Run it in profile mode, which is AOT
// like a release build:
//
//   flutter drive --profile --driver=test_driver/integration_test.dart \
//     --target=integration_test/argon2_bench_test.dart
//
// The figures are recorded in documentation/pin-protection.md. CI does not
// run this: `flutter test` only runs test/, and the iOS simulator job runs
// only integration_test/ios_smoke_test.dart (#47). Without a Mac, an iPhone
// runs the same ladder from the app's "Measure unlock speed" screen (#57).
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:symudol/features/vault/application/kdf_benchmark.dart';
import 'package:symudol/features/vault/data/secure_storage_vault_store.dart';
import 'package:symudol/features/vault/domain/vault_crypto_service.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Argon2id unlock cost', (tester) async {
    final results = <String, Object>{};
    await tester.runAsync(() async {
      for (final result in await runKdfBenchmark()) {
        final params = result.params;
        final label = '${params.memory ~/ 1024} MiB/t${params.iterations}';
        results[label] = {'medianMs': result.medianMs, 'runsMs': result.runsMs};
        debugPrint(
          'argon2_bench $label median=${result.medianMs}ms '
          'runs=${result.runsMs}',
        );
      }
    });
    binding.reportData = {...?binding.reportData, 'argon2id': results};
  }, timeout: const Timeout(Duration(minutes: 20)));

  // The whole unlock with VaultKdfParams.defaultParams: secure storage, the
  // clock channel, Argon2id and the DEK unwrap. Erases this app's vault.
  testWidgets('VaultService unlock time', (tester) async {
    final timings = <int>[];
    await tester.runAsync(() async {
      final store = SecureStorageVaultStore();
      await store.clearAll();
      final service = VaultServiceImpl(store);
      await service.createVault('123456');
      for (var run = 0; run < kdfBenchmarkRuns; run++) {
        await service.lock();
        final watch = Stopwatch()..start();
        await service.unlock('123456');
        timings.add(watch.elapsedMilliseconds);
      }
      await store.clearAll();
    });
    timings.sort();
    final median = timings[kdfBenchmarkRuns ~/ 2];
    debugPrint(
      'unlock_bench ${VaultKdfParams.defaultParams} '
      'median=${median}ms runs=$timings',
    );
    binding.reportData = {
      ...?binding.reportData,
      'unlock': {'medianMs': median, 'runsMs': timings},
    };
  }, timeout: const Timeout(Duration(minutes: 5)));
}
