import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Where Google sends the browser back to: the tiny `oauth.html` next to the
/// app, which hands the answer over and returns to the app.
/// Register this exact address in the OAuth client (docs/google-calendar.md).
String webRedirectUri() =>
    Uri.parse(web.document.baseURI).resolve('oauth.html').toString();

// In localStorage, not sessionStorage: with cross-origin isolation on (see
// web/.htaccess) the browser moves the tab to a fresh context on the way to
// Google and back, and Firefox doesn't take the tab's sessionStorage along.
// The answer's key must match web/oauth.html.
const _pendingKey = 'google_signin_pending';
const _pendingAtKey = 'google_signin_pending_at';
const _answerKey = 'google_signin_answer';

/// How long a sign-in left for may take to come back.
const _pendingFor = Duration(minutes: 30);

/// Leaves the app for Google's sign-in at [url], in this tab. [pending] is
/// what the app needs to finish once Google sends the browser back
/// ([takeWebAuthReturn]). Never completes: the page goes away.
Future<Never> webAuthRedirect(Uri url, String pending) {
  final store = web.window.localStorage;
  store.setItem(_pendingKey, pending);
  store.setItem(_pendingAtKey, '${DateTime.now().millisecondsSinceEpoch}');
  store.removeItem(_answerKey);
  // Back from Google without signing in, the browser may show this page as
  // it was left (mid sign-in) rather than load it again: load it again.
  web.window.addEventListener(
      'pageshow',
      ((web.PageTransitionEvent e) {
        if (e.persisted) web.window.location.reload();
      }).toJS);
  web.window.location.assign(url.toString());
  return Completer<Never>().future;
}

/// Google's answer (the redirect's fragment or query) once the browser has
/// come back, and the sign-in left for (null if it was lost or is too old).
/// Taken: null the next time. Null while no answer has come (the trip was
/// abandoned, or is still under way in another tab).
(String? pending, String answer)? takeWebAuthReturn() {
  final store = web.window.localStorage;
  final answer = store.getItem(_answerKey);
  final at = int.tryParse(store.getItem(_pendingAtKey) ?? '');
  var pending = store.getItem(_pendingKey);
  final stale = at == null ||
      DateTime.now()
          .isAfter(DateTime.fromMillisecondsSinceEpoch(at).add(_pendingFor));
  if (stale) pending = null;
  if (answer == null && !stale) return null; // leave it for its answer
  store.removeItem(_pendingKey);
  store.removeItem(_pendingAtKey);
  store.removeItem(_answerKey);
  if (answer == null) return null;
  return (pending, answer);
}
