import 'dart:async';

import '../l10n.dart';
import '../problems.dart';

/// Runs the saves of notes, handwriting and sync bookkeeping so that a failed
/// one is never silently lost: the data stays in memory, the save is tried
/// again every few seconds, and she sees a lasting problem until it works.
class SaveGuard {
  SaveGuard();
  static final SaveGuard instance = SaveGuard();

  /// How long to wait before trying a failed save again. Replaceable in tests.
  Duration retryEvery = const Duration(seconds: 10);

  static const problemId = 'notes-not-saved';

  /// Saves that failed, by id. Each closure reads the current data when it
  /// runs, so a retry saves the newest text, not the text at the failure.
  final _pending = <String, Future<void> Function()>{};
  Timer? _timer;

  bool get hasFailures => _pending.isNotEmpty;

  /// Runs [save]; on failure keeps it for [retry] and reports the problem.
  Future<void> run(String id, Future<void> Function() save) async {
    try {
      await save();
      if (identical(_pending[id], save) || _pending[id] == null) {
        _pending.remove(id);
      }
      if (_pending.isEmpty) {
        _timer?.cancel();
        _timer = null;
        ProblemCenter.instance.clear(problemId);
      }
    } catch (e) {
      _pending[id] = save;
      ProblemCenter.instance.report(Problem(
        id: problemId,
        source: 'notes',
        message: tr('Your notes could not be saved. They are kept until saving works again.'),
        detail: '$e',
        actionLabel: tr('Try again'),
        action: retry,
        dismissible: false,
      ));
      _timer ??= Timer(retryEvery, () {
        _timer = null;
        retry();
      });
    }
  }

  /// Tries every failed save again.
  Future<void> retry() async {
    _timer?.cancel();
    _timer = null;
    for (final e in _pending.entries.toList()) {
      await run(e.key, e.value);
    }
  }
}
