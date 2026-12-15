// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/views/project_workspace.dart';
import 'package:asg/views/requirement_check_report_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class ReportRecords implements RecordStorage {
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
}

const project = StudioProject(
  id: 'project',
  name: 'Supplied',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);

class SuppliedWorkspace extends AppWorkspaceController {
  SuppliedWorkspace(this.memory)
    : super(
        project,
        editor: ApplicationEditor(
          createProvider: (_) => throw StateError('No model requests'),
        ),
      );
  final ReportRecords memory;
  @override
  RecordStorage get records => memory;
  @override
  Future<void> load() async {}
}

void main() {
  testWidgets(
    'production requirement check report retains loaded owner through theme rebuild',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = ReportRecords();
      records.values.addAll({
        RequirementsStore.key(project.id): jsonEncode(
          RequirementsBoard(
            revision: 3,
            requirements: [
              ProjectRequirement(
                id: 'R1',
                title: 'Retained report requirement',
                acceptance: 'Read saved evidence only',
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
      final workspace = SuppliedWorkspace(records);
      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: theme,
          builder: (_, dark, _) => MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            home: ProjectWorkspace(
              project: project,
              records: records,
              controller: workspace,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Requirements and tasks'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Requirement check report'));
      await tester.pumpAndSettle();
      final original = tester
          .widget<RequirementCheckReportScreen>(
            find.byType(RequirementCheckReportScreen),
          )
          .controller;
      final report = original.report;
      expect(original.error, isNull);
      expect(report!.requirementsRevision, 3);
      expect(
        report.results.single.requirement.title,
        'Retained report requirement',
      );
      theme.value = true;
      await tester.pumpAndSettle();
      final current = tester
          .widget<RequirementCheckReportScreen>(
            find.byType(RequirementCheckReportScreen),
          )
          .controller;
      expect(
        {
          'sameOwner': identical(current, original),
          'loadedReport': current.report != null,
        },
        {'sameOwner': true, 'loadedReport': true},
      );
      expect(current.report, same(report));
      expect(original.isDisposed, false);
      expect(find.text('Requirements revision 3'), findsOneWidget);
      expect(records.values, before);
      expect(records.writes, 0);
      // Loading the report grants no artifact inspection or named-test execution.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(original.isDisposed, true);
      expect(records.values, before);
      expect(records.writes, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
