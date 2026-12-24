# Bug list: calendar, sync and display (after the 1.0.4 bug hunt)

Compiled 2 December 2026. Base: main at 1.0.4 (`da635c1`), plus the uncommitted sign-out work.

**Test status:** the full suite passes (359 passed, 27 skipped). Each skipped test is a recorded bug from this list.
- Run a single bug test with `--run-skipped`.
- The randomised test runs with `~/flutter/bin/flutter test test/calendar_fuzz_test.dart`.
  - `FUZZ_SEEDS=2000` runs more seeds.
  - `FUZZ_SEED=n` replays one seed.
  - `FUZZ_KNOWN=1` lets the known bugs fire.

**Severity:**
- **S1** loses or duplicates her events, or hides them.
- **S2** shows something wrong or hides a problem.
- **S3** minor.

**Confidence:**
- **Confirmed** means a test shows it.
- **Code** means the code path is unambiguous, but there's no test yet.
- **Possible** means it needs unusual timing.

Line numbers are approximate; files changed during the hunt.

## Status after the fix round (2–3 December 2026, uncommitted)
Everything below is **fixed and guarded by tests**, except where noted.

**Verified:**
- Full suite: 531 passed, 0 failed. The same result under TZ=Europe/Zurich, America/Los_Angeles, Pacific/Auckland and UTC.
- `calendar_fuzz_test` with 2,000 seeds and no known-bug exclusions.
- `sync_fuzz_test` with 1,000 seeds; seed 378 found a clock-tie bug in notes sync, now fixed and kept as a test.
- `flutter analyze lib` is clean.
- `upgrade_from_1_0_3_test`: real 1.0.3 data opened by the new version. Everything is kept, waiting changes are sent once, she stays signed in, and there are no false conflict copies.

**Partly fixed or left open:**
- **B2:** time zones defined only inside the file (VTIMEZONE) and unusual Windows zone names still read as local time. Named zones work.
- **B4:** a redirect to another host is followed without the password. If iCloud really redirects across hosts, sign-in fails with a plain error, but no data is lost.
- **D2:** after any failed read, no reminders are cancelled. That's coarser than per-day. A signed-out account's saved copy can still cancel reminders.
- **G3:** "+n" is now 44 pt wide but still one line tall.
- **H1:** Google notes sync doesn't check versions on write. A small race is caught by the merge on the next pull.
- **Sending a change found missing on the next read:** a just-sent change that the next read doesn't contain is checked by id (A1–A3). If the server's copy differs in title or time, for example because Google normalised it, the overlay is dropped early. The next read shows the server copy, so it flickers at worst.
- **I1, I5:** console checks for Noel (OAuth publishing status, consent wording).
- **I4:** done on Android, iOS, Windows and Linux ([lib/storage/secrets.dart](../lib/storage/secrets.dart)); on macOS sign-in data is not yet moved to the Keychain. That needs macOS Keychain entitlements and code signing, and if they're wrong she'd be signed out on every start. Do it with a real Mac to test.

---

## A. Events she makes vanish, come back or appear twice
Most of these are in [lib/calendar/offline_calendar.dart](../lib/calendar/offline_calendar.dart). It lays "sent but not read back yet" changes (`_sentSinceRead`) and the waiting queue over Google's answer and the saved copy. **A1–A5 share one design flaw, so fix them together** (see A-fix).

### A1. A new event vanishes if Google's next read is a little behind (S1, Confirmed)
- **She sees:** she adds an event and it disappears. A moved event jumps back; a deleted one returns. It comes right at the next read.
- **Cause:** `read()` drops a sent change once any later read *covered its week and calendar* (`_answeredBy`, offline_calendar.dart ~217-237). It never checks whether Google's answer actually contains the change. Google doesn't promise that a new event appears in an immediate list.
- **Trigger:** read straight after create, move or delete, with Google answering from before the change. The same applies to iCloud.
- **Tests:** new_event_reads_test `11`, `11b`, `11c`, `12`, `14b`.

### A2. After a restart, what she just did vanishes if Google can't be read right then (S1, Confirmed)
- **She sees:** she adds an event, the Mac restarts or the app is quit, and Google fails on the first read. The event is gone and a deleted event is back. This fits her "fresh start" case.
- **Cause:** `_sentSinceRead` lives only in memory. Sent changes are never written to the saved copy (`replaceCachedEvents` is only called from reads).
- **Tests:** `16`, `16b`, `16c`. A waiting (queued) change does survive a restart (`16d` passes).

