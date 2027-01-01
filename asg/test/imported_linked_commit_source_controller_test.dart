// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/services/model_settings_store.dart';
import 'package:asg/models/local_model_config.dart';

import 'imported_advisory_test.dart' show AdvisoryProvider;

import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/models/public_git_ref_local_source_selection.dart';

import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/services/imported_linked_commit_source_host.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_index_controller_test.dart' show indexRecords;
import 'imported_head_index_controller_test.dart'
    show headIndexController, closeWorkfile;
import 'imported_linked_head_index_flow_test.dart'
    show readyLinked, LinkedHeadHost;
import 'imported_linked_commit_source_wire_test.dart' show linkedSourceData;

class SourceHost implements ImportedLinkedCommitSourceHost {
  int calls = 0;
  String refusalReason = 'changed';
  bool clean = true, failCancel = false, available = true, refused = false;
  Completer<ImportedLinkedCommitSourceObservation>? gate;
  void Function()? onRead;
  Future<void> Function()? onCancel, onDispose;
  int cancels = 0, disposals = 0;
  @override
  bool get supported => available;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedLinkedCommitSourceObservation? get lastObservation => null;
  @override
  Future<ImportedLinkedCommitSourceObservation> inspect(
    ImportedLinkedCommitSourceIntent request,
  ) async {
    calls++;
    onRead?.call();
    if (gate != null) return gate!.future;
    final d = linkedSourceData(request);
    if (refused) {
      for (final key in [
        'commit',
        'tree',
        'index_sha256',
        'index_byte_length',
        'layout_acquisition',
        'manifest_sha256',
        'manifest_files',
        'manifest_directories',
        'object_acquisition',
      ]) {
        d[key] = null;
      }
      d.addAll({
        'status': 'refused',
        'reason': refusalReason,
        'manifest': [],
        'files': [],
        'object_count': 0,
        'object_bytes': 0,
      });
    }
    return ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(d),
      request: request,
    );
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await onCancel?.call();
    if (failCancel) throw StateError('private cleanup failure');
    clean = true;
    if (gate != null && !gate!.isCompleted) {
      gate!.completeError(StateError('stopped'));
    }
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await onDispose?.call();
    await cancel();
  }
}

Future<ImportedHeadIndexController> readyHead(ProposalRecords records) async {
  final workfile = await readyLinked(records);
  final c = headIndexController(records, LinkedHeadHost(), workfile);
  c.setCommonRoot('/common');
  final request = await c.prepare();
  await c.inspect(request!, confirmed: true);
  expect(c.observationCurrent, true);
  return c;
}

ImportedLinkedCommitSourceController sourceController(
  ProposalRecords records,
  ImportedHeadIndexController head,
  SourceHost host,
) {
  var nonce = 0;
  return ImportedLinkedCommitSourceController(
      root: '/project',
      head: head,
      store: ImportedLinkedCommitSourceStore(records),
      host: host,
      readId: () => (++nonce).toRadixString(16).padLeft(32, '0'),
    )
    ..setCommit('b' * 40)
    ..setPaths(['lib/main.dart']);
}

void closeSource(
  ImportedLinkedCommitSourceController source,
  ImportedHeadIndexController head,
) {
  source.dispose();
  head.dispose();
  closeWorkfile(head.workfile);
}

Future<void> readSource(ImportedLinkedCommitSourceController c) async {
  final r = await c.prepare();
  expect(r, isNotNull);
  await c.inspect(r!, confirmed: true);
}

class HeldSourceStore extends ImportedLinkedCommitSourceStore {
  HeldSourceStore(super.records);
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
  String? hold;
  final entered = Completer<void>(), resume = Completer<void>();
  int verifies = 0;
  Future<void> pause(String point) async {
    if (hold != point) return;
    entered.complete();
    await resume.future;
  }

  @override
  Future<void> verify(
    ImportedLinkedCommitSourceSnapshot selected,
    void Function() alive,
  ) async {
    final stage = ++verifies == 1 ? 'pre' : 'post';
    await pause(stage);
    await super.verify(selected, alive);
    await pause('${stage}Ack');
  }

