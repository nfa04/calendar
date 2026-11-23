import 'package:flutter/foundation.dart';
import 'package:flutter_contacts/flutter_contacts.dart' as contacts;
import 'package:shared_preferences/shared_preferences.dart';

import 'calendar/accounts.dart';
import 'calendar/models.dart';
import 'l10n.dart';

const _offKey = 'contact_accounts_off';

String contactAccountKey(contacts.Account a) => '${a.type}|${a.name}|${a.id}';

bool get contactsSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Keys of contact accounts the user switched off (all are on by default).
Future<Set<String>> disabledContactAccounts() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_offKey) ?? const <String>[]).toSet();
  } catch (_) {
    return {};
  }
}

Future<void> setContactAccountEnabled(String key, bool enabled) async {
  final prefs = await SharedPreferences.getInstance();
  final off = (prefs.getStringList(_offKey) ?? const <String>[]).toSet();
  enabled ? off.remove(key) : off.add(key);
  await prefs.setStringList(_offKey, off.toList());
}

/// Contacts (with at least one email) from the enabled accounts, one entry
/// per email address.
Future<List<contacts.Contact>> loadEnabledContacts() async {
  const props = {
    contacts.ContactProperty.name,
    contacts.ContactProperty.email,
  };
  final all = await contacts.FlutterContacts.getAll(properties: props);
  final off = await disabledContactAccounts();
  if (off.isEmpty) return all;
  // Drop a contact only when every account it comes from is switched off.
  // Contacts without any account (on-device / system contacts) stay, which
  // listing the enabled accounts one by one would have lost.
  return [
    for (final c in all)
      if (_inAnyEnabledAccount(c, off)) c,
  ];
}

bool _inAnyEnabledAccount(contacts.Contact c, Set<String> off) {
  final accounts = c.metadata?.accounts ?? const <contacts.Account>[];
  if (accounts.isEmpty) return true;
  return accounts.any((a) => !off.contains(contactAccountKey(a)));
}

/// Who an event is with: the invited guests plus the people noted in the
/// description ("With: Ada, Ben") when invites are off.
List<Attendee> eventPeople(CalendarEvent e) {
  final people = [...e.attendees];
  final prefix = tr('With: {names}').split('{names}').first;
  for (final line in (e.description ?? '').split('\n')) {
    if (!line.startsWith(prefix)) continue;
    for (final n in line.substring(prefix.length).split(',')) {
      final name = n.trim();
      if (name.isEmpty) continue;
      // A noted entry may itself be an email address.
      final a = name.contains('@')
          ? Attendee(email: name)
          : Attendee(email: '', name: name);
      if (!people.contains(a)) people.add(a);
    }
  }
  return people;
}

/// Opens [a] in the system contacts app. Returns false when no contact
/// matches (by email, else by exact name) or contacts can't be read.
Future<bool> openContactFor(Attendee a) async {
  if (!contactsSupported) return false;
  try {
    final status = await contacts.FlutterContacts.permissions
        .request(contacts.PermissionType.read);
    if (status != contacts.PermissionStatus.granted &&
        status != contacts.PermissionStatus.limited) {
      return false;
    }
    final all = await contacts.FlutterContacts.getAll(properties: {
      contacts.ContactProperty.name,
      contacts.ContactProperty.email,
    });
    final email = a.email.toLowerCase();
    final name = (a.name ?? '').toLowerCase();
    contacts.Contact? hit;
    for (final c in all) {
      if (email.isNotEmpty &&
          c.emails.any((m) => m.address.toLowerCase() == email)) {
        hit = c;
        break;
      }
      if (hit == null &&
          name.isNotEmpty &&
          (c.displayName ?? '').toLowerCase() == name) {
        hit = c;
      }
    }
    final id = hit?.id;
    if (id == null) return false;
    await contacts.FlutterContacts.native.showViewer(id);
    return true;
  } catch (_) {
    return false;
  }
}

