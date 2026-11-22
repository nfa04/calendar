/// Browser-only helpers for the Google sign-in popup; unused off the web.
String webRedirectUri() => throw UnsupportedError('web only');

Future<String?> webAuthPopup(Uri url) => throw UnsupportedError('web only');
