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
  for (final (exitCode, timedOut, cancelled, expected) in const [
    (0, false, false, 'recorded exit 0'),
    (0, true, false, 'recorded exit 0 — timed out'),
    (-1, true, false, 'recorded exit -1 — timed out'),
    (-1, false, true, 'recorded exit -1; reported cancelled'),
    (-1, true, true, 'recorded exit -1; reported cancelled — timed out'),
  ]) {
    testWidgets('reopened late test result shows $expected', (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = await TaskHistoryFixture.create(
        lateExitCode: exitCode,
        lateTimedOut: timedOut,
        lateCancelled: cancelled,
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

  test(
    'missing or inconsistent task history cannot acquire deadline evidence',
    () async {
      final fixture = await TaskHistoryFixture.create(lateTimedOut: true);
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
      expect(history.timedOutResultSequences, {history.results.last.sequence});
      expect(
        () => history.timedOutResultSequences.clear(),
        throwsUnsupportedError,
      );
      expect(() => history.withResultTimeouts([true]), throwsFormatException);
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
