// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/html_project_controller.dart';
import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/views/studio_home.dart';
import 'package:asg/views/dashboard.dart';
import 'package:asg/controllers/dashboard_controller.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/html/html_source_export_native.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/views/html_project_workspace.dart';
import 'package:asg/views/html_reviewed_project_panel.dart';
import 'package:asg/views/html_reviewed_preview_screen.dart';
import 'package:asg/views/html_reviewed_registration_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('missing corrupt foreign ambiguous and changed metadata retain records and refuse restoration', () async {
    for (final action in [
      'missing',
      'corrupt',
      'foreign',
      'ambiguous',
      'project-changed',
      'duplicate-location',
    ]) {
      final r = f.Records();
      final store = HtmlReviewedProjectStore(r);
      final p = await store.register(f.saved(), 'Reviewed', authorize: () {});
      final key = HtmlReviewedProjectStore.key(p.id);
      if (action == 'missing') r.values.remove(key);
      if (action == 'corrupt') r.values[key] = '{';
      if (action == 'foreign') {
        final raw = jsonDecode(r.values[key]!) as Map<String, dynamic>;
        raw['runnerVersion'] = '99.0';
        r.values[key] = jsonEncode(raw);
      }
      if (action == 'ambiguous') {
        r.values[HtmlStarterStore.key] = jsonEncode([
          SavedHtmlStarter(
            directory: p.location,
            input: HtmlSiteInput(
              title: 'Fixed',
              description: 'Conflicting metadata',
            ),
          ).toJson(),
        ]);
      }
      if (action == 'project-changed') {
        final raw = p.toJson()..['name'] = 'Changed';
        r.values[HtmlProjectStore.projectsKey] = jsonEncode([raw]);
      }
      if (action == 'duplicate-location') {
        final raw = p.toJson()..['id'] = 'second-project';
        r.values[HtmlProjectStore.projectsKey] = jsonEncode([p.toJson(), raw]);
      }
      final before = Map.of(r.values);
      final c = HtmlProjectController(HtmlProjectStore(r), p);
      expect(c.starter, isNull, reason: action);
      expect(c.reviewed, isNull, reason: action);
      expect(c.error, isNotNull, reason: action);
      expect(r.values, before);
      c.dispose();
    }
  });
  testWidgets(
    'registered reviewed source restores through actual home and Projects routes',
    (tester) async {
      final records = f.Records();
      final p = await HtmlReviewedProjectStore(records)
          .register(f.saved(), 'Reviewed route', authorize: () {});
      final store = StudioStore(records);
      await tester.pumpWidget(
        MaterialApp(
          home: StudioHome(store: store, projects: store.load()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HtmlReviewedProjectPanel), findsOneWidget);
      expect(find.text('Open HTML starter'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          home: Dashboard(store: store, initialProjects: store.load()),
        ),
      );
      await tester.pumpAndSettle();
      final tile = find.widgetWithText(ListTile, 'HTML · Web');
      await tester.scrollUntilVisible(
        tile,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.text('Reviewed source · passive preview on request'),
        findsOneWidget,
      );
      expect(find.text('Fixed starter · checks run on request'), findsNothing);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byType(HtmlProjectWorkspace), findsOneWidget);
      expect(find.byType(HtmlReviewedProjectPanel), findsOneWidget);
      expect(find.text(p.name), findsWidgets);
      expect(find.text('Open HTML starter'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('Projects labels refuse corrupt reviewed metadata rather than claim fixed starter', () async {
    final records = f.Records();
    final project = await HtmlReviewedProjectStore(records)
        .register(f.saved(), 'Reviewed label', authorize: () {});
    final fixed = await HtmlProjectStore(records).register(
      SavedHtmlStarter(
        directory: '/tmp/fixed-site',
        input: HtmlSiteInput(
          title: 'Fixed',
          description: 'Recorded fixed starter',
        ),
      ),
      authorize: () {},
    );
    final c = DashboardController(StudioStore(records), [project, fixed]);
    expect(
      c.htmlRegistrationSummary(fixed),
      'Fixed starter · checks run on request',
    );
    expect(
      c.htmlRegistrationSummary(project),
      'Reviewed source · passive preview on request',
    );
    records.values[HtmlReviewedProjectStore.key(project.id)] = 'corrupt';
    expect(
      c.htmlRegistrationSummary(project),
      'HTML registration unavailable · records retained',
    );
    records.values.remove(HtmlReviewedProjectStore.key(project.id));
    expect(
      c.htmlRegistrationSummary(project),
      'HTML registration unavailable · records retained',
    );
    c.dispose();
  });
  for (final narrow in [false, true]) {
    testWidgets('explicit registration UI and passive restore narrow=$narrow', (
      tester,
    ) async {
      if (narrow) {
        tester.view.physicalSize = const Size(320, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
      }
      final r = f.Records();
      final checker = f.Checker();
      final c = f.controller(r, checker);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(narrow ? 2 : 1)),
            child: HtmlReviewedRegistrationScreen(controller: c),
          ),
        ),
      );
      expect(r.commits, 0);
      expect(checker.calls, 0);
      Future<void> reveal(Finder target) async {
        await tester.scrollUntilVisible(
          target,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
      }

      await reveal(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'Local reviewed site');
      await reveal(find.text('Review project registration'));
      await tester.tap(find.text('Review project registration'));
      await tester.pumpAndSettle();
      expect(r.commits, 0);
      expect(checker.calls, 0);
      await reveal(find.text('Confirm reviewed project registration'));
      await tester.tap(find.text('Confirm reviewed project registration'));
      await tester.pumpAndSettle();
      final project = c.registeredProject!;
      expect(checker.calls, 1);
      expect(r.commits, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: HtmlProjectWorkspace(project: project, records: r),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HtmlReviewedProjectPanel), findsOneWidget);
      expect(find.text('Registered reviewed HTML source'), findsOneWidget);
      expect(find.text('Open HTML starter'), findsNothing);
      expect(find.text('Preview approved HTML Plan'), findsNothing);
      await reveal(find.text('Review script-disabled preview'));
      await tester.tap(find.text('Review script-disabled preview'));
      await tester.pumpAndSettle();
      final preview = tester
          .widget<HtmlReviewedPreviewScreen>(
            find.byType(HtmlReviewedPreviewScreen),
          )
          .controller;
      expect(preview.url, isNull);
      expect(preview.busy, false);
      r.values[HtmlReviewedProjectStore.key(project.id)] = 'corrupt';
      await preview.confirm();
      expect(preview.url, isNull);
      if (preview.supported) {
        expect(preview.error, isNotNull);
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      await reveal(find.text('Reload HTML registration'));
      await tester.tap(find.text('Reload HTML registration'));
      await tester.pumpAndSettle();
      expect(find.byType(HtmlReviewedProjectPanel), findsNothing);
      expect(find.text('HTML project metadata unavailable'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  test('registered native export reopens passive preview and edited bytes remain refused', () async {
    final temp = await Directory.systemTemp.createTemp(
      'asg-reviewed-project-native-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final parent = await temp.resolveSymbolicLinks();
    final source = f.source();
    final request = HtmlReviewedExportRequest(
      proposal: source,
      parent: parent,
      folderName: 'reviewed_site',
    );
    final directory = await HtmlSourceExportNative().exportReviewed(
      request: request,
      confirmedRequest: request,
      authorizeWrite: () {},
    );
    final r = f.Records();
    final saved = SavedReviewedHtml(
      projectId: 'native-reviewed',
      directory: directory,
      proposal: source,
      locallyEdited: false,
    );
    final project = await HtmlReviewedProjectStore(r)
        .register(saved, 'Native reviewed', authorize: () {});
    final owner = HtmlProjectController(HtmlProjectStore(r), project);
    expect(owner.error, isNull);
    expect(owner.starter, isNull);
    final restored = owner.reviewed!;
    final preview = HtmlReviewedPreviewController(
      proposal: restored.proposal,
      directory: directory,
      authorizeSource: () => owner.authorizeReviewed(restored),
    );
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    final client = HttpClient();
    try {
      await preview.confirm();
      expect(preview.error, isNull);
      expect(preview.url, isNotNull);
      final response = await (await client.getUrl(preview.url!)).close();
      expect(
        await utf8.decoder.bind(response).join(),
        source.files['index.html'],
      );
      await preview.stop();
      await File('$directory/index.html').writeAsString('Owner edit');
      await preview.confirm();
      expect(preview.url, isNull);
      if (preview.supported) {
        expect(preview.error, isNotNull);
      }
      expect(
        HtmlReviewedProjectStore(r).resolve(project)!.proposal.files,
        source.files,
      );
    } finally {
      client.close(force: true);
      await preview.stop();
      preview.dispose();
      owner.dispose();
      HttpOverrides.global = previous;
    }
  }, skip: !Platform.isMacOS);
}
