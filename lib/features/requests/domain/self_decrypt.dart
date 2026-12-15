/// Whether a request decrypts content the active account encrypted to itself.
///
/// A NIP-04 or NIP-44 decrypt whose counterparty is the active account's own
/// pubkey reads self-encrypted data: NIP-78 app data such as wallet backups,
/// NIP-51 private list items and NIP-60 wallet events. Such a request is never
/// answered by a remembered or connect-time allow, and is never remembered.
/// Remembered rejects still answer it. NIP-55 and NIP-46 share this rule, and
/// the Kotlin mirror (`Nip55PermissionMirror.isSelfDecrypt`) applies the same
/// one in the background ContentProvider.
///
/// [method] is the wire name (`nip04_decrypt`, `nip44_decrypt`). Both keys must
/// be present; they are compared as trimmed lowercase hex, so a different
/// account's pubkey, even from the same vault, is an ordinary counterparty.
bool isSelfDecrypt({
  required String method,
  required String? peerPubkey,
  required String? activePubkey,
}) {
  if (method != 'nip04_decrypt' && method != 'nip44_decrypt') return false;
  final peer = peerPubkey?.trim().toLowerCase();
  final active = activePubkey?.trim().toLowerCase();
  if (peer == null || peer.isEmpty || active == null || active.isEmpty) {
    return false;
  }
  return peer == active;
}

/// The review reason shared by NIP-55 and NIP-46 for a self-decrypt.
const selfDecryptReviewReason =
    'This app is asking to read data your account encrypted to itself.';
