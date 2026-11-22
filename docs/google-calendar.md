# Google Calendar setup

One Google Cloud project and **one OAuth client** serve every platform (iOS,
Android, macOS, Windows, Linux). Sign-in is the loopback flow with PKCE: the app
listens on 127.0.0.1, the browser shows Google's consent page and redirects back.

## 1. Google Cloud project
1. https://console.cloud.google.com → project picker → **New project**.
2. **APIs & Services → Library** → **Google Calendar API** → **Enable**.

## 2. Consent screen (this is the "unverified app")
1. **APIs & Services → OAuth consent screen** (or *Google Auth Platform → Branding*).
2. User type **External**. App name, your email as support + developer contact.
3. **Data access / Scopes** → add `.../auth/calendar`
   (`openid` and `email` are added automatically).
4. **Audience → Publishing status → Publish app** ("In production").
   Do NOT leave it on *Testing*: refresh tokens then expire after 7 days.
   No verification needed. Users see "Google hasn't verified this app" once:
   **Advanced → Go to … (unsafe)**. Cap: 100 users.

## 3. The OAuth client
**Credentials → Create credentials → OAuth client ID → Application type: Desktop app.**
Copy the client ID and the client secret. (Google doesn't treat a desktop
client's secret as confidential; it ships inside the app.)

## 4. Put them into the app
Either edit `GoogleOAuthConfig` in `lib/calendar/google_calendar_provider.dart`, or build with

    flutter run --dart-define=GOOGLE_CLIENT_ID=… --dart-define=GOOGLE_CLIENT_SECRET=…

That's all: no bundle ids, SHA-1s, URL schemes or per-platform files.

## 5. Test
Settings → **Add Google Calendar** → sign in in the browser → calendars appear;
create, edit and delete an event and check it in calendar.google.com. Sign out
and in with a second account.

## Web build
A browser has no loopback server, so the web build signs in with a popup
(Google's implicit flow, no secret) and needs its own client:

1. **Credentials → Create credentials → OAuth client ID → Web application.**
2. **Authorized JavaScript origins:** the site's origin, e.g. `https://nfa04.github.io`
   (and `http://localhost:PORT` to test).
3. **Authorized redirect URIs:** the app's address plus `oauth.html`, e.g.
   `https://nfa04.github.io/calendar/live/oauth.html`.
4. Build with `--dart-define=GOOGLE_WEB_CLIENT_ID=…`. In CI set it as a repository
   *variable* named `GOOGLE_WEB_CLIENT_ID` (a client id is public).

Limit: the token lasts an hour and the browser can't renew it silently, so
Settings asks you to sign in again after that.
