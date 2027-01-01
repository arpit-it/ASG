// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/models/local_model_config.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider;

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_linked_commit_source_panel.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';

import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_linked_commit_source_controller_test.dart'
    show
        readyHead,
        sourceController,
        SourceHost,
        closeSource,
        readSource,
        sourceInspection;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

class SuppliedSourceAdvisoryController
    extends ImportedLinkedCommitSourceController {
  SuppliedSourceAdvisoryController({
    required super.root,
    required super.head,
    required super.store,
    required super.host,
  });
  final provider = AdvisoryProvider();
  int factories = 0;
  VoidCallback? onCreated;
  ImportedAdvisoryController? lastAdvisory;
  @override
  ImportedAdvisoryController? createAdvisory(
    ProjectInspection inspection, {
    ProviderFactory? createProvider,
  }) {
    lastAdvisory = super.createAdvisory(
      inspection,
      createProvider: (_) {
        factories++;
        return provider;
      },
    );
    onCreated?.call();
    return lastAdvisory;
  }
}

void main() {
  const target = 'Review saved public commit target',
      source = 'Review committed-source read',
      plan = 'Review linked-source planning',
      use = 'Use draft commit target',
      read = 'Read committed source',
      open = 'Open local plan';

  Future<(ImportedLinkedCommitSourceController, SourceHost)> mount(
    WidgetTester t, {
    bool observed = false,
  }) async {
    final records = await indexRecords(), host = SourceHost();
    records.values[PublicGitRefSelectionStore.key('/project')] =
        publicLocalRecord();
    final head = await readyHead(records),
        c = sourceController(records, head, host);
    addTearDown(() => closeSource(c, head));
    if (observed) await readSource(c);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImportedLinkedCommitSourcePanel(
              root: c.root,
              records: records,
              head: head,
              controller: c,
              inspection: sourceInspection,
            ),
          ),
        ),
      ),
    );
    return (c, host);
  }

  VoidCallback entry(WidgetTester t, String label) => t
      .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
      .onPressed!;
  VoidCallback answer(WidgetTester t, String label) => t
      .widget<ButtonStyleButton>(
        find.widgetWithText(
          label == 'Cancel' ? TextButton : FilledButton,
          label,
        ),
      )
      .onPressed!;

  for (final (reason, guidance) in [
    ('object_unavailable', 'Choose a commit available in this checkout'),
    ('unsupported_layout', 'ASG cannot read this repository layout'),
  ]) {
    testWidgets('linked source refusal gives specific recovery for $reason', (
      t,
    ) async {
      final (c, host) = await mount(t, observed: true);
      final prior = c.lastObserved!.recordJson;
      host.refused = true;
      host.refusalReason = reason;
      await readSource(c);
      await t.pumpAndSettle();

      expect(find.textContaining(guidance), findsOneWidget);
      expect(find.textContaining(reason), findsNothing);
      expect(find.text('Completed committed-source read'), findsNothing);
      expect(
        find.text('Previous committed-source read — historical'),
        findsOneWidget,
      );
      expect(c.lastObserved!.recordJson, prior);
      expect(c.canPreparePlanning, isFalse);
      expect(c.canCreateAdvisory, isFalse);
      expect(host.calls, 2);

      await t.enterText(find.byType(TextField).first, 'c' * 40);
      await t.pumpAndSettle();
      expect(find.text('Previous source refusal — historical'), findsOneWidget);
      expect(find.text('Source read refused'), findsNothing);
      expect(c.commit, 'c' * 40);
      host.refused = false;
      entry(t, source)();
      await t.pumpAndSettle();
      expect(host.calls, 2);
      answer(t, read)();
      await t.pumpAndSettle();
      expect(host.calls, 3);
      expect(find.textContaining(guidance), findsNothing);
      expect(find.text('Completed committed-source read'), findsOneWidget);
    });
  }

  testWidgets('saved target changes only the commit draft', (t) async {
    final (c, host) = await mount(t);
    final fields = find.byType(TextField);
    const draft = 'test/b.dart\n\nlib/a.dart\n';
    await t.enterText(fields.last, draft);
    await t.pumpAndSettle();
    final paths = t.widget<TextField>(fields.last).controller!;
    paths.selection = const TextSelection.collapsed(offset: 4);
    final before = paths.value;
    for (final choice in ['Cancel', use]) {
      entry(t, target)();
      await t.pumpAndSettle();
      answer(t, choice)();
      await t.pumpAndSettle();
      expect(paths.value, before);
      expect(c.paths, ['lib/a.dart', 'test/b.dart']);
      expect(c.publicTarget != null, choice == use);
      expect(t.widget<TextField>(fields.first).controller!.text, c.commit);
      expect(host.calls, 0);
    }
    expect(c.commit, c.publicTarget!.commit);
    entry(t, source)();
    await t.pumpAndSettle();
    expect(find.text('test/b.dart'), findsOneWidget);
    expect(find.text('lib/a.dart'), findsOneWidget);
    answer(t, 'Cancel')();
    await t.pumpAndSettle();
    expect(host.calls, 0);
  });

  testWidgets('invalid commit drafts explain review limits without reading', (
    t,
  ) async {
    final (c, host) = await mount(t);
    final field = find.byType(TextField).first;
    String? error() => t.widget<TextField>(field).decoration!.errorText;
    for (final id in ['ab12cdef', 'z' * 40, 'A' * 40, '0' * 40, 'a' * 41]) {
      await t.enterText(field, id);
      await t.pumpAndSettle();
      expect(c.canPrepare, isFalse);
      expect(error(), contains('40 lowercase hexadecimal'));
      expect(t.widget<TextField>(field).controller!.text, id);
    }
    await t.enterText(field, '');
    await t.pumpAndSettle();
    expect(error(), isNull);
    expect(c.canPrepare, isFalse);
    await t.enterText(field, 'a' * 40);
    await t.pumpAndSettle();
    expect(error(), isNull);
    expect(c.canPrepare, isTrue);
    expect(c.paths, ['lib/main.dart']);
    entry(t, source)();
    await t.pumpAndSettle();
    answer(t, 'Cancel')();
    await t.pumpAndSettle();
    expect(host.calls, 0);
  });

  testWidgets('invalid paths explain disabled review until corrected', (
    t,
  ) async {
    final (c, host) = await mount(t);
    final field = find.byType(TextField).last;
    String? error() => t.widget<TextField>(field).decoration!.errorText;
    for (final (draft, message) in [
      ('lib/a.dart\nlib/A.dart', 'Remove duplicate paths'),
      ('lib/a.dart\nlib/a.dart', 'Remove duplicate paths'),
      (
        'lib/a.dart\nlib/b.dart\nlib/c.dart\nlib/d.dart\ntest/e.dart',
        'at most four',
      ),
      ('src/main.dart', 'under lib/ or test/'),
      ('lib/../a.dart', 'under lib/ or test/'),
    ]) {
      await t.enterText(field, draft);
      await t.pumpAndSettle();
      expect(c.canPrepare, isFalse);
      expect(error(), contains(message));
      expect(t.widget<TextField>(field).controller!.text, draft);
    }
    await t.enterText(field, '');
    await t.pumpAndSettle();
    expect(error(), isNull);
    expect(c.canPrepare, isFalse);
    await t.enterText(field, 'lib/a.dart\nlib/b.dart\nlib/c.dart\ntest/d.dart');
    await t.pumpAndSettle();
    expect(error(), isNull);
    expect(c.canPrepare, isTrue);
    expect(entry(t, source), isNotNull);
    expect(host.calls, 0);
  });

  testWidgets('missing committed paths require a corrected review', (t) async {
    final (c, host) = await mount(t, observed: true);
    final prior = c.lastObserved!.recordJson;
    final paths = find.byType(TextField).last;
    await t.enterText(paths, 'lib/main.dart\nlib/untracked.dart');
    host.refused = true;
    host.refusalReason = 'missing_selection';
    await readSource(c);
    await t.pumpAndSettle();

    expect(
      find.textContaining('Every selected path must exist'),
      findsOneWidget,
    );
    expect(find.textContaining('missing_selection'), findsNothing);
    expect(c.paths, ['lib/main.dart', 'lib/untracked.dart']);
    expect(c.canPreparePlanning, isFalse);
    expect(c.canCreateAdvisory, isFalse);
    await t.enterText(paths, 'lib/main.dart');
    entry(t, source)();
    await t.pumpAndSettle();
    answer(t, 'Cancel')();
    await t.pumpAndSettle();
    expect(host.calls, 2);
    expect(c.lastObserved!.recordJson, prior);
    expect(c.canPreparePlanning, isFalse);

    host.refused = false;
    entry(t, source)();
    await t.pumpAndSettle();
    answer(t, read)();
    await t.pumpAndSettle();
    expect(host.calls, 3);
    expect(c.observationCurrent, isTrue);
    expect(c.observation!.observed, isTrue);
    expect(find.textContaining('Every selected path must exist'), findsNothing);
  });

  testWidgets('covering the source panel after approval prevents dispatch', (
    t,
  ) async {
    final (c, host) = await mount(t);
    final ctx = t.element(find.byType(ImportedLinkedCommitSourcePanel));
    entry(t, source)();
    await t.pumpAndSettle();
    void cover() {
      if (!c.busy) return;
      c.removeListener(cover);
      showDialog<void>(
        context: ctx,
        builder: (_) => const AlertDialog(title: Text('Another review')),
      );
    }

    c.addListener(cover);
    answer(t, read)();
    await t.pumpAndSettle();
    expect(find.text('Another review'), findsOneWidget);
    expect(c.store.readBusy, isFalse);
    expect(c.busy, isFalse);
    expect(host.calls, 0);
    Navigator.pop(ctx);
    await t.pumpAndSettle();
    entry(t, source)();
    await t.pumpAndSettle();
    answer(t, read)();
    await t.pumpAndSettle();
    expect(host.calls, 1);
    expect(c.observationCurrent, isTrue);
    expect(c.store.readBusy, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('retained Stop cannot cancel the next source read', (t) async {
    final (owner, host) = await mount(t, observed: true);
    final previous = owner.observation!;
    host.gate = Completer();
    final first = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.pump();
    expect(host.calls, 2);
    final stale = entry(t, 'Stop source read');
    await owner.cancel();
    await first;

    // Start the next read before Flutter rebuilds the Stop button.
    host.gate = Completer();
    final next = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.idle();
    expect(host.calls, 3);
    stale();
    await t.pump();
    expect(host.cancels, 1);
    expect(owner.canStop, isTrue);

    final cleanup = Completer<void>();
    host.onCancel = () => cleanup.future;
    final current = entry(t, 'Stop source read');
    current();
    current();
    await t.pump();
    expect(host.cancels, 2);
    expect(owner.store.readBusy, isTrue);
    expect(owner.canPrepare, isFalse);
    cleanup.complete();
    await next;
    expect(owner.store.readBusy, isFalse);
    expect(owner.observation, same(previous));
    expect(owner.observationCurrent, isFalse);
    expect(owner.canPrepare, isTrue);
    host.gate = null;
    await readSource(owner);
    expect(owner.observationCurrent, isTrue);
    await t.pumpWidget(const SizedBox());
    expect(owner.isDisposed, isTrue);
    expect(current, returnsNormally);
  });

  testWidgets('retained source Stop cannot cancel a planning review', (
    t,
  ) async {
    final (owner, host) = await mount(t);
    host.gate = Completer();
    final first = owner.inspect((await owner.prepare())!, confirmed: true);
    await t.pump();
    final stale = entry(t, 'Stop source read');
    await owner.cancel();
    await first;
    host.gate = null;
    await readSource(owner);
    final planning = owner.preparePlanning(sourceInspection);
    expect(owner.canStop, isTrue);
    stale();
    final review = await planning;
    expect(review, isNotNull);
    expect(owner.observationCurrent, isTrue);
    expect(owner.store.readBusy, isFalse);
    await owner.reviewPlanning(review!, confirmed: false);
    expect(owner.canPreparePlanning, isTrue);
    expect(host.calls, 2);
    expect(host.cancels, 1);
    await t.pumpWidget(const SizedBox());
  });

  for (final (first, reply, second, confirm) in [
    (target, use, source, read),
    (target, 'Cancel', source, read),
    (source, read, target, use),
    (plan, open, source, read),
    (target, use, plan, open),
  ]) {
    testWidgets('dismissed $reply cannot answer $second', (t) async {
      final (c, host) = await mount(
        t,
        observed: first == plan || second == plan,
      );
      final before = host.calls;
      final next = entry(t, second);
      entry(t, first)();
      await t.pumpAndSettle();
      final late = answer(t, reply);
      answer(t, 'Cancel')();
      await t.pump();
      expect(c.confirming, isFalse);
      // The dismissed dialog remains mounted during its exit animation.
      next();
      await t.pump();
      expect(c.confirming, isTrue);
      late();
      await t.pumpAndSettle();
      expect(host.calls, before);
      expect(c.publicTarget, isNull);
      expect(c.confirming, isTrue);
      answer(t, confirm)();
      await t.pumpAndSettle();
      expect(c.confirming, isFalse);
      expect(host.calls, before + (second == source ? 1 : 0));
      if (second == target) expect(c.publicTarget, isNotNull);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (action, title) in [
    (plan, 'Review linked-source planning?'),
    ('Ask about committed source', 'Imported project advisory question'),
    (
      'Ask with repository documents',
      'Review source with repository documents',
    ),
  ]) {
    testWidgets('queued $action cannot follow a replacement read', (t) async {
      final (owner, host) = await mount(t, observed: true);
      final prior = owner.observation;
      final queued = entry(t, action);
      // Read the same commit and paths again before the buttons rebuild.
      await readSource(owner);
      final latest = owner.observation;
      expect(latest, isNot(same(prior)));
      expect(owner.observationCurrent, isTrue);
      queued();
      await t.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(owner.confirming, isFalse);
      expect(owner.store.readBusy, isFalse);

      await t.ensureVisible(find.text(action));
      await t.tap(find.text(action));
      await t.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      if (action == plan) {
        expect(
          find.text('Source request SHA-256: ${owner.resultRequest!.digest}'),
          findsOneWidget,
        );
        await t.tap(find.text('Cancel'));
      } else {
        await t.pageBack();
      }
      await t.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(owner.observation, same(latest));
      expect(owner.canPreparePlanning, isTrue);
      expect(owner.canCreateAdvisory, isTrue);
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 2);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final action in [target, source, plan]) {
    testWidgets('queued $action stays with the rendered owner', (t) async {
      final (old, _) = await mount(t, observed: action == plan);
      final delayed = entry(t, action);
      final (current, host) = await mount(t, observed: action == plan);
      expect(old.isDisposed, isTrue);
      delayed();
      await t.pumpAndSettle();
      expect(current.confirming, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
      final fresh = entry(t, action);
      fresh();
      fresh();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
      answer(t, 'Cancel')();
      await t.pumpAndSettle();
      expect(current.confirming, isFalse);
      expect(host.calls, action == plan ? 1 : 0);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (action, reply) in [(target, use), (source, read), (plan, open)]) {
    testWidgets('disposed $reply is inert', (t) async {
      final (_, host) = await mount(t, observed: action == plan);
      entry(t, action)();
      await t.pumpAndSettle();
      final approve = answer(t, reply), cancel = answer(t, 'Cancel');
      await t.pumpWidget(const SizedBox());
      expect(approve, returnsNormally);
      expect(cancel, returnsNormally);
      expect(host.calls, action == plan ? 1 : 0);
    });
    for (final when in ['entry', 'preparation', 'approval']) {
      testWidgets('covered $action withdraws $when and allows retry', (
        t,
      ) async {
        final (c, host) = await mount(t, observed: action == plan);
        final ctx = t.element(find.byType(ImportedLinkedCommitSourcePanel));
        final start = entry(t, action);
        void cover() {
          showDialog<void>(
            context: ctx,
            builder: (_) => const AlertDialog(title: Text('Another review')),
          );
        }

        if (when == 'entry') {
          cover();
          start();
        } else if (when == 'preparation') {
          void onReady() {
            if (c.confirming) {
              c.removeListener(onReady);
              cover();
            }
          }

          c.addListener(onReady);
          start();
        } else {
          start();
          await t.pumpAndSettle();
          answer(t, reply)();
          cover();
        }
        await t.pumpAndSettle();
        expect(host.calls, action == plan ? 1 : 0);
        expect(c.publicTarget, isNull);
        expect(c.confirming, isFalse);
        expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
        expect(find.text('Another review'), findsOneWidget);
        Navigator.pop(ctx);
        await t.pumpAndSettle();
        entry(t, action)();
        await t.pumpAndSettle();
        expect(c.confirming, isTrue);
        answer(t, 'Cancel')();
        await t.pumpAndSettle();
        expect(c.confirming, isFalse);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      });
    }
  }
  testWidgets(
    'navigation during advisory capture abandons the handoff and allows retry',
    (tester) async {
      final records = await indexRecords();
      await ModelSettingsStore(records).save(const LocalModelConfig());
      final head = await readyHead(records),
          host = SourceHost(),
          c = SuppliedSourceAdvisoryController(
            root: '/project',
            head: head,
            store: ImportedLinkedCommitSourceStore(records),
            host: host,
          );
      c.setCommit('b' * 40);
      c.setPaths(['lib/main.dart']);
      await readSource(c);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
                inspection: sourceInspection,
              ),
            ),
          ),
        ),
      );
      final entry = find.text('Ask about committed source');
      await tester.ensureVisible(entry);
      final navigator = Navigator.of(tester.element(entry));
      c.onCreated = () {
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Cover page')),
          ),
        );
      };
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final abandoned = c.lastAdvisory!;
      expect(find.text('Cover page'), findsOneWidget);
      expect(abandoned.isDisposed, isTrue);
      expect(c.factories, 0);
      c.onCreated = null;
      navigator.pop();
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(c.lastAdvisory, isNot(same(abandoned)));
      expect(find.text('Historical commit: ${'b' * 40}'), findsOneWidget);
      expect(c.factories, 0);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
      await tester.pump();
    },
  );

  testWidgets(
    'production committed source entry navigates with no request until explicit Send',
    (tester) async {
      final records = await indexRecords();
      await ModelSettingsStore(records).save(const LocalModelConfig());
      final head = await readyHead(records),
          host = SourceHost(),
          c = SuppliedSourceAdvisoryController(
            root: '/project',
            head: head,
            store: ImportedLinkedCommitSourceStore(records),
            host: host,
          );
      c.setCommit('b' * 40);
      c.setPaths(['lib/main.dart']);
      await readSource(c);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
                inspection: sourceInspection,
              ),
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Ask about committed source'));
      await tester.tap(find.text('Ask about committed source'));
      await tester.pumpAndSettle();
      expect(c.factories, 0);
      expect(find.text('Historical commit: ${'b' * 40}'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Explain this source.');
      await tester.ensureVisible(find.text('Review and send question'));
      await tester.tap(find.text('Review and send question'));
      await tester.pumpAndSettle();
      expect(c.factories, 0);
      expect(
        find.textContaining('Absolute repository, private/common Git'),
        findsOneWidget,
      );
      await tester.tap(find.text('Send question'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pumpAndSettle();
      expect(c.factories, 1);
      expect(c.provider.calls, 1);
      for (var i = 0; i < 10 && c.lastAdvisory!.busy; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(
        c.lastAdvisory!.saved,
        isNotNull,
        reason:
            'busy=${c.lastAdvisory!.busy} saving=${c.lastAdvisory!.saving} error=${c.lastAdvisory!.error}',
      );
      expect(c.lastAdvisory!.cleanupUncertain, isFalse);
      expect(c.provider.prompt, isNot(contains('/common')));
      expect(host.calls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
      await tester.pump();
    },
  );

  testWidgets(
    'public target review prefills data only and final local read needs separate consent',
    (tester) async {
      final records = await indexRecords();
      records.values[PublicGitRefSelectionStore.key('/project')] =
          publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      expect(
        find.text('Historical public repository: example/repo'),
        findsOneWidget,
      );
      expect(c.commit, 'c' * 40);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.commit, 'c' * 40);
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use draft commit target'));
      await tester.pumpAndSettle();
      expect(c.commit, 'b' * 40);
      expect(c.publicTarget, isNotNull);
      expect(host.calls, 0);
      expect(find.widgetWithText(TextField, 'b' * 40), findsOneWidget);
      await tester.tap(find.text('Review committed-source read'));
      await tester.pumpAndSettle();
      expect(
        find.text('Historical public repository: example/repo'),
        findsOneWidget,
      );
      expect(find.text('Common metadata: /common'), findsOneWidget);
      expect(find.text('Explicit commit: ${'b' * 40}'), findsOneWidget);
      expect(host.calls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.calls, 0);
      await tester.tap(find.text('Review committed-source read'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read committed source'));
      await tester.pumpAndSettle();
      expect(host.calls, 1);
      expect(c.observationCurrent, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );
  testWidgets(
    'changed saved public target after dialog is refused without changing manual draft',
    (tester) async {
      final records = await indexRecords();
      final key = PublicGitRefSelectionStore.key('/project');
      records.values[key] = publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImportedLinkedCommitSourcePanel(
                root: '/project',
                records: records,
                head: head,
                controller: c,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review saved public commit target'));
      await tester.pumpAndSettle();
      records.values.remove(key);
      await tester.tap(find.text('Use draft commit target'));
      await tester.pumpAndSettle();
      expect(c.commit, 'c' * 40);
      expect(c.publicTarget, isNull);
      expect(host.calls, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeSource(c, head);
    },
  );
}
