// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_linked_commit_copy_controller.dart';
import 'package:asg/models/imported_linked_commit_copy_request.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';
import 'package:asg/services/imported_linked_commit_copy_host.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;

import 'imported_commit_proposal_controller_test.dart' as proposal;
import 'imported_linked_commit_context_test.dart' show planningInspection;
import 'imported_linked_commit_proposal_state_test.dart' show readyPreview;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceiptData;

class CopyRecords extends proposal.ProposalRecords {
  Completer<void>? admissionGate, completionGate, acknowledgementGate;
  void Function(ImportedLinkedCommitCopyRecord)? afterCopyWrite;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    final raw = updates[ImportedLinkedCommitCopyStore.key('/project')];
    final record = raw == null
        ? null
        : ImportedLinkedCommitCopyRecord.decode(raw);
    if (record?.latest?.phase == ImportedLinkedCommitCopyPhase.pending) {
      await admissionGate?.future;
    }
    if (record?.latest?.phase == ImportedLinkedCommitCopyPhase.prepared) {
      await completionGate?.future;
    }
    if (record?.latest?.acknowledgedAt != null) {
      await acknowledgementGate?.future;
    }
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (record != null) afterCopyWrite?.call(record);
  }
}

Future<CopyRecords> copyRecords() async {
  final f = await readyPreview();
  await f.c.preview('lib/main.dart', '// proposed replacement');
  await f.c.save(f.c.proposal!);
  final r = CopyRecords();
  r.values.addAll(f.records.values);
  r.updatesSeen.clear();
  return r;
}

class CopyHost implements ImportedLinkedCommitCopyHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool supportedValue = true, clean = true, fail = false, failCleanup = false;
  Completer<ImportedLinkedCommitCopyObservation>? gate;
  void Function(ImportedLinkedCommitCopyRequest)? onPrepare;
  ImportedLinkedCommitCopyObservation? last;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedLinkedCommitCopyObservation? get lastObservation => last;
  @override
  Future<ImportedLinkedCommitCopyObservation> prepare(
    ImportedLinkedCommitCopyRequest request,
  ) async {
    calls++;
    onPrepare?.call(request);
    if (fail) throw StateError('private helper failure');
    final value = gate == null
        ? ImportedLinkedCommitCopyObservation.fromJson(
            jsonEncode(linkedCopyReceiptData(request)),
            request: request,
          )
        : await gate!.future;
    last = value;
    return value;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
    if (failCleanup) throw StateError('private cleanup failure');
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

ImportedLinkedCommitCopyController copyController(
  CopyRecords r,
  CopyHost host, {
  DateTime Function()? clock,
}) {
  var nonce = 0;
  return ImportedLinkedCommitCopyController(
    root: '/project',
    inspection: planningInspection(),
    store: ImportedLinkedCommitCopyStore(r),
    host: host,
    clock: clock ?? () => DateTime.utc(2026),
    attemptId: () => (++nonce).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> waitUntil(bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Expected owned fixture boundary was not reached.');
}

class DeferredCopyPicker extends FolderPicker {
  final gate = Completer<String?>();
  @override
  bool get supported => true;
  @override
  Future<String?> pick() => gate.future;
}

class FramedCopyStore extends ImportedLinkedCommitCopyStore {
  FramedCopyStore(super.records);
  String? hold, entered;
  Completer<void>? fence;
  bool verified = false;
  void Function()? duringCheck;
  @override
  void requireInputs(Map<String, String?> inputs) {
    super.requireInputs(inputs);
    final callback = duringCheck;
    duringCheck = null;
    callback?.call();
  }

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
    void Function() alive, {
    required Object lease,
  }) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(inputs, alive, lease: lease);
    verified = true;
    await waitFrame('${frame}Ack');
  }

  @override
  Future<ImportedLinkedCommitCopySelection> begin(
    ImportedLinkedCommitCopySelection selected,
    ImportedLinkedCommitCopyRequest request,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('begin');
    final value = await super.begin(selected, request, at, alive, lease: lease);
    await waitFrame('beginAck');
    return value;
  }

  @override
  Future<ImportedLinkedCommitCopyRecord> complete(
    ImportedLinkedCommitCopySelection selected,
    ImportedLinkedCommitCopyRequest request,
    ImportedLinkedCommitCopyObservation result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('complete');
    final value = await super.complete(
      selected,
      request,
      result,
      at,
      alive,
      lease: lease,
    );
    await waitFrame('completeAck');
    return value;
  }

  @override
  Future<ImportedLinkedCommitCopyRecord> recover(
    ImportedLinkedCommitCopySelection pending,
    ImportedLinkedCommitCopyRequest request,
    ImportedLinkedCommitCopyObservation? result,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('recover');
    final value = await super.recover(
      pending,
      request,
      result,
      at,
      alive,
      lease: lease,
    );
    await waitFrame('recoverAck');
    return value;
  }

  @override
  Future<ImportedLinkedCommitCopyRecord> acknowledge(
    ImportedLinkedCommitCopyHistory selected,
    DateTime at,
    void Function() alive, {
    required Object lease,
  }) async {
    await waitFrame('ack');
    final value = await super.acknowledge(selected, at, alive, lease: lease);
    await waitFrame('ackAck');
    return value;
  }
}

ImportedLinkedCommitCopyController framedController(
  CopyRecords records,
  CopyHost host,
  FramedCopyStore store,
) {
  var id = 0;
  return ImportedLinkedCommitCopyController(
    root: '/project',
    store: store,
    host: host,
    inspection: planningInspection(),
    clock: () => DateTime.utc(2026),
    attemptId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

void main() {
  for (final frame in ['pre', 'postAck']) {
    test(
      'Stop reload at $frame preserves history without restoring consent',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final store = FramedCopyStore(r), c = framedController(r, host, store);
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
        });
        await c.load();
        await c.review('/copies');
        await c.prepare(c.draft!);
        await c.load();
        await c.review('/next');
        final previous = c.history!, before = Map.of(r.values);
        expect(c.canReviewReceipt(previous), isTrue);
        store.verifies = 0;
        store.hold = frame;
        store.fence = Completer<void>();
        final pending = c.load();
        try {
          await waitUntil(() => store.entered == frame);
          expect(c.stopAction, isNotNull);
          await c.stopAction!();
          expect(c.canStop, isFalse);
          expect(store.readBusy, isTrue);
          expect(c.canReviewReceipt(previous), isFalse);
        } finally {
          store.fence!.complete();
          await pending;
        }
        expect(c.error, contains('Reload stopped'));
        expect(store.readBusy, isFalse);
        expect(c.history, same(previous));
        expect(c.canReviewReceipt(previous), isFalse);
        expect(c.canReview, isFalse);
        expect(c.canPrepare, isFalse);
        expect(c.stale, isTrue);
        await c.load();
        expect(c.canReviewReceipt(c.history!), isTrue);
        expect(c.canReview, isTrue);
        expect(c.canPrepare, isFalse);
        expect(host.calls, 1);
        expect(host.cancels, 0);
        expect(r.values, before);
      },
    );
  }

  test('Stop reload cannot authorize recovery with the old receipt', () async {
    final r = await copyRecords(), host = CopyHost()..fail = true;
    final c = copyController(r, host);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
    });
    await c.load();
    await c.review('/copies');
    await c.prepare(c.draft!);
    final previous = c.history!, before = Map.of(r.values);
    expect(c.canAcknowledge, isTrue);
    void stop() => c.stopAction?.call();
    c.addListener(stop);
    await c.load();
    c.removeListener(stop);
    expect(c.canAcknowledge, isFalse);
    await c.acknowledge(previous, inspectedAndStopped: true);
    expect(c.history, same(previous));
    expect(r.values, before);
    await c.load();
    expect(c.canAcknowledge, isTrue);
  });

  for (final fails in [false, true]) {
    test(
      'Stop review drains the read without replacing a receipt, failure=$fails',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final store = FramedCopyStore(r), c = framedController(r, host, store);
        addTearDown(() async {
          c.dispose();
          await c.cleanupFuture;
        });
        await c.load();
        await c.review('/copies');
        await c.prepare(c.draft!);
        await c.load();
        await c.review('/next');
        final previous = c.draft!, receipt = c.reported!;
        final history = c.history!, before = Map.of(r.values);
        expect(history.lastPrepared, isNotNull);
        store.verifies = 0;
        store.hold = 'preAck';
        store.fence = Completer<void>();
        final pending = c.review('/other');
        late Future<void> Function() stop;
        try {
          await waitUntil(() => store.entered == 'preAck');
          expect(c.stopAction, isNotNull);
          stop = c.stopAction!;
          await stop();
          await stop();
          expect(c.stopAction, isNull);
          expect(c.busy, isTrue);
          expect(c.canReview, isFalse);
          expect(c.canPrepare, isFalse);
          expect(
            () => ImportedLinkedCommitCopyStore(r).acquire(),
            throwsStateError,
          );
        } finally {
          if (fails) {
            store.fence!.completeError(StateError('late read failure'));
          } else {
            store.fence!.complete();
          }
          await pending;
        }
        expect(c.error, contains('Copy review stopped'));
        expect(c.history, same(history));
        expect(c.reported, same(receipt));
        expect(c.draft, same(previous));
        expect(c.stale, isTrue);
        expect(store.readBusy, isFalse);
        expect(c.canReview, isTrue);
        await c.prepare(previous);
        expect(c.canPrepare, isFalse);
        store.verifies = 0;
        store.entered = null;
        store.fence = Completer<void>();
        final retry = c.review('/other');
        try {
          await waitUntil(() => store.entered == 'preAck');
          await stop();
          expect(c.canStop, isTrue);
        } finally {
          store.fence!.complete();
          await retry;
        }
        expect(c.error, isNull);
        expect(c.draft, isNot(same(previous)));
        expect(c.canPrepare, isTrue);
        expect(host.calls, 1);
        expect(host.cancels, 0);
        expect(r.values, before);
      },
    );
  }

  test(
    'Stop review at first notification skips verification and dispatch',
    () async {
      final r = await copyRecords(), host = CopyHost();
      final store = FramedCopyStore(r), c = framedController(r, host, store);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      expect(c.canReview, isTrue);
      c.addListener(() => c.stopAction?.call());
      store.verifies = 0;
      await c.review('/copies');
      expect(store.verifies, 0);
      expect(c.draft, isNull);
      expect(store.readBusy, isFalse);
      expect(c.error, contains('Copy review stopped'));
      expect(host.calls, 0);
      expect(host.cancels, 0);
      expect(r.updatesSeen, everyElement(isEmpty));
    },
  );

  test(
    'destination reversal during final input check prevents dispatch',
    () async {
      final r = await copyRecords(), host = CopyHost();
      final store = FramedCopyStore(r), c = framedController(r, host, store);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      await c.review('/copies');
      store.verified = false;

      var edited = false;
      await c.prepare(
        c.draft!,
        stillCurrent: () {
          if (store.verified && !edited) {
            store.duringCheck = () {
              edited = true;
              c.invalidateDraft();
              c.invalidateDraft();
            };
          }
          return true;
        },
      );
      expect(edited, isTrue);
      expect(host.calls, 0);
      expect(c.history!.lastPrepared, isNull);
      expect(c.history!.needsRecovery, isTrue);
      expect(c.canPrepare, isFalse);
      expect(store.readBusy, isFalse);
    },
  );

  test(
    'runtime change during final page check prevents copy dispatch',
    () async {
      final r = await copyRecords(), host = CopyHost();
      final store = FramedCopyStore(r), c = framedController(r, host, store);
      addTearDown(() async {
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      await c.review('/copies');
      store.verified = false;
      var changed = false;
      await c.prepare(
        c.draft!,
        stillCurrent: () {
          if (store.verified && !changed) {
            changed = true;
            r.values.remove('studio.runtimeSetup.v1');
          }
          return true;
        },
      );
      expect(changed, isTrue);
      expect(host.calls, 0);
      expect(c.history!.lastPrepared, isNull);
      expect(c.history!.needsRecovery, isTrue);
      expect(c.canPrepare, isFalse);
      expect(store.readBusy, isFalse);
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'closed or replaced destination picker cannot return an actionable path',
    () async {
      final r = await copyRecords(),
          host = CopyHost(),
          picker = DeferredCopyPicker();
      final c = ImportedLinkedCommitCopyController(
        root: '/project',
        inspection: planningInspection(),
        store: ImportedLinkedCommitCopyStore(r),
        host: host,
        picker: picker,
      );
      await c.load();
      final picked = c.pickDestination();
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      picker.gate.complete('/copies');
      expect(await picked, isNull);
      expect(c.draft, isNull);
      expect(host.calls, 0);
      expect(r.values[ImportedLinkedCommitCopyStore.key('/project')], isNull);
    },
  );
  test('selected history digest and workspace root cannot silently retarget a copy', () async {
    final r = await copyRecords();
    for (final root in ['/project', '/other']) {
      final host = CopyHost();
      final c = ImportedLinkedCommitCopyController(
        root: root,
        inspection: planningInspection(),
        expectedHistoryDigest: 'f' * 64,
        store: ImportedLinkedCommitCopyStore(r),
        host: host,
      );
      await c.load();
      expect(c.canReview, false);
      expect(c.currentProposal, isNull);
      expect(host.calls, 0);
      c.dispose();
    }
  });
  test('review has no writes; durable pending intent and fence precede helper entry', () async {
    final r = await copyRecords(), host = CopyHost();
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    expect(r.updatesSeen, everyElement(isEmpty));
    expect(host.calls, 0);
    host.onPrepare = (request) {
      final saved = ImportedLinkedCommitCopyRecord.decode(
        r.values[ImportedLinkedCommitCopyStore.key('/project')]!,
      );
      expect(saved.latest!.phase, ImportedLinkedCommitCopyPhase.pending);
      expect(saved.latest!.request.digest, request.digest);
    };
    await c.prepare(c.draft!);
    expect(host.calls, 1);
    expect(c.history!.lastPrepared, isNotNull);
    expect(c.error, isNull);
    expect(c.canPrepare, false);
    c.dispose();
  });
  test('failed and lost admission confirmation never dispatch and pending restart blocks replay', () async {
    for (final lost in [false, true]) {
      final r = await copyRecords(), host = CopyHost();
      final c = copyController(r, host);
      await c.load();
      await c.review('/copies');
      if (lost) {
        r.afterCopyWrite = (value) {
          if (value.latest!.phase == ImportedLinkedCommitCopyPhase.pending) {
            throw StateError('lost admission confirmation');
          }
        };
      } else {
        r.failWrites = true;
      }
      await c.prepare(c.draft!);
      expect(host.calls, 0);
      expect(c.error, isNotNull);
      r.afterCopyWrite = null;
      r.failWrites = false;
      c.dispose();
      final reopened = copyController(r, CopyHost());
      await reopened.load();
      expect(reopened.history!.needsRecovery, lost);
      expect(reopened.canPrepare, false);
      reopened.dispose();
    }
  });
  test('changed input after admission prevents dispatch and retains unconfirmed intent', () async {
    final r = await copyRecords(), host = CopyHost();
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    r.afterCopyWrite = (record) {
      if (record.latest!.phase == ImportedLinkedCommitCopyPhase.pending) {
        r.values.remove(ImportedPlanStore.key('/project'));
      }
    };
    await c.prepare(c.draft!);
    expect(host.calls, 0);
    expect(c.canPrepare, false);
    expect(c.error, isNotNull);
    final durable = ImportedLinkedCommitCopyRecord.decode(
      r.values[ImportedLinkedCommitCopyStore.key('/project')]!,
    );
    expect(durable.latest!.phase, ImportedLinkedCommitCopyPhase.pending);
    await c.load();
    expect(c.history!.needsRecovery, true);
    c.dispose();
  });
  test(
    'changed plan after helper entry retains receipt only as recovery evidence',
    () async {
      final r = await copyRecords(), host = CopyHost();
      host.gate = Completer();
      final c = copyController(r, host);
      await c.load();
      await c.review('/copies');
      final request = c.draft!;
      final pending = c.prepare(request);
      await waitUntil(() => host.calls == 1);
      r.values.remove(ImportedPlanStore.key('/project'));
      host.gate!.complete(
        ImportedLinkedCommitCopyObservation.fromJson(
          jsonEncode(linkedCopyReceiptData(request)),
          request: request,
        ),
      );
      await pending;
      expect(
        c.history!.latest!.phase,
        ImportedLinkedCommitCopyPhase.unconfirmed,
      );
      expect(c.history!.lastPrepared, isNull);
      expect(c.history!.latest!.observation, isNotNull);
      expect(c.canPrepare, false);
      c.dispose();
    },
  );
  test(
    'Stop and disposal during helper work cannot promote late success',
    () async {
      for (final dispose in [false, true]) {
        final r = await copyRecords(), host = CopyHost();
        host.gate = Completer();
        final c = copyController(r, host);
        await c.load();
        await c.review('/copies');
        final pending = c.prepare(c.draft!);
        await waitUntil(() => host.calls == 1);
        if (dispose) {
          c.dispose();
        } else {
          await c.stop();
        }
        await pending;
        final saved = ImportedLinkedCommitCopyRecord.decode(
          r.values[ImportedLinkedCommitCopyStore.key('/project')]!,
        );
        expect(saved.lastPrepared, isNull);
        expect(saved.needsRecovery, true);
        expect(host.clean, true);
        if (dispose) {
          expect(c.reported, isNull);
        } else {
          c.dispose();
        }
      }
    },
  );
  test(
    'disposal while admission waits prevents write and helper startup',
    () async {
      final r = await copyRecords(), host = CopyHost();
      final c = copyController(r, host);
      await c.load();
      await c.review('/copies');
      r.admissionGate = Completer();
      final pending = c.prepare(c.draft!);
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      r.admissionGate!.complete();
      await pending;
      expect(host.calls, 0);
      expect(r.values[ImportedLinkedCommitCopyStore.key('/project')], isNull);
    },
  );
  test('lost completion confirmation preserves current UI until explicit history reload', () async {
    final r = await copyRecords(), host = CopyHost();
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    r.afterCopyWrite = (record) {
      if (record.latest!.phase == ImportedLinkedCommitCopyPhase.prepared) {
        throw StateError('lost completion confirmation');
      }
    };
    await c.prepare(c.draft!);
    expect(c.history!.lastPrepared, isNull);
    expect(c.error, isNotNull);
    expect(host.calls, 1);
    r.afterCopyWrite = null;
    await c.load();
    expect(c.history!.lastPrepared, isNotNull);
    expect(c.canPrepare, false);
    expect(host.calls, 1);
    c.dispose();
  });
  test('operator acknowledgement neither replays nor promotes; foreign dialog snapshots refuse', () async {
    final r = await copyRecords(), host = CopyHost();
    host.fail = true;
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    await c.prepare(c.draft!);
    final old = c.history!;
    expect(old.needsRecovery, true);
    await c.acknowledge(old, inspectedAndStopped: false);
    expect(c.history!.needsRecovery, true);
    await c.acknowledge(
      ImportedLinkedCommitCopyRecord.decode(old.recordJson),
      inspectedAndStopped: true,
    );
    expect(c.history!.needsRecovery, true);
    await c.acknowledge(old, inspectedAndStopped: true);
    expect(c.history!.needsRecovery, false);
    expect(c.history!.lastPrepared, isNull);
    expect(host.calls, 1);
    expect(c.canReview, false);
    await c.load();
    expect(c.canReview, true);
    expect(c.canPrepare, false);
    c.dispose();
  });
  test('local recovery acknowledgement does not advertise an ineffective Stop copy', () async {
    final r = await copyRecords(), host = CopyHost();
    host.fail = true;
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    await c.prepare(c.draft!);
    r.acknowledgementGate = Completer();
    final pending = c.acknowledge(c.history!, inspectedAndStopped: true);
    await waitUntil(() => c.busy);
    expect(c.canStop, false);
    final cancels = host.cancels;
    await c.stop();
    expect(host.cancels, cancels);
    expect(c.busy, true);
    r.acknowledgementGate!.complete();
    await pending;
    expect(c.history!.needsRecovery, false);
    c.dispose();
  });
  test('cleanup uncertainty retains shared ownership and blocks a replacement controller', () async {
    final r = await copyRecords(), host = CopyHost();
    host.fail = true;
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    host.clean = false;
    host.failCleanup = true;
    await c.prepare(c.draft!);
    expect(c.cleanupUncertain, true);
    expect(c.canAcknowledge, false);
    await c.load();
    expect(c.store.readBusy, true);
    final replacement = copyController(r, CopyHost());
    await replacement.load();
    expect(replacement.canReview, false);
    expect(replacement.canAcknowledge, false);
    replacement.dispose();
    c.dispose();
  });
  test('equal reconstructed review cannot authorize dispatch and a failed admission consumes consent', () async {
    final r = await copyRecords(), host = CopyHost();
    final owned = copyController(r, host);
    await owned.load();
    await owned.review('/copies');
    final exact = owned.draft!;
    final equal = ImportedLinkedCommitCopyRequest.restore(
      exact.requestJson,
      saved: exact.saved,
    );
    await owned.prepare(equal);
    expect(host.calls, 0);
    expect(owned.canPrepare, true);
    r.failWrites = true;
    await owned.prepare(exact);
    expect(host.calls, 0);
    expect(owned.canPrepare, false);
    r.failWrites = false;
    await owned.prepare(exact);
    expect(host.calls, 0);
    await owned.load();
    expect(owned.canPrepare, false);
    await owned.review('/copies');
    expect(owned.draft!.attemptId, isNot(exact.attemptId));
    await owned.prepare(owned.draft!);
    expect(host.calls, 1);
    owned.dispose();
  });
  test('cleanup-uncertain refusal stays recovery-only even when the process has exited', () async {
    final r = await copyRecords(), host = CopyHost();
    host.gate = Completer();
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    final request = c.draft!, pending = c.prepare(c.draft!);
    await waitUntil(() => host.calls == 1);
    host.gate!.complete(
      ImportedLinkedCommitCopyObservation.fromJson(
        jsonEncode(linkedCopyReceiptData(request, reason: 'cleanup_uncertain')),
        request: request,
      ),
    );
    await pending;
    expect(c.history!.latest!.phase, ImportedLinkedCommitCopyPhase.unconfirmed);
    expect(c.history!.lastPrepared, isNull);
    expect(c.canPrepare, false);
    expect(c.error, isNotNull);
    c.dispose();
  });
  for (final phase in ['begin', 'pre', 'post', 'complete', 'recover', 'ack']) {
    test(
      'clean disposal retains original copy operation through held $phase storage frame',
      () async {
        final r = await copyRecords(), host = CopyHost();
        // All operation records and the actual source token belong to one store.
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        await c.load();
        await c.review('/copies');
        if (phase == 'ack') {
          host.fail = true;
          await c.prepare(c.draft!);
          expect(c.history!.needsRecovery, true);
        }
        if (phase == 'recover') host.fail = true;
        own.verifies = 0;
        own.hold = phase;
        own.fence = Completer<void>();
        final before = Map.of(r.values), calls = host.calls;
        var settled = false;
        final pending =
            (phase == 'ack'
                    ? c.acknowledge(c.history!, inspectedAndStopped: true)
                    : c.prepare(c.draft!))
                .then((_) {
                  settled = true;
                });
        try {
          await waitUntil(() => own.entered == phase);
          expect(host.cleanupConfirmed, true);
          expect(c.canStop, phase != 'ack');
          c.dispose();
          await waitUntil(() => host.disposals == 1);
          await Future<void>.delayed(Duration.zero);
          expect(settled, false);
          expect(own.readBusy, true);
          expect(
            () => ImportedLinkedCommitCopyStore(r).acquire(),
            throwsStateError,
          );
        } finally {
          own.fence!.complete();
          await pending;
          c.dispose();
        }
        expect(own.readBusy, false);
        expect(
          host.calls,
          phase == 'ack'
              ? calls
              : ['begin', 'pre'].contains(phase)
              ? 0
              : 1,
        );
        if (phase == 'begin' || phase == 'ack') expect(r.values, before);
        if (phase != 'begin' && phase != 'ack') {
          expect(
            ImportedLinkedCommitCopyRecord.decode(
              r.values[ImportedLinkedCommitCopyStore.key('/project')]!,
            ).lastPrepared,
            isNull,
          );
        }
      },
    );
  }
  test('copy busy notification disposal keeps original cleanup and avoids notifier assertion', () async {
    final r = await copyRecords(), host = CopyHost();
    final own = FramedCopyStore(r), c = framedController(r, host, own);
    await c.load();
    await c.review('/copies');
    final errors = <Object>[], oldHandler = FlutterError.onError;
    FlutterError.onError = (details) => errors.add(details.exception);
    addTearDown(() => FlutterError.onError = oldHandler);
    c.addListener(() {
      if (c.canStop) c.dispose();
    });
    await c.prepare(c.draft!);
    await Future<void>.delayed(Duration.zero);
    expect(errors, isEmpty);
    expect(host.calls, 0);
    expect(host.disposals, 1);
    expect(own.readBusy, false);
  });

  for (final disposeFirst in [false, true]) {
    test(
      'crossed copy cancellation and disposal acks retain original operation disposeFirst=$disposeFirst',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        await c.load();
        await c.review('/copies');
        own.verifies = 0;
        own.hold = 'pre';
        own.fence = Completer<void>();
        final cancelAck = Completer<void>(), disposeAck = Completer<void>();
        host.cancellation = () => cancelAck.future;
        host.disposal = () => disposeAck.future;
        final pending = c.prepare(c.draft!);
        await waitUntil(() => own.entered == 'pre');
        final stopping = c.stop();
        await waitUntil(() => host.cancels == 1);
        c.dispose();
        await waitUntil(() => host.disposals == 1);
        own.fence!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(own.readBusy, true);
        expect(c.busy, true);
        expect(host.calls, 0);
        if (disposeFirst) {
          disposeAck.complete();
          await c.cleanupFuture;
        } else {
          cancelAck.complete();
          await stopping;
        }
        expect(own.readBusy, true);
        if (disposeFirst) {
          cancelAck.complete();
          await stopping;
        } else {
          disposeAck.complete();
          await c.cleanupFuture;
        }
        await pending;
        expect(own.readBusy, false);
      },
    );
  }
  test(
    'failed Stop preserves copy cleanup warning after verification',
    () async {
      final r = await copyRecords(), host = CopyHost();
      final store = FramedCopyStore(r), c = framedController(r, host, store);
      addTearDown(() async {
        host.cancellation = null;
        c.dispose();
        await c.cleanupFuture;
      });
      await c.load();
      await c.review('/copies');
      await c.prepare(c.draft!);
      final previous = c.history!.lastPrepared!.request.digest;
      await c.load();
      await c.review('/second-copies');
      store.verifies = 0;
      store.hold = 'pre';
      store.fence = Completer<void>();
      host.cancellation = () async => throw StateError('private cancel');
      final pending = c.prepare(c.draft!);
      try {
        await waitUntil(() => store.entered == 'pre');
        await c.stop();
      } finally {
        store.fence!.complete();
        await pending;
      }
      expect(c.history!.lastPrepared!.request.digest, previous);
      expect(host.calls, 1);
      expect(store.readBusy, isTrue);
      expect(c.canReview, isFalse);
      expect(c.canAcknowledge, isFalse);
      expect(c.error, contains('cleanup is unconfirmed'));
      expect(c.error, contains('destination'));
    },
  );
  for (final lateCancelFailure in [false, true]) {
    test(
      'failed original copy cleanup ack stays sticky lateCancel=$lateCancelFailure',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final store = FramedCopyStore(r), c = framedController(r, host, store);
        await c.load();
        await c.review('/copies');
        store.verifies = 0;
        store.hold = 'pre';
        store.fence = Completer<void>();
        final ack = Completer<void>();
        host.disposal = () async {
          if (!lateCancelFailure) throw StateError('PRIVATE_DISPOSE');
        };
        if (lateCancelFailure) {
          host.cancellation = () async {
            await ack.future;
            throw StateError('PRIVATE_CANCEL');
          };
        }
        final pending = c.prepare(c.draft!);
        await waitUntil(() => store.entered == 'pre');
        final stopping = lateCancelFailure ? c.stop() : null;
        if (lateCancelFailure) await waitUntil(() => host.cancels == 1);
        c.dispose();
        await c.cleanupFuture;
        store.fence!.complete();
        if (lateCancelFailure) {
          ack.complete();
          await stopping;
        }
        await pending;
        expect(host.cleanupConfirmed, true);
        expect(c.cleanupUncertain, true);
        expect(store.readBusy, true);
        expect(host.calls, 0);
      },
    );
  }
  for (final ack in [false, true]) {
    test(
      'lost original copy or ACK token never releases replacement ack=$ack',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        await c.load();
        await c.review('/copies');
        if (ack) {
          host.fail = true;
          await c.prepare(c.draft!);
        }
        own.verifies = 0;
        own.hold = ack ? 'ack' : 'pre';
        own.fence = Completer<void>();
        final pending = ack
            ? c.acknowledge(c.history!, inspectedAndStopped: true)
            : c.prepare(c.draft!);
        await waitUntil(() => own.entered == own.hold);
        c.dispose();
        await c.cleanupFuture;
        own.release(
          own.acquired!,
        ); // Explicit disposable fixture reconciliation only.
        final replacement = ImportedLinkedCommitCopyStore(r),
            token = replacement.acquire();
        try {
          own.fence!.complete();
          await pending;
          replacement.requireLease(token);
          expect(replacement.readBusy, true);
          expect(c.cleanupUncertain, true);
        } finally {
          replacement.release(token);
        }
      },
    );
  }
  test('coalesced automatic cleanup announces Stop immediately and preserves recovery authority', () async {
    final r = await copyRecords(), host = CopyHost();
    final own = FramedCopyStore(r), c = framedController(r, host, own);
    await c.load();
    await c.review('/copies');
    host.fail = true;
    host.clean = false;
    final ack = Completer<void>();
    host.cancellation = () => ack.future;
    final pending = c.prepare(c.draft!);
    await waitUntil(() => host.cancels == 1);
    expect(c.canStop, true);
    var sawStopped = false;
    c.addListener(() {
      if (c.busy && !c.canStop) sawStopped = true;
    });
    final stopping = c.stop();
    expect(sawStopped, true);
    expect(c.canStop, false);
    expect(host.cancels, 1);
    expect(own.readBusy, true);
    ack.complete();
    await stopping;
    await pending;
    expect(c.history!.needsRecovery, true);
    expect(c.history!.lastPrepared, isNull);
    expect(own.readBusy, false);
    c.dispose();
    await c.cleanupFuture;
  });
  test('retained Stop cannot cancel a later original copy', () async {
    final records = await copyRecords(), host = CopyHost();
    final store = FramedCopyStore(records);
    final c = framedController(records, host, store);
    await c.load();
    await c.review('/copies');
    final first = c.prepare(c.draft!);
    final retained = c.stopAction!;
    await first;
    expect(c.stopAction, isNull);
    final previous = c.history!.lastPrepared!.request.digest;

    await c.load();
    await c.review('/second-copies');
    store.hold = 'complete';
    store.fence = Completer<void>();
    final second = c.prepare(c.draft!);
    await waitUntil(() => store.entered == 'complete');
    final receipt = c.reported!;
    final current = c.stopAction!;
    try {
      await retained();
      expect(host.cancels, 0);
      expect(c.canStop, isTrue);
      await Future.wait([current(), current()]);
      expect(host.cancels, 1);
      expect(c.stopAction, isNull);
      expect(store.readBusy, isTrue);
    } finally {
      store.fence!.complete();
      await second;
      c.dispose();
      await c.cleanupFuture;
    }
    final cancels = host.cancels;
    await current();
    expect(host.cancels, cancels);
    expect(host.calls, 2);
    expect(store.readBusy, isFalse);
    expect(c.history!.needsRecovery, isTrue);
    expect(c.history!.lastPrepared!.request.digest, previous);
    expect(c.reported, same(receipt));
  });

  for (final phase in ['complete', 'recover']) {
    test(
      'Stop during $phase refuses promotion but alive recovery preserves receipt and lastPrepared',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        await c.load();
        await c.review('/copies');
        await c.prepare(c.draft!);
        final previous = c.history!.lastPrepared!;
        await c.load();
        await c.review('/second-copies');
        own.verifies = 0;
        own.hold = phase;
        own.fence = Completer<void>();
        if (phase == 'recover') host.fail = true;
        final pending = c.prepare(c.draft!);
        await waitUntil(() => own.entered == phase);
        final receipt = c.reported;
        await c.stop();
        expect(own.readBusy, true);
        expect(c.canStop, false);
        own.fence!.complete();
        await pending;
        expect(
          c.history!.latest!.phase,
          ImportedLinkedCommitCopyPhase.unconfirmed,
        );
        expect(c.history!.needsRecovery, true);
        expect(
          c.history!.lastPrepared!.request.digest,
          previous.request.digest,
        );
        expect(c.reported, same(receipt));
        expect(host.calls, 2);
        expect(own.readBusy, false);
        final beforeCalls = host.calls;
        await c.acknowledge(c.history!, inspectedAndStopped: true);
        expect(c.history!.needsRecovery, false);
        expect(
          c.history!.lastPrepared!.request.digest,
          previous.request.digest,
        );
        expect(host.calls, beforeCalls);
        expect(c.canPrepare, false);
        c.dispose();
        await c.cleanupFuture;
      },
    );
  }

  for (final localAck in [false, true]) {
    test(
      'disposal from ${localAck ? 'local ACK busy' : 'copy Stop'} notification is safe and starts no new helper',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final store = FramedCopyStore(r), c = framedController(r, host, store);
        await c.load();
        await c.review('/copies');
        if (localAck) {
          host.fail = true;
          await c.prepare(c.draft!);
        } else {
          store.verifies = 0;
          store.hold = 'pre';
          store.fence = Completer<void>();
        }
        final beforeCalls = host.calls,
            errors = <Object>[],
            oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        if (localAck) {
          c.addListener(() {
            if (c.busy && !c.canStop) c.dispose();
          });
          await c.acknowledge(c.history!, inspectedAndStopped: true);
        } else {
          final pending = c.prepare(c.draft!);
          await waitUntil(() => store.entered == 'pre');
          c.addListener(() {
            if (c.busy && !c.canStop) c.dispose();
          });
          final stopping = c.stop();
          store.fence!.complete();
          await stopping;
          await pending;
        }
        await c.cleanupFuture;
        expect(errors, isEmpty);
        expect(host.disposals, 1);
        expect(host.calls, beforeCalls);
        expect(store.readBusy, false);
        expect(c.history!.needsRecovery, true);
      },
    );
  }

  for (final phase in [
    'beginAck',
    'preAck',
    'postAck',
    'completeAck',
    'recoverAck',
    'ackAck',
  ]) {
    test(
      'already committed $phase response retains ownership and exact durable bytes after disposal',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        await c.load();
        await c.review('/copies');
        if (phase == 'ackAck') {
          host.fail = true;
          await c.prepare(c.draft!);
        }
        if (phase == 'recoverAck') host.fail = true;
        own.verifies = 0;
        own.hold = phase;
        own.fence = Completer<void>();
        final callsBefore = host.calls;
        final pending = phase == 'ackAck'
            ? c.acknowledge(c.history!, inspectedAndStopped: true)
            : c.prepare(c.draft!);
        await waitUntil(() => own.entered == phase);
        final durable = Map.of(r.values);
        final record = ImportedLinkedCommitCopyRecord.decode(
          r.values[ImportedLinkedCommitCopyStore.key('/project')]!,
        );
        if (phase == 'completeAck') expect(record.lastPrepared, isNotNull);
        if (phase == 'ackAck') expect(record.latest!.acknowledgedAt, isNotNull);
        c.dispose();
        await c.cleanupFuture;
        expect(host.cleanupConfirmed, true);
        expect(own.readBusy, true);
        expect(
          () => ImportedLinkedCommitCopyStore(r).acquire(),
          throwsStateError,
        );
        own.fence!.complete();
        await pending;
        expect(own.readBusy, false);
        expect(r.values, durable);
        expect(
          host.calls,
          phase == 'ackAck'
              ? callsBefore
              : ['beginAck', 'preAck'].contains(phase)
              ? 0
              : 1,
        );
      },
    );
  }
  for (final phase in ['loadHistory', 'loadSelected', 'review']) {
    for (final ack in [false, true]) {
      test(
        'linked $phase retains original lease through held response ack=$ack',
        () async {
          final r = await copyRecords(), host = CopyHost();
          final own = FramedCopyStore(r), c = framedController(r, host, own);
          if (phase == 'review') await c.load();
          own.verifies = 0;
          own.hold =
              '${phase == 'loadSelected' ? 'post' : 'pre'}${ack ? 'Ack' : ''}';
          own.fence = Completer<void>();
          final before = Map.of(r.values);
          final pending = phase == 'review' ? c.review('/copies') : c.load();
          try {
            await waitUntil(() => own.entered == own.hold);
            c.dispose();
            await waitUntil(() => host.disposals == 1);
            await Future<void>.delayed(Duration.zero);
            expect(c.busy, true);
            expect(c.canStop, false);
            expect(own.readBusy, true);
            expect(
              () => ImportedLinkedCommitCopyStore(r).acquire(),
              throwsStateError,
            );
          } finally {
            own.fence!.complete();
            await pending;
            c.dispose();
          }
          expect(own.readBusy, false);
          expect(r.values, before);
          expect(host.calls, 0);
        },
      );
    }
  }

  for (final reviewing in [false, true]) {
    test(
      'linked load/review busy notification retires safely review=$reviewing',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        if (reviewing) await c.load();
        final before = Map.of(r.values), errors = <Object>[];
        final oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        c.addListener(() {
          if (c.busy) c.dispose();
        });
        if (reviewing) {
          await c.review('/copies');
        } else {
          await c.load();
        }
        await c.cleanupFuture;
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(own.readBusy, false);
        expect(host.calls, 0);
        expect(host.disposals, 1);
        expect(r.values, before);
      },
    );
  }
  for (final reviewing in [false, true]) {
    test(
      'linked load/review never releases replacement token review=$reviewing',
      () async {
        final r = await copyRecords(), host = CopyHost();
        final own = FramedCopyStore(r), c = framedController(r, host, own);
        if (reviewing) await c.load();
        own.verifies = 0;
        own.hold = 'pre';
        own.fence = Completer<void>();
        final before = Map.of(r.values);
        final pending = reviewing ? c.review('/copies') : c.load();
        await waitUntil(() => own.entered == 'pre');
        own.release(own.acquired!);
        final replacement = ImportedLinkedCommitCopyStore(r);
        final token = replacement.acquire();
        try {
          own.fence!.complete();
          await pending;
          c.dispose();
          await c.cleanupFuture;
          replacement.requireLease(token);
          expect(c.cleanupUncertain, true);
          expect(own.readBusy, true);
          expect(r.values, before);
          expect(host.calls, 0);
        } finally {
          replacement.release(token);
        }
      },
    );
  }
}
