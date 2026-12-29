// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/agent_session_controller.dart';
import 'package:asg/services/agent_session_run_status_store.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/agent_task_history_store.dart';
import 'package:asg/views/agent_session_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tools/fixtures/agent_session_task_history.dart'
    show TaskHistoryFixture;

void main() {
  const project = TaskHistoryFixture.project;
  void checkReopenedResult(
    String expected, {
    int exitCode = 0,
    bool timedOut = false,
    bool cancelled = false,
    bool outputLimitExceeded = false,
    bool outputIncomplete = false,
  }) {
    testWidgets('reopened late test result shows $expected', (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = await TaskHistoryFixture.create(
        lateExitCode: exitCode,
        lateTimedOut: timedOut,
        lateCancelled: cancelled,
        lateOutputLimitExceeded: outputLimitExceeded,
        lateOutputIncomplete: outputIncomplete,
      );
      final controller = AgentSessionController(
        AgentSessionStore(fixture.records, project),
      )..open('late-result');
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AgentSessionScreen(
            controller: controller,
            projectName: project.name,
          ),
        ),
      );
      Future<void> reveal(Finder target) async {
        await tester.scrollUntilVisible(
          target,
          220,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
      }

      final title = find.text('Task observations (6)');
      await reveal(title);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        find.text('3. Resolve dependencies — recorded exit 0'),
        findsOneWidget,
      );
      final result = find.text('5. Run tests — $expected');
      await reveal(find.text('6. Verification attempt finished'));
      expect(result, findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Session withdrawal recorded')).dy,
        lessThan(tester.getTopLeft(result).dy),
      );
      expect(find.textContaining('fixture-result-private'), findsNothing);
      expect(fixture.records.writeAttempts, 0);
      expect(fixture.unchanged, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  checkReopenedResult('recorded exit 0');
  checkReopenedResult('recorded exit 0 — timed out', timedOut: true);
  checkReopenedResult(
    'recorded exit -1 — timed out',
    exitCode: -1,
    timedOut: true,
  );
  checkReopenedResult(
    'recorded exit -1; reported cancelled',
    exitCode: -1,
    cancelled: true,
  );
  checkReopenedResult(
    'recorded exit -1; reported cancelled — timed out',
    exitCode: -1,
    timedOut: true,
    cancelled: true,
  );
  checkReopenedResult(
    'recorded exit 0 — incomplete output',
    outputIncomplete: true,
  );
  checkReopenedResult(
    'recorded exit -1 — output limit exceeded',
    exitCode: -1,
    outputLimitExceeded: true,
  );
  checkReopenedResult(
    'recorded exit 0; reported cancelled — timed out — output limit exceeded — incomplete output',
    timedOut: true,
    cancelled: true,
    outputLimitExceeded: true,
    outputIncomplete: true,
  );

  test(
    'missing or inconsistent task history cannot acquire result flags',
    () async {
      final fixture = await TaskHistoryFixture.create(
        lateTimedOut: true,
        lateOutputIncomplete: true,
      );
      final saved = fixture.records;
      final selected = AgentSessionStore(saved, project).load('late-result')!;
      final reader = AgentSessionRunStatusStore(saved, project.id);
      final status = reader.load(selected).single;
      final history = status.taskHistory!;
      final key = AgentTaskHistoryStore(
        saved,
        project.id,
      ).keyFor(status.reference.runNumber);
      final altered = jsonDecode(saved.values[key]!) as Map<String, dynamic>;
      expect(history.resultFlags, {
        history.results.first.sequence: (
          timedOut: false,
          outputLimitExceeded: false,
          outputIncomplete: false,
        ),
        history.results.last.sequence: (
          timedOut: true,
          outputLimitExceeded: false,
          outputIncomplete: true,
        ),
      });
      expect(() => history.resultFlags.clear(), throwsUnsupportedError);
      expect(() => history.withResultFlags([]), throwsFormatException);
      expect(history.toJson(), altered);
      expect(fixture.unchanged, isTrue);
      altered['observations'][history.results.last.sequence]['exitCode'] = -1;
      saved.values[key] = jsonEncode(altered);
      for (final missing in [false, true]) {
        if (missing) saved.values.remove(key);
        final before = Map.of(saved.values);
        final unmatched = reader.load(selected).single;
        expect(unmatched.available, isTrue);
        expect(unmatched.taskHistory, isNull);
        expect(saved.values, before);
      }
      expect(saved.writeAttempts, 0);
    },
  );
}