### A3. An event moved to another week shows twice, or comes back after the phone deletes it (S1, Confirmed)
- **She sees:** a ghost copy at the old place until the app restarts.
- **Cause:** a sent move is only dropped when one read covers *both* its old and new position, so a move across weeks stays laid over for ever.
- **Tests:** `28d`, `28e`.

### A4. Overlapping reads: the older answer wins (S1, Confirmed)
- **She sees:** a new event, or one added on the phone, vanishes when a second read is on its way: the 5-minute refresh, the reminders, or a read that timed out but still finished.
- **Cause:**
  - `_sentSinceRead` is shared between reads.
  - `replaceCachedEvents` stores whichever read *finishes* last, not the newest. The `_loadId` check in week_spread protects only the page.
  - `.timeout(accountTimeout)` in composite doesn't cancel the inner read, so a late read still writes.
- **Tests:** `13`, `13b`; two_days_later_test "BUG: an older read answered last does not overwrite the saved copy".

### A5. A new repeating event vanishes if the next read fails or lags (S1, Confirmed)
- **Cause:** only single events are laid over: `createEvent` does `if (extras.repeat == null) _sent(...)`, and `updateEvent` does the same.
- **Tests:** `15`, `15b`.

**A-fix (one change for A1–A5):**
- Write each sent change to the database (a "sent" table next to the outbox) and apply it to the saved copy at once.
- Keep it laid over until a read *that started after it* actually contains it (create/move), or lacks it (delete). Or drop it after a time limit (e.g. 2 minutes), and only once at least one read has succeeded.
- Repeating events get the same treatment: match by series id and treat the series as confirmed once any occurrence comes back.
- Give each read a sequence number, and refuse to write the saved copy from a read older than the last one written.

### A6. An event can be sent to Google twice (S1, Confirmed)
- **She sees:** a new event appears twice, typically right after the Mac wakes.
- **Cause:**
  - A create whose answer is lost (timeout or reset after Google stored it) becomes `offline` in `api()` (google_calendar_provider.dart ~960). `OfflineCalendar.createEvent` (~355) then queues it, and `flush` sends it again with no id.
  - CalDAV makes a new UID each time (caldav_provider.dart ~222).
- **Related:** a delete whose answer is lost is sent again, Google answers 410, and she gets a false "Could not send" message.
- **Tests:** `2`, `2c`.
- **Fix:**
  - Choose the event id on the device and send it. Google's `events.insert` accepts a client `id`, and 409 means it was already created.
  - Reuse the CalDAV UID with `If-None-Match: *`, where 412 means done.
  - Treat a 404/410 on a re-sent delete as done.

### A7. Waiting changes are thrown away on a refusal (S1, Confirmed)
- **She sees:** an event made offline shows, then disappears when it is finally sent, with only a 4-second message. She has to type it again.
- **Cause:** `flush` (offline_calendar.dart ~538-545) removes the change from the outbox after any error that isn't `offline`, such as a read-only or deleted calendar, or a 400.
- **Partly fixed already:** the sign-out work now treats Google's rate-limit 403s and sign-in refusals as temporary, so those keep the queue. Permanent refusals still drop it.
- **Tests:** new_event_saving_test "BUG: made offline, refused when sent later…"; new_event_reads_test `2e`.
- **Fix:**
  - Never delete a refused change silently: move it to a "could not be saved" list.
  - Show a lasting entry (see C) offering "Save to another calendar", "Try again" or "Discard".
  - Keep the event visible, marked as not saved.

### A8. Switching Google account deletes events still waiting to be sent (S1, Code)
- **She sees:** if she signs in again with a *different* account, events made while signed out are deleted without a word.
- **Cause:** `OfflineCalendar._checkAccount` (~501-517) calls `clearCalendarCache`, and `PlannerStore.clearCalendarCache` (planner_store.dart ~143) also deletes the outbox.
- **Partly fixed already:** a refused sign-in now keeps the email, so a plain refusal no longer wipes anything.
- **Fix:**
  - Never delete outbox rows on an account change.
  - Ask her where the waiting events should go (the new account, or discard), and say how many there are.

