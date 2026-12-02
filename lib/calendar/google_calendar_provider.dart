import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'calendar_provider.dart';
import 'google_web_auth.dart';
import 'models.dart';
import 'net_errors.dart';
import '../l10n.dart';

/// The one Google OAuth client the app signs in with, from the Google Cloud
/// console (see docs/google-calendar.md): a "Desktop app" client, used on every
/// platform. Google treats a desktop client's secret as non-confidential.
///
/// Fill them in here or pass `--dart-define=GOOGLE_CLIENT_ID=...` and
/// `--dart-define=GOOGLE_CLIENT_SECRET=...` when building.
class GoogleOAuthConfig {
  static const clientId = String.fromEnvironment('GOOGLE_CLIENT_ID',
      defaultValue: 'REPLACE_ME.apps.googleusercontent.com');
  static const clientSecret =
      String.fromEnvironment('GOOGLE_CLIENT_SECRET', defaultValue: 'REPLACE_ME');

  /// The browser build needs its own "Web application" client (there is no
  /// loopback server in a browser); it has no secret, see docs/google-calendar.md.
  static const webClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');

  /// Phones use their own client types (no secret; Google redirects back to the
  /// app through the reversed client id as a URL scheme), see docs/google-calendar.md.
  static const androidClientId = String.fromEnvironment('GOOGLE_ANDROID_CLIENT_ID');
  static const iosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

  /// Full calendar access (read and write all calendars and events).
  static const scopes = [
    'openid',
    'email',
    'https://www.googleapis.com/auth/calendar',
    // The people picker also offers the account's contacts.
    'https://www.googleapis.com/auth/contacts.readonly',
  ];
}

/// Google Calendar through its REST API (calendar v3) with OAuth 2.0.
///
/// Sign-in is the "loopback" flow for installed apps (RFC 8252) with PKCE, the
/// same on every platform: the app listens on 127.0.0.1, the system browser
/// shows Google's consent page and redirects back to that address.
///
/// Calendar ids are `google:` + Google's calendar id; an event's [CalendarEvent.id]
/// is Google's event id (a single occurrence for repeating events).
/// The tokens are kept in SharedPreferences, like the CalDAV password.
class GoogleCalendarProvider implements CalendarProvider, CalendarCreator {
  GoogleCalendarProvider({
    http.Client? client,
    Future<void> Function(Uri url)? openBrowser,
    this.signInTimeout = const Duration(minutes: 5),
    this.requestTimeout = const Duration(seconds: 45),
    this.clientId = GoogleOAuthConfig.clientId,
    this.clientSecret = GoogleOAuthConfig.clientSecret,
    this.accountId,
  })  : _client = client ?? http.Client(),
        _openBrowser = openBrowser ?? _launch;

  /// The first account.
  static final GoogleCalendarProvider instance = GoogleCalendarProvider();

  /// Tells accounts apart when there are several; null is the first one,
  /// which keeps the ids and settings it always had.
  final String? accountId;

  /// What this account's calendar and event ids start with.
  String get idPrefix => accountId == null ? 'google:' : 'google-$accountId:';

  /// Names this account in saved data (offline copy, outbox).
  String get sourceKey => accountId == null ? 'google' : 'google-$accountId';

  bool ownsId(String id) => id.startsWith(idPrefix);

  /// Where the notebook sync keeps its data; never shown as a calendar.
  static const dataCalendarName = 'Notebook data';

  static final _api = Uri.parse('https://www.googleapis.com/calendar/v3');
  static final _authEndpoint = Uri.https('accounts.google.com', '/o/oauth2/v2/auth');
  static final _tokenEndpoint = Uri.https('oauth2.googleapis.com', '/token');

  final http.Client _client;
  final Future<void> Function(Uri url) _openBrowser;
  final Duration signInTimeout;

  /// How long one request to Google may take, answer included.
  final Duration requestTimeout;
  final String clientId, clientSecret;


  String? _refreshToken, _accessToken, _email;
  DateTime? _expires;
  List<CalendarInfo>? _calendars;
  DateTime? _calendarsAt;
  Future<String>? _refreshing;
  HttpServer? _listener;

  static bool get _phone => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// The client id this platform signs in with.
  String get _activeClientId => _phone
      ? (Platform.isAndroid ? GoogleOAuthConfig.androidClientId : GoogleOAuthConfig.iosClientId)
      : clientId;

  /// Whether this build can sign in to Google at all (client id filled in).
  bool get supported => kIsWeb
      ? GoogleOAuthConfig.webClientId.isNotEmpty
      : _phone
          ? _activeClientId.isNotEmpty
          : !clientId.startsWith('REPLACE_ME') && clientSecret != 'REPLACE_ME';

