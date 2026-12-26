// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/html_reviewed_registration_controller.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/views/html_reviewed_registration_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_registration_controller_retirement_test.dart' as fixture;

class Registration {
  Registration(String? id) {
    final source = fixture.proposal();
    controller = HtmlReviewedRegistrationController(
      proposal: HtmlSourceProposal.decode(
        jsonEncode({'summary': source.summary, 'files': source.files}),
        responseModel: id,
      ),
      directory: '/fixture/site',
      locallyEdited: false,
      authorizeSource: () => authorizations++,
      store: HtmlReviewedProjectStore(records),
      checker: checker,
    );
  }

  final records = fixture.RegistrationRecords();
  final checker = fixture.SuppliedChecker();
  int authorizations = 0;
  late final HtmlReviewedRegistrationController controller;
}

void main() {
  for (final length in [257, 4096]) {
    test('registration explains $length units without preparing a review', () {
      final id = '\u{1f680}'.padLeft(length, 'm');
      final registration = Registration(id);
      final c = registration.controller;
      addTearDown(c.dispose);
      c.editName('Valid name');
      c.prepareReview();
      expect(c.error, contains('256 UTF-16 units'));
      expect(c.error, contains('$length'));
      expect(c.error, isNot(contains('macOS')));
      expect(c.review, isNull);
      expect(c.proposal.responseModel, id);
      expect(registration.authorizations, 0);
      expect(registration.checker.calls, 0);
      expect(registration.records.admissions, 0);
      expect(registration.records.values, {'unrelated': 'preserved'});
    });
  }

  test('registration preserves absent and exact 256-unit reported IDs', () {
    for (final id in [null, '\u{1f680}'.padLeft(256, 'm')]) {
      final registration = Registration(id);
      final c = registration.controller;
      addTearDown(c.dispose);
      c.editName('Valid name');
      c.prepareReview();
      expect(c.error, isNull);
      expect(c.review!.proposal.responseModel, id);
      expect(registration.authorizations, 1);
      expect(registration.records.admissions, 0);
    }
  });

  testWidgets('narrow registration shows the limit before a long ID', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final registration = Registration('m' * 4096);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(2)),
          child: HtmlReviewedRegistrationScreen(
            controller: registration.controller,
          ),
        ),
      ),
    );
    final warning = find.textContaining('256 UTF-16 units');
    expect(warning.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(warning).dy, lessThanOrEqualTo(600));
    final button = find.widgetWithText(
      FilledButton,
      'Review project registration',
    );
    await tester.scrollUntilVisible(
      button,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(find.text('Confirm reviewed project registration'), findsNothing);
    await tester.ensureVisible(find.byType(ExpansionTile));
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    expect(find.text('m' * 4096), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
