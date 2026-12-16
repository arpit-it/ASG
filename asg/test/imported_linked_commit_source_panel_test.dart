// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/models/local_model_config.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show
        readyHead,
        sourceController,
        SourceHost,
        closeSource,
        readSource,
        sourceInspection;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

class SuppliedSourceAdvisoryController
    extends ImportedLinkedCommitSourceController {
  SuppliedSourceAdvisoryController({
    required super.root,
    required super.head,
    required super.store,
    required super.host,
  });
  final provider = AdvisoryProvider();
  int factories = 0;
  ImportedAdvisoryController? lastAdvisory;
  @override
  ImportedAdvisoryController? createAdvisory(
    ProjectInspection inspection, {
    ProviderFactory? createProvider,
  }) {
    lastAdvisory = super.createAdvisory(
      inspection,
      createProvider: (_) {
        factories++;
        return provider;
      },
    );
    return lastAdvisory;
  }
}

void main() {
  testWidgets(
    'production committed source entry navigates with no request until explicit Send',
    (tester) async {
      final records = await indexRecords();
      await ModelSettingsStore(records).save(const LocalModelConfig());
      final head = await readyHead(records),
          host = SourceHost(),
          c = SuppliedSourceAdvisoryController(
            root: '/project',
            head: head,
            store: ImportedLinkedCommitSourceStore(records),
            host: host,
          );
      c.setCommit('b' * 40);
      c.setPaths(['lib/main.dart']);
      await readSource(c);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
                inspection: sourceInspection,
              ),
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Ask about committed source'));
      await tester.tap(find.text('Ask about committed source'));
      await tester.pumpAndSettle();
      expect(c.factories, 0);
      expect(find.text('Historical commit: ${'b' * 40}'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Explain this source.');
      await tester.ensureVisible(find.text('Review and send question'));
      await tester.tap(find.text('Review and send question'));
      await tester.pumpAndSettle();
      expect(c.factories, 0);
      expect(
        find.textContaining('Absolute repository, private/common Git'),
        findsOneWidget,
      );
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(c.factories, 1);
      expect(c.provider.calls, 1);
      for (var i = 0; i < 10 && c.lastAdvisory!.busy; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(
        c.lastAdvisory!.saved,
        isNotNull,
        reason:
            'busy=${c.lastAdvisory!.busy} saving=${c.lastAdvisory!.saving} error=${c.lastAdvisory!.error}',
      );
      expect(c.lastAdvisory!.cleanupUncertain, isFalse);
      expect(c.provider.prompt, isNot(contains('/common')));
      expect(host.calls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
      await tester.pump();
    },
  );

  testWidgets(
    'public target review prefills data only and final local read needs separate consent',
    (tester) async {
      final records = await indexRecords();
      records.values[PublicGitRefSelectionStore.key('/project')] =
          publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(
        find.text('Historical public repository: example/repo'),
        findsOneWidget,
      );
      expect(c.commit, 'c' * 40);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.commit, 'c' * 40);
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use draft commit target'));
      await tester.pumpAndSettle();
      expect(c.commit, 'b' * 40);
      expect(c.publicTarget, isNotNull);
      expect(host.calls, 0);
      expect(find.widgetWithText(TextField, 'b' * 40), findsOneWidget);
      await tester.tap(find.text('Review committed-source read'));
      await tester.pumpAndSettle();
      expect(
        find.text('Historical public repository: example/repo'),
        findsOneWidget,
      );
      expect(find.text('Common metadata: /common'), findsOneWidget);
      expect(find.text('Explicit commit: ${'b' * 40}'), findsOneWidget);
      expect(host.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.tap(find.text('Review committed-source read'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read committed source'));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.observationCurrent, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );
  testWidgets(
    'changed saved public target after dialog is refused without changing manual draft',
    (tester) async {
      final records = await indexRecords();
      final key = PublicGitRefSelectionStore.key('/project');
      records.values[key] = publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      records.values.remove(key);
      await tester.tap(find.text('Use draft commit target'));
      await tester.pumpAndSettle();
      expect(c.commit, 'c' * 40);
      expect(c.publicTarget, isNull);
      expect(host.calls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );
}
