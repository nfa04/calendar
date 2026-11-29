import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_setup.dart';
import 'calendar/accounts.dart';
import 'calendar/calendar_service.dart';
import 'l10n.dart';

/// The welcome shown on the very first launch: what the notebook is, then
/// where the events should come from.
class Onboarding {
  Onboarding._();

  static const _key = 'onboarding_done';

  /// Whether to show the welcome. Not for someone who already has an
  /// account (they were here before it existed): that counts as seen.
  static Future<bool> needed() async {
    final p = await SharedPreferences.getInstance();
    if (p.getBool(_key) ?? false) return false;
    if (CalendarAccounts.instance.set.isNotEmpty) {
      await p.setBool(_key, true);
      return false;
    }
    return true;
  }

  static Future<void> finish() async =>
      (await SharedPreferences.getInstance()).setBool(_key, true);
}

/// Shows the welcome first when [show], then [child] once it is done.
class OnboardingGate extends StatefulWidget {
  const OnboardingGate(
      {super.key, required this.show, required this.child, this.problem});

  final bool show;
  final Widget child;

  /// What went wrong connecting a calendar before the app loaded again (a
  /// Google sign-in in the browser): the welcome opens where that was tried,
  /// saying so.
  final String? problem;

  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

class _OnboardingGateState extends State<OnboardingGate> {
  late bool _show = widget.show;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 400),
      child: _show
          ? OnboardingScreen(
              key: const ValueKey('onboarding'),
              problem: widget.problem,
              onDone: () {
                Onboarding.finish();
                setState(() => _show = false);
              })
          : KeyedSubtree(key: const ValueKey('app'), child: widget.child),
    );
  }
}

const _pink = Color(0xFFF8C8D4);
const _blue = Color(0xFFC6E2F7);

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, required this.onDone, this.problem});

  final VoidCallback onDone;

  /// Shown on the last page, which the welcome then opens on.
  final String? problem;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const _pages = 3;
  late int _page = widget.problem == null ? 0 : _pages - 1;
  late final _controller = PageController(initialPage: _page);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _go(int page) => _controller.animateToPage(page,
      duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);

  @override
  Widget build(BuildContext context) {
    final last = _page == _pages - 1;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    // Keeps its room on the last page so nothing jumps.
                    child: Opacity(
                      opacity: last ? 0 : 1,
                      child: TextButton(
                          onPressed: last ? null : () => _go(_pages - 1),
                          child: Text(tr('Skip'))),
                    ),
                  ),
                ),
                Expanded(
                  child: PageView(
                    controller: _controller,
                    onPageChanged: (i) => setState(() => _page = i),
                    children: [
                      _Slide(
                        art: const _NotebookArt(),
                        title: tr('Your calendar, your way'),
                        text: tr('Keep your events, notes and photos together. '
                            'Type, write or draw. It\'s up to you.'),
                      ),
                      _Slide(
                        art: const _PagesArt(),
                        title: tr('Turn the pages'),
                        text: tr('Swipe sideways to turn the page. Pinch to '
                            'zoom out from the week to the month and the '
                            'year, and back in.'),
                      ),
                      _ConnectSlide(
                          onDone: widget.onDone, problem: widget.problem),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(children: [
                          for (var i = 0; i < _pages; i++) _Dot(active: i == _page),
                        ]),
                      ),
                      if (!last)
                        FilledButton(
                            onPressed: () => _go(_page + 1),
                            child: Text(tr('Next'))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.active});
  final bool active;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      margin: const EdgeInsets.only(right: 8),
      width: active ? 22 : 8,
      height: 8,
      decoration: BoxDecoration(
        color: active
            ? Theme.of(context).colorScheme.onSurface
            : Theme.of(context).colorScheme.outlineVariant,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}

class _Slide extends StatelessWidget {
  const _Slide({required this.art, required this.title, required this.text});

  final Widget art;
  final String title, text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                art,
                const SizedBox(height: 32),
                Text(title,
                    textAlign: TextAlign.center, style: t.headlineSmall),
                const SizedBox(height: 12),
                Text(text,
                    textAlign: TextAlign.center,
                    style: t.bodyLarge?.copyWith(
                        height: 1.4,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The app's icon, drawn: a pink-topped page on a tilted blue one.
class _NotebookArt extends StatelessWidget {
  const _NotebookArt();

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final paper = Theme.of(context).scaffoldBackgroundColor;
    return SizedBox(
      width: 180,
      height: 200,
      child: Stack(alignment: Alignment.center, children: [
        Transform.rotate(
            angle: 0.12,
            child: _page(_blue, null, width: 150, height: 170)),
        Transform.rotate(
            angle: -0.07,
            child: _page(paper, ink, width: 150, height: 170, header: _pink)),
      ]),
    );
  }

  Widget _page(Color color, Color? outline,
      {required double width, required double height, Color? header}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(18),
        border: outline == null ? null : Border.all(color: outline, width: 2.5),
      ),
      child: header == null
          ? null
          : Column(children: [
              Container(
                height: 46,
                decoration: BoxDecoration(
                  color: header,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(15)),
                  border: Border(bottom: BorderSide(color: outline!, width: 2.5)),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: GridView.count(
                    crossAxisCount: 5,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      for (var i = 0; i < 20; i++)
                        Center(
                            child: Container(
                                width: 5,
                                height: 5,
                                decoration: BoxDecoration(
                                    color: outline, shape: BoxShape.circle))),
                    ],
                  ),
                ),
              ),
            ]),
    );
  }
}