List<({String? name, List<String> emails})>? _remoteCache;
DateTime? _remoteAt;

/// Contacts of every connected Google account (People API) and CalDAV account
/// (CardDAV), cached for a few minutes. A source that fails (offline, no
/// permission yet, no address book) contributes nothing.
Future<List<({String? name, List<String> emails})>> loadRemoteContacts() async {
  final cached = _remoteCache;
  if (cached != null &&
      DateTime.now().difference(_remoteAt!) < const Duration(minutes: 10)) {
    return cached;
  }
  final out = <({String? name, List<String> emails})>[];
  for (final google in [for (final a in CalendarAccounts.instance.set) if (a.google != null) a.google!]) {
    try {
      var token = '';
      do {
        final r = await google.api('GET', '/v1/people/me/connections', base: Uri.parse('https://people.googleapis.com'), query: {
          'personFields': 'names,emailAddresses',
          'pageSize': '1000',
          if (token.isNotEmpty) 'pageToken': token,
        });
        // 403: signed in before contacts were requested; signing in again
        // asks for the permission.
        if (r.status != 200) break;
        for (final p in (r.json['connections'] as List? ?? const [])) {
          final m = p as Map<String, dynamic>;
          final names = m['names'] as List? ?? const [];
          out.add((
            name: names.isEmpty ? null : (names.first as Map)['displayName'] as String?,
            emails: [
              for (final e in m['emailAddresses'] as List? ?? const [])
                if ((e as Map)['value'] != null) e['value'] as String,
            ],
          ));
        }
        token = r.json['nextPageToken'] as String? ?? '';
      } while (token.isNotEmpty);
    } catch (e) {
      debugPrint('Google contacts failed: $e');
    }
  }
  for (final dav in [for (final a in CalendarAccounts.instance.set) if (a.dav != null) a.dav!]) {
    try {
      out.addAll(await dav.contacts());
    } catch (e) {
      debugPrint('CardDAV contacts failed: $e');
    }
  }
  _remoteCache = out;
  _remoteAt = DateTime.now();
  return out;
}

/// The description without its "With: …" line.
String descriptionWithoutPeople(String? description) {
  final prefix = tr('With: {names}').split('{names}').first;
  return (description ?? '')
      .split('\n')
      .where((l) => !l.startsWith(prefix))
      .join('\n')
      .trim();
}

/// [notes] plus a "With: …" line for [noted] people (if any).
String descriptionWithPeople(String notes, Iterable<Attendee> noted) {
  final names = noted.map((a) => a.name ?? a.email).join(', ');
  return [
    if (notes.isNotEmpty) notes,
    if (names.isNotEmpty) tr('With: {names}', {'names': names}),
  ].join('\n');
}

/// Opens [name]/[email]'s card in the system contacts app. Returns false when
/// no matching device contact was found (or contacts are unavailable).
Future<bool> openContactCard({String? name, String? email}) async {
  if (!contactsSupported) return false;
  try {
    final status = await contacts.FlutterContacts.permissions
        .request(contacts.PermissionType.read);
    if (status != contacts.PermissionStatus.granted &&
        status != contacts.PermissionStatus.limited) {
      return false;
    }
    final all = await contacts.FlutterContacts.getAll(properties: const {
      contacts.ContactProperty.name,
      contacts.ContactProperty.email,
    });
    final mail = (email ?? '').toLowerCase();
    final who = (name ?? '').toLowerCase();
    for (final c in all) {
      final hit = mail.isNotEmpty
          ? c.emails.any((e) => e.address.toLowerCase() == mail)
          : who.isNotEmpty && (c.displayName ?? '').toLowerCase() == who;
      if (hit && c.id != null) {
        await contacts.FlutterContacts.native.showViewer(c.id!);
        return true;
      }
    }
  } catch (e) {
    debugPrint('Could not open contact: $e');
  }
  return false;
}
