import 'package:calendar_masha/install_hint.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a browser tab on iOS sees the install steps first', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: InstallHintGate(browserTab: true, child: Text('the app'))));
    expect(find.text('First, add this web app to your home screen'), findsOneWidget);
    expect(find.text('the app'), findsNothing);
    await tester.ensureVisible(find.text('Continue in the browser anyway'));
    await tester.tap(find.text('Continue in the browser anyway'));
    await tester.pump();
    expect(find.text('the app'), findsOneWidget);
  });

  testWidgets('everywhere else the app opens straight away', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: InstallHintGate(browserTab: false, child: Text('the app'))));
    expect(find.text('the app'), findsOneWidget);
  });
}
