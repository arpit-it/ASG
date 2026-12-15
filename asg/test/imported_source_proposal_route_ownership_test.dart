// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/imported_source_context.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/project_source_observation.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_source_proposal_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/views/imported_source_proposal_screen.dart';
import 'package:asg/views/project_source_panel.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class ProposalRecords implements ConditionalRecordStorage {
  final values = <String, String>{};
  final updated = <Map<String, String>>[];
  int get writes => updated.length;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    updated.add({key: value});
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
    // Verification fences legitimately use empty updates, not record writes.
    if (updates.isNotEmpty) updated.add(Map.of(updates));
    values.addAll(updates);
  }
}

void main() {
  testWidgets(
    'production proposal route retains both file drafts and selection through theme rebuild',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const root = '/supplied/never-opened';
      const paths = ['lib/a.dart', 'lib/b.dart'];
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
            title: 'Retain work',
            acceptance: 'Keep drafts',
          ),
        ],
        tasks: const [],
      );
      final capture = ImportedSourceContext.capture(
        inspection: inspection,
        requirements: board,
        request: ProjectSourceReadRequest(
          root: root,
          python: '/supplied/python',
          selectedPaths: paths,
        ),
        observation: ProjectSourceObservation.fromJson(
          jsonEncode({
            'version': 1,
            'scope': 'project-source-files',
            'status': 'observed',
            'reason': null,
            'selected_paths': paths,
            'source_verified': false,
            'files': [
              for (final path in paths)
                {
                  'path': path,
                  'byte_length': utf8.encode('Original $path').length,
                  'sha256': sha256
                      .convert(utf8.encode('Original $path'))
                      .toString(),
                  'content_base64': base64Encode(utf8.encode('Original $path')),
                },
            ],
          }),
        ),
      );
      final plan = ImportedPlan(
        text: 'Reviewed supplied source plan',
        context: capture.recordJson,
        approved: true,
        recordedAt: DateTime.utc(2026, 12, 15),
      );
      final records = ProposalRecords();
      records.values.addAll({
        InspectedFolderStore.key: jsonEncode([root]),
        RequirementsStore.key(InspectedFolderStore.workspaceId(root)):
            jsonEncode(board.toJson()),
        ImportedPlanStore.key(root): jsonEncode(plan.toJson()),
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
      await tester.scrollUntilVisible(
        find.byType(ProjectSourcePanel),
        350,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 12,
      );
      // Actual workspace callback with supplied historical data; no helper read.
      tester
          .widget<ProjectSourcePanel>(find.byType(ProjectSourcePanel))
          .onProposal!(capture);
      await tester.pumpAndSettle();
      final original = tester
          .widget<ImportedSourceProposalScreen>(
            find.byType(ImportedSourceProposalScreen),
          )
          .controller;
      expect(original.error, isNull);
      expect(original.canPreview, true);
      final editor = find.widgetWithText(
        TextField,
        'Proposed contents (transient)',
      );
      final dropdown = find.byType(DropdownButtonFormField<String>);
      Future<void> select(String path) async {
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text(path).last);
        await tester.pumpAndSettle();
      }

      await tester.enterText(editor, 'Draft A retained');
      await select(paths[1]);
      await tester.enterText(editor, 'Draft B retained');
      final editing = tester.widget<TextField>(editor).controller!;
      editing.selection = const TextSelection.collapsed(offset: 7);
      theme.value = true;
      await tester.pumpAndSettle();
      final current = tester
          .widget<ImportedSourceProposalScreen>(
            find.byType(ImportedSourceProposalScreen),
          )
          .controller;
      expect(
        {
          'sameOwner': identical(current, original),
          'disposed': original.isDisposed,
          'text': tester.widget<TextField>(editor).controller!.text,
          'selection': tester
              .widget<TextField>(editor)
              .controller!
              .selection
              .baseOffset,
        },
        {
          'sameOwner': true,
          'disposed': false,
          'text': 'Draft B retained',
          'selection': 7,
        },
      );
      await select(paths[0]);
      expect(
        tester.widget<TextField>(editor).controller!.text,
        'Draft A retained',
      );
      await select(paths[1]);
      expect(
        tester.widget<TextField>(editor).controller!.text,
        'Draft B retained',
      );
      expect(
        tester.widget<TextField>(editor).controller!.selection.baseOffset,
        7,
      );
      expect(records.values, before);
      expect(records.writes, 0);
      await tester.tap(find.text('Preview read-only diff'));
      await tester.pumpAndSettle();
      expect(current.proposal!.source.path, paths[1]);
      expect(current.proposal!.replacement, 'Draft B retained');
      expect(records.writes, 0);
      await tester.tap(find.text('Save comparison locally'));
      await tester.pumpAndSettle();
      expect(records.writes, 0);
      await tester.tap(find.text('Save comparison'));
      await tester.pumpAndSettle();
      final saved = ImportedSourceProposalStore(records).history(root).record!;
      final key = ImportedSourceProposalStore.key(root);
      expect(records.updated, [
        {key: saved.encode()},
      ]);
      expect(records.values, {...before, key: saved.encode()});
      expect(saved.plan.toJson(), plan.toJson());
      expect(saved.proposal.source.path, paths[1]);
      expect(saved.proposal.replacement, 'Draft B retained');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(original.isDisposed, true);
      expect(records.writes, 1);
      // Reopen the comparison saved by the explicit reviewed action above.
      await tester.scrollUntilVisible(
        find.text('Open saved source comparison'),
        -300,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 12,
      );
      await tester.tap(find.text('Open saved source comparison'));
      await tester.pumpAndSettle();
      final history = tester
          .widget<ImportedSourceProposalScreen>(
            find.byType(ImportedSourceProposalScreen),
          )
          .controller;
      expect(history.historyOnly, true);
      expect(history.saved!.encode(), saved.encode());
      theme.value = false;
      await tester.pumpAndSettle();
      final reopened = tester
          .widget<ImportedSourceProposalScreen>(
            find.byType(ImportedSourceProposalScreen),
          )
          .controller;
      expect(reopened, same(history));
      expect(history.isDisposed, false);
      expect(reopened.saved!.encode(), saved.encode());
      expect(records.updated, [
        {key: saved.encode()},
      ]);
      expect(records.values, {...before, key: saved.encode()});
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(history.isDisposed, true);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
