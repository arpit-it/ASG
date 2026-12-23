// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'git_remote_observation_test.dart' as wire;

import 'package:asg/models/git_remote_observation.dart';
import 'package:asg/controllers/imported_git_remote_controller.dart';
import 'package:asg/views/git_remote_panel.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_git_remote_controller_test.dart';

void main() {
  const direct = 'Read declared remotes',
      linked = 'Review linked-worktree remotes',
      branch = 'Review a public GitHub branch',
      submit = 'Review three folders',
      read = 'Read declarations';

  Widget panel(ImportedGitRemoteController c) => MaterialApp(
    home: Scaffold(
      body: GitRemotePanel(
        root: c.root,
        records: NoWriteRecords(),
        controller: c,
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

  Future<void> fillFolders(WidgetTester tester) async {
    await tester.enterText(
      find.widgetWithText(TextField, 'Private metadata folder'),
      '/common/worktrees/one',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Common metadata folder'),
      '/common',
    );
  }

  for (final stage in [submit, read]) {
    testWidgets('nested workspace replacement retires $stage', (tester) async {
      final previous = MetadataHostFixture(), next = MetadataHostFixture();
      final setup = SetupFixture();
      final selected = ValueNotifier(
        controllerFixture(previous, SetupFixture()),
      );
      addTearDown(selected.dispose);
      final records = NoWriteRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: ValueListenableBuilder<ImportedGitRemoteController>(
                  valueListenable: selected,
                  builder: (_, owner, _) => GitRemotePanel(
                    root: owner.root,
                    records: records,
                    controller: owner,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> folders() async {
        await tester.tap(find.text(linked));
        await tester.pumpAndSettle();
        await fillFolders(tester);
      }

      await folders();
      if (stage == read) {
        await tester.tap(find.text(submit));
        await tester.pumpAndSettle();
      }
      final old = action(tester, stage);
      selected.value = ImportedGitRemoteController(
        root: '/different/folder',
        host: next,
        setupStore: setup,
      );
      await tester.pump();
      old();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(setup.loads, 0);
      await folders();
      old();
      await tester.pumpAndSettle();
      expect(find.text(submit), findsOneWidget);
      await tester.tap(find.text(submit));
      await tester.pumpAndSettle();
      expect(previous.requests, isEmpty);
      expect(next.requests, isEmpty);
      expect(setup.loads, 1);
      await tester.tap(find.text(read));
      await tester.pumpAndSettle();
      expect(next.requests.single.root, '/different/folder');
      expect(previous.requests, isEmpty);
    });
  }

  testWidgets('outer route covering nested workspace retires linked consent', (
    tester,
  ) async {
    final host = MetadataHostFixture();
    final owner = controllerFixture(host, SetupFixture());
    final root = GlobalKey<NavigatorState>();
    final records = NoWriteRecords();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: root,
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: GitRemotePanel(
                root: owner.root,
                records: records,
                controller: owner,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text(linked));
    await tester.pumpAndSettle();
    await fillFolders(tester);
    await tester.tap(find.text(submit));
    await tester.pumpAndSettle();
    action(tester, read)();
    unawaited(
      root.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other workspace')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Other workspace'), findsOneWidget);
    expect(host.requests, isEmpty);
    expect(owner.confirming, isFalse);
    root.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text(direct));
    await tester.pumpAndSettle();
    await tester.tap(find.text(read));
    await tester.pumpAndSettle();
    expect(host.requests.single.linked, isFalse);
  });

  for (final stage in ['preparation', 'answer', 'dispatch']) {
    testWidgets('a page covered during $stage retires pending approval', (
      tester,
    ) async {
      final host = MetadataHostFixture();
      final c = controllerFixture(host, SetupFixture());
      await tester.pumpWidget(panel(c));
      final page = tester.element(find.byType(GitRemotePanel));
      void cover() {
        unawaited(
          showDialog<void>(
            context: page,
            builder: (_) => const AlertDialog(title: Text('Another prompt')),
          ),
        );
      }

      if (stage == 'preparation') {
        c.addListener(() {
          if (c.confirming) cover();
        });
        action(tester, direct)();
      } else {
        await tester.tap(find.text(direct));
        await tester.pumpAndSettle();
        void coverDuringDispatch() {
          if (!c.busy) return;
          c.removeListener(coverDuringDispatch);
          cover();
        }

        if (stage == 'dispatch') c.addListener(coverDuringDispatch);
        action(tester, read)();
        if (stage == 'answer') cover();
      }
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
      expect(c.confirming, isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Another prompt'), findsOneWidget);
      Navigator.of(page).pop();
      await tester.pumpAndSettle();
      if (stage == 'dispatch') {
        expect(c.busy, isFalse);
        await tester.tap(find.text(direct));
        await tester.pumpAndSettle();
        expect(host.requests, isEmpty);
        await tester.tap(find.text(read));
        await tester.pumpAndSettle();
        expect(host.requests, hasLength(1));
        expect(c.busy, isFalse);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'a changed records owner retires the pending read with a shared controller',
    (tester) async {
      final host = MetadataHostFixture();
      final c = controllerFixture(host, SetupFixture());
      await tester.pumpWidget(panel(c));
      await tester.tap(find.text(direct));
      await tester.pumpAndSettle();
      final stale = action(tester, read);
      await tester.pumpWidget(panel(c));
      await tester.pumpAndSettle();
      expect(find.text(read), findsNothing);
      stale();
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
      expect(c.confirming, isFalse);
      await tester.tap(find.text(direct));
      await tester.pumpAndSettle();
      await tester.tap(find.text(read));
      await tester.pumpAndSettle();
      expect(host.requests, hasLength(1));
    },
  );

  for (final reply in [read, 'Cancel']) {
    testWidgets('late linked $reply cannot answer a direct prompt', (
      tester,
    ) async {
      final host = MetadataHostFixture();
      final c = controllerFixture(host, SetupFixture());
      await tester.pumpWidget(panel(c));
      final openDirect = action(tester, direct);
      await tester.tap(find.text(linked));
      await tester.pumpAndSettle();
      await fillFolders(tester);
      await tester.tap(find.text(submit));
      await tester.pumpAndSettle();
      final old = action(tester, reply);
      await tester.tap(find.text('Cancel'));
      // The linked dialog is still mounted during its reverse transition.
      await tester.pump();
      openDirect();
      await tester.pump();
      old();
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
      expect(c.confirming, isTrue);
      expect(find.text('Read declared Git remotes?'), findsOneWidget);
      await tester.tap(find.text(read));
      await tester.pumpAndSettle();
      expect(host.requests.single.linked, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final reply in [submit, 'Cancel']) {
    testWidgets('dismissed $reply cannot supply or close a later form', (
      tester,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      await tester.pumpWidget(panel(controllerFixture(host, setup)));
      final open = action(tester, linked);
      open();
      await tester.pumpAndSettle();
      await fillFolders(tester);
      final old = action(tester, reply);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      open();
      await tester.pump();
      old();
      await tester.pumpAndSettle();
      expect(setup.loads, 0);
      expect(find.text('Review linked-worktree folders'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      old();
      expect(host.requests, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final label in [linked, direct, branch]) {
    testWidgets('nested panel blocks queued $label until linked form closes', (
      tester,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final owner = controllerFixture(host, setup);
      final records = NoWriteRecords();
      await tester.pumpWidget(
        MaterialApp(
          home: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: GitRemotePanel(
                  root: owner.root,
                  records: records,
                  controller: owner,
                ),
              ),
            ),
          ),
        ),
      );
      final open = action(tester, linked), delayed = action(tester, label);
      open();
      delayed();
      await tester.pumpAndSettle();
      expect(setup.loads, 0);
      expect(
        find.byType(PublicGitRefScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text(linked));
      await tester.pumpAndSettle();
      await fillFolders(tester);
      await tester.tap(find.text(submit));
      await tester.pumpAndSettle();
      expect(find.text('Read linked-worktree common remotes?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
    });

    testWidgets('queued $label cannot cover a linked form before redraw', (
      tester,
    ) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      await tester.pumpWidget(panel(controllerFixture(host, setup)));
      final open = action(tester, linked), delayed = action(tester, label);
      open();
      delayed();
      await tester.pumpAndSettle();
      expect(find.byType(PublicGitRefScreen), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(host.requests, isEmpty);
      expect(setup.loads, 0);
    });

    testWidgets('queued $label stays with its panel after replacement', (
      tester,
    ) async {
      final first = MetadataHostFixture(), second = MetadataHostFixture();
      final setup = SetupFixture();
      await tester.pumpWidget(panel(controllerFixture(first, setup)));
      final delayed = action(tester, label);
      await tester.pumpWidget(panel(controllerFixture(second, setup)));
      delayed();
      await tester.pumpAndSettle();
      expect(find.byType(PublicGitRefScreen), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(setup.loads, 0);
      await tester.pumpWidget(const SizedBox());
      delayed();
      expect(first.requests, isEmpty);
      expect(second.requests, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('queued branch navigation rechecks pending confirmation', (
    tester,
  ) async {
    final host = MetadataHostFixture();
    final c = controllerFixture(host, SetupFixture());
    await tester.pumpWidget(panel(c));
    final open = action(tester, branch);
    final request = c.prepare()!;
    open();
    await tester.pumpAndSettle();
    expect(find.byType(PublicGitRefScreen), findsNothing);
    await c.inspect(request, confirmed: false);
    await tester.pump();
    await tester.tap(find.text(branch));
    await tester.pumpAndSettle();
    expect(find.byType(PublicGitRefScreen), findsOneWidget);
    expect(host.requests, isEmpty);
  });

  testWidgets(
    'public branch entry opens a separate screen without metadata read',
    (tester) async {
      final host = MetadataHostFixture(), setup = SetupFixture();
      final controller = controllerFixture(host, setup);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                GitRemotePanel(
                  root: controller.root,
                  records: NoWriteRecords(),
                  controller: controller,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Review a public GitHub branch'));
      await tester.tap(find.text('Review a public GitHub branch'));
      await tester.pumpAndSettle();
      expect(find.byType(PublicGitRefScreen), findsOneWidget);
      expect(host.requests, isEmpty);
      expect(setup.loads, 0);
      expect(controller.isDisposed, isFalse);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(PublicGitRefScreen), findsNothing);
      expect(controller.isDisposed, isFalse);
      expect(host.requests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('metadata confirmation blocks public branch navigation', (
    tester,
  ) async {
    final host = MetadataHostFixture();
    final controller = controllerFixture(host, SetupFixture());
    final request = controller.prepare()!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitRemotePanel(
            root: controller.root,
            records: NoWriteRecords(),
            controller: controller,
          ),
        ),
      ),
    );
    final button = find.widgetWithText(
      OutlinedButton,
      'Review a public GitHub branch',
    );
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    expect(host.requests, isEmpty);
    await controller.inspect(request, confirmed: false);
    await tester.pump();
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
    expect(find.byType(PublicGitRefScreen), findsNothing);
    expect(host.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'linked roots form is data only and separate three-folder consent gates read',
    (tester) async {
      final host = MetadataHostFixture(),
          c = controllerFixture(host, SetupFixture());
      host.read = () => Future.value(
        GitRemoteObservation.parse(
          jsonEncode(wire.linkedReply(host.requests.last)),
          request: host.requests.last,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                GitRemotePanel(
                  root: c.root,
                  records: NoWriteRecords(),
                  controller: c,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review linked-worktree remotes'));
      await tester.pumpAndSettle();
      expect(host.requests, isEmpty);
      await tester.enterText(
        find.widgetWithText(TextField, 'Private metadata folder'),
        '/common/worktrees/one',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Common metadata folder'),
        '/common',
      );
      await tester.tap(find.text('Review three folders'));
      await tester.pumpAndSettle();
      expect(find.text('Read linked-worktree common remotes?'), findsOneWidget);
      expect(
        find.text('Private metadata: /common/worktrees/one'),
        findsOneWidget,
      );
      expect(find.text('Common configuration: /common/config'), findsOneWidget);
      expect(host.requests, isEmpty);
      await tester.tap(find.text('Read declarations'));
      await tester.pumpAndSettle();
      expect(host.requests, hasLength(1));
      expect(host.requests.single.linked, isTrue);
      expect(
        find.text('Scope: reviewed linked-worktree common config only.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('cancel linked folder form never prepares or dispatches', (
    tester,
  ) async {
    final h = MetadataHostFixture(), s = SetupFixture();
    final c = controllerFixture(h, s);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitRemotePanel(
            root: c.root,
            records: NoWriteRecords(),
            controller: c,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review linked-worktree remotes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.requests, isEmpty);
    expect(s.loads, 0);
    expect(c.confirming, isFalse);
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
              GitRemotePanel(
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
    await tester.tap(find.text('Read declared remotes'));
    await tester.pumpAndSettle();
    expect(find.text('Read declared Git remotes?'), findsOneWidget);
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
                GitRemotePanel(
                  root: controller.root,
                  records: NoWriteRecords(),
                  controller: controller,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Read declared remotes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read declarations'));
      await tester.pumpAndSettle();
      expect(host.requests, hasLength(1));
      expect(
        find.text('origin: https://example.com/owner/repo'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Repository-local declarations only. Connection, credentials and effective Git configuration remain unverified.',
        ),
        findsOneWidget,
      );
      host.read = () => Future.error(StateError('private-sentinel'));
      await tester.ensureVisible(find.text('Read declared remotes'));
      await tester.tap(find.text('Read declared remotes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read declarations'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Previous reading retained'), findsOneWidget);
      expect(
        find.text('origin: https://example.com/owner/repo'),
        findsOneWidget,
      );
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
          body: GitRemotePanel(
            root: c.root,
            records: NoWriteRecords(),
            controller: c,
          ),
        ),
      ),
    );
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Read declared remotes'),
    );
    expect(button.onPressed, isNull);
    expect(setup.loads, 0);
    expect(host.requests, isEmpty);
  });
  testWidgets('old Stop cannot cancel a later inspection of the same folder', (
    tester,
  ) async {
    final host = MetadataHostFixture();
    final controller = controllerFixture(host, SetupFixture());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitRemotePanel(
            root: controller.root,
            records: NoWriteRecords(),
            controller: controller,
          ),
        ),
      ),
    );

    Future<VoidCallback> start(Completer<GitRemoteObservation> pending) async {
      host.read = () => pending.future;
      await tester.tap(find.text(direct));
      await tester.pumpAndSettle();
      await tester.tap(find.text(read));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      return tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Stop inspection'),
          )
          .onPressed!;
    }

    final first = Completer<GitRemoteObservation>();
    final old = await start(first);
    final saved = sampleObservation();
    first.complete(saved);
    await tester.pumpAndSettle();
    expect(controller.observation, same(saved));
    final second = Completer<GitRemoteObservation>();
    final current = await start(second);
    old();
    expect(host.cancellations, 0);
    expect(controller.stopping, isFalse);
    final nav = Navigator.of(tester.element(find.text('Stop inspection')));
    unawaited(
      nav.push<void>(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    current();
    final coveredCancellations = host.cancellations;
    nav.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    current();
    current();
    expect(host.cancellations, 1);
    second.complete(sampleObservation());
    await tester.pumpAndSettle();
    expect(coveredCancellations, 0);
    expect(controller.busy, isFalse);
    expect(controller.observation, same(saved));
    expect(controller.stale, isTrue);
  });

  testWidgets('busy read has Stop and late cancelled data is discarded', (
    tester,
  ) async {
    final host = MetadataHostFixture(),
        c = controllerFixture(MetadataHostFixture(), SetupFixture());
    c.dispose();
    final controller = controllerFixture(host, SetupFixture());
    final pending = Completer<GitRemoteObservation>();
    host.read = () => pending.future;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitRemotePanel(
            root: controller.root,
            records: NoWriteRecords(),
            controller: controller,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Read declared remotes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read declarations'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Stop inspection'), findsOneWidget);
    await tester.tap(find.text('Stop inspection'));
    await tester.pump();
    pending.complete(sampleObservation());
    await tester.pumpAndSettle();
    expect(find.text('origin: https://example.com/owner/repo'), findsNothing);
    expect(find.textContaining('Inspection cancelled.'), findsOneWidget);
  });
  testWidgets('changed panel context invalidates pending confirmation', (
    tester,
  ) async {
    final firstHost = MetadataHostFixture(), nextHost = MetadataHostFixture();
    final first = controllerFixture(firstHost, SetupFixture());
    final next = ImportedGitRemoteController(
      root: '/different/folder',
      host: nextHost,
      setupStore: SetupFixture(),
    );
    final records = NoWriteRecords();
    Widget screen(ImportedGitRemoteController c) => MaterialApp(
      home: Scaffold(
        body: GitRemotePanel(root: c.root, records: records, controller: c),
      ),
    );
    await tester.pumpWidget(screen(first));
    await tester.tap(find.text('Read declared remotes'));
    await tester.pumpAndSettle();
    final stale = action(tester, read);
    await tester.pumpWidget(screen(next));
    await tester.pumpAndSettle();
    expect(first.isDisposed, isTrue);
    expect(find.text(read), findsNothing);
    stale();
    await tester.pumpAndSettle();
    expect(firstHost.requests, isEmpty);
    expect(nextHost.requests, isEmpty);
    await tester.tap(find.text('Read declared remotes'));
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
              GitRemotePanel(
                root: controller.root,
                records: NoWriteRecords(),
                controller: controller,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Read declared remotes'));
    await tester.tap(find.text('Read declared remotes'));
    await tester.pumpAndSettle();
    expect(find.text('Read declared Git remotes?'), findsOneWidget);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(host.requests, isEmpty);
  });
}
