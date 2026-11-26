// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/html/html_reviewed_plan_preview.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';

import 'html_reviewed_plan_preview_test.dart' as host;
import 'html_reviewed_preview_test.dart' as preview;

import 'package:asg/models/html/html_approved_preview_attempt.dart';
import 'package:asg/models/html/html_approved_preview_attempt_journal.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/services/html/html_approved_preview_attempt_store.dart';
import 'package:asg/services/html/html_approved_preview_observation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sembast/sembast_io.dart';

import 'html_approved_preview_observation_test.dart' as o;
import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;

HtmlApprovedPreviewAttempt value([String project = 'site']) =>
    HtmlApprovedPreviewAttempt(
      projectId: project,
      decision: 'a' * 64,
      id: 'b' * 32,
      started: DateTime.utc(2026, 11, 26),
      finished: null,
      status: HtmlPreviewAttemptStatus.reserved,
      phase: HtmlPreviewAttemptPhase.identity,
    );
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in ['full', 'corrupt', 'uncertain']) {
    test('$mode journal refuses before identity or preview dispatch', () async {
      final records = f.Records();
      final consent = await g.fixture(records);
      final pin = await o.approve(consent);
      final attempts = HtmlApprovedPreviewAttemptStore(consent);
      if (mode == 'full') {
        final entries = List.generate(
          HtmlApprovedPreviewAttemptJournal.maxAttempts,
          (i) => HtmlApprovedPreviewAttempt(
            projectId: consent.saved.projectId,
            decision: 'a' * 64,
            id: i.toRadixString(16).padLeft(32, '0'),
            started: DateTime.utc(2026, 11, 26),
            finished: null,
            status: HtmlPreviewAttemptStatus.reserved,
            phase: HtmlPreviewAttemptPhase.identity,
          ),
        );
        records.values[attempts.key] = entries.last.encode();
        records.values[attempts.journalKey] = HtmlApprovedPreviewAttemptJournal(
          projectId: consent.saved.projectId,
          attempts: entries,
        ).encode();
      } else if (mode == 'corrupt') {
        records.values[attempts.journalKey] = 'broken';
      } else {
        records.afterCommit = () => throw StateError('uncertain');
      }
      final before = Map.of(records.values);
      final checker = host.Checker();
      final transport = preview.Preview();
      final operation = HtmlReviewedPlanPreview(
        store: consent,
        pinned: pin,
        attempts: attempts,
        runner: HtmlReviewedRunner(checker: checker, preview: transport),
      );
      await expectLater(
        operation.start(
          directory: consent.saved.directory,
          proposal: consent.saved.proposal,
          authorizeRead: () {},
        ),
        throwsA(anything),
      );
      expect(checker.calls, 0);
      expect(transport.starts, 0);
      expect(operation.running, false);
      if (mode == 'uncertain') {
        expect(
          attempts.readJournal().attempts.single.status,
          HtmlPreviewAttemptStatus.reserved,
        );
        expect(
          attempts.readJournal().attempts.single.encode(),
          attempts.read()!.encode(),
        );
      } else {
        expect(records.values, before);
      }
    });
  }
  test('strict metadata rejects unknown fields, duplicate keys, times and impossible states', () {
    final raw = value().encode();
    expect(HtmlApprovedPreviewAttempt.decode(raw).encode(), raw);
    final v = jsonDecode(raw) as Map<String, dynamic>;
    for (final edit in <Map<String, Object?>>[
      {...v, 'version': 1.0},
      {...v, 'projectId': '../site'},
      {...v, 'decision': 'bad'},
      {...v, 'id': 'bad'},
      {...v, 'url': 'http://127.0.0.1/'},
      {...v, 'pid': 123},
      {...v, 'started': '2026-11-26T00:00:00Z'},
      {...v, 'finished': '2026-11-25T00:00:00.000Z'},
      {...v, 'status': 'running'},
      {...v, 'phase': 'shell'},
      {...v, 'status': 'failed'},
      {...v, 'phase': 'preview'},
    ]) {
      expect(
        () => HtmlApprovedPreviewAttempt.decode(jsonEncode(edit)),
        throwsFormatException,
      );
    }
    expect(
      () => HtmlApprovedPreviewAttempt.decode(
        raw.replaceFirst('{', '{"version":1,'),
      ),
      throwsFormatException,
    );
    expect(
      () => HtmlApprovedPreviewAttempt.decode(' ' * 2049),
      throwsFormatException,
    );
  });
  test('only owned handle settles after revocation; last success and all other bytes survive', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final success = HtmlApprovedPreviewObservationStore(s);
    await success.save(
      pin,
      files: s.saved.proposal.files.length,
      bytes: o.bytes(s),
      authorize: () {},
    );
    final store = HtmlApprovedPreviewAttemptStore(s);
    final handle = await store.reserve(pin, () {});
    await s.save(
      HtmlReviewedOperationPlan.contract,
      approved: false,
      authorize: () {},
    );
    final before = Map.of(r.values);
    final other = HtmlApprovedPreviewAttemptStore(s);
    await expectLater(
      other.finish(
        handle,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.identity,
      ),
      throwsStateError,
    );
    await store.finish(
      handle,
      status: HtmlPreviewAttemptStatus.interrupted,
      phase: HtmlPreviewAttemptPhase.preview,
    );
    expect(store.read()!.status, HtmlPreviewAttemptStatus.interrupted);
    final after = Map.of(r.values)
      ..remove(store.key)
      ..remove(store.journalKey);
    before.remove(store.key);
    before.remove(store.journalKey);
    expect(after, before);
    await expectLater(
      store.finish(
        handle,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.identity,
      ),
      throwsStateError,
    );
  });
  test('replacement reservation defeats stale completion and corrupt bytes are never replaced', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final old = HtmlApprovedPreviewAttemptStore(s);
    final first = await old.reserve(pin, () {});
    final next = HtmlApprovedPreviewAttemptStore(s);
    final second = await next.reserve(pin, () {});
    expect(first.value.id, isNot(second.value.id));
    await expectLater(
      old.finish(
        first,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.identity,
      ),
      throwsStateError,
    );
    expect(next.read()!.id, second.value.id);
    r.values[next.key] = 'broken';
    final before = Map.of(r.values);
    await expectLater(
      HtmlApprovedPreviewAttemptStore(s).reserve(pin, () {}),
      throwsFormatException,
    );
    expect(r.values, before);
  });
  test('pending writes exclude other stores and after-commit errors preserve unknown reservation', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final store = HtmlApprovedPreviewAttemptStore(s);
    r.gate = Completer<void>();
    final pending = store.reserve(pin, () {});
    await expectLater(
      HtmlApprovedPreviewAttemptStore(s).reserve(pin, () {}),
      throwsStateError,
    );
    r.afterCommit = () => throw StateError('uncertain');
    r.gate!.complete();
    await expectLater(pending, throwsStateError);
    expect(store.isSaving, false);
    expect(store.read()!.status, HtmlPreviewAttemptStatus.reserved);
    expect(store.readJournal().attempts.last.encode(), store.read()!.encode());
  });
  test('terminal after-commit uncertainty retains committed metadata and refuses stale retry', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final store = HtmlApprovedPreviewAttemptStore(s);
    final handle = await store.reserve(pin, () {});
    r.afterCommit = () => throw StateError('uncertain');
    await expectLater(
      store.finish(
        handle,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.preview,
      ),
      throwsStateError,
    );
    final bytes = r.values[store.key];
    expect(store.read()!.status, HtmlPreviewAttemptStatus.failed);
    expect(store.readJournal().attempts.last.encode(), bytes);
    r.afterCommit = null;
    await expectLater(
      store.finish(
        handle,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.preview,
      ),
      throwsStateError,
    );
    expect(r.values[store.key], bytes);
  });
  test(
    'legacy latest is seeded and two settlements retain prior bytes',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final store = HtmlApprovedPreviewAttemptStore(s);
      r.values[store.key] = value(s.saved.projectId).encode();
      final first = await store.reserve(pin, () {});
      await store.finish(
        first,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.identity,
      );
      final prior = store
          .readJournal()
          .attempts
          .map((e) => e.encode())
          .toList();
      final second = await store.reserve(pin, () {});
      await store.finish(
        second,
        status: HtmlPreviewAttemptStatus.interrupted,
        phase: HtmlPreviewAttemptPhase.preview,
      );
      final entries = store.readJournal().attempts;
      expect(entries.length, 3);
      expect(entries.take(2).map((e) => e.encode()), prior);
      expect(entries.first.encode(), value(s.saved.projectId).encode());
      expect(entries.last.encode(), store.read()!.encode());
    },
  );
  test(
    'full or corrupt journal refuses reservation without changing records',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final store = HtmlApprovedPreviewAttemptStore(s);
      final entries = List.generate(
        HtmlApprovedPreviewAttemptJournal.maxAttempts,
        (i) => HtmlApprovedPreviewAttempt(
          projectId: s.saved.projectId,
          decision: 'a' * 64,
          id: i.toRadixString(16).padLeft(32, '0'),
          started: DateTime.utc(2026, 11, 26),
          finished: null,
          status: HtmlPreviewAttemptStatus.reserved,
          phase: HtmlPreviewAttemptPhase.identity,
        ),
      );
      r.values[store.key] = entries.last.encode();
      r.values[store.journalKey] = HtmlApprovedPreviewAttemptJournal(
        projectId: s.saved.projectId,
        attempts: entries,
      ).encode();
      var before = Map.of(r.values);
      await expectLater(store.reserve(pin, () {}), throwsFormatException);
      expect(r.values, before);
      r.values[store.journalKey] = 'broken';
      before = Map.of(r.values);
      await expectLater(store.reserve(pin, () {}), throwsFormatException);
      expect(r.values, before);
    },
  );
  test(
    'journal conflict before commit cannot publish latest reservation',
    () async {
      final r = f.Records();
      final s = await g.fixture(r);
      final pin = await o.approve(s);
      final store = HtmlApprovedPreviewAttemptStore(s);
      r.beforeCommit = () {
        r.values[store.journalKey] = 'external change';
      };
      await expectLater(store.reserve(pin, () {}), throwsStateError);
      expect(r.values[store.key], isNull);
      expect(r.values[store.journalKey], 'external change');
      expect(store.isSaving, false);
    },
  );
  test('changed journal alone defeats owned settlement', () async {
    final r = f.Records();
    final s = await g.fixture(r);
    final pin = await o.approve(s);
    final store = HtmlApprovedPreviewAttemptStore(s);
    final handle = await store.reserve(pin, () {});
    r.values[store.journalKey] = 'broken';
    final before = Map.of(r.values);
    await expectLater(
      store.finish(
        handle,
        status: HtmlPreviewAttemptStatus.failed,
        phase: HtmlPreviewAttemptPhase.identity,
      ),
      throwsStateError,
    );
    expect(r.values, before);
  });
  test(
    'native database reopens reserved metadata and quarantines corrupt bytes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final temp = await Directory.systemTemp.createTemp('asg-attempt-db-');
      final path = '${temp.path}/records.db';
      var db = await databaseFactoryIo.openDatabase(path);
      var storage = await StudioDatabase.migrate(db, prefs);
      final key = '${HtmlApprovedPreviewAttempt.prefix}site';
      await storage.setString(key, value().encode());
      final journalKey = '${HtmlApprovedPreviewAttemptJournal.prefix}site';
      final journal = HtmlApprovedPreviewAttemptJournal(
        projectId: 'site',
        attempts: [value()],
      ).encode();
      await storage.setString(journalKey, journal);
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      storage = await StudioDatabase.migrate(db, prefs);
      expect(
        HtmlApprovedPreviewAttempt.decode(storage.getString(key)!).status,
        HtmlPreviewAttemptStatus.reserved,
      );
      expect(storage.getString(journalKey), journal);
      expect(
        () => StudioDatabase.validate('${journalKey}other', journal),
        throwsFormatException,
      );
      expect(
        () => StudioDatabase.validate('${key}other', value().encode()),
        throwsFormatException,
      );
      await StoreRef<String, String>('records').record(key).put(db, 'broken');
      await StoreRef<String, String>('records')
          .record(journalKey)
          .put(db, 'broken journal');
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      storage = await StudioDatabase.migrate(db, prefs);
      expect(() => storage.getString(key), throwsFormatException);
      expect(() => storage.getString(journalKey), throwsFormatException);
      expect(
        await StoreRef<String, String>('records').record(journalKey).get(db),
        'broken journal',
      );
      expect(
        await StoreRef<String, String>('records').record(key).get(db),
        'broken',
      );
      await db.close();
      await temp.delete(recursive: true);
    },
  );
}
