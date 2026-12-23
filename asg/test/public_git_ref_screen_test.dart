// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/controllers/public_git_ref_controller.dart';
import 'package:asg/models/public_git_ref.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_controller_test.dart';
import 'public_git_ref_selection_store_test.dart';
import 'public_git_ref_test.dart' show publicReply;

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

Future<PublicGitRefController> showBranch(
  WidgetTester tester,
  PublicClient client,
  PublicRecords records,
) async {
  final controller = publicController(client, records);
  await tester.pumpWidget(
    MaterialApp(
      home: PublicGitRefScreen(
        root: controller.root,
        records: records,
        controller: controller,
      ),
    ),
  );
  await fillPublic(tester);
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  const review = 'Review public branch',
      read = 'Read public branch',
      save = 'Save historical selection';
  Future<void> tap(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  VoidCallback action(WidgetTester tester, String label) => tester
      .widget<FilledButton>(find.widgetWithText(FilledButton, label))
      .onPressed!;

  for (final label in ['Public owner', 'Public repository', 'Literal branch']) {
    testWidgets('editing and reverting $label retires approval and Save', (
      tester,
    ) async {
      final client = PublicClient(), records = PublicRecords();
      final c = await showBranch(tester, client, records);
      final field = tester
          .widget<TextField>(find.widgetWithText(TextField, label))
          .controller!;
      final original = field.text;
      await tap(tester, review);
      final obsolete = action(tester, read);
      field.text = 'changed';
      field.text = original;
      await tester.pumpAndSettle();
      expect(find.text(read), findsNothing);
      expect(client.requests, isEmpty);
      expect(c.confirming, isFalse);
      await tap(tester, review);
      obsolete();
      await tester.pumpAndSettle();
      expect(client.requests, isEmpty);
      expect(c.confirming, isTrue);
      field.selection = const TextSelection.collapsed(offset: 1);
      await tap(tester, read);
      expect(client.requests, hasLength(1));
      expect(c.canSave, isTrue);
      final delayed = action(tester, save);
      field.text = 'changed';
      field.text = original;
      delayed();
      await tester.pumpAndSettle();
      expect(c.historical, isNull);
      expect(c.canSave, isFalse);
      expect(records.values, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('an edit removes only the covered branch prompt', (tester) async {
    final client = PublicClient();
    final c = await showBranch(tester, client, PublicRecords());
    final field = tester
        .widget<TextField>(find.widgetWithText(TextField, 'Literal branch'))
        .controller!;
    final nav = Navigator.of(tester.element(find.byType(PublicGitRefScreen)));
    await tap(tester, review);
    final obsolete = action(tester, read);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other page')),
      ),
    );
    await tester.pumpAndSettle();
    field.text = 'feature/updated';
    await tester.pumpAndSettle();
    obsolete();
    await tester.pumpAndSettle();
    expect(find.text('Other page'), findsOneWidget);
    expect(client.requests, isEmpty);
    expect(c.confirming, isFalse);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text(read), findsNothing);
    await tap(tester, review);
    await tap(tester, read);
    expect(client.requests.single.branch, 'feature/updated');
  });

  testWidgets('a dismissed answer cannot approve a later branch prompt', (
    tester,
  ) async {
    final client = PublicClient();
    final c = await showBranch(tester, client, PublicRecords());
    await tap(tester, review);
    final oldAnswer = action(tester, read);
    await tap(tester, 'Cancel');
    await tap(tester, review);
    oldAnswer();
    await tester.pumpAndSettle();
    expect(client.requests, isEmpty);
    expect(c.confirming, isTrue);
    await tap(tester, read);
    expect(client.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  for (final closing in [false, true]) {
    testWidgets(
      'a queued Save is ignored on a ${closing ? 'closing' : 'covered'} branch page',
      (tester) async {
        final client = PublicClient(), records = PublicRecords();
        final c = await showBranch(tester, client, records);
        await tap(tester, review);
        await tap(tester, read);
        final delayed = action(tester, save);
        final page = tester.element(find.byType(PublicGitRefScreen));
        final nav = Navigator.of(page);
        final route = MaterialPageRoute<void>(builder: (_) => const SizedBox());
        if (closing) {
          nav.pushReplacement(route);
        } else {
          nav.push(route);
        }
        await tester.pump();
        expect(c.isDisposed, isFalse);
        expect(ModalRoute.of(page)!.isCurrent, isFalse);
        delayed();
        await tester.pumpAndSettle();
        expect(records.values, hasLength(1));
        expect(c.historical, isNull);
        if (!closing) {
          nav.pop();
          await tester.pumpAndSettle();
          await tap(tester, save);
          expect(c.historical, isNotNull);
        }
        expect(client.requests, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('a delayed Save does not persist a refreshed commit', (
    tester,
  ) async {
    final client = PublicClient(), records = PublicRecords();
    final c = await showBranch(tester, client, records);
    await tap(tester, review);
    await tap(tester, read);
    final oldSave = action(tester, save);
    client.read = (request) async => PublicGitRefObservation.parse(
      publicReply(sha: 'b' * 40),
      request: request,
      observedAt: DateTime.utc(2026, 12, 18),
    );
    await tap(tester, review);
    await tap(tester, read);
    expect(c.observation!.commit, 'b' * 40);
    oldSave();
    await tester.pumpAndSettle();
    expect(records.values, hasLength(1));
    expect(c.canSave, isTrue);
    await tap(tester, save);
    expect(c.store.load()!.observation.commit, 'b' * 40);
    expect(client.requests, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'retained review and save actions stay with the original screen owner',
    (tester) async {
      final first = PublicClient(),
          second = PublicClient(),
          records = PublicRecords();
      final a = await showBranch(tester, first, records);
      await tap(tester, review);
      await tap(tester, read);
      final oldReview = action(tester, review), oldSave = action(tester, save);
      final b = await showBranch(tester, second, records);
      expect(a.isDisposed, isTrue);
      oldReview();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tap(tester, review);
      await tap(tester, read);
      oldSave();
      await tester.pumpAndSettle();
      expect(b.canSave, isTrue);
      expect(records.values, hasLength(1));
      final closeReview = action(tester, review),
          closeSave = action(tester, save);
      await tester.pumpWidget(const SizedBox());
      closeReview();
      closeSave();
      await tester.pumpAndSettle();
      expect(records.values, hasLength(1));
      expect(second.requests, hasLength(1));
    },
  );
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
      r.values[InspectedFolderStore.key] = '["/workspace","/other"]';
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
      final oldApproval = action(tester, read);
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
      expect(find.text(read), findsNothing);
      expect(h.requests, isEmpty);
      expect(nextClient.requests, isEmpty);
      expect(h.disposed, 1);
      expect(find.widgetWithText(TextField, 'Example'), findsNothing);
      await fillPublic(tester);
      await tap(tester, review);
      expect(find.text(read), findsOneWidget);
      oldApproval();
      await tester.pumpAndSettle();
      expect(find.text(read), findsOneWidget);
      expect(next.confirming, isTrue);
      expect(h.requests, isEmpty);
      expect(nextClient.requests, isEmpty);
      await tap(tester, read);
      expect(nextClient.requests, hasLength(1));
      expect(h.requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
