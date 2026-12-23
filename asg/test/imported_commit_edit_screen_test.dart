// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/views/imported_commit_edit_screen.dart';
import 'package:asg/views/imported_project_workspace.dart';
import 'package:asg/services/imported_commit_edit_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/models/runtime_setup.dart';

import 'imported_commit_edit_controller_test.dart' as fixture;
import 'imported_commit_copy_recheck_controller_test.dart' show RecheckHost;
import 'imported_commit_copy_screen_test.dart' show reveal;
import 'imported_plan_test.dart' show finding;

Future<void> review(WidgetTester tester) async {
  await reveal(tester, find.byType(TextField));
  await tester.enterText(find.byType(TextField), '/output');
  await reveal(tester, find.text('Review proposed copy'));
  await tester.tap(find.text('Review proposed copy'));
  await tester.pumpAndSettle();
}

class _Picker implements FolderPicker {
  final result = Completer<String?>();
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String?> pick() {
    calls++;
    return result.future;
  }
}

void main() {
  testWidgets('saved comparison ignores replaced and removed handlers', (
    t,
  ) async {
    final records = await fixture.editRecords();
    final owner = fixture.framedEdit(
      records,
      fixture.EditHost(),
      RecheckHost(),
      fixture.FramedEditStore(records),
    );
    await fixture.reviewEdit(owner);
    await owner.prepare(owner.draft!);
    expect(owner.history!.lastPrepared, isNotNull);
    final calls = <int>[];
    Future<void> mount(int? id) async {
      await t.pumpWidget(
        MaterialApp(
          home: ImportedCommitEditScreen(
            controller: owner,
            onCompare: id == null
                ? null
                : (history) {
                    expect(history, same(owner.history));
                    calls.add(id);
                  },
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    await mount(1);
    final label = find.text('Compare saved proposed copy');
    await reveal(t, label);
    VoidCallback action() => t
        .widget<ButtonStyleButton>(
          find.ancestor(
            of: label,
            matching: find.bySubtype<ButtonStyleButton>(),
          ),
        )
        .onPressed!;
    final old = action();
    await mount(2);
    old();
    expect(calls, isEmpty);
    final current = action();
    current();
    expect(calls, [2]);
    await mount(null);
    current();
    expect(calls, [2]);
  });

  testWidgets('old controls cannot start or invalidate a replacement review', (
    t,
  ) async {
    final records = await fixture.editRecords();
    final first = fixture.editController(
      records,
      fixture.EditHost(),
      RecheckHost(),
    );
    final next = fixture.editController(
      records,
      fixture.EditHost(),
      RecheckHost(),
    );
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitEditScreen(controller: first)),
    );
    await t.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Review proposed copy');
    await reveal(t, button);
    final oldEdit = t.widget<TextField>(find.byType(TextField)).onChanged!;
    final stale = t.widget<FilledButton>(button).onPressed!;
    await t.pumpWidget(
      MaterialApp(home: ImportedCommitEditScreen(controller: next)),
    );
    await t.pumpAndSettle();
    await reveal(t, find.byType(TextField));
    await t.enterText(find.byType(TextField), '/output');
    stale();
    await t.pumpAndSettle();
    expect(next.draft, isNull);
    await reveal(t, button);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(next.draft, isNotNull);
    expect(next.stale, isFalse);
    oldEdit('/obsolete');
    await t.pumpAndSettle();
    expect(next.stale, isFalse);
    await t.enterText(find.byType(TextField), '/new');
    await t.pumpAndSettle();
    expect(next.stale, isTrue);
  });

  for (final scenario in ['covered', 'replaced', 'visible']) {
    testWidgets('direct picker respects $scenario screen', (t) async {
      final records = await fixture.editRecords();
      final picker = _Picker();
      Widget app() => MaterialApp(
        home: ImportedCommitEditScreen(
          controller: fixture.framedEdit(
            records,
            fixture.EditHost(),
            RecheckHost(),
            fixture.FramedEditStore(records),
            picker: picker,
          ),
        ),
      );
      await t.pumpWidget(app());
      await t.pumpAndSettle();
      final choose = find.widgetWithText(OutlinedButton, 'Choose folder');
      await reveal(t, choose);
      final callback = t.widget<OutlinedButton>(choose).onPressed!;
      final nav = Navigator.of(t.element(choose));
      if (scenario == 'replaced') {
        await t.pumpWidget(app());
        await t.pumpAndSettle();
      }
      callback();
      if (scenario == 'covered') {
        unawaited(
          nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
        );
        await t.pumpAndSettle();
      }
      picker.result.complete('/chosen');
      await t.pumpAndSettle();
      if (scenario == 'covered') {
        nav.pop();
        await t.pumpAndSettle();
      }
      expect(picker.calls, scenario == 'replaced' ? 0 : 1);
      await reveal(t, find.byType(TextField));
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        scenario == 'visible' ? '/chosen' : '',
      );
    });
  }

  for (final answer in ['Cancel', 'Create proposed copy']) {
    testWidgets('dismissed $answer cannot answer another copy prompt', (
      t,
    ) async {
      final records = await fixture.editRecords(), host = fixture.EditHost();
      final owner = fixture.editController(records, host, RecheckHost());
      await t.pumpWidget(
        MaterialApp(home: ImportedCommitEditScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      await review(t);
      final open = find.text('Prepare proposed copy');
      await reveal(t, open);
      final launch = t
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: open,
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            ),
          )
          .onPressed!;
      launch();
      await t.pumpAndSettle();
      final stale = answer == 'Cancel'
          ? t
                .widget<TextButton>(find.widgetWithText(TextButton, answer))
                .onPressed!
          : t
                .widget<FilledButton>(find.widgetWithText(FilledButton, answer))
                .onPressed!;
      await t.tap(find.text('Cancel'));
      await t.pump();
      launch();
      await t.pump();
      expect(find.text("Create proposed copy"), findsNWidgets(2));
      await t.pump();
      stale();
      await t.pumpAndSettle();
      expect(host.calls, 0);
      expect(records.values[ImportedCommitEditStore.key('/project')], isNull);
      expect(find.text('Create proposed copy'), findsOneWidget);
      await t.tap(find.text('Create proposed copy'));
      await t.pumpAndSettle();
      expect(host.calls, 1);
    });
  }

  testWidgets(
    'pending restart requires checked inspection and never replays a helper',
    (tester) async {
      final r = await fixture.editRecords(), host = fixture.EditHost();
      host.fail = true;
      final original = fixture.editController(r, host, RecheckHost());
      await original.load();
      await original.review('/output');
      await original.prepare(original.draft!);
      original.dispose();
      final freshHost = fixture.EditHost();
      final fresh = fixture.editController(r, freshHost, RecheckHost());
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitEditScreen(controller: fresh)),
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
      final stale = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Acknowledge inspection'),
          )
          .onPressed!;
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      stale();
      await tester.pumpAndSettle();
      expect(fresh.history!.needsRecovery, isTrue);
      expect(find.text('Acknowledge inspection'), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      stale();
      await tester.pumpAndSettle();
      expect(fresh.history!.needsRecovery, isTrue);
      await tester.tap(find.text('Acknowledge inspection'));
      await tester.pumpAndSettle();
      expect(fresh.history!.needsRecovery, false);
      expect(fresh.history!.lastPrepared, isNull);
      expect(freshHost.calls, 0);
      expect(fresh.canReview, false);
    },
  );
  testWidgets(
    'fresh read and Cancel cannot write; explicit consent creates isolated proposed journal',
    (tester) async {
      final r = await fixture.editRecords(),
          h = fixture.EditHost(),
          reader = RecheckHost();
      final c = fixture.editController(r, h, reader);
      await tester.pumpWidget(
        MaterialApp(home: ImportedCommitEditScreen(controller: c)),
      );
      await tester.pumpAndSettle();
      await review(tester);
      expect(reader.calls, 1);
      expect(h.calls, 0);
      expect(r.values[ImportedCommitEditStore.key('/project')], isNull);
      await reveal(tester, find.text('Prepare proposed copy'));
      await tester.tap(find.text('Prepare proposed copy'));
      await tester.pumpAndSettle();
      expect(find.text('Create isolated proposed copy?'), findsOneWidget);
      expect(
        find.textContaining('exactly this one reviewed replacement'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.calls, 0);
      await tester.tap(find.text('Prepare proposed copy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create proposed copy'));
      await tester.pumpAndSettle();
      expect(h.calls, 1);
      expect(c.history!.lastPrepared, isNotNull);
    },
  );
  testWidgets('changed runtime while consent is open cannot retarget writing', (
    tester,
  ) async {
    final r = await fixture.editRecords(), h = fixture.EditHost();
    final c = fixture.editController(r, h, RecheckHost());
    await tester.pumpWidget(
      MaterialApp(home: ImportedCommitEditScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await review(tester);
    await reveal(tester, find.text('Prepare proposed copy'));
    await tester.tap(find.text('Prepare proposed copy'));
    await tester.pumpAndSettle();
    await RuntimeSetupStore(r)
        .save(const RuntimeSetup(python: '/changed/python'));
    await tester.tap(find.text('Create proposed copy'));
    await tester.pumpAndSettle();
    expect(h.calls, 0);
    expect(r.values[ImportedCommitEditStore.key('/project')], isNull);
  });
  testWidgets('replaced controller cannot inherit another open consent', (
    tester,
  ) async {
    final r = await fixture.editRecords(),
        oldHost = fixture.EditHost(),
        newHost = fixture.EditHost();
    final old = fixture.editController(r, oldHost, RecheckHost()),
        next = fixture.editController(r, newHost, RecheckHost());
    final current = ValueNotifier(old);
    addTearDown(current.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: current,
          builder: (context, value, _) =>
              ImportedCommitEditScreen(controller: value),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await review(tester);
    await reveal(tester, find.text('Prepare proposed copy'));
    await tester.tap(find.text('Prepare proposed copy'));
    await tester.pumpAndSettle();
    current.value = next;
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create proposed copy'));
    await tester.pumpAndSettle();
    expect(old.isDisposed, true);
    expect(oldHost.calls, 0);
    expect(newHost.calls, 0);
  });
  testWidgets('Stop review leaves no pending output and no writer call', (
    tester,
  ) async {
    final r = await fixture.editRecords(),
        h = fixture.EditHost(),
        reader = RecheckHost()..gate = Completer();
    final c = fixture.editController(r, h, reader);
    await tester.pumpWidget(
      MaterialApp(home: ImportedCommitEditScreen(controller: c)),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), '/output');
    await tester.tap(find.text('Review proposed copy'));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Stop review'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Stop review'));
    await tester.pumpAndSettle();
    expect(c.draft, isNull);
    expect(h.calls, 0);
    expect(r.values[ImportedCommitEditStore.key('/project')], isNull);
  });
  testWidgets(
    'narrow enlarged diff review and confirmation scroll without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final r = await fixture.editRecords();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportedCommitEditScreen(
            controller: fixture.editController(
              r,
              fixture.EditHost(),
              RecheckHost(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await review(tester);
      await reveal(tester, find.text('Prepare proposed copy'));
      await tester.tap(find.text('Prepare proposed copy'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'workspace original-copy history opens pinned proposed review with zero writes',
    (tester) async {
      final r = await fixture.editRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(inspection: finding(), records: r),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Open baseline-copy history'));
      await tester.tap(find.text('Open baseline-copy history'));
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Review isolated proposed copy'));
      await tester.tap(find.text('Review isolated proposed copy'));
      await tester.pumpAndSettle();
      final screen = tester.widget<ImportedCommitEditScreen>(
        find.byType(ImportedCommitEditScreen),
      );
      expect(screen.controller.expectedCopyDigest, isNotNull);
      expect(screen.controller.draft, isNull);
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
    },
  );
  testWidgets(
    'workspace independent proposed-copy history grants no source action',
    (tester) async {
      final r = await fixture.editRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: ImportedProjectWorkspace(inspection: finding(), records: r),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Open proposed-copy history'));
      await tester.tap(find.text('Open proposed-copy history'));
      await tester.pumpAndSettle();
      final screen = tester.widget<ImportedCommitEditScreen>(
        find.byType(ImportedCommitEditScreen),
      );
      expect(screen.controller.historyOnly, true);
      expect(find.byType(TextField), findsNothing);
      expect(screen.controller.canReview, false);
    },
  );
}
