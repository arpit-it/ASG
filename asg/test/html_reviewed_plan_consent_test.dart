// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/services/html/html_reviewed_plan_consent_store.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sembast/sembast_io.dart';

import 'html_reviewed_registration_test.dart' as f;

Future<HtmlReviewedPlanConsentStore> fixture(f.Records records) async {
  final saved = f.saved();
  final project = await HtmlReviewedProjectStore(records)
      .register(saved, 'Reviewed', authorize: () {});
  return HtmlReviewedPlanConsentStore(
    records,
    project: project,
    saved: saved,
    now: () => DateTime.utc(2026, 11, 26, 8),
  );
}

RequirementsBoard board({String title = 'Site'}) => RequirementsBoard(
  revision: 1,
  requirements: [
    ProjectRequirement(id: 'R1', title: title, acceptance: 'Readable'),
  ],
  tasks: [
    DevelopmentTask(
      id: 'T1',
      requirementId: 'R1',
      title: 'Check',
      status: TaskStatus.done,
    ),
    DevelopmentTask(
      id: 'T2',
      requirementId: 'R1',
      title: 'Preview',
      dependencies: ['T1'],
      status: TaskStatus.done,
    ),
  ],
);
String mapped() {
  final v = jsonDecode(HtmlReviewedOperationPlan.contract.split('\n')[1]);
  v['tasks'][0]['boardTaskId'] = 'T1';
  v['tasks'][1]['boardTaskId'] = 'T2';
  return '```asg-reviewed-html-plan\n${jsonEncode(v)}\n```';
}

