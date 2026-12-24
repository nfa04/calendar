# Masha's Calendar

A paper-style planner and notebook built with Flutter. Weeks and months are
pages you turn, and you can write on them by hand, add photos, and see your
calendar events next to your notes.

Runs on Android, iOS, Linux, macOS, Windows and the web.

## Features

- **Week and year spreads** with page-turn animation and paper sounds
  (two-page layout on tablets).
- **Handwriting layer** with several pen types, lasso select and move, and a
  colour wheel. Pen input comes from the local package
  [packages/pen_ink](packages/pen_ink).
- **Notes, photos and page themes** per week or month.
- **Calendars**: the device calendar, Google Calendar, CalDAV, and an offline
  calendar kept inside the app. You can create, edit and delete events.
- **Notebook sync** between devices through Google or CalDAV
  ([lib/sync](lib/sync)). The newer edit wins.
- **Reminders** on every platform, including Linux (systemd). Tapping one
  opens the week ([lib/reminders](lib/reminders)).
- **PDF export** with embedded Unicode fonts ([lib/export](lib/export)).
- English and German.

## Getting started

Flutter 3.47.7 (Dart ^3.13) is what CI uses.

```sh
flutter pub get
flutter run -d linux        # or android, ios, macos, windows, chrome
flutter test
```

On Linux, building needs the libsecret headers (`libsecret-1-dev`) and running
needs the library (`libsecret-1-0`).

### Where passwords are kept

The CalDAV password and the Google token are kept in the Android Keystore, the
iOS keychain, Windows' credential storage or the Linux keyring. Without a
working keyring, on macOS (the app isn't signed) and in the browser they stay
in the app's own settings, unencrypted.

### Google sign-in

Google Calendar and the people picker need OAuth client ids, which are passed
at build time with `--dart-define`:

| Platform | Defines |
|---|---|
| Linux, macOS, Windows | `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` |
| Android | `GOOGLE_ANDROID_CLIENT_ID` |
| iOS | `GOOGLE_IOS_CLIENT_ID` (plus `ios/Flutter/Google.xcconfig`) |
| Web | `GOOGLE_WEB_CLIENT_ID` |

Without them the app works, but Google sign-in doesn't. The full Google Cloud
setup is in [docs/google-calendar.md](docs/google-calendar.md). Local
credentials live in `google.env` and `google_oauth.json`, which are
git-ignored.

## Project layout

| Path | Contents |
|---|---|
| [lib/calendar](lib/calendar) | Calendar providers (device, Google, CalDAV, offline), iCal, accounts |
| [lib/sync](lib/sync) | Notebook sync engine and backends |
| [lib/reminders](lib/reminders) | Reminder planning and delivery |
| [lib/storage](lib/storage) | SQLite store (sqflite, FFI on desktop, wasm on web) |
| [lib/export](lib/export) | PDF export |
| [packages/pen_ink](packages/pen_ink) | Pen and ink rendering package |
| [site](site) | Static birthday/install site, see [docs/website-plan.md](docs/website-plan.md) |
| [tool](tool) | `make_sounds.py` generates the sounds in `assets/sounds` |

## Builds and releases

GitHub Actions in [.github/workflows](.github/workflows):

- `ci.yml`: analysis and tests.
- `builds.yml`: release builds for every platform (Android APKs, unsigned iOS
  `.ipa`, macOS, Windows, Linux Flatpak, web), uploaded as run artifacts.
  Android is signed with the release key.
- `release.yml`: push a tag such as `v1.0.0` (it must match `version:` in
  [pubspec.yaml](pubspec.yaml)) to build everything and publish a GitHub
  release.

The unsigned `.ipa` has to be re-signed (AltStore, Sideloadly, Xcode) before it
runs on a device. The web build can be added to an iPad's home screen instead.

## Licences

Dependencies and bundled assets must be open source. The PDF fonts are DejaVu
(see `assets/fonts/LICENSE`). There is no `LICENSE` file for the app itself yet.
