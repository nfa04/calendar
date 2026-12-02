import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'ink_book.dart';
import 'problems.dart';
import 'photos.dart';
import 'storage/planner_store.dart';
import 'sync/sync_engine.dart';
import 'l10n.dart';

/// The ruling printed on a notes page.
enum Paper { blank, lined, dotted, grid }

String paperName(Paper p) => tr(switch (p) {
      Paper.blank => 'Blank',
      Paper.lined => 'Lined',
      Paper.dotted => 'Dotted',
      Paper.grid => 'Grid',
    });

/// One undated page at the back of the notebook. Its handwriting, typed text
/// and photos are stored under [sectionKey], like those of a day.
class NotePage {
  const NotePage({required this.id, required this.paper, required this.created});

  final String id;
  final Paper paper;

  /// Milliseconds since the epoch; pages are ordered by it.
  final int created;

  String get sectionKey => 'page-$id';

  NotePage withPaper(Paper p) => NotePage(id: id, paper: p, created: created);

  String toJson() => jsonEncode({'p': paper.name, 'c': created});

  static NotePage? fromJson(String id, String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return NotePage(
        id: id,
        paper: Paper.values.firstWhere((p) => p.name == m['p'], orElse: () => Paper.lined),
        created: (m['c'] as num).toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// The notes pages, in order. Synchronised as the items `npage/<id>`.
class NotesBook extends ChangeNotifier {
  NotesBook._();
  static final NotesBook instance = NotesBook._();

  PlannerStore? _store;
  final _pages = <String, NotePage>{};

  Future<void> attach(PlannerStore store) async {
    _store = store;
    _pages.clear();
    var unreadable = 0;
    (await store.loadPages()).forEach((id, json) {
      final p = NotePage.fromJson(id, json);
      if (p != null) {
        _pages[id] = p;
      } else {
        unreadable++; // the row stays in the database
      }
    });
    const problem = 'pages-unreadable';
    if (unreadable == 0) {
      ProblemCenter.instance.clear(problem);
    } else {
      ProblemCenter.instance.report(Problem(
        id: problem,
        source: 'notes',
        message: unreadable == 1
            ? tr('1 notes page could not be read.')
            : tr('{n} notes pages could not be read.', {'n': unreadable}),
      ));
    }
  }

  /// All pages, oldest first.
  List<NotePage> get pages => _pages.values.toList()
    ..sort((a, b) {
      final c = a.created.compareTo(b.created);
      return c != 0 ? c : a.id.compareTo(b.id);
    });

  Future<NotePage> add(Paper paper) async {
    final rnd = math.Random();
    final id = List.generate(8, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final last = pages.lastOrNull?.created ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final page = NotePage(id: id, paper: paper, created: now > last ? now : last + 1);
    _pages[id] = page;
    await _store?.savePage(id, page.toJson());
    SyncEngine.instance.touch('npage/$id');
    notifyListeners();
    return page;
  }

  Future<void> setPaper(String id, Paper paper) async {
    final p = _pages[id];
    if (p == null) return;
    _pages[id] = p.withPaper(paper);
    await _store?.savePage(id, _pages[id]!.toJson());
    SyncEngine.instance.touch('npage/$id');
    notifyListeners();
  }

  /// Removes a page together with its handwriting, text and photos.
  Future<void> remove(NotePage page, Notes notes) async {
    _pages.remove(page.id);
    await _store?.savePage(page.id, null);
    SyncEngine.instance.touch('npage/${page.id}');
    InkBook.instance.clear(page.sectionKey);
    notes[page.sectionKey] = '';
    for (final photo in PhotoBook.instance.on(page.sectionKey)) {
      await PhotoBook.instance.remove(photo.id);
    }
    notifyListeners();
  }

  // --- Sync ----------------------------------------------------------------

  Iterable<String> get keys => _pages.keys;
  String? json(String id) => _pages[id]?.toJson();

  Future<void> applyRemote(String id, Uint8List? bytes) async {
    final p = bytes == null ? null : NotePage.fromJson(id, utf8.decode(bytes));
    if (p == null) {
      _pages.remove(id);
      await _store?.savePage(id, null);
    } else {
      _pages[id] = p;
      await _store?.savePage(id, p.toJson());
    }
    notifyListeners();
  }
}
