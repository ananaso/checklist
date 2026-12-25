# 0004 Android app: OAuth login, tokens checked by Authelia

**Status.** Accepted. Replaces the login in [0002](0002-android-online-only.md).

**Decision.** The Android app logs in with OAuth, in a browser tab. Authelia is the provider and the app a public
client of it. The app keeps the tokens encrypted on the phone and sends the access token with its calls; Caddy asks
Authelia about it as it does about the web app's cookie, and the server sees the same `Remote-User` header. The token
opens only the checklist site. It lasts an hour and is renewed with a refresh token, which lasts 3 months from its last
use. The web app is unchanged.

**Why.** A token in the app can be revoked, is good for one site only, and keeps the password and the login cookie out
of the app. The server still makes no outbound connections and needs no settings for it.

**What Authelia requires** of tokens that open a site (its `authelia.bearer.authz` scope), and what that made
necessary:

- The request is pushed to Authelia before the browser opens it (PAR). AppAuth can't do that, so the app has its own
  small OAuth client (`lib/server/oauth.dart`).
- The result is posted as a form (`form_post`), and a form can't be posted to an app. The checklist server takes it
  at `/oauth/callback` and answers with a page that opens the app's URL scheme. PKCE makes the code useless to another
  app that claims the scheme.
- Consent is asked at every login.

**Rejected.**

- **The server checking tokens itself.** It would have to call Authelia, which the isolated network
  ([0001](0001-isolated-container-network.md)) rules out.
- **App links** (an `https` address that opens the app). The server's domain isn't known when the APK is built.
- **A loopback address on the phone** for the result. The app is in the background then, and browsers increasingly
  restrict pages that send to local addresses.

**Consequences.** The gateway holds the client's configuration, and two more secrets. A new server must be in the
client's `audience` and `redirect_uris` there. Authelia has no command to revoke tokens: for a lost phone, delete them
from its database (the gateway's README). Revoking takes effect on calls at once, but a live-update connection that is
already open lasts until it drops; it carries no data, only that something changed.
