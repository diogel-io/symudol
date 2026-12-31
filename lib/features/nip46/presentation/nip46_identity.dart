import 'package:dart_nostr/dart_nostr.dart';

import 'package:symudol/features/identity/domain/vault_identity.dart';

/// The name and short npub of [publicKey], as the Accounts screen shows them.
/// The npub is always there: names can be missing or the same.
String nip46IdentityLabel(String publicKey, List<VaultIdentity> identities) {
  for (final identity in identities) {
    if (identity.publicKey == publicKey) {
      return '${identity.displayName ?? 'Unnamed Identity'} '
          '(${_shortNpub(publicKey)})';
    }
  }
  return _shortNpub(publicKey);
}

/// Tells the user which identity a refused request needs.
String nip46IdentityRefusalMessage({
  required String? clientName,
  required String identityPubkey,
  required List<VaultIdentity> identities,
}) =>
    'Request refused. Select '
    '${nip46IdentityLabel(identityPubkey, identities)} in Accounts to use '
    '${clientName ?? 'this connection'}, then try again there.';

String _shortNpub(String publicKey) {
  String key;
  try {
    key = Nostr.instance.services.bech32.encodePublicKeyToNpub(publicKey);
  } catch (_) {
    key = publicKey;
  }
  if (key.length <= 12) return key;
  return '${key.substring(0, 8)}...${key.substring(key.length - 4)}';
}
