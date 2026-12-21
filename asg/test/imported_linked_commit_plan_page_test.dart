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
  testWidgets(
    'covering planning after approval skips verification and permits retry',
    (t) async {
      final records = await indexRecords(), host = SourceHost();
      final head = await readyHead(records),
          c = sourceController(records, head, host);
      addTearDown(() => closeSource(c, head));
      await readSource(c);
      final previous = c.observation;
      await t.pumpWidget(
        MaterialApp(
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
        ),
      );
      final ctx = t.element(find.byType(ImportedLinkedCommitSourcePanel));
      Future<void> start() async {
        t
            .widget<OutlinedButton>(
              find.widgetWithText(
                OutlinedButton,
                'Review linked-source planning',
              ),
            )
            .onPressed!();
        await t.pumpAndSettle();
      }

      await start();
      final count = records.updatesSeen.length;
      void cover() {
        if (!c.busy) return;
        c.removeListener(cover);
        showDialog<void>(
          context: ctx,
          builder: (_) => const AlertDialog(title: Text('Another review')),
        );
      }

      c.addListener(cover);
      t
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Open local plan'),
          )
          .onPressed!();
      await t.pumpAndSettle();
      expect(find.text('Another review'), findsOneWidget);
      expect(c.store.readBusy, isFalse);
      expect(c.busy, isFalse);
      expect(c.observation, same(previous));
      expect(c.observationCurrent, isTrue);
      expect(records.updatesSeen.length, count);
      Navigator.pop(ctx);
      await t.pumpAndSettle();
      await start();
      expect(find.text('Open local plan'), findsOneWidget);
      t
          .widget<TextButton>(find.widgetWithText(TextButton, "Cancel"))
          .onPressed!();
      await t.pumpAndSettle();
      expect(c.canPreparePlanning, isTrue);
      expect(host.calls, 1);
      await t.pumpWidget(const SizedBox());
    },
  );
}
