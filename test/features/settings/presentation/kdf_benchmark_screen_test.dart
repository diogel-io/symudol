import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/settings/presentation/kdf_benchmark_screen.dart';
import 'package:symudol/features/settings/presentation/settings_screen.dart';
import 'package:symudol/features/vault/application/kdf_benchmark.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';

import '../../../fakes/fake_vault_store.dart';

// The "Measure unlock speed" screen, only in measuring builds (#57).
void main() {
  void tallView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());
  }

  Future<void> pumpSettings(WidgetTester tester, {required bool on}) async {
    tallView(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultStoreProvider.overrideWithValue(FakeVaultStore()),
          kdfBenchmarkEnabledProvider.overrideWithValue(on),
          kdfTimerProvider.overrideWithValue((_) async => 1),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpScreen(WidgetTester tester, KdfTimer timer) async {
    tallView(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [kdfTimerProvider.overrideWithValue(timer)],
        child: const MaterialApp(home: KdfBenchmarkScreen()),
      ),
    );
  }

  testWidgets('Settings hides the tile in an ordinary build', (tester) async {
    await pumpSettings(tester, on: false);

    expect(find.text('Measure unlock speed'), findsNothing);
    expect(find.text('DIAGNOSTICS'), findsNothing);
  });

  testWidgets('Settings shows the tile in a measuring build, and it opens '
      'the screen', (tester) async {
    await pumpSettings(tester, on: true);

    expect(find.text('DIAGNOSTICS'), findsOneWidget);
    await tester.tap(find.byKey(const Key('kdfBenchmarkTile')));
    await tester.pumpAndSettle();

    expect(find.byType(KdfBenchmarkScreen), findsOneWidget);
  });

  testWidgets('names the default and the 1.5 s target', (tester) async {
    await pumpScreen(tester, (_) async => 1);

    expect(
      find.text(
        'Default for new vaults: 64 MiB / 3 passes. '
        'Target: a median of 1.5 s or less.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('shows progress, then each setting\'s median and runs', (
    tester,
  ) async {
    final gate = Completer<void>();
    var calls = 0;
    await pumpScreen(tester, (params) async {
      calls++;
      if (calls == 1) await gate.future;
      // Different per setting, so each row is checked.
      return params.memory ~/ 1024 + calls;
    });

    await tester.tap(find.byKey(const Key('kdfBenchmarkStart')));
    await tester.pump();

    expect(find.text('64 MiB / 3 passes, run 1 of 5'), findsOneWidget);
    final start = tester.widget<FilledButton>(
      find.byKey(const Key('kdfBenchmarkStart')),
    );
    expect(start.onPressed, isNull);

    gate.complete();
    await tester.pumpAndSettle();

    // 64 MiB: calls 1..5 → 65..69, median 67.
    expect(find.text('64 MiB / 3 passes: median 67 ms'), findsOneWidget);
    expect(find.text('Runs: 65, 66, 67, 68, 69 ms'), findsOneWidget);
    // 46 MiB: calls 6..10 → 52..56, median 54.
    expect(find.text('46 MiB / 2 passes: median 54 ms'), findsOneWidget);
    expect(find.text('32 MiB / 3 passes: median 45 ms'), findsOneWidget);
    expect(find.text('19 MiB / 2 passes: median 37 ms'), findsOneWidget);
    expect(find.byKey(const Key('kdfBenchmarkProgress')), findsNothing);
    expect(find.text('Run again'), findsOneWidget);
    expect(calls, kdfBenchmarkLadder.length * kdfBenchmarkRuns);
  });

  testWidgets('a failure shows its type only', (tester) async {
    await pumpScreen(tester, (_) async => throw StateError('secret detail'));

    await tester.tap(find.byKey(const Key('kdfBenchmarkStart')));
    await tester.pumpAndSettle();

    expect(find.text('The measurement failed (StateError).'), findsOneWidget);
    expect(find.textContaining('secret detail'), findsNothing);
    expect(find.text('Start'), findsOneWidget);
  });
}
