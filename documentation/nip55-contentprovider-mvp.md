# NIP-55 ContentProvider — MVP Scope Decision

## Summary

Symudol's `Nip55ContentProvider` implements **warm-session ContentProvider support**:
a remembered-grant, vault-unlocked fast path that answers NIP-55 queries from
client apps without launching the Flutter UI. This is distinct from cold background
signing, which Symudol does not support.

## What the ContentProvider Covers

| Scenario | Behaviour |
|----------|-----------|
| Remembered allow grant + vault unlocked | Native crypto or Flutter bridge handles the request inline; returns a populated cursor. |
| Remembered reject grant | Returns a `rejected` cursor immediately. |
| First-time request (no remembered grant) | Returns `null` so the client falls back to foreground Intent. |
| Vault locked + no remembered grant | Returns `null`; client falls back to Intent. |

## What It Intentionally Does Not Cover

**Cold background signing** — signing a new request in the background without any
prior user interaction — is out of MVP scope (not cold background signing).
Supporting it would require storing the private key in a background-accessible
location or launching a headless background service, both of which weaken the
security model. The ContentProvider path is fast and silent only because the user
already granted permission and the vault is already unlocked from a recent
foreground session.

## Implementation Design

The ContentProvider reuses the **same parser, approval policy, vault** surface as
the foreground NIP-55 path:

- `Nip55RequestCodec` handles projection parsing.
- `Nip55PermissionMirror` mirrors remembered grants from the Dart permission store.
- `Nip55CryptoBridge` provides access to the active identity's in-memory private key.
- `Nip55NativeCrypto` performs NIP-04/NIP-44 encrypt/decrypt, gated on its self-test.
- Signing never happens natively: `sign_event` and `sign_message` go through
  `Nip55ProviderBridge` to the Dart vault service, which verifies every signature
  (`nip55-native-crypto-decision.md`).

There is no separate signing path for the ContentProvider. The only difference
from the foreground path is that the ContentProvider skips the approval UI — it
only auto-executes requests already covered by a remembered allow grant.

## How Long the Native Key Lives

The ContentProvider can only answer while `Nip55CryptoBridge` holds the key
(diogel-io/symudol#9):

- The key is sent from Dart as raw bytes and held as a `ByteArray`, which is
  zeroed when cleared. It is never a JVM `String`.
- It is cleared when the vault locks, when `MainActivity` is destroyed (the
  Flutter engine, and its lock timers, go with it), and when the app detaches.
- When the app goes to the background, Dart gives the native side a lock
  deadline: the background-lock delay, or, while a NIP-55 review is pending,
  the review's remaining time plus that delay. A main-looper timer clears the
  key at the deadline, and every read checks it, so it holds without the
  Flutter engine. Returning to the foreground removes the deadline.
- A pending review is rejected after 5 minutes. The background lock is
  deferred while a request is pending and applies once it settles.
- With no key, a remembered request gets `null` (the client falls back to the
  intent). It is not passed on to the Flutter bridge.

The Dart vault's own copy of the key, and the `BigInteger`s used during
native ECDH, can't be zeroed; this bounds the native copy only.

## How Long a Query Can Wait

A provider query runs on the calling app's Binder thread, so it is bounded
(diogel-io/symudol#18):

- It returns `null` at once when there is no remembered allow, the key is not
  held (the vault is locked or past its lock deadline), or no Flutter engine is
  attached. None of these reaches the bridge.
- A remembered `get_public_key` is answered from the persisted active pubkey,
  without the key or the bridge.
- Otherwise (signing, which only Dart does, or encryption when the native
  self-test fails) `Nip55ProviderBridge` waits for Dart for at most **500 ms**
  (`QUERY_TIMEOUT_MS`). After that it returns `null` and the client falls back
  to the intent.

## Result Columns

Clients read the answer from different columns, so every answer carries all of
them (diogel-io/symudol#19, REQ-NIP55-003):

| Method | Columns |
|--------|---------|
| `sign_event` | `signature` and `result` (the signature), `event` (the signed event JSON) |
| `get_public_key` | `result` and `event` (the hex pubkey), `signature` (the same key as an npub, which Fountain reads; diogel-io/symudol#165), `package` (Symudol's package name) |
| Every other method | `signature`, `result` and `event`, all the same value |

Symudol does not send permission `results` on `get_public_key` in 1.0.0. No
target client depends on them.

## Projection Shape Validation

**Projection shape validation** is enforced before bridging to Flutter. The
`hasRequiredProjection` function checks that mandatory fields (event JSON, peer
pubkey for encrypt/decrypt) are present in the projection array. If any required
field is missing, the ContentProvider returns `null` rather than forwarding an
incomplete request.

`currentUser` is intentionally optional: some NIP-55 clients (early Amethyst
versions) do not send it. The ContentProvider resolves identity from the active
vault key instead.

## Null vs Rejected Cursor

- **`null`**: returned when there is no remembered grant, the vault is locked, or
  the projection is missing required fields. The client falls back to a foreground
  Intent. It is also returned for a `nip04_decrypt` or `nip44_decrypt` whose
  counterparty is the active account, whatever allow is remembered: that reads
  data the account encrypted to itself, so the user is asked each time (T30 in
  [threat-model.md](threat-model.md)).
- **Rejected cursor** (`rejected` column, value `true`): returned only when there
  is an explicit remembered reject grant. The client should not prompt the user
  again for that operation.

These two outcomes have different meanings to the client. Mixing them (e.g.
returning a rejected cursor when the vault is locked) would cause clients to
silently fail instead of showing an approval UI.
