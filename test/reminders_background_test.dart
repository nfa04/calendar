// The plan the background task makes, straight from the accounts: an account
// or calendar that can't be read must neither stop the others' reminders nor
// cancel its own.
import 'dart:convert';

import 'package:calendar_masha/calendar/accounts.dart';
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/problems.dart';
import 'package:calendar_masha/reminders/delivery.dart';
import 'package:calendar_masha/reminders/plan.dart';
import 'package:calendar_masha/reminders/reminders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_caldav.dart';

class _Delivery implements ReminderDelivery {
  final waiting = <int, DueReminder>{};
  List<String> get titles => [for (final r in waiting.values) r.title]..sort();

  @override
  bool get firesWhenClosed => true;
  @override
  Future<void> replaceAll(List<DueReminder> coming) async {
    waiting.clear();
    await addAll(coming);
  }

  @override
  Future<void> addAll(List<DueReminder> coming) async =>
      waiting.addAll({for (final r in coming) r.id: r});
  @override
  Future<void> cancelAll() async => waiting.clear();
  @override
  Future<void> show(DueReminder r) async {}
  @override
  Future<void> test(DueReminder r) async {}
  @override
  Future<bool> wasShown(int id) async => false;
}

/// An event in five hours with a reminder.
String _soon(String title) {
  final s = DateTime.now().toUtc().add(const Duration(hours: 5));
  return FakeCalDav.ics(title, title, s, s.add(const Duration(hours: 1))).replaceFirst(
      'END:VEVENT',
      'BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT10M\r\nEND:VALARM\r\nEND:VEVENT');
}

void main() {
  late _Delivery d;
  late Reminders reminders;
  final added = <CalendarAccount>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProblemCenter.instance.reset();
    d = _Delivery();
    reminders = Reminders.withSources(delivery: d, events: null);
  });

  tearDown(() async {
    for (final a in added) {
      await CalendarAccounts.instance.remove(a);
    }
    added.clear();
  });

  Future<void> keep(CalendarAccount a) async {
    added.add(a);
    await CalendarAccounts.instance.keep(a);
  }

  /// Adds an account on [server]; it refuses the password while [refuses].
  Future<void> addDav(String id, FakeCalDav server, {bool Function()? refuses}) async {
    final dav = CalDavProvider(
        accountId: id,
        client: MockClient((r) async => refuses?.call() ?? false
            ? http.Response('', 401)
            : http.Response.fromStream(await server.client.send(
                http.Request(r.method, r.url)
                  ..headers.addAll(r.headers)
                  ..bodyBytes = r.bodyBytes))));
    await dav.save(CalDavConfig(url: '${server.base}/dav/', username: id, password: 'p'));
    await keep(CalendarAccount.dav(dav));
  }

  test('an account that refuses the password stops neither the others nor its own', () async {
    final good = FakeCalDav(), bad = FakeCalDav();
    var refuse = false;
    // The failing one comes first, where it would stop those after it.
    await addDav('bad', bad, refuses: () => refuse);
    await addDav('good', good);
    good.calendar('home').events['a.ics'] = _soon('good 1');
    bad.calendar('home').events['b.ics'] = _soon('bad');
    await reminders.reschedule(background: true);
    expect(d.titles, ['bad', 'good 1']);

    refuse = true;
    good.calendar('home').events['c.ics'] = _soon('good 2');
    // Twice: the refusal is found by the first and known to the second.
    for (var i = 0; i < 2; i++) {
      await reminders.reschedule(background: true);
      expect(d.titles, ['bad', 'good 1', 'good 2']);
    }
  });

  test('a calendar that fails keeps its waiting reminders', () async {
    final server = FakeCalDav();
    await addDav('one', server);
    server.calendar('home').events['a.ics'] = _soon('home');
    server.calendar('work').events['b.ics'] = _soon('work');
    await reminders.reschedule(background: true);
    expect(d.titles, ['home', 'work']);

    server.calendar('home').reportAnswer = (500, '');
    server.calendar('work').events['c.ics'] = _soon('work 2');
    await reminders.reschedule(background: true);
    expect(d.titles, ['home', 'work', 'work 2']);
  });

  test('a good read still cancels what is gone', () async {
    final server = FakeCalDav();
    await addDav('one', server);
    server.calendar('home').events['a.ics'] = _soon('gone');
    await reminders.reschedule(background: true);
    expect(d.titles, ['gone']);
    server.calendar('home').events.clear();
    await reminders.reschedule(background: true);
    expect(d.titles, isEmpty);
  });

  test('a Google account that was signed out keeps its waiting reminders', () async {
    SharedPreferences.setMockInitialValues(
        {'google_refresh_g': 'rt', 'google_email_g': 'me@x.org'});
    var refuse = false;
    final start = DateTime.now().toUtc().add(const Duration(hours: 5));
    final google = GoogleCalendarProvider(
        accountId: 'g',
        clientId: 'x',
        clientSecret: 'y',
        client: MockClient((r) async {
          http.Response json(Object o, [int status = 200]) =>
              http.Response(jsonEncode(o), status);
          if (r.url.host == 'oauth2.googleapis.com') {
            // Runs out at once, so each read asks for a new one.
            return refuse
                ? json({'error': 'invalid_grant'}, 400)
                : json({'access_token': 'at', 'expires_in': 0});
          }
          if (r.url.path.endsWith('/calendarList')) {
            return json({
              'items': [
                {'id': 'me@x.org', 'summary': 'Me', 'accessRole': 'owner', 'primary': true},
              ],
            });
          }
          return json({
            'items': [
              {
                'id': 'e1',
                'status': 'confirmed',
                'summary': 'google',
                'start': {'dateTime': start.toIso8601String()},
                'end': {'dateTime': start.add(const Duration(hours: 1)).toIso8601String()},
                'reminders': {
                  'useDefault': false,
                  'overrides': [
                    {'method': 'popup', 'minutes': 10},
                  ],
                },
              },
            ],
          });
        }));
    await google.load();
    expect(google.signedIn, isTrue);
    await keep(CalendarAccount.google(google));
    await reminders.reschedule(background: true);
    expect(d.titles, ['google']);

    refuse = true;
    for (var i = 0; i < 2; i++) {
      await reminders.reschedule(background: true);
      expect(d.titles, ['google']);
    }
    expect(google.needsSignIn, isTrue);
  });
}
