import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/app.dart';
import 'package:symudol/app/utils/concurrency_utils.dart';
import 'package:symudol/features/nip46/application/nip46_feature.dart';
import 'package:symudol/features/nip46/application/nip46_providers.dart';
import 'package:symudol/features/nip55/application/nip55_providers.dart';
import 'package:symudol/features/profile/application/profile_providers.dart';
import 'package:symudol/features/vault/application/vault_providers.dart';
import 'package:symudol/features/vault/domain/vault_service_impl.dart';

import '../features/nip46/data/fake_nip46_relay_service.dart';
import '../fakes/fake_install_marker.dart';
import '../fakes/fake_nip46_push.dart';
import '../fakes/fake_nip46_session_store.dart';
import '../fakes/fake_nip55_permission_store.dart';
import '../fakes/fake_profile_network_store.dart';
import '../fakes/fake_relay_profile_service.dart';
import '../fakes/fake_vault_store.dart';

void main() {
  final store = FakeVaultStore();
  setUp(() async {
    ConcurrencyUtils.useSynchronousTasks = true;
    await VaultServiceImpl(store).createVault('1234');
  });
  tearDown(() => ConcurrencyUtils.useSynchronousTasks = false);

  // No connection was read, so none can be removed from the push service: the
  // phone itself has to stop its notifications (#59).
  testWidgets('a wipe before any unlock stops notifications', (tester) async {
    final push = FakeNip46Push();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultStoreProvider.overrideWithValue(store),
          installMarkerProvider.overrideWithValue(FakeInstallMarker(present: true)),
          nip46RelayServiceProvider.overrideWithValue(FakeNip46RelayService()),
          nip46SessionStoreProvider.overrideWithValue(FakeNip46SessionStore()),
          nip46PushSupportedProvider.overrideWithValue(true),
          nip46PushProvider.overrideWithValue(push),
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
    expect(push.calls, isEmpty);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    // The wipe calls platform channels, which answer only outside fake time.
    await tester.runAsync(
      () => container.read(vaultControllerProvider.notifier).wipe(),
    );
    await tester.pumpAndSettle();
    expect(push.calls, ['unregister']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