  @override
  Future<Map<String, String?>> save(
    ImportedLinkedCommitSourceSnapshot selected,
    ImportedLinkedCommitSourceObservation observation,
    void Function() alive,
  ) async {
    await pause('save');
    final value = await super.save(selected, observation, alive);
    await pause('saveAck');
    return value;
  }

  @override
  Future<void> verifyPlanning(
    ImportedLinkedPlanningSelection selected,
    void Function() alive,
  ) async {
    await pause('planning');
    await super.verifyPlanning(selected, alive);
    await pause('planningAck');
  }
}

ImportedLinkedCommitSourceController heldSource(
  ProposalRecords records,
  ImportedHeadIndexController head,
  SourceHost host,
  HeldSourceStore store,
) {
  var nonce = 0;
  return ImportedLinkedCommitSourceController(
      root: '/project',
      head: head,
      store: store,
      host: host,
      readId: () => (++nonce).toRadixString(16).padLeft(32, '0'),
    )
    ..setCommit('b' * 40)
    ..setPaths(['lib/main.dart']);
}

final sourceInspection = ProjectInspection(
  root: '/project',
  packageName: 'sample',
  dartSdk: '^3.0.0',
  runners: ['macos'],
);

class _EditingTargetStore extends ImportedLinkedCommitSourceStore {
  _EditingTargetStore(super.records);
  void Function()? edit;

  @override
  void requirePublicTarget(
    String root,
    PublicGitRefLocalSourceSelection target,
  ) {
    super.requirePublicTarget(root, target);
    final callback = edit;
    edit = null;
    callback?.call();
  }
}

