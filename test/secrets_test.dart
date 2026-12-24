// Passwords and tokens: in the system's vault when it works, never lost when
// it doesn't, and moved there from where older versions kept them.
import 'package:calendar_masha/calendar/caldav_provider.dart';
import 'package:calendar_masha/calendar/google_calendar_provider.dart';
import 'package:calendar_masha/calendar/models.dart';
import 'package:calendar_masha/storage/secrets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Vault implements Vault {
  final data = <String, String>{};
  bool locked = false, forgets = false;
  int reads = 0;

  void _check() {
    if (locked) throw StateError('locked');
  }

  @override
  Future<String?> read(String key) async {
    reads++;
    _check();
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _check();
    if (!forgets) data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _check();
    data.remove(key);
  }
}

void main() {
  late _Vault vault;
  late SharedPreferences prefs;

  Future<void> start(Map<String, Object> saved) async {
    SharedPreferences.setMockInitialValues(saved);
    prefs = await SharedPreferences.getInstance();
    Secrets.instance.vault = vault = _Vault();
  }

  tearDown(() => Secrets.instance.vault = null);

  const old = {
    'caldav_url': 'https://x.org/dav/',
    'caldav_user': 'ann',
    'caldav_pass': 'geheim',
  };
  bool inPlainText(String secret) =>
      prefs.getKeys().any((k) => '${prefs.get(k)}'.contains(secret));

  Future<CalDavProvider> dav([List<http.Request>? sent]) async {
    final d = CalDavProvider(client: MockClient((r) async {
      sent?.add(r);
      return http.Response('', 401);
    }));
    await d.load();
    return d;
  }

  test('what an older version saved moves over, and is still known later', () async {
    await start({...old, 'google_refresh': 'token', 'google_email': 'me@x.org'});
    expect((await dav()).config!.password, 'geheim');
    final g = GoogleCalendarProvider();
    await g.load();
    expect(g.signedIn, isTrue);
    expect(vault.data, {'caldav_pass': 'geheim', 'google_refresh': 'token'});
    expect(inPlainText('geheim') || inPlainText('token'), isFalse);

    final again = await dav();
    expect(again.config!.password, 'geheim');
    expect(again.needsSignIn, isFalse);
    await g.load();
    expect(g.signedIn, isTrue);
  });

  test('a vault that does not work loses nothing', () async {
    for (final broken in [
      (_Vault v) => v.locked = true,
      (_Vault v) => v.forgets = true,
    ]) {
      await start(old);
      broken(vault);
      expect((await dav()).config!.password, 'geheim');
      expect(prefs.getString('caldav_pass'), 'geheim');
      // It moves once the vault works.
      vault.locked = vault.forgets = false;
      expect((await dav()).config!.password, 'geheim');
      expect(inPlainText('geheim'), isFalse);
    }
  });

  test('a new password saved while the vault fails wins over the old one in it', () async {
    await start(old);
    final d = await dav();
    vault.locked = true;
    await d.save(const CalDavConfig(url: 'https://x.org/dav/', username: 'ann', password: 'neu'));
    vault.locked = false;
    expect((await dav()).config!.password, 'neu');
    expect(vault.data['caldav_pass'], 'neu');
  });

  test('a password that can not be read is asked for, not sent empty', () async {
    await start(old);
    await dav();
    vault.locked = true;
    final sent = <http.Request>[];
    final d = await dav(sent);
    expect(d.needsSignIn, isTrue);
    expect(d.config!.username, 'ann');
    await expectLater(d.listCalendars(), throwsA(isA<CalendarException>()));
    expect(sent, isEmpty);
    // Only for now: the next start finds it.
    vault.locked = false;
    expect((await dav()).needsSignIn, isFalse);
  });

  test('a phone restored from a backup asks to sign in again', () async {
    await start({
      'caldav_url': 'https://x.org/dav/',
      'caldav_user': 'ann',
      'in_vault_caldav_pass': true,
      'google_email': 'me@x.org',
      'in_vault_google_refresh': true,
    });
    expect((await dav()).needsSignIn, isTrue);
    final g = GoogleCalendarProvider();
    await g.load();
    expect(g.needsSignIn, isTrue);
  });

  test('what a deleted app left in the vault signs nobody in', () async {
    await start({});
    vault.data['google_refresh'] = 'token';
    final g = GoogleCalendarProvider();
    await g.load();
    expect(g.signedIn, isFalse);
    expect(vault.reads, 0, reason: 'no account, no keyring prompt');
  });

  test('removing an account removes its secret, even if the vault fails then', () async {
    await start(old);
    await (await dav()).save(null);
    expect(vault.data, isEmpty);
    expect(prefs.getKeys(), isEmpty);

    await start({'google_refresh': 'token', 'google_email': 'me@x.org'});
    final g = GoogleCalendarProvider(client: MockClient((_) async => http.Response('', 200)));
    await g.load();
    vault.locked = true;
    await g.signOut();
    vault.locked = false;
    await g.load();
    expect(g.signedIn, isFalse);
  });
}
