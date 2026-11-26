// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/views/html_reviewed_project_edit_screen.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_project_edit_test.dart' as f;
import 'html_reviewed_project_reference_test.dart' show Inspector;
import 'html_reviewed_registration_test.dart' as registration;

Future<void> reveal(WidgetTester t, Finder target) async {
  t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
  await t.pumpAndSettle();
  await t.scrollUntilVisible(
    target,
    200,
    maxScrolls: 100,
    scrollable: find.byType(Scrollable).first,
  );
  await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
  await t.pumpAndSettle();
}

void main() {
  for (final narrow in [false, true]) {
    testWidgets(
      'local edit review/export handoff and original labels narrow=$narrow',
      (t) async {
        if (narrow) {
          t.view.physicalSize = const Size(320, 600);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetDevicePixelRatio);
        }
        final i = Inspector();
        final c = f.owner(i);
        final before = c.saved.encode();
        void Function()? handoff;
        var exports = 0;
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: HtmlReviewedProjectEditScreen(
                controller: c,
                buildExport: (proposal, authorize) {
                  exports++;
                  handoff = authorize;
                  expect(proposal, same(c.candidate));
                  return const Scaffold(body: Text('Export handoff'));
                },
              ),
            ),
          ),
        );
        expect(i.calls, 0);
        expect(c.candidate, isNull);
        await reveal(t, find.textContaining('Historical origin model: origin'));
        expect(
          find.textContaining('Historical origin model: origin'),
          findsOneWidget,
        );
        final field = find.widgetWithText(TextField, 'index.html');
        await reveal(t, field);
        await t.enterText(field, '<main>Temporary edit</main>');
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        final save = find.text('Save edits for review');
        await reveal(t, save);
        await t.tap(save);
        await t.pumpAndSettle();
        expect(c.candidate!.files['index.html'], '<main>Temporary edit</main>');
        expect(c.candidate!.responseModel, isNull);
        final export = find.text('Export edited copy…');
        await reveal(t, export);
        await t.tap(export);
        await t.pumpAndSettle();
        expect(exports, 1);
        handoff!();
        expect(c.saved.encode(), before);
        c.beginEdit();
        expect(handoff, throwsStateError);
        await t.pumpWidget(const SizedBox());
        expect(c.isDisposed, true);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('export owner survives inherited theme change', (t) async {
    final c = f.owner(Inspector());
    await c.saveEdits(c.draft.files);
    final dark = ValueNotifier<bool>(false);
    addTearDown(dark.dispose);
    var owners = 0;
    await t.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: dark,
        builder: (_, value, _) => MaterialApp(
          theme: value ? ThemeData.dark() : ThemeData.light(),
          home: HtmlReviewedProjectEditScreen(
            controller: c,
            buildExport: (_, authorize) {
              owners++;
              authorize();
              return const Scaffold(body: Text('Owned export review'));
            },
          ),
        ),
      ),
    );
    final export = find.text('Export edited copy…');
    await reveal(t, export);
    await t.tap(export);
    await t.pumpAndSettle();
    expect(owners, 1);
    dark.value = true;
    await t.pumpAndSettle();
    expect(owners, 1);
    expect(find.text('Owned export review'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(c.isDisposed, true);
  });

  testWidgets('failed inspection preserves typed buffers and retry', (t) async {
    final i = Inspector()..fail = true;
    final c = f.owner(i);
    await t.pumpWidget(
      MaterialApp(
        home: HtmlReviewedProjectEditScreen(
          controller: c,
          buildExport: (_, _) => const SizedBox(),
        ),
      ),
    );
    final field = find.widgetWithText(TextField, 'index.html');
    await reveal(t, field);
    await t.enterText(field, '<main>Keep typed draft</main>');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    final save = find.text('Save edits for review');
    await reveal(t, save);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(c.error, isNotNull);
    expect(c.editing, true);
    await reveal(t, field);
    expect(
      t.widget<TextField>(field).controller!.text,
      '<main>Keep typed draft</main>',
    );
    i.fail = false;
    await reveal(t, save);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(c.candidate!.files['index.html'], '<main>Keep typed draft</main>');
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'restored workspace opens editor without effects and stale binding refuses save',
    (t) async {
      final records = registration.Records();
      final p = await HtmlReviewedProjectStore(records)
          .register(registration.saved(), 'Editable saved', authorize: () {});
      final before = Map.of(records.values);
      await t.pumpWidget(
        MaterialApp(
          home: HtmlProjectWorkspace(project: p, records: records),
        ),
      );
      await t.pumpAndSettle();
      final open = find.text('Edit a local source copy…');
      await reveal(t, open);
      await t.tap(open);
      await t.pumpAndSettle();
      final c = t
          .widget<HtmlReviewedProjectEditScreen>(
            find.byType(HtmlReviewedProjectEditScreen),
          )
          .controller;
      expect(c.candidate, isNull);
      expect(c.busy, false);
      expect(records.values, before);
      records.values[HtmlReviewedProjectStore.key(p.id)] = 'corrupt';
      await c.saveEdits(c.draft.files);
      await t.pumpAndSettle();
      expect(c.candidate, isNull);
      expect(c.error, isNotNull);
      expect(records.commits, 1);
      await t.pumpWidget(const SizedBox());
      expect(c.isDisposed, true);
      expect(t.takeException(), isNull);
    },
  );
}
