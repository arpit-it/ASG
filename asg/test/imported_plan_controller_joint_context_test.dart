import 'package:asg/controllers/imported_linked_source_document_plan_controller.dart';
import 'package:asg/controllers/project_instruction_controller.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/saved_linked_source_document_plan_store.dart';

import 'project_instruction_controller_test.dart' show InstructionHost;
import 'imported_linked_commit_source_controller_test.dart'
    show sourceInspection, SourceHost;

// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/views/imported_plan_screen.dart';

import 'imported_linked_source_document_advisory_controller_test.dart'
    show jointControllerFixture, closeJoint;

void main() {
  for (final retired in ['documents', 'source']) {
    test(
      'retirement $retired reentrancy and throwing error handler retain host cleanup',
      () async {
        final (_, source, docs, host, joint) = await jointControllerFixture();
        final plan = joint.preparePlan()!;
        var sourceDisposals = 0;
        (source.host as SourceHost).onDispose = () async {
          sourceDisposals++;
        };
        final signal = retired == 'documents'
            ? docs.retirement
            : source.retirement;
        final oldHandler = FlutterError.onError;
        signal.addListener(() {
          plan.dispose();
          if (retired == 'documents') {
            docs.dispose();
          } else {
            source.dispose();
          }
          throw StateError('retirement listener');
        });
        FlutterError.onError = (_) => throw StateError('error reporter');
        try {
          expect(() {
            if (retired == 'documents') {
              docs.dispose();
            } else {
              source.dispose();
            }
          }, throwsStateError);
        } finally {
          FlutterError.onError = oldHandler;
        }
        await Future<void>.delayed(Duration.zero);
        expect(plan.isDisposed, true);
        if (retired == 'documents') {
          expect(host.disposals, 1);
        } else {
          expect(sourceDisposals, 1);
        }
        closeJoint(joint);
      },
    );
  }

  for (final retired in ['documents', 'source']) {
    testWidgets('owner-first $retired disposal visibly withdraws approval', (
      tester,
    ) async {
      final (_, source, docs, _, joint) = await jointControllerFixture();
      final plan = joint.preparePlan()!;
      await plan.load();
      await plan.saveDraft('Visible approval');
      await plan.decide(true);
      await tester.pumpWidget(
        MaterialApp(home: ImportedPlanScreen(controller: plan)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Approved for captured planning context'),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      if (retired == 'documents') {
        docs.dispose();
      } else {
        source.dispose();
      }
      await tester.pump();
      expect(plan.approved, false);
      expect(
        find.text('Outdated or unavailable context · approval inactive'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      closeJoint(joint);
      await tester.pump();
    });
  }

  test('same-root separately owned documents cannot impersonate original selection', () async {
    final (r, source, _, _, joint) = await jointControllerFixture();
    final original = joint.preparePlan()!;
    final selected =
        (original.store as SavedLinkedSourceDocumentPlanStore).selection;
    final foreign = ProjectInstructionController(
      root: source.root,
      setupStore: RuntimeSetupStore(r),
      host: InstructionHost(),
    );
    await foreign.read(['AGENTS.md'], confirm: (_) async => true);
    expect(
      () => ImportedLinkedSourceDocumentPlanController(
        source: source,
        documents: foreign,
        inspection: sourceInspection,
        store: SavedLinkedSourceDocumentPlanStore(selection: selected),
      ),
      throwsStateError,
    );
    foreign.dispose();
    original.dispose();
    closeJoint(joint);
  });
  test(
    'typed plan owner notifications revoke current approval without reread',
    () async {
      final (_, source, docs, host, joint) = await jointControllerFixture();
      final plan = joint.preparePlan()!;
      final reads = host.reads;
      await plan.load();
      await plan.saveDraft('Joint draft');
      await plan.decide(true);
      expect(plan.approved, true);
      var notices = 0;
      plan.addListener(() => notices++);
      docs.update();
      expect(notices, 1);
      await docs.read(['AGENTS.md'], confirm: (_) async => true);
      expect(plan.approved, false);
      expect(host.reads, reads + 1);
      expect(plan.capturedContext, isNotNull);
      plan.dispose();
      docs.update();
      expect(source.isDisposed, false);
      expect(docs.isDisposed, false);
      closeJoint(joint);
    },
  );
  test(
    'source owner retirement during held commit refuses late publication',
    () async {
      final (r, source, _, _, joint) = await jointControllerFixture();
      final plan = joint.preparePlan()!;
      await plan.load();
      await plan.saveDraft('Before');
      final previous = plan.plan;
      r.gate = Completer<void>();
      final pending = plan.decide(true);
      await Future<void>.delayed(Duration.zero);
      source.dispose();
      r.gate!.complete();
      await pending;
      expect(plan.approved, false);
      expect(plan.plan, same(previous));
      plan.dispose();
      closeJoint(joint);
    },
  );
  for (final action in ['load', 'draft', 'approval']) {
    test(
      'reentrant $action owner notification and retirement are safe',
      () async {
        final (_, _, docs, _, joint) = await jointControllerFixture();
        final plan = joint.preparePlan()!;
        if (action != 'load') {
          await plan.load();
          await plan.saveDraft('Before');
        }
        var fired = false;
        plan.addListener(() {
          if (fired) return;
          fired = true;
          docs.update();
          plan.dispose();
        });
        if (action == 'load') {
          await plan.load();
        }
        if (action == 'draft') {
          await plan.saveDraft('After');
        }
        if (action == 'approval') {
          await plan.decide(true);
        }
        expect(fired, true);
        expect(plan.current, false);
        docs.update();
        closeJoint(joint);
      },
    );
  }
  testWidgets(
    'withdrawn document capture rebuilds safely with separate historical labels',
    (tester) async {
      final (_, _, docs, _, joint) = await jointControllerFixture();
      final plan = joint.preparePlan()!;
      await plan.load();
      await plan.saveDraft('Joint visible');
      await plan.decide(true);
      await tester.pumpWidget(
        MaterialApp(home: ImportedPlanScreen(controller: plan)),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Review separately captured repository documents'),
        findsOneWidget,
      );
      await docs.read(['AGENTS.md'], confirm: (_) async => true);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.text('Outdated or unavailable context · approval inactive'),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.text('Outdated or unavailable context · approval inactive'),
        findsOneWidget,
      );
      expect(find.text('Saved plan: Joint visible'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      closeJoint(joint);
      await tester.pump();
    },
  );
}
