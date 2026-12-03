import 'package:calendar_masha/problems.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => ProblemCenter.instance.reset());

  // An error caught while the screen is laid out is reported from inside the
  // frame; the status line used to rebuild right then and add a second error,
  // "Build scheduled during frame".
  testWidgets('a problem reported during layout shows once the frame is done',
      (tester) async {
    var reported = false;
    await tester.pumpWidget(MaterialApp(
      home: Column(
        children: [
          ListenableBuilder(
            listenable: ProblemCenter.instance,
            builder: (context, _) =>
                Text('problems: ${ProblemCenter.instance.active.length}'),
          ),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              if (!reported) {
                reported = true;
                ProblemCenter.instance.report(const Problem(
                    id: 'layout', source: 'app', message: 'went wrong'));
              }
              return const SizedBox.expand();
            }),
          ),
        ],
      ),
    ));
    expect(tester.takeException(), isNull);
    await tester.pump();
    expect(find.text('problems: 1'), findsOneWidget);
  });

  test('outside a frame it tells its listeners at once', () {
    var told = 0;
    void listener() => told++;
    ProblemCenter.instance.addListener(listener);
    addTearDown(() => ProblemCenter.instance.removeListener(listener));
    ProblemCenter.instance
        .report(const Problem(id: 'x', source: 'app', message: 'm'));
    expect(told, 1);
  });
}
