import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'account_setup.dart';
import 'calendar/accounts.dart';
import 'calendar/calendar_service.dart';
import 'l10n.dart';

/// The notice for accounts that were signed out (Google ended or refused the
/// sign-in, a CalDAV server refused the password): which account, why, and a
/// Sign in button. It shows the moment any part of the app finds out, stays
/// on every screen it is put on, and has no close button: it goes only when
/// she signs in again or removes the account in Settings.
class SignedOutBanner extends StatelessWidget {
  const SignedOutBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final accounts = CalendarService.instance.accounts;
    return ListenableBuilder(
      listenable: accounts,
      builder: (context, _) {
        final out = CalendarService.instance.signedOutAccounts;
        if (out.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Material(
            color: const Color(0xFFFFF3CD),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
              // Never more than under half the screen, even with several
              // accounts on a phone: the rest scrolls inside it.
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.45),
                child: SingleChildScrollView(
                  child: Column(
                    children: [for (final a in out) _Row(account: a)],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// What happened to [a] and what that means for her events, in plain words.
  static String messageFor(CalendarAccount a) {
    final who = a.label;
    final String why;
    if (a.dav != null) {
      final host = Uri.tryParse(a.dav!.config?.url ?? '')?.host ?? '';
      final server = host.contains('icloud') ? 'iCloud' : (host.isEmpty ? 'CalDAV' : host);
      why = tr('{server} refused the password for {account}. It may have been changed or removed.',
          {'server': server, 'account': who});
    } else {
      why = switch (kIsWeb ? 'web' : a.google!.signOutReason) {
        'web' => tr('Your Google sign-in for {account} ran out. In the browser it lasts an hour.',
            {'account': who}),
        'refused' => tr('Google refused the saved sign-in for {account}.', {'account': who}),
        'scope' => tr(
            "Calendar access wasn't allowed for {account}. Sign in again and tick 'See and edit your calendars'.",
            {'account': who}),
        _ => tr(
            'Google ended the sign-in for {account}. This happens after a password change, when access is removed in the Google account, or after a long time unused.',
            {'account': who}),
      };
    }
    return '$why ${tr('Your events are kept on this device; new ones will be sent once you sign in.')}';
  }
}

class _Row extends StatefulWidget {
  const _Row({required this.account});
  final CalendarAccount account;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _busy = false;

  Future<void> _signIn() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    String? problem;
    try {
      problem = await AccountSetup.signInAgain(widget.account, context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (problem != null) messenger?.showSnackBar(SnackBar(content: Text(problem)));
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 2),
          child: Icon(Icons.info_outline, size: 18, color: Color(0xFF5C4400)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(SignedOutBanner.messageFor(widget.account),
                  style: const TextStyle(color: Color(0xFF3D2E00))),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _busy ? null : _signIn,
                  child: Text(tr('Sign in')),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
