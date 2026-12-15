import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/requests/domain/self_decrypt.dart';

void main() {
  const self =
      'a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1';
  const other =
      'b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2d3e4f5a0b1c2';

  group('isSelfDecrypt (GHSA-3626-rh3h-mqfg)', () {
    for (final method in ['nip04_decrypt', 'nip44_decrypt']) {
      test('$method to the active account is a self-decrypt', () {
        expect(
          isSelfDecrypt(method: method, peerPubkey: self, activePubkey: self),
          isTrue,
        );
      });

      test('$method compares as trimmed lowercase hex', () {
        expect(
          isSelfDecrypt(
            method: method,
            peerPubkey: ' ${self.toUpperCase()} ',
            activePubkey: self,
          ),
          isTrue,
        );
      });

      test('$method to another account is not', () {
        expect(
          isSelfDecrypt(method: method, peerPubkey: other, activePubkey: self),
          isFalse,
        );
      });

      test('$method with a missing key is not', () {
        expect(
          isSelfDecrypt(method: method, peerPubkey: null, activePubkey: self),
          isFalse,
        );
        expect(
          isSelfDecrypt(method: method, peerPubkey: self, activePubkey: null),
          isFalse,
        );
        expect(
          isSelfDecrypt(method: method, peerPubkey: '', activePubkey: ''),
          isFalse,
        );
      });
    }

    for (final method in [
      'nip04_encrypt',
      'nip44_encrypt',
      'decrypt_zap_event',
      'sign_event',
    ]) {
      test('$method to the active account is not', () {
        expect(
          isSelfDecrypt(method: method, peerPubkey: self, activePubkey: self),
          isFalse,
        );
      });
    }
  });
}
