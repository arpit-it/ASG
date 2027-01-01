// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/session_proposal_request.dart';
import 'package:asg/services/session_proposal_request_store.dart';
import 'package:asg/controllers/source_review_controller.dart';
import 'package:asg/models/repair_attempt.dart';
import 'package:asg/models/selected_repair_request.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_proposal_request_test.dart' show requestMetadata;
import 'planning_conversation_test.dart' show project;
import 'selected_repair_request_test.dart' show selectedRepairFixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('late history results cannot overwrite a newer page or notify after disposal', () async {
    final f = await selectedRepairFixture();
    SharedPreferences.setMockInitialValues({});
    final initial = <Completer<List<SessionProposalRequest>>>[];
    final pending = <Completer<SelectedRepairHistory>>[];
    final owner = SourceReviewController(
      project: project,
      generated: f.proposed.failure.snapshot,
      records: PreferenceRecords(await SharedPreferences.getInstance()),
      selectedSession: f.origin.requestSession,
      readRequestHistory: (_) {
        final read = Completer<List<SessionProposalRequest>>();
        initial.add(read);
        return read.future;
      },
      readSelectedRepairHistory: (_) {
        final read = Completer<SelectedRepairHistory>();
        pending.add(read);
        return read.future;
      },
    );
    var notifications = 0;
    owner.addListener(() => notifications++);
    final newest = owner.refreshRequestHistory();
    initial[1].complete(const []);
    await newest;
    initial.first.completeError(StateError('obsolete'));
    final latest = owner.refreshSelectedRepairHistory();
    final page = SelectedRepairHistory([], omittedProjectAttempts: 1);
    pending[1].complete(page);
    await latest;
    pending.first.completeError(StateError('stale'));
    await Future<void>.delayed(Duration.zero);
    expect(owner.selectedRepairHistory, same(page));
    expect(owner.selectedRepairHistoryError, isNull);
    expect(owner.requestHistoryError, isNull);
    final lateInitial = owner.refreshRequestHistory();
    final retired = owner.refreshSelectedRepairHistory();
    owner.dispose();
    pending.last.complete(SelectedRepairHistory([], omittedProjectAttempts: 0));
    initial.last.completeError(StateError('retired'));
    await lateInitial;
    expect(owner.requestHistoryError, isNull);
    await retired;
    expect(owner.selectedRepairHistory, same(page));
    expect(notifications, 2);
  });
  test('reload observes peer initial request, repair and origin without changing execution inputs', () async {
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
    final sid = f.origin.requestSession.sessionId;
    final requests = SessionProposalRequestStore(writer, project.id, sid);
    final reserved = SessionProposalRequest.fromJson({
      ...requestMetadata().toJson(),
      'sessionId': sid,
      'projectId': project.id,
    });
    await writer.setString(
      requests.key,
      SessionProposalRequestJournal([reserved]).encode(),
    );
    expect(requests.load().requests, hasLength(1));
    await owner.refreshRequestHistory();
    expect(
      owner.requestHistory.single.status,
      SessionProposalRequestStatus.reserved,
    );
    expect(reader.getString(requests.key), isNull);
    final initial = StoreRef<String, String>('records').record(requests.key);
    await initial.put(db, 'private malformed request');
    await owner.refreshRequestHistory();
    expect(owner.requestHistory, hasLength(1));
    expect(owner.requestHistoryError, isNotNull);
    expect(owner.requestHistoryError, isNot(contains('private')));
    await initial.delete(db);
    await owner.refreshRequestHistory();
    expect(owner.requestHistory, isEmpty);
    expect(owner.requestHistoryError, isNull);
    expect(owner.proposal, isNull);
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
  });
}
