import 'dart:async';

import 'package:web/web.dart' as web;

/// Where Google sends the popup back to: the tiny `oauth.html` next to the app.
/// Register this exact address in the OAuth client (docs/google-calendar.md).
String webRedirectUri() =>
    Uri.parse(web.document.baseURI).resolve('oauth.html').toString();

/// Opens [url] in a popup and returns the fragment (or query) Google redirected
/// to, or null when the popup was closed. Must be called straight from a tap,
/// or the browser blocks the popup.
Future<String?> webAuthPopup(Uri url) async {
  final popup = web.window.open(url.toString(), 'google_signin',
      'popup,width=500,height=680');
  if (popup == null) {
    throw StateError('The browser blocked the sign-in window. Allow pop-ups for this site.');
  }
  final redirect = webRedirectUri();
  final done = Completer<String?>();
  final deadline = DateTime.now().add(const Duration(minutes: 5));
  Timer.periodic(const Duration(milliseconds: 250), (t) {
    void finish(String? v) {
      t.cancel();
      if (!done.isCompleted) done.complete(v);
    }

    if (popup.closed || DateTime.now().isAfter(deadline)) {
      if (!popup.closed) popup.close();
      return finish(null);
    }
    try {
      final href = popup.location.href; // throws while on google.com
      if (href.startsWith(redirect)) {
        popup.close();
        final u = Uri.parse(href);
        finish(u.fragment.isNotEmpty ? u.fragment : u.query);
      }
    } catch (_) {}
  });
  return done.future;
}
