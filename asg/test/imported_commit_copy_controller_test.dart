// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_commit_copy_controller.dart';
import 'package:asg/models/imported_commit_copy_request.dart';
import 'package:asg/models/imported_commit_copy_record.dart';
import 'package:asg/models/imported_commit_copy_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/imported_commit_copy_host.dart';
import 'package:asg/services/imported_commit_copy_store.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;

import 'imported_commit_proposal_controller_test.dart' as proposal;
import 'imported_plan_test.dart' show finding;
import 'imported_commit_copy_observation_test.dart' show copyObservationData;

class CopyRecords extends proposal.ProposalRecords {
  Completer<void>? admissionGate, completionGate, acknowledgementGate;
  void Function(ImportedCommitCopyRecord)? afterCopyWrite;
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    final raw = updates[ImportedCommitCopyStore.key('/project')];
    final record = raw == null ? null : ImportedCommitCopyRecord.decode(raw);
    if (record?.latest?.phase == ImportedCommitCopyPhase.pending) {
      await admissionGate?.future;
    }
    if (record?.latest?.phase == ImportedCommitCopyPhase.prepared) {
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
  final initial = await proposal.proposalRecords();
  final r = CopyRecords();
  r.values.addAll(initial.values);
  final c = proposal.proposalController(r);
  await c.load();
  await c.preview('lib/main.dart', '// proposed replacement');
  await c.save(c.proposal!);
  c.dispose();
  await RuntimeSetupStore(r)
      .save(const RuntimeSetup(python: '/trusted/python'));
  r.updatesSeen.clear();
  return r;
}

class CopyHost implements ImportedCommitCopyHost {
  int calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  bool supportedValue = true, clean = true, fail = false, failCleanup = false;
  Completer<ImportedCommitCopyObservation>? gate;
  void Function(ImportedCommitCopyRequest)? onPrepare;
  ImportedCommitCopyObservation? last;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedCommitCopyObservation? get lastObservation => last;
  @override
  Future<ImportedCommitCopyObservation> prepare(
    ImportedCommitCopyRequest request,
  ) async {
    calls++;
    onPrepare?.call(request);
    if (fail) throw StateError('private helper failure');
    final value = gate == null
        ? ImportedCommitCopyObservation.fromJson(
            jsonEncode(copyObservationData(request)),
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

ImportedCommitCopyController copyController(
  CopyRecords r,
  CopyHost host, {
  DateTime Function()? clock,
}) {
  var nonce = 0;
  return ImportedCommitCopyController(
    root: '/project',
    inspection: finding(),
    store: ImportedCommitCopyStore(r),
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

class FramedCopyStore extends ImportedCommitCopyStore {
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
    void Function() alive,
  ) async {
    final frame = ++verifies == 1 ? 'pre' : 'post';
    await waitFrame(frame);
    await super.verify(inputs, alive);
    verified = true;
    await waitFrame('${frame}Ack');
  }

  @override
  Future<ImportedCommitCopySelection> begin(
    ImportedCommitCopySelection selected,
    ImportedCommitCopyRequest request,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('begin');
    final value = await super.begin(selected, request, at, alive);
    await waitFrame('beginAck');
    return value;
  }

  @override
  Future<ImportedCommitCopyRecord> complete(
    ImportedCommitCopySelection selected,
    ImportedCommitCopyRequest request,
    ImportedCommitCopyObservation result,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('complete');
    final value = await super.complete(selected, request, result, at, alive);
    await waitFrame('completeAck');
    return value;
  }

  @override
  Future<ImportedCommitCopyRecord> recover(
    ImportedCommitCopySelection pending,
    ImportedCommitCopyRequest request,
    ImportedCommitCopyObservation? result,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('recover');
    final value = await super.recover(pending, request, result, at, alive);
    await waitFrame('recoverAck');
    return value;
  }

  @override
  Future<ImportedCommitCopyRecord> acknowledge(
    ImportedCommitCopyHistory selected,
    DateTime at,
    void Function() alive,
  ) async {
    await waitFrame('ack');
    final value = await super.acknowledge(selected, at, alive);
    await waitFrame('ackAck');
    return value;
  }
}

ImportedCommitCopyController framedController(
  CopyRecords records,
  CopyHost host,
  FramedCopyStore store,
) {
  var id = 0;
  return ImportedCommitCopyController(
    root: '/project',
    store: store,
    host: host,
    inspection: finding(),
    clock: () => DateTime.utc(2026),
    attemptId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

void main() {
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
          expect(() => ImportedCommitCopyStore(r).acquire(), throwsStateError);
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
            ImportedCommitCopyRecord.decode(
              r.values[ImportedCommitCopyStore.key('/project')]!,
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

  test(
    'closed or replaced destination picker cannot return an actionable path',
    () async {
      final r = await copyRecords(),
          host = CopyHost(),
          picker = DeferredCopyPicker();
      final c = ImportedCommitCopyController(
        root: '/project',
        inspection: finding(),
        store: ImportedCommitCopyStore(r),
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
      expect(r.values[ImportedCommitCopyStore.key('/project')], isNull);
    },
  );
  test('selected history digest and workspace root cannot silently retarget a copy', () async {
    final r = await copyRecords();
    for (final root in ['/project', '/other']) {
      final host = CopyHost();
      final c = ImportedCommitCopyController(
        root: root,
        inspection: finding(),
        expectedHistoryDigest: 'f' * 64,
        store: ImportedCommitCopyStore(r),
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
      final saved = ImportedCommitCopyRecord.decode(
        r.values[ImportedCommitCopyStore.key('/project')]!,
      );
      expect(saved.latest!.phase, ImportedCommitCopyPhase.pending);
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
          if (value.latest!.phase == ImportedCommitCopyPhase.pending) {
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
      if (record.latest!.phase == ImportedCommitCopyPhase.pending) {
        r.values.remove(ImportedPlanStore.key('/project'));
      }
    };
    await c.prepare(c.draft!);
    expect(host.calls, 0);
    expect(c.canPrepare, false);
    expect(c.error, isNotNull);
    final durable = ImportedCommitCopyRecord.decode(
      r.values[ImportedCommitCopyStore.key('/project')]!,
    );
    expect(durable.latest!.phase, ImportedCommitCopyPhase.pending);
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
        ImportedCommitCopyObservation.fromJson(
          jsonEncode(copyObservationData(request)),
          request: request,
        ),
      );
      await pending;
      expect(c.history!.latest!.phase, ImportedCommitCopyPhase.unconfirmed);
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
        final saved = ImportedCommitCopyRecord.decode(
          r.values[ImportedCommitCopyStore.key('/project')]!,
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
      expect(r.values[ImportedCommitCopyStore.key('/project')], isNull);
    },
  );
  test('lost completion confirmation preserves current UI until explicit history reload', () async {
    final r = await copyRecords(), host = CopyHost();
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    r.afterCopyWrite = (record) {
      if (record.latest!.phase == ImportedCommitCopyPhase.prepared) {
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
      ImportedCommitCopyRecord.decode(old.recordJson),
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
    host.clean = false;
    host.failCleanup = true;
    final c = copyController(r, host);
    await c.load();
    await c.review('/copies');
    await c.prepare(c.draft!);
    expect(c.cleanupUncertain, true);
    expect(c.canAcknowledge, false);
    final replacement = copyController(r, CopyHost());
    await replacement.load();
    expect(replacement.canReview, false);
    expect(replacement.canAcknowledge, false);
    replacement.dispose();
    c.dispose();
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
        final replacement = ImportedCommitCopyStore(r),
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
        expect(c.history!.latest!.phase, ImportedCommitCopyPhase.unconfirmed);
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
        final record = ImportedCommitCopyRecord.decode(
          r.values[ImportedCommitCopyStore.key('/project')]!,
        );
        if (phase == 'completeAck') expect(record.lastPrepared, isNotNull);
        if (phase == 'ackAck') expect(record.latest!.acknowledgedAt, isNotNull);
        c.dispose();
        await c.cleanupFuture;
        expect(host.cleanupConfirmed, true);
        expect(own.readBusy, true);
        expect(() => ImportedCommitCopyStore(r).acquire(), throwsStateError);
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
}