/// Three pages fanned out, for turning them.
class _PagesArt extends StatelessWidget {
  const _PagesArt();

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final paper = Theme.of(context).scaffoldBackgroundColor;
    Widget page(double angle, Offset shift, Color color) => Transform.translate(
          offset: shift,
          child: Transform.rotate(
            angle: angle,
            alignment: Alignment.bottomLeft,
            child: Container(
              width: 120,
              height: 160,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: ink, width: 2.5),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < 4; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: Container(
                            height: 2.5,
                            width: i == 3 ? 40 : double.infinity,
                            color: ink.withValues(alpha: 0.35)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
    return SizedBox(
      width: 220,
      height: 200,
      child: Stack(alignment: Alignment.center, children: [
        page(-0.28, const Offset(-36, 10), _blue),
        page(-0.14, const Offset(-18, 4), _pink),
        page(0, const Offset(0, 0), paper),
      ]),
    );
  }
}

/// The last page: where the events come from.
class _ConnectSlide extends StatefulWidget {
  const _ConnectSlide({required this.onDone, this.problem});

  final VoidCallback onDone;
  final String? problem;

  @override
  State<_ConnectSlide> createState() => _ConnectSlideState();
}

class _ConnectSlideState extends State<_ConnectSlide> {
  final _accounts = CalendarAccounts.instance;
  final _service = CalendarService.instance;

  bool _deviceOn = false;
  bool _busy = false;
  CalendarAccount? _signingIn;
  late String? _problem = widget.problem;

  bool get _connected => _deviceOn || _accounts.set.isNotEmpty;

  bool get _googleSupported =>
      _accounts.slots.any((a) => a.google?.supported ?? false);

  Future<void> _device() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final granted = await _service.ensureAccess(prompt: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _deviceOn = granted;
      if (!granted) {
        _problem = tr('No access to the calendar. You can allow it in the '
            'device settings, or choose another way.');
      }
    });
  }

  Future<void> _caldav() async {
    setState(() => _problem = null);
    await AccountSetup.addCalDav(context);
    if (mounted) setState(() {});
  }

  Future<void> _google() async {
    final account = _signingIn;
    if (account != null) {
      // Tapped again while the browser is open: give up.
      await account.google!.cancelSignIn();
      return;
    }
    setState(() => _problem = null);
    final problem =
        await AccountSetup.addGoogle((a) => setState(() => _signingIn = a));
    if (!mounted) return;
    setState(() {
      _signingIn = null;
      _problem = problem;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Where are your events?'),
                    textAlign: TextAlign.center, style: t.headlineSmall),
                const SizedBox(height: 12),
                Text(
                    tr('Connect the calendar you already use, and its events '
                        'appear in your notebook.'),
                    textAlign: TextAlign.center,
                    style: t.bodyLarge?.copyWith(
                        height: 1.4, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 24),
                if (_service.deviceAvailable)
                  _Choice(
                    icon: Icons.phone_iphone_outlined,
                    title: tr('Calendar on this device'),
                    subtitle: tr('The Calendar app and the accounts in it'),
                    done: _deviceOn,
                    busy: _busy,
                    onTap: _deviceOn || _busy ? null : _device,
                  ),
                // Browsers don't let a page talk to most calendar servers
                // (iCloud, Fastmail), so the web build offers Google only.
                if (!kIsWeb)
                  _Choice(
                    icon: Icons.cloud_sync_outlined,
                    title: tr('Add a calendar account'),
                    subtitle: tr('iCloud, Fastmail, Nextcloud and others'),
                    onTap: _caldav,
                  ),
                if (_googleSupported)
                  _Choice(
                    icon: Icons.event_outlined,
                    title: tr('Add Google Calendar'),
                    subtitle: tr('Sign in with your Google account'),
                    busy: _signingIn != null,
                    onTap: _google,
                  ),
                for (final a in _accounts.set)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.check_circle, size: 18, color: scheme.primary),
                        const SizedBox(width: 8),
                        Flexible(
                            child: Text(a.label,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodyMedium)),
                      ],
                    ),
                  ),
                if (_problem != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_problem!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.error)),
                  ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: widget.onDone,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(_connected ? tr('Open my calendar') : tr('Not now')),
                  ),
                ),
                if (!_connected)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                        tr('You can connect a calendar at any time in Settings.'),
                        textAlign: TextAlign.center,
                        style: t.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.done = false,
    this.busy = false,
  });

  final IconData icon;
  final String title, subtitle;
  final VoidCallback? onTap;
  final bool done, busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: done ? _blue.withValues(alpha: 0.35) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(subtitle),
          onTap: onTap,
          trailing: busy
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : done
                  ? Icon(Icons.check_circle, color: scheme.primary)
                  : const Icon(Icons.chevron_right),
        ),
      ),
    );
  }
}
