// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/views/ask_screen.dart';
import 'package:asg/views/worker_reply.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ask_controller_test.dart' show AskRecords;

void main() {
  testWidgets('Ask pins the composer above the keyboard as history scrolls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 230);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: AskScreen(controller: AskController(AskStore(AskRecords()))),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final before = tester.getRect(field);
    expect(before.bottom, lessThanOrEqualTo(450));
    expect(before.bottom, greaterThan(400));
    await tester.enterText(field, 'unsent draft');
    await tester.drag(find.byType(ListView), const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ListView>(find.byType(ListView)).controller!.offset,
      greaterThan(0),
    );
    expect(tester.getRect(field), before);
    expect(tester.widget<TextField>(field).controller!.text, 'unsent draft');
    expect(find.text('Ask model').hitTestable(), findsOneWidget);
  });

  testWidgets('reply renders selectable Markdown without loading images', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: WorkerReply(
            '## Result\n\n**Ready**\n\n```dart\nfinal x = 1;\n```\n\n![Diagram](https://example.invalid/image)',
          ),
        ),
      ),
    );
    final text = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((t) => t.data ?? t.textSpan!.toPlainText())
        .join('\n');
    expect(text, contains('Result'));
    expect(text, contains('Ready'));
    expect(text, contains('final x = 1;'));
    expect(text, isNot(contains('**')));
    expect(text, isNot(contains('```')));
    expect(find.byType(Image), findsNothing);
    expect(find.text('Diagram'), findsOneWidget);
  });
}