void setBoard(f.Records records, RequirementsBoard value) {
  records.values[RequirementsStore.key(f.saved().projectId)] = jsonEncode(
    value.toJson(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('explicit approve and revoke persist separately with no source or fixed consent grant', () async {
    final records = f.Records();
    final store = await fixture(records);
    final before = Map.of(records.values);
    expect(store.read(), isNull);
    expect(records.values, before);
    final approved = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    expect(store.loadCurrent()!.encode(), approved.encode());
    expect(store.requireApproved(approved.encode()).approved, true);
    for (final e in before.entries) {
      expect(records.values[e.key], e.value);
    }
    expect(records.values.keys.toSet().difference(before.keys.toSet()), {
      store.key,
    });
    expect(
      () => PlanApprovalStore(records).requireCurrentApproval(store.project),
      throwsStateError,
    );
    final revoked = await store.save(
      approved.content,
      approved: false,
      authorize: () {},
    );
    expect(revoked.approved, false);
    expect(store.loadCurrent()!.approved, false);
    expect(() => store.requireApproved(approved.encode()), throwsStateError);
  });
  test('authored tasks require complete mapping and dependency order even when Done', () async {
    final records = f.Records();
    final store = await fixture(records);
    setBoard(records, board());
    await expectLater(
      store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      ),
      throwsStateError,
    );
    expect(store.read(), isNull);
    final value = await store.save(mapped(), approved: true, authorize: () {});
    expect(store.loadCurrent(content: mapped())!.encode(), value.encode());
    final reversed = mapped()
        .replaceAll('"T1"', '"TEMP"')
        .replaceAll('"T2"', '"T1"')
        .replaceAll('"TEMP"', '"T2"');
    await expectLater(
      store.save(reversed, approved: true, authorize: () {}),
      throwsFormatException,
    );
    expect(store.read()!.encode(), value.encode());
  });
  test('same revision content and exact graph changes invalidate consent without overwriting it', () async {
    final records = f.Records();
    final store = await fixture(records);
    setBoard(records, board());
    final value = await store.save(mapped(), approved: true, authorize: () {});
    expect(store.loadCurrent(content: '${mapped()}\n'), isNull);
    setBoard(records, board(title: 'Changed'));
    expect(store.loadCurrent(), isNull);
    expect(() => store.requireApproved(value.encode()), throwsStateError);
    expect(store.read()!.encode(), value.encode());
  });
  test(
    'changed registration or malformed decisions refuse without replacement',
    () async {
      final records = f.Records();
      final store = await fixture(records);
      final value = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      records.values[HtmlReviewedProjectStore.key(store.saved.projectId)] = f
          .saved(model: 'changed')
          .encode();
      expect(() => store.loadCurrent(), throwsStateError);
      expect(store.read()!.encode(), value.encode());
      records.values[store.key] = 'broken';
      final before = Map.of(records.values);
      await expectLater(
        store.save(value.content, approved: true, authorize: () {}),
        throwsFormatException,
      );
      expect(records.values, before);
    },
  );
  test(
    'failed and revoked conditional writes retain last durable decision',
    () async {
      final records = f.Records();
      final store = await fixture(records);
      final value = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      records.fail = true;
      await expectLater(
        store.save(value.content, approved: false, authorize: () {}),
        throwsStateError,
      );
      expect(store.read()!.encode(), value.encode());
      records.fail = false;
      await expectLater(
        store.save(
          value.content,
          approved: false,
          authorize: () => throw StateError('stopped'),
        ),
        throwsStateError,
      );
      expect(store.read()!.encode(), value.encode());
    },
  );
  test(
    'pending write refuses changed context at actual commit boundary',
    () async {
      final records = f.Records();
      final store = await fixture(records);
      records.gate = Completer<void>();
      final pending = store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      setBoard(records, RequirementsBoard(revision: 1));
      records.gate!.complete();
      await expectLater(pending, throwsStateError);
      expect(store.read(), isNull);
    },
  );
  test(
    'source authorization changing the board cannot grant a commit',
    () async {
      final records = f.Records();
      final store = await fixture(records);
      final commits = records.commits;
      await expectLater(
        store.save(
          HtmlReviewedOperationPlan.contract,
          approved: true,
          authorize: () => setBoard(records, RequirementsBoard(revision: 1)),
        ),
        throwsStateError,
      );
      expect(store.read(), isNull);
      expect(records.commits, commits);
    },
  );
  test('postcommit context change retains recoverable bytes but never current permission', () async {
    final records = f.Records();
    final store = await fixture(records);
    records.afterCommit = () =>
        setBoard(records, RequirementsBoard(revision: 1));
    await expectLater(
      store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      ),
      throwsStateError,
    );
    expect(store.read(), isNotNull);
    expect(store.loadCurrent(), isNull);
    expect(
      () => store.requireApproved(store.read()!.encode()),
      throwsStateError,
    );
  });
  test('native decision survives reopen and corruption is quarantined without project loss', () async {
    final root = await Directory.systemTemp.createTemp('asg_reviewed_consent_');
    final path = '${root.path}/records.db';
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase(path);
    var records = await StudioDatabase.migrate(db, preferences);
    final saved = f.saved();
    final project = await HtmlReviewedProjectStore(records)
        .register(saved, 'Reviewed', authorize: () {});
    var store = HtmlReviewedPlanConsentStore(
      records,
      project: project,
      saved: saved,
    );
    final value = await store.save(
      HtmlReviewedOperationPlan.contract,
      approved: true,
      authorize: () {},
    );
    final key = store.key;
    expect(
      () => StudioDatabase.validate(
        key,
        jsonEncode({...value.toJson(), 'content': 'broken graph'}),
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate('${key}other', value.encode()),
      throwsFormatException,
    );
    await db.close();
    db = await databaseFactoryIo.openDatabase(path);
    records = await StudioDatabase.migrate(db, preferences);
    store = HtmlReviewedPlanConsentStore(
      records,
      project: project,
      saved: saved,
    );
    expect(store.requireApproved(value.encode()).encode(), value.encode());
    await db.close();
    db = await databaseFactoryIo.openDatabase(path);
    await StoreRef<String, String>('records').record(key).put(db, 'broken');
    await db.close();
    db = await databaseFactoryIo.openDatabase(path);
    records = await StudioDatabase.migrate(db, preferences);
    store = HtmlReviewedPlanConsentStore(
      records,
      project: project,
      saved: saved,
    );
    expect(() => store.read(), throwsFormatException);
    expect(StudioStore(records).load().single.id, project.id);
    expect(
      HtmlReviewedProjectStore(records).resolve(project)!.encode(),
      saved.encode(),
    );
    expect(
      await StoreRef<String, String>('records').record(key).get(db),
      'broken',
    );
    await db.close();
    await root.delete(recursive: true);
  });
  test(
    'well-shaped record containing a malformed graph cannot be overwritten',
    () async {
      final records = f.Records();
      final store = await fixture(records);
      final value = await store.save(
        HtmlReviewedOperationPlan.contract,
        approved: true,
        authorize: () {},
      );
      final corrupt = jsonEncode({
        ...value.toJson(),
        'content': 'broken graph',
      });
      records.values[store.key] = corrupt;
      expect(() => store.read(), throwsFormatException);
      await expectLater(
        store.save(
          HtmlReviewedOperationPlan.contract,
          approved: true,
          authorize: () {},
        ),
        throwsFormatException,
      );
      expect(records.values[store.key], corrupt);
    },
  );
}
