// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/project_workspace.dart';
import 'package:asg/views/requirements_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryRecords implements ConditionalRecordStorage {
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
    writes++;
    values.addAll(updates);
  }
}

const project = StudioProject(
  id: 'project',
  name: 'Project',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);

// Keep the real workspace UI, but never open storage or generate a prototype.
class SuppliedWorkspace extends AppWorkspaceController {
  SuppliedWorkspace(this.memory)
    : super(
        project,
        editor: ApplicationEditor(
          createProvider: (_) => throw StateError('No inference'),
        ),
      );
  final MemoryRecords memory;
  @override
  RecordStorage get records => memory;
  @override
  Future<void> load() async {}
}

void main() {
  for (final imported in [false, true]) {
    testWidgets(
      '${imported ? 'imported' : 'generated'} requirements route retains owner across theme and dialog rebuild',
      (tester) async {
        tester.view.resetPhysicalSize();
        tester.view.physicalSize = const Size(1400, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = MemoryRecords();
        const root = '/supplied/never-opened';
        final id = imported
            ? InspectedFolderStore.workspaceId(root)
            : project.id;
        final key = RequirementsStore.key(id);
        records.values[key] = jsonEncode(
          RequirementsBoard(
            revision: 3,
            requirements: [
              ProjectRequirement(
                id: 'R1',
                title: 'Original title',
                acceptance: 'Keep work',
              ),
            ],
            tasks: const [],
          ).toJson(),
        );
        records.values['unrelated'] = 'retained';
        final originalMap = Map.of(records.values);
        final theme = ValueNotifier(false);
        addTearDown(theme.dispose);
        final workspace = SuppliedWorkspace(records);
        await tester.pumpWidget(
          ValueListenableBuilder<bool>(
            valueListenable: theme,
            builder: (_, dark, _) => MaterialApp(
              theme: dark ? ThemeData.dark() : ThemeData.light(),
              home: imported
                  ? ImportedProjectWorkspace(
                      inspection: ProjectInspection(
                        root: root,
                        packageName: 'Supplied',
                        dartSdk: '>=3.0.0 <4.0.0',
                        runners: const [],
                      ),
                      records: records,
                    )
                  : ProjectWorkspace(
                      project: project,
                      records: records,
                      controller: workspace,
                    ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          imported
              ? find.text('Requirements and tasks')
              : find.byTooltip('Requirements and tasks'),
        );
        await tester.pumpAndSettle();
        final original = tester
            .widget<RequirementsScreen>(find.byType(RequirementsScreen))
            .controller;
        expect(original.board!.revision, 3);
        expect(find.textContaining('Original title'), findsOneWidget);
        await tester.tap(find.text('Edit R1'));
        await tester.pumpAndSettle();
        final title = find.widgetWithText(TextField, 'Title');
        await tester.enterText(title, 'Changed title');
        theme.value = true;
        await tester.pumpAndSettle();
        final rebuilt = tester
            .widget<RequirementsScreen>(find.byType(RequirementsScreen))
            .controller;
        expect(rebuilt, same(original));
        expect(rebuilt.board!.revision, 3);
        expect(original.isDisposed, false);
        expect(find.widgetWithText(TextField, 'Changed title'), findsOneWidget);
        expect(records.values, originalMap);
        expect(records.writes, 0);
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(records.writes, 1);
        final expected = RequirementsBoard(
          revision: 4,
          requirements: [
            ProjectRequirement(
              id: 'R1',
              title: 'Changed title',
              acceptance: 'Keep work',
            ),
          ],
          tasks: const [],
        );
        expect(records.values, {
          ...originalMap,
          key: jsonEncode(expected.toJson()),
        });
        expect(
          RequirementsStore(records).load(id).requirements.single.title,
          'Changed title',
        );
        expect(find.textContaining('Changed title'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(original.isDisposed, true);
        expect(records.writes, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        if (imported) workspace.dispose();
      },
    );
  }
}
