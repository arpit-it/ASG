// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/source_review_controller.dart';
import 'package:asg/models/repair_attempt.dart';
import 'package:asg/models/selected_repair_request.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'planning_conversation_test.dart' show project;
import 'selected_repair_request_test.dart' show selectedRepairFixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('late history results cannot overwrite a newer page or notify after disposal', () async {
    final f = await selectedRepairFixture();
    SharedPreferences.setMockInitialValues({});
    final pending = <Completer<SelectedRepairHistory>>[];
    final owner = SourceReviewController(
      project: project,
      generated: f.proposed.failure.snapshot,
      records: PreferenceRecords(await SharedPreferences.getInstance()),
      selectedSession: f.origin.requestSession,
      readSelectedRepairHistory: (_) {
        final read = Completer<SelectedRepairHistory>();
        pending.add(read);
        return read.future;
      },
    );
    var notifications = 0;
    owner.addListener(() => notifications++);
    final latest = owner.refreshSelectedRepairHistory();
    final page = SelectedRepairHistory([], omittedProjectAttempts: 1);
    pending[1].complete(page);
    await latest;
    pending.first.completeError(StateError('stale'));
    await Future<void>.delayed(Duration.zero);
    expect(owner.selectedRepairHistory, same(page));
    expect(owner.selectedRepairHistoryError, isNull);
    final retired = owner.refreshSelectedRepairHistory();
    owner.dispose();
    pending.last.complete(SelectedRepairHistory([], omittedProjectAttempts: 0));
    await retired;
    expect(owner.selectedRepairHistory, same(page));
    expect(notifications, 1);
  });
  test(
    'reload observes peer repair and origin without changing execution inputs',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = await databaseFactoryMemory.openDatabase('repair-peer');
      addTearDown(db.close);
      final reader = await StudioDatabase.migrate(db, prefs);
      final writer = await StudioDatabase.migrate(db, prefs);
      final f = await selectedRepairFixture();
      final owner = SourceReviewController(
        project: project,
        generated: f.proposed.failure.snapshot,
        records: reader,
        selectedSession: f.origin.requestSession,
      );
      addTearDown(owner.dispose);
      await owner.refreshSelectedRepairHistory();
      expect(owner.selectedRepairHistory!.entries, isEmpty);
      final key = 'studio.repairAttempts.v1.${project.id}';
      final slot = StoreRef<String, String>('records').record(key);
      final raw = jsonEncode(RepairAttemptJournal([f.proposed]).toJson());
      await writer.setString(key, raw);
      await owner.refreshSelectedRepairHistory();
      expect(owner.selectedRepairHistory!.entries.single.origin, isNull);
      expect(owner.selectedRepairHistory!.entries.single.reference, isNull);
      await writer.setString(f.origin.storageKey, f.origin.encode());
      await owner.refreshSelectedRepairHistory();
      final page = owner.selectedRepairHistory!;
      expect(page.entries.single.origin!.boardTaskId, f.origin.boardTaskId);
      expect(page.entries.single.reference, isNotNull);
      expect(reader.getString(key), isNull);
      expect(owner.proposal, isNull);
      await slot.put(db, 'private broken journal');
      await owner.refreshSelectedRepairHistory();
      expect(owner.selectedRepairHistory, same(page));
      expect(owner.selectedRepairHistoryError, isNotNull);
      expect(owner.selectedRepairHistoryError, isNot(contains('private')));
      await slot.delete(db);
      await owner.refreshSelectedRepairHistory();
      expect(owner.selectedRepairHistoryError, isNull);
      expect(owner.selectedRepairHistory!.entries, isEmpty);
      expect(await slot.get(db), isNull);
    },
  );
}
