// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/project_runner.dart';
import 'package:asg/views/runner_capabilities.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ProjectRunnerDescriptor descriptor(
  Map<RunnerOperation, RunnerCapability> operations, {
  String outputStack = 'fixture',
}) => ProjectRunnerDescriptor(
  id: 'fixture',
  version: '1.0.0',
  adapterId: 'fixture-v1',
  outputStack: outputStack,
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
    expect(find.text('Stop'), findsOneWidget);
  });

  for (final stack in ['HTML', 'Python', 'unknown']) {
    testWidgets('$stack capability wording matches the selected runner kind', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final runner = descriptor({}, outputStack: stack);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: RunnerCapabilities(descriptor: runner),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Runner capabilities'));
      await tester.pumpAndSettle();
      final html = stack == 'HTML';
      for (final label
          in html
              ? [
                  'Source identity',
                  'Preview host',
                  'Browser launch',
                  'Preview cleanup',
                ]
              : ['Source checks', 'Run', 'Open output', 'Stop']) {
        expect(find.text(label), findsOneWidget);
      }
      if (html) {
        expect(find.textContaining('Fixed starter only.'), findsOneWidget);
      } else {
        expect(find.text('Preview host'), findsNothing);
        expect(find.text('Browser launch'), findsNothing);
        expect(
          find.textContaining('Full HTML project synthesis'),
          findsNothing,
        );
        expect(find.textContaining('No external compiler'), findsNothing);
        expect(
          find.textContaining('not a passed check or a verified toolchain'),
          findsOneWidget,
        );
      }
      expect(
        find.text(
          'Not implemented: This runner has not implemented this operation.',
        ),
        findsNWidgets(RunnerOperation.values.length),
      );
      expect(
        runner.operations.values.every((value) => !value.canDispatch),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('caller description overrides generic runner guidance', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RunnerCapabilities(
              descriptor: descriptor({}, outputStack: 'Python'),
              description: 'Fixture runner requirements supplied by its owner.',
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Runner capabilities'));
    await tester.pumpAndSettle();
    expect(
      find.text('Fixture runner requirements supplied by its owner.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('not a passed check or a verified toolchain'),
      findsNothing,
    );
    expect(find.text('Run'), findsOneWidget);
    expect(find.text('Preview host'), findsNothing);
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
