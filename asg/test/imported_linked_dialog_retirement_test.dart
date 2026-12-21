// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show
        readyHead,
        sourceController,
        SourceHost,
        closeSource,
        readSource,
        sourceInspection;

void main() {
  for (final planning in [false, true]) {
    final label = planning
        ? 'Review linked-source planning'
        : 'Review committed-source read';
    final prompt = planning ? 'Open local plan' : 'Read committed source';
    testWidgets('replacing owner retires $label under an independent dialog', (
      t,
    ) async {
      final host = SourceHost();
      Future<Widget> workspace() async {
        final records = await indexRecords();
        final head = await readyHead(records);
        final c = sourceController(records, head, host);
        addTearDown(() => closeSource(c, head));
        if (planning) await readSource(c);
        return MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: c.root,
                records: records,
                head: head,
                controller: c,
                inspection: sourceInspection,
              ),
            ),
          ),
        );
      }

      Future<void> start() async {
        t
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
            .onPressed!();
        await t.pumpAndSettle();
        expect(find.text(prompt), findsOneWidget);
      }

      final first = await workspace();
      final second = await workspace();
      final before = host.calls;
      await t.pumpWidget(first);
      await start();
      final page = t.element(find.byType(ImportedLinkedCommitSourcePanel));
      showDialog<void>(
        context: page,
        builder: (_) => const AlertDialog(title: Text('Independent review')),
      );
      await t.pumpAndSettle();
      await t.pumpWidget(second);
      await t.pumpAndSettle();
      expect(find.text('Independent review'), findsOneWidget);
      Navigator.pop(t.element(find.text('Independent review')));
      await t.pumpAndSettle();
      expect(find.text(prompt), findsNothing);
      expect(host.calls, before);
      await start();
      t
          .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
          .onPressed!();
      await t.pumpAndSettle();
      expect(host.calls, before);
      await t.pumpWidget(const SizedBox());
    });
  }
}
