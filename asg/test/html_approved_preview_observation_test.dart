// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/html/html_approved_preview_observation.dart';
import 'package:asg/models/html/html_reviewed_operation_plan.dart';
import 'package:asg/services/html/html_approved_preview_observation_store.dart';
import 'package:asg/services/html/html_reviewed_plan_consent_store.dart';
import 'package:asg/services/html/html_reviewed_plan_preview.dart';
import 'package:asg/services/html/html_reviewed_runner.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/views/html_reviewed_operation_plan_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sembast/sembast_io.dart';

import 'html_reviewed_registration_test.dart' as f;
import 'html_reviewed_plan_consent_test.dart' as g;
import 'html_reviewed_plan_preview_test.dart' as h;
import 'html_reviewed_preview_test.dart' as p;
import 'html_reviewed_operation_plan_controller_test.dart' as c;

class PendingHistoryRecords extends f.Records {
  final entered = Completer<void>();

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) {
    if (gate != null && !entered.isCompleted) entered.complete();
    return super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
  }
}

HtmlApprovedPreviewObservation observation({String project = 'site'}) =>
    HtmlApprovedPreviewObservation(
      projectId: project,
      decision: 'a' * 64,
      at: DateTime.utc(2026, 11, 26),
      files: 2,
      bytes: 100,
    );
int bytes(HtmlReviewedPlanConsentStore s) => s.saved.proposal.files.values
    .fold<int>(0, (n, v) => n + utf8.encode(v).length);