  /// In the browser there is no refresh token: the access token lasts an hour
  /// and signing in again is the only way to renew it.
  bool get signedIn => kIsWeb ? _webTokenValid : _refreshToken != null;

  /// In the browser: the account is known but its hour is up, so it must
  /// sign in again, on a tap (it leaves the app for Google's page).
  bool get needsSignIn => kIsWeb && _email != null && !signedIn;

  bool get _webTokenValid =>
      _accessToken != null && (_expires?.isAfter(DateTime.now()) ?? false);
  String? get email => _email;

  // --- Sign-in state ---------------------------------------------------------

  String get _sfx => accountId == null ? '' : '_$accountId';
  String get _kRefresh => 'google_refresh$_sfx';
  String get _kEmail => 'google_email$_sfx';
  String get _kWebToken => 'google_web_token$_sfx';
  String get _kWebExpires => 'google_web_expires$_sfx';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _refreshToken = p.getString(_kRefresh);
    _email = p.getString(_kEmail);
    _accessToken = null;
    _expires = null;
    _calendars = null;
    if (kIsWeb) {
      final at = p.getInt(_kWebExpires);
      final expires = at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
      if (expires != null && expires.isAfter(DateTime.now())) {
        _accessToken = p.getString(_kWebToken);
        _expires = expires;
      }
    }
  }

  /// In the browser: runs just before the app leaves for Google's sign-in, to
  /// save what hasn't been saved yet (the page is gone until Google sends
  /// the browser back).
  static Future<void> Function()? beforeWebSignIn;

  /// Browser sign-in: Google's implicit flow, in this tab (popups are blocked
  /// or awkward in mobile browsers). Never returns: the app loads again when
  /// Google sends the browser back, and [finishWebSignIn] takes it from there.
  Future<bool> _signInWeb() async {
    if (!supported) {
      throw const CalendarException(
          'Google sign-in is not set up in this build (web client id missing).');
    }
    final state = _random(16);
    final url = _authEndpoint.replace(queryParameters: {
      'client_id': GoogleOAuthConfig.webClientId,
      'redirect_uri': webRedirectUri(),
      'response_type': 'token',
      'scope': GoogleOAuthConfig.scopes.where((s) => s != 'openid').join(' '),
      'state': state,
      'prompt': 'select_account',
    });
    await beforeWebSignIn?.call();
    return webAuthRedirect(
        url,
        jsonEncode({
          'state': state,
          'account': accountId,
          // An account signed in before only needs a new hour; one that never
          // was is being added.
          'adding': _email == null,
        }));
  }

  /// Finishes a browser sign-in with Google's [answer] (the redirect's
  /// fragment), which must carry [state]. False when access was denied.
  Future<bool> finishWebSignIn(String answer, String state) async {
    final q = Uri.splitQueryString(answer);
    if (q['error'] != null) {
      if (q['error'] == 'access_denied') return false;
      throw CalendarException('Google sign-in failed: ${q['error']}');
    }
    if (q['state'] != state || q['access_token'] == null) {
      throw const CalendarException('Google sign-in failed (state mismatch).');
    }
    _storeAccess({'access_token': q['access_token'], 'expires_in': int.tryParse(q['expires_in'] ?? '')});
    _calendars = null;
    try {
      final r = await _client.get(Uri.https('www.googleapis.com', '/oauth2/v3/userinfo'),
          headers: {'Authorization': 'Bearer $_accessToken'});
      _email = (jsonDecode(r.body) as Map)['email'] as String?;
    } catch (_) {}
    final p = await SharedPreferences.getInstance();
    await p.setString(_kWebToken, _accessToken!);
    await p.setInt(_kWebExpires, _expires!.millisecondsSinceEpoch);
    if (_email != null) await p.setString(_kEmail, _email!);
    return true;
  }

  /// Android / iOS: the system's secure browser (Custom Tab / ASWebAuthentication-
  /// Session) via AppAuth, redirecting back to the app by URL scheme.
  Future<bool> _signInPhone() async {
    final id = _activeClientId;
    // Android clients redirect to "<package name>:/"; iOS ones to the reversed id.
    final scheme = Platform.isAndroid
        ? 'org.nfa04.calendar'
        : 'com.googleusercontent.apps.${id.replaceAll('.apps.googleusercontent.com', '')}';
    try {
      final r = await FlutterAppAuth().authorizeAndExchangeCode(AuthorizationTokenRequest(
        id,
        '$scheme:/oauth2redirect',
        serviceConfiguration: AuthorizationServiceConfiguration(
            authorizationEndpoint: _authEndpoint.toString(),
            tokenEndpoint: _tokenEndpoint.toString()),
        scopes: GoogleOAuthConfig.scopes,
        promptValues: ['select_account', 'consent'],
        additionalParameters: {'access_type': 'offline'},
      ));
      final refresh = r.refreshToken;
      if (refresh == null) {
        throw const CalendarException(
            'Google did not return a long-lived sign-in. Remove the app under '
            'myaccount.google.com/permissions and try again.');
      }
      _refreshToken = refresh;
      _storeAccess({
        'access_token': r.accessToken,
        'expires_in': r.accessTokenExpirationDateTime?.difference(DateTime.now()).inSeconds,
      });
      _email = _emailFrom(r.idToken);
      _calendars = null;
      final p = await SharedPreferences.getInstance();
      await p.setString(_kRefresh, refresh);
      if (_email != null) await p.setString(_kEmail, _email!);
      return true;
    } on PlatformException catch (e) {
      // Returning from the browser without the redirect reaching the app also
      // lands here as "cancelled", so always say what AppAuth reported.
      throw CalendarException(
          'Google sign-in did not complete (${e.code}: ${e.message ?? e.details}).');
    }
  }

  static Future<void> _launch(Uri url) async {
    // On phones an in-app browser sheet keeps this app in the foreground (an
    // external browser would get it suspended, and the redirect would fail).
    final mobile = Platform.isIOS || Platform.isAndroid;
    // Some systems (e.g. GrapheneOS without a Custom Tabs provider) can't show
    // the in-app sheet, so fall back to any browser that handles the link.
    final modes = [
      if (mobile) LaunchMode.inAppBrowserView,
      LaunchMode.externalApplication,
      LaunchMode.platformDefault,
    ];
    for (final mode in modes) {
      try {
        if (await launchUrl(url, mode: mode)) return;
      } catch (_) {}
    }
    throw const CalendarException(
        'Could not open a browser. Install or enable one and try again.');
  }

  static String _random(int bytes) {
    final r = Random.secure();
    return base64UrlEncode([for (var i = 0; i < bytes; i++) r.nextInt(256)])
        .replaceAll('=', '');
  }

  /// Opens Google's sign-in in the browser. Returns false when cancelled or
  /// timed out; throws [CalendarException] for real failures.
  Future<bool> signIn() async {
    if (kIsWeb) return _signInWeb();
    if (!supported) {
      throw const CalendarException(
          'Google sign-in is not set up in this build (client id missing).');
    }
    if (_phone) return _signInPhone();
    await cancelSignIn();
    final server = _listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirect = 'http://127.0.0.1:${server.port}';
      final verifier = _random(48);
      final state = _random(16);
      final challenge =
          base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
      final url = _authEndpoint.replace(queryParameters: {
        'client_id': clientId,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': GoogleOAuthConfig.scopes.join(' '),
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'state': state,
        'access_type': 'offline',
        'prompt': 'select_account consent',
      });

      final result = Completer<Map<String, String>?>();
      server.listen((req) async {
        final q = req.uri.queryParameters;
        // Ignore stray requests such as /favicon.ico.
        if (!q.containsKey('code') && !q.containsKey('error')) {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        req.response
          ..headers.contentType = ContentType.html
          ..write('<!doctype html><meta charset="utf-8"><meta name="viewport" '
              'content="width=device-width,initial-scale=1"><body style="font:'
              '18px system-ui;text-align:center;margin-top:20vh">'
              '${q.containsKey('code') ? 'Signed in. You can close this window and go back to the app.' : 'Sign-in was cancelled. You can close this window.'}');
        await req.response.close();
        if (!result.isCompleted) result.complete(q);
      });

      await _openBrowser(url);
      final q = await result.future.timeout(signInTimeout, onTimeout: () => null);
      if (q == null) return false; // cancelled or timed out
      if (q['error'] != null) {
        if (q['error'] == 'access_denied') return false;
        throw CalendarException('Google sign-in failed: ${q['error']}');
      }
      if (q['state'] != state) {
        throw const CalendarException('Google sign-in failed (state mismatch).');
      }
      // Bring the app back to the front before talking to Google.
      if (!kIsWeb && (Platform.isIOS || Platform.isAndroid)) {
        try {
          await closeInAppWebView();
        } catch (_) {}
      }
      final tokens = await _tokenRequest({
        'grant_type': 'authorization_code',
        'code': q['code']!,
        'code_verifier': verifier,
        'redirect_uri': redirect,
      });
      final refresh = tokens['refresh_token'] as String?;
      if (refresh == null) {
        throw const CalendarException(
            'Google did not return a long-lived sign-in. Remove the app under '
            'myaccount.google.com/permissions and try again.');
      }
      _refreshToken = refresh;
      _storeAccess(tokens);
      _email = _emailFrom(tokens['id_token'] as String?);
      _calendars = null;
      final p = await SharedPreferences.getInstance();
      await p.setString(_kRefresh, refresh);
      if (_email != null) await p.setString(_kEmail, _email!);
      return true;
    } finally {
      if (identical(_listener, server)) _listener = null;
      await server.close(force: true);
      // The in-app browser sheet stays open on phones unless we close it.
      if (!kIsWeb && (Platform.isIOS || Platform.isAndroid)) {
        try {
          await closeInAppWebView();
        } catch (_) {}
      }
    }
  }

  /// Aborts a sign-in in progress (the user dismissed the browser sheet).
  Future<void> cancelSignIn() async {
    final l = _listener;
    _listener = null;
    await l?.close(force: true);
  }

  Future<void> signOut() async {
    final token = kIsWeb ? _accessToken : _refreshToken;
    _refreshToken = _accessToken = _email = _expires = null;
    _calendars = null;
    final p = await SharedPreferences.getInstance();
    await p.remove(_kRefresh);
    await p.remove(_kEmail);
    await p.remove(_kWebToken);
    await p.remove(_kWebExpires);
    if (token != null) {
      // Revoke so the app also disappears from the account's permissions.
      try {
        await _client.post(Uri.https('oauth2.googleapis.com', '/revoke'),
            body: {'token': token});
      } catch (_) {}
    }
  }

  static String? _emailFrom(String? idToken) {
    try {
      final payload = idToken!.split('.')[1];
      final json = utf8.decode(base64Url.decode(base64Url.normalize(payload)));
      return (jsonDecode(json) as Map)['email'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// POSTs to Google's token endpoint; throws on failure, with `invalid_grant`
  /// (revoked, or unused for six months) signing out first.
  Future<Map<String, dynamic>> _tokenRequest(Map<String, String> params) async {
    http.Response? response;
    Object? failure;
    // Retry: right after the in-app browser sheet closes, Android may still
    // treat the app as backgrounded and block its network for a few seconds.
    for (var attempt = 0; attempt < 5 && response == null; attempt++) {
      if (attempt > 0) await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
      try {
        // A connection left hanging (after the computer slept, say) must
        // not hold up every request waiting for this token.
        response = await _client.post(_tokenEndpoint, body: {
          'client_id': _activeClientId,
          if (!_phone) 'client_secret': clientSecret,
          ...params,
        }).timeout(requestTimeout);
      } on TimeoutException catch (e) {
        failure = e;
        break; // another wait of the same length won't help
      } catch (e) {
        failure = e;
      }
    }
    if (response == null) {
      throw CalendarException(
          failure is TimeoutException
              ? tr('Google did not answer in time. Showing the events saved on this device.')
              : 'Could not reach Google (${describeFailure(failure!)})',
          offline: true,
          noConnection: isNoConnection(failure));
    }
    final res = response;
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      // Not Google's answer (a Wi-Fi login page, or Google having trouble).
      throw CalendarException(
          tr('Google sign-in did not answer as expected (error {status}).',
              {'status': res.statusCode}),
          offline: true);
    }
    if (res.statusCode == 200) return json;
    // Google busy: the sign-in is fine, try again later.
    if (res.statusCode == 429 || res.statusCode >= 500) {
      throw CalendarException(
          tr('Google sign-in did not answer as expected (error {status}).',
              {'status': res.statusCode}),
          offline: true);
    }
    if (json['error'] == 'invalid_grant' && params['grant_type'] == 'refresh_token') {
      await signOut();
      throw CalendarException(
          tr('Google access has expired ({error}). Sign in again in Settings.',
              {'error': json['error_description'] ?? 'invalid_grant'}));
    }
    throw CalendarException(
        tr('Google sign-in failed: {error}',
            {'error': json['error_description'] ?? json['error'] ?? res.statusCode}));
  }

  void _storeAccess(Map<String, dynamic> tokens) {
    _accessToken = tokens['access_token'] as String?;
    _expires = DateTime.now().add(Duration(seconds: (tokens['expires_in'] as num?)?.toInt() ?? 3000));
  }

  Future<String> _token() async {
    final cached = _accessToken;
    if (cached != null &&
        _expires != null &&
        _expires!.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
      return cached;
    }
    if (kIsWeb) {
      _accessToken = null;
      throw CalendarException(
          tr('Google access has expired. Sign in again in Settings.'));
    }
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh() async {
    final refresh = _refreshToken;
    if (refresh == null) {
      throw const CalendarException('Not signed in to Google.');
    }
    final tokens =
        await _tokenRequest({'grant_type': 'refresh_token', 'refresh_token': refresh});
    _storeAccess(tokens);
    return _accessToken!;
  }

  // --- CalendarProvider ------------------------------------------------------

  @override
  bool get isAvailable => signedIn;
  @override
  bool get canWriteAttendees => true;
  @override
  Future<bool> hasAccess() async => signedIn;
  @override
  Future<bool> requestAccess() async {
    if (needsSignIn) {
      try {
        await signIn();
      } catch (e) {
        lastError = e is CalendarException ? e.message : '$e';
      }
    }
    return signedIn;
  }

  @override
  bool get canCreateCalendars => signedIn;

  @override
  Future<String> createCalendar({required String name, String? colorHex}) async {
    final json = await _send('POST', '/calendars', body: {'summary': name});
    final id = json['id'] as String;
    _calendars = null;
    if (colorHex != null) {
      // The colour belongs to the account's list entry, not the calendar.
      try {
        await _send('PATCH', '/users/me/calendarList/${Uri.encodeComponent(id)}',
            query: {'colorRgbFormat': 'true'},
            body: {'backgroundColor': colorHex, 'foregroundColor': '#000000'});
      } on CalendarException catch (e) {
        debugPrint('Calendar colour not set: ${e.message}');
      }
    }
    return '$idPrefix$id';
  }

  @override
  Future<List<CalendarInfo>> listCalendars() async {
    final cached = _calendars;
    if (cached != null &&
        DateTime.now().difference(_calendarsAt!) < const Duration(minutes: 10)) {
      return cached;
    }
    final out = <CalendarInfo>[];
    String? page;
    do {
      final json = await _send('GET', '/users/me/calendarList',
          query: {'minAccessRole': 'reader', 'pageToken': ?page});
      for (final c in (json['items'] as List? ?? const [])) {
        final m = c as Map<String, dynamic>;
        if (m['deleted'] == true) continue;
        if (m['summary'] == dataCalendarName) continue; // the notebook's storage
        final role = m['accessRole'] as String? ?? 'reader';
        out.add(CalendarInfo(
          id: '$idPrefix${m['id']}',
          name: (m['summaryOverride'] ?? m['summary'] ?? m['id']) as String,
          colorHex: m['backgroundColor'] as String?,
          accountName: _email,
          readOnly: role == 'reader' || role == 'freeBusyReader',
          defaultReminders: popupReminders(m['defaultReminders']),
        ));
      }
      page = json['nextPageToken'] as String?;
    } while (page != null);
    _calendars = out;
    _calendarsAt = DateTime.now();
    return out;
  }

  @override
  Future<List<CalendarEvent>> listEvents(DateTime start, DateTime end) async {
    final calendars = await listCalendars();
    final results = await Future.wait([
      for (final c in calendars)
        _eventsIn(c, start, end).then<Object>((l) => l, onError: (Object e) => e),
    ]);
    // One broken calendar (a shared one that was removed, say) must not hide
    // the others; but it must not pass for an empty one either, or its
    // events would vanish without a word (and the saved copy with them).
    final events = <CalendarEvent>[];
    final failed = <CalendarInfo>[];
    final problems = <CalendarException>[];
    for (var i = 0; i < calendars.length; i++) {
      final r = results[i];
      if (r is List<CalendarEvent>) {
        events.addAll(r);
      } else {
        debugPrint('Google: could not read ${calendars[i].name}: $r');
        failed.add(calendars[i]);
        problems.add(r is CalendarException ? r : CalendarException('$r'));
      }
    }
    if (failed.isEmpty) return events;
    final first = problems.first;
    throw PartialReadException(
      failed.length == calendars.length
          ? first.message
          : tr('Could not read the calendar "{name}": {error}',
              {'name': failed.map((c) => c.name).join(', '), 'error': first.message}),
      events: events,
      failedCalendars: {for (final c in failed) c.id},
      offline: problems.every((p) => p.offline),
      noConnection: problems.every((p) => p.noConnection),
    );
  }

  Future<List<CalendarEvent>> _eventsIn(
      CalendarInfo cal, DateTime start, DateTime end) async {
    final out = <CalendarEvent>[];
    String? page;
    do {
      final json = await _send('GET', '/calendars/${_enc(cal.id)}/events', query: {
        'timeMin': start.toUtc().toIso8601String(),
        'timeMax': end.toUtc().toIso8601String(),
        // Repeating events come as one entry per occurrence.
        'singleEvents': 'true',
        'maxResults': '250',
        'pageToken': ?page,
      });
      for (final e in (json['items'] as List? ?? const [])) {
        // One event in a shape we don't expect skips that event, not the
        // whole calendar.
        try {
          final ev = parseEvent(e as Map<String, dynamic>, cal.id);
          if (ev != null) out.add(ev);
        } catch (err) {
          debugPrint('Google: skipped an event in ${cal.name}: $err');
        }
      }
      page = json['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  /// Google's event JSON to our model; null for cancelled or undated events.
  @visibleForTesting
  static CalendarEvent? parseEvent(Map<String, dynamic> m, String calendarId) {
    if (m['status'] == 'cancelled') return null;
    final s = m['start'] as Map<String, dynamic>?;
    final e = m['end'] as Map<String, dynamic>?;
    if (s == null || e == null) return null;
    final allDay = s['date'] != null;
    DateTime? when(Map<String, dynamic> x) {
      final v = (x['dateTime'] ?? x['date']) as String?;
      if (v == null) return null;
      // A bare date parses as local midnight; a dateTime carries its offset.
      final d = DateTime.parse(v);
      return allDay ? d : d.toLocal();
    }

    final start = when(s), end = when(e);
    if (start == null || end == null) return null;
    return CalendarEvent(
      id: m['id'] as String,
      calendarId: calendarId,
      title: (m['summary'] as String?) ?? '',
      start: start,
      end: end,
      isAllDay: allDay,
      description: m['description'] as String?,
      location: m['location'] as String?,
      attendees: [
        for (final a in (m['attendees'] as List? ?? const []))
          if ((a as Map)['email'] != null && a['self'] != true && a['resource'] != true)
            Attendee(email: a['email'] as String, name: a['displayName'] as String?),
      ],
      extras: EventExtras(
        reminders: _reminders(m['reminders']),
        repeat: ruleOf(m['recurrence']),
        busy: m['transparency'] != 'transparent',
        url: (m['source'] as Map?)?['url'] as String?,
      ),
      recurring: m['recurringEventId'] != null || m['recurrence'] != null,
    );
  }

  /// Reminders Google shows as pop-ups; null when the calendar's default
  /// ones apply.
  static List<Duration>? _reminders(Object? r) {
    if (r is! Map || r['useDefault'] == true) return null;
    return [
      for (final o in (r['overrides'] as List? ?? const []))
        Duration(minutes: ((o as Map)['minutes'] as num? ?? 0).toInt()),
    ]..sort();
  }

  /// A calendar's default reminders that Google shows as pop-ups (not the
  /// emails).
  @visibleForTesting
  static List<Duration> popupReminders(Object? list) => [
        for (final o in (list is List ? list : const []))
          if (o is Map && (o['method'] ?? 'popup') == 'popup')
            Duration(minutes: (o['minutes'] as num? ?? 0).toInt()),
      ]..sort();

  /// The RRULE of a `recurrence` list, without "RRULE:".
  @visibleForTesting
  static String? ruleOf(Object? recurrence) {
    if (recurrence is! List) return null;
    for (final l in recurrence) {
      if (l is String && l.toUpperCase().startsWith('RRULE:')) return l.substring(6);
    }
    return null;
  }

  /// The fields of [extras] in Google's event JSON; null fields are left out
  /// (or, for an empty link, cleared).
  @visibleForTesting
  static Map<String, Object?> extrasFields(EventExtras extras) => {
        if (extras.reminders != null)
          'reminders': {
            'useDefault': false,
            'overrides': [
              for (final d in extras.reminders!) {'method': 'popup', 'minutes': d.inMinutes},
            ],
          },
        if (extras.busy != null) 'transparency': extras.busy! ? 'opaque' : 'transparent',
        if (extras.url != null)
          'source': extras.url!.isEmpty ? null : {'title': extras.url, 'url': extras.url},
      };

  /// The account's time zone, which Google needs to repeat a timed event.
  String? _timeZone;

  Future<String> _zone() async => _timeZone ??=
      (await _send('GET', '/users/me/settings/timezone'))['value'] as String? ?? 'UTC';

  /// [fields] (from [timeFields]) with the time zone repeats are worked out
  /// in; dates need none.
  Future<Map<String, Object?>> _zoned(Map<String, Object?> fields) async {
    final s = fields['start'] as Map<String, Object?>;
    if (s['dateTime'] == null) return fields;
    final zone = await _zone();
    return {
      'start': {...s, 'timeZone': zone},
      'end': {...fields['end'] as Map<String, Object?>, 'timeZone': zone},
    };
  }

  @override
  Future<CalendarEvent> loadDetails(CalendarEvent event) async {
    final path = '/calendars/${_enc(event.calendarId)}/events/';
    final m = await _send('GET', '$path${Uri.encodeComponent(event.id)}');
    var e = parseEvent(m, event.calendarId) ?? event;
    // An occurrence of a repeating event: the rule is on the series.
    final series = m['recurringEventId'] as String?;
    if (series != null) {
      final master = await _send('GET', '$path${Uri.encodeComponent(series)}');
      final rule = ruleOf(master['recurrence']);
      e = e.copyWith(
          extras: EventExtras(
              reminders: e.extras.reminders,
              repeat: rule,
              busy: e.extras.busy,
              url: e.extras.url));
    }
    return e;
  }

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// `start` and `end` objects. The unused one of date/dateTime is nulled so a
  /// PATCH can turn a timed event into an all-day one and back.
  @visibleForTesting
  static Map<String, Object?> timeFields(DateTime start, DateTime end, bool allDay) =>
      allDay
          ? {
              'start': {'date': _date(start), 'dateTime': null},
              'end': {'date': _date(end), 'dateTime': null},
            }
          : {
              'start': {'dateTime': start.toUtc().toIso8601String(), 'date': null},
              'end': {'dateTime': end.toUtc().toIso8601String(), 'date': null},
            };

  static List<Map<String, String>> _attendees(List<Attendee> list) => [
        for (final a in list)
          {'email': a.email, if (a.name != null) 'displayName': a.name!},
      ];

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
    EventExtras extras = const EventExtras(),
  }) async {
    final cal = calendarId ?? await _defaultCalendar();
    final json = await _send('POST', '/calendars/${_enc(cal)}/events',
        body: {
          'summary': title,
          if (description != null && description.isNotEmpty) 'description': description,
          if (location != null && location.isNotEmpty) 'location': location,
          if (attendees.isNotEmpty) 'attendees': _attendees(attendees),
          ...extrasFields(extras),
          if (extras.repeat != null && extras.repeat!.isNotEmpty) ...{
            'recurrence': ['RRULE:${extras.repeat}'],
            ...await _zoned(timeFields(start, end, isAllDay)),
          } else
            ...timeFields(start, end, isAllDay),
        },
        // Invitations go out to the guests, like in Google's own app.
        query: {if (attendees.isNotEmpty) 'sendUpdates': 'all'});
    _calendars = null;
    return json['id'] as String;
  }

  @override
  Future<void> updateEvent(
    CalendarEvent event, {
    String? title,
    DateTime? start,
    DateTime? end,
    bool? isAllDay,
    String? description,
    String? location,
    List<Attendee>? attendees,
    EventExtras? extras,
  }) async {
    final timeChanged = start != null || end != null || isAllDay != null;
    final path = '/calendars/${_enc(event.calendarId)}/events/';
    final here = '$path${Uri.encodeComponent(event.id)}';
    final repeat = extras?.repeat;
    // A new repeat rule, for whichever event holds it.
    Map<String, Object?>? recurrence;
    if (repeat != null) {
      // The rule belongs to the series: change it there (or on this event,
      // when it doesn't repeat yet).
      final m = await _send('GET', here);
      final series = m['recurringEventId'] as String?;
      final t = series == null ? m : await _send('GET', '$path${Uri.encodeComponent(series)}');
      if (repeat.isNotEmpty || t['recurrence'] != null) {
        recurrence = {'recurrence': repeat.isEmpty ? <String>[] : ['RRULE:$repeat']};
        // A timed series needs its time zone.
        final s = t['start'] as Map<String, dynamic>, e = t['end'] as Map<String, dynamic>;
        if (repeat.isNotEmpty && s['dateTime'] != null && (series != null || !timeChanged)) {
          recurrence['start'] = {...s, 'timeZone': s['timeZone'] ?? await _zone()};
          recurrence['end'] = {...e, 'timeZone': e['timeZone'] ?? await _zone()};
        }
      }
      if (series != null) {
        if (recurrence != null) {
          await _send('PATCH', '$path${Uri.encodeComponent(series)}', body: recurrence);
        }
        // Ending the repeat leaves only the first occurrence; this one is gone.
        if (repeat.isEmpty) return;
        recurrence = null;
      }
    }
    var times = timeChanged
        ? timeFields(start ?? event.start, end ?? event.end, isAllDay ?? event.isAllDay)
        : const <String, Object?>{};
    if (timeChanged && repeat != null && repeat.isNotEmpty) times = await _zoned(times);
    await _send('PATCH', here,
        body: {
          'summary': ?title,
          // null removes a field in a PATCH
          if (description != null) 'description': description.isEmpty ? null : description,
          if (location != null) 'location': location.isEmpty ? null : location,
          if (attendees != null) 'attendees': _attendees(attendees),
          if (extras != null) ...extrasFields(extras),
          ...?recurrence,
          ...times,
        },
        query: {if (attendees != null) 'sendUpdates': 'all'});
  }

  @override
  Future<void> deleteEvent(CalendarEvent event) => _send('DELETE',
      '/calendars/${_enc(event.calendarId)}/events/${Uri.encodeComponent(event.id)}');

  /// Google's id without our prefix, URL-safe (ids contain `@` and `#`).
  String _enc(String id) =>
      Uri.encodeComponent(id.startsWith(idPrefix) ? id.substring(idPrefix.length) : id);

  Future<String> _defaultCalendar() async {
    final cals = await listCalendars();
    final writable = cals.where((c) => !c.readOnly);
    if (writable.isEmpty) {
      throw const CalendarException('No Google calendar you can add events to.');
    }
    // The primary calendar's id is the account's email address.
    return writable
        .firstWhere((c) => c.id == '$idPrefix$_email', orElse: () => writable.first)
        .id;
  }

  // --- HTTP ------------------------------------------------------------------

  /// The last API error, so settings can say why calendars are missing.
  String? lastError;

  Future<Map<String, dynamic>> _send(String method, String path,
      {Map<String, String>? query, Map<String, Object?>? body}) async {
    try {
      final r = await _sendOnce(method, path, query: query, body: body);
      lastError = null;
      return r;
    } on CalendarException catch (e) {
      lastError = e.message;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _sendOnce(String method, String path,
      {Map<String, String>? query, Map<String, Object?>? body}) async {
    final r = await api(method, path, query: query, body: body);
    if (r.status >= 200 && r.status < 300) return r.json;
    // Rate limited or Google having trouble: try again later, don't give up
    // on the change.
    throw CalendarException(r.error,
        offline: r.status == 429 || r.status == 408 || r.status >= 500);
  }

  /// One API call; any HTTP status comes back as a result (only network and
  /// sign-in problems throw). Used by the notebook sync, which needs to tell
  /// 404 and 409 apart.
  Future<({int status, Map<String, dynamic> json, String error})> api(
      String method, String path,
      {Map<String, String>? query, Map<String, Object?>? body, Uri? base}) async {
    final root = base ?? _api;
    final uri = root.replace(
        path: '${root.path}$path', queryParameters: query?.isEmpty ?? true ? null : query);
    var retried = false;
    for (var attempt = 0;; attempt++) {
      final req = http.Request(method, uri)
        ..headers['Authorization'] = 'Bearer ${await _token()}';
      if (body != null) {
        req.headers['Content-Type'] = 'application/json';
        req.body = jsonEncode(body);
      }
      final http.Response res;
      try {
        // The whole answer, body included: a connection that stalls halfway
        // (after the computer slept, say) must not leave the read hanging.
        res = await _client
            .send(req)
            .then(http.Response.fromStream)
            .timeout(requestTimeout);
      } on TimeoutException {
        throw CalendarException(
            tr('Google Calendar did not answer in time. Showing the events saved on this device.'),
            offline: true);
      } catch (e) {
        // A kept-alive connection the network dropped meanwhile (the
        // computer slept) fails at once; a fresh one usually works. Only
        // reads: a write may have arrived before the answer was lost.
        if (method == 'GET' && !retried && !isNoConnection(e)) {
          retried = true;
          attempt--;
          continue;
        }
        throw CalendarException(
            'Could not reach Google Calendar (${describeFailure(e)})',
            offline: true,
            noConnection: isNoConnection(e));
      }
      if (res.statusCode == 401 && attempt == 0) {
        _accessToken = null; // expired early: refresh once and retry
        continue;
      }
      var json = const <String, dynamic>{};
      if (res.statusCode >= 200 && res.statusCode < 300 && res.body.isNotEmpty) {
        try {
          json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        } on FormatException {
          // Not Google's answer: a Wi-Fi login page, say. Not a refusal.
          throw const CalendarException(
              'Could not reach Google Calendar (unexpected answer)',
              offline: true);
        }
      }
      return (status: res.statusCode, json: json, error: _error(res));
    }
  }

  static String _error(http.Response res) {
    try {
      final e = (jsonDecode(res.body) as Map)['error'] as Map;
      return 'Google Calendar: ${e['message']} (${res.statusCode})';
    } catch (_) {
      return 'Google Calendar error ${res.statusCode}';
    }
  }
}
