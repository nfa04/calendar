// German translations, keyed by the English source text (see l10n.dart).
// Informal "du" throughout.

const deMonths = [
  'Januar',
  'Februar',
  'März',
  'April',
  'Mai',
  'Juni',
  'Juli',
  'August',
  'September',
  'Oktober',
  'November',
  'Dezember',
];
const deDays = [
  'Montag',
  'Dienstag',
  'Mittwoch',
  'Donnerstag',
  'Freitag',
  'Samstag',
  'Sonntag',
];
const deShortMonths = [
  'Jan.',
  'Feb.',
  'März',
  'Apr.',
  'Mai',
  'Juni',
  'Juli',
  'Aug.',
  'Sep.',
  'Okt.',
  'Nov.',
  'Dez.',
];
const deShortDays = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];

const deStrings = <String, String>{
  // Calendar and event editing
  'Calendar': 'Kalender',
  'Open': 'Öffnen',
  'START TIME': 'BEGINN',
  'END TIME': 'ENDE',
  'Could not add event: {error}':
      'Termin konnte nicht hinzugefügt werden: {error}',
  'All day': 'Ganztägig',
  '+ time': '+ Zeit',
  'New event…': 'Neuer Termin…',
  'Calendar: {name}': 'Kalender: {name}',
  'read-only': 'schreibgeschützt',
  'No contact found for {name}': 'Kein Kontakt für {name} gefunden',
  'Send invites': 'Einladungen senden',
  'Off: people you add are only noted in the event, nobody is emailed.': 'Aus: Hinzugefügte Personen werden nur im Termin vermerkt, niemand erhält eine E-Mail.',
  'No email address': 'Keine E-Mail-Adresse',
  'No contact found': 'Kein Kontakt gefunden',
  'default': 'Standard',
  'People': 'Personen',
  'Add event': 'Termin hinzufügen',
  'Enter an email address': 'Gib eine E-Mail-Adresse ein',
  'Search contacts, or enter a name or email':
      'Kontakte suchen oder Name / E-Mail eingeben',
  'CONTACTS': 'KONTAKTE',
  'CONTACT ACCOUNTS': 'KONTAKTKONTEN',
  'On this device': 'Auf diesem Gerät',
  'RECENT': 'ZULETZT',
  'Allow contacts access in system settings to search your contacts.': 'Erlaube den Zugriff auf Kontakte in den Systemeinstellungen, um deine Kontakte zu durchsuchen.',
  'Done': 'Fertig',
  'Edit event': 'Termin bearbeiten',
  'Title': 'Titel',
  'Starts': 'Beginn',
  'Ends': 'Ende',
  'Location': 'Ort',
  'Notes': 'Notizen',
  'No guests': 'Keine Gäste',
  'No people': 'Keine Personen',
  'Guests': 'Gäste',
  'Really delete': 'Wirklich löschen',
  'Keep': 'Behalten',
  'Delete': 'Löschen',
  'Cancel': 'Abbrechen',
  'Save': 'Speichern',
  '(No title)': '(Kein Titel)',
  'Open week': 'Woche öffnen',
  'Calendar problem: {error}': 'Kalenderproblem: {error}',
  'Could not change event: {error}':
      'Termin konnte nicht geändert werden: {error}',
  'With: {names}': 'Mit: {names}',

  // Colour and notes pages
  'Pick a colour': 'Farbe wählen',
  'Use': 'Übernehmen',
  'Delete this page?': 'Diese Seite löschen?',
  'Its writing, text and photos go with it, on every synced device.': 'Handschrift, Text und Fotos werden mitgelöscht, auf allen synchronisierten Geräten.',
  'Add a page': 'Seite hinzufügen',
  'Page options': 'Seitenoptionen',
  'Add a photo': 'Foto hinzufügen',
  'Delete page': 'Seite löschen',
  'Blank': 'Blanko',
  'Lined': 'Liniert',
  'Dotted': 'Gepunktet',
  'Grid': 'Kariert',

  // Settings
  'Settings': 'Einstellungen',
  'Could not load calendars.': 'Kalender konnten nicht geladen werden.',
  'Device calendars are only available on Android and iOS.':
      'Gerätekalender gibt es nur auf Android und iOS.',
  'Retry': 'Erneut versuchen',
  'Allow calendar access to choose which calendars to show.': 'Erlaube den Kalenderzugriff, um auszuwählen, welche Kalender angezeigt werden.',
  'Allow access': 'Zugriff erlauben',
  'No calendars found on this device.':
      'Auf diesem Gerät wurden keine Kalender gefunden.',
  'Other': 'Andere',
  'CALENDARS': 'KALENDER',
  'Could not load that font file.':
      'Diese Schriftdatei konnte nicht geladen werden.',
  'Remove font': 'Schrift entfernen',
  'FONT': 'SCHRIFT',
  'Import font file (.ttf, .otf)': 'Schriftdatei importieren (.ttf, .otf)',
  'Default': 'Standard',
  'Serif': 'Serif',
  'Monospace': 'Monospace',
  'APPEARANCE': 'DARSTELLUNG',
  'System': 'System',
  'Light': 'Hell',
  'Dark': 'Dunkel',
  'HANDWRITING': 'HANDSCHRIFT',
  'Draw with finger': 'Mit dem Finger zeichnen',
  'Off: only a pen draws, fingers scroll and type.':
      'Aus: Nur ein Stift zeichnet, Finger scrollen und tippen.',
  'New events go to': 'Neue Termine kommen in',
  'ACCOUNTS': 'KONTEN',
  'Add a calendar account': 'Kalenderkonto hinzufügen',
  'iCloud, Fastmail, Nextcloud and others':
      'iCloud, Fastmail, Nextcloud und andere',
  'Remove account': 'Konto entfernen',
  'Google account': 'Google-Konto',
  'Add Google Calendar': 'Google Kalender hinzufügen',
  'Sign in with your Google account': 'Mit deinem Google-Konto anmelden',
  'Sign out': 'Abmelden',
  'Please fill in every field.': 'Bitte fülle alle Felder aus.',
  'Provider': 'Anbieter',
  'App password': 'App-Passwort',
  'Connecting…': 'Verbinde…',
  'Connect': 'Verbinden',
  'Email address': 'E-Mail-Adresse',
  'Apple ID': 'Apple-ID',
  'User name': 'Benutzername',
  'Nextcloud address': 'Nextcloud-Adresse',
  'Server address': 'Serveradresse',
  'Other / self-hosted': 'Andere / selbst gehostet',
  'Use an app-specific password, not your Apple ID password: '
          'appleid.apple.com → Sign-In and Security → App-Specific Passwords.':
      'Verwende ein app-spezifisches Passwort, nicht dein Apple-ID-Passwort: '
      'appleid.apple.com → Anmeldung und Sicherheit → App-spezifische Passwörter.',
  "Create an app password for CalDAV in Fastmail's Privacy & Security settings.": 'Erstelle in den Fastmail-Einstellungen unter Datenschutz & Sicherheit ein App-Passwort für CalDAV.',
  'Create an app password under Settings → Security.':
      'Erstelle ein App-Passwort unter Einstellungen → Sicherheit.',
  'Create an app password in your Yahoo account security settings.': 'Erstelle in den Sicherheitseinstellungen deines Yahoo-Kontos ein App-Passwort.',
  'Radicale, Baikal, Synology, SOGo and other CalDAV servers.':
      'Radicale, Baikal, Synology, SOGo und andere CalDAV-Server.',
  'PAPER AND EFFECTS': 'PAPIER UND EFFEKTE',
  'Page-turn animation': 'Umblätter-Animation',
  'Curl the page when paging through weeks, months and years':
      'Die Seite beim Blättern durch Wochen, Monate und Jahre einrollen',
  'Slide pages instead': 'Seiten stattdessen schieben',
  'Pages follow a finger or the mouse sideways, as on a phone':
      'Die Seiten folgen wie beim Handy seitlich dem Finger oder der Maus',
  'Paper texture': 'Papierstruktur',
  'Outline around today': 'Rahmen um heute',
  'Frame the current day, besides the dot before its number': 'Den heutigen Tag zusätzlich zum Punkt vor der Zahl einrahmen',
  'Paper grain and a shadow in the binding':
      'Papiermaserung und ein Schatten in der Bindung',
  'Page edges': 'Seitenkanten',
  'Fade the title': 'Titel überblenden',
  'The week, month or year at the top fades into the next as the page turns or slides':
      'Woche, Monat oder Jahr oben blendet in die nächste über, während die Seite umgeblättert oder verschoben wird',
  'Stacked page edges at the sides and bottom, like a book':
      'Gestapelte Seitenkanten an den Seiten und unten, wie bei einem Buch',
  'Page-turn sound': 'Umblätter-Geräusch',
  'A paper rustle when a page turns': 'Ein Papierrascheln beim Umblättern',
  'Writing sound': 'Schreibgeräusch',
  'A pencil scratching as you write (experimental)':
      'Ein kratzender Bleistift beim Schreiben (experimentell)',
  'Vibration': 'Vibration',
  'A light tap when a page turns': 'Ein leichtes Tippen beim Umblättern',
  'Paper colour': 'Papierfarbe',
  'White': 'Weiss',
  'Cream': 'Creme',
  'Sand': 'Sand',
  'Header strip': 'Kopfstreifen',
  'Watermark': 'Wasserzeichen',
  'Used in light mode; dark mode keeps its dark paper.':
      'Gilt im hellen Modus; der dunkle Modus behält sein dunkles Papier.',
  'just now': 'gerade eben',
  '{n} min ago': 'vor {n} Min.',
  '{n} h ago': 'vor {n} Std.',
  '{n} d ago': 'vor {n} T.',
  'Syncing…': 'Synchronisiere…',
  'Not synced yet': 'Noch nicht synchronisiert',
  'Synced {when}': 'Synchronisiert {when}',
  'SYNC': 'SYNC',
  'Sync the notebook': 'Notizbuch synchronisieren',
  'Handwriting, notes, photos and extra pages are kept in a '
          'calendar called "Notebook data" on your account. '
          'Please leave that calendar alone.':
      'Handschrift, Notizen, Fotos und zusätzliche Seiten werden in einem '
      'Kalender namens «Notebook data» in deinem Konto gespeichert. '
      'Bitte lass diesen Kalender in Ruhe.',
  'Add a calendar account above first.':
      'Füge zuerst oben ein Kalenderkonto hinzu.',
  'Sync now': 'Jetzt synchronisieren',
  'Show less': 'Weniger anzeigen',
  'No account to sync with.': 'Kein Konto zum Synchronisieren.',

  // Export
  'Preparing the PDF…': 'PDF wird vorbereitet…',
  'Save PDF': 'PDF speichern',
  'Saved {name}': '{name} gespeichert',
  "Couldn't make the PDF: {error}": 'PDF konnte nicht erstellt werden: {error}',
  'Export as PDF': 'Als PDF exportieren',
  'More styles': 'Weitere Stile',
  'Other looks for the pages: paper, dotted rules, tape and more': 'Andere Optik für die Seiten: Papier, gepunktete Linien, Washi-Tape und mehr',
  'Style': 'Stil',
  'Classic': 'Klassisch',
  'Paper': 'Papier',
  'Minimal': 'Schlicht',
  'Pastel': 'Pastell',
  'Ink saver': 'Tintensparer',
  'Journal': 'Tagebuch',
  'Botanical': 'Botanisch',
  'Christmas': 'Weihnachten',
  'Editorial': 'Redaktionell',
  'This week': 'Diese Woche',
  'The month overview, then each of its weeks':
      'Die Monatsübersicht, dann jede Woche des Monats',
  'Year {year}': 'Jahr {year}',
  'Overview of all twelve months': 'Übersicht aller zwölf Monate',
  'Notes pages': 'Notizseiten',
  'No notes pages yet': 'Noch keine Notizseiten',
  '{n} page': '{n} Seite',
  '{n} pages': '{n} Seiten',

  // Page pictures
  'The month ({month})': 'Der Monat ({month})',
  'SHOWN AS': 'ANGEZEIGT ALS',
  "A week without its own picture shows its month's.":
      'Eine Woche ohne eigenes Bild zeigt das Bild ihres Monats.',
  'Has its own picture': 'Hat ein eigenes Bild',
  "Uses the month's picture": 'Verwendet das Bild des Monats',
  'No picture': 'Kein Bild',
  'Remove picture': 'Bild entfernen',
  'Change': 'Ändern',
  'Choose': 'Auswählen',
  'Clear colour': 'Farbe entfernen',
  'Page picture': 'Seitenbild',
  "Couldn't use that picture.": 'Dieses Bild konnte nicht verwendet werden.',

  // Colour names
  'Blush': 'Rosa',
  'Peach': 'Pfirsich',
  'Butter': 'Butter',
  'Mint': 'Minze',
  'Sky': 'Himmel',
  'Lavender': 'Lavendel',
  'Lilac': 'Flieder',
  'Stone': 'Stein',
  'Ink': 'Tinte',
  'Red': 'Rot',
  'Blue': 'Blau',
  'Green': 'Grün',

  // Main screens
  'EXTRA NOTES': 'WEITERE NOTIZEN',
  'Week': 'Woche',
  'Month': 'Monat',
  'Year': 'Jahr',
  'Menu': 'Menü',
  'Connect calendar': 'Kalender verbinden',
  'Today': 'Heute',
  'Tomorrow': 'Morgen',
  'Handwriting': 'Handschrift',
  'Calendars': 'Kalender',
  'All': 'Alle',
  'None': 'Keine',
  '+{n} more': '+{n} weitere',
  'NOTES': 'NOTIZEN',
  'MONTH VIEW': 'MONATSANSICHT',
  'List': 'Liste',
  'Calendar grid': 'Kalenderraster',
  'Colour wheel': 'Farbrad',
  'Previous': 'Zurück',
  'Next': 'Weiter',
  'Pen type': 'Stiftart',
  'Pen': 'Kugelschreiber',
  'Pencil': 'Bleistift',
  'Fountain pen': 'Füller',
  'Marker': 'Marker',
  'Highlighter': 'Textmarker',
  'Select and move': 'Auswählen und verschieben',
  'Eraser': 'Radierer',
  'Undo': 'Rückgängig',
  'Hide handwriting': 'Handschrift ausblenden',

  // Photos
  'View': 'Ansehen',
  'Remove': 'Entfernen',
  'Drag to resize': 'Ziehen zum Skalieren',
  'Remove this photo?': 'Dieses Foto entfernen?',
  'It is removed from every synced device too.':
      'Es wird auch auf allen synchronisierten Geräten entfernt.',
  'Close': 'Schliessen',

  // Errors
  'No calendar is connected yet. You can connect one in Settings, under Accounts.':
      'Noch kein Kalender verbunden. Du kannst einen in den Einstellungen unter «Konten» verbinden.',
  'The event was copied to the other calendar, but could not be removed from the old one (it is now in both): {error}':
      'Der Termin wurde in den anderen Kalender kopiert, liess sich aber im alten nicht entfernen (er ist jetzt in beiden): {error}',
  'This event has guests, and moving it would send them a new invitation. Switch invitations off in Settings to move it anyway.':
      'Dieser Termin hat Gäste, und beim Verschieben bekämen sie eine neue Einladung. Schalte die Einladungen in den Einstellungen aus, um ihn trotzdem zu verschieben.',
  'Move to {name}?': 'In «{name}» verschieben?',
  'The event is copied there and removed here. Anything this app does not show, such as attachments or video-call links, is not carried over.':
      'Der Termin wird dort angelegt und hier entfernt. Was die App nicht anzeigt, etwa Anhänge oder Videoanruf-Links, wird nicht übernommen.',
  'Move': 'Verschieben',
  'Calendar access was not granted.':
      'Der Kalenderzugriff wurde nicht erlaubt.',
  'The event could not be read.': 'Der Termin konnte nicht gelesen werden.',
  'The server refused the request ({code}).':
      'Der Server hat die Anfrage abgelehnt ({code}).',
  'Could not reach the server: {error}': 'Server nicht erreichbar: {error}',
  'Not allowed to {what} ({code}). Is the calendar read-only?':
      'Keine Berechtigung: {what} ({code}). Ist der Kalender schreibgeschützt?',
  'Could not {what} (server said {code}).':
      '{what} fehlgeschlagen (Server antwortete {code}).',
  'No writable CalDAV calendar was found.':
      'Es wurde kein beschreibbarer CalDAV-Kalender gefunden.',
  'The event was changed elsewhere. Reload and try again.':
      'Der Termin wurde anderswo geändert. Lade neu und versuche es erneut.',
  'Wrong username or password.':
      'Falscher Benutzername oder falsches Passwort.',
  'Enter the full server address, https://…':
      'Gib die vollständige Serveradresse ein, https://…',
  'The server did not answer like a CalDAV server. Check the address.':
      'Der Server antwortet nicht wie ein CalDAV-Server. Prüfe die Adresse.',
  'No calendars were found on this account.':
      'In diesem Konto wurden keine Kalender gefunden.',
  'No CalDAV account is set up.': 'Es ist kein CalDAV-Konto eingerichtet.',
  'Too many redirects.': 'Zu viele Weiterleitungen.',
  'Google access has expired ({error}). Sign in again in Settings.': 'Der Google-Zugriff ist abgelaufen ({error}). Melde dich in den Einstellungen erneut an.',
  'Google sign-in failed: {error}': 'Google-Anmeldung fehlgeschlagen: {error}',
  'Google sign-in could not be finished. Please try again.':
      'Die Google-Anmeldung konnte nicht abgeschlossen werden. Bitte versuch es nochmal.',
  'Google sign-in was cancelled.': 'Die Google-Anmeldung wurde abgebrochen.',
  'Could not open the browser.': 'Der Browser konnte nicht geöffnet werden.',
  'Google sign-in is not set up in this build (client id missing).': 'Die Google-Anmeldung ist in dieser Version nicht eingerichtet (Client-ID fehlt).',
  'Google sign-in failed (state mismatch).':
      'Google-Anmeldung fehlgeschlagen (State stimmt nicht überein).',
  'Google did not return a long-lived sign-in. Remove the app under '
          'myaccount.google.com/permissions and try again.':
      'Google hat keine dauerhafte Anmeldung zurückgegeben. Entferne die App unter '
      'myaccount.google.com/permissions und versuche es erneut.',
  'Not signed in to Google.': 'Nicht bei Google angemeldet.',
  'No Google calendar you can add events to.':
      'Kein Google-Kalender, in den du Termine eintragen kannst.',
  'The server refused {id}: too large for a calendar entry.':
      'Der Server hat {id} abgelehnt: zu gross für einen Kalendereintrag.',
  'The server will not let this account write to the notebook ({code}).': 'Der Server erlaubt diesem Konto nicht, in das Notizbuch zu schreiben ({code}).',
  'Could not save {id} (server said {code}).':
      '{id} konnte nicht gespeichert werden (Server antwortete {code}).',
  '{id} is only partly uploaded; it will be picked up later.':
      '{id} ist erst teilweise hochgeladen; es wird später fortgesetzt.',
  'Google would not let the app {what} ({code}).':
      'Google hat es der App nicht erlaubt: {what} ({code}).',
  'Could not {what}: {error}': '{what} fehlgeschlagen: {error}',
  'find the notebook calendar': 'Notizbuch-Kalender finden',
  'create the notebook calendar': 'Notizbuch-Kalender erstellen',
  'list the notebook': 'Notizbuch auflisten',
  'read {id}': '{id} lesen',
  'save {id}': '{id} speichern',
  'create the event': 'Termin erstellen',
  'read the event': 'Termin lesen',
  'save the event': 'Termin speichern',
  'delete the event': 'Termin löschen',
  "You're offline. The change is saved on this device and will be sent to the calendar when the connection is back.": 'Du bist offline. Die Änderung ist auf diesem Gerät gespeichert und wird an den Kalender geschickt, sobald die Verbindung wieder da ist.',
  'Could not send "{title}" to the calendar: {error}':
      '«{title}» konnte nicht an den Kalender geschickt werden: {error}',
  'This event was already sent to the calendar. Reload and try again.': 'Dieser Termin wurde schon an den Kalender geschickt. Lade neu und versuche es nochmals.',
  // Event details
  'Several days': 'Mehrere Tage',
  'More details': 'Weitere Angaben',
  'New event': 'Neuer Termin',
  'Event details': 'Termindetails',
  'Ends before it starts': 'Endet vor dem Beginn',
  'Reminders': 'Erinnerungen',
  "Calendar's default": 'Standard des Kalenders',
  'Add a reminder': 'Erinnerung hinzufügen',
  'At the start': 'Zu Beginn',
  '{n} min before': '{n} Min. vorher',
  '1 hour before': '1 Stunde vorher',
  '{n} hours before': '{n} Stunden vorher',
  '1 day before': '1 Tag vorher',
  // Reminder notifications
  'REMINDERS': 'ERINNERUNGEN',
  'Choose which app reminds you of the events of each calendar. '
          "If you choose this app, turn off the other app's notifications, "
          'or you will be reminded twice.':
      'Wähle, welche App dich an die Termine jedes Kalenders erinnert. '
          'Wählst du diese App, schalte die Mitteilungen der anderen App aus, '
          'sonst wirst du doppelt erinnert.',
  'On this device reminders from this app come even when it is closed.':
      'Auf diesem Gerät kommen Erinnerungen dieser App auch, wenn sie geschlossen ist.',
  'On this device the app keeps running in the background when you close its window, so its reminders still come.': 'Auf diesem Gerät läuft die App im Hintergrund weiter, wenn du ihr Fenster schliesst, damit ihre Erinnerungen trotzdem kommen.',
  'To remind you of events when its window is closed': 'Um dich an Termine zu erinnern, wenn ihr Fenster geschlossen ist',
  'On this device reminders from this app only come while it is open.':
      'Auf diesem Gerät kommen Erinnerungen dieser App nur, solange sie offen ist.',
  'This app': 'Diese App',
  'Calendar app': 'Kalender-App',
  'Its own app': 'Eigene App',
  "This device's calendars": 'Kalender dieses Geräts',
  'Notifications are turned off for this app. Allow them in the system settings.':
      'Mitteilungen sind für diese App ausgeschaltet. Erlaube sie in den Systemeinstellungen.',
  'Reminders of events in your calendar accounts': 'Erinnerungen an Termine in deinen Kalenderkonten',
  'all day': 'ganztägig',
  'Send a test reminder': 'Test-Erinnerung senden',
  'Comes in 10 seconds': 'Kommt in 10 Sekunden',
  'Test reminder in 10 seconds…': 'Test-Erinnerung in 10 Sekunden …',
  'Test reminder': 'Test-Erinnerung',
  'Reminders work on this device.': 'Erinnerungen funktionieren auf diesem Gerät.',
  '{n} days before': '{n} Tage vorher',
  '1 week before': '1 Woche vorher',
  '{n} weeks before': '{n} Wochen vorher',
  'Repeat': 'Wiederholen',
  'Does not repeat': 'Keine Wiederholung',
  'Every day': 'Jeden Tag',
  'Every week': 'Jede Woche',
  'Every month': 'Jeden Monat',
  'Every year': 'Jedes Jahr',
  'Repeats': 'Wiederholt sich',
  'Custom repeat': 'Eigene Wiederholung',
  "Changing the time of a repeating event isn't supported here.":
      'Die Zeit eines wiederkehrenden Termins lässt sich hier nicht ändern.',
  "A repeating event can't be moved to another calendar here.":
      'Ein wiederkehrender Termin lässt sich hier nicht in einen anderen Kalender verschieben.',
  'There is no other calendar this event can be moved to.':
      'Es gibt keinen anderen Kalender, in den sich dieser Termin verschieben lässt.',
  "Deleting a repeating event isn't supported here; it would remove every occurrence.":
      'Ein wiederkehrender Termin lässt sich hier nicht löschen; es würden alle Wiederholungen entfernt.',
  "This calendar can't change how an existing event repeats.": 'Bei diesem Kalender lässt sich die Wiederholung eines bestehenden Termins nicht ändern.',
  'Show as': 'Anzeigen als',
  'Busy': 'Beschäftigt',
  'Free': 'Frei',
  'Link': 'Link',
  'Open link': 'Link öffnen',
  "Couldn't open the link.": 'Der Link liess sich nicht öffnen.',
  'Google access has expired. Sign in again in Settings.': 'Der Google-Zugriff ist abgelaufen. Melde dich in den Einstellungen erneut an.',
  'You were signed out of Google.': 'Du wurdest von Google abgemeldet.',
  '{server} refused the password for {account}. It may have been changed or removed.': '{server} hat das Passwort für {account} abgelehnt. Es wurde vielleicht geändert oder entfernt.',
  'Your Google sign-in for {account} ran out. In the browser it lasts an hour.': 'Deine Google-Anmeldung für {account} ist abgelaufen. Im Browser hält sie eine Stunde.',
  'Google refused the saved sign-in for {account}.': 'Google hat die gespeicherte Anmeldung für {account} abgelehnt.',
  "Calendar access wasn't allowed for {account}. Sign in again and tick 'See and edit your calendars'.": "Der Kalenderzugriff für {account} wurde nicht erlaubt. Melde dich erneut an und setze den Haken bei „Kalender ansehen und bearbeiten“.",
  'Google ended the sign-in for {account}. This happens after a password change, when access is removed in the Google account, or after a long time unused.': 'Google hat die Anmeldung für {account} beendet. Das passiert nach einer Passwortänderung, wenn der Zugriff im Google-Konto entfernt wird oder nach langer Nichtnutzung.',
  'Your events are kept on this device; new ones will be sent once you sign in.': 'Deine Termine bleiben auf diesem Gerät erhalten; neue werden gesendet, sobald du dich anmeldest.',
  'The saved password was refused. Sign in again in Settings.': 'Das gespeicherte Passwort wurde abgelehnt. Melde dich in den Einstellungen erneut an.',
  'Sign in': 'Anmelden',
  'Sign in again': 'Erneut anmelden',
  'Signed out. Tap to sign in again.': 'Abgemeldet. Tippe, um dich erneut anzumelden.',
  'Add calendar': 'Kalender hinzufügen',
  'A new, empty calendar in an account of your choice': 'Ein neuer, leerer Kalender in einem Konto deiner Wahl',
  'Name': 'Name',
  'Create in': 'Erstellen in',
  'Create': 'Erstellen',
  'This device': 'Dieses Gerät',
  'Give the calendar a name.': 'Gib dem Kalender einen Namen.',
  'Could not create the calendar': 'Der Kalender konnte nicht erstellt werden',
  'This account cannot create calendars.': 'Dieses Konto kann keine Kalender erstellen.',
  'This calendar account is not set up.': 'Dieses Kalenderkonto ist nicht eingerichtet.',
  'No calendar account can create calendars.': 'Kein Kalenderkonto kann Kalender erstellen.',
  'set up the account first': 'erst das Konto einrichten',
  'This account is already added.': 'Dieses Konto ist bereits hinzugefügt.',
  'The account of this calendar was removed.': 'Das Konto dieses Kalenders wurde entfernt.',
  'Skip': 'Überspringen',
  'Your calendar, your way': 'Dein Kalender, auf deine Art',
  'Keep your events, notes and photos together. Type, write or draw. It\'s up to you.':
      'Halte Termine, Notizen und Fotos beisammen. Tippe, schreibe oder zeichne. Du entscheidest.',
  'Turn the pages': 'Blätter um',
  'Swipe sideways to turn the page. Pinch to zoom out from the week to the month and the year, and back in.':
      'Wische zur Seite, um umzublättern. Zieh zwei Finger zusammen, um von der Woche zum Monat und zum Jahr herauszuzoomen, und auseinander, um wieder hineinzuzoomen.',
  'Where are your events?': 'Wo sind deine Termine?',
  'Connect the calendar you already use, and its events appear in your notebook.':
      'Verbinde den Kalender, den du schon benutzt, und seine Termine erscheinen in deinem Notizbuch.',
  'Calendar on this device': 'Kalender auf diesem Gerät',
  'The Calendar app and the accounts in it':
      'Die Kalender-App und die Konten darin',
  'No access to the calendar. You can allow it in the device settings, or choose another way.':
      'Kein Zugriff auf den Kalender. Du kannst ihn in den Geräteeinstellungen erlauben oder einen anderen Weg wählen.',
  'Open my calendar': 'Meinen Kalender öffnen',
  'Not now': 'Jetzt nicht',
  'You can connect a calendar at any time in Settings.':
      'Du kannst jederzeit in den Einstellungen einen Kalender verbinden.',
  "Most servers can't be reached from a browser; use the app instead.":
      'Die meisten Server sind aus einem Browser nicht erreichbar; nutze stattdessen die App.',
  'Could not sync {n} item(s): {first}': '{n} Element(e) konnten nicht synchronisiert werden: {first}',
  'First, add this web app to your home screen': 'Zuerst diese Web-App zum Home-Bildschirm hinzufügen',
  'This is a web app, not an App Store app. Added to your home screen it opens full screen like an app, and your notes stay safe. In a browser tab they can be lost.':
      'Das ist eine Web-App, keine App aus dem App Store. Zum Home-Bildschirm hinzugefügt öffnet sie sich im Vollbild wie eine App, und deine Notizen sind sicher. In einem Browser-Tab können sie verloren gehen.',
  'Tap the Share button, the square with an arrow, in Safari.':
      'Tippe in Safari auf „Teilen“, das Quadrat mit dem Pfeil.',
  'Scroll down and tap “Add to Home Screen”.':
      'Scrolle nach unten und tippe auf „Zum Home-Bildschirm“.',
  'Tap “Add”, then open it from its icon.':
      'Tippe auf „Hinzufügen“ und öffne sie über ihr Symbol.',
  'Continue in the browser anyway': 'Trotzdem im Browser weitermachen',
  'Google did not answer in time. Showing the events saved on this device.':
      'Google hat nicht rechtzeitig geantwortet. Es werden die auf diesem Gerät gespeicherten Termine gezeigt.',
  'Google Calendar did not answer in time. Showing the events saved on this device.':
      'Google Kalender hat nicht rechtzeitig geantwortet. Es werden die auf diesem Gerät gespeicherten Termine gezeigt.',
  'Google sign-in did not answer as expected (error {status}).':
      'Die Google-Anmeldung hat nicht wie erwartet geantwortet (Fehler {status}).',
  'Could not read the calendar "{name}": {error}':
      'Der Kalender „{name}“ konnte nicht gelesen werden: {error}',
  'Saved in "{calendar}", which is switched off on this device.':
      'In „{calendar}“ gespeichert. Dieser Kalender ist auf diesem Gerät ausgeblendet.',
  'Show it': 'Einblenden',
  'A calendar account did not answer in time.':
      'Ein Kalenderkonto hat nicht rechtzeitig geantwortet.',
  'The calendar server did not answer in time.':
      'Der Kalenderserver hat nicht rechtzeitig geantwortet.',
  'Version {version}': 'Version {version}',
};
