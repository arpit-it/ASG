// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:asg/views/source_candidate_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'candidate_failure_test.dart' show failure;
import 'fixtures/source_candidate_fixture.dart';

void main() {
  for (final status in ['cancelled', 'timed out', 'failed']) {
    testWidgets('restored test shows $status without replay', (tester) async {
      final f = await seed();
      final controller = SourceCandidateController(
        project: project,
        candidate: failure(
          operation: 'test',
          exitCode: -1,
          cancelled: status == 'cancelled',
          timedOut: status == 'timed out',
        ),
        evidence: f.basis.evidence,
        records: f.records,
        host: SuppliedHost(),
        publish: (_, _, _) async => throw StateError('Unexpected promotion'),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SourceCandidateView(controller: controller),
            ),
          ),
        ),
      );
      expect(find.text('Candidate checks: $status'), findsOneWidget);
      expect(find.text('test: $status'), findsOneWidget);
      expect(find.text('analyze: passed'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Verify candidate in sandbox'),
            )
            .onPressed,
        isNull,
      );
    });
  }

  for (final atGuard in [false, true]) {
    final point = atGuard ? 'at publication' : 'before the tap';
    testWidgets('promotion shows Plan withdrawal $point beside the action', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final f = await seed();
      final key = 'studio.planApproval.v1.${project.id}';
      var calls = 0, writes = 0;
      final controller = owner(
        f.records,
        f.basis,
        SuppliedHost(),
        ready: true,
        publish: (_, _, guard) async {
          calls++;
          if (atGuard) f.records.values.remove(key);
          guard();
          writes++;
          return Uri.parse('http://127.0.0.1:123/supplied/');
        },
      );
      addTearDown(controller.dispose);
      final ready = controller.result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SingleChildScrollView(
                child: ListenableBuilder(
                  listenable: controller,
                  builder: (_, _) =>
                      SourceCandidateView(controller: controller),
                ),
              ),
            ),
          ),
        ),
      );
      final button = find.widgetWithText(
        FilledButton,
        'Promote verified candidate and refresh preview',
      );
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      if (!atGuard) f.records.values.remove(key);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      expect(controller.error, contains('Plan'));
      expect(controller.promoted, isFalse);
      expect(controller.result, same(ready));
      expect(calls, atGuard ? 1 : 0);
      expect(writes, 0);
      final hint = find.text(controller.error!, findRichText: true);
      expect(hint, findsOneWidget);
      expect(tester.getTopLeft(hint).dy, inInclusiveRange(0, 899));
      expect(tester.takeException(), isNull);
    });
  }
}
