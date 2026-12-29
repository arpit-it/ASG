// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/views/source_candidate_view.dart';
import 'package:flutter/material.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/controllers/source_candidate_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'planning_conversation_test.dart' show project;
import 'saved_candidate_recovery_native_acceptance_test.dart'
    show admittedReopen, ReopenInspectionHost;

class StarterOnlyCandidateHost extends ReopenInspectionHost
    implements CandidateVerificationSupport {
  @override
  bool get confinedVerificationSupported => false;
}

void main() {
  testWidgets('starter-only host disables candidate execution with guidance', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final admitted = await admittedReopen();
    final owner = SavedCandidateRecoveryController(
      project: project,
      records: admitted.fixture.records,
      selectedSession: admitted.journal.admittedSession!,
      runNumber: 1,
      createHost: StarterOnlyCandidateHost.new,
    );
    await owner.open();
    addTearDown(owner.dispose);
    expect(owner.error, isNull);
    final before = Map.of(admitted.fixture.records.values);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: SingleChildScrollView(
              child: SourceCandidateView(controller: owner.candidate!),
            ),
          ),
        ),
      ),
    );
    final consent = find.byType(CheckboxListTile);
    await tester.ensureVisible(consent);
    await tester.tap(consent);
    await tester.pump();
    final verify = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Verify candidate in sandbox'),
    );
    expect(verify.onPressed, isNull);
    expect(
      find.text(SourceCandidateController.verificationUnavailable),
      findsOneWidget,
    );
    expect(admitted.fixture.records.values, before);
    expect(tester.takeException(), isNull);
  });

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
