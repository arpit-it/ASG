// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_plan_check_controller.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/html/html_operation_plan.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/html_source_check.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/services/html/html_starter_runner.dart';
import 'package:asg/services/html/html_source_check.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Standalone in-memory fixtures: no native-containing test imports.
class CheckRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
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
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('conflict');
    }
    authorize();
    values.addAll(updates);
  }
}

const project = StudioProject(
  id: 'html-check',
  name: 'Site',
  description: 'Local site',
  type: 'HTML',
  platforms: ['Web'],
  location: '/fixture/site',
);
const checked = HtmlSourceCheck(files: 5, bytes: 123);

class Checker implements HtmlSourceChecker {
  bool available = true;
  int calls = 0;
  void Function()? authorize;
  final pending = Completer<HtmlSourceCheck>();
  @override
  bool get supported => available;
  @override
  Future<HtmlSourceCheck> check({
    required String directory,
    required HtmlSiteInput input,
    required void Function() authorizeRead,
  }) {
    calls++;
    authorize = authorizeRead;
    authorizeRead();
    return pending.future;
  }
}

Future<CheckRecords> seed({bool approved = false}) async {
  final records = CheckRecords();
  await StudioStore(records).save([project]);
  records.values[HtmlStarterStore.key] = jsonEncode([
    SavedHtmlStarter(
      directory: project.location,
      input: HtmlSiteInput(title: 'Site', description: 'Original'),
    ).toJson(),
  ]);
  await ConversationStore(records).save(project.id, [
    ChatMessage(
      role: 'assistant',
      content: HtmlOperationPlan.contract,
      planContext: PlanApprovalStore(records).contextFor(project),
    ),
  ]);
  if (approved) {
    await PlanApprovalStore(records)
        .save(project, ConversationStore(records).load(project.id), true);
  }
  return records;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'original ten-second deadline revokes reads while original IO settles',
    (tester) async {
      final records = await seed(approved: true), checker = Checker();
      final c = HtmlPlanCheckController(
        project,
        records,
        HtmlStarterRunner(checker: checker),
      );
      final before = Map.of(records.values);
      final pending = c.check();
      await tester.pump();
      expect(checker.calls, 1);
      await tester.pump(const Duration(seconds: 10));
      expect(c.busy, true);
      expect(c.message, contains('10-second deadline'));
      expect(checker.authorize, throwsStateError);
      checker.pending.complete(checked);
      await tester.pump();
      await pending;
      expect(c.busy, false);
      expect(c.result, null);
      expect(records.values, before);
      c.dispose();
    },
  );
  for (final finalNotification in [false, true]) {
    test(
      'check ${finalNotification ? 'final' : 'busy'} notification retires safely',
      () async {
        final records = await seed(approved: true), checker = Checker();
        final c = HtmlPlanCheckController(
          project,
          records,
          HtmlStarterRunner(checker: checker),
        );
        final before = Map.of(records.values),
            errors = <FlutterErrorDetails>[],
            old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          c.addListener(() {
            if (c.busy) sawBusy = true;
            if (finalNotification ? sawBusy && !c.busy : c.busy) {
              c.dispose();
            }
          });
          final pending = c.check();
          checker.pending.complete(checked);
          await pending;
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(checker.calls, finalNotification ? 1 : 0);
          expect(c.result, finalNotification ? same(checked) : null);
          expect(records.values, before);
          final prior = c.result;
          await c.check();
          c.stop();
          expect(checker.calls, finalNotification ? 1 : 0);
          expect(c.result, same(prior));
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test(
    'Stop notification retirement denies late result and read authority',
    () async {
      final records = await seed(approved: true), checker = Checker();
      final c = HtmlPlanCheckController(
        project,
        records,
        HtmlStarterRunner(checker: checker),
      );
      final before = Map.of(records.values),
          errors = <FlutterErrorDetails>[],
          old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        final pending = c.check();
        await Future<void>.delayed(Duration.zero);
        expect(checker.calls, 1);
        c.addListener(() {
          if (c.message?.startsWith('Source check stopped.') == true) {
            c.dispose();
          }
        });
        c.stop();
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(checker.authorize, throwsStateError);
        checker.pending.complete(checked);
        await pending;
        expect(c.result, null);
        expect(records.values, before);
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    },
  );
  test(
    'saved consent revocation and ordinary Stop deny delayed source result',
    () async {
      for (final revoke in [false, true]) {
        final records = await seed(approved: true), checker = Checker();
        final c = HtmlPlanCheckController(
          project,
          records,
          HtmlStarterRunner(checker: checker),
        );
        final pending = c.check();
        await Future<void>.delayed(Duration.zero);
        if (revoke) {
          await PlanApprovalStore(
            records,
          ).save(project, ConversationStore(records).load(project.id), false);
        } else {
          c.stop();
        }
        final before = Map.of(records.values);
        expect(checker.authorize, throwsStateError);
        checker.pending.complete(checked);
        await pending;
        expect(c.result, null);
        expect(records.values, before);
        expect(checker.calls, 1);
        c.dispose();
      }
    },
  );
  test(
    'missing consent and unsupported supplied checker admit no source reads',
    () async {
      final records = await seed(), checker = Checker();
      final c = HtmlPlanCheckController(
        project,
        records,
        HtmlStarterRunner(checker: checker),
      );
      final before = Map.of(records.values);
      await c.check();
      expect(checker.calls, 0);
      expect(records.values, before);
      await PlanApprovalStore(records)
          .save(project, ConversationStore(records).load(project.id), true);
      checker.available = false;
      final approvedMap = Map.of(records.values);
      await c.check();
      expect(checker.calls, 0);
      expect(records.values, approvedMap);
      c.dispose();
    },
  );
}
