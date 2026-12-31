# iOS Client Integration

Status: active

Tracking issue: diogel-io/symudol#190

This note is for developers of Nostr client apps on iOS who want to offer Symudol as a remote
signer. Symudol is a NIP-46 signer on iOS. This note covers how to detect it, how to start a
pairing, and what to expect while Symudol signs only when it is open, and how requests can notify its user.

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
approval it sends the `connect` reply to your relays.

The user can also pair the other way: Symudol shows a `bunker://` token and QR code under
Settings → Remote Signer (NIP-46) → New connection → Generate bunker:// token, which they paste or
scan into your client.

## While Symudol Signs Only When Open

Symudol answers requests only while it's open.

- iOS freezes an app's connections a few seconds after it leaves the screen. When your client and
  Symudol are on the same iPhone, switching to Symudol to approve can freeze your client's
  subscription, so it may miss the `connect` reply. If it does, start the pairing again. Pairing
  with Symudol's `bunker://` token avoids this: your client stays in the foreground while it
  waits.
- A sign request sent while Symudol is in the background waits until the user opens it, and may
  time out on your side.

## Notifications About Waiting Requests

A build with notifications (diogel-io/symudol#59) lets the user turn on "Notify me about signing
requests". It is off by default. When a request arrives while Symudol is asleep, the phone shows a
notification with fixed text: it doesn't name your client or the event. The user opens Symudol,
unlocks it, and answers the request as usual. Nothing is signed in the background.

This works only for requests sent through Diogel's relay, `wss://relay.diogel.io`:

- **`bunker://` pairing:** while the user has notifications on, a new token already names the
  relay. Use every relay in the token.
- **`nostrconnect://` pairing:** Symudol uses the relays in your URI, so your client must ask for
  the change. Send `switch_relays` after connecting, then use the relays in the answer from then
  on. A client that doesn't ask still works, but its user gets no notifications.

For a request to reach a sleeping phone:

- Publish it as soon as you create it. The relay refuses NIP-46 events more than 60 seconds old.
- Give the user time to open and unlock Symudol before your client gives up. The relay keeps a
  request for 5 minutes, so waiting longer than that doesn't help.
- Stay subscribed for the answer while you wait, and reconnect if iOS closed the connection.

A notification isn't guaranteed: Apple can delay or drop one, and the user can turn them off.

## Report a Problem

Open an issue on diogel-io/symudol with the client, its version, the iOS version, and the relay.
Never include a `nostrconnect://` or `bunker://` URI: it carries a secret.
