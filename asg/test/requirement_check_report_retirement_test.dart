// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/requirement_check_report_controller.dart';
import 'package:asg/services/requirement_check_report_store.dart';
import 'package:asg/models/artifact_inspection.dart';
import 'package:asg/models/source_generation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'manual_check_observation_test.dart' show fixture;
import 'report_named_test_action_test.dart' as named;
import 'requirement_named_test_runner_test.dart' show Session;
import 'requirement_check_report_test.dart' show project;

class HeldInspector implements ArtifactInspector {
  final result = Completer<ArtifactInspection>();
  int calls = 0;
  @override
  Future<ArtifactInspection> inspectArtifacts(GeneratedProject project) {
    calls++;
    return result.future;
  }
}

void main() {
  test('report own-load notification retirement is safe', () async {
    final records = await fixture();
    final before = Map.of(records.data);
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);
    final c = RequirementCheckReportController(
      project,
      RequirementCheckReportStore(records),
    );
    c.addListener(c.dispose);
    c.load();
    expect(c.isDisposed, true);
    expect(errors, isEmpty);
    expect(records.data, before);
  });
  for (final fail in [false, true]) {
    test(
      'held observation after retirement retains records (fail=$fail)',
      () async {
        final records = await fixture();
        final c = RequirementCheckReportController(
          project,
          RequirementCheckReportStore(records),
        );
        c.load();
        final report = c.report;
        final before = Map.of(records.data);
        records.gate = Completer<void>();
        var notifications = 0;
        c.addListener(() => notifications++);
        final pending = c.recordManualObservation(
          report!.results.first.requirement.id,
          'Observe',
          true,
        );
        expect(c.saving, isTrue);
        c.dispose();
        c.dispose();
        final count = notifications;
        records.fail = fail;
        records.gate!.complete();
        await pending;
        c.load();
        expect(notifications, count);
        expect(c.report, same(report));
        expect(c.error, isNull);
        expect(c.saving, isFalse);
        expect(records.data, before);
      },
    );
  }
  for (final phase in ['saving', 'saved', 'error']) {
    test('retirement inside $phase notification is safe', () async {
      final records = await fixture();
      final c = RequirementCheckReportController(
        project,
        RequirementCheckReportStore(records),
      )..load();
      final id = c.report!.results.first.requirement.id;
      final before = Map.of(records.data);
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = previous);
      records.fail = phase == 'error';
      var retired = false;
      c.addListener(() {
        if ((phase == 'saving' && c.saving) ||
            (phase == 'saved' && c.report!.manualObservations.isNotEmpty) ||
            (phase == 'error' && c.error != null)) {
          c.dispose();
          c.dispose();
          retired = true;
        }
      });
      await c.recordManualObservation(id, 'Observe', true);
      expect(retired, isTrue);
      expect(c.isDisposed, isTrue);
      expect(errors, isEmpty);
      if (phase == 'saved') {
        expect(
          RequirementCheckReportStore(records)
              .load(project)
              .manualObservations
              .single
              .passed,
          isTrue,
        );
      } else {
        expect(records.data, before);
      }
    });
  }

  test('nested load notification retirement disposes notifier once', () async {
    final records = await fixture();
    final before = Map.of(records.data);
    final c = RequirementCheckReportController(
      project,
      RequirementCheckReportStore(records),
    );
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);
    var nested = false;
    c.addListener(() {
      if (!nested) {
        nested = true;
        c.load();
      } else {
        c.dispose();
      }
    });
    c.load();
    c.dispose();
    expect(c.isDisposed, isTrue);
    expect(errors, isEmpty);
    expect(records.data, before);
  });

  for (final fail in [false, true]) {
    test(
      'retired held inspection cannot replace observation (fail=$fail)',
      () async {
        final records = await fixture();
        final before = Map.of(records.data);
        final inspector = HeldInspector();
        final c = RequirementCheckReportController(
          project,
          RequirementCheckReportStore(records),
          inspector: inspector,
        )..load();
        var notifications = 0;
        c.addListener(() => notifications++);
        final pending = c.inspectArtifacts();
        expect(inspector.calls, 1);
        final report = c.report;
        c.dispose();
        final count = notifications;
        if (fail) {
          inspector.result.completeError(StateError('PRIVATE_FAILURE'));
        } else {
          inspector.result.complete(ArtifactInspection.matching);
        }
        await pending;
        expect(c.report, same(report));
        expect(c.inspection, isNull);
        expect(c.error, isNull);
        expect(notifications, count);
        expect(records.data, before);
      },
    );
  }
  test(
    'retirement in named result reload cannot publish completion notice',
    () async {
      final records = await named.fixture();
      final session = Session();
      final c = RequirementCheckReportController(
        project,
        RequirementCheckReportStore(records),
        createNamedTestSession: () => session,
      )..load();
      final id = c.report!.results.first.requirement.id;
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = previous);
      c.addListener(() {
        if (c.report!.namedObservations.isNotEmpty) c.dispose();
      });
      await c.runNamedTest(id, 'Auto');
      expect(c.isDisposed, isTrue);
      expect(errors, isEmpty);
      expect(c.testNotice, isNull);
      expect(session.disposed, isTrue);
      expect(
        RequirementCheckReportStore(records).load(project).namedObservations,
        hasLength(1),
      );
    },
  );

  test('retirement in inspection load never invokes inspector', () async {
    final records = await fixture();
    final before = Map.of(records.data);
    final inspector = HeldInspector();
    final c = RequirementCheckReportController(
      project,
      RequirementCheckReportStore(records),
      inspector: inspector,
    );
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);
    c.addListener(c.dispose);
    await c.inspectArtifacts();
    expect(c.isDisposed, isTrue);
    expect(errors, isEmpty);
    expect(inspector.calls, 0);
    expect(records.data, before);
  });
}
