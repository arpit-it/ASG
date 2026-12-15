// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/imported_document_context.dart';
import 'package:asg/models/imported_source_context.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/project_source_observation.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/project_instruction_panel.dart';
import 'package:asg/views/project_source_panel.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class AdvisoryRecords implements ConditionalRecordStorage {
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
      throw StateError('stale');
    }
    authorize();
    if (updates.isNotEmpty) writes++;
    values.addAll(updates);
  }
}

void main() {
  for (final source in [false, true]) {
    testWidgets(
      '${source ? 'source' : 'document'} advisory route retains unsent question and cursor across theme rebuild',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const root = '/supplied/never-opened';
        final inspection = ProjectInspection(
          root: root,
          packageName: 'Supplied',
          dartSdk: '^3.0.0',
          runners: const [],
        );
        final board = RequirementsBoard(
          revision: 3,
          requirements: [
            ProjectRequirement(
              id: 'R1',
              title: 'Retain question',
              acceptance: 'No sending',
            ),
          ],
          tasks: const [],
        );
        final path = source ? 'lib/main.dart' : 'AGENTS.md';
        final bytes = utf8.encode('Supplied inert historical data');
        final raw = jsonEncode({
          'version': 1,
          'scope': source
              ? 'project-source-files'
              : 'project-instruction-documents',
          'status': 'observed',
          'reason': null,
          'selected_paths': [path],
          'source_verified': false,
          source ? 'files' : 'documents': [
            {
              'path': path,
              'byte_length': bytes.length,
              'sha256': sha256.convert(bytes).toString(),
              'content_base64': base64Encode(bytes),
            },
          ],
        });
        final records = AdvisoryRecords();
        records.values.addAll({
          InspectedFolderStore.key: jsonEncode([root]),
          RequirementsStore.key(InspectedFolderStore.workspaceId(root)):
              jsonEncode(board.toJson()),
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
        final panel = source ? ProjectSourcePanel : ProjectInstructionPanel;
        await tester.scrollUntilVisible(
          find.byType(panel),
          350,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 12,
        );
        // Real production callback with supplied typed history, never a read action.
        if (source) {
          tester.widget<ProjectSourcePanel>(find.byType(panel)).onAdvisory!(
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
        } else {
          tester
              .widget<ProjectInstructionPanel>(find.byType(panel))
              .onAdvisory!(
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
        }
        await tester.pumpAndSettle();
        final original = tester
            .widget<ImportedAdvisoryScreen>(find.byType(ImportedAdvisoryScreen))
            .controller;
        expect(original.ready, true);
        expect(original.busy, false);
        expect(original.error, isNull);
        final question = find.widgetWithText(TextField, 'Advisory question');
        await tester.enterText(question, 'Unsent question retained locally');
        tester.widget<TextField>(question).controller!.selection =
            const TextSelection.collapsed(offset: 7);
        theme.value = true;
        await tester.pumpAndSettle();
        final current = tester
            .widget<ImportedAdvisoryScreen>(find.byType(ImportedAdvisoryScreen))
            .controller;
        expect(
          {
            'sameOwner': identical(current, original),
            'disposed': original.isDisposed,
            'question': tester.widget<TextField>(question).controller!.text,
            'cursor': tester
                .widget<TextField>(question)
                .controller!
                .selection
                .baseOffset,
          },
          {
            'sameOwner': true,
            'disposed': false,
            'question': 'Unsent question retained locally',
            'cursor': 7,
          },
        );
        expect(current.ready, true);
        expect(current.busy, false);
        expect(current.saved, isNull);
        expect(current.unsaved, isNull);
        expect(current.draft, isEmpty);
        expect(records.values, before);
        expect(records.writes, 0);
        // Never press Review and send, confirm sharing, or construct a provider.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(original.isDisposed, true);
        expect(records.values, before);
        expect(records.writes, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
