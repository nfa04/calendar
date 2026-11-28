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
