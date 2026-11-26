// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/services/html/html_source_proposer.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/views/html_source_review_screen.dart';
import 'package:asg/views/html_reviewed_export_screen.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_planning_test.dart' as html;
import 'html_source_draft_test.dart' as draft;
import 'html_source_proposer_test.dart' show Provider;

String response() => jsonEncode({
  'summary': 'Local greeting',
  'files': {
    'index.html': '<main>Greeting</main>',
    'styles.css': 'main { color: navy; }',
    'app.js': 'document.title = "Greeting";',
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final action in ['request', 'retry', 'edit', 'restore']) {
    test(
      'elapsed deadline refuses synchronous overdue $action diagnostics',
      () async {
        final records = await draft.records();
        final provider = Provider();
        var slow = false,
            fail = action == 'retry',
            inspections = 0,
            factories = 0;
        final c = HtmlSourceReviewController(
          project: html.project,
          records: records,
          requestDeadline: const Duration(milliseconds: 100),
          proposer: HtmlSourceProposer(
            createProvider: (_) {
              factories++;
              return provider;
            },
          ),
          inspectReferences: (_) {
            inspections++;
            if (fail) return Future.error(StateError('fixture failure'));
            if (slow) {
              final elapsed = Stopwatch()..start();
              while (elapsed.elapsedMilliseconds < 150) {}
            }
            return Future.value(
              HtmlReferenceReport(
                elements: 1,
                references: 0,
                findings: 0,
                messages: [],
              ),
            );
          },
        );
        addTearDown(c.dispose);
        slow = action == 'request';
        final initial = c.request('Greeting');
        provider.stream.add(response());
        await provider.stream.close();
        await initial;
        if (action == 'restore') {
          await c.saveDraft();
          expect(c.savedDraftAvailable, true);
        }
        final before = Map.of(records.values);
        slow = true;
        fail = false;
        if (action == 'retry') await c.retryDiagnostics();
        if (action == 'edit') await c.revise(c.proposal!, c.proposal!.files);
        if (action == 'restore') await c.restoreDraft();
        expect(c.proposal, isNull);
        expect(c.references, isNull);
        expect(c.busy, false);
        expect(c.canRetryDiagnostics, false);
        expect(c.status, contains('deadline reached'));
        expect(records.values, before);
        expect(factories, 1);
        expect(inspections, action == 'request' ? 1 : 2);
      },
    );
  }

  for (final reportedIdentity in [true, false]) {
    test(
      'failed replacement preserves source identity (reported: $reportedIdentity)',
      () async {
        final records = await html.seed();
        final before = Map.of(records.values);
        final model = reportedIdentity
            ? ModelSettingsStore(records).load().model
            : null;
        final firstProvider = Provider()..completedResponseModel = model;
        final failedProvider = Provider();
        var requests = 0;
        final c = HtmlSourceReviewController(
          project: html.project,
          records: records,
          proposer: HtmlSourceProposer(
            createProvider: (_) =>
                requests++ == 0 ? firstProvider : failedProvider,
          ),
          inspectReferences: (_) async => HtmlReferenceReport(
            elements: 1,
            references: 0,
            findings: 0,
            messages: [],
          ),
        );
        addTearDown(c.dispose);
        final initial = c.request('Greeting');
        firstProvider.stream.add(response());
        await firstProvider.stream.close();
        await initial;
        final original = c.proposal!;
        expect(original.responseModel, model);
        final failed = c.request('Replacement');
        failedProvider.stream.addError(StateError('PRIVATE transport failure'));
        await failedProvider.stream.close();
        await failed;
        expect(c.proposal!.files, original.files);
        expect(c.proposal!.responseModel, model);
        expect(c.provenance!.responseModel, model);
        expect(c.proposal, isNot(same(original)));
        expect(() => c.authorizeProposal(original), throwsStateError);
        expect(requests, 2);
        expect(records.values, before);
      },
    );
  }

  test(
    'explicit review retains immutable artifact and provenance without writes',
    () async {
      final records = await html.seed();
      final before = Map.of(records.values);
      final provider = Provider();
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        proposer: HtmlSourceProposer(createProvider: (_) => provider),
      );
      addTearDown(c.dispose);
      expect(provider.prompt, isNull);
      final request = c.request('Greeting page');
      await c.request('Overlap');
      provider.stream.add(response());
      await provider.stream.close();
      await request;
      expect(c.busy, false);
      expect(c.proposal!.files.length, 3);
      expect(c.references, isNotNull);
      expect(c.provenance!.outputTokens, 4096);
      expect(c.error, isNull);
      expect(records.values, before);
    },
  );

  test(
    'retry diagnostics retains completed source without another provider',
    () async {
      final records = await html.seed();
      final before = Map.of(records.values);
      final provider = Provider();
      var factories = 0, inspections = 0;
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            factories++;
            return provider;
          },
        ),
        inspectReferences: (_) async {
          if (++inspections == 1) {
            throw StateError('private diagnostic failure');
          }
          return HtmlReferenceReport(
            elements: 1,
            references: 0,
            findings: 0,
            messages: [],
          );
        },
      );
      addTearDown(c.dispose);
      final pending = c.request('Greeting');
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      expect(c.proposal, isNull);
      expect(c.canRetryDiagnostics, true);
      await c.retryDiagnostics();
      expect(c.proposal!.summary, 'Local greeting');
      expect(c.references, isNotNull);
      expect(c.canRetryDiagnostics, false);
      expect(factories, 1);
      expect(inspections, 2);
      expect(records.values, before);
    },
  );

  test(
    'Stop during diagnostics retry excludes overlap and ignores late result',
    () async {
      final records = await html.seed();
      final provider = Provider();
      final held = Completer<HtmlReferenceReport>();
      var inspections = 0;
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        proposer: HtmlSourceProposer(createProvider: (_) => provider),
        inspectReferences: (_) {
          if (++inspections == 1) return Future.error(StateError('private'));
          return held.future;
        },
      );
      addTearDown(c.dispose);
      final request = c.request('Greeting');
      provider.stream.add(response());
      await provider.stream.close();
      await request;
      final retry = c.retryDiagnostics();
      expect(c.busy, true);
      expect(c.canRetryDiagnostics, false);
      await c.retryDiagnostics();
      expect(inspections, 2);
      c.stop();
      expect(c.busy, true);
      held.complete(
        HtmlReferenceReport(
          elements: 1,
          references: 0,
          findings: 0,
          messages: [],
        ),
      );
      await retry;
      expect(c.busy, false);
      expect(c.proposal, isNull);
      expect(c.canRetryDiagnostics, false);
    },
  );

  for (final revoke in ['stop', 'dispose', 'context']) {
    test('$revoke revokes completed diagnostics retry', () async {
      final records = await html.seed();
      final provider = Provider();
      var inspections = 0;
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        proposer: HtmlSourceProposer(createProvider: (_) => provider),
        inspectReferences: (_) async {
          inspections++;
          throw StateError('private failure');
        },
      );
      addTearDown(() {
        if (!c.isDisposed) c.dispose();
      });
      final request = c.request('Greeting');
      provider.stream.add(response());
      await provider.stream.close();
      await request;
      expect(c.canRetryDiagnostics, true);
      if (revoke == 'stop') c.stop();
      if (revoke == 'dispose') c.dispose();
      if (revoke == 'context') {
        records.values['studio.chat.v1.html-plan'] = 'changed';
      }
      expect(c.canRetryDiagnostics, false);
      await c.retryDiagnostics();
      expect(inspections, 1);
      expect(c.proposal, isNull);
    });
  }

  for (final key in [
    'studio.projects.v1',
    HtmlStarterStore.key,
    'studio.requirements.v1.html-plan',
    'studio.chat.v1.html-plan',
    'studio.planApproval.v1.html-plan',
  ]) {
    test('changed $key suppresses pending and retained review', () async {
      final records = await html.seed();
      final provider = Provider();
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        proposer: HtmlSourceProposer(createProvider: (_) => provider),
      );
      addTearDown(c.dispose);
      final pending = c.request('Greeting');
      records.values[key] = 'PRIVATE /source';
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      expect(c.proposal, isNull);
      expect(c.error, isNot(contains('PRIVATE')));

      final freshRecords = await html.seed();
      final p = Provider();
      final retained = HtmlSourceReviewController(
        project: html.project,
        records: freshRecords,
        proposer: HtmlSourceProposer(createProvider: (_) => p),
      );
      addTearDown(retained.dispose);
      final ready = retained.request('Greeting');
      p.stream.add(response());
      await p.stream.close();
      await ready;
      expect(retained.proposal, isNotNull);
      freshRecords.values[key] = 'changed';
      expect(retained.proposal, isNull);
      expect(retained.provenance, isNull);
      expect(retained.references, isNull);
      expect(retained.stale, true);
    });
  }

  test('invalid instruction, corrupt metadata/settings refuse before provider creation', () async {
    final records = await html.seed();
    var calls = 0;
    final c = HtmlSourceReviewController(
      project: html.project,
      records: records,
      proposer: HtmlSourceProposer(
        createProvider: (_) {
          calls++;
          return Provider();
        },
      ),
    );
    addTearDown(c.dispose);
    for (final input in ['', ' ' * 2, 'a' * 8001]) {
      await c.request(input);
    }
    records.values['studio.localModel.v1'] = 'invalid';
    await c.request('Greeting');
    records.values.remove('studio.localModel.v1');
    records.values[HtmlStarterStore.key] = 'invalid';
    await c.request('Greeting');
    expect(calls, 0);
    expect(c.busy, false);
    expect(c.error, isNotNull);
  });

  for (final action in ['stop', 'dispose', 'listener']) {
    test('$action revokes request and late result', () async {
      final records = await html.seed();
      final provider = Provider();
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        proposer: HtmlSourceProposer(createProvider: (_) => provider),
      );
      if (action == 'listener') {
        c.addListener(() {
          if (c.busy) c.stop();
        });
      }
      final pending = c.request('Greeting');
      if (action == 'stop') c.stop();
      if (action == 'dispose') c.dispose();
      if (action != 'listener') {
        provider.stream.add(response());
        await provider.stream.close();
      }
      await pending;
      expect(c.proposal, isNull);
      if (action == 'listener') expect(provider.prompt, isNull);
      if (action != 'dispose') c.dispose();
    });
  }

  test(
    'deadline revokes result and excludes overlap until cleanup settles',
    () async {
      final records = await html.seed();
      final provider = Provider()..cleanup = Completer();
      var calls = 0;
      final c = HtmlSourceReviewController(
        project: html.project,
        records: records,
        requestDeadline: const Duration(milliseconds: 1),
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
      );
      addTearDown(c.dispose);
      final pending = c.request('Greeting');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.status, contains('deadline'));
      provider.stream.add(response());
      unawaited(provider.stream.close());
      await Future<void>.delayed(Duration.zero);
      await c.request('Overlap');
      expect(calls, 1);
      expect(c.busy, true);
      provider.cleanup!.complete();
      await pending;
      expect(c.proposal, isNull);
      expect(c.busy, false);
    },
  );

  test('cleanup failure is private and explicit retry works', () async {
    final records = await html.seed();
    var provider = Provider()..failCleanup = true;
    final c = HtmlSourceReviewController(
      project: html.project,
      records: records,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
    );
    addTearDown(c.dispose);
    final pending = c.request('Greeting');
    c.stop();
    provider.stream.add(response());
    await provider.stream.close();
    await pending;
    expect(c.error, contains('cleanup failed'));
    expect(c.proposal, isNull);
    provider = Provider();
    final retry = c.request('Greeting');
    provider.stream.add(response());
    await provider.stream.close();
    await retry;
    expect(c.error, isNull);
    expect(c.proposal, isNotNull);
  });

  for (final action in ['stop', 'dispose', 'context', 'deadline']) {
    testWidgets(
      '$action during diagnostics suppresses late result and overlap',
      (tester) async {
        final records = await html.seed();
        final provider = Provider();
        final entered = Completer<void>();
        final analysis = Completer<HtmlReferenceReport>();
        var calls = 0;
        final c = HtmlSourceReviewController(
          project: html.project,
          records: records,
          requestDeadline: action == 'deadline'
              ? const Duration(milliseconds: 20)
              : const Duration(seconds: 90),
          proposer: HtmlSourceProposer(createProvider: (_) => provider),
          inspectReferences: (_) {
            calls++;
            entered.complete();
            return analysis.future;
          },
        );
        final request = c.request('References');
        provider.stream.add(response());
        await provider.stream.close();
        await entered.future;
        if (action == 'deadline') {
          await tester.pump(const Duration(milliseconds: 40));
        }
        if (action == 'stop') c.stop();
        if (action == 'dispose') c.dispose();
        if (action == 'context') {
          records.values['studio.chat.v1.html-plan'] = 'changed';
        }
        await c.request('Overlap');
        expect(calls, 1);
        expect(c.busy, true);
        if (action == 'stop' || action == 'deadline') {
          expect(c.status, contains('Waiting for analysis'));
          expect(c.status, isNot(contains('transport')));
          expect(c.status, isNot(contains('inference')));
        }
        analysis.complete(
          HtmlReferenceReport(
            elements: 1,
            references: 0,
            findings: 0,
            messages: [],
          ),
        );
        await request;
        expect(c.proposal, isNull);
        expect(c.references, isNull);
        expect(c.busy, false);
        if (action == 'stop' || action == 'deadline') {
          expect(c.status, contains('analysis request has returned'));
          expect(c.status, isNot(contains('Waiting')));
        }
        if (action != 'dispose') c.dispose();
      },
    );
  }

  testWidgets('320px 2x review renders complete files and reachable request', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final records = await html.seed();
    final provider = Provider();
    final c = HtmlSourceReviewController(
      project: html.project,
      records: records,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
      inspectReferences: (_) async => HtmlReferenceReport(
        elements: 3,
        references: 1,
        findings: 1,
        messages: ['Missing local target: img[src] missing.png'],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: HtmlSourceReviewScreen(controller: c),
      ),
    );
    await tester.scrollUntilVisible(
      find.byType(TextField),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(find.byType(TextField), 'Greeting page');
    await tester.scrollUntilVisible(
      find.text('Request source for review'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Request source for review'));
    await tester.pump();
    expect(c.busy, true);
    provider.stream.add(response());
    unawaited(provider.stream.close());
    await tester.pumpAndSettle();
    expect(c.references, isNotNull);
    await tester.scrollUntilVisible(
      find.text(c.references!.summary),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(c.references!.summary), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('app.js'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('app.js'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Export reviewed source…'),
      -180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Export reviewed source…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export reviewed source…'));
    await tester.pumpAndSettle();
    expect(find.byType(HtmlReviewedExportScreen), findsOneWidget);
    final route =
        ModalRoute.of(tester.element(find.byType(HtmlReviewedExportScreen)))!
            as MaterialPageRoute<void>;
    final exportController = tester
        .widget<HtmlReviewedExportScreen>(find.byType(HtmlReviewedExportScreen))
        .controller;
    exportController.editFolder('retained');
    // Explicitly invalidate the cached page, as route dependency changes can.
    route.changedExternalState();
    tester.view.physicalSize = const Size(400, 800);
    await tester.pumpAndSettle();
    expect(
      identical(
        tester
            .widget<HtmlReviewedExportScreen>(
              find.byType(HtmlReviewedExportScreen),
            )
            .controller,
        exportController,
      ),
      true,
    );
    expect(exportController.folder, 'retained');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    expect(c.isDisposed, true);
    expect(exportController.isDisposed, true);
  });

  testWidgets('workspace exposes explicit review navigation', (tester) async {
    final records = await html.seed();
    await tester.pumpWidget(
      MaterialApp(
        home: HtmlProjectWorkspace(project: html.project, records: records),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('Review new HTML source'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Review new HTML source'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review new HTML source'));
    await tester.pumpAndSettle();
    expect(find.byType(HtmlSourceReviewScreen), findsOneWidget);
    expect(find.text('HTML instructions'), findsOneWidget);
  });
}
