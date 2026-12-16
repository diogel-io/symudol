import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/app.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/nip55/application/nip55_providers.dart';
import 'package:symudol/features/nip55/data/nip55_method_channel_gateway.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';

import '../fakes/fake_install_marker.dart';
import '../fakes/fake_nip46_session_store.dart';
import '../fakes/fake_nip55_permission_store.dart';
import '../fakes/fake_profile_network_store.dart';
import '../fakes/fake_relay_profile_service.dart';
import '../fakes/fake_vault_store.dart';
import '../features/nip46/data/fake_nip46_relay_service.dart';

/// On iOS nothing answers the NIP-55 channel, so the app must not call it:
/// not at start, and not with the private key on unlock (diogel-io/symudol#48).
/// Android runs the same steps as the control: there the key is sent.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(Nip55MethodChannelGateway.channelName);

  setUp(() => ConcurrencyUtils.useSynchronousTasks = true);
  tearDown(() {
    ConcurrencyUtils.useSynchronousTasks = false;
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'starting, setting a PIN and adding an account',
    (tester) async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      // The real NIP-55 gateway and native sync providers, not overridden.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            vaultStoreProvider.overrideWithValue(FakeVaultStore()),
            // Real file I/O never completes under the test's fake clock.
            installMarkerProvider.overrideWithValue(FakeInstallMarker()),
            nip46RelayServiceProvider.overrideWithValue(
              FakeNip46RelayService(),
            ),
            nip46SessionStoreProvider.overrideWithValue(
              FakeNip46SessionStore(),
            ),
            nip55PermissionStoreProvider.overrideWithValue(
              FakeNip55PermissionStore(),
            ),
            relayProfileServiceProvider.overrideWithValue(
              FakeRelayProfileService(),
            ),
            profileNetworkStoreProvider.overrideWithValue(
              FakeProfileNetworkStore(),
            ),
          ],
          child: const DiogelApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (var round = 0; round < 2; round++) {
        for (var i = 1; i <= 6; i++) {
          await tester.tap(find.text('$i'));
          await tester.pump();
        }
      }
      await tester.pumpAndSettle();
      expect(find.text('Accounts'), findsWidgets);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      await container
          .read(vaultControllerProvider.notifier)
          .createIdentity(displayName: 'Test');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        expect(container.read(nip55GatewayProvider), isA<NoopNip55Gateway>());
        expect(calls, isEmpty);
      } else {
        expect(
          container.read(nip55GatewayProvider),
          isA<Nip55MethodChannelGateway>(),
        );
        expect(calls.map((c) => c.method), contains('setNip55ActiveKey'));
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
