/// Browser-only helpers for Google sign-in; unused off the web.
String webRedirectUri() => throw UnsupportedError('web only');

Future<Never> webAuthRedirect(Uri url, String pending) =>
    throw UnsupportedError('web only');

(String? pending, String answer)? takeWebAuthReturn() => null;
