// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart';
import 'public_git_ref_selection_store_test.dart';

Future<void> fillPublic(WidgetTester tester) async {
  await tester.enterText(
    find.widgetWithText(TextField, 'Public owner'),
    'Example',
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Public repository'),
    'Repo',
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Literal branch'),
    'feature/fix',
  );
}

void main() {
  testWidgets(
    'form and explicit destination review precede read, selection save remains separate',
    (tester) async {
      final h = PublicClient(), r = PublicRecords(), c = publicController(h, r);
      await tester.pumpWidget(
        MaterialApp(
          home: PublicGitRefScreen(
            root: '/workspace',
            records: r,
            controller: c,
          ),
        ),
      );
      expect(h.requests, isEmpty);
      await fillPublic(tester);
      await tester.tap(find.text('Review public branch'));
      await tester.pumpAndSettle();
      expect(find.text('Public repository: example/repo'), findsOneWidget);
      expect(h.requests, isEmpty);
      await tester.tap(find.text('Read public branch'));
      await tester.pumpAndSettle();
      expect(h.requests, hasLength(1));
      expect(c.historical, isNull);
      await tester.ensureVisible(find.text('Save historical selection'));
      await tester.tap(find.text('Save historical selection'));
      await tester.pumpAndSettle();
      expect(c.historical, isNotNull);
      expect(find.textContaining('Historical saved selection'), findsOneWidget);
    },
  );
  testWidgets(
    'cancel and screen replacement retire old consent without network',
    (tester) async {
      final h = PublicClient(), r = PublicRecords(), c = publicController(h, r);
      await tester.pumpWidget(
        MaterialApp(
          home: PublicGitRefScreen(
            root: '/workspace',
            records: r,
            controller: c,
          ),
        ),
      );
      await fillPublic(tester);
      await tester.tap(find.text('Review public branch'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.requests, isEmpty);
      await tester.tap(find.text('Review public branch'));
      await tester.pumpAndSettle();
      final nextClient = PublicClient(),
          next = publicController(nextClient, r, root: '/other');
      await tester.pumpWidget(
        MaterialApp(
          home: PublicGitRefScreen(
            root: '/other',
            records: r,
            controller: next,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read public branch'));
      await tester.pumpAndSettle();
      expect(h.requests, isEmpty);
      expect(nextClient.requests, isEmpty);
      expect(h.disposed, 1);
      expect(find.widgetWithText(TextField, 'Example'), findsNothing);
    },
  );
}
