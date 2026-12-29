# 0002 Android app: online only, login in a web view

**Status.** Accepted, except the login: [0004](0004-android-oauth-login.md) replaced the web view and session cookie
with OAuth. The lists are still online only.

**Decision.** The Android app keeps no lists of its own. Like the web app, it reads and changes everything on the
checklist server, and it needs a connection to do so. The user logs in on Authelia's own page inside the app, and the
app sends the session cookie from that web view with its calls.

**Why.** Both are the simplest way to one shared set of lists. The app reuses the web app's client
(`RemoteChecklistStore`), and neither the server's login check nor the gateway's configuration changes.

**Rejected for now.**

- **Full offline use.** Two devices would create rows with the same auto-incremented ids, and nothing records when a
  row changed or that one was deleted, so there is nothing to merge from.
- **Keeping a copy to read and tick offline.** Less work, but most of it would be thrown away by full offline use.
- **A stored password sent with every call.** Keeps the password on the phone and needs a change to the gateway.
- **OAuth tokens.** The most setup, in the gateway and in the app.

**Consequences.** Without a connection the app shows an error instead of the lists. The login lasts as long as
Authelia's session: 3 months with **Remember me**, much less without. The server address is typed into the app, since
the repository and its APKs are public.

**Planned next.**

1. **Full offline use.** Needs ids that devices can create independently, change times and records of deletions, and
   rules for conflicting edits.
2. **OAuth login.** Authelia as the provider, with revocable tokens in the phone's secure storage, in place of the
   session cookie.
