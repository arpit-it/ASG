// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/imported_plan_controller.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_document_context.dart';
import 'package:asg/models/imported_source_context.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/project_source_observation.dart';
import 'package:asg/views/project_instruction_panel.dart';
import 'package:asg/views/project_source_panel.dart';

import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/imported_plan_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class PlanningRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('stale supplied planning data');
    }
    authorize();
    writes++;
    values.addAll(updates);
  }
}

void main() {
  for (final label in [
    'Save draft',
    'Approve saved plan',
    'Withdraw approval',
  ]) {
    testWidgets(
      'retained $label cannot write another revision or under a cover',
      (tester) async {
        const root = '/supplied/never-opened';
        final inspection = ProjectInspection(
          root: root,
          packageName: 'Supplied',
          dartSdk: '>=3.0.0 <4.0.0',
          runners: const [],
        );
        final records = PlanningRecords();
        records.values.addAll({
          InspectedFolderStore.key: jsonEncode([root]),
          RequirementsStore.key(
            InspectedFolderStore.workspaceId(root),
          ): jsonEncode(
            RequirementsBoard(
              revision: 3,
              requirements: [
                ProjectRequirement(
                  id: 'R1',
                  title: 'Keep work',
                  acceptance: 'Preserve draft',
                ),
              ],
              tasks: const [],
            ).toJson(),
          ),
          'unrelated': 'retained',
        });

        final store = ImportedPlanStore(records);
        final owner = ImportedPlanController(
          root,
          store,
          inspection: inspection,
        );
        await tester.pumpWidget(
          MaterialApp(home: ImportedPlanScreen(controller: owner)),
        );
        await tester.pumpAndSettle();
        VoidCallback action(String name) => tester
            .widget<ButtonStyleButton>(
              find.ancestor(
                of: find.text(name),
                matching: find.bySubtype<ButtonStyleButton>(),
              ),
            )
            .onPressed!;
        Future<void> run(String name) async {
          final count = records.writes;
          action(name)();
          await tester.pumpAndSettle();
          expect(records.writes, count + 1);
        }

        Future<void> draft(String value) async {
          await tester.enterText(find.byType(TextField), value);
          await run('Save draft');
          if (label == 'Withdraw approval') await run('Approve saved plan');
        }

        await draft('First plan');
        final stale = action(label);
        await draft('Replacement plan');
        final snapshot = Map.of(records.values);
        final writes = records.writes;
        stale();
        await tester.pumpAndSettle();
        expect(records.writes, writes);
        expect(records.values, snapshot);
        final covered = action(label);
        final nav = Navigator.of(tester.element(find.text(label)));
        nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
        await tester.pumpAndSettle();
        covered();
        await tester.pumpAndSettle();
        expect(records.writes, writes);
        expect(records.values, snapshot);
        nav.pop();
        await tester.pumpAndSettle();
        if (label == 'Save draft') {
          await tester.enterText(find.byType(TextField), 'Fresh draft');
        }
        await run(label);
        expect(store.load(root)!.approved, label == 'Approve saved plan');
        expect(
          store.load(root)!.text,
          label == 'Save draft' ? 'Fresh draft' : 'Replacement plan',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final selection in ['basic', 'documents', 'source']) {
    testWidgets(
      '$selection workspace plan route retains unsaved draft through theme rebuild',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const root = '/supplied/never-opened';
        final inspection = ProjectInspection(
          root: root,
          packageName: 'Supplied',
          dartSdk: '>=3.0.0 <4.0.0',
          runners: const [],
        );
        final records = PlanningRecords();
        records.values.addAll({
          InspectedFolderStore.key: jsonEncode([root]),
          RequirementsStore.key(
            InspectedFolderStore.workspaceId(root),
          ): jsonEncode(
            RequirementsBoard(
              revision: 3,
              requirements: [
                ProjectRequirement(
                  id: 'R1',
                  title: 'Keep work',
                  acceptance: 'Preserve draft',
                ),
              ],
              tasks: const [],
            ).toJson(),
          ),
          'unrelated': 'retained',
        });
        final before = Map.of(records.values);
        final theme = ValueNotifier(false);
        addTearDown(theme.dispose);
        await tester.pumpWidget(
          ValueListenableBuilder<bool>(
            valueListenable: theme,
            builder: (_, dark, _) => MaterialApp(
              theme: dark ? ThemeData.dark() : ThemeData.light(),
              home: ImportedProjectWorkspace(
                inspection: inspection,
                records: records,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (selection == 'basic') {
          await tester.tap(find.text('Plan and approval'));
        } else {
          // Exercise the actual workspace callback with supplied typed capture.
          // This grants no read consent and invokes no source/document helper.
          final type = selection == 'documents'
              ? ProjectInstructionPanel
              : ProjectSourcePanel;
          await tester.scrollUntilVisible(
            find.byType(type),
            350,
            scrollable: find.byType(Scrollable).first,
            maxScrolls: 12,
          );
          final board = RequirementsStore(records)
              .load(InspectedFolderStore.workspaceId(root));
          final path = selection == 'documents' ? 'AGENTS.md' : 'lib/main.dart';
          final bytes = utf8.encode('Supplied inert planning data');
          final item = {
            'path': path,
            'byte_length': bytes.length,
            'sha256': sha256.convert(bytes).toString(),
            'content_base64': base64Encode(bytes),
          };
          final raw = jsonEncode({
            'version': 1,
            'scope': selection == 'documents'
                ? 'project-instruction-documents'
                : 'project-source-files',
            'status': 'observed',
            'reason': null,
            'selected_paths': [path],
            selection == 'documents' ? 'documents' : 'files': [item],
            'source_verified': false,
          });
          if (selection == 'documents') {
            tester.widget<ProjectInstructionPanel>(find.byType(type)).onPlan!(
              ImportedDocumentContext.capture(
                inspection: inspection,
                requirements: board,
                request: ProjectInstructionReadRequest(
                  root: root,
                  python: '/supplied/python',
                  selectedPaths: [path],
                ),
                observation: ProjectInstructionObservation.fromJson(raw),
              ),
            );
          } else {
            tester.widget<ProjectSourcePanel>(find.byType(type)).onPlan!(
              ImportedSourceContext.capture(
                inspection: inspection,
                requirements: board,
                request: ProjectSourceReadRequest(
                  root: root,
                  python: '/supplied/python',
                  selectedPaths: [path],
                ),
                observation: ProjectSourceObservation.fromJson(raw),
              ),
            );
          }
        }
        await tester.pumpAndSettle();
        final original = tester
            .widget<ImportedPlanScreen>(find.byType(ImportedPlanScreen))
            .controller;
        expect(original.error, isNull);
        expect(original.busy, false);
        final draft = find.widgetWithText(
          TextField,
          'Plan draft (user authored)',
        );
        await tester.enterText(draft, 'Unsaved owner-authored planning work');
        expect(records.values, before);
        expect(records.writes, 0);
        theme.value = true;
        await tester.pumpAndSettle();
        final current = tester
            .widget<ImportedPlanScreen>(find.byType(ImportedPlanScreen))
            .controller;
        expect(
          {
            'sameOwner': identical(current, original),
            'originalDisposed': original.isDisposed,
            'draft': tester.widget<TextField>(draft).controller!.text,
          },
          {
            'sameOwner': true,
            'originalDisposed': false,
            'draft': 'Unsaved owner-authored planning work',
          },
        );
        expect(records.values, before);
        expect(records.writes, 0);
        await tester.tap(find.text('Save draft'));
        await tester.pumpAndSettle();
        final saved = ImportedPlanStore(records).load(root)!;
        expect(saved.text, 'Unsaved owner-authored planning work');
        expect(saved.approved, false);
        expect(saved.context, original.store.context(inspection));
        expect(current.current, true);
        expect(records.writes, 1);
        expect(records.values, {
          ...before,
          ImportedPlanStore.key(root): jsonEncode(saved.toJson()),
        });
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(original.isDisposed, true);
        expect(records.writes, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
