# Birthday site: stack and plan

## Stack

| Piece | Choice | Why |
|---|---|---|
| Site | Plain HTML, CSS and ~150 lines of JS in `site/` | One countdown and two pages. No build step, no npm, no framework, nothing to go stale or carry a licence. |
| Style | Palette copied from `lib/theme_settings.dart` and `lib/week_spread.dart` | Looks like the app: paper on a desk, hairline rules, pastel day colours, light and dark. System fonts only (no web-font requests). |
| Config | `site/config.js` | Birthday, name and message in one file. |
| App | Existing Flutter web build, `--base-href /live/` | Served from `/live/` next to the site. |
| Hosting | GitHub Pages via `.github/workflows/site.yml` | Free, already on GitHub, same repo as the app, no server. |
| Downloads | GitHub Releases (`releases/latest/download/<file>`) | `release.yml` already publishes every platform there. |

## Behaviour

- **Before the birthday** (local midnight of whoever opens the page): live countdown, a quip that changes as the day gets closer, and a "peek" button that always says no. `install.html` bounces back here.
- **From the birthday on**: confetti, the message, a link to `/live/`, and a link to `install.html`.
- **Install page**: tabs per platform, the one for the visitor's device is open first. iPad and iPhone get "Add to Home Screen" from the web build (an unsigned `.ipa` can't be installed without a computer).

## Setting the date

Edit `birthday` in `site/config.js` and push. To preview any state before then, open `index.html?now=2027-03-13T23:59:50` (or `?now=<birthday>`).

## Honest limitations

- The message is in the page's source. Anyone who opens "view source" can read it early. Fine for a friend, not for a secret.
- Her device clock decides when it unlocks.
- The app itself isn't gated: `/live/` works if she types the address early.

## Open items

1. **Pages URL**: on a project site the address is `https://nfa04.github.io/calendar/`, so set `LIVE_BASE_HREF` in `site.yml` to `/calendar/live/`. A custom domain keeps `/live/`.
2. **App name and icon**: `web/manifest.json` and `web/index.html` still say `calendar_masha` and use the default Flutter icon. That is the name and icon she gets on her home screen.
3. **Test on an iPad**: the web build (sqflite wasm, pen input, page turn) hasn't been tried in iPad Safari yet.
4. Fill in name, date and message in `site/config.js`.