### A9. After waking, the week can stay empty for up to about 2 minutes (S2, Code)
- **Cause:**
  - `_locked` is held by `createEvent` or `flush` for a whole request (calendar list 45 s plus request 45 s, or token 45 s plus request 45 s).
  - `read`, `savedEvents` and the first quick load all wait for that lock.
  - The composite fallback `savedEvents` has no timeout of its own.
- **Also:** with no network, the token request is retried 5 times, so the fallback to saved events takes about 10 s.
- **Fix:** read the saved copy and the queue without waiting for a running send (a snapshot of the queue), and give the fallback its own short timeout. With no connection at all, stop retrying the token at once.
- **Test to add:** hang a create, then `readEvents` must answer from the saved events within `accountTimeout` plus a little.

### A10. Minor overlay cases (S3, Confirmed)
- An event made offline before any calendar list was saved is filed under calendar `google:`. Editing that copy after it was sent gives a 404. Test `19c`.
- Deleting an out-of-date copy (the phone moved the event meanwhile) leaves it showing while reads fail. Test `28f`.
- If the local database fails, a read throws instead of showing what Google sent. Tests `3b` and the following one.

---

## B. iCloud / CalDAV

### B1. iCloud events vanish on an unexpected server answer (S1, Code)
- **She sees:** iCloud events disappear with no message, and the saved copy is wiped. 1.0.4 fixed this for Google only.
- **Cause:** caldav_provider.dart `_eventsIn` returns an empty list when:
  - the status isn't 207 (~183): a 200 Wi-Fi login page, 404, 400, or a redirect with no target
  - the catch at ~196 fires
  - `_responses()` can't parse the body (~619-625)
  `OfflineCalendar.read` takes that as "no events" and replaces the saved copy.
- **Fix:**
  - Throw a `CalendarException` (offline where it may pass).
  - Use `PartialReadException` per calendar, like Google.
  - Mark discovery failures (~493) offline too, so creates queue.
- **Test to add:** the fake CalDAV answers REPORT with 200 HTML or 404, and the saved events must stay with a problem shown. `test/support/fake_caldav.dart` still has to be written.

### B2. iCloud events from another time zone show at the wrong hour (S2, Code)
- **She sees:** invitations from abroad, or her own events while travelling, appear hours off.
- **Cause:** ical.dart `parseTime` (~100-115) reads `TZID=…` times as local time, which the header comment admits.
- **Fix:** resolve TZIDs with the `VTIMEZONE` in the file, or a time-zone database. The `timezone` package is BSD-licensed.
- **Test:** `DTSTART;TZID=America/New_York:20261202T090000` under `TZ=Europe/Zurich` must give 15:00.

### B3. An all-day iCloud event with `DURATION:P1D` on the spring clock-change day spills into the next day (S3, Code)
- **Cause:** ical.dart ~212, `start.add(duration)`.
- **Fix:** add days by calendar date for all-day events.

### B4. The CalDAV password is sent along when the server redirects to another site (S2, security, Code)
- **Cause:** caldav_provider.dart ~597 forwards Basic auth on any redirect.
- **Fix:** only follow with the password to the same host over https.

### B5. One failing iCloud calendar fails the whole account (S3, Code)
- **Fix:** a partial read, as in B1.

---

## C. Errors she never sees (the user's requirement: show every error)
Today errors are mostly `debugPrint` only, or a 4-second snackbar shown once per distinct problem. The sign-out notice is the only lasting one. The full inventory of 29 places is in the review report; the important ones are below.

### C1. A failed start gives a blank window (S1, Code)
- **Cause:** main.dart ~29-50 has no try/catch around `PlannerStore.open`, `CalendarAccounts.load`, the book `attach` calls, `setUpSync` and so on.
- **Fix:** catch the failure and show an error screen with a plain message and a "copy details" button. Never touch the database from that screen.

### C2. No uncaught error is ever shown (S2, Code)
- **Fix:** add `FlutterError.onError`, `PlatformDispatcher.instance.onError` and a zone, all reporting to the problem centre (C-design).

### C3. Notes and handwriting that fail to save are lost silently (S1, Code)
- **Cause:** `Notes` timer (planner_store.dart ~350), ink_book.dart `_save` (~268-275) and `saveSyncMeta` run in un-awaited timers with no error path.
- **Fix:** on failure, show a lasting "Your notes could not be saved" with Retry, and keep the text in memory.

### C4. Calendar problems vanish after 4 seconds and aren't repeated (S2, Code)
- **Cause:** week_spread.dart ~461-468, a default `SnackBar`. `_lastReported` suppresses the same problem until a read succeeds.
- **Fix:** see C-design.

