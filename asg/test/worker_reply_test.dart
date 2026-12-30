// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/views/ask_screen.dart';
import 'package:asg/views/worker_reply.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ask_controller_test.dart' show AskProvider, AskRecords;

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

  for (final (width, columns, scale) in [(320.0, 8, 1.0), (360.0, 10, 1.5)]) {
    testWidgets('Ask scrolls $columns-column tables while streaming and saved', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 680);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.reset);
      final store = AskStore(AskRecords());
      final provider = AskProvider();
      final controller = AskController(store, createProvider: (_) => provider);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: AskScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.enterText(field, 'Show a build report');
      await tester.tap(find.text('Ask model'));
      await tester.pump();
      final headings =
          '| Target | ${'Step | ' * (columns - 2)}Status |\n'
          '| ${'--- | ' * columns}\n';
      final result = '| Mac | ${'OK | ' * (columns - 2)}**Passed** |';
      provider.stream.add(headings);
      await tester.pump();
      provider.stream.add(result);
      await tester.pump();
      await tester.pump();

      Finder cell(String text) => find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText && widget.textSpan?.toPlainText() == text,
      );
      final first = cell('Mac');
      final last = cell('Passed');
      await tester.scrollUntilVisible(
        first,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.getSize(first).width, greaterThan(0));
      expect(first.hitTestable(), findsOneWidget);
      final composer = tester.getRect(field);
      // Drag the cell padding so the gesture scrolls instead of selecting text.
      await tester.dragFrom(
        tester.getCenter(first) +
            Offset(tester.getSize(first).width / 2 + 4, 0),
        const Offset(-1500, 0),
      );
      await tester.pump();
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.getRect(field), composer);
      expect(find.text('Stop').hitTestable(), findsOneWidget);

      await provider.stream.close();
      await tester.pumpAndSettle();
      expect(store.load().single.messages.last.content, headings + result);
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.getRect(field).bottom, composer.bottom);
      expect(find.text('Ask model').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