void main() {
  for (final revert in [false, true]) {
    test(
      'draft edit during public target verification retires consent (revert: $revert)',
      () async {
        final records = await indexRecords();
        records.values[PublicGitRefSelectionStore.key('/project')] =
            publicLocalRecord();
        final head = await readyHead(records);
        final store = _EditingTargetStore(records);
        final host = SourceHost();
        final c = ImportedLinkedCommitSourceController(
          root: '/project',
          head: head,
          store: store,
          host: host,
          readId: () => '1' * 32,
        );
        addTearDown(() => closeSource(c, head));
        final original = 'c' * 40, edited = 'd' * 40;
        c.setCommit(original);
        final before = Map.of(records.values);
        final target = (await c.preparePublicTarget())!;
        store.edit = () {
          c.setCommit(edited);
          if (revert) c.setCommit(original);
        };
        await c.acceptPublicTarget(target, confirmed: true);
        expect(store.edit, isNull);
        expect(c.commit, revert ? original : edited);
        expect(c.publicTarget, isNull);
        expect(host.calls, 0);
        final fresh = (await c.preparePublicTarget())!;
        await c.acceptPublicTarget(fresh, confirmed: true);
        expect(c.publicTarget, same(fresh));
        expect(c.commit, fresh.commit);
        expect(host.calls, 0);
        expect(records.values, before);
      },
    );
  }

  test('current committed source creates sanitized advisory without dispatch and preserves source scope', () async {
    final records = await indexRecords();
    await ModelSettingsStore(records).save(const LocalModelConfig());
    final head = await readyHead(records),
        host = SourceHost(),
        c = sourceController(records, head, host);
    expect(c.createAdvisory(sourceInspection), isNull);
    await readSource(c);
    var factories = 0;
    final provider = AdvisoryProvider(),
        advisory = c.createAdvisory(
          sourceInspection,
          createProvider: (_) {
            factories++;
            return provider;
          },
        )!;
    expect(factories, 0);
    expect(host.calls, 1);
    advisory.load();
    await advisory.ask(
      'Explain selected source.',
      confirm: (request) async {
        expect(request.prompt, isNot(contains('/common')));
        expect(request.prompt, isNot(contains('/trusted/python')));
        expect(request.prompt, isNot(contains('/project')));
        return true;
      },
    );
    expect(factories, 1);
    expect(advisory.saved!.root, '/project');
    expect(advisory.saved!.contextDigest, advisory.context.digest);
    expect(host.calls, 1);
    advisory.dispose();
    c.setCommit('c' * 40);
    expect(c.createAdvisory(sourceInspection), isNull);
    closeSource(c, head);
  });

  test('public target changed after save acknowledgement cannot replace displayed prior reading', () async {
    final records = await indexRecords();
    final key = PublicGitRefSelectionStore.key('/project');
    records.values[key] = publicLocalRecord();
    final head = await readyHead(records),
        host = SourceHost(),
        store = HeldSourceStore(records),
        c = heldSource(records, head, host, store);
    c.setCommit('c' * 40);
    await readSource(c);
    final prior = c.observation!.recordJson;
    await c.acceptPublicTarget(
      (await c.preparePublicTarget())!,
      confirmed: true,
    );
    final request = await c.prepare();
    store.hold = 'saveAck';
    final work = c.inspect(request!, confirmed: true);
    await store.entered.future;
    records.values[key] = publicLocalRecord(branch: 'changed');
    store.resume.complete();
    await work;
    expect(c.observation!.recordJson, prior);
    expect(c.observationCurrent, isFalse);
    expect(store.history('/project')!.latest.request.commit, 'b' * 40);
    expect(
      store.history('/project')!.recordJson,
      isNot(contains('historical-public-github-branch')),
    );
    closeSource(c, head);
  });

  test('Stop or disposal of a public-target read retains prior durable source evidence', () async {
    for (final dispose in [false, true]) {
      final records = await indexRecords();
      records.values[PublicGitRefSelectionStore.key('/project')] =
          publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await readSource(c);
      final before =
              records.values[ImportedLinkedCommitSourceStore.key('/project')],
          calls = host.calls;
      await c.acceptPublicTarget(
        (await c.preparePublicTarget())!,
        confirmed: true,
      );
      final request = await c.prepare();
      host.gate = Completer<ImportedLinkedCommitSourceObservation>();
      final work = c.inspect(request!, confirmed: true);
      await waitUntil(() => host.calls == calls + 1);
      if (dispose) {
        c.dispose();
      } else {
        await c.cancel();
      }
      await work;
      await waitUntil(() => !c.store.readBusy);
      expect(
        records.values[ImportedLinkedCommitSourceStore.key('/project')],
        before,
      );
      closeSource(c, head);
    }
  });

  test('public target review is data only; Cancel preserves manual draft and separate source consent', () async {
    final records = await indexRecords();
    records.values[PublicGitRefSelectionStore.key('/project')] =
        publicLocalRecord();
    final head = await readyHead(records),
        host = SourceHost(),
        c = sourceController(records, head, host);
    c.setCommit('c' * 40);
    final before = Map.of(records.values),
        target = (await c.preparePublicTarget())!;
    expect(c.commit, 'c' * 40);
    expect(host.calls, 0);
    final copy = PublicGitRefLocalSourceSelection.capture(
      target.recordJson,
      workspaceId: target.workspaceId,
    );
    await c.acceptPublicTarget(copy, confirmed: true);
    expect(c.commit, 'c' * 40);
    await c.acceptPublicTarget(target, confirmed: false);
    expect(c.commit, 'c' * 40);
    expect(records.values, before);
    await c.acceptPublicTarget(
      (await c.preparePublicTarget())!,
      confirmed: true,
    );
    expect(c.commit, 'b' * 40);
    expect(c.publicTarget, isNotNull);
    expect(host.calls, 0);
    final request = await c.prepare();
    expect(c.preparedPublicTarget, same(c.publicTarget));
    await c.inspect(request!, confirmed: false);
    expect(host.calls, 0);
    expect(records.values, before);
    await readSource(c);
    expect(host.calls, 1);
    expect(c.observationCurrent, isTrue);
    records.values[PublicGitRefSelectionStore.key('/project')] =
        publicLocalRecord(branch: 'other');
    expect(c.observationCurrent, isFalse);
    closeSource(c, head);
  });
  test('changed/deleted/foreign public target before acceptance keeps prior form and no dispatch', () async {
    for (final change in ['changed', 'deleted', 'corrupt']) {
      final records = await indexRecords();
      final key = PublicGitRefSelectionStore.key('/project');
      records.values[key] = publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      final target = (await c.preparePublicTarget())!;
      if (change == 'deleted') {
        records.values.remove(key);
      } else {
        records.values[key] = change == 'corrupt'
            ? 'PRIVATE_CORRUPT'
            : publicLocalRecord(branch: 'other');
      }
      await c.acceptPublicTarget(target, confirmed: true);
      expect(c.commit, 'c' * 40);
      expect(c.publicTarget, isNull);
      expect(host.calls, 0);
      expect(c.error, isNot(contains('PRIVATE')));
      closeSource(c, head);
    }
  });
  test('public selection mutation before dispatch, on return or inside atomic save retains previous history', () async {
    for (final stage in ['dispatch', 'return', 'save']) {
      final records = await indexRecords();
      final key = PublicGitRefSelectionStore.key('/project');
      records.values[key] = publicLocalRecord();
      final head = await readyHead(records),
          host = SourceHost(),
          c = sourceController(records, head, host);
      c.setCommit('c' * 40);
      await readSource(c);
      final prior =
              records.values[ImportedLinkedCommitSourceStore.key('/project')],
          calls = host.calls;
      await c.acceptPublicTarget(
        (await c.preparePublicTarget())!,
        confirmed: true,
      );
      final request = await c.prepare();
      if (stage == 'dispatch') records.values.remove(key);
      if (stage == 'return') {
        host.onRead = () =>
            records.values[key] = publicLocalRecord(branch: 'changed');
      }
      if (stage == 'save') {
        records.updatesSeen.clear();
        records.writeGate = Completer<void>();
      }
      final work = c.inspect(request!, confirmed: true);
      if (stage == 'save') {
        await waitUntil(
          () =>
              records.updatesSeen.any(
                (v) => v.containsKey(
                  ImportedLinkedCommitSourceStore.key('/project'),
                ),
              ) &&
              c.busy,
        );
        records.values.remove(key);
        records.writeGate!.complete();
      }
      await work;
      expect(host.calls, stage == 'dispatch' ? calls : calls + 1);
      expect(
        records.values[ImportedLinkedCommitSourceStore.key('/project')],
        prior,
      );
      expect(c.observationCurrent, isFalse);
      closeSource(c, head);
    }
  });
  test('missing local public commit is existing object refusal and retains last observed output', () async {
    final records = await indexRecords();
    records.values[PublicGitRefSelectionStore.key('/project')] =
        publicLocalRecord();
    final head = await readyHead(records),
        host = SourceHost(),
        c = sourceController(records, head, host);
    c.setCommit('c' * 40);
    await readSource(c);
    final prior = c.lastObserved;
    await c.acceptPublicTarget(
      (await c.preparePublicTarget())!,
      confirmed: true,
    );
    host.refused = true;
    host.refusalReason = 'object_unavailable';
    await readSource(c);
    expect(c.observation!.reason, 'object_unavailable');
    expect(c.lastObserved!.recordJson, prior!.recordJson);
    expect(c.cleanupUncertain, isFalse);
    closeSource(c, head);
  });
  test('manual commit edit withdraws public binding and reentrant disposal withdraws target consent', () async {
    final records = await indexRecords();
    records.values[PublicGitRefSelectionStore.key('/project')] =
        publicLocalRecord();
    final head = await readyHead(records),
        host = SourceHost(),
        c = sourceController(records, head, host);
    await c.acceptPublicTarget(
      (await c.preparePublicTarget())!,
      confirmed: true,
    );
    c.setCommit('d' * 40);
    expect(c.publicTarget, isNull);
    c.addListener(() {
      if (c.confirming) c.dispose();
    });
    expect(await c.preparePublicTarget(), isNull);
    expect(host.calls, 0);
    closeSource(c, head);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'explicit Stop joins automatic cleanup and immediately publishes intent',
    () async {
      final records = await indexRecords();
      final head = await readyHead(records), host = SourceHost();
      final c = sourceController(records, head, host);
      final request = await c.prepare();
      final before = Map.of(records.values), cleanupAck = Completer<void>();
      host.onRead = () {
        host.clean = false;
      };
      host.onCancel = () => cleanupAck.future;
      final pending = c.inspect(request!, confirmed: true);
      await waitUntil(() => host.cancels == 1);
      expect(c.canStop, true);
      expect(c.stopping, false);
      var notifications = 0;
      c.addListener(() {
        notifications++;
      });
      final stopping = c.cancel();
      expect(c.stopping, true);
      expect(c.canStop, false);
      expect(notifications, 1);
      final sameStop = c.cancel();
      expect(identical(stopping, sameStop), true);
      expect(notifications, 1);
      expect(host.cancels, 1);
      cleanupAck.complete();
      await stopping;
      await pending;
      expect(host.cancels, 1);
      expect(c.observation, null);
      expect(records.values, before);
      expect(ImportedLinkedCommitSourceStore(records).readBusy, false);
      closeSource(c, head);
    },
  );
  test(
    'failed original cleanup response stays fail closed without cleanup replay',
    () async {
      final records = await indexRecords();
      final head = await readyHead(records), host = SourceHost();
      final store = HeldSourceStore(records);
      final c = heldSource(records, head, host, store);
      final request = await c.prepare();
      store.verifies = 0;
      store.hold = 'pre';
      final pending = c.inspect(request!, confirmed: true);
      await store.entered.future;
      final before = Map.of(records.values);
      host.failCancel = true;
      await c.cancel();
      store.resume.complete();
      await pending;
      expect(host.cancels, 1);
      expect(c.cleanupUncertain, true);
      expect(c.error, contains('cleanup is unconfirmed'));
      expect(c.error, isNot(contains('private')));
      expect(c.canPrepare, isFalse);
      expect(store.readBusy, true);
      expect(store.acquire, throwsStateError);
      expect(records.values, before);
      // A later optimistic flag does not prove the failed original response.
      host.failCancel = false;
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(store.readBusy, true);
      expect(host.disposals, 1);
      expect(host.cancels, 2);
      // Reconcile only this supplied fixture's exact token for teardown.
      store.release(store.acquired!);
      head.dispose();
      closeWorkfile(head.workfile);
    },
  );
  for (final disposeFirst in [false, true]) {
    test(
      'original cleanup responses retain ownership ${disposeFirst ? 'dispose' : 'cancel'} first',
      () async {
        final records = await indexRecords();
        final head = await readyHead(records), host = SourceHost();
        final store = HeldSourceStore(records);
        final c = heldSource(records, head, host, store);
        final request = await c.prepare();
        store.verifies = 0;
        store.hold = 'pre';
        final pending = c.inspect(request!, confirmed: true);
        await store.entered.future;
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        host.onCancel = () =>
            host.cancels == 1 ? cancelAck.future : Future<void>.value();
        host.onDispose = () => disposeAck.future;
        final stopping = c.cancel();
        await waitUntil(() => host.cancels == 1);
        c.dispose();
        store.resume.complete();
        if (disposeFirst) {
          disposeAck.complete();
        } else {
          cancelAck.complete();
        }
        await Future<void>.delayed(Duration.zero);
        expect(store.readBusy, true);
        expect(store.acquire, throwsStateError);
        if (disposeFirst) {
          cancelAck.complete();
        } else {
          disposeAck.complete();
        }
        await stopping;
        await pending;
        await waitUntil(() => !store.readBusy);
        expect(host.disposals, 1);
        head.dispose();
        closeWorkfile(head.workfile);
      },
    );
  }
  test('retired original frame cannot release a replacement token', () async {
    final records = await indexRecords();
    final head = await readyHead(records), host = SourceHost();
    final store = HeldSourceStore(records);
    final c = heldSource(records, head, host, store);
    final request = await c.prepare();
    store.verifies = 0;
    store.hold = 'pre';
    final pending = c.inspect(request!, confirmed: true);
    await store.entered.future;
    final original = store.acquired!;
    store.release(original);
    final competing = ImportedLinkedCommitSourceStore(records);
    final replacement = competing.acquire();
    c.dispose();
    store.resume.complete();
    await pending;
    await Future<void>.delayed(Duration.zero);
    competing.requireLease(replacement);
    expect(competing.readBusy, true);
    competing.release(replacement);
    head.dispose();
    closeWorkfile(head.workfile);
  });
  for (final stop in [false, true]) {
    test(
      'own ${stop ? 'Stop' : 'busy'} notification retires without notifier error',
      () async {
        final records = await indexRecords();
        final head = await readyHead(records), host = SourceHost();
        final store = HeldSourceStore(records);
        final c = heldSource(records, head, host, store);
        final request = await c.prepare();
        final before = Map.of(records.values);
        final errors = <FlutterErrorDetails>[];
        final old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          c.addListener(() {
            if (stop ? !c.canStop && c.busy : c.busy) c.dispose();
          });
          if (stop) host.gate = Completer();
          final pending = c.inspect(request!, confirmed: true);
          if (stop) {
            await waitUntil(() => host.calls == 1);
            final first = c.cancel(), second = c.cancel();
            expect(identical(first, second), true);
            await first;
          }
          await pending;
          await Future<void>.delayed(Duration.zero);
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          expect(host.disposals, 1);
          expect(host.calls, stop ? 1 : 0);
          expect(records.values, before);
          expect(store.readBusy, false);
        } finally {
          FlutterError.onError = old;
          c.dispose();
          head.dispose();
          closeWorkfile(head.workfile);
        }
      },
    );
  }
  for (final stage in ['pre', 'preAck', 'post', 'postAck', 'save', 'saveAck']) {
    test(
      'original source $stage response retains ownership through clean disposal',
      () async {
        final records = await indexRecords();
        final head = await readyHead(records), host = SourceHost();
        final store = HeldSourceStore(records);
        final c = heldSource(records, head, host, store);
        await readSource(c);
        final previous = c.observation;
        final request = await c.prepare();
        store.verifies = 0;
        store.hold = stage;
        final pending = c.inspect(request!, confirmed: true);
        await store.entered.future;
        final durable = Map.of(records.values);
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        final competing = ImportedLinkedCommitSourceStore(records);
        expect(host.cleanupConfirmed, true);
        expect(competing.readBusy, true);
        expect(competing.acquire, throwsStateError);
        store.resume.complete();
        await pending;
        expect(competing.readBusy, false);
        expect(records.values, durable);
        expect(c.observation, same(previous));
        head.dispose();
        closeWorkfile(head.workfile);
      },
    );
  }
  for (final review in [false, true]) {
    for (final stage in ['planning', 'planningAck']) {
      test(
        'original ${review ? 'review' : 'capture'} $stage retains ownership through clean disposal',
        () async {
          final records = await indexRecords();
          final head = await readyHead(records), host = SourceHost();
          final store = HeldSourceStore(records);
          final c = heldSource(records, head, host, store);
          await readSource(c);
          final context = review
              ? await c.preparePlanning(sourceInspection)
              : null;
          store.hold = stage;
          final pending = review
              ? c.reviewPlanning(context!, confirmed: true)
              : c.preparePlanning(sourceInspection);
          await store.entered.future;
          final before = Map.of(records.values), calls = host.calls;
          c.dispose();
          await Future<void>.delayed(Duration.zero);
          expect(store.readBusy, true);
          expect(store.acquire, throwsStateError);
          store.resume.complete();
          expect(await pending, null);
          expect(store.readBusy, false);
          expect(records.values, before);
          expect(host.calls, calls);
          head.dispose();
          closeWorkfile(head.workfile);
        },
      );
    }
  }
  test('exact single-use consent saves only app history after read and leaves input records intact', () async {
    final records = await indexRecords();
    final head = await readyHead(records), host = SourceHost();
    final source = sourceController(records, head, host);
    final before = Map.of(records.values);
    final cancelled = await source.prepare();
    expect(host.calls, 0);
    expect(records.values, before);
    await source.inspect(cancelled!, confirmed: false);
    expect(host.calls, 0);
    final request = await source.prepare();
    final copy = ImportedLinkedCommitSourceIntent.restore(
      request!.requestJson,
      headRequest: request.headRequest,
      headObservation: request.headObservation,
    );
    await source.inspect(copy, confirmed: true);
    expect(host.calls, 0);
    await source.inspect(request, confirmed: true);
    expect(source.error, null);
    expect(source.observationCurrent, true);
    expect(host.calls, 1);
    await source.inspect(request, confirmed: true);
    expect(host.calls, 1);
    expect(
      ImportedLinkedCommitSourceStore(records)
          .history('/project')!
          .latest
          .request
          .digest,
      request.digest,
    );
    for (final entry in before.entries) {
      expect(records.values[entry.key], entry.value);
    }
    expect(records.values.length, before.length + 1);
    closeSource(source, head);
  });
  test(
    'save failure and later refusal retain last working output and history',
    () async {
      final records = await indexRecords();
      final head = await readyHead(records), host = SourceHost();
      final c = sourceController(records, head, host);
      await readSource(c);
      final previous = c.observation,
          raw = records.values[ImportedLinkedCommitSourceStore.key('/project')];
      records.failWrites = true;
      await readSource(c);
      expect(c.observation, same(previous));
      expect(c.observationCurrent, false);
      expect(
        records.values[ImportedLinkedCommitSourceStore.key('/project')],
        raw,
      );
      records.failWrites = false;
      host.refused = true;
      await readSource(c);
      expect(c.observation!.observed, false);
      expect(c.lastObserved!.observed, true);
      expect(
        c.lastObserved!.source!.files.single.source.bytes,
        previous!.source!.files.single.source.bytes,
      );
      closeSource(c, head);
    },
  );
  test('changed app inputs or upstream HEAD invalidate confirmation before dispatch', () async {
    for (final mode in ['runtime', 'head', 'commit', 'paths']) {
      final records = await indexRecords();
      final head = await readyHead(records), host = SourceHost();
      final c = sourceController(records, head, host);
      final alien = sourceController(records, head, SourceHost());
      final request = await alien.prepare();
      alien.dispose();
      // A request from another owner is never sufficient.
      await c.inspect(request!, confirmed: true);
      expect(host.calls, 0);
      final selected = await c.prepare();
      if (mode == 'runtime') {
        records.values[ImportedLinkedCommitSourceStore.runtimeKey] = '{}';
      }
      if (mode == 'head') head.setCommonRoot('/other');
      if (mode == 'commit') c.setCommit('c' * 40);
      if (mode == 'paths') c.setPaths(['lib/other.dart']);
      await c.inspect(selected!, confirmed: true);
      expect(host.calls, 0);
      expect(
        records.values.containsKey(
          ImportedLinkedCommitSourceStore.key('/project'),
        ),
        false,
      );
      closeSource(c, head);
    }
  });
  test(
    'Stop during worker or transactional save cannot publish a result',
    () async {
      for (final mode in ['worker', 'save']) {
        final records = await indexRecords();
        final head = await readyHead(records), host = SourceHost();
        final c = sourceController(records, head, host);
        if (mode == 'worker') {
          host.gate = Completer();
        } else {
          records.writeGate = Completer();
        }
        final selected = await c.prepare();
        final pending = c.inspect(selected!, confirmed: true);
        await waitUntil(
          () => mode == 'worker'
              ? host.calls == 1
              : records.updatesSeen.any((u) => u.isNotEmpty),
        );
        await c.cancel();
        records.writeGate?.complete();
        await pending;
        expect(c.observation, null);
        expect(ImportedLinkedCommitSourceStore(records).readBusy, false);
        expect(
          records.values.containsKey(
            ImportedLinkedCommitSourceStore.key('/project'),
          ),
          false,
        );
        closeSource(c, head);
      }
    },
  );
  test(
    'cleanup uncertainty retains shared lease and blocks another source worker',
    () async {
      final records = await indexRecords();
      final head = await readyHead(records), host = SourceHost();
      final c = sourceController(records, head, host);
      host.onRead = () {
        host.clean = false;
        host.failCancel = true;
      };
      await readSource(c);
      expect(c.cleanupUncertain, true);
      expect(c.canPrepare, false);
      final other = ImportedLinkedCommitSourceStore(records);
      expect(other.readBusy, true);
      expect(other.acquire, throwsStateError);
      expect(c.observation, null);
      c.dispose();
      // Explicitly reconcile the fake owned worker at test teardown only.
      host.clean = true;
      host.failCancel = false;
      await Future<void>.delayed(Duration.zero);
      head.dispose();
      closeWorkfile(head.workfile);
    },
  );
  test('reopen restores historical evidence without consent and corrupt history is preserved', () async {
    final records = await indexRecords();
    final head = await readyHead(records), host = SourceHost();
    final c = sourceController(records, head, host);
    await readSource(c);
    final raw =
        records.values[ImportedLinkedCommitSourceStore.key('/project')]!;
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    final reopenedHost = SourceHost(),
        reopened = sourceController(records, head, reopenedHost);
    expect(reopened.observation!.observed, true);
    expect(reopened.observationCurrent, false);
    expect(reopenedHost.calls, 0);
    expect(reopened.confirming, false);
    final decoded = ImportedLinkedCommitSourceHistory.decode(raw);
    expect(decoded.recordJson, raw);
    for (final bad in [
      '{}',
      raw.replaceFirst('{', '{"version":1,'),
      jsonEncode({
        ...jsonDecode(raw) as Map<String, dynamic>,
        'root': '/other',
      }),
    ]) {
      records.values[ImportedLinkedCommitSourceStore.key('/project')] = bad;
      expect(await reopened.prepare(), null);
      expect(
        records.values[ImportedLinkedCommitSourceStore.key('/project')],
        bad,
      );
    }
    closeSource(reopened, head);
  });
  test('dispose and input edits during worker or save cannot publish stale evidence', () async {
    for (final mode in [
      'dispose-worker',
      'dispose-save',
      'commit-worker',
      'paths-save',
    ]) {
      final records = await indexRecords();
      final head = await readyHead(records), host = SourceHost();
      final c = sourceController(records, head, host);
      final worker = mode.endsWith('worker');
      if (worker) {
        host.gate = Completer();
      } else {
        records.writeGate = Completer();
      }
      final request = await c.prepare();
      final pending = c.inspect(request!, confirmed: true);
      await waitUntil(
        () => worker
            ? host.calls == 1
            : records.updatesSeen.any((u) => u.isNotEmpty),
      );
      if (mode.startsWith('dispose')) {
        c.dispose();
      }
      if (mode.startsWith('commit')) {
        c.setCommit('d' * 40);
      }
      if (mode.startsWith('paths')) {
        c.setPaths(['test/changed.dart']);
      }
      records.writeGate?.complete();
      await pending;
      expect(
        records.values.containsKey(
          ImportedLinkedCommitSourceStore.key('/project'),
        ),
        false,
      );
      expect(c.observationCurrent, false);
      expect(ImportedLinkedCommitSourceStore(records).readBusy, false);
      closeSource(c, head);
    }
  });
}
