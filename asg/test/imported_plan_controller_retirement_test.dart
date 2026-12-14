// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:async';

import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Only supplied in-memory helpers are invoked. The native-containing file's
// main and all database fixtures remain unselected and unexecuted.
import 'imported_plan_test.dart' show GatedPlanRecords, finding, capturedPlan;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('retired owner cannot authorize a held conditional decision', () async {
    final records = GatedPlanRecords();
    await InspectedFolderStore(records).save('/project');
    final store = ImportedPlanStore(records, capturedDocuments: capturedPlan());
    final c = ImportedPlanController('/project', store, inspection: finding());
    await c.load();
    await c.saveDraft('Reviewed draft');
    final previous = c.plan,
        before = Map.of(records.values),
        writes = records.writes;
    records.entered = Completer<void>();
    records.gate = Completer<void>();
    final pending = c.decide(true);
    await records.entered!.future;
    c.dispose();
    records.gate!.complete();
    await pending;
    expect(records.values, before);
    expect(records.writes, writes);
    expect(c.plan, same(previous));
    expect(c.approved, false);
  });
  test(
    'missing confirmed inspection refuses draft and approval without writes',
    () async {
      final records = GatedPlanRecords();
      await InspectedFolderStore(records).save('/project');
      final before = Map.of(records.values), writes = records.writes;
      final c = ImportedPlanController('/project', ImportedPlanStore(records));
      await c.load();
      await c.saveDraft('Unconfirmed draft');
      await c.decide(true);
      expect(c.error, isNotNull);
      expect(c.current, false);
      expect(records.values, before);
      expect(records.writes, writes);
      c.dispose();
    },
  );
  for (final action in ['load', 'draft', 'decision']) {
    for (final finalNotification in [false, true]) {
      test(
        '$action ${finalNotification ? 'final' : 'busy'} notification retires safely',
        () async {
          final records = GatedPlanRecords();
          await InspectedFolderStore(records).save('/project');
          var inspected = 0;
          final store = ImportedPlanStore(
            records,
            capturedDocuments: capturedPlan(),
          );
          final c = ImportedPlanController(
            '/project',
            store,
            inspect: (_) async {
              inspected++;
              return finding();
            },
          );
          await c.load();
          await c.saveDraft('Previous approved draft');
          await c.decide(true);
          final previous = c.plan;
          final before = Map.of(records.values),
              writes = records.writes,
              inspections = inspected;
          final errors = <FlutterErrorDetails>[];
          final old = FlutterError.onError;
          FlutterError.onError = errors.add;
          try {
            c.addListener(() {
              if (finalNotification ? !c.busy : c.busy) c.dispose();
            });
            if (action == 'load') {
              await c.load();
            } else if (action == 'draft') {
              await c.saveDraft('New draft');
            } else {
              await c.decide(false);
            }
            expect(errors, isEmpty);
            expect(c.isDisposed, true);
            expect(c.current, false);
            expect(c.approved, false);
            expect(inspected, inspections + (finalNotification ? 1 : 0));
            if (!finalNotification || action == 'load') {
              expect(records.values, before);
              expect(records.writes, writes);
              if (finalNotification) {
                expect(c.plan!.toJson(), previous!.toJson());
              } else {
                expect(c.plan, same(previous));
              }
            } else {
              final saved = store.load('/project')!;
              expect(
                saved.text,
                action == 'draft' ? 'New draft' : previous!.text,
              );
              expect(saved.approved, false);
              expect(c.plan!.toJson(), saved.toJson());
              expect(records.values, {
                ...before,
                ImportedPlanStore.key('/project'): jsonEncode(saved.toJson()),
              });
              expect(records.writes, writes + 1);
            }
            final settled = Map.of(records.values),
                settledWrites = records.writes;
            await c.load();
            await c.saveDraft('Retired write');
            await c.decide(true);
            expect(records.values, settled);
            expect(records.writes, settledWrites);
            expect(inspected, inspections + (finalNotification ? 1 : 0));
          } finally {
            FlutterError.onError = old;
            c.dispose();
          }
        },
      );
    }
  }
}