### C5. Other silent failures (S2, Code)
- **Saved-copy write fails:** offline_calendar.dart ~211.
- **An unreadable waiting change** is skipped and its row stays for ever: offline_calendar.dart ~711, `_Op.fromJson`.
- **Any failure while loading the week** leaves the page looking empty: week_spread.dart ~477, `catch`, `debugPrint` only.
- **The saved copy can't be read:** composite ~160, ~196.
- **One Google event the app can't read** is skipped silently: google_calendar_provider.dart ~644. It should say "1 event could not be shown".
- **Event details can't be loaded:** calendar_service.dart ~355. The editor then shows "no repeat" or no reminders, which is wrong.
- **Notes sync errors** only appear as a tooltip on hover, which an iPad doesn't have. A tap just syncs again: sync_engine.dart ~221, 252, 295.
- **The PDF is exported without events** when calendars can't be read: export_flow.dart ~158.
- **Settings drops the reason** in "Could not load calendars.": settings_page.dart ~65.
- **A corrupt photo, page or theme row** just disappears: photos.dart ~82, notes_book.dart ~47, page_themes.dart ~85.
- **A picture that fails to load** never shows and is never retried: photos.dart ~153.
- **The calendar picker failing** silently falls back to the default calendar: event_composer.dart ~135.
- **Saving from the details sheet fails:** only the title is kept, and the description, location, guests and repeat are lost (event_composer.dart ~253-258).
- **"You're offline"** is shown even when the cause was a refused sign-in or a server error.
- **No connection** ("Failed host lookup") is always quiet. That's right if she is really offline, but a firewall, VPN or DNS blocking only Google stays quiet for ever, with no sign of how old the events are.

### C-design (proposed fix for all of C)
1. **One `ProblemCenter`** (like `CalendarOutbox.takeFailures`). Every catch reports to it with a source, a plain message and an id. A problem clears only when its cause clears or she dismisses it.
2. **A lasting status line** on the book, in the same place as the sign-out banner, with three states:
   - Fine: nothing shown.
   - Offline: "Offline · events from <time>", plus "N changes waiting".
   - Problem: red, with the plain reason and a Retry button.
   After 10 minutes "offline" while other sites are reachable, offline becomes a problem.
3. **A "Problems" list in Settings**, reading the same centre.
4. **Retry** after a failed read with a short back-off, not only the 5-minute timer.

---

## D. Reminders

### D1. A reminder that failed to appear counts as delivered, and failures are silent (S1, Code)
- **Cause:**
  - delivery.dart ~283 swallows a failed `show`, but reminders.dart ~240 and ~279 still mark it shown.
  - Planning errors (`_reschedule` ~247) are `debugPrint` only.
  - A corrupt `reminder_ledger` stops planning for good.
  - The permission result in `_askOnce` (~218) is ignored, so "Don't Allow" leaves reminders silently off.
- **Fix:**
  - Mark a reminder shown only after it really was.
  - Reset a corrupt ledger.
  - Report to the ProblemCenter, and show "Reminders are off: notifications are not allowed" with a link to system settings.

### D2. Reminders can be cancelled for days the saved copy doesn't cover (S2, Possible)
- **Cause:** when a read fails and only the saved copy answers, `replaceAll(coming)` cancels reminders for any days the copy doesn't cover.
- **Fix:** don't cancel reminders for ranges whose read failed.

---

## E. Dates and the clock

### E1. The PDF export loses Sunday's events in the week clocks change in spring (S2, Confirmed by script)
- **Cause:** export_flow.dart:155, `to.difference(from).inDays` gives 6.
- **Fix:** count days by calendar date.
- **Test:** under `TZ=Europe/Zurich`, export the week of 23 March 2026 with an event on Sunday the 29th.

### E2. "Today" doesn't move forward while the app stays open (S2, Code)
- **She sees:** the today marker stays on yesterday. A Mac left open over a weekend keeps showing last week.
- **Cause:** `_monday` is set once (week_spread.dart:193). A refresh with the same events returns before `setState` (~472).
- **Fix:**
  - Rebuild when the date changes, with a timer to midnight and a check on resume.
  - If she was on "this week", move to the new this week.
  - Make the clock replaceable (the `clock` package, BSD), so tests can move "today". The tests can't cover this today.