Future<String> approve(HtmlReviewedPlanConsentStore s) async => (await s.save(
  HtmlReviewedOperationPlan.contract,
  approved: true,
  authorize: () {},
)).encode();
HtmlReviewedPlanPreview host(
  HtmlReviewedPlanConsentStore s,
  String pinned,
  p.Preview preview, {
  h.Checker? checker,
}) => HtmlReviewedPlanPreview(
  store: s,
  pinned: pinned,
  observations: HtmlApprovedPreviewObservationStore(s),
  runner: HtmlReviewedRunner(checker: checker ?? h.Checker(), preview: preview),
);
Future<Uri> start(
  HtmlReviewedPlanPreview host,
  HtmlReviewedPlanConsentStore s,
) => host.start(
  directory: s.saved.directory,
  proposal: s.saved.proposal,
  authorizeRead: () {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'strict observation roundtrips and never stores executable or live state',
    () {
      final value = observation();
      expect(
        HtmlApprovedPreviewObservation.decode(value.encode()).encode(),
        value.encode(),
      );
      final v = jsonDecode(value.encode()) as Map<String, dynamic>;
      for (final edit in <Map<String, Object?>>[
        {...v, 'version': 2},
        {...v, 'version': 1.0},
        {...v, 'url': 'http://127.0.0.1/'},
        {...v, 'projectId': '../site'},
        {...v, 'decision': 'bad'},
        {...v, 'files': 1},
        {...v, 'bytes': 140001},
        {...v, 'files': 2.0},
        {...v, 'at': '2026-11-26T00:00:00Z'},
        {...v, 'at': '2019-01-01T00:00:00.000Z'},
      ]) {
        expect(
          () => HtmlApprovedPreviewObservation.decode(jsonEncode(edit)),
          throwsFormatException,
        );
      }
      expect(
        () => HtmlApprovedPreviewObservation.decode(
          value.encode().replaceFirst('{', '{"version":1,'),
        ),
        throwsFormatException,
      );
      expect(
        () => HtmlApprovedPreviewObservation.decode(' ' * 1025),
        throwsFormatException,
      );
    },
  );
  test('conditional observation is separate, exact decision bound and metadata only', () async {
    final records = f.Records();
    final s = await g.fixture(records);
    final pinned = await approve(s);
    final history = HtmlApprovedPreviewObservationStore(
      s,
      now: () => DateTime.utc(2026, 11, 26),
    );
    final before = Map.of(records.values);
    expect(history.read(), isNull);
    await history.save(
      pinned,
      files: s.saved.proposal.files.length,
      bytes: bytes(s),
      authorize: () {},
    );
    expect(
      history.read()!.decision,
      HtmlApprovedPreviewObservationStore.binding(pinned),
    );
    expect(records.values.keys.toSet().difference(before.keys.toSet()), {
      history.key,
    });
    for (final e in before.entries) {
      expect(records.values[e.key], e.value);
    }
    final owner = c.consentOwner(s);
    expect(
      owner.observationStatus,
      contains('Matches the current saved approval'),
    );
    await s.save(
      HtmlReviewedOperationPlan.contract,
      approved: false,
      authorize: () {},
    );
    expect(owner.observationStatus, contains('earlier decision or context'));
    owner.dispose();
    await expectLater(
      history.save(
        pinned,
        files: s.saved.proposal.files.length,
        bytes: bytes(s),
        authorize: () {},
      ),
      throwsStateError,
    );
  });
  test(
    'invalid counts, corrupt history and mismatched project cannot be replaced',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final history = HtmlApprovedPreviewObservationStore(s);
      await expectLater(
        history.save(pinned, files: 2, bytes: 0, authorize: () {}),
        throwsStateError,
      );
      records.values[history.key] = 'broken';
      await expectLater(
        history.save(
          pinned,
          files: s.saved.proposal.files.length,
          bytes: bytes(s),
          authorize: () {},
        ),
        throwsFormatException,
      );
      expect(records.values[history.key], 'broken');
      records.values[history.key] = observation(project: 'other').encode();
      expect(history.read, throwsStateError);
    },
  );
  test('pending shared writer excludes another instance and conflicting context retains prior', () async {
    final records = f.Records();
    final s = await g.fixture(records);
    final pinned = await approve(s);
    final history = HtmlApprovedPreviewObservationStore(s);
    records.gate = Completer();
    final pending = history.save(
      pinned,
      files: s.saved.proposal.files.length,
      bytes: bytes(s),
      authorize: () {},
    );
    expect(history.isSaving, true);
    await expectLater(
      HtmlApprovedPreviewObservationStore(s).save(
        pinned,
        files: s.saved.proposal.files.length,
        bytes: bytes(s),
        authorize: () {},
      ),
      throwsStateError,
    );
    g.setBoard(records, g.board());
    records.gate!.complete();
    await expectLater(pending, throwsStateError);
    expect(history.read(), isNull);
    expect(history.isSaving, false);
  });
  test(
    'actual validated check and passive startup precede durable observation',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = p.Preview();
      final runner = host(s, pinned, preview);
      final history = HtmlApprovedPreviewObservationStore(s);
      final pending = start(runner, s);
      await Future<void>.delayed(Duration.zero);
      expect(preview.starts, 1);
      expect(history.read(), isNull);
      preview.pending.complete(Uri.parse('http://127.0.0.1:123/approved/'));
      await pending;
      expect(history.read(), isNotNull);
      await runner.stop();
      expect(history.read(), isNotNull);
    },
  );
  for (final invalid in [false, true]) {
    test(
      'failed ${invalid ? 'check' : 'startup'} never records success',
      () async {
        final records = f.Records();
        final s = await g.fixture(records);
        final pinned = await approve(s);
        final preview = p.Preview();

        final runner = host(
          s,
          pinned,
          preview,
          checker: h.Checker()..invalid = invalid,
        );
        final result = expectLater(start(runner, s), throwsStateError);
        if (!invalid) {
          await Future<void>.delayed(Duration.zero);
          preview.pending.completeError(StateError('failed'));
        }
        await result;
        expect(HtmlApprovedPreviewObservationStore(s).read(), isNull);
      },
    );
  }
  for (final afterCommit in [false, true]) {
    test(
      'Stop during observation write retains pending ownership afterCommit=$afterCommit',
      () async {
        final records = f.Records();
        final s = await g.fixture(records);
        final pinned = await approve(s);
        final preview = p.Preview();
        h.complete(preview);
        final runner = host(s, pinned, preview);
        final history = HtmlApprovedPreviewObservationStore(s);
        records.gate = Completer();
        final pending = start(runner, s);
        await Future<void>.delayed(Duration.zero);
        expect(history.isSaving, true);
        if (afterCommit) {
          records.afterCommit = () => unawaited(runner.stop());
        } else {
          await runner.stop();
        }
        await expectLater(start(runner, s), throwsStateError);
        records.gate!.complete();
        await expectLater(pending, throwsStateError);
        expect(history.isSaving, false);
        expect(history.read() != null, afterCommit);
        expect(preview.stops, greaterThan(0));
      },
    );
  }
  test(
    'failed observation commit stops preview and preserves previous bytes',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final history = HtmlApprovedPreviewObservationStore(s);
      await history.save(
        pinned,
        files: s.saved.proposal.files.length,
        bytes: bytes(s),
        authorize: () {},
      );
      final before = Map.of(records.values);
      records.fail = true;
      final preview = p.Preview();
      h.complete(preview);
      final runner = host(s, pinned, preview);
      await expectLater(start(runner, s), throwsStateError);
      expect(preview.stops, greaterThan(0));
      expect(records.values, before);
    },
  );
  test(
    'corrupt prior observation refuses before any runner read or preview',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final history = HtmlApprovedPreviewObservationStore(s);
      records.values[history.key] = 'broken';
      final preview = p.Preview();
      final checker = h.Checker();
      final runner = host(s, pinned, preview, checker: checker);
      await expectLater(start(runner, s), throwsFormatException);
      expect(checker.calls, 0);
      expect(preview.starts, 0);
    },
  );
  test('disposal during observation commit prevents URL success and permits settled retry', () async {
    final records = f.Records();
    final s = await g.fixture(records);
    final pinned = await approve(s);
    final preview = p.Preview();
    h.complete(preview);
    final runner = host(s, pinned, preview);
    final owner = HtmlReviewedPreviewController(
      proposal: s.saved.proposal,
      directory: s.saved.directory,
      authorizeSource: () {},
      preview: runner,
    );
    records.gate = Completer();
    final pending = owner.confirm();
    await Future<void>.delayed(Duration.zero);
    expect(HtmlApprovedPreviewObservationStore(s).isSaving, true);
    owner.dispose();
    records.gate!.complete();
    await pending;
    expect(owner.url, isNull);
    expect(preview.stops, greaterThan(0));
    expect(HtmlApprovedPreviewObservationStore(s).read(), isNull);
  });
  test(
    'native database reopens strict observation and quarantines bad bytes',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'asg_approved_observation_',
      );
      final path = '${temp.path}/records.db';
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var db = await databaseFactoryIo.openDatabase(path);
      var storage = await StudioDatabase.migrate(db, prefs);
      final records = f.Records();
      final initial = await g.fixture(records);
      final pinned = await approve(initial);
      for (final e in records.values.entries) {
        await storage.setString(e.key, e.value);
      }
      HtmlReviewedPlanConsentStore consent() => HtmlReviewedPlanConsentStore(
        storage,
        project: initial.project,
        saved: initial.saved,
      );
      var history = HtmlApprovedPreviewObservationStore(consent());
      await history.save(
        pinned,
        files: initial.saved.proposal.files.length,
        bytes: bytes(initial),
        authorize: () {},
      );
      final raw = history.read()!.encode();
      final key = history.key;
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      storage = await StudioDatabase.migrate(db, prefs);
      history = HtmlApprovedPreviewObservationStore(consent());
      expect(history.read()!.encode(), raw);
      expect(
        () => StudioDatabase.validate('${key}other', raw),
        throwsFormatException,
      );
      await StoreRef<String, String>('records').record(key).put(db, 'broken');
      await db.close();
      db = await databaseFactoryIo.openDatabase(path);
      storage = await StudioDatabase.migrate(db, prefs);
      history = HtmlApprovedPreviewObservationStore(consent());
      expect(history.read, throwsFormatException);
      expect(
        await StoreRef<String, String>('records').record(key).get(db),
        'broken',
      );
      expect(StudioStore(storage).load().single.id, initial.project.id);
      await db.close();
      await temp.delete(recursive: true);
    },
  );
  for (final narrow in [false, true]) {
    testWidgets('reopened historical summary is metadata only narrow=$narrow', (
      tester,
    ) async {
      tester.view.physicalSize = Size(narrow ? 320 : 1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = f.Records();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      await HtmlApprovedPreviewObservationStore(s).save(
        pinned,
        files: s.saved.proposal.files.length,
        bytes: bytes(s),
        authorize: () {},
      );
      final before = Map.of(records.values);
      final owner = c.consentOwner(s);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
            child: child!,
          ),
          home: HtmlReviewedOperationPlanScreen(controller: owner),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Historical approved passive startup'),
        findsOneWidget,
      );
      expect(find.textContaining('No resume authority'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(records.values, before);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('unreadable observation warns and retains bytes on opening', (
    tester,
  ) async {
    final records = f.Records();
    final s = await g.fixture(records);
    final history = HtmlApprovedPreviewObservationStore(s);
    records.values[history.key] = 'broken';
    await tester.pumpWidget(
      MaterialApp(
        home: HtmlReviewedOperationPlanScreen(controller: c.consentOwner(s)),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Approved preview history is unavailable'),
      findsOneWidget,
    );
    expect(records.values[history.key], 'broken');
    await tester.pumpWidget(const SizedBox());
  });
  test(
    'elapsed deadline while history write is pending prevents success',
    () async {
      final records = PendingHistoryRecords();
      final s = await g.fixture(records);
      final pinned = await approve(s);
      final preview = p.Preview();
      h.complete(preview);
      final runner = host(s, pinned, preview);
      final owner = HtmlReviewedPreviewController(
        proposal: s.saved.proposal,
        directory: s.saved.directory,
        authorizeSource: () {},
        preview: runner,
        deadline: const Duration(seconds: 2),
      );
      records.gate = Completer();
      final pending = owner.confirm();
      // Establish the pending transaction before waiting for expiry. Startup
      // includes real filesystem reads and need not finish within 10 ms on CI.
      await records.entered.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(owner.busy, true);
      expect(owner.url, isNull);
      records.gate!.complete();
      await pending;
      expect(owner.url, isNull);
      expect(HtmlApprovedPreviewObservationStore(s).read(), isNull);
      expect(preview.stops, greaterThan(0));
      owner.dispose();
    },
  );
  test(
    'production review handoff includes the consent-bound history store',
    () async {
      final records = f.Records();
      final s = await g.fixture(records);
      await approve(s);
      final owner = c.consentOwner(s);
      owner.review(HtmlReviewedOperationPlan.contract);
      final session = owner.prepareApprovedPreview();
      expect(session, isNotNull);
      expect(
        (session!.preview as HtmlReviewedPlanPreview).observations!.consent,
        s,
      );
      expect(HtmlApprovedPreviewObservationStore(s).read(), isNull);
      owner.dispose();
    },
  );
}
