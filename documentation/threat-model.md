# Symudol Threat Model

Status: current

Baseline: `diogel-io/symudol` `v1.0.0` (`55acf6d`)

This model was first written in the Diogel workspace against `22fca1e` and moved here, re-checked
against `5057dca`. The 1.0.0 security review re-read every control and the rest of this document
against the release head, and the baseline moved to `v1.0.0` once it shipped.

## How to read and maintain this document

- This document describes the code at the baseline commit. Paths are cited as they exist there.
- A pull request that adds an asset, a trust boundary or a control, or that changes one listed
  here, updates this document in the same pull request. The security review checklist in
  [SECURITY.md](../SECURITY.md) applies to every change touching a security-sensitive path.
- The security review of `v1.0.0` and of every minor release re-reads every control, and the rest
  of this document, against the release PR's head. Only after that whole-document re-check, and
  once the release has shipped, does the baseline move to its `v<version>` tag; a patch release
  leaves it where it is ([releasing.md](releasing.md#cutting-a-release)).
- **Disclosure rule.** This repository is public. A newly found weakness is reported privately, as
  described in [SECURITY.md](../SECURITY.md), never in a public issue. It appears here only after
  its fix ships, or as a one-line pointer to an issue that is already public.

## Scope And Method

This model covers Symudol on Android for the 1.0 release: how other apps and remote clients ask it
to use a key, how the user decides, how the key is kept, and what the app sends over the network.
It covers NIP-55 (intents and the background ContentProvider), NIP-46 (remote signing over relays),
the vault, its backups and exports, and the native key copy.

iOS is not modelled here, except how the app stores data on iOS (B5, T12 and T31, #51). Its
key-access design is open in diogel-io/workspace#41, and the iOS threats are listed as open items
in section 9.

Code paths are relative to this repository. Android code is under
`android/app/src/main/kotlin/io/diogel/symudol/` and its tests under
`android/app/src/test/java/io/diogel/symudol/`; both are cited by file name. Findings in section 6
are conditions in the baseline code, verified by reading the paths named.

Issue numbers without a repository prefix refer to `diogel-io/symudol`. "Gap analysis" refers to
the 2026-10-04 gap analysis in the Diogel workspace.

## 1. Assets

| Asset | Where it lives | Why it matters |
|-------|----------------|----------------|
| Identity private keys | Vault records in `flutter_secure_storage`, encrypted with a data key that is wrapped by a key derived from the PIN (`lib/features/vault/`). A user who turns on biometric unlock also has the DEK wrapped by an Android Keystore AES-256-GCM key that needs `BIOMETRIC_STRONG` for each use (`BiometricVault.kt`, T23). On iOS the DEK is instead held in a this-device-only Keychain item that needs the currently enrolled Face ID or Touch ID for each read (`BiometricKeychainVault` in `AppDelegate.swift`, #58) | Compromise is unrecoverable. A Nostr identity has no rotation story |
| PIN and key hierarchy | `PIN --Argon2id--> KEK --AES-256-GCM--> DEK --AES-256-GCM--> secrets` (`lib/features/vault/domain/vault_crypto_service.dart` for the parameters, `lib/features/vault/data/pointycastle_vault_crypto_service.dart` for the implementation). Argon2id runs at 64 MiB, 3 passes, 1 lane for new vaults; weaker vaults are upgraded on the next unlock | The PIN is the only thing between a stolen phone's storage and the keys. Biometric unlock is a second, opt-in way in (T23) |
| Native key copy | `Nip55CryptoBridge.kt`, a `ByteArray` held while the vault is unlocked | Lets the ContentProvider answer without Flutter, so it must not outlive the unlock |
| Signing capability while unlocked | Dart `VaultService` and the provider bridge | An attacker does not need the key if they can cause signatures |
| Remembered NIP-55 decisions | `SecureStorageNip55PermissionStore` (Dart) and its native mirror `Nip55PermissionMirror.kt` | A remembered allow is a standing authorisation to act without a screen |
| NIP-46 sessions | `SecureStorageNip46SessionStore`. Each session's `remoteSignerPrivkey` and connect secret are encrypted under a key derived from the vault's DEK (#32). Plaintext sessions left from before #32 are deleted | A session key lets its holder speak for Symudol to the paired client |
| Encrypted vault backup file | A file the user saves to a location they pick. Each key is a NIP-49 `ncryptsec` under a scrypt key from a passphrase of at least 12 characters (`log_n` 16), and making one needs the PIN (#25; `lib/features/backup/domain/nip49.dart`, `vault_backup.dart`) | Whoever holds the file can guess the passphrase offline |
| Exported nsec | Shown on the export screen after the PIN, and copied to the clipboard for 60 s on request (#24; `lib/features/accounts/presentation/export_key_screen.dart`) | It is the private key in plain text |
| Event content and plaintext | Memory during a request, the approval screen, the clipboard in the browser flow (every copy marked sensitive, #94) | Reveals what the user says, to whom, and what they decrypt |
| App signing key | Offline, outside every repository, with an offline backup; Play App Signing holds a copy (#37, T22) | Signs every install from Google Play. Whoever has it can ship an update that installs over Symudol. A release APK built locally is signed with the upload or debug key, and is a test build that is never distributed |
| Upload key | Offline on the release machine with an offline backup, and in repository secrets for the release workflow's publish job (#89); Play holds only its certificate (#37, T22) | Signs bundles for Play and the APK shared on GitHub and Zapstore. A leak lets someone upload a draft release once they also hold the Play service account; Play can reset it. It never carries the app signing key's weight: Play resigns with the app signing key, so Android does not treat it as authoritative for updates |
| Apple Distribution certificate | Encrypted with `MATCH_PASSWORD` in the private repository `diogel-io/symudol-ios-signing`, written by fastlane match; imported into a temporary keychain on the macOS runner for each TestFlight run (#52, T22) | Signs iOS builds for App Store Connect. A leak lets someone sign a build, but uploading it also needs an App Store Connect key, and nothing reaches users without testers being added or App Review. Apple re-signs what it distributes, so it never decides what installs over Symudol |
| App Store Connect API key | The `.p8` file offline with a backup, and in the `ios-testflight` environment's secrets, which only `master` can use (#52, T22) | Team key with App Manager access. Whoever has it can upload builds, read and manage the app in App Store Connect, and add TestFlight testers. Revocable in App Store Connect |
| Signing repository's GitHub App key | The private key of the `symudol-ios-signing` App, offline with a backup and in the `ios-testflight` environment's secrets (#52, T22) | Reads the encrypted certificate repository; with Contents write, as during the one-time bootstrap, it could also rewrite or delete it. Useless for signing without `MATCH_PASSWORD` |
| Push token and connection registrations | iOS gives the token and Symudol never stores it. Diogel's push service holds it with each registered connection's two public keys (#59) | Links a phone to its connections. The token alone sends nothing: that needs Diogel's APNs key |
| Which apps and clients the user uses | Remembered decisions, NIP-46 sessions, relay traffic | Reveals the user's Nostr apps and the identities they hold |

## 2. Trust Boundaries

| # | Boundary | Enforcement today |
|---|----------|-------------------|
| B1 | Client app to the `nostrsigner:` intent | `Nip55BridgeActivity.kt` (exported) takes the caller only from Android's `callingPackage` and its signing certificate, never from extras. It registers the request in `Nip55Handoff.kt` under an unguessable token. A foreground rate limit applies (5 `get_public_key` or 3 other requests per caller, method and kind every 30 s; `Nip55BridgeActivity.kt:29-34`) |
| B2 | Client app to the ContentProvider | `Nip55ContentProvider.kt` (exported, nine authorities, no permission) takes the caller from `callingPackage`. `ping` is a capability probe answered `pong` to any caller, before these checks (`Nip55ContentProvider.kt:47-50`); it reveals only that Symudol is installed. Every other method is answered only for a remembered decision for that package and certificate, for the active identity. `get_public_key` is answered from the persisted identity even while the vault is locked (`Nip55ContentProvider.kt:108-110`; an accepted risk in section 7); every other method needs the native key to be live and otherwise returns nothing. A query waits at most 500 ms for Dart (`Nip55ProviderBridge.kt:18`) |
| B3 | Bridge and links to MainActivity | MainActivity is exported as the launcher. It reads only a token from a NIP-55 intent; `Nip55RequestRouter.kt` sends each answer only to the bridge that owns the request. `nostrconnect:` links reach MainActivity through `Nip46LinkAlias`, which is disabled until Dart enables it, so a build that hides NIP-46 leaves it off. A link is handed to Dart once and never logged (`AndroidManifest.xml:71-82`, `Nip46Links.kt:11-17`). On iOS, `nostrconnect:` links, the `https://diogel.io/connect/` Universal Link and `symudol://connect?uri=` reach `Nip46LinkReceiver`, a Flutter scene delegate in `AppDelegate.swift`, which accepts only those three forms; the link is likewise handed to Dart once and never logged, and Flutter's own deep linking is off (#55, #190) |
| B4 | Native code to Dart | MethodChannel. Signing always crosses to Dart through `Nip55ProviderBridge.kt`; native code never signs (#12) |
| B5 | App to device storage and backups | `flutter_secure_storage` for the vault, grants and NIP-46 sessions. The manifest sets `android:allowBackup="false"`, and `data_extraction_rules.xml` excludes every domain from cloud backup and device transfer (#15). An encrypted backup file leaves the app only to a location the user picks (#25). On iOS (#51), every store uses the Keychain with `first_unlock_this_device` and no iCloud sync (`lib/app/secure_storage_options.dart`), and a vault found with no install marker, left by an earlier install, is wiped at start (`VaultServiceImpl._wipeAfterReinstall`) |
| B6 | App to relays and servers | NIP-46 traffic to each session's relays: those in the identity's own relay list (kind 10002) for a `bunker://` token, with no defaults, Diogel's relay beside them on iOS while the user has notifications on (#59), and those the client's code names for `nostrconnect://`, shown on the approval. Only when the user asks: profile and NIP-65 relay-list lookups and publishing, to the identity's own relays, the default relays (damus, nos.lol, primal) and the indexers (purplepag.es, profiles.nostr1.com, relay.nos.social), all configurable in Settings (`lib/features/profile/domain/profile_relays.dart:9-22`); Blossom uploads to `https://blossom.primal.net` by default (`profile_network_settings.dart:5`); NIP-05 checks over HTTPS |
| B7 | User to the approval screen | `ApprovalScreen` shows the caller, method, kind and content, with "remember" and a timeframe, for NIP-55 and NIP-46 requests |
| B8 | App to the NIP-46 foreground service | `Nip46ForegroundService` is not exported, holds no keys and does no crypto, and is stopped when MainActivity goes (#29; `AndroidManifest.xml:83-91`, `Nip46ForegroundService.kt:19`) |
| B9 | App to Diogel's push service | Only on iOS, in a build with `SYMUDOL_ENABLE_PUSH`, and only while the user has "Notify me about signing requests" on. `HttpNip46PushService` registers, over HTTPS, the connections that use Diogel's relay (`Nip46PushRegistration`). Each request is signed with that connection's key (NIP-98), never the user's, and redirects are not followed |

B1 and B2 carry the NIP-55 model. Both are exported to every app on the device, so every control
that stops one app acting as another lives at these two boundaries.

## 3. Adversaries

| Adversary | Capability assumed |
|-----------|--------------------|
| Hostile app on the same device | Installed by the user without special permissions. Can send any intent, query any exported provider, at any rate, with crafted extras and content |
| Impersonating app | As above, and claims to be a client the user trusts: same label, package name in extras, or a look-alike name |
| Malicious or compromised client | A real client the user has granted remembered decisions to, which now asks for more than the user meant |
| Lost or stolen phone | The finder holds the device, locked or unlocked, and can attach a computer. Cannot break the OS lock screen |
| Relay operator | Sees NIP-46 envelopes and profile requests, with their timing and source IP. Can drop, delay or replay events |
| Backup or device-transfer reader | Reads an app backup or a device-to-device transfer, in the cloud or locally, or a backup file the user saved |
| Screen observer | Sees the screen directly, by screenshot or screen recording, or through the recent-apps preview |

Symudol does not defend against an attacker who controls the operating system, has root, or has
unlocked the bootloader.

## 4. Threats And Controls

| ID | Threat | Control | Owner | Residual risk |
|----|--------|---------|-------|---------------|
| T1 | An app claims to be a trusted client and has that client's remembered decisions applied | The caller comes only from Android (`callingPackage` and the certificate from the package manager). MainActivity receives only a token, never the request or the caller (gap analysis H1) | #7 (closed); #84 for grants without a certificate | Grants without a certificate: F4 (#84) |
| T2 | A request is attributed to Symudol itself, whose grants would then serve any caller | Symudol as its own caller is treated as unknown in the bridge and the provider, and no grant names Symudol's package (gap analysis M3) | #11 (closed) | Low |
| T3 | A remembered grant for one kind signs every kind in the background | A broad allow (any kind) is never stored as a remembered decision (`isRememberable`), and `sign_event` without an integer kind matches no grant | #5, #10 (closed) | Low |
| T4 | A remembered `sign_message` grant signs a Nostr event, since `sha256` of an event's serialised form is its id (gap analysis H2) | `sign_message` refuses any message that is an event serialisation, in both the intent and the provider paths (`_isEventSerialisationMessage` in `nip55_controller.dart`) | #8 (closed) | Low |
| T5 | A background request for another account is answered with the active one, or a malformed `kind` is read as 0 (gap analysis M2) | The provider checks `current_user` against the active identity and refuses a `sign_event` with no integer kind | #10 (closed) | Low |
| T6 | The key stays in native memory after the app is gone and the provider keeps answering (gap analysis H3) | The native copy is a `ByteArray`, cleared on lock, on `MainActivity.onDestroy` and at the background lock deadline, and every read checks the deadline, which is timed on `elapsedRealtime` (`Nip55CryptoBridge.kt:30`). An unlock that finishes after Symudol went to the background gets the same background lock and deadline (`DiogelAppState._handleVaultControllerChanged`) | #9 (closed), GHSA-r5rw-vx4p-jj56 | The key is in process memory while unlocked; a memory dump on a compromised OS is out of scope |
| T7 | A lock and the unlock just before it race, and the key is put back after the lock (gap analysis M5) | A lock always wins over an earlier unlock in `Nip55Controller` | #13 (closed) | Low |
| T8 | Hand-written native curve code produces a bad or leaky signature (gap analysis M4) | Native code never signs. Dart signs and verifies every signature. Native ECDH for NIP-04 and NIP-44 runs only while `Nip55NativeCrypto.selfTestPassed` | #12 (closed) | Native ECDH still uses non-constant-time `BigInteger` code. Accepted in section 7 |
| T9 | A hostile app or client floods the user with approval screens until one is approved by habit | Foreground rate limit at B1. One review at a time: a second request is completed by a remembered decision, deferred, or rejected without touching the active one. A NIP-46 session may have at most 20 requests waiting for review (`nip46_controller.dart:99`). An iOS notification says only that a request came, and tapping it approves nothing: the same review shows after the unlock (#62) | #68 (closed, tests) | Habituation across separate bursts remains |
| T10 | An approval leaves the user unable to tell what they are signing | `ApprovalScreen` shows caller, method, kind label (`nostr_event_kind_registry.dart`) and content, and marks broad requests | Kind 5 and 31234 briefs (done) | Unknown kinds are shown with a range label, not a description |
| T11 | Event content, plaintext or grants reach logcat, where other tools and bug reports can read them (gap analysis M6) | Kotlin logs only through `DiogelLog`: debug lines exist only in debug builds, and warnings carry only the exception class (`DiogelLog.kt:5-20`). R8 strips `Log.v/d/i` from release builds (`android/app/proguard-rules.pro:4-8`). Dart logs only through `diogelLog` (`lib/app/diogel_log.dart`) | #14 (closed, PR #92) | Low. See F1 |
| T12 | A backup or device transfer copies the vault, grants and NIP-46 session keys off the phone (gap analysis M7) | `android:allowBackup="false"`, and `res/xml/data_extraction_rules.xml` excludes every domain from `cloud-backup` and `device-transfer`, which Android 12 and above still allow with the flag alone. `BackupPolicyTest` checks both. On iOS, Keychain items are this-device-only and never synchronizable (#51), so an encrypted backup restores them only to the same phone | #15 (closed), #51 | Low. Backups taken by earlier builds expire on Android's schedule. Keys move to a new phone only through a user-requested nsec export (#24, T24) or an encrypted backup file (#25, T25) |
| T13 | The nsec import field, decrypted previews or the key are captured by screenshot, screen recording or the recent-apps preview (gap analysis M9) | `FLAG_SECURE` is set app-wide on MainActivity's window before `super.onCreate`, so every Flutter screen and dialog is covered from the first frame (`MainActivityWindowTest`). The nsec import fields turn off IME personalised learning. On iOS an opaque native cover goes over the window when the scene resigns active, so the app switcher's snapshot shows no screen (`PrivacyCover` in `AppDelegate.swift`, #58) | #15 (closed); #58 for iOS | Low on Android. Every clipboard copy is marked sensitive (#94, `SensitiveClipboard.kt`), selections of secrets cannot be copied (#96, `lib/app/sensitive_selection.dart`), and a copied nsec is cleared after 60 s. On iOS copies are local-only, so Universal Clipboard never sends them to other devices, and a copied nsec carries a 60 s expiry that iOS enforces (`SensitiveClipboard` in `AppDelegate.swift`, #58). **iOS can't block screenshots or screen recording**, so a screenshot of an open secret is the remaining iOS risk; SR-23 is fully met on Android only |
| T14 | A finder with a stolen phone guesses the 6-digit PIN (gap analysis M8) | Argon2id at 64 MiB, 3 passes, 1 lane. Each attempt is counted before the check. The lockout escalates from 30 s at 5 failures to a 24 h cap from 14, is timed on `elapsedRealtime` plus the boot count, and restarts on reboot (`vault_service_impl.dart:65,78-98`). On iOS it is timed on `CLOCK_MONOTONIC` plus a boot identifier, not wall time (`BootClock` in `AppDelegate.swift`, #58). An optional wipe follows 10, 15 or 20 failures ([pin-protection.md](pin-protection.md)) | #16 (closed, PR #100) | A 6-digit PIN has 10^6 values. A successful biometric unlock clears the lockout (T23) |
| T15 | Unlocking is treated as consent to the request that was waiting | After an unlock the waiting request goes back through the approval policy (`resumePendingAfterUnlock`): a remembered decision completes it, anything else is shown for review | Existing behaviour | Low |
| T16 | A remembered rejection or a timed allow never expires | Grants carry `expiresAt` (`justOnce`, `eightHours`, `always`) and expired grants match nothing, in Dart and in the native mirror | Timeframe brief (done) | Low |
| T17 | A NIP-46 client gets more than it asked for at connect, or a broad grant matches before review (gap analysis M1) | Connect-time permissions are saved as kind-specific grants. A broad allow never auto-approves (`nip46_approval_policy_test.dart`) | #28 (closed, PR #137) | Low |
| T18 | NIP-46 session keys are read from storage and used to impersonate Symudol to a paired client | Encrypted under a key derived from the vault's DEK with HKDF, so storage alone gives no session key and NIP-46 starts only after an unlock (SR-27) | #32 (closed, PR #139) | After an unlock the keys stay in memory until the process ends, so a request that arrives while locked can be held (SR-31) |
| T19 | A NIP-46 request that needs review is never shown, and the client times out | NIP-46 requests are reviewed on the Approval screen (`pendingMethodRequests`, `lib/features/nip46/application/nip46_providers.dart:72`), which reads them through `Nip46ApprovalSource` wherever NIP-46 is enabled: always on iOS, and on Android outside release builds unless built with `SYMUDOL_ENABLE_NIP46` (#49). A request that times out is answered with an error | #27 (closed, PRs #134 and #135) | Low |
| T20 | Relays learn which pubkeys the user holds and when the app is opened | Profiles are fetched only when the user asks, after a confirmation that names the relays | #83 (closed, PR #90). See F3 | When the user asks, the named relays learn the pubkey and the IP address |
| T21 | A relay replays or reorders NIP-46 requests | Events from any key other than the session's client are dropped. Subscriptions use `since`, moved only by the relay's `EOSE`. Duplicate event ids are ignored. A response with no `OK` is sent again, unchanged, on reconnect for 60 s | #30 (closed, PR #112), #54 | Low |
| T22 | A malicious update is signed with a stolen or leaked key and installs over Symudol, or a debug-signed build is shipped (gap analysis R1) | Two keys (#37). The app signing key signs what users install; it is kept offline with an offline backup, and Play App Signing holds a copy that Google encrypted on upload with PEPK. The upload key signs release builds when it is configured, and the bundle sent to Play is the only one distributed; on the release machine it comes from the gitignored `android/key.properties` or `SYMUDOL_UPLOAD_*` variables (`android/app/build.gradle.kts`), and for CI publishing (#89) its keystore lives only in repository secrets, decoded to a job-local file the runner deletes on every outcome. `bundleRelease` fails without it, so a Play bundle is never debug-signed. Before any upload, the release workflow verifies the APK's signer against the upload key's SHA-256 fingerprint, so the wrong key leaves a dead run rather than a bad release. A lost or leaked upload key is reset through Play without changing the app's signature. Both SHA-256 fingerprints are recorded in `documentation/releasing.md`. iOS (#52): builds are signed on a macOS runner by `.github/workflows/ios-testflight.yml`, started by hand, with secrets in an environment only `master` can use. The distribution certificate comes from the match repository, decrypted with `MATCH_PASSWORD`, through a GitHub App token that reaches only that repository and is read-only except on the bootstrap run; the API key `.p8` is decoded to a job-local file deleted on every outcome. Uploads go to internal TestFlight with no testers, and Apple re-signs everything it distributes | #37, #89, #52 | A leaked app signing key lets anyone sign an update that installs over Symudol, and cannot be rotated for existing installs; it is kept offline for that reason. Direct APKs signed with it are out of scope for 1.0. The upload key in CI secrets is an accepted risk in section 7, as are the iOS signing secrets |
| T23 | The vault is unlocked with a biometric the owner didn't choose to give: a finder enrols their own fingerprint, or forces the owner's finger | Biometric unlock is opt-in and needs the PIN to turn on. The Keystore key needs `BIOMETRIC_STRONG` for each use and is invalidated when a fingerprint is added (`BiometricVault.kt:244-248`). The PIN is needed after a reboot or 72 h from the last PIN check (`vault_service_impl.dart:69`; [biometric-unlock.md](biometric-unlock.md)). On iOS a Keychain item with `.biometryCurrentSet` holds the DEK: each read needs Face ID or Touch ID, and enrolling a new face or finger makes it unreadable (#58) | #23 (closed, PR #107; hardening PR #109); #58 for iOS | A forced finger works within 72 h of the last PIN, as with any phone's fingerprint unlock. A fingerprint unlock also clears a PIN lockout |
| T24 | The nsec is shown or copied to someone other than the owner, or handed out after the vault locks | The export screen warns first, asks for the PIN (charged like an unlock) and keeps the key hidden until the user asks. A copy is marked sensitive and cleared after 60 s. A lock that starts during the export hands out nothing (`vault_service_impl.dart:857-893`, `export_key_screen.dart:12-20`) | #24 (closed, PR #132) | Once shown or copied, the key is outside Symudol's control |
| T25 | A stolen backup file is opened by guessing its passphrase, or a crafted file exhausts the phone on restore | A backup needs the PIN and a passphrase of at least 12 characters (`vault_service_impl.dart:795-807`). Keys are NIP-49 `ncryptsec` under scrypt `log_n` 16. Restore refuses a cost above `log_n` 20, files over 1 MiB and more than 100 identities (`nip49.dart:17-21`, `vault_backup.dart:14-17`) | #25 (closed, PR #130) | A weak passphrase can be guessed offline |
| T26 | The vault is erased by accident, or by a finder | Wipe Vault in Settings needs `WIPE` typed and names what is lost (`wipe_vault_dialog.dart`). Forgot PIN explains and offers the same wipe. The wipe after failed PINs is off by default and can only be set while unlocked (`vault_service_impl.dart:58-60,566-580,1169-1170`). A NIP-55 client waiting for unlock is answered when the wipe finishes (#104). A storage read that fails deletes nothing (on Android, `resetOnError: false`): start-up shows an error with a retry, and erasing from there needs the same `WIPE` (`storage_error_screen.dart`) | #20, #22, #16 (closed), GHSA-qgvj-2c7p-3wm7 | A finder can erase the keys; recovery needs a backup or an exported key |
| T27 | Symudol signs and publishes an event of its own that the user did not mean to send | Profiles (kind 0, #41) and relay lists (kind 10002, #88) are signed only after a confirmation that names what is published, the identity that signs it and each relay (`lib/features/profile/presentation/publish_dialog.dart:6-8,25`). The dialog doesn't repeat the event's content: the user sees the fields on the edit screen just before, and a profile also keeps any fields of the latest published profile that Symudol doesn't edit. A Blossom upload authorisation (kind 24242, #43) is signed only after a confirmation that names the upload server; that dialog doesn't show the authorisation itself (`profile_edit_screen.dart:201-217,755-781`; the authorisation is `blossom_client.dart:12,32-48`) | #41, #88, #43 (closed) | The named relays and the Blossom server learn the pubkey and the IP address |
| T28 | A NIP-05 check is used to probe the user's local network, or runs without the user asking | NIP-05 is checked only when the user asks. Identifiers with an IP address, a port, a path or a local-network domain are refused (`lib/features/profile/data/nip05_client.dart:46-54,64-87`) | #44 (closed, PR #131) | The identifier's domain learns the IP address when the user asks |
| T29 | A `nostrconnect:` link or QR code pairs a client the user did not approve, or leaks its secret | The link alias is off unless NIP-46 is enabled. The link is handed to Dart once and never logged. A nostrconnect session opens its relays, which the client chooses and the approval lists, only once the user approves the connection (`Nip46Controller.approveConnection`), and a re-pairing replaces an unused session only after approval. On iOS the scheme is always registered, as NIP-46 is always on, and another app may claim it too; the Universal Link is tied to Symudol and keeps the parameters in the fragment, so `diogel.io` never receives the secret. The `symudol` scheme, which clients detect Symudol by, can likewise be registered by another app: iOS doesn't say which app answers `canOpenURL` or receives the link, so such an app could pass as Symudol and receive the client's secret, though never Symudol's keys. `Nip46TokenCodec.linkToNostrconnect` accepts only `symudol://connect` with one `uri` parameter that is a `nostrconnect://` URI, and the integration note tells clients to prefer the Universal Link (#190). Every route still ends at the approval | #31 (closed, PR #140), #55, #190 | Low |
| T30 | A client with a remembered decrypt decision reads data the account encrypted to itself, such as NIP-78 app data and wallet backups, NIP-51 private list items or NIP-60 wallet events | A NIP-04 or NIP-44 decrypt whose counterparty is the active identity (`isSelfDecrypt`, `lib/features/requests/domain/self_decrypt.dart`) is never answered by a remembered allow or by a NIP-46 permission granted at connect, in Dart (`Nip55ApprovalPolicy`, `Nip46ApprovalPolicy`) and in the native mirror (`Nip55PermissionMirror.decide`), so the ContentProvider returns `null` and the client falls back to the intent. Its review offers no remember option and says what is being read, and approving or rejecting it saves no grant. A `decrypt_zap_event` takes the other party from an event the client supplies, so a zap whose other party would be the active identity is refused, approved or not (`DartNostrCryptoService.decryptZapEvent`, `Nip55NativeCrypto.decryptZapEvent`). A remembered reject still answers it. Encrypting to oneself is unchanged. Related to T1 and T17 | GHSA-3626-rh3h-mqfg, GHSA-m88f-hm7g-65wr | An approved self-decrypt answers that one request only; a client the user approves each time still reads what it is approved to read |
| T31 | An old vault survives an uninstall on iOS, where the Keychain outlives the app, and a reinstall finds it | The app keeps an install marker in its own container, which an uninstall deletes. On iOS, a start that finds a vault but no marker wipes it before anything reads it, then makes the marker; a failed wipe makes no marker, so the next start tries again. Android is never checked (`vault_service_impl.dart`, `install_marker.dart`) | #51 | Whoever reinstalls Symudol on a found phone erases the vault, as with Wipe Vault (T26); nothing is read. A vault from an earlier install is recovered only from an exported key or a backup file |
| T32 | Diogel's push service, or whoever breaks into it, learns who uses which client and when | Off by default, and the switch names the relay and says what Diogel sees. Diogel's relay is added only to connections made while it is on: named in a `bunker://` token, or given to a `nostrconnect://` client that asks with `switch_relays` (`Nip46Controller.relayForNewConnections`). Only connections that use it are registered, by connection key, never the npub. Revoking a connection removes it; turning the setting off or wiping the vault removes all of them and stops the phone's notifications (`nip46_push_registration.dart`) | #59 | The service sees the phone's push token and IP address, the client's connection key, and when requests arrive. A connection keeps Diogel's relay after the setting is turned off, until it is revoked, so the relay's operator still sees its encrypted traffic. A removal that fails while offline is tried again when Symudol comes back to the foreground, but not after a restart, a wipe or turning the setting off; the service then drops the registration after 30 days, or sooner if Apple reports the token as gone |

## 5. Security Requirements

The requirements derived from this model are the signer security requirements (SR-1 to SR-32) in
the Diogel workspace. Each requirement names the threats it answers.

## 6. Findings In Current Code

Open findings are conditions in `v1.0.0`, not hypotheticals. Closed findings were fixed before
`v1.0.0` and are kept as history. Findings already owned by an open
issue are listed in section 4 and not repeated here unless more detail is needed.

### Open

#### F4 - Grants without a certificate

Open, low severity: see [diogel-io/symudol#84](https://github.com/diogel-io/symudol/issues/84).

### Closed

#### F1 - Release builds logged request details

Severity: medium. Owner: #14. Fixed by PR #92.

`MainActivity.kt` logged the whole intent on create and on new intent, and part of the synced grant
JSON, in release builds. It now logs only the intent action, in debug builds
(`MainActivity.kt:57,255`). Provider lines are debug-only, and R8 strips any other debug logging
from release builds.

Tests: `Nip55LoggingTest` (`signingRequestsDoNotLogTheEvent`,
`encryptionAndDecryptionDoNotLogPlaintextOrCiphertext`, `malformedGrantsDoNotLogGrantData`,
`onlyDiogelLogWritesToTheSystemLog`); `MainActivityLoggingTest` (`onCreateDoesNotLogTheIntent`,
`onNewIntentDoesNotLogTheIntentOrTheRequest`); `test/app/diogel_log_test.dart` ("only diogelLog
writes logs under lib/").

#### F2 - Backups could carry grants and NIP-46 session keys

Severity: medium. Owner: #15. Fixed by PR #93.

`AndroidManifest.xml` set no `android:allowBackup` and no data-extraction rules, so the default
applied, and a backup could carry remembered decisions and NIP-46 session keys. Backup and device
transfer are now off (`AndroidManifest.xml:32-33`, T12). Since #32, NIP-46 session keys are also
encrypted under a key derived from the vault's DEK (T18).

Tests: `BackupPolicyTest` (`backupIsOff`, `theManifestPointsAtTheRules`,
`cloudBackupAndDeviceTransferExcludeEverything`); `MainActivityWindowTest`
(`theWindowIsSecureBeforeFlutterStarts`).

#### F3 - Profiles were fetched without the user asking

Severity: medium. Owner: #83. Fixed by PR #90.

The Accounts and Requests screens fetched profile metadata for every identity from two public
relays on each visit, so each relay learnt every pubkey the user holds, linked to one IP address.
Profiles are now fetched only when the user asks, after a confirmation that names the relays. This
follows the rule #44 adopts for NIP-05 (fetch only on request).

Tests: `test/features/profile/application/profile_providers_test.dart` ("reading a profile does not
fetch it"); `test/features/accounts/presentation/accounts_screen_profile_test.dart` ("opening the
Accounts screen fetches no profile", "cancelling the confirmation fetches nothing").

## 7. Accepted Risks

- **Native ECDH is hand-written and not constant-time.** It is used only for remembered NIP-04 and
  NIP-44 encrypt and decrypt, behind the self-test. Moving these to Dart or a vetted library is a
  follow-up from #12.
- **scrypt for backup keys is hand-written Kotlin** (`Scrypt.kt`), tested by `ScryptTest`.
- **The provider bridge has a 500 ms limit** (`Nip55ProviderBridge.kt:18`). A background request
  that Dart cannot answer in time returns nothing, and the client falls back to an intent. This
  fails closed.
- **NIP-46 runs in the background only while Symudol's activity exists.** It starts on unlock
  when a client is connected, and an opt-in foreground service keeps its relays open while
  Symudol is in the background. Swiping Symudol away ends it, and nothing wakes Symudol once its
  process is gone. A request that arrives while the vault is locked is held and decided after
  unlock (SR-31, #29). On iOS nothing runs in the background, except a background task of up to
  10 s that lets a response already being answered reach its relay. A request with a remembered
  allow that arrives in those seconds is answered as it would be in the foreground. Coming back
  replaces every relay connection (#54).
- **NIP-46 duplicate requests (T21).** Duplicate event ids are refused (`nip46_controller_test.dart`
  "duplicate inbound event IDs are ignored"). NIP-46 is hidden in release builds (#26).
- **`get_public_key` is answered while the vault is locked** to a client with a remembered
  decision, from the persisted public key. The key is public, and the client already holds it.
- **No product analytics.** Symudol adds none, by choice.
- **The upload keystore lives in GitHub secrets for CI publishing (#89).** Whoever gains write
  access to the repository's Actions, or tricks the release workflow into running its own code on
  release, could extract it. Mitigations: the keystore exists only in secrets (never in the
  repository, logs, or a commit), the runner decodes it to a job-local file deleted on every
  outcome, the signer fingerprint is checked against the documented value before any upload runs,
  and a Play upload lands as a draft a person must approve in the console. A leaked upload key is
  reset through Play without touching the app signing key. The app signing key itself stays offline
  and is never in CI.
- **The iOS signing secrets live in GitHub (#52).** The App Store Connect API key, the signing
  repository's GitHub App key and `MATCH_PASSWORD` are in the `ios-testflight` environment's
  secrets, and the encrypted distribution certificate is in `diogel-io/symudol-ios-signing`.
  Anyone who can change that workflow on `master`, or a repository admin (who can bypass the
  environment's branch rule), could extract them. Mitigations: the workflow runs only by hand, and
  only `master` can use the environment; the App token reaches only the signing repository, lasts
  an hour, and can write only on a bootstrap run; the `.p8` file is deleted on every outcome; an
  upload reaches nobody until a person adds testers or submits the build for review. Each secret
  can be revoked or rotated (`documentation/releasing.md`, "iOS: TestFlight"), and none of them can
  sign an Android update or change what Apple distributes without review.
- **The Zapstore publisher key lives in GitHub secrets (#89).** It signs only the Zapstore catalog
  events; it cannot sign Android updates. `zapstore.yaml` records its public half, and the publish
  job checks the secret's npub against it before `zsp publish` runs (zsp 2 ignores the field), so a
  wrongly configured secret fails the publish rather than publishing under the wrong identity.

## 8. Verification Hooks

These are covered by automated tests today, and must stay covered:

- The caller is the one Android reports, whatever the extras say (T1): `Nip55BridgeActivityTest`,
  `Nip55HandoffTest`.
- An answer goes only to the bridge that owns the request (T1, T9): `Nip55RequestRouterTest`.
- The Dart and Kotlin permission matchers agree, and a caller without a certificate is never
  remembered (T1, #17): `Nip55PermissionParityTest`,
  `test/features/nip55/application/nip55_controller_test.dart`.
- The provider answers only remembered decisions, for the right caller and account, refuses a
  `sign_event` without an integer kind, and never signs natively (T3, T5, T8):
  `Nip55ContentProviderTest`.
- The native key is zeroed when cleared, replaced or past the deadline (T6): `Nip55CryptoBridgeTest`.
- A failed self-test stops native encryption (T8): `Nip55ContentProviderTest`.
- A `sign_message` event serialisation is refused, and a concurrent intent is rejected as busy
  (T4, T9): `test/features/nip55/application/nip55_controller_test.dart`.
- A broad allow is never remembered (T3): `test/features/nip55/application/nip55_controller_test.dart`.
- An expired grant matches nothing (T16): `test/features/nip55/domain/nip55_approval_policy_test.dart`.
- No log line carries event content, plaintext or grant data, and only the log wrappers write logs
  (T11): `Nip55LoggingTest`, `MainActivityLoggingTest`, `test/app/diogel_log_test.dart`.
- Backup and device transfer exclude every domain (T12): `BackupPolicyTest`.
- iOS Keychain items are this-device-only and not synchronizable (T12): `test/app/secure_storage_options_test.dart`.
- A vault left by an earlier install is wiped on iOS and never on Android (T31):
  `test/features/vault/domain/vault_reinstall_test.dart`; on the iOS simulator,
  `integration_test/ios_smoke_test.dart` (the reinstall step).
- `FLAG_SECURE` is set app-wide on MainActivity's window, not per screen (T13): `MainActivityWindowTest`.
- Clipboard copies are marked sensitive (T13): `SensitiveClipboardTest`,
  `test/app/sensitive_clipboard_test.dart`.
- The lockout does not shorten when the clock moves and restarts on reboot (T14):
  `test/features/vault/domain/vault_service_test.dart` ("the lockout is timed on the monotonic clock
  only", "an elapsed clock that went backwards restarts the lockout", "a reboot restarts the
  remaining lockout").
- A decrypt whose counterparty is the account itself is never answered by a remembered or
  connect-time allow, is never remembered, and a remembered reject still answers it (T30):
  `test/features/requests/domain/self_decrypt_test.dart`, `Nip55PermissionParityTest` (the
  `*/self/*` cases), `Nip55PermissionMirrorTest`, `test/features/nip55/application/nip55_controller_test.dart`,
  `test/features/nip46/domain/nip46_approval_policy_test.dart`,
  `test/features/nip46/application/nip46_controller_test.dart` and
  `test/features/requests/presentation/approval_screen_test.dart` ("a decrypt of the account's own
  data …"); `provider_self_decrypt` on a device. Nor does a zap event read it:
  `test/features/signing/data/dart_nostr_crypto_service_test.dart` ("decryptZapEvent refuses the
  account as the other party …") and `Nip55ContentProviderTest`
  (`aZapNeverReadsDataTheAccountEncryptedToItself`); `provider_zap_self_decrypt` on a device.
- A NIP-46 kind-specific grant is matched by kind, and a broad one never skips review (T17):
  `test/features/nip46/domain/nip46_approval_policy_test.dart` ("a kind grant allows only its own
  kind", "a broad allow grant never auto-approves").
- No network request is made before the user asks for profile data (T20):
  `test/features/profile/application/profile_providers_test.dart`,
  `test/features/accounts/presentation/accounts_screen_profile_test.dart`.
- Duplicate NIP-46 event ids are ignored (T21): `test/features/nip46/application/nip46_controller_test.dart`.
- Biometric unlock needs the PIN to turn on, an added fingerprint turns it off while the PIN still
  works, and the PIN is asked for again after a restart or 72 h (T23):
  `test/features/vault/domain/vault_service_test.dart` ("turning it on needs the PIN, then the
  prompt", "72 hours after the last PIN, the PIN is needed first", "an invalidated key turns it off,
  and the PIN still works"); `test/features/vault/presentation/biometric_unlock_test.dart` ("after a
  restart it asks for the PIN, without a prompt").
- The nsec export asks for the PIN first, hides the key until asked, clears the clipboard after
  60 s, and hands out nothing once a lock starts (T24):
  `test/features/accounts/presentation/export_key_screen_test.dart`,
  `test/features/vault/domain/vault_service_test.dart` ("a lock that starts during the export hands
  out nothing").
- A backup refuses a short passphrase, and restore refuses an oversized cost or file (T25):
  `test/features/vault/domain/vault_backup_service_test.dart`,
  `test/features/backup/domain/vault_backup_test.dart`.
- The wipe needs `WIPE` typed, and the wipe after failed PINs fires only at the chosen count (T26):
  `test/features/settings/presentation/wipe_vault_dialog_test.dart`,
  `test/features/vault/domain/vault_service_test.dart`.
- NIP-05 identifiers with an IP address or a local-network domain are refused (T28):
  `test/features/profile/data/nip05_client_test.dart`.
- A nostrconnect session opens no relay until it is approved (T29):
  `test/features/nip46/application/nip46_controller_test.dart` ("opens no relay until the connection
  is approved (#31)", "a rejected connection never opens a relay (#31)").

`nip55_device_check.sh` with `tools/nip55-test-client/` covers the same NIP-55 cases on a device
([nip55-device-checks.md](nip55-device-checks.md)).

## 9. Open Items

1. **iOS.** The Notification Service Extension cannot ask for the PIN. Option A (notify and
   approve) keeps the PIN guarantee; option B (auto-sign remembered permissions) stores the key
   where the extension can read it. The choice is diogel-io/workspace#41, then #60 and #63. This
   model must be extended before iOS ships.
   On iOS the NIP-55 gateway and native sync are no-ops, so the private key is never passed to a
   platform channel there (#48). iOS signs over NIP-46 only, in the foreground: the Approval
   screen shows no NIP-55 request there and Settings no Trusted apps (#49).
2. **NIP-46 for Android 1.0.** Decided in #26 (PR #111): NIP-46 is hidden in release builds unless
   built with `SYMUDOL_ENABLE_NIP46` (`lib/features/nip46/application/nip46_feature.dart:10-11`).
   iOS builds always include it (#49); the Android gate is unchanged.
   T17, T19 and T21 are closed (#28, #27, #30).
3. **Grants without a certificate (F4).** #84.
4. **Release signing (T22).** Done in #37: release bundles are signed with the upload key, and Play
   App Signing holds the app signing key.

## References

- The signer security requirements (SR-1 to SR-32), in the Diogel workspace.
- The 2026-10-04 Symudol gap analysis (findings H1 to H3 and M1 to M9), in the Diogel workspace.
- The Symudol product brief, in the Diogel workspace.
- Decision records in this folder: [nip55-native-crypto-decision.md](nip55-native-crypto-decision.md),
  [nip55-contentprovider-mvp.md](nip55-contentprovider-mvp.md),
  [backup-and-screen-capture-decision.md](backup-and-screen-capture-decision.md),
  [pin-protection.md](pin-protection.md), [biometric-unlock.md](biometric-unlock.md),
  [nip46-client-interop.md](nip46-client-interop.md),
  [nip55-device-checks.md](nip55-device-checks.md).
- The Porwr approval threat model this one follows: `diogel-io/porwr` `docs/threat-model.md`.
