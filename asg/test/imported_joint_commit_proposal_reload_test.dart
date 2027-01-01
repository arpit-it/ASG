// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/imported_joint_commit_proposal_controller.dart';
import 'package:asg/services/imported_joint_commit_proposal_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_joint_commit_proposal_test.dart' show comparisonRecord;

class _DelayedRecords extends ProposalRecords
    implements JointProposalHistoryStorage {
  final refreshGate = Completer<void>();

  @override
  Future<void> refreshJointProposal(String root) => refreshGate.future;
}

void main() {
  for (final dispose in [false, true]) {
    test(
      'abandoned joint reload releases the lease, dispose=$dispose',
      () async {
        final records = _DelayedRecords();
        final proposal = comparisonRecord();
        records.values[ImportedJointCommitProposalStore.key(proposal.root)] =
            proposal.encode();
        final store = ImportedJointCommitProposalStore(records);
        final owner = ImportedJointCommitProposalController.history(
          root: proposal.root,
          store: store,
        );
        final loading = owner.load();
        expect(store.readBusy, isTrue);
        if (dispose) {
          owner.dispose();
        } else {
          addTearDown(owner.dispose);
          owner.stopAction!();
        }
        records.refreshGate.complete();
        await loading;
        expect(store.readBusy, isFalse);
        expect(owner.saved, isNull);
        expect(owner.canReviewOriginalCopy, isFalse);
        if (!dispose) {
          await owner.load();
          expect(owner.saved?.encode(), proposal.encode());
          expect(owner.canReviewOriginalCopy, isFalse);
        }
      },
    );
  }

  test('joint proposal follows peer saves, corruption, repair and removal without approval', () async {
    final dir = await Directory.systemTemp.createTemp('joint-proposal-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryIo.openDatabase('${dir.path}/app.db');
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final writer = await StudioDatabase.migrate(db, prefs);
    final reader = await StudioDatabase.migrate(db, prefs);
    final proposal = comparisonRecord();
    final key = ImportedJointCommitProposalStore.key(proposal.root);
    final row = StoreRef<String, String>('records').record(key);
    final owner = ImportedJointCommitProposalController.history(
      root: proposal.root,
      store: ImportedJointCommitProposalStore(reader),
    );
    addTearDown(owner.dispose);
    Future<void> reload(String? expected, {bool damaged = false}) async {
      await owner.load();
      expect(owner.error, damaged ? isNotNull : isNull);
      expect(owner.saved?.encode(), expected);
      expect(owner.canPreview, isFalse);
      expect(owner.canSave, isFalse);
      expect(owner.canReviewOriginalCopy, isFalse);
      expect(await row.get(db), damaged ? '{' : expected);
    }

    await reload(null);
    await writer.setString(key, proposal.encode());
    await reload(proposal.encode());
    await row.put(db, '{');
    await reload(null, damaged: true);
    await writer.setString(key, proposal.encode());
    await reload(proposal.encode());
    await row.delete(db);
    await reload(null);
  });
}
