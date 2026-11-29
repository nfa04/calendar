import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Whether the browser's language and region write times with 24 hours
/// (14:30) rather than 12 (2:30 PM), as its `Intl` formatting does; null if
/// it can't say. A browser doesn't pass on the device's own 24-hour switch,
/// so Flutter's `alwaysUse24HourFormat` is always false there.
bool? browserUses24h() {
  try {
    final intl = globalContext.getProperty<JSObject>('Intl'.toJS);
    final format = intl.getProperty<JSFunction>('DateTimeFormat'.toJS);
    final options = JSObject()..setProperty('hour'.toJS, 'numeric'.toJS);
    final formatter = format.callAsConstructor<JSObject>(JSArray(), options);
    final resolved = formatter.callMethod<JSObject>('resolvedOptions'.toJS);
    final cycle = resolved.getProperty<JSString?>('hourCycle'.toJS)?.toDart;
    if (cycle != null) return cycle == 'h23' || cycle == 'h24';
    final hour12 = resolved.getProperty<JSBoolean?>('hour12'.toJS)?.toDart;
    return hour12 == null ? null : !hour12;
  } catch (_) {
    return null;
  }
}
