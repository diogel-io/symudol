import 'dart:convert';

import 'package:symudol/features/nip55/data/secure_storage_nip55_permission_store.dart';
import 'package:symudol/features/nip55/domain/nip55_client_permission.dart';
import 'package:symudol/features/permissions/domain/permission_decision.dart';
import 'package:symudol/features/permissions/domain/permission_scope.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

// A broad allow (sign any kind) is never kept (diogel-io/symudol#5).
const _key = 'nip55_permission_grants_v1';

Nip55PermissionGrant _grant(
  String id,
  PermissionScope scope,
  PermissionDecision decision, {
  String packageName = 'com.example.app',
}) => Nip55PermissionGrant(
  id: id,
  identityPubkey: 'pk',
  packageName: packageName,
  scope: scope,
  decision: decision,
  createdAt: DateTime.utc(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'drops broad allows saved before #5, and rewrites storage without them',
    () async {
      final stored = [
        _grant(
          'broad-allow',
          const SignEventScope(),
          PermissionDecision.allow,
        ),
        _grant(
          'kind-1',
          const SignEventScope(1),
          PermissionDecision.allow,
        ),
        _grant(
          'broad-reject',
          const SignEventScope(),
          PermissionDecision.reject,
        ),
      ];
      FlutterSecureStorage.setMockInitialValues({
        _key: jsonEncode(stored.map((grant) => grant.toJson()).toList()),
      });
      const storage = FlutterSecureStorage();
      final store = SecureStorageNip55PermissionStore(storage: storage);

      final grants = await store.listGrants();

      expect(grants.map((grant) => grant.id), ['kind-1', 'broad-reject']);
      final rewritten = jsonDecode((await storage.read(key: _key))!) as List;
      expect(rewritten.map((item) => (item as Map)['id']), [
        'kind-1',
        'broad-reject',
      ]);
    },
  );

  test('refuses to save a broad allow, and keeps a broad reject', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SecureStorageNip55PermissionStore(
      storage: const FlutterSecureStorage(),
    );

    await store.saveGrant(
      _grant(
        'broad-allow',
        const SignEventScope(),
        PermissionDecision.allow,
      ),
    );
    await store.saveGrant(
      _grant(
        'broad-reject',
        const SignEventScope(),
        PermissionDecision.reject,
      ),
    );
    await store.saveGrant(
      _grant('kind-1', const SignEventScope(1), PermissionDecision.allow),
    );

    final ids = (await store.listGrants()).map((grant) => grant.id);
    expect(ids, ['broad-reject', 'kind-1']);
  });

  // A grant for Symudol itself would serve any caller (diogel-io/symudol#11).
  test('drops grants for Symudol itself, and rewrites storage without them', () async {
    final stored = [
      _grant(
        'own',
        const SignEventScope(1),
        PermissionDecision.allow,
        packageName: 'io.diogel.symudol',
      ),
      _grant('kind-1', const SignEventScope(1), PermissionDecision.allow),
    ];
    FlutterSecureStorage.setMockInitialValues({
      _key: jsonEncode(stored.map((grant) => grant.toJson()).toList()),
    });
    const storage = FlutterSecureStorage();
    final store = SecureStorageNip55PermissionStore(storage: storage);

    expect((await store.listGrants()).map((grant) => grant.id), ['kind-1']);
    final rewritten = jsonDecode((await storage.read(key: _key))!) as List;
    expect(rewritten.map((item) => (item as Map)['id']), ['kind-1']);
  });

  test('refuses to save a grant for Symudol itself', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = SecureStorageNip55PermissionStore(
      storage: const FlutterSecureStorage(),
    );

    for (final decision in PermissionDecision.values) {
      await store.saveGrant(
        _grant(
          'own-${decision.name}',
          const GetPublicKeyScope(),
          decision,
          packageName: 'io.diogel.symudol',
        ),
      );
    }

    expect(await store.listGrants(), isEmpty);
  });

  test('a failed read keeps the stored grants (GHSA-qgvj-2c7p-3wm7)', () async {
    final stored = _grant(
      'kind-1',
      const SignEventScope(1),
      PermissionDecision.reject,
    );
    FlutterSecureStorage.setMockInitialValues({
      _key: jsonEncode([stored.toJson()]),
    });
    final store = SecureStorageNip55PermissionStore(storage: _FailsOnce());

    await expectLater(store.listGrants(), throwsStateError);
    await store.saveGrant(
      _grant('kind-7', const SignEventScope(7), PermissionDecision.allow),
    );

    expect((await store.listGrants()).map((grant) => grant.id), [
      'kind-1',
      'kind-7',
    ]);
  });
}

/// Fails its first read, as a passing Keystore error does.
class _FailsOnce extends FlutterSecureStorage {
  static bool _failed = false;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (!_failed) {
      _failed = true;
      throw StateError('Simulated read error');
    }
    return super.read(key: key);
  }
}
