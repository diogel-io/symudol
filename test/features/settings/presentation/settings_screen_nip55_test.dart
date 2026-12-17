import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip46/application/nip46_feature.dart';
import 'package:symudol/features/nip55/application/nip55_feature.dart';
import 'package:symudol/features/settings/presentation/settings_screen.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';

import '../../../fakes/fake_vault_store.dart';

// Trusted apps are NIP-55 grants, and NIP-55 only exists on Android (#49).
void main() {
  Future<void> pumpSettings(WidgetTester tester, {required bool nip55}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultStoreProvider.overrideWithValue(FakeVaultStore()),
          nip55SupportedProvider.overrideWithValue(nip55),
          nip46EnabledProvider.overrideWithValue(true),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows Trusted Nostr apps where NIP-55 exists', (tester) async {
    await pumpSettings(tester, nip55: true);

    expect(find.text('Trusted Nostr apps'), findsOneWidget);
    expect(find.text('Remote Signer (NIP-46)'), findsOneWidget);
  });

  testWidgets('hides Trusted Nostr apps where NIP-55 does not exist', (
    tester,
  ) async {
    await pumpSettings(tester, nip55: false);

    expect(find.text('Trusted Nostr apps'), findsNothing);
    expect(find.textContaining('NIP-55'), findsNothing);
    // NIP-46 is how such a platform signs.
    expect(find.text('Remote Signer (NIP-46)'), findsOneWidget);
  });

  test('NIP-55 is supported on Android only', () {
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      final container = ProviderContainer();
      try {
        expect(
          container.read(nip55SupportedProvider),
          platform == TargetPlatform.android,
          reason: '$platform',
        );
      } finally {
        container.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    }
  });

  // In a test build the build flag is on, so the provider alone can't show
  // that iOS needs no flag: the rule is checked with the flag both ways.
  test('without the build flag, NIP-46 is enabled on iOS only', () {
    for (final platform in TargetPlatform.values) {
      expect(
        nip46EnabledOn(platform, buildFlag: false),
        platform == TargetPlatform.iOS,
        reason: '$platform',
      );
      expect(nip46EnabledOn(platform, buildFlag: true), isTrue);
    }
  });

  test('NIP-46 is enabled and runs in the foreground only on iOS', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final container = ProviderContainer();
    try {
      expect(container.read(nip46EnabledProvider), isTrue);
      expect(container.read(nip46BackgroundSupportedProvider), isFalse);
    } finally {
      container.dispose();
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
