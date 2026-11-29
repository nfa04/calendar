/// Whether this is a browser tab on an iPhone or iPad (not installed on the
/// home screen); always false off the web.
bool get isIosBrowserTab => false;

/// Whether the hint was dismissed in this browser tab already.
bool get installHintDismissed => false;

void dismissInstallHint() {}