### E3. The month and year slides preload one day too few across a spring clock change (S3, Code)
- **Cause:** week_spread.dart ~383-403, same as E1.

### E4. A failed read on waking isn't retried soon (S2, Code)
- **She sees:** stale events for up to 5 minutes, and the same problem isn't shown again.
- **Fix:** see C-design point 4.

### E5. Events waiting to be sent move if she changes time zone before they are sent (S3, Code)
- **Cause:** `_eventToJson` stores local wall time with no offset.
- **Fix:** store UTC instants for timed events.

---

## F. Which calendar a new event goes to

### F1. With no default calendar set, a new event can land in someone else's shared calendar (S2, Confirmed)
- **Cause:** google_calendar_provider.dart `_defaultCalendar` (~928-938) matches her email exactly against calendar ids, otherwise it takes the first writable calendar. Google's `primary: true` flag is never used.
- **Test:** new_event_saving_test "BUG: her email differs in case from the calendar id…".
- **Fix:** use `primary: true` from the calendarList.

### F2. A default calendar that became read-only or was deleted blocks every new event (S3, Confirmed, she is told)
- **Fix:** on 403 or 404, fall back to the primary calendar and tell her the default was reset.

---

## G. Display

### G1. A title of only spaces shows as a blank line (S3, Confirmed)
- **Cause:** week_spread.dart ~3213 tests `title.isEmpty`.
- **Fix:** `title.trim().isEmpty`.
- **Test:** new_event_display_test "BUG: an event with a title of only spaces…".

### G2. A month-grid day with more than 6 events gives no "+n" (S3, Code)
- **Cause:** month_grid.dart ~117-126, `take(6)`.

### G3. "+1" on a full day is a small grey 12 pt target in small windows (S3)

---

## H. Notes sync

### H1. Two devices editing the same day: one side is lost, with no conflict copy (S2, Possible)
- **Cause:** sync_engine.dart compares each device's own clock (`touch` ~87, `_pull` ~226).
- **Fix:** use a server version (etag or revision) and keep a conflict copy.
- **Test to add:** step 3 of the plan, a randomised two-device notes sync test. It hasn't been done yet.

### H2. A remote update arriving within 0.5 s of typing drops her last keystrokes (S3, Possible)
- **Cause:** `Notes.applyRemote` (planner_store.dart ~361) cancels the local save timer. The same applies to ink.

---

## I. Sign-in (left over after the sign-out work)

- **I1. Check whether the Google Cloud OAuth app is still in "Testing"** (Noel, in the console). If it is, she is signed out every 7 days.
- **I2. A 401 that persists after a fresh token isn't treated as signed out** (S3). This was left out on purpose, because it could drop a valid sign-in.
- **I3. The notes sync can move to the other account while Google is signed out** (S3). `CalendarAccounts.notebook` picks the first account that's ready.
- **I4. Sign-in data is stored in SharedPreferences, not the Keychain** (S3, security). This covers the Google refresh token and the CalDAV password.
- **I5. The consent-screen wording "See and edit your calendars" hasn't been checked** against Google's real text.
- **I6. When two accounts fail, only the last problem is reported** (`_gather` in composite).

---

## Already fixed in this round (uncommitted)
- **Signed out of Google or iCloud:** a lasting banner on every view and in Settings, naming the account and the reason, with no close button. It covers any refusal on renewal, missing calendar permission, and an iCloud password refusal. Saved events are kept, new events wait, and they are sent after signing in again. The phone sign-in flow is tested too. (test/signed_out_test.dart, 37 tests)
- **Google rate-limit 403s** are now temporary, so the waiting changes are kept (part of A7).
- **A signed-out account** no longer shows "no calendar connected", and new events no longer go to another account.

## Not checked
- Real Google and real iCloud behaviour: the fakes follow the documentation.
- Creating events in month view.
- `fake_caldav.dart` and a randomised iCloud test.
- Notes sync randomised test (plan step 3).

## Suggested fix order
1. **A-fix (A1–A5)**, then A6, A7, A8. These are where her events are lost or duplicated.
2. **B1** (iCloud wiping its saved copy) and **C1, C3** (blank start, lost notes).
3. **C-design** (ProblemCenter and status line), absorbing C2, C4, C5, A9's message and D1.
4. **E2 with an injectable clock**, then E1, E3, F1, F2, B2.
5. The rest: S3 items, H1 with its test, and I.
