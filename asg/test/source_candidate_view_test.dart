// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/views/source_candidate_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'planning_conversation_test.dart' show project;
import 'saved_candidate_recovery_controller_test.dart'
    show admittedReopen, ReopenInspectionHost;

void main() {
  testWidgets('replacement candidate requires fresh verification consent', (
    tester,
  ) async {
    final a = await admittedReopen();
    SavedCandidateRecoveryController owner() =>
        SavedCandidateRecoveryController(
          project: project,
          records: a.fixture.records,
          selectedSession: a.journal.admittedSession!,
          runNumber: 1,
          createHost: ReopenInspectionHost.new,
        );
    final first = owner(), second = owner();
    await first.open();
    await second.open();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    Widget view(SavedCandidateRecoveryController owner) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SourceCandidateView(controller: owner.candidate!),
        ),
      ),
    );
    await tester.pumpWidget(view(first));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isTrue,
    );
    await tester.pumpWidget(view(first));
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isTrue,
    );
    await tester.pumpWidget(view(second));
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      isFalse,
    );
    final verify = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Verify candidate in sandbox'),
    );
    expect(verify.onPressed, isNull);
  });
}
