import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:purlnote/widgets/celebration.dart';

void main() {
  testWidgets('finishing a project celebrates, then the celebration goes away', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showFinishedCelebration(context, 'Ava Jacket'),
            child: const Text('Finish'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Finish'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Finished!'), findsOneWidget);
    expect(find.text('Ava Jacket'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Finished!'), findsNothing);
  });

  testWidgets('a tap closes the celebration early', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(onPressed: () => showFinishedCelebration(context, 'Socks'), child: const Text('Finish')),
        ),
      ),
    ));

    await tester.tap(find.text('Finish'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Finished!'));
    await tester.pump();
    expect(find.text('Finished!'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });
}
