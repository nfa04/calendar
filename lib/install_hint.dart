// ignore_for_file: prefer_initializing_formals
import 'package:flutter/material.dart';

import 'install_hint_stub.dart'
    if (dart.library.js_interop) 'install_hint_web.dart';
import 'l10n.dart';

/// On an iPhone or iPad in Safari the app is shown to be installed on the
/// home screen first: a tab keeps its notes apart from the installed app, and
/// Safari may clear a tab's data. Everywhere else, [child] straight away.
class InstallHintGate extends StatefulWidget {
  const InstallHintGate({super.key, required this.child, bool? browserTab})
      : _browserTab = browserTab;

  final Widget child;

  /// For tests; null asks the browser.
  final bool? _browserTab;

  @override
  State<InstallHintGate> createState() => _InstallHintGateState();
}

class _InstallHintGateState extends State<InstallHintGate> {
  late bool _show =
      widget._browserTab ?? (isIosBrowserTab && !installHintDismissed);

  @override
  Widget build(BuildContext context) {
    if (!_show) return widget.child;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    Widget step(int n, String text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(
                radius: 13,
                backgroundColor: scheme.primaryContainer,
                child: Text('$n', style: t.labelLarge)),
            const SizedBox(width: 14),
            Expanded(child: Text(text, style: t.bodyLarge?.copyWith(height: 1.4))),
          ]),
        );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.ios_share, size: 48, color: scheme.primary),
                  const SizedBox(height: 20),
                  Text(tr('First, add this web app to your home screen'),
                      textAlign: TextAlign.center, style: t.headlineSmall),
                  const SizedBox(height: 12),
                  Text(
                      tr('This is a web app, not an App Store app. Added to your home '
                          'screen it opens full screen like an app, and your notes '
                          'stay safe. In a browser tab they can be lost.'),
                      textAlign: TextAlign.center,
                      style: t.bodyLarge?.copyWith(
                          height: 1.4, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 20),
                  step(1, tr('Tap the Share button, the square with an arrow, in Safari.')),
                  step(2, tr('Scroll down and tap “Add to Home Screen”.')),
                  step(3, tr('Tap “Add”, then open it from its icon.')),
                  const SizedBox(height: 20),
                  TextButton(
                    onPressed: () {
                      dismissInstallHint();
                      setState(() => _show = false);
                    },
                    child: Text(tr('Continue in the browser anyway')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
