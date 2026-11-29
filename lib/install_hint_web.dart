import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

/// Whether this is a browser tab on an iPhone or iPad, as opposed to the app
/// installed on the home screen (which Safari reports as "standalone").
bool get isIosBrowserTab {
  if (defaultTargetPlatform != TargetPlatform.iOS) return false;
  final nav = web.window.navigator as JSObject;
  final standalone = nav.getProperty<JSBoolean?>('standalone'.toJS)?.toDart ?? false;
  final displayMode = web.window.matchMedia('(display-mode: standalone)').matches;
  return !(standalone || displayMode);
}

const _dismissedKey = 'install_hint_dismissed';

/// Whether "continue in the browser" was chosen in this tab already. Kept
/// while the tab is open, so the hint isn't shown again each time the app
/// loads in it (coming back from Google's sign-in, say).
bool get installHintDismissed {
  try {
    return web.window.sessionStorage.getItem(_dismissedKey) != null;
  } catch (_) {
    return false;
  }
}

void dismissInstallHint() {
  try {
    web.window.sessionStorage.setItem(_dismissedKey, '1');
  } catch (_) {}
}
