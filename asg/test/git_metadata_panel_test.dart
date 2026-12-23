// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/models/git_head_observation.dart';
import 'package:asg/controllers/imported_git_metadata_controller.dart';
import 'package:asg/views/git_metadata_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_git_metadata_controller_test.dart';

void main() {
  const review = 'Read Git metadata', read = 'Read metadata';

  Widget panel(ImportedGitMetadataController owner) => MaterialApp(
    home: Scaffold(
      body: ListView(
        children: [
          GitMetadataPanel(
            root: owner.root,
            controller: owner,
            records: NoWriteRecords(),
          ),
        ],
      ),
    ),
  );

  VoidCallback action(WidgetTester tester, String label) => tester
      .widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      )
      .onPressed!;

  testWidgets('retired Stop cannot cancel the next metadata inspection', (
    t,
  ) async {
    final host = MetadataHostFixture();
    final owner = controllerFixture(host, SetupFixture());
    await t.pumpWidget(panel(owner));
    Future<VoidCallback> start(Completer<GitHeadObservation> pending) async {
      host.read = () => pending.future;
      await t.tap(find.text(review));
      await t.pumpAndSettle();
      await t.tap(find.text(read));
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      return action(t, 'Stop inspection');
    }

    final first = Completer<GitHeadObservation>();
    final stale = await start(first);
    first.complete(sampleObservation());
    await t.pumpAndSettle();
    final second = Completer<GitHeadObservation>();
    final current = await start(second);
    stale();
    await t.pump();
    expect(host.cancellations, 0);
    expect(owner.busy, isTrue);
    current();
    await t.pump();
    expect(host.cancellations, 1);
    second.complete(sampleObservation());
    await t.pumpAndSettle();
    expect(owner.busy, isFalse);
    expect(owner.observation, isNotNull);
  });

  for (final reply in [read, 'Cancel']) {
    testWidgets('dismissed $reply cannot answer a later metadata prompt', (
      tester,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final owner = controllerFixture(host, setup);
      await tester.pumpWidget(panel(owner));
      final open = action(tester, review);
      open();
      await tester.pumpAndSettle();
      final old = action(tester, reply);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      setup.python = '/another/python';
      open();
      await tester.pump();
      // The first prompt is still mounted during the exit animation.
      old();
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
      expect(owner.confirming, isTrue);
      expect(
        find.text('Existing interpreter: /another/python'),
        findsOneWidget,
      );
      await tester.tap(find.text(read));
      await tester.pumpAndSettle();
      expect(host.requests.single.python, setup.python);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('metadata replies after disposal are inert', (tester) async {
    final host = MetadataHostFixture();
    await tester.pumpWidget(panel(controllerFixture(host, SetupFixture())));
    await tester.tap(find.text(review));
    await tester.pumpAndSettle();
    final approve = action(tester, read), cancel = action(tester, 'Cancel');
    await tester.pumpWidget(const SizedBox());
    expect(approve, returnsNormally);
    expect(cancel, returnsNormally);
    expect(host.requests, isEmpty);
    expect(host.disposals, 1);
  });

  testWidgets('covered nested metadata panel cannot open a new review', (
    t,
  ) async {
    final host = MetadataHostFixture(), setup = SetupFixture();
    final owner = controllerFixture(host, setup);
    final records = NoWriteRecords();
    await t.pumpWidget(
      MaterialApp(
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: ListView(
                children: [
                  GitMetadataPanel(
                    root: owner.root,
                    controller: owner,
                    records: records,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final page = t.element(find.byType(GitMetadataPanel));
    final open = action(t, review);
    final root = Navigator.of(page, rootNavigator: true);
    unawaited(
      root.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
    await t.pumpAndSettle();
    open();
    await t.pumpAndSettle();
    expect(setup.loads, 0);
    expect(owner.confirming, isFalse);
    expect(host.requests, isEmpty);
    root.pop();
    await t.pumpAndSettle();
    await t.tap(find.text(review));
    await t.pumpAndSettle();
    await t.tap(find.text(read));
    await t.pumpAndSettle();
    expect(host.requests, hasLength(1));
  });

  for (final stage in ['entry', 'preparation', 'approval']) {
    testWidgets('covered metadata panel retires $stage and allows retry', (
      tester,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final owner = controllerFixture(host, setup);
      await tester.pumpWidget(panel(owner));
      final page = tester.element(find.byType(GitMetadataPanel));
      final open = action(tester, review);
      void cover() {
        unawaited(
          showDialog<void>(
            context: page,
            builder: (_) => const AlertDialog(title: Text('Other task')),
          ),
        );
      }

      void onPrepare() {
        if (owner.confirming) cover();
      }

      if (stage == 'entry') {
        cover();
        open();
        expect(setup.loads, 0);
      } else if (stage == 'preparation') {
        owner.addListener(onPrepare);
        open();
        owner.removeListener(onPrepare);
      } else {
        open();
        await tester.pumpAndSettle();
        action(tester, read)();
        cover();
      }
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
      expect(owner.confirming, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Other task'), findsOneWidget);
      Navigator.of(page).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text(review));
      await tester.pumpAndSettle();
      await tester.tap(find.text(read));
      await tester.pumpAndSettle();
      expect(host.requests, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  for (final change in ['controller', 'records']) {
    testWidgets('metadata entry stays with the displayed $change', (
      tester,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final owner = controllerFixture(host, setup);
      await tester.pumpWidget(panel(owner));
      final delayed = action(tester, review);
      final next = change == 'controller'
          ? controllerFixture(host, setup)
          : owner;
      await tester.pumpWidget(panel(next));
      delayed();
      await tester.pumpAndSettle();
      expect(setup.loads, 0);
      expect(find.byType(AlertDialog), findsNothing);
      expect(host.requests, isEmpty);
      await tester.tap(find.text(review));
      await tester.pumpAndSettle();
      expect(next.confirming, isTrue);
    });
  }

  testWidgets('metadata approval cannot follow a change of record storage', (
    tester,
  ) async {
    final host = MetadataHostFixture();
    final owner = controllerFixture(host, SetupFixture());
    await tester.pumpWidget(panel(owner));
    await tester.tap(find.text(review));
    await tester.pumpAndSettle();
    await tester.pumpWidget(panel(owner));
    await tester.tap(find.text(read));
    await tester.pumpAndSettle();
    expect(host.requests, isEmpty);
    expect(owner.confirming, isFalse);
    await tester.tap(find.text(review));
    await tester.pumpAndSettle();
    await tester.tap(find.text(read));
    await tester.pumpAndSettle();
    expect(host.requests, hasLength(1));
  });

  testWidgets('opening and cancelling dialog never start helper', (
    tester,
  ) async {
    final host = MetadataHostFixture(), setup = SetupFixture();
    final c = controllerFixture(host, setup);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              GitMetadataPanel(
                root: c.root,
                records: NoWriteRecords(),
                controller: c,
              ),
            ],
          ),
        ),
      ),
    );
    expect(host.requests, isEmpty);
    expect(setup.loads, 0);
    await tester.tap(find.text('Read Git metadata'));
    await tester.pumpAndSettle();
    expect(find.text('Read local Git metadata?'), findsOneWidget);
    expect(find.text('Folder: /selected/folder'), findsOneWidget);
    expect(host.requests, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(host.requests, isEmpty);
    expect(c.confirming, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(host.disposals, 1);
  });
  testWidgets(
    'explicit confirm shows literal data and stale failure honestly',
    (tester) async {
      final host = MetadataHostFixture(),
          c = controllerFixture(MetadataHostFixture(), SetupFixture());
      c.dispose();
      final controller = controllerFixture(host, SetupFixture());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                GitMetadataPanel(
                  root: controller.root,
                  records: NoWriteRecords(),
                  controller: controller,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Read Git metadata'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read metadata'));
      await tester.pumpAndSettle();
      expect(host.requests, hasLength(1));
      expect(find.text('Declared reference: refs/heads/main'), findsOneWidget);
      expect(
        find.text(
          'Working tree: unknown · Ahead/behind: unknown · Conflicts: unknown',
        ),
        findsOneWidget,
      );
      host.read = () => Future.error(StateError('private-sentinel'));
      await tester.ensureVisible(find.text('Read Git metadata'));
      await tester.tap(find.text('Read Git metadata'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read metadata'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Previous reading retained'), findsOneWidget);
      expect(find.text('Declared reference: refs/heads/main'), findsOneWidget);
      expect(find.textContaining('private-sentinel'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('unsupported host cannot read setup or launch', (tester) async {
    final host = MetadataHostFixture()..supported = false,
        setup = SetupFixture();
    final c = controllerFixture(host, setup);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitMetadataPanel(
            root: c.root,
            records: NoWriteRecords(),
            controller: c,
          ),
        ),
      ),
    );
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Read Git metadata'),
    );
    expect(button.onPressed, isNull);
    expect(setup.loads, 0);
    expect(host.requests, isEmpty);
  });
  testWidgets('busy read has Stop and late cancelled data is discarded', (
    tester,
  ) async {
    final host = MetadataHostFixture(),
        c = controllerFixture(MetadataHostFixture(), SetupFixture());
    c.dispose();
    final controller = controllerFixture(host, SetupFixture());
    final pending = Completer<GitHeadObservation>();
    host.read = () => pending.future;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitMetadataPanel(
            root: controller.root,
            records: NoWriteRecords(),
            controller: controller,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Read Git metadata'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read metadata'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Stop inspection'), findsOneWidget);
    await tester.tap(find.text('Stop inspection'));
    await tester.pump();
    pending.complete(sampleObservation());
    await tester.pumpAndSettle();
    expect(find.text('Declared reference: refs/heads/main'), findsNothing);
    expect(find.textContaining('Inspection cancelled.'), findsOneWidget);
  });
  testWidgets('changed panel context invalidates pending confirmation', (
    tester,
  ) async {
    final firstHost = MetadataHostFixture(), nextHost = MetadataHostFixture();
    final first = controllerFixture(firstHost, SetupFixture());
    final next = ImportedGitMetadataController(
      root: '/different/folder',
      host: nextHost,
      setupStore: SetupFixture(),
    );
    final records = NoWriteRecords();
    Widget screen(ImportedGitMetadataController c) => MaterialApp(
      home: Scaffold(
        body: GitMetadataPanel(root: c.root, records: records, controller: c),
      ),
    );
    await tester.pumpWidget(screen(first));
    await tester.tap(find.text('Read Git metadata'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(screen(next));
    await tester.pump();
    expect(first.isDisposed, isTrue);
    await tester.tap(find.text('Read metadata'));
    await tester.pumpAndSettle();
    expect(firstHost.requests, isEmpty);
    expect(nextHost.requests, isEmpty);
    await tester.tap(find.text('Read Git metadata'));
    await tester.pumpAndSettle();
    expect(find.text('Folder: /different/folder'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
  testWidgets('narrow enlarged panel and confirmation remain usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = MetadataHostFixture(),
        c = controllerFixture(MetadataHostFixture(), SetupFixture());
    c.dispose();
    final controller = controllerFixture(host, SetupFixture());
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: ListView(
            children: [
              GitMetadataPanel(
                root: controller.root,
                records: NoWriteRecords(),
                controller: controller,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Read Git metadata'));
    await tester.tap(find.text('Read Git metadata'));
    await tester.pumpAndSettle();
    expect(find.text('Read local Git metadata?'), findsOneWidget);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(host.requests, isEmpty);
  });
}
