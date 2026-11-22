import 'dart:io';

import 'package:calendar_masha/calendar/calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/calendar/offline_calendar.dart';
import 'package:calendar_masha/storage/planner_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// An online calendar whose connection can be cut.
class _Server implements CalendarProvider {
  bool offline = false;
  final events = <String, CalendarEvent>{};
  final log = <String>[];
  var _n = 0;
  String? refuse; // an id the server will not change

  void _net() {
    if (offline) throw const CalendarException('no network', offline: true);
  }

  @override
  bool get isAvailable => true;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<bool> requestAccess() async => true;

  @override
  Future<List<CalendarInfo>> listCalendars() async {
    _net();
    return const [
      CalendarInfo(id: 'g:ro', name: 'Holidays', readOnly: true),
      CalendarInfo(id: 'g:me@x', name: 'Me'),
    ];
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    _net();
    return events.values
        .where((e) => e.start.isBefore(end) && e.end.isAfter(start))
        .toList();
  }

  @override
  Future<String> createEvent({
    required String title,
    required DateTime start,
    required DateTime end,
    bool isAllDay = false,
    String? description,
    String? location,
    String? calendarId,
    List<Attendee> attendees = const [],
  }) async {
    _net();
    final id = 'e${++_n}';
    events[id] = CalendarEvent(
        id: id,
        calendarId: calendarId ?? 'g:me@x',
        title: title,
        start: start,
        end: end,
        isAllDay: isAllDay,
        description: description);
    log.add('create $title');
    return id;
  }

  @override
  Future<void> updateEvent(CalendarEvent event,
      {String? title,
      DateTime? start,
      DateTime? end,
      bool? isAllDay,
      String? description,
      String? location,
      List<Attendee>? attendees}) async {
    _net();
    if (event.id == refuse) throw const CalendarException('forbidden');
    final old = events[event.id]!;
    events[event.id] = CalendarEvent(
        id: old.id,
        calendarId: old.calendarId,
        title: title ?? old.title,
        start: start ?? old.start,
        end: end ?? old.end);
    log.add('update ${title ?? old.title}');
  }

  @override
  Future<void> deleteEvent(CalendarEvent event) async {
    _net();
    events.remove(event.id);
    log.add('delete ${event.title}');
  }
}

