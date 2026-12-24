import 'package:flutter/material.dart';

import 'l10n.dart';
import 'sync/sync_engine.dart';

bool _open = false;

/// Asks which notebook to keep when the account sync moved to holds a
/// different one ([SyncEngine.choiceNeeded]). Closing it decides nothing:
/// sync waits, and the status line keeps offering the question.
Future<void> askWhichNotebook(BuildContext context, [SyncEngine? sync]) async {
  final engine = sync ?? SyncEngine.instance;
  if (_open || !engine.choiceNeeded) return;
  _open = true;
  try {
    final keep = await showDialog<NotebookCopy>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Which notebook should be kept?')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Your account ({name}) already holds a notebook that differs from the one on this device.',
                  {'name': engine.backend?.label ?? ''})),
              const SizedBox(height: 12),
              Text(tr('Where they differ (day colours, photos, pages, things you deleted), the one you choose replaces the other.')),
              const SizedBox(height: 12),
              Text(tr('Notes and handwriting that are in both are joined, so nothing you wrote there is lost.')),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: Text(tr('Later'))),
          TextButton(
              onPressed: () => Navigator.pop(context, NotebookCopy.account),
              child: Text(tr('Keep the account\'s'))),
          TextButton(
              onPressed: () => Navigator.pop(context, NotebookCopy.device),
              child: Text(tr('Keep this device\'s'))),
        ],
      ),
    );
    if (keep != null) await engine.choose(keep);
  } finally {
    _open = false;
  }
}
