// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/saved_html_starter.dart';
import 'package:asg/services/html/html_source_proposer.dart';
import 'package:asg/services/html/html_source_draft_store.dart';
import 'package:asg/services/html/html_starter_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Supplied transport, not live inference. No native/test-file imports.
HtmlSourceProposal supplied() => HtmlSourceProposal.decode(
  jsonEncode({
    'summary': 'Supplied review',
    'files': {
      'index.html': '<!doctype html><h1>Supplied</h1>',
      'styles.css': 'h1 {color: green;}',
    },
  }),
  responseModel: 'supplied-model',
);
const edits = {
  'index.html': '<!doctype html><h1>Edited</h1>',
  'styles.css': 'h1 {color: blue;}',
};

class SuppliedProposer extends HtmlSourceProposer {
  SuppliedProposer()
    : super(
        createProvider: (_) =>
            throw StateError('unused provider must never be constructed'),
      );
  int calls = 0, cancels = 0;
  LocalModelConfig? lastConfig;
  bool fail = false, failCancel = false, progress = false;
  Completer<HtmlSourceProposal>? pending;
  Completer<void>? cleanup, started;
  @override
  Future<HtmlSourceProposal> propose({
    required LocalModelConfig config,
    required String instruction,
    HtmlSourceProposal? refinement,
    void Function(int receivedChunks)? onProgress,
  }) async {
    calls++;
    lastConfig = config;
    started?.complete();
    if (progress) onProgress?.call(1);
    if (fail) throw StateError('private transport failure');
    return pending == null ? supplied() : pending!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cleanup?.future;
    if (failCancel) throw StateError('private cancel failure');
  }
}

class Inspector {
  int calls = 0;
  bool fail = false;
  Completer<HtmlReferenceReport>? pending;
  final value = HtmlReferenceReport(
    elements: 3,
    references: 0,
    findings: 0,
    messages: [],
  );
  Future<HtmlReferenceReport> inspect(HtmlSourceProposal source) async {
    calls++;
    if (fail) throw StateError('private inspector failure');
    return pending == null ? value : pending!.future;
  }
}

class DraftRecords implements ConditionalRecordStorage {
  final values = <String, String>{'unrelated': 'preserved'};
  int commits = 0;
  Completer<void>? entered, admission, committed, acknowledgment;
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
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('private conflict');
    }
    authorize();
    values.addAll(updates);
    if (updates.isNotEmpty) commits++;
    committed?.complete();
    await acknowledgment?.future;
  }
}

const project = StudioProject(
  id: 'source-review',
  name: 'Site',
  description: 'Supplied fixture',
  type: 'HTML',
  platforms: ['Web'],
  location: '/fixture/site',
);
Future<DraftRecords> records() async {
  final r = DraftRecords();
  await StudioStore(r).save([project]);
  r.values[HtmlStarterStore.key] = jsonEncode([
    SavedHtmlStarter(
      directory: project.location,
      input: HtmlSiteInput(title: 'Site', description: 'Original'),
    ).toJson(),
  ]);
  r.values['studio.localModel.v1'] = jsonEncode({
    'baseUrl': 'http://127.0.0.1:8765/v1',
    'model': 'supplied-model',
    'disablePrototypeEdits': false,
    'chatOutputTokens': 1536,
  });
  return r;
}

