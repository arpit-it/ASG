// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_linked_commit_proposal_store.dart';
import 'package:asg/views/imported_linked_commit_copy_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/views/imported_linked_commit_proposal_screen.dart';

import 'imported_linked_commit_proposal_ui_test.dart' as linked_preview;

import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_copy_controller_test.dart' as fixture;
import 'imported_linked_commit_context_test.dart' show planningInspection;

Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

Future<void> review(WidgetTester tester) async {
  await reveal(tester, find.byType(TextField));
  await tester.enterText(find.byType(TextField), '/copies');
  await reveal(tester, find.text('Review original copy'));
  await tester.tap(find.text('Review original copy'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Stop reload leaves copy review disabled until fresh inputs arrive',
    (tester) async {
      final r = await fixture.copyRecords(), host = fixture.CopyHost();
      final store = fixture.FramedCopyStore(r)
        ..hold = 'pre'
        ..fence = Completer<void>();
      final c = fixture.framedController(r, host, store);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: c)),
      );
      final stop = find.text('Stop reload');
      try {
        expect(stop, findsOneWidget);
        await tester.ensureVisible(stop);
        await tester.pump();
        await tester.tap(stop);
        await tester.pump();
        expect(stop, findsNothing);
      } finally {
        store.fence!.complete();
        await tester.pumpAndSettle();
      }
      expect(c.canReview, isFalse);
      expect(find.textContaining('Reload stopped'), findsOneWidget);
      final reload = find.text('Reload copy inputs and history');
      await reveal(tester, reload);
      await tester.tap(reload);
      await tester.pumpAndSettle();
      expect(c.canReview, isTrue);
      expect(host.cancels, 0);
      expect(host.calls, 0);
      expect(r.updatesSeen, everyElement(isEmpty));
    },
  );

  testWidgets('Stop review keeps the destination and requires a new review', (
    tester,
  ) async {
    final r = await fixture.copyRecords(), host = fixture.CopyHost();
    final store = fixture.FramedCopyStore(r);
    final c = fixture.framedController(r, host, store);
    await tester.pumpWidget(
      MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), '/copies');
    await reveal(tester, find.text('Review original copy'));
    store.verifies = 0;
    store.hold = 'pre';
    store.fence = Completer<void>();
    try {
      await tester.tap(find.text('Review original copy'));
      await tester.pump();
      expect(find.text('Stop copy'), findsNothing);
      final stop = find.text('Stop review');
      expect(stop, findsOneWidget);
      await tester.ensureVisible(stop);
      await tester.pump();
      await tester.tap(stop);
      await tester.pump();
      expect(stop, findsNothing);
      expect(store.readBusy, isTrue);
    } finally {
      store.fence!.complete();
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('Copy review stopped'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '/copies',
    );
    expect(c.draft, isNull);
    expect(c.canPrepare, isFalse);
    await reveal(tester, find.text('Review original copy'));
    await tester.tap(find.text('Review original copy'));
    await tester.pumpAndSettle();
    expect(c.canPrepare, isTrue);
    expect(host.calls, 0);
    expect(host.cancels, 0);
    expect(r.updatesSeen, everyElement(isEmpty));
  });

  testWidgets(
    'review and Cancel do not dispatch; explicit consent confirms original copy',
    (tester) async {
      final r = await fixture.copyRecords(), host = fixture.CopyHost();
      final c = fixture.copyController(r, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await review(tester);
      expect(host.calls, 0);
      await reveal(tester, find.text('Prepare original copy'));
      await tester.tap(find.text('Prepare original copy'));
      await tester.pumpAndSettle();
      expect(find.text('Create original commit copy?'), findsOneWidget);
      expect(
        find.textContaining('proposed replacement is NOT applied'),
        findsOneWidget,
      );
      expect(find.textContaining('32 KiB per blob'), findsOneWidget);
      expect(find.textContaining('full saved comparison'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(r.values[ImportedLinkedCommitCopyStore.key('/project')], isNull);
      await tester.tap(find.text('Prepare original copy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create copy'));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.history!.lastPrepared, isNotNull);
      await reveal(
        tester,
        find.text('Last durably confirmed original copy — historical'),
      );
      expect(find.textContaining('Whole-copy fingerprint:'), findsOneWidget);
    },
  );
  testWidgets(
    'saved input changing while consent is open prevents helper startup',
    (tester) async {
      final r = await fixture.copyRecords(), host = fixture.CopyHost();
      final c = fixture.copyController(r, host);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await review(tester);
      await reveal(tester, find.text('Prepare original copy'));
      await tester.tap(find.text('Prepare original copy'));
      await tester.pumpAndSettle();
      r.values.remove(ImportedPlanStore.key('/project'));
      await tester.tap(find.text('Create copy'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(c.error, isNotNull);
      expect(r.values[ImportedLinkedCommitCopyStore.key('/project')], isNull);
    },
  );
  testWidgets('replacement controller cannot inherit an open copy consent', (
    tester,
  ) async {
    final r = await fixture.copyRecords(), host = fixture.CopyHost();
    final old = fixture.copyController(r, host);
    await tester.pumpWidget(
      MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: old)),
    );
    await tester.pumpAndSettle();
    await review(tester);
    await reveal(tester, find.text('Prepare original copy'));
    await tester.tap(find.text('Prepare original copy'));
    await tester.pumpAndSettle();
    final before = Map.of(r.values);
    final stale = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create copy'))
        .onPressed!;
    final nextHost = fixture.CopyHost();
    final next = fixture.copyController(r, nextHost);
    await tester.pumpWidget(
      MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: next)),
    );
    await tester.pumpAndSettle();
    expect(old.isDisposed, true);
    expect(find.byType(AlertDialog), findsNothing);
    stale();
    await tester.pumpAndSettle();
    expect(host.calls, 0);
    expect(nextHost.calls, 0);
    expect(r.values, before);
    expect(next.draft, isNull);
  });
  testWidgets(
    'pending restart requires checked inspection and never replays a helper',
    (tester) async {
      final r = await fixture.copyRecords(), host = fixture.CopyHost();
      host.fail = true;
      final original = fixture.copyController(r, host);
      await original.load();
      await original.review('/copies');
      await original.prepare(original.draft!);
      original.dispose();
      final freshHost = fixture.CopyHost();
      final fresh = fixture.copyController(r, freshHost);
      await tester.pumpWidget(
        MaterialApp(home: ImportedLinkedCommitCopyScreen(controller: fresh)),
      );
      await tester.pumpAndSettle();
      expect(fresh.canReview, false);
      expect(freshHost.calls, 0);
      await reveal(tester, find.text('Confirm recovery inspection'));
      await tester.tap(find.text('Confirm recovery inspection'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Acknowledge inspection'),
            )
            .onPressed,
        isNull,
      );
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Acknowledge inspection'));
      await tester.pumpAndSettle();
      expect(fresh.history!.needsRecovery, false);
      expect(fresh.history!.lastPrepared, isNull);
      expect(freshHost.calls, 0);
      expect(fresh.canReview, false);
    },
  );
  testWidgets('narrow enlarged review and consent scroll without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final r = await fixture.copyRecords(), host = fixture.CopyHost();
    final c = fixture.copyController(r, host);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ImportedLinkedCommitCopyScreen(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    await review(tester);
    await reveal(tester, find.text('Prepare original copy'));
    await tester.tap(find.text('Prepare original copy'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(host.calls, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'saved committed proposal opens pinned original-copy review without dispatch',
    (tester) async {
      final r = await fixture.copyRecords();
      final saved = ImportedLinkedCommitProposalStore(r)
          .history('/project')
          .record!;
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(
            inspection: planningInspection(),
            records: r,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Open saved linked comparison'));
      await tester.tap(find.text('Open saved linked comparison'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review linked original-baseline copy'));
      await tester.tap(find.text('Review linked original-baseline copy'));
      await tester.pumpAndSettle();
      final screen = tester.widget<ImportedLinkedCommitCopyScreen>(
        find.byType(ImportedLinkedCommitCopyScreen),
      );
      expect(screen.controller.expectedHistoryDigest, saved.digest);
      expect(screen.controller.currentProposal!.digest, saved.digest);
      expect(screen.controller.host.lastObservation, isNull);
      expect(r.values[ImportedLinkedCommitCopyStore.key('/project')], isNull);
      expect(
        find.text('Prepare linked original-baseline copy'),
        findsOneWidget,
      );
      expect(r.updatesSeen, everyElement(isEmpty));
    },
  );
  testWidgets(
    'workspace history opens read-only without current proposal or source access',
    (tester) async {
      final r = await fixture.copyRecords();
      r.values.clear();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(
            inspection: planningInspection(),
            records: r,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Open saved linked baseline-copy history'),
      );
      await tester.tap(find.text('Open saved linked baseline-copy history'));
      await tester.pumpAndSettle();
      expect(find.text('Saved linked baseline-copy history'), findsOneWidget);
      expect(
        find.text('No saved baseline-copy attempts for this folder.'),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
      expect(r.values, isEmpty);
      expect(r.updatesSeen, everyElement(isEmpty));
    },
  );
  testWidgets(
    'live linked comparison opens exact stable copy controller only after explicit local save',
    (t) async {
      final records = await linked_preview.previewRecords(),
          source = linked_preview.sources[records]!;
      final calls = linked_preview.hosts[records]!.calls;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: source.head,
                controller: source,
                inspection: planningInspection(),
              ),
            ),
          ),
        ),
      );
      await t.ensureVisible(find.text('Review linked-source planning'));
      await t.tap(find.text('Review linked-source planning'));
      await t.pumpAndSettle();
      await t.tap(find.text('Open local plan'));
      await t.pumpAndSettle();
      await reveal(t, find.text('Review linked-source comparison'));
      final reviewButton = find.ancestor(
        of: find.text('Review linked-source comparison'),
        matching: find.byType(OutlinedButton),
      );
      final retained = t.widget<OutlinedButton>(reviewButton).onPressed!;
      final navigator = Navigator.of(t.element(reviewButton));
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Cover page')),
        ),
      );
      await t.pumpAndSettle();
      retained();
      await t.pumpAndSettle();
      expect(find.text('Cover page'), findsOneWidget);
      navigator.pop();
      await t.pumpAndSettle();
      await t.tap(find.text('Review linked-source comparison'));
      await t.pumpAndSettle();
      final comparison = t.widget<ImportedLinkedCommitProposalScreen>(
        find.byType(ImportedLinkedCommitProposalScreen),
      );
      expect(comparison.onPrepareCopy, isNotNull);
      expect(find.text('Review linked original-baseline copy'), findsNothing);
      await comparison.controller.preview(
        'lib/main.dart',
        '// explicitly saved',
      );
      await comparison.controller.save(comparison.controller.proposal!);
      await t.pumpAndSettle();
      await reveal(t, find.text('Open saved comparison'));
      await t.tap(find.text('Open saved comparison'));
      await t.pumpAndSettle();
      await reveal(t, find.text('Review linked original-baseline copy'));
      await t.tap(find.text('Review linked original-baseline copy'));
      await t.pumpAndSettle();
      final copy = t
          .widget<ImportedLinkedCommitCopyScreen>(
            find.byType(ImportedLinkedCommitCopyScreen),
          )
          .controller;
      expect(copy.expectedHistoryDigest, comparison.controller.saved!.digest);
      expect(copy.canPrepare, false);
      expect(copy.host.lastObservation, isNull);
      await reveal(t, find.byType(TextField));
      final supported = copy.host.supported;
      if (supported) {
        await t.enterText(find.byType(TextField), '/retained-output');
      } else {
        expect(t.widget<TextField>(find.byType(TextField)).enabled, false);
      }
      ModalRoute.of(t.element(find.byType(ImportedLinkedCommitCopyScreen)))!
          .changedExternalState();
      await t.pumpAndSettle();
      expect(
        t
            .widget<ImportedLinkedCommitCopyScreen>(
              find.byType(ImportedLinkedCommitCopyScreen),
            )
            .controller,
        same(copy),
      );
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        supported ? '/retained-output' : '',
      );
      expect(linked_preview.hosts[records]!.calls, calls);
      expect(
        records.values[ImportedLinkedCommitCopyStore.key('/project')],
        isNull,
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
