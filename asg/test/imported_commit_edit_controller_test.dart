// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/services/folder_picker.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/models/imported_commit_copy_recheck.dart';
import 'package:asg/controllers/imported_commit_edit_controller.dart';
import 'package:asg/models/imported_commit_edit_request.dart';
import 'package:asg/models/imported_commit_edit_observation.dart';
import 'package:asg/models/imported_commit_edit_record.dart';
import 'package:asg/models/imported_commit_copy_request.dart';
import 'package:asg/models/imported_commit_copy_record.dart';
import 'package:asg/models/imported_commit_proposal_record.dart';
import 'package:asg/services/imported_commit_edit_host.dart';
import 'package:asg/services/imported_commit_edit_store.dart';
import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/imported_commit_proposal_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/models/runtime_setup.dart';

import 'imported_commit_copy_controller_test.dart' as copy;
import 'imported_commit_copy_record_test.dart' show copyResult;
import 'imported_commit_copy_recheck_controller_test.dart' show RecheckHost;
import 'imported_commit_edit_observation_test.dart' show editResult;
import 'imported_plan_test.dart' show finding;

class EditRecords extends copy.CopyRecords {
  Completer<void>? editAdmissionGate,
      editCompletionGate,
      editAcknowledgementGate;
  bool failCompletion = false, loseAdmission = false, loseCompletion = false;
  void Function(ImportedCommitEditRecord)? afterEditWrite;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    final raw = updates[ImportedCommitEditStore.key('/project')],
        record = raw == null ? null : ImportedCommitEditRecord.decode(raw);
    if (record?.latest?.phase == ImportedCommitEditPhase.pending) {
      await editAdmissionGate?.future;
    }
    if (record?.latest?.phase == ImportedCommitEditPhase.prepared) {
      await editCompletionGate?.future;
      if (failCompletion) {
        throw StateError('synthetic final persistence failure');
      }
    }
    if (record?.latest?.acknowledgedAt != null) {
      await editAcknowledgementGate?.future;
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (record != null) afterEditWrite?.call(record);
    if (record?.latest?.phase == ImportedCommitEditPhase.pending &&
        loseAdmission) {
      throw StateError('lost admission confirmation');
    }
    if (record?.latest?.phase == ImportedCommitEditPhase.prepared &&
        loseCompletion) {
      throw StateError('lost completion confirmation');
    }
  }
}

Future<EditRecords> editRecords() async {
  final old = await copy.copyRecords(), r = EditRecords();
  r.values.addAll(old.values);
  final saved = ImportedCommitProposalRecord.decode(
    r.values[ImportedCommitProposalStore.key('/project')]!,
  );
  final req = ImportedCommitCopyRequest.create(
    saved: saved,
    python: '/trusted/python',
    destination: '/copies',
    attemptId: 'a' * 32,
  );
  final history = ImportedCommitCopyRecord.empty('/project')
      .begin(req, DateTime.utc(2026))
      .settle(req, copyResult(req), DateTime.utc(2026));
  r.values[ImportedCommitCopyStore.key('/project')] = history.recordJson;
  r.updatesSeen.clear();
  return r;
}

class EditHost implements ImportedCommitEditHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool clean = true, fail = false, failCleanup = false, supportedValue = true;
  Completer<ImportedCommitEditObservation>? gate;
  void Function(ImportedCommitEditRequest)? onPrepare;
  ImportedCommitEditObservation? last;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedCommitEditObservation? get lastObservation => last;
  @override
  Future<ImportedCommitEditObservation> prepare(
    ImportedCommitEditRequest request,
  ) async {
    calls++;
    onPrepare?.call(request);
    if (fail) throw StateError('private');
    return last = gate == null ? editResult(request) : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCleanup) throw StateError('private cleanup');
    clean = true;
    if (gate != null && !gate!.isCompleted) {
      gate!.completeError(StateError('stopped'));
    }
  }

  @override
  Future<void> dispose() async {
    disposals++;
    if (disposal != null) {
      await disposal!();
      return;
    }
    await cancel();
  }
}

