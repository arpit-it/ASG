import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_joint_commit_copy_recheck_controller.dart';
import 'package:asg/services/imported_joint_commit_copy_recheck_store.dart';
import 'package:asg/views/imported_commit_copy_recheck_screen.dart';

import 'imported_commit_copy_recheck_controller_test.dart' as direct;

import 'package:asg/views/imported_linked_commit_copy_recheck_screen.dart';

import 'imported_linked_commit_copy_recheck_controller_test.dart' as linked;
import 'imported_linked_commit_copy_recheck_store_test.dart'
    show linkedRecheckRecords;

import 'package:asg/views/imported_joint_commit_copy_recheck_screen.dart';

import 'imported_joint_commit_copy_recheck_controller_test.dart' as joint;
import 'imported_joint_commit_copy_recheck_store_test.dart'
    show jointRecheckRecords;

void main() {
  testWidgets(
    'direct recheck cancels before dispatch when covered and allows retry',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await direct.recheckRecords();
      final host = direct.RecheckHost();
      final owner = direct.recheckController(records, host);
      await t.pumpWidget(
        MaterialApp(home: ImportedCommitCopyRecheckScreen(controller: owner)),
      );
      await t.pumpAndSettle();
      final nav = Navigator.of(
        t.element(find.byType(ImportedCommitCopyRecheckScreen)),
      );
      void cover() {
        if (!owner.busy) return;
        owner.removeListener(cover);
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
      }

      owner.addListener(cover);
      Future<void> read() async {
        await t.tap(find.text('Recheck current copy'));
        await t.pumpAndSettle();
      }

      await read();
      expect(find.text('Other page'), findsOneWidget);
      expect(owner.busy, isFalse);
      expect(host.calls, 0);
      nav.pop();
      await t.pumpAndSettle();
      await owner.load();
      await t.pumpAndSettle();
      await read();
      expect(host.calls, 1);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'linked recheck cancels before dispatch when covered and allows retry',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await linkedRecheckRecords();
      final host = linked.LinkedRecheckHost();
      final owner = linked.linkedRecheckController(records, host);
      await t.pumpWidget(
        MaterialApp(
          home: ImportedLinkedCommitCopyRecheckScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      final nav = Navigator.of(
        t.element(find.byType(ImportedLinkedCommitCopyRecheckScreen)),
      );
      void cover() {
        if (!owner.busy) return;
        owner.removeListener(cover);
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
      }

      owner.addListener(cover);
      Future<void> read() async {
        await t.tap(find.text('Read all copy contents once'));
        await t.pumpAndSettle();
      }

      await read();
      expect(find.text('Other page'), findsOneWidget);
      expect(owner.busy, isFalse);
      expect(host.calls, 0);
      nav.pop();
      await t.pumpAndSettle();
      await owner.load();
      await t.pumpAndSettle();
      await read();
      expect(host.calls, 1);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'joint recheck cancels before dispatch when covered and allows retry',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 2600);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final records = await jointRecheckRecords();
      final host = joint.JointRecheckHost();
      final owner = ImportedJointCommitCopyRecheckController(
        root: '/project',
        store: ImportedJointCommitCopyRecheckStore(records),
        host: host,
        recheckId: () => '1' * 32,
      );
      await t.pumpWidget(
        MaterialApp(
          home: ImportedJointCommitCopyRecheckScreen(controller: owner),
        ),
      );
      await t.pumpAndSettle();
      final nav = Navigator.of(
        t.element(find.byType(ImportedJointCommitCopyRecheckScreen)),
      );
      void cover() {
        if (!owner.busy) return;
        owner.removeListener(cover);
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
      }

      owner.addListener(cover);
      Future<void> read() async {
        await t.tap(find.text('Read all copy contents once'));
        await t.pumpAndSettle();
        await t.tap(find.text('Confirm read-only check'));
        await t.pumpAndSettle();
      }

      await read();
      expect(find.text('Other page'), findsOneWidget);
      expect(owner.busy, isFalse);
      expect(host.calls, 0);
      nav.pop();
      await t.pumpAndSettle();
      await owner.load();
      await t.pumpAndSettle();
      await read();
      expect(host.calls, 1);
      await t.pumpWidget(const SizedBox());
    },
  );
}