HtmlSourceReviewController owner(
  DraftRecords records,
  SuppliedProposer proposer,
  Inspector inspector, {
  Duration deadline = const Duration(seconds: 90),
}) => HtmlSourceReviewController(
  project: project,
  records: records,
  proposer: proposer,
  inspectReferences: inspector.inspect,
  requestDeadline: deadline,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in [
    'requestBusy',
    'progress',
    'inspect',
    'requestFinal',
    'saveBusy',
    'saveFinal',
    'restoreBusy',
    'restoreFinal',
    'reviseBusy',
    'reviseFinal',
    'retryBusy',
    'retryFinal',
  ]) {
    test(
      '$action notification retires without stale authority or unrelated writes',
      () async {
        final r = await records(), p = SuppliedProposer(), i = Inspector();
        final c = owner(r, p, i);
        if (action.startsWith('save') ||
            action.startsWith('restore') ||
            action.startsWith('revise')) {
          await c.request('Supplied request');
        }
        if (action.startsWith('restore')) await c.saveDraft();
        if (action.startsWith('retry')) {
          i.fail = true;
          await c.request('Supplied request');
          expect(c.canRetryDiagnostics, true);
          i.fail = false;
        }
        final displayed = c.proposal,
            before = Map.of(r.values),
            calls = p.calls,
            inspections = i.calls,
            commits = r.commits;
        if (action == 'progress') p.progress = true;
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          var sawBusy = false;
          c.addListener(() {
            if (c.busy) sawBusy = true;
            final shouldRetire = action == 'progress'
                ? c.status.startsWith('Response chunks')
                : action == 'inspect'
                ? c.status == 'Inspecting HTML references…'
                : action.endsWith('Final')
                ? sawBusy && !c.busy
                : c.busy;
            if (shouldRetire) c.dispose();
          });
          if (action.startsWith('save')) {
            await c.saveDraft();
          } else if (action.startsWith('restore')) {
            await c.restoreDraft();
          } else if (action.startsWith('revise')) {
            await c.revise(displayed!, edits);
          } else if (action.startsWith('retry')) {
            await c.retryDiagnostics();
          } else {
            await c.request('Supplied request');
          }
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(c.proposal, null);
          expect(c.references, null);
          expect(c.canRetryDiagnostics, false);
          final expectedProposals =
              action == 'progress' ||
                  action == 'inspect' ||
                  action == 'requestFinal'
              ? 1
              : 0;
          expect(p.calls, calls + expectedProposals);
          final expectedInspections =
              action.endsWith('Final') && !action.startsWith('save') ? 1 : 0;
          expect(i.calls, inspections + expectedInspections);
          if (action == 'saveFinal') {
            final key = HtmlSourceDraftStore(r, project.id).key;
            expect(r.commits, commits + 1);
            expect({...r.values}..remove(key), before);
            expect(
              HtmlSourceDraftStore(r, project.id).load()!.proposal.files,
              displayed!.files,
            );
          } else {
            expect(r.values, before);
            expect(r.commits, commits);
          }
          final settled = Map.of(r.values);
          await c.request('Retired');
          await c.saveDraft();
          await c.restoreDraft();
          await c.retryDiagnostics();
          if (displayed != null) await c.revise(displayed, edits);
          expect(r.values, settled);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
  test('Stop notification retirement keeps assigned original cleanup and ignores late transport', () async {
    final r = await records(),
        p = SuppliedProposer()
          ..pending = Completer()
          ..cleanup = Completer(),
        i = Inspector();
    final c = owner(r, p, i);
    final before = Map.of(r.values);
    final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      final started = p.started = Completer<void>();
      final pending = c.request('Supplied request');
      await started.future.timeout(const Duration(seconds: 2));
      expect(p.calls, 1);
      c.addListener(() {
        if (c.status.startsWith('Review stopped.')) {
          c.stop();
          c.dispose();
        }
      });
      c.stop();
      expect(errors, isEmpty);
      expect(c.isDisposed, true);
      expect(p.cancels, 2);
      expect(c.busy, true);
      p.pending!.complete(supplied());
      p.cleanup!.complete();
      await pending;
      expect(c.proposal, null);
      expect(i.calls, 0);
      expect(r.values, before);
    } finally {
      FlutterError.onError = old;
      c.dispose();
    }
  });
  for (final committed in [false, true]) {
    test(
      'original draft withdrawal ${committed ? 'after commit' : 'before admission'} preserves correct history',
      () async {
        final r = await records(), p = SuppliedProposer(), i = Inspector();
        final c = owner(r, p, i);
        await c.request('Supplied');
        final before = Map.of(r.values);
        if (committed) {
          r.committed = Completer();
          r.acknowledgment = Completer();
        } else {
          r.entered = Completer();
          r.admission = Completer();
        }
        final pending = c.saveDraft();
        await (committed ? r.committed! : r.entered!).future;
        final stored = Map.of(r.values);
        c.dispose();
        if (committed) {
          r.acknowledgment!.complete();
        } else {
          r.admission!.complete();
        }
        await pending;
        expect(c.proposal, null);
        expect(r.values, committed ? stored : before);
        expect(r.commits, committed ? 1 : 0);
      },
    );
  }
  test('diagnostic retry does not replay model and edit retry retains only original editor base', () async {
    final r = await records(),
        p = SuppliedProposer(),
        i = Inspector()..fail = true;
    final c = owner(r, p, i);
    await c.request('Supplied');
    expect(c.canRetryDiagnostics, true);
    expect(p.calls, 1);
    i.fail = false;
    await c.retryDiagnostics();
    expect(p.calls, 1);
    final displayed = c.proposal!;
    i.fail = true;
    await c.revise(displayed, edits);
    expect(c.proposal, null);
    i.fail = false;
    await c.revise(displayed, edits);
    expect(c.proposal!.files, edits);
    expect(p.calls, 1);
    final before = Map.of(r.values);
    r.values['studio.requirements.v1.${project.id}'] = 'changed';
    expect(c.proposal, null);
    expect(() => c.authorizeProposal(displayed), throwsStateError);
    expect(r.values['unrelated'], before['unrelated']);
    c.dispose();
  });
  test(
    'cancel failure remains isolated and request waits for original cleanup',
    () async {
      final r = await records(),
          p = SuppliedProposer()
            ..pending = Completer()
            ..cleanup = Completer()
            ..failCancel = true,
          i = Inspector();
      final c = owner(r, p, i);
      final started = p.started = Completer<void>();
      final pending = c.request('Supplied');
      await started.future.timeout(const Duration(seconds: 2));
      c.stop();
      expect(p.cancels, 1);
      expect(c.busy, true);
      p.pending!.complete(supplied());
      p.cleanup!.complete();
      await pending;
      expect(c.proposal, null);
      expect(c.error, isNot(contains('private')));
      expect(c.busy, false);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
    },
  );
  testWidgets(
    'original deadline retains pending request until supplied transport settles',
    (tester) async {
      final r = await records(),
          p = SuppliedProposer()..pending = Completer(),
          i = Inspector();
      final c = owner(r, p, i, deadline: const Duration(seconds: 1));
      final before = Map.of(r.values);
      final pending = c.request('Supplied');
      await tester.pump(const Duration(seconds: 1));
      expect(c.busy, true);
      await c.request('Overlap');
      expect(p.calls, 1);
      p.pending!.complete(supplied());
      await tester.pump();
      await pending;
      expect(c.proposal, null);
      expect(i.calls, 0);
      expect(r.values, before);
      c.dispose();
    },
  );
}
