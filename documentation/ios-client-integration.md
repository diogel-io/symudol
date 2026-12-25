# iOS Client Integration

Status: active

Tracking issue: diogel-io/symudol#190

This note is for developers of Nostr client apps on iOS who want to offer Symudol as a remote
signer. Symudol is a NIP-46 signer on iOS. This note covers how to detect it, how to start a
pairing, and what to expect while Symudol signs only when it is open.

## Detect Symudol

iOS has no "default signer" setting, and an app can't list the other apps installed on the phone.
A client can only check for signers it knows about, by URL scheme. Symudol registers `symudol`.

1. Add `symudol` to `LSApplicationQueriesSchemes` in your app's `Info.plist`, next to any other
   signer you check for:

   ```xml
   <key>LSApplicationQueriesSchemes</key>
   <array>
       <string>symudol</string>
   </array>
   ```

2. Check for it:

   ```swift
   let symudolInstalled = UIApplication.shared.canOpenURL(URL(string: "symudol://")!)
   ```

Any app can register a URL scheme, so a `true` answer means an app that claims `symudol` is
installed, not that it is Symudol. Every pairing still ends at an approval the user sees in the
signer.

## Start a Pairing

Build your usual NIP-46 `nostrconnect://` URI: your client's pubkey, the relays you listen on, a
fresh `secret`, and your `name`, `url` and `image`. Use `wss://` relays, at most 8. Then open one
of these:

- **`symudol://connect?uri=<nostrconnect URI>`**, with the whole URI percent-encoded as one query
  value (for example with `encodeURIComponent`, or `URLComponents` and a `uri` query item). It must
  be the only parameter. Symudol refuses any other `symudol://` form, and `symudol://` alone only
  opens the app. This is the same form as Clave's `clave://connect?uri=`.
- **The Universal Link `https://diogel.io/connect/<client-pubkey>#<params>`**, where `<params>`
  is the query string of your `nostrconnect://` URI. Only Symudol can receive it, and the
  parameters are in the fragment, so the website never sees your secret. Prefer this form once
  `diogel.io` serves its association file (diogel-io/website#15). Until then iOS opens it in
  Safari.

Symudol asks for its PIN if it's locked, then shows the connection for the user to approve. After
approval it sends the `connect` reply.

Symudol uses only the relays you offer that are also in the user's own relay list (NIP-65 kind
10002), and can't connect when there are none. Offer relays from the user's list when you know
it, or let the user choose, and listen on every relay you offer. Send `switch_relays` once
connected: the answer is the relays Symudol kept.

The user can also pair the other way: Symudol shows a `bunker://` token and QR code under
Settings → Remote Signer (NIP-46) → New connection → Generate bunker:// token, which they paste or
scan into your client.

## While Symudol Signs Only When Open

Symudol answers requests while it's open. Background signing is planned (diogel-io/symudol#57).

- iOS freezes an app's connections a few seconds after it leaves the screen. When your client and
  Symudol are on the same iPhone, switching to Symudol to approve can freeze your client's
  subscription, so it may miss the `connect` reply. If it does, start the pairing again. Pairing
  with Symudol's `bunker://` token avoids this: your client stays in the foreground while it
  waits.
- A sign request sent while Symudol is in the background waits until the user opens it, and may
  time out on your side.

## Report a Problem

Open an issue on diogel-io/symudol with the client, its version, the iOS version, and the relay.
Never include a `nostrconnect://` or `bunker://` URI: it carries a secret.
