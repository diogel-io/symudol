import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/permissions/domain/permission_decision.dart';
import 'package:symudol/features/permissions/domain/permission_scope.dart';

/// Stored NIP-55 and NIP-46 grants hold a scope's JSON and a decision's name,
/// and Android's Nip55PermissionMirror reads the same JSON. These literals are
/// the format grants were saved in before the types moved here (#50), so a
/// rename or refactor that changes what is stored fails here first.
void main() {
  const pubkey =
      'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90';

  final stored = <String, String>{
    'connect': '{"type":"connect"}',
    'sign_message': '{"type":"sign_message"}',
    'get_public_key': '{"type":"get_public_key"}',
    'sign_event (any kind)':
        '{"type":"sign_event","kind":null,"relayUrl":null}',
    'sign_event (one kind)': '{"type":"sign_event","kind":1,"relayUrl":null}',
    'sign_event (relay auth)':
        '{"type":"sign_event","kind":22242,"relayUrl":"wss://relay.example.com"}',
    'nip44_encrypt': '{"type":"nip44_encrypt","peerPubkey":null}',
    'nip44_encrypt (peer)': '{"type":"nip44_encrypt","peerPubkey":"$pubkey"}',
    'nip44_decrypt': '{"type":"nip44_decrypt","peerPubkey":null}',
    'nip44_decrypt (peer)': '{"type":"nip44_decrypt","peerPubkey":"$pubkey"}',
    'nip04_encrypt': '{"type":"nip04_encrypt","peerPubkey":null}',
    'nip04_encrypt (peer)': '{"type":"nip04_encrypt","peerPubkey":"$pubkey"}',
    'nip04_decrypt': '{"type":"nip04_decrypt","peerPubkey":null}',
    'nip04_decrypt (peer)': '{"type":"nip04_decrypt","peerPubkey":"$pubkey"}',
    'decrypt_zap_event': '{"type":"decrypt_zap_event"}',
    'unsupported': '{"type":"unsupported","wire":"sign_everything"}',
  };

  group('a stored scope', () {
    for (final entry in stored.entries) {
      test('${entry.key} reads and writes back unchanged', () {
        final json = (jsonDecode(entry.value) as Map).cast<String, Object?>();
        final scope = PermissionScope.fromJson(json);

        expect(jsonEncode(scope.toJson()), entry.value);
      });
    }

    test('reads each type as the scope it was saved as', () {
      Object? read(String key) => PermissionScope.fromJson(
            (jsonDecode(stored[key]!) as Map).cast<String, Object?>(),
          );

      expect(read('connect'), isA<ConnectScope>());
      expect(read('sign_message'), isA<SignMessageScope>());
      expect(read('get_public_key'), isA<GetPublicKeyScope>());
      expect(read('sign_event (relay auth)'), isA<SignEventScope>());
      expect(read('nip44_encrypt (peer)'), isA<Nip44EncryptScope>());
      expect(read('nip44_decrypt (peer)'), isA<Nip44DecryptScope>());
      expect(read('nip04_encrypt (peer)'), isA<Nip04EncryptScope>());
      expect(read('nip04_decrypt (peer)'), isA<Nip04DecryptScope>());
      expect(read('decrypt_zap_event'), isA<DecryptZapEventScope>());
      expect(read('unsupported'), isA<UnsupportedScope>());
    });
  });

  test('stored decision names are unchanged', () {
    expect(
      PermissionDecision.values.map((d) => d.name),
      ['allow', 'reject', 'ask'],
    );
    expect(PermissionDecision.values.byName('allow'), PermissionDecision.allow);
    expect(
      PermissionDecision.values.byName('reject'),
      PermissionDecision.reject,
    );
    expect(PermissionDecision.values.byName('ask'), PermissionDecision.ask);
  });
}
