// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/saved_candidate_recovery_controller.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/candidate_verification_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'candidate_reopen_context_test.dart' show reopenFixture;
import 'candidate_reopen_context_store_test.dart' show startReopen;
import 'saved_candidate_recovery_native_acceptance_test.dart'
    show ReopenInspectionHost;
import 'planning_conversation_test.dart' show project;

class HeldNativeCommit implements ConditionalRecordStorage {
  HeldNativeCommit(this.source, this.after);
  final StudioDatabase source;
  final bool after;
  final entered = Completer<void>(), release = Completer<void>();
  Map<String, String>? updates;
  int attempts = 0;
  @override
  String? getString(String k) => source.getString(k);
  @override
  Future<bool> setString(String k, String v) => source.setString(k, v);
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    attempts++;
    this.updates = Map.of(updates);
    if (!after) {
      entered.complete();
      await release.future;
    }
    await source.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (after) {
      entered.complete();
      await release.future;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final after in [false, true]) {
    test('native recovery closes afterDurableCommit=$after', () async {
      final f = await reopenFixture();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final folder = await Directory.systemTemp.createTemp(
        'asg-native-ack-close-',
      );
      final dbPath = '${folder.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(dbPath);
      SavedCandidateRecoveryController? recovery;
      HeldNativeCommit? held;
      try {
        var native = await StudioDatabase.migrate(db, prefs);
        for (final e in f.records.values.entries) {
          await native.setString(e.key, e.value);
        }
        final journal = CandidateVerificationStore(native, project.id);
        final initial = await startReopen(f, journal, records: native);
        await journal.checkpoint(
          initial.snapshot.copy(pendingOperation: 'resolve'),
          () {},
        );
        await db.close();
        db = await databaseFactoryIo.openDatabase(dbPath);
        native = await StudioDatabase.migrate(db, prefs);
        Future<Map<String, String>> snapshot() async => {
          for (final row in await StoreRef<String, String>('records').find(db))
            row.key: row.value,
        };
        held = HeldNativeCommit(native, after);
        final hosts = <ReopenInspectionHost>[];
        recovery = SavedCandidateRecoveryController(
          project: project,
          records: held,
          selectedSession: AgentSessionStore(
            held,
            project,
          ).load(f.session.sessionId)!,
          runNumber: initial.number,
          createHost: () {
            final host = ReopenInspectionHost();
            hosts.add(host);
            return host;
          },
        );
        await recovery.open();
        expect(recovery.error, isNull);
        final candidate = recovery.candidate!;
        // Establish a real existing private diagnostic: retry cannot replay pending work.
        await candidate.verify(approved: true);
        expect(hosts.last.verifications, 0);
        final priorError = candidate.error;
        expect(priorError, isNotNull);
        final before = await snapshot();
        expect(before['studio.generation.v1.${project.id}'], isNotNull);
        expect(held.attempts, 0);
        var notices = 0;
        candidate.addListener(() => notices++);
        final saving = candidate.acknowledgeStopped(candidate.history.last);
        await held.entered.future;
        candidate.dispose();
        final closedNotices = notices;
        held.release.complete();
        await saving;
        expect(candidate.error, priorError);
        expect(notices, closedNotices);
        expect(candidate.busy, false);
        expect(held.attempts, 1);
        final actual = await snapshot();
        final durable = await StudioDatabase.migrate(db, prefs);
        final retained = CandidateVerificationStore(
          durable,
          project.id,
        ).load().runs.last;
        if (after) {
          expect(actual, {...before, ...held.updates!});
          expect(retained.finished, true);
          expect(
            CandidateVerificationStore(
              durable,
              project.id,
            ).acknowledgementFor(retained),
            isNotNull,
          );
        } else {
          expect(actual, before);
          expect(retained.finished, false);
          expect(
            CandidateVerificationStore(
              durable,
              project.id,
            ).acknowledgementFor(retained),
            isNull,
          );
        }
        expect(retained.snapshot.pendingOperation, 'resolve');
        expect(retained.snapshot.steps, isEmpty);
        expect(
          actual['studio.generation.v1.${project.id}'],
          before['studio.generation.v1.${project.id}'],
        );
        expect(
          hosts.every((h) => h.verifications == 0 && h.operations.isEmpty),
          true,
        );
      } finally {
        if (held != null && !held.release.isCompleted) held.release.complete();
        recovery?.dispose();
        await db.close();
        await folder.delete(recursive: true);
      }
    });
  }
}
