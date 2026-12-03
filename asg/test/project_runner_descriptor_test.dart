// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/project_runner.dart';
import 'package:asg/views/runner_capabilities.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ProjectRunnerDescriptor descriptor(
  Map<RunnerOperation, RunnerCapability> operations,
) => ProjectRunnerDescriptor(
  id: 'fixture',
  version: '1.0.0',
  adapterId: 'fixture-v1',
  outputStack: 'fixture',
  operations: operations,
);

void main() {
  testWidgets('partial capabilities render explicit refusals without a crash', (
    tester,
  ) async {
    const source = RunnerCapability(
      RunnerAvailability.available,
      'Read-only fixture identity check.',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RunnerCapabilities(
              descriptor: descriptor({RunnerOperation.checkSources: source}),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Runner capabilities'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.text('Available: Read-only fixture identity check.'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Not implemented: This runner has not implemented this operation.',
      ),
      findsNWidgets(RunnerOperation.values.length - 1),
    );
    expect(find.text('Preview cleanup'), findsOneWidget);
  });

  test('omitted operations stay explicitly unavailable and never dispatch', () {
    final runner = descriptor({});
    for (final operation in RunnerOperation.values) {
      final capability = runner.capability(operation);
      expect(capability.availability, RunnerAvailability.notImplemented);
      expect(capability.canDispatch, isFalse);
      expect(capability.reason.trim(), isNotEmpty);
    }
    expect(runner.operations.keys.toSet(), RunnerOperation.values.toSet());
  });

  test(
    'partial descriptor preserves declared capabilities and denies the rest',
    () {
      const check = RunnerCapability(
        RunnerAvailability.available,
        'Fixed source only.',
      );
      const run = RunnerCapability(
        RunnerAvailability.unavailableHost,
        'Host unavailable.',
      );
      final runner = descriptor({
        RunnerOperation.checkSources: check,
        RunnerOperation.run: run,
      });
      expect(runner.capability(RunnerOperation.checkSources), same(check));
      expect(runner.capability(RunnerOperation.run), same(run));
      expect(runner.capability(RunnerOperation.run).canDispatch, isFalse);
      for (final operation in RunnerOperation.values.where(
        (operation) =>
            operation != RunnerOperation.checkSources &&
            operation != RunnerOperation.run,
      )) {
        expect(runner.capability(operation).canDispatch, isFalse);
      }
    },
  );

  test(
    'capability snapshot cannot change through caller map or exposed map',
    () {
      const declared = RunnerCapability(
        RunnerAvailability.notApplicable,
        'No graphical UI.',
      );
      final input = {RunnerOperation.open: declared};
      final runner = descriptor(input);
      input.clear();
      input[RunnerOperation.run] = const RunnerCapability(
        RunnerAvailability.available,
        'Changed caller.',
      );
      expect(runner.capability(RunnerOperation.open), same(declared));
      expect(runner.capability(RunnerOperation.run).canDispatch, isFalse);
      expect(() => runner.operations.clear(), throwsUnsupportedError);
    },
  );
}