void main() {
  late _Server server;
  late PlannerStore store;
  late String account;
  final opened = <OfflineCalendar>[];

  OfflineCalendar open() {
    final c = OfflineCalendar(server,
        source: 'google', idPrefix: 'g:', account: () => account);
    opened.add(c);
    return c;
  }

  final mon = DateTime(2026, 11, 23), sun = DateTime(2026, 11, 30);
  Future<List<String>> titles(OfflineCalendar c) async =>
      (await c.listEvents(mon, sun)).map((e) => e.title).toList()..sort();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('offline_cal');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = await PlannerStore.open(path: '${dir.path}/planner.db');
    CalendarOutbox.instance.attach(store);
    CalendarOutbox.instance.queued.value = 0;
    CalendarOutbox.instance.takeFailures();
    server = _Server();
    account = 'me@x';
  });

  tearDown(() async {
    for (final c in opened) {
      c.dispose();
    }
    opened.clear();
    await store.close();
  });

  test('events seen online are still there offline', () async {
    final c = open();
    await c.createEvent(
        title: 'Dentist', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
    expect(await titles(c), ['Dentist']);
    expect((await c.listCalendars()).map((x) => x.name), ['Holidays', 'Me']);

    server.offline = true;
    expect(await titles(c), ['Dentist']);
    expect((await c.listCalendars()).map((x) => x.name), ['Holidays', 'Me']);
    expect(c.warning, isNull, reason: 'being offline is not an error');
  });

  test('changes made offline wait, survive a restart and are sent in order', () async {
    final c = open();
    await c.createEvent(
        title: 'Old', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    await c.listCalendars();
    final old = (await c.listEvents(mon, sun)).single;

    server.offline = true;
    final id = await c.createEvent(
        title: 'Lunch', start: DateTime(2026, 11, 24, 12), end: DateTime(2026, 11, 24, 13));
    expect(OfflineCalendar.isPendingId(id), isTrue);
    await c.updateEvent(old, title: 'Old, renamed');
    expect(await titles(c), ['Lunch', 'Old, renamed']);
    expect(CalendarOutbox.instance.queued.value, 2);

    // The pending event sits in the account's main calendar.
    final lunch = (await c.listEvents(mon, sun)).firstWhere((e) => e.id == id);
    expect(lunch.calendarId, 'g:me@x');
    // Editing it changes the waiting entry: one create goes out, not two.
    await c.updateEvent(lunch, title: 'Long lunch');
    expect(await titles(c), ['Long lunch', 'Old, renamed']);

    // The app is closed and opened again, still offline.
    c.dispose();
    CalendarOutbox.instance.queued.value = 0;
    final again = open();
    expect(await titles(again), ['Long lunch', 'Old, renamed']);
    expect(server.log, ['create Old']);

    server.offline = false;
    expect(await titles(again), ['Long lunch', 'Old, renamed']);
    expect(server.log, ['create Old', 'create Long lunch', 'update Old, renamed']);
    expect(CalendarOutbox.instance.queued.value, 0);
  });

  test('while changes wait, new ones queue behind them even when online', () async {
    final c = open();
    await c.createEvent(
        title: 'A', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    final a = (await c.listEvents(mon, sun)).single;
    server.offline = true;
    await c.updateEvent(a, title: 'B');
    server.offline = false;
    // Must not overtake the waiting rename to B.
    await c.updateEvent(a, title: 'C');
    await c.flush();
    expect(server.log, ['create A', 'update B', 'update C']);
    expect(server.events.values.single.title, 'C');
  });

  test('deleting an event created offline sends nothing', () async {
    final c = open();
    server.offline = true;
    await c.createEvent(
        title: 'Oops', start: DateTime(2026, 11, 24, 9), end: DateTime(2026, 11, 24, 10));
    final e = (await c.listEvents(mon, sun)).single;
    await c.deleteEvent(e);
    expect(await titles(c), isEmpty);
    server.offline = false;
    await c.flush();
    expect(server.log, isEmpty);
    expect(CalendarOutbox.instance.queued.value, 0);
  });

  test('a change the server refuses is dropped and reported', () async {
    final c = open();
    await c.createEvent(
        title: 'Shared', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    await c.createEvent(
        title: 'Mine', start: DateTime(2026, 11, 26, 9), end: DateTime(2026, 11, 26, 10));
    final events = await c.listEvents(mon, sun);
    final shared = events.firstWhere((e) => e.title == 'Shared');
    final mine = events.firstWhere((e) => e.title == 'Mine');
    server.refuse = shared.id;
    server.offline = true;
    await c.updateEvent(shared, title: 'Shared 2');
    await c.deleteEvent(mine);
    server.offline = false;
    await c.flush();
    expect(server.log.last, 'delete Mine', reason: 'the refusal does not block the rest');
    expect(CalendarOutbox.instance.takeFailures().single, contains('Shared 2'));
    expect(await titles(c), ['Shared']);
  });

  test('another account does not see the previous one\'s events or changes', () async {
    final c = open();
    await c.createEvent(
        title: 'Private', start: DateTime(2026, 11, 25, 9), end: DateTime(2026, 11, 25, 10));
    await c.listEvents(mon, sun);
    server.offline = true;
    await c.createEvent(
        title: 'Waiting', start: DateTime(2026, 11, 26, 9), end: DateTime(2026, 11, 26, 10));
    account = 'other@x';
    expect(await titles(c), isEmpty);
    expect(CalendarOutbox.instance.queued.value, 0);
  });
}