ImportedCommitEditController editController(
  EditRecords r,
  EditHost host,
  RecheckHost reader, {
  String? expectedCopyDigest,
}) {
  var id = 0;
  return ImportedCommitEditController(
    root: '/project',
    inspection: finding(),
    store: ImportedCommitEditStore(r),
    host: host,
    reader: reader,
    expectedCopyDigest: expectedCopyDigest,
    clock: () => DateTime.utc(2026),
    attemptId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> reviewEdit(ImportedCommitEditController c) async {
  await c.load();
  await c.review('/output');
  expect(c.draft, isNotNull, reason: c.error);
}

class SyncThrowEditHost extends EditHost {
  bool throwSync = true;
  int cancelAttempts = 0, disposeAttempts = 0;
  @override
  Future<void> cancel() {
    cancelAttempts++;
    if (throwSync) throw StateError('private-sync-cleanup');
    return super.cancel();
  }

  @override
  Future<void> dispose() {
    disposeAttempts++;
    if (throwSync) throw StateError('private-sync-cleanup');
    return super.dispose();
  }
}

class CountingEditReader extends RecheckHost {
  int disposeAttempts = 0;
  @override
  Future<void> dispose() {
    disposeAttempts++;
    return super.dispose();
  }
}

class FramedEditStore extends ImportedCommitEditStore {
  FramedEditStore(super.records);
  String? hold, entered;
  Completer<void>? fence;
  int verifies = 0;
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
  Future<void> waitFrame(String frame) async {
    if (hold == frame) {
      entered = frame;
      await fence!.future;
    }
  }

  @override
  Future<void> verify(
    Map<String, String?> inputs,
    void Function() alive,
  ) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(inputs, alive);
    await waitFrame('${frame}Ack');
  }

  @override
  Future<ImportedCommitEditSelection> begin(
    ImportedCommitEditSelection selected,
    ImportedCommitEditRequest request,
    ImportedCommitCopyRecheckRequest reviewed,
    ImportedCommitCopyRecheckObservation observed,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('begin');
    final value = await super.begin(
      selected,
      request,
      reviewed,
      observed,
      at,
      alive,
    );
    await waitFrame('beginAck');
    return value;
  }

  @override
  Future<ImportedCommitEditRecord> complete(
    ImportedCommitEditSelection selected,
    ImportedCommitEditRequest request,
    ImportedCommitEditObservation result,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('complete');
    final value = await super.complete(selected, request, result, at, alive);
    await waitFrame('completeAck');
    return value;
  }

  @override
  Future<ImportedCommitEditRecord> recover(
    ImportedCommitEditSelection pending,
    ImportedCommitEditRequest request,
    ImportedCommitEditObservation? result,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('recover');
    final value = await super.recover(pending, request, result, at, alive);
    await waitFrame('recoverAck');
    return value;
  }

  @override
  Future<ImportedCommitEditRecord> acknowledge(
    ImportedCommitEditHistory selected,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('ack');
    final value = await super.acknowledge(selected, at, alive);
    await waitFrame('ackAck');
    return value;
  }
}

ImportedCommitEditController framedEdit(
  EditRecords records,
  EditHost host,
  RecheckHost reader,
  FramedEditStore store, {
  FolderPicker? picker,
}) {
  var id = 0;
  return ImportedCommitEditController(
    root: '/project',
    inspection: finding(),
    store: store,
    host: host,
    reader: reader,
    picker: picker,
    clock: () => DateTime.utc(2026),
    attemptId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

class _DelayedPicker implements FolderPicker {
  final result = Completer<String?>();
  @override
  bool get supported => true;
  @override
  Future<String?> pick() => result.future;
}

void main() {
  for (final outcome in ['current', 'edited', 'reverted', 'failed']) {
    test('delayed edit picker respects destination changes $outcome', () async {
      final picker = _DelayedPicker();
      final records = await editRecords();
      final c = framedEdit(
        records,
        EditHost(),
        RecheckHost(),
        FramedEditStore(records),
        picker: picker,
      );
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      expect(c.canPick, isTrue);
      final pending = c.pickDestination();
      if (outcome != 'current') c.invalidateDraft();
      if (outcome == 'reverted') c.invalidateDraft();
      if (outcome == 'failed') {
        picker.result.completeError(StateError('private picker'));
      } else {
        picker.result.complete('/chosen');
      }
      expect(await pending, outcome == 'current' ? '/chosen' : null);
      expect(c.error, isNull);
      expect(c.canPick, isTrue);
    });
  }

  test('destination edit during original read requires fresh review', () async {
    final records = await editRecords(),
        host = EditHost(),
        reader = RecheckHost();
    final store = FramedEditStore(records),
        c = framedEdit(records, host, reader, store);
    reader.onRead = (_) => c.invalidateDraft();
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    await c.review('/output');
    expect(reader.calls, 1);
    expect(c.canPrepare, isFalse);
    expect(store.readBusy, isFalse);
    reader.onRead = null;
    await c.review('/output');
    expect(c.canPrepare, isTrue);
  });
  test('queued destination reversal prevents edit admission', () async {
    final records = await editRecords(),
        host = EditHost(),
        reader = RecheckHost();
    final store = FramedEditStore(records),
        c = framedEdit(records, host, reader, store);
    await reviewEdit(c);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    final before = Map.of(records.values);
    void edit() {
      if (!c.busy) return;
      c.removeListener(edit);
      c.invalidateDraft();
      c.invalidateDraft();
    }

    c.addListener(edit);
    await c.prepare(c.draft!);
    expect(host.calls, 0);
    expect(records.values, before);
    expect(c.canPrepare, isFalse);
    expect(store.readBusy, isFalse);
  });

  for (final fromReview in [false, true]) {
    test(
      'retained Stop cannot cancel the next edited copy fromReview=$fromReview',
      () async {
        final records = await editRecords(),
            host = EditHost(),
            reader = RecheckHost();
        final store = FramedEditStore(records),
            c = framedEdit(records, host, reader, store);
        await reviewEdit(c);
        final first = c.prepare(c.draft!);
        final previousStop = c.stopAction!;
        await first;
        final previous = c.history!.lastPrepared!.request.digest;

        await c.load();
        final review = c.review('/output');
        final reviewStop = c.stopAction!;
        await review;
        expect(c.stopAction, isNull);
        store.hold = 'complete';
        store.fence = Completer<void>();
        final second = c.prepare(c.draft!);
        await copy.waitUntil(() => store.entered == 'complete');
        final receipt = c.reported!;
        final current = c.stopAction!;
        try {
          await (fromReview ? reviewStop : previousStop)();
          expect([host.cancels, reader.cancels], [0, 0]);
          expect(c.canStop, isTrue);
          await Future.wait([current(), current()]);
          expect([host.cancels, reader.cancels], [1, 1]);
          expect(c.stopAction, isNull);
          expect(store.readBusy, isTrue);
        } finally {
          store.fence!.complete();
          await second;
          c.dispose();
          await c.cleanupFuture;
        }
        final cancels = [host.cancels, reader.cancels];
        await current();
        expect([host.cancels, reader.cancels], cancels);
        expect([host.calls, reader.calls], [2, 2]);
        expect(store.readBusy, isFalse);
        expect(c.history!.needsRecovery, isTrue);
        expect(c.history!.lastPrepared!.request.digest, previous);
        expect(c.reported, same(receipt));
      },
    );
  }

  for (final dispose in [false, true]) {
    test(
      'synchronous cleanup failure still signals reader dispose=$dispose',
      () async {
        final r = await editRecords();
        final host = SyncThrowEditHost();
        final reader = CountingEditReader()..gate = Completer();
        final store = ImportedCommitEditStore(r);
        final c = editController(r, host, reader);
        Future<void>? pending;
        try {
          await c.load();
          final before = Map.of(r.values);
          pending = c.review('/output');
          for (var i = 0; i < 100 && reader.calls == 0; i++) {
            await Future<void>.delayed(Duration.zero);
          }
          expect(reader.calls, 1);
          expect(store.readBusy, isTrue);
          host.clean = false;
          if (dispose) {
            expect(c.dispose, returnsNormally);
            expect(c.isDisposed, isTrue);
            await Future<void>.delayed(Duration.zero);
            expect(host.disposeAttempts, 1);
            expect(reader.disposeAttempts, 1);
          } else {
            await c.stop();
            expect(host.cancelAttempts, greaterThanOrEqualTo(1));
            expect(reader.cancels, greaterThanOrEqualTo(1));
            expect(c.error, isNot(contains('private-sync-cleanup')));
          }
          if (!reader.gate!.isCompleted) {
            reader.gate!.completeError(StateError('owned read stopped'));
          }
          await pending;
          expect(c.busy, isFalse);
          expect(c.draft, isNull);
          expect(host.calls, 0);
          expect(r.values, before);
          expect(c.cleanupUncertain, isTrue);
          expect(store.readBusy, isTrue);
          expect(c.canReview, isFalse);
          expect(c.error, isNot(contains('private-sync-cleanup')));
        } finally {
          if (!reader.gate!.isCompleted) {
            reader.gate!.completeError(StateError('owned fixture drained'));
          }
          await pending;
          host.throwSync = false;
          host.clean = true;
          reader.clean = true;
          if (!c.isDisposed) c.dispose();
          await Future<void>.delayed(Duration.zero);
        }
      },
    );
  }

  test(
    'fresh review reads only; durable pending and full fence precede writing',
    () async {
      final r = await editRecords(), h = EditHost(), reader = RecheckHost();
      final original = r.values[ImportedCommitCopyStore.key('/project')];
      final c = editController(r, h, reader);
      await reviewEdit(c);
      expect(reader.calls, 1);
      expect(h.calls, 0);
      expect(r.values[ImportedCommitEditStore.key('/project')], isNull);
      h.onPrepare = (req) {
        final pending = ImportedCommitEditRecord.decode(
          r.values[ImportedCommitEditStore.key('/project')]!,
        );
        expect(pending.latest!.phase, ImportedCommitEditPhase.pending);
        expect(pending.latest!.request.digest, req.digest);
      };
      await c.prepare(c.draft!);
      expect(h.calls, 1);
      expect(c.history!.lastPrepared, isNotNull);
      expect(r.values[ImportedCommitCopyStore.key('/project')], original);
      c.dispose();
    },
  );
  test(
    'clicked copy history and stale current runtime prevent review or dispatch',
    () async {
      final r = await editRecords(), h = EditHost(), reader = RecheckHost();
      final wrong = editController(r, h, reader, expectedCopyDigest: 'f' * 64);
      await wrong.load();
      expect(wrong.canReview, false);
      wrong.dispose();
      final c = editController(r, EditHost(), RecheckHost());
      await reviewEdit(c);
      await RuntimeSetupStore(r)
          .save(const RuntimeSetup(python: '/changed/python'));
      await c.prepare(c.draft!);
      expect(c.host.lastObservation, isNull);
      expect(r.values[ImportedCommitEditStore.key('/project')], isNull);
      c.dispose();
    },
  );
  test(
    'changed or stopped fresh read cannot create an actionable draft',
    () async {
      final r = await editRecords(),
          h = EditHost(),
          reader = RecheckHost()..status = 'changed';
      final c = editController(r, h, reader);
      await c.load();
      await c.review('/output');
      expect(c.draft, isNull);
      reader.status = 'matching';
      reader.gate = Completer();
      final pending = c.review('/output');
      await copy.waitUntil(() => reader.calls == 2);
      await c.stop();
      await pending;
      expect(c.draft, isNull);
      expect(h.calls, 0);
      expect(r.values[ImportedCommitEditStore.key('/project')], isNull);
      c.dispose();
    },
  );
  test('lost pending confirmation never dispatches and survives as unresolved history', () async {
    final r = await editRecords(),
        h = EditHost(),
        c = editController(r, h, RecheckHost());
    await reviewEdit(c);
    r.loseAdmission = true;
    await c.prepare(c.draft!);
    expect(h.calls, 0);
    expect(
      ImportedCommitEditRecord.decode(
        r.values[ImportedCommitEditStore.key('/project')]!,
      ).needsRecovery,
      true,
    );
    expect(c.reported, isNull);
    c.dispose();
  });
  test('changed inputs after admission refuse host entry and retain unresolved pending journal', () async {
    final r = await editRecords(), h = EditHost();
    final c = editController(r, h, RecheckHost());
    await reviewEdit(c);
    r.afterEditWrite = (record) {
      if (record.latest!.phase == ImportedCommitEditPhase.pending) {
        r.values[ImportedCommitProposalStore.key('/project')] = 'changed';
      }
    };
    await c.prepare(c.draft!);
    expect(h.calls, 0);
    expect(
      ImportedCommitEditRecord.decode(
        r.values[ImportedCommitEditStore.key('/project')]!,
      ).needsRecovery,
      true,
    );
    expect(c.history!.lastPrepared, isNull);
    c.dispose();
  });
  test('Stop retains late receipt only as recovery evidence and preserves old success', () async {
    final r = await editRecords(), h = EditHost();
    final c = editController(r, h, RecheckHost());
    await reviewEdit(c);
    await c.prepare(c.draft!);
    final good = c.history!.lastPrepared;
    await c.load();
    await c.review('/output');
    h.gate = Completer();
    final pending = c.prepare(c.draft!);
    await copy.waitUntil(() => h.calls == 2);
    await c.stop();
    await pending;
    expect(c.history!.lastPrepared!.request.digest, good!.request.digest);
    expect(c.history!.latest!.phase, ImportedCommitEditPhase.unconfirmed);
    expect(c.canPrepare, false);
    c.dispose();
  });
  test('lost final confirmation requires explicit reload and never overwrites the winner', () async {
    final r = await editRecords(), h = EditHost();
    final c = editController(r, h, RecheckHost());
    await reviewEdit(c);
    r.loseCompletion = true;
    await c.prepare(c.draft!);
    expect(c.history!.lastPrepared, isNull);
    expect(
      ImportedCommitEditRecord.decode(
        r.values[ImportedCommitEditStore.key('/project')]!,
      ).lastPrepared,
      isNotNull,
    );
    await c.load();
    expect(c.history!.lastPrepared, isNotNull);
    expect(h.calls, 1);
    c.dispose();
  });
  test('disposed host result cannot publish and cleanup uncertainty prevents replacement overlap', () async {
    final r = await editRecords(), h = EditHost();
    final c = editController(r, h, RecheckHost());
    await reviewEdit(c);
    h.gate = Completer();
    final pending = c.prepare(c.draft!);
    await copy.waitUntil(() => h.calls == 1);
    c.dispose();
    await pending;
    expect(c.history!.lastPrepared, isNull);
    expect(
      ImportedCommitEditRecord.decode(
        r.values[ImportedCommitEditStore.key('/project')]!,
      ).needsRecovery,
      true,
    );
    final unknown = EditHost()
      ..fail = true
      ..failCleanup = true;
    final next = editController(await editRecords(), unknown, RecheckHost());
    await reviewEdit(next);
    unknown.onPrepare = (_) => unknown.clean = false;
    await next.prepare(next.draft!);
    expect(next.cleanupUncertain, true);
    expect(next.store.readBusy, true);
    next.dispose();
  });
  test('recovery inspection neither replays nor promotes and acknowledgement has no Stop', () async {
    final r = await editRecords(), h = EditHost()..fail = true;
    final c = editController(r, h, RecheckHost());
    await reviewEdit(c);
    await c.prepare(c.draft!);
    final old = c.history!;
    await c.acknowledge(old, inspectedAndStopped: false);
    expect(c.history!.needsRecovery, true);
    r.editAcknowledgementGate = Completer();
    final ack = c.acknowledge(old, inspectedAndStopped: true);
    await Future<void>.delayed(Duration.zero);
    expect(c.canStop, false);
    r.editAcknowledgementGate!.complete();
    await ack;
    expect(c.history!.needsRecovery, false);
    expect(c.history!.lastPrepared, isNull);
    expect(h.calls, 1);
    c.dispose();
  });
  for (final phase in [
    'reviewPre',
    'reviewPreAck',
    'reviewPost',
    'reviewPostAck',
    'begin',
    'beginAck',
    'pre',
    'preAck',
    'post',
    'postAck',
    'complete',
    'completeAck',
    'recover',
    'recoverAck',
    'ack',
    'ackAck',
  ]) {
    test(
      'both clean original edit workers retain held $phase app response',
      () async {
        final records = await editRecords(),
            host = EditHost(),
            reader = RecheckHost();
        final store = FramedEditStore(records),
            c = framedEdit(records, host, reader, store);
        await reviewEdit(c);
        await c.prepare(c.draft!);
        final previous = c.history!.lastPrepared!.request.digest;
        await c.load();
        final reviewing = phase.startsWith('review');
        if (!reviewing) await c.review('/output');
        if (phase.startsWith('ack')) {
          host.fail = true;
          await c.prepare(c.draft!);
          host.fail = false;
        }
        if (phase.startsWith('recover')) host.fail = true;
        store.verifies = 0;
        final suffix = reviewing ? phase.substring(6) : phase;
        store.hold = '${suffix[0].toLowerCase()}${suffix.substring(1)}';
        store.fence = Completer<void>();
        final before = Map.of(records.values),
            calls = host.calls,
            reads = reader.calls;
        var settled = false;
        Map<String, String>? heldMap;
        final pending =
            (reviewing
                    ? c.review('/output')
                    : phase.startsWith('ack')
                    ? c.acknowledge(c.history!, inspectedAndStopped: true)
                    : c.prepare(c.draft!))
                .then((_) {
                  settled = true;
                });
        try {
          await copy.waitUntil(() => store.entered == store.hold);
          heldMap = Map.of(records.values);
          expect(host.cleanupConfirmed, true);
          expect(reader.cleanupConfirmed, true);
          c.dispose();
          await copy.waitUntil(
            () => host.disposals == 1 && reader.disposals == 1,
          );
          await Future<void>.delayed(Duration.zero);
          expect(settled, false);
          expect(c.busy, true);
          expect(store.readBusy, true);
          expect(
            () => ImportedCommitEditStore(records).acquire(),
            throwsStateError,
          );
        } finally {
          store.fence!.complete();
          await pending;
          c.dispose();
        }
        expect(store.readBusy, false);
        if (phase.endsWith('Ack')) expect(records.values, heldMap);
        expect(c.canStop, false);
        final key = ImportedCommitEditStore.key('/project'),
            saved = ImportedCommitEditRecord.decode(
              records.values[ImportedCommitEditStore.key('/project')]!,
            );
        expect({...records.values}..remove(key), {...before}..remove(key));
        if (phase != 'completeAck') {
          expect(saved.lastPrepared!.request.digest, previous);
        }
        expect(
          reader.calls,
          reads + (reviewing && phase.startsWith('reviewPost') ? 1 : 0),
        );
        expect(
          host.calls,
          calls +
              (!reviewing &&
                      !phase.startsWith('ack') &&
                      !phase.startsWith('begin') &&
                      !phase.startsWith('pre')
                  ? 1
                  : 0),
        );
      },
    );
  }
  for (final disposing in [false, true]) {
    for (final hostFirst in [false, true]) {
      test(
        'both original edit cleanup acknowledgements required dispose=$disposing hostFirst=$hostFirst',
        () async {
          final records = await editRecords(),
              host = EditHost(),
              reader = RecheckHost();
          final store = FramedEditStore(records),
              c = framedEdit(records, host, reader, store);
          await c.load();
          store.verifies = 0;
          store.hold = 'pre';
          store.fence = Completer<void>();
          final hostAck = Completer<void>(), readerAck = Completer<void>();
          if (disposing) {
            host.disposal = () => hostAck.future;
            reader.disposal = () => readerAck.future;
          } else {
            host.cancellation = () => hostAck.future;
            reader.cancellation = () => readerAck.future;
          }
          final before = Map.of(records.values), pending = c.review('/output');
          await copy.waitUntil(() => store.entered == 'pre');
          Future<void>? stopping;
          if (disposing) {
            c.dispose();
            await copy.waitUntil(
              () => host.disposals == 1 && reader.disposals == 1,
            );
          } else {
            stopping = c.stop();
            await copy.waitUntil(
              () => host.cancels == 1 && reader.cancels == 1,
            );
          }
          store.fence!.complete();
          await Future<void>.delayed(Duration.zero);
          if (hostFirst) {
            hostAck.complete();
          } else {
            readerAck.complete();
          }
          await Future<void>.delayed(Duration.zero);
          expect(store.readBusy, true);
          expect(c.busy, true);
          expect(
            () => ImportedCommitEditStore(records).acquire(),
            throwsStateError,
          );
          if (hostFirst) {
            readerAck.complete();
          } else {
            hostAck.complete();
          }
          await stopping;
          await c.cleanupFuture;
          await pending;
          expect(store.readBusy, false);
          expect(host.calls, 0);
          expect(reader.calls, 0);
          expect(records.values, before);
          if (!c.isDisposed) {
            c.dispose();
            await c.cleanupFuture;
          }
        },
      );
    }
  }
  for (final readerFails in [false, true]) {
    test(
      'late original dual cleanup failure retains token readerFails=$readerFails',
      () async {
        final records = await editRecords(),
            host = EditHost(),
            reader = RecheckHost();
        final store = FramedEditStore(records),
            c = framedEdit(records, host, reader, store);
        await c.load();
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final hostAck = Completer<void>(), readerAck = Completer<void>();
        host.cancellation = () => hostAck.future;
        reader.cancellation = () => readerAck.future;
        final pending = c.review('/output');
        await copy.waitUntil(() => store.entered == 'pre');
        final stopping = c.stop();
        await copy.waitUntil(() => host.cancels == 1 && reader.cancels == 1);
        host.disposal = () async {};
        reader.disposal = () async {};
        c.dispose();
        await c.cleanupFuture;
        if (readerFails) {
          hostAck.complete();
          readerAck.completeError(StateError('private reader'));
        } else {
          readerAck.complete();
          hostAck.completeError(StateError('private host'));
        }
        await stopping;
        store.fence!.complete();
        await pending;
        expect(c.cleanupUncertain, true);
        expect(host.cancels, 1);
        expect(reader.cancels, 1);
        expect(store.readBusy, true);
        expect(
          () => ImportedCommitEditStore(records).acquire(),
          throwsStateError,
        );
        store.release(store.acquired!);
      },
    );
  }
  for (final ack in [false, true]) {
    test(
      'edit original token never releases replacement owner localAck=$ack',
      () async {
        final records = await editRecords(),
            host = EditHost(),
            reader = RecheckHost();
        final store = FramedEditStore(records),
            c = framedEdit(records, host, reader, store);
        await reviewEdit(c);
        if (ack) {
          host.fail = true;
          await c.prepare(c.draft!);
        }
        store.verifies = 0;
        store.hold = ack ? 'ack' : 'begin';
        store.fence = Completer<void>();
        final before = Map.of(records.values),
            pending = ack
                ? c.acknowledge(c.history!, inspectedAndStopped: true)
                : c.prepare(c.draft!);
        await copy.waitUntil(() => store.entered == store.hold);
        store.release(store.acquired!);
        final replacement = ImportedCommitEditStore(records),
            token = replacement.acquire();
        try {
          store.fence!.complete();
          await pending;
          c.dispose();
          await c.cleanupFuture;
          replacement.requireLease(token);
          expect(c.cleanupUncertain, true);
          expect(records.values, before);
        } finally {
          replacement.release(token);
        }
      },
    );
  }
  test(
    'automatic dual cleanup coalesces observable Stop and waits both workers',
    () async {
      final records = await editRecords(),
          host = EditHost(),
          reader = RecheckHost();
      final c = editController(records, host, reader);
      await c.load();
      final hostAck = Completer<void>(), readerAck = Completer<void>();
      host.cancellation = () => hostAck.future;
      reader.cancellation = () => readerAck.future;
      reader.onRead = (_) {
        reader.clean = false;
      };
      reader.fail = true;
      final pending = c.review('/output');
      await copy.waitUntil(() => host.cancels == 1 && reader.cancels == 1);
      var notifications = 0;
      c.addListener(() {
        notifications++;
      });
      expect(c.canStop, true);
      final stopping = c.stop();
      expect(c.canStop, false);
      expect(notifications, 1);
      await c.stop();
      expect(host.cancels, 1);
      expect(reader.cancels, 1);
      hostAck.complete();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      readerAck.complete();
      await stopping;
      await pending;
      expect(c.store.readBusy, false);
      c.dispose();
      await c.cleanupFuture;
    },
  );
  for (final phase in ['pre', 'begin']) {
    test('direct edit retains failed Stop warning during $phase', () async {
      final records = await editRecords(),
          host = EditHost(),
          reader = RecheckHost();
      final store = FramedEditStore(records),
          c = framedEdit(records, host, reader, store);
      addTearDown(() async {
        host.cancellation = null;
        c.dispose();
        await c.cleanupFuture;
      });
      await reviewEdit(c);
      await c.prepare(c.draft!);
      final previous = c.history!.lastPrepared!.request.digest;
      await c.load();
      if (phase == 'begin') await c.review('/output');
      store.verifies = 0;
      store.hold = phase;
      store.fence = Completer<void>();
      host.cancellation = () async => throw StateError('private host');
      final pending = phase == 'pre'
          ? c.review('/output')
          : c.prepare(c.draft!);
      try {
        await copy.waitUntil(() => store.entered == phase);
        await c.stop();
      } finally {
        store.fence!.complete();
        await pending;
      }
      expect(c.cleanupUncertain, isTrue);
      expect(store.readBusy, isTrue);
      expect(c.canReview, isFalse);
      expect(c.canAcknowledge, isFalse);
      expect(c.history!.lastPrepared!.request.digest, previous);
      expect(c.error, contains('cleanup is unconfirmed'));
      if (phase == 'begin') expect(c.error, contains('destination'));
    });
  }
  for (final phase in ['complete', 'recover']) {
    test(
      'edit Stop $phase preserves recovery authority and previous prepared output',
      () async {
        final records = await editRecords(),
            host = EditHost(),
            reader = RecheckHost();
        final store = FramedEditStore(records),
            c = framedEdit(records, host, reader, store);
        await reviewEdit(c);
        await c.prepare(c.draft!);
        final previous = c.history!.lastPrepared!.request.digest;
        await c.load();
        await c.review('/output');
        store.verifies = 0;
        store.hold = phase;
        store.fence = Completer<void>();
        if (phase == 'recover') host.fail = true;
        final pending = c.prepare(c.draft!);
        await copy.waitUntil(() => store.entered == phase);
        await c.stop();
        expect(store.readBusy, true);
        store.fence!.complete();
        await pending;
        expect(c.history!.latest!.phase, ImportedCommitEditPhase.unconfirmed);
        expect(c.history!.lastPrepared!.request.digest, previous);
        final calls = host.calls, reads = reader.calls;
        await c.acknowledge(c.history!, inspectedAndStopped: true);
        expect(c.history!.latest!.acknowledgedAt, isNotNull);
        expect(host.calls, calls);
        expect(reader.calls, reads);
        expect(c.canStop, false);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }
  for (final localAck in [false, true]) {
    test(
      'dual edit notification retirement is safe localAck=$localAck',
      () async {
        final records = await editRecords(),
            host = EditHost(),
            reader = RecheckHost();
        final c = editController(records, host, reader);
        await reviewEdit(c);
        if (localAck) {
          host.fail = true;
          await c.prepare(c.draft!);
        }
        final errors = <Object>[],
            oldHandler = FlutterError.onError,
            calls = host.calls,
            reads = reader.calls;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        c.addListener(() {
          if (c.busy) c.dispose();
        });
        if (localAck) {
          await c.acknowledge(c.history!, inspectedAndStopped: true);
        } else {
          await c.prepare(c.draft!);
        }
        await c.cleanupFuture;
        expect(errors, isEmpty);
        expect(c.store.readBusy, false);
        expect(host.calls, calls);
        expect(reader.calls, reads);
        expect(host.disposals, 1);
        expect(reader.disposals, 1);
      },
    );
  }
}
