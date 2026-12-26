// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/html_reviewed_registration_controller.dart';
import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/saved_reviewed_html.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/html/html_project_store.dart';
import 'package:asg/services/html/html_source_proposer.dart';
import 'package:asg/services/html/html_reviewed_source_check.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sembast/sembast_io.dart';

import 'html_planning_test.dart' as html;
import 'html_source_proposer_test.dart' show Provider;

class Records implements ConditionalRecordStorage {
  final values = <String, String>{};
  int commits = 0;
  bool fail = false;
  Completer<void>? gate;
  void Function()? beforeCommit;
  void Function()? afterCommit;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    await gate?.future;
    beforeCommit?.call();
    authorize();
    if (fail || expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    values.addAll(updates);
    afterCommit?.call();
  }
}

class Checker implements HtmlReviewedSourceChecker {
  @override
  bool supported = true;
  bool fail = false;
  int calls = 0;
  Completer<void>? gate;
  @override
  Future<HtmlReviewedSourceCheck> check({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) async {
    calls++;
    await gate?.future;
    authorizeRead();
    if (fail) throw StateError('changed bytes');
    return const HtmlReviewedSourceCheck(files: 2, bytes: 40);
  }
}

HtmlSourceProposal source({String? model}) => HtmlSourceProposal.decode(
  jsonEncode({
    'summary': 'Reviewed site',
    'files': {
      'index.html': '<!doctype html><h1>Reviewed</h1>',
      'styles.css': 'h1 { color: green; }',
    },
  }),
  responseModel: model,
);
SavedReviewedHtml saved({
  String id = 'reviewed-fixture',
  String directory = '/tmp/reviewed-site',
  bool edited = false,
  String? model,
}) => SavedReviewedHtml(
  projectId: id,
  directory: directory,
  proposal: source(model: model),
  locallyEdited: edited,
);
HtmlReviewedRegistrationController controller(
  Records records,
  Checker checker, {
  void Function()? authorize,
  Duration deadline = const Duration(seconds: 10),
}) => HtmlReviewedRegistrationController(
  proposal: source(),
  directory: '/tmp/reviewed-site',
  locallyEdited: false,
  authorizeSource: authorize ?? () {},
  store: HtmlReviewedProjectStore(records),
  checker: checker,
  deadline: deadline,
);
void prepare(HtmlReviewedRegistrationController c) {
  c.editName('Reviewed project');
  c.prepareReview();
  expect(c.review, isNotNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final afterCommit in [false, true]) {
    test(
      'elapsed registration rejects late ${afterCommit ? 'publication' : 'commit authority'}',
      () async {
        final records = Records();
        void delay() {
          final elapsed = Stopwatch()..start();
          while (elapsed.elapsedMilliseconds < 60) {}
        }

        if (afterCommit) {
          records.afterCommit = delay;
        } else {
          records.beforeCommit = delay;
        }
        final c = controller(
          records,
          Checker(),
          deadline: const Duration(milliseconds: 20),
        );
        prepare(c);
        await c.confirm(c.review!);
        expect(c.registeredProject, isNull);
        expect(c.error, contains('deadline'));
        expect(c.busy, false);
        expect(records.values.isNotEmpty, afterCommit);
        // Committed records remain recoverable; an uncommitted attempt can retry.
        if (!afterCommit) {
          records.beforeCommit = null;
          prepare(c);
          await c.confirm(c.review!);
          expect(c.registeredProject, isNotNull);
        }
        c.dispose();
      },
    );
  }
  test(
    'slow source authority cannot dispatch overdue registration check',
    () async {
      var slow = false;
      final records = Records();
      final checker = Checker();
      final c = controller(
        records,
        checker,
        deadline: const Duration(milliseconds: 20),
        authorize: () {
          if (!slow) return;
          final elapsed = Stopwatch()..start();
          while (elapsed.elapsedMilliseconds < 60) {}
        },
      );
      prepare(c);
      slow = true;
      await c.confirm(c.review!);
      expect(checker.calls, 0);
      expect(records.commits, 0);
      expect(c.registeredProject, isNull);
      expect(c.error, contains('deadline'));
      c.dispose();
    },
  );
  test('strict saved snapshot roundtrip preserves source identity and local-edit label', () {
    for (final model in [
      null,
      'Qwen3.8-27B-4bit',
      '\u{1F680}'.padLeft(256, 'm'),
    ]) {
      final s = saved(model: model, edited: true);
      final decoded = SavedReviewedHtml.decode(s.encode());
      expect(decoded.proposal.files, s.proposal.files);
      expect(decoded.proposal.responseModel, model);
      expect(decoded.locallyEdited, true);
      expect(() => decoded.proposal.files.clear(), throwsUnsupportedError);
    }
    final original = jsonDecode(saved().encode()) as Map<String, dynamic>;
    for (final key in original.keys) {
      final missing = Map<String, dynamic>.of(original)..remove(key);
      expect(
        () => SavedReviewedHtml.decode(jsonEncode(missing)),
        throwsFormatException,
      );
    }
    for (final change in [
      {'schemaVersion': 1.0},
      {'schemaVersion': 2},
      {'adapterId': 'asg-static-html-v1'},
      {'runnerId': 'foreign'},
      {'runnerVersion': '2.0.0'},
      {'projectId': '../bad'},
      {'directory': '/tmp/../site'},
      {'locallyEdited': 'true'},
      {'extra': true},
    ]) {
      expect(
        () => SavedReviewedHtml.decode(jsonEncode({...original, ...change})),
        throwsFormatException,
      );
    }
    expect(
      () => SavedReviewedHtml.decode(
        saved().encode().replaceFirst(
          '"schemaVersion":1',
          '"schemaVersion":1,"schemaVersion":1',
        ),
      ),
      throwsFormatException,
    );
    for (final model in [
      false,
      1,
      '',
      ' ',
      'M\n',
      '\u{1F680}'.padLeft(257, 'm'),
    ]) {
      if (model is String) {
        expect(() => saved(model: model), throwsFormatException);
      }
      final bad = Map<String, dynamic>.from(original['proposal'] as Map)
        ..['responseModel'] = model;
      expect(
        () => SavedReviewedHtml.decode(
          jsonEncode({...original, 'proposal': bad}),
        ),
        throwsFormatException,
      );
    }
  });
  for (final unit in [0xd800, 0xdfff]) {
    test('new reviewed HTML rejects unmatched model ID unit $unit', () {
      final model = 'M${String.fromCharCode(unit)}';
      expect(() => saved(model: model), throwsFormatException);
    });
    test(
      'restore rejects escaped model ID unit $unit and retains the record',
      () async {
        final records = Records();
        final store = HtmlReviewedProjectStore(records);
        final project = await store.register(
          saved(),
          'Saved',
          authorize: () {},
        );
        final key = HtmlReviewedProjectStore.key(project.id);
        records.values[key] = saved().encode().replaceFirst(
          '"responseModel":null',
          '"responseModel":"M\\u${unit.toRadixString(16)}"',
        );
        final before = Map.of(records.values);
        expect(() => store.resolve(project), throwsFormatException);
        expect(records.values, before);
      },
    );
  }
  test('atomic registration preserves unrelated/fixed metadata and refuses duplicates or conflict without replacement', () async {
    final r = Records()..values['unrelated'] = 'preserve';
    final store = HtmlReviewedProjectStore(r);
    final p = await store.register(
      saved(model: 'reported-model'),
      'Reviewed',
      authorize: () {},
    );
    expect(store.resolve(p)!.proposal.responseModel, 'reported-model');
    expect(r.values['unrelated'], 'preserve');
    expect(r.getString(HtmlStarterStore.key), isNull);
    final before = Map.of(r.values);
    await expectLater(
      store.register(saved(id: 'second'), 'Duplicate', authorize: () {}),
      throwsStateError,
    );
    expect(r.values, before);
    final failed = Records()..fail = true;
    await expectLater(
      HtmlReviewedProjectStore(failed)
          .register(saved(), 'Failed', authorize: () {}),
      throwsStateError,
    );
    expect(failed.values, isEmpty);
    final conflict = Records()..gate = Completer();
    final pending = HtmlReviewedProjectStore(conflict)
        .register(saved(), 'Conflict', authorize: () {});
    final failure = expectLater(pending, throwsStateError);
    conflict.values[HtmlProjectStore.projectsKey] = '[]';
    conflict.gate!.complete();
    await failure;
    expect(conflict.values, {HtmlProjectStore.projectsKey: '[]'});
  });
  test('new registration succeeds even though its own project-list write revokes original review', () async {
    final r = Records()..values.addAll((await html.seed()).values);
    final provider = Provider();
    final owner = HtmlSourceReviewController(
      project: html.project,
      records: r,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
    );
    final request = owner.request('Recorded fixture source');
    provider.stream.add(
      jsonEncode({'summary': source().summary, 'files': source().files}),
    );
    await provider.stream.close();
    await request;
    final displayed = owner.proposal!;
    final c = HtmlReviewedRegistrationController(
      proposal: displayed,
      directory: '/tmp/reviewed-site',
      locallyEdited: false,
      authorizeSource: () => owner.authorizeProposal(displayed),
      store: HtmlReviewedProjectStore(r),
      checker: Checker(),
    );
    prepare(c);
    await c.confirm(c.review!);
    expect(c.error, isNull);
    expect(c.registeredProject, isNotNull);
    expect(() => owner.authorizeProposal(displayed), throwsStateError);
    expect(
      HtmlReviewedProjectStore(r).resolve(c.registeredProject!)!.proposal.files,
      displayed.files,
    );
    c.dispose();
    owner.dispose();
  });
  test('exact review, explicit confirmation, read failure and persistence failure keep records', () async {
    final r = Records();
    final check = Checker();
    final c = controller(r, check);
    prepare(c);
    expect(check.calls, 0);
    expect(r.commits, 0);
    final old = c.review!;
    c.editName('Changed');
    await c.confirm(old);
    expect(r.commits, 0);
    c.prepareReview();
    check.fail = true;
    await c.confirm(c.review!);
    expect(c.error, isNotNull);
    expect(r.values, isEmpty);
    check.fail = false;
    r.fail = true;
    c.prepareReview();
    await c.confirm(c.review!);
    expect(c.error, isNotNull);
    expect(r.values, isEmpty);
    r.fail = false;
    c.prepareReview();
    await c.confirm(c.review!);
    expect(c.registeredProject?.name, 'Changed');
    c.dispose();
  });
  for (final action in ['stop', 'dispose', 'source-change']) {
    test(
      '$action during identity read revokes commit and excludes overlap',
      () async {
        final r = Records();
        final check = Checker()..gate = Completer();
        var fresh = true;
        final c = controller(
          r,
          check,
          authorize: () {
            if (!fresh) throw StateError('stale');
          },
        );
        prepare(c);
        final review = c.review!;
        final pending = c.confirm(review);
        await c.confirm(review);
        expect(check.calls, 1);
        if (action == 'stop') c.stop();
        if (action == 'dispose') c.dispose();
        if (action == 'source-change') fresh = false;
        check.gate!.complete();
        await pending;
        expect(r.values, isEmpty);
        expect(r.commits, 0);
        expect(c.registeredProject, isNull);
        if (!c.isDisposed) c.dispose();
      },
    );
  }
  test('Stop during pending transaction refuses mutation', () async {
    final r = Records()..gate = Completer();
    final c = controller(r, Checker());
    prepare(c);
    final pending = c.confirm(c.review!);
    await Future<void>.delayed(Duration.zero);
    expect(r.commits, 1);
    c.stop();
    r.gate!.complete();
    await pending;
    expect(r.values, isEmpty);
    expect(c.registeredProject, isNull);
    c.dispose();
  });
  test('disposal after an already-committed registration retains recovery record without late publication', () async {
    final r = Records();
    final c = controller(r, Checker());
    r.afterCommit = c.dispose;
    prepare(c);
    await c.confirm(c.review!);
    expect(c.isDisposed, true);
    expect(c.registeredProject, isNull);
    expect(StudioStore(r).load().length, 1);
    final project = StudioStore(r).load().single;
    expect(HtmlReviewedProjectStore(r).resolve(project), isNotNull);
  });
  testWidgets(
    'deadline retains ownership until read returns and permits a fresh retry',
    (tester) async {
      final r = Records();
      final check = Checker()..gate = Completer();
      final c = controller(r, check, deadline: const Duration(seconds: 1));
      prepare(c);
      final pending = c.confirm(c.review!);
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      expect(c.error, contains('deadline'));
      c.prepareReview();
      expect(c.review, isNull);
      check.gate!.complete();
      await pending;
      expect(c.busy, false);
      expect(c.error, contains('request has returned'));
      expect(r.values, isEmpty);
      c.dispose();
    },
  );
  test('native database close/reopen preserves separate registration and exact snapshot', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final temp = await Directory.systemTemp.createTemp(
      'asg-reviewed-registration-',
    );
    addTearDown(() => temp.delete(recursive: true));
    var db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    var r = await StudioDatabase.migrate(db, prefs);
    final p = await HtmlReviewedProjectStore(r)
        .register(saved(model: 'reported-model'), 'Saved', authorize: () {});
    await db.close();
    db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    addTearDown(() => db.close());
    r = await StudioDatabase.migrate(db, prefs);
    expect(
      HtmlReviewedProjectStore(r).resolve(p)!.encode(),
      saved(model: 'reported-model').encode(),
    );
    expect(StudioStore(r).load().single.id, p.id);
    expect(r.getString(HtmlStarterStore.key), isNull);
  });
  test('database validates exact reviewed binding and quarantines corrupt sidecar without losing unrelated records', () async {
    final value = saved().encode();
    StudioDatabase.validate(
      HtmlReviewedProjectStore.key('reviewed-fixture'),
      value,
    );
    expect(
      () => StudioDatabase.validate(
        HtmlReviewedProjectStore.key('foreign'),
        value,
      ),
      throwsFormatException,
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final temp = await Directory.systemTemp.createTemp(
      'asg-reviewed-quarantine-',
    );
    addTearDown(() => temp.delete(recursive: true));
    var db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    var records = await StudioDatabase.migrate(db, prefs);
    final p = await HtmlReviewedProjectStore(records)
        .register(saved(), 'Retained', authorize: () {});
    final key = HtmlReviewedProjectStore.key(p.id);
    await StoreRef<String, String>('records')
        .record(key)
        .put(db, 'damaged reviewed fixture');
    await db.close();
    db = await databaseFactoryIo.openDatabase('${temp.path}/records.db');
    addTearDown(() => db.close());
    records = await StudioDatabase.migrate(db, prefs);
    expect(StudioStore(records).load().single.id, p.id);
    expect(
      () => HtmlReviewedProjectStore(records).resolve(p),
      throwsFormatException,
    );
    await expectLater(
      HtmlReviewedProjectStore(records)
          .register(saved(), 'Retry', authorize: () {}),
      throwsFormatException,
    );
    expect(
      await StoreRef<String, String>('records').record(key).get(db),
      'damaged reviewed fixture',
    );
  });
}
