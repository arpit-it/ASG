// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/html/html_approved_preview_attempt.dart';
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

HtmlApprovedPreviewAttempt value() => HtmlApprovedPreviewAttempt(
  projectId: 'site',
  decision: 'a' * 64,
  id: 'b' * 32,
  started: DateTime.utc(2026, 11, 26),
  finished: null,
  status: HtmlPreviewAttemptStatus.reserved,
  phase: HtmlPreviewAttemptPhase.identity,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    final after = Map.of(r.values)..remove(store.key);
    before.remove(store.key);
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
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      storage = await StudioDatabase.migrate(db, prefs);
      expect(
        HtmlApprovedPreviewAttempt.decode(storage.getString(key)!).status,
        HtmlPreviewAttemptStatus.reserved,
      );
      expect(
        () => StudioDatabase.validate('${key}other', value().encode()),
        throwsFormatException,
      );
      await StoreRef<String, String>('records').record(key).put(db, 'broken');
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      storage = await StudioDatabase.migrate(db, prefs);
      expect(() => storage.getString(key), throwsFormatException);
      expect(
        await StoreRef<String, String>('records').record(key).get(db),
        'broken',
      );
      await db.close();
      await temp.delete(recursive: true);
    },
  );
}
