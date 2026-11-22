// German translations, keyed by the English source text (see l10n.dart).
// Informal "du" throughout.

const deMonths = [
  'Januar', 'Februar', 'März', 'April', 'Mai', 'Juni',
  'Juli', 'August', 'September', 'Oktober', 'November', 'Dezember',
];
const deDays = [
  'Montag', 'Dienstag', 'Mittwoch', 'Donnerstag', 'Freitag', 'Samstag', 'Sonntag',
];
const deShortMonths = [
  'Jan.', 'Feb.', 'März', 'Apr.', 'Mai', 'Juni',
  'Juli', 'Aug.', 'Sep.', 'Okt.', 'Nov.', 'Dez.',
];
const deShortDays = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];

const deStrings = <String, String>{
  // Calendar and event editing
  'Calendar': 'Kalender',
  'START TIME': 'BEGINN',
  'END TIME': 'ENDE',
  'Could not add event: {error}': 'Termin konnte nicht hinzugefügt werden: {error}',
  'All day': 'Ganztägig',
  '+ time': '+ Zeit',
  'New event…': 'Neuer Termin…',
  'Calendar: {name}': 'Kalender: {name}',
  'default': 'Standard',
  'People': 'Personen',
  'Add event': 'Termin hinzufügen',
  'Enter an email address': 'Gib eine E-Mail-Adresse ein',
  'Search contacts or enter an email': 'Kontakte suchen oder E-Mail eingeben',
  'CONTACTS': 'KONTAKTE',
  'RECENT': 'ZULETZT',
  'Allow contacts access in system settings to search your contacts.':
      'Erlaube den Zugriff auf Kontakte in den Systemeinstellungen, um deine Kontakte zu durchsuchen.',
  'Done': 'Fertig',
  'Edit event': 'Termin bearbeiten',
  'Title': 'Titel',
  'Starts': 'Beginn',
  'Ends': 'Ende',
  'Location': 'Ort',
  'Notes': 'Notizen',
  'No guests': 'Keine Gäste',
  'Guests': 'Gäste',
  'Really delete': 'Wirklich löschen',
  'Keep': 'Behalten',
  'Delete': 'Löschen',
  'Cancel': 'Abbrechen',
  'Save': 'Speichern',
  '(No title)': '(Kein Titel)',
  'Open week': 'Woche öffnen',
  'Calendar problem: {error}': 'Kalenderproblem: {error}',
  'Could not change event: {error}': 'Termin konnte nicht geändert werden: {error}',
  'With: {names}': 'Mit: {names}',

  // Colour and notes pages
  'Pick a color': 'Farbe wählen',
  'Use': 'Übernehmen',
  'Delete this page?': 'Diese Seite löschen?',
  'Its writing, text and photos go with it, on every synced device.':
      'Handschrift, Text und Fotos werden mitgelöscht, auf allen synchronisierten Geräten.',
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
  'Allow calendar access to choose which calendars to show.':
      'Erlaube den Kalenderzugriff, um auszuwählen, welche Kalender angezeigt werden.',
  'Allow access': 'Zugriff erlauben',
  'No calendars found on this device.': 'Auf diesem Gerät wurden keine Kalender gefunden.',
  'Other': 'Andere',
  'CALENDARS': 'KALENDER',
  'Could not load that font file.': 'Diese Schriftdatei konnte nicht geladen werden.',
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
  'iCloud, Fastmail, Nextcloud and others': 'iCloud, Fastmail, Nextcloud und andere',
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
  "Create an app password for CalDAV in Fastmail's Privacy & Security settings.":
      'Erstelle in den Fastmail-Einstellungen unter Datenschutz & Sicherheit ein App-Passwort für CalDAV.',
  'Create an app password under Settings → Security.':
      'Erstelle ein App-Passwort unter Einstellungen → Sicherheit.',
  'Create an app password in your Yahoo account security settings.':
      'Erstelle in den Sicherheitseinstellungen deines Yahoo-Kontos ein App-Passwort.',
  'Radicale, Baikal, Synology, SOGo and other CalDAV servers.':
      'Radicale, Baikal, Synology, SOGo und andere CalDAV-Server.',
  'PAPER AND EFFECTS': 'PAPIER UND EFFEKTE',
  'Page-turn animation': 'Umblätter-Animation',
  'Curl the page when paging through weeks, months and years':
      'Die Seite beim Blättern durch Wochen, Monate und Jahre einrollen',
  'Paper texture': 'Papierstruktur',
  'Paper grain, stacked page edges and a shadow in the binding':
      'Papiermaserung, gestapelte Seitenkanten und ein Schatten in der Bindung',
  'Page-turn sound': 'Umblätter-Geräusch',
  'A paper rustle when a page turns': 'Ein Papierrascheln beim Umblättern',
  'Writing sound': 'Schreibgeräusch',
  'A pencil scratching as you write (experimental)':
      'Ein kratzender Bleistift beim Schreiben (experimentell)',
  'Vibration': 'Vibration',
  'A light tap when a page turns (phones only; iPads have no vibration)':
      'Ein leichtes Tippen beim Umblättern (nur Handys; iPads vibrieren nicht)',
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
  'Add a calendar account above first.': 'Füge zuerst oben ein Kalenderkonto hinzu.',
  'Sync now': 'Jetzt synchronisieren',

  // Export
  'Preparing the PDF…': 'PDF wird vorbereitet…',
  'Save PDF': 'PDF speichern',
  'Saved {name}': '{name} gespeichert',
  "Couldn't make the PDF: {error}": 'PDF konnte nicht erstellt werden: {error}',
  'Export as PDF': 'Als PDF exportieren',
  'This week': 'Diese Woche',
  'The month overview, then each of its weeks': 'Die Monatsübersicht, dann jede Woche des Monats',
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
  'Handwriting': 'Handschrift',
  'Calendars': 'Kalender',
  '+{n} more': '+{n} weitere',
  'NOTES': 'NOTIZEN',
  'Color wheel': 'Farbrad',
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
  'No calendar is available on this platform.': 'Auf dieser Plattform ist kein Kalender verfügbar.',
  'Calendar access was not granted.': 'Der Kalenderzugriff wurde nicht erlaubt.',
  'The event could not be read.': 'Der Termin konnte nicht gelesen werden.',
  'The server refused the request ({code}).': 'Der Server hat die Anfrage abgelehnt ({code}).',
  'Could not reach the server: {error}': 'Server nicht erreichbar: {error}',
  'Not allowed to {what} ({code}). Is the calendar read-only?':
      'Keine Berechtigung: {what} ({code}). Ist der Kalender schreibgeschützt?',
  'Could not {what} (server said {code}).': '{what} fehlgeschlagen (Server antwortete {code}).',
  'No writable CalDAV calendar was found.': 'Es wurde kein beschreibbarer CalDAV-Kalender gefunden.',
  'The event was changed elsewhere. Reload and try again.':
      'Der Termin wurde anderswo geändert. Lade neu und versuche es erneut.',
  'Wrong username or password.': 'Falscher Benutzername oder falsches Passwort.',
  'Enter the full server address, https://…': 'Gib die vollständige Serveradresse ein, https://…',
  'The server did not answer like a CalDAV server. Check the address.':
      'Der Server antwortet nicht wie ein CalDAV-Server. Prüfe die Adresse.',
  'No calendars were found on this account.': 'In diesem Konto wurden keine Kalender gefunden.',
  'No CalDAV account is set up.': 'Es ist kein CalDAV-Konto eingerichtet.',
  'Too many redirects.': 'Zu viele Weiterleitungen.',
  'Google access has expired ({error}). Sign in again in Settings.':
      'Der Google-Zugriff ist abgelaufen ({error}). Melde dich in den Einstellungen erneut an.',
  'Google sign-in failed: {error}': 'Google-Anmeldung fehlgeschlagen: {error}',
  'Could not open the browser.': 'Der Browser konnte nicht geöffnet werden.',
  'Google sign-in is not set up in this build (client id missing).':
      'Die Google-Anmeldung ist in dieser Version nicht eingerichtet (Client-ID fehlt).',
  'Google sign-in failed (state mismatch).': 'Google-Anmeldung fehlgeschlagen (State stimmt nicht überein).',
  'Google did not return a long-lived sign-in. Remove the app under '
      'myaccount.google.com/permissions and try again.':
      'Google hat keine dauerhafte Anmeldung zurückgegeben. Entferne die App unter '
      'myaccount.google.com/permissions und versuche es erneut.',
  'Not signed in to Google.': 'Nicht bei Google angemeldet.',
  'No Google calendar you can add events to.':
      'Kein Google-Kalender, in den du Termine eintragen kannst.',
  'The server refused {id}: too large for a calendar entry.':
      'Der Server hat {id} abgelehnt: zu gross für einen Kalendereintrag.',
  'The server will not let this account write to the notebook ({code}).':
      'Der Server erlaubt diesem Konto nicht, in das Notizbuch zu schreiben ({code}).',
  'Could not save {id} (server said {code}).': '{id} konnte nicht gespeichert werden (Server antwortete {code}).',
  '{id} is only partly uploaded; it will be picked up later.':
      '{id} ist erst teilweise hochgeladen; es wird später fortgesetzt.',
  'Google would not let the app {what} ({code}).': 'Google hat es der App nicht erlaubt: {what} ({code}).',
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
  "You're offline. The change is saved on this device and will be sent to the calendar when the connection is back.":
      'Du bist offline. Die Änderung ist auf diesem Gerät gespeichert und wird an den Kalender geschickt, sobald die Verbindung wieder da ist.',
  'Could not send "{title}" to the calendar: {error}':
      '«{title}» konnte nicht an den Kalender geschickt werden: {error}',
  'This event was already sent to the calendar. Reload and try again.':
      'Dieser Termin wurde schon an den Kalender geschickt. Lade neu und versuche es nochmals.',
};
