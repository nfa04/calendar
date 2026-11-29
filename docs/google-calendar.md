# Google Calendar setup

One Google Cloud project, one OAuth client per platform family: **Desktop app**
(macOS, Windows, Linux; loopback flow with PKCE), **Android**, **iOS** (see
"Phones") and **Web application** (see "Web build").

## 1. Google Cloud project
1. https://console.cloud.google.com → project picker → **New project**.
2. **APIs & Services → Library** → **Google Calendar API** → **Enable**.
   Also enable the **Google People API** (for the contacts in the people picker).

## 2. Consent screen (this is the "unverified app")
1. **APIs & Services → OAuth consent screen** (or *Google Auth Platform → Branding*).
2. User type **External**. App name, your email as support + developer contact.
3. **Data access / Scopes** → add `.../auth/calendar` and `.../auth/contacts.readonly`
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

## Phones (Android and iOS)
Phones use their own client types: no secret, and Google redirects back to the
app through a URL scheme (Android: the package name; iOS: the reversed client id) (AppAuth, `flutter_appauth`).
No Google Play Services needed, so it works on GrapheneOS.

1. **Android client:** package `org.nfa04.calendar` and the SHA-1 of the signing
   key (`keytool -list -v -keystore ~/.android/debug.keystore -storepass android`).
   Under *Advanced settings* enable **Custom URI scheme**.
2. **iOS client:** bundle id `org.nfa04.calendar`.
3. Build with `--dart-define=GOOGLE_ANDROID_CLIENT_ID=…` (Android) or
   `--dart-define=GOOGLE_IOS_CLIENT_ID=…` (iOS). For iOS also create the git-ignored
   `ios/Flutter/Google.xcconfig` containing
   `GOOGLE_IOS_URL_SCHEME=com.googleusercontent.apps.<id without .apps.googleusercontent.com>`.
   In CI the ids are repository *variables* `GOOGLE_ANDROID_CLIENT_ID` and
   `GOOGLE_IOS_CLIENT_ID`; the desktop builds use the variable `GOOGLE_CLIENT_ID` and
   the secret `GOOGLE_CLIENT_SECRET`.

## Web build
A browser has no loopback server, so the web build signs in by going to
Google's page in the same tab (Google's implicit flow, no secret). Google sends
the browser back to `oauth.html`, which hands the answer to the app and returns
to it. The web build needs its own client:

1. **Credentials → Create credentials → OAuth client ID → Web application.**
2. **Authorized JavaScript origins:** the site's origin, e.g. `https://nfa04.github.io`
   (and `http://localhost:PORT` to test).
3. **Authorized redirect URIs:** the app's address plus `oauth.html`, e.g.
   `https://nfa04.github.io/calendar/live/oauth.html`.
4. Build with `--dart-define=GOOGLE_WEB_CLIENT_ID=…`. In CI set it as a repository
   *variable* named `GOOGLE_WEB_CLIENT_ID` (a client id is public).

Limit: the token lasts an hour and the browser can't renew it silently, so
Settings asks you to sign in again after that.
