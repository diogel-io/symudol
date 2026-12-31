# iOS TestFlight Checks

Status: active

Tracking issue: diogel-io/symudol#56

This is the script a tester follows on an iPhone to check an internal TestFlight build of Symudol,
and the record of the latest run. It covers the first iOS milestone: the vault, identities and
NIP-46 signing **while Symudol is open**. Any iPhone will do, including a borrowed one. The unit
tests and the `ios-simulator` CI job cover what they can; this covers what only a real phone,
a real client and a real relay can show.

The deeper NIP-46 matrix, with relay AUTH, network drops and more clients, is in
[nip46-client-interop.md](nip46-client-interop.md). How builds reach TestFlight, and how a tester
is added, is in [releasing.md](releasing.md#internal-testers).

## Before You Start

- **A throwaway identity only.** Never use a real key or a real account. Create a new identity in
  Symudol, or import one made for testing.
- **An invite.** The tester's Apple ID must be in the "Symudol internal" TestFlight group
  ([releasing.md](releasing.md#internal-testers)).
- **A client.** Coracle or Nostrudel on the web, in a desktop browser with a fresh profile. A
  phone browser works too, but a second screen makes QR codes easier.
- **What to expect in the background.** iOS freezes Symudol, and its connections, seconds after it
  leaves the foreground. In this milestone Symudol signs only while it is open. A request sent
  while it is in the background may time out in the client; that is expected, not a failure.
  Record what happens in check 7.

## Checks

Record pass, fail, or skipped with a reason for each check. A failure gets its own bug issue,
with the build number, iPhone model and iOS version.

1. **Install.** Open the TestFlight invite on the iPhone, install TestFlight if asked, and install
   Symudol. Note the build number TestFlight shows (for example 1.0.1 (12)). Don't use a
   measuring build ([releasing.md](releasing.md#measuring-build-57)): if **Settings** ends with a
   **Diagnostics** section, install another build.
2. **Create the vault.** Open Symudol. Under **Create a security PIN**, choose a PIN and confirm
   it. Then open **Settings → Biometric Unlock** and turn it on: enter the PIN, then confirm with
   Face ID or Touch ID. The wording names the phone's own method (Face ID or Touch ID), and iOS
   asks once for permission to use Face ID.
3. **Add an identity and its relays.** On **Accounts**, tap **Add New** and either create
   one (**Create New Identity**, display name "Symudol TestFlight") or import a test key
   (**Import Private Key**). The identity appears in the list. A `bunker://` token uses only the relays in the identity's
   relay list, and a new identity has none, so give it one: tap **Relays** (the hub icon) on the
   identity, then **Load relays**. If it says **No relay list found**, tap **Create a relay
   list**, add one or two public `wss://` relays the client can reach (for example
   `wss://relay.damus.io` and `wss://nos.lol`), tap **Save**, then **Sign and publish**.
   **Relays published** shows which relays took it.
4. **Pair with `bunker://`.** Open **Settings → Remote Signer (NIP-46)**, tap **New connection**,
   and stay on **Generate bunker://**. It names the relays from check 3; if it doesn't, tap
   **Look up my relays**. Tap **Generate bunker:// token**. In the client, choose
   "log in with a remote signer" (or bunker) and paste the token with **Copy**, or scan its QR
   code. Symudol shows **Remote Signer Request**; tap **Approve**. The client shows the throwaway
   account's profile. If the client asks for the public key, approve **Share public key**.
   If a dark red box appears instead, naming an error, take a screenshot of it and record it.
5. **Sign while open.** With Symudol open, post a note from the client. Symudol shows
   **Approval Request** for a Text note; leave **Just once** selected and tap **Sign event**. The
   note appears in the client. Post a second note and tap **Reject**: the client reports that the
   signer refused, and the note is not published.
6. **Pair with `nostrconnect://`.** In the client, log out and start its `nostrconnect://` flow.
   In Symudol, open **Remote Signer (NIP-46) → New connection → Connect to a client**, then either
   tap **Scan QR code** and scan the client's code, or paste its URI and tap
   **Import and connect**. Approve. The client accepts the connection; sign one note to confirm.
7. **Foreground only.** Send Symudol to the background (go to the home screen). From the client,
   post a note. Wait about a minute, then open Symudol again. Record what happened: the request
   is shown for review and the note posts once signed, or the client timed out. Also record the
   relay the session uses: whether a request survives depends on the relay keeping it.
   Then approve a request and go to the home screen straight away: the client still gets the
   signature.
8. **Lock, restart and cover.**
   - Open the app switcher: Symudol shows its cover, not the screen behind it.
   - Tap **Settings → Lock Vault**. Unlock with Face ID or Touch ID.
   - Restart the iPhone and open Symudol. It asks for the PIN, not Face ID or Touch ID; after
     the PIN, biometric unlock works again.
   - Open the paired session's client again: it reconnects without a new approval.
9. **Universal Link** (skip until `diogel.io` serves its association file, diogel-io/website#15).
   Build `https://diogel.io/connect/<client-pubkey>#<params>` from a client's `nostrconnect://`
   URI, as [nip46-client-interop.md](nip46-client-interop.md) check 12 describes, and tap it in
   Notes. Symudol opens on the approval.
10. **`symudol://` link** (diogel-io/symudol#190). On a computer, percent-encode a client's
    `nostrconnect://` URI as one value (for example with `encodeURIComponent`), and send yourself
    `symudol://connect?uri=<encoded URI>`. Open it on the iPhone, in Safari's address bar or
    from Notes. Symudol opens on the approval; approve, and the client accepts the connection.
    Then open `symudol://` and `symudol://other`: each only opens Symudol.

When you finish, revoke the sessions in **Remote Signer (NIP-46)**, and log out of the client.

## Latest Run

Not yet run.

| Field | Value |
|---|---|
| Date | |
| Build (TestFlight) | |
| iPhone model | |
| iOS version | |
| Client and version | |
| Relay | |

| Check | Result | Notes |
|---|---|---|
| 1. Install | | |
| 2. Create the vault | | |
| 3. Add an identity and its relays | | |
| 4. Pair with `bunker://` | | |
| 5. Sign while open | | |
| 6. Pair with `nostrconnect://` | | |
| 7. Foreground only | | |
| 8. Lock, restart and cover | | |
| 9. Universal Link | | |
| 10. `symudol://` link | | |
