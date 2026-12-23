// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_joint_commit_edit_comparison_controller.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_observation.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_host.dart';
import 'package:asg/services/imported_joint_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_joint_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    show receipt;
import 'imported_joint_commit_edit_comparison_request_test.dart' show intent;

ImportedJointCommitEditComparisonObservation observed(
  ImportedJointCommitEditComparisonRequest r, [
  String? reason,
]) {
  final d = receipt(r);
  if (reason != null) {
    d['status'] = 'refused';
    d['reason'] = reason;
    for (final k in ImportedJointCommitEditComparisonRequest.observationFacts) {
      d[k] = null;
    }
  }
  return ImportedJointCommitEditComparisonObservation.fromJson(
    jsonEncode(d),
    request: r,
  );
}

class Host implements ImportedJointCommitEditComparisonHost {
  @override
  bool supported = true;
  @override
  bool cleanupConfirmed = true;
  @override
  ImportedJointCommitEditComparisonObservation? lastObservation;
  var calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  Future<ImportedJointCommitEditComparisonObservation> Function(
    ImportedJointCommitEditComparisonRequest,
  )?
  action;
  @override
  Future<ImportedJointCommitEditComparisonObservation> compare(
    ImportedJointCommitEditComparisonRequest r,
  ) async {
    calls++;
    final value = await (action?.call(r) ?? Future.value(observed(r)));
    lastObservation = value;
    return value;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await cancellation?.call();
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await disposal?.call();
  }
}

ImportedJointCommitEditComparisonController controller(
  Records records,
  Host host,
) {
  final r = intent();
  return ImportedJointCommitEditComparisonController(
    root: r.root,
    selectedAttemptId: r.editAttemptId,
    store: ImportedJointCommitEditComparisonStore(
      records,
      selectionRunner: (j) async => runJointComparisonSelectionJob(j),
    ),
    host: host,
    comparisonId: () => r.comparisonId,
  );
}

Future<void> until(bool Function() test) async {
  for (var i = 0; i < 1000 && !test(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(test(), true);
}

class TrackingComparisonStore extends ImportedJointCommitEditComparisonStore {
  TrackingComparisonStore(super.records)
    : super(
        selectionRunner: (job) async => runJointComparisonSelectionJob(job),
      );
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();
}

ImportedJointCommitEditComparisonController trackedController(
  Records records,
  Host host,
  TrackingComparisonStore store,
) {
  final r = intent();
  return ImportedJointCommitEditComparisonController(
    root: r.root,
    selectedAttemptId: r.editAttemptId,
    store: store,
    host: host,
    comparisonId: () => r.comparisonId,
  );
}

void main() {
  for (final getter in ['canCompare', 'stale', 'resultCurrent', 'canOpenSdk']) {
    test(
      'witnessed conflict via $getter requires a fresh comparison',
      () async {
        final records = ready(), host = Host();
        final owner = controller(records, host);
        addTearDown(() async {
          owner.dispose();
          await owner.cleanupFuture;
        });
        await owner.load();
        final request = owner.request!;
        if (getter != 'canCompare') await owner.compare(request);
        final result = owner.result,
            count = records.writes.length,
            calls = host.calls;
        final original = Map.of(records.values);
        var notifications = 0;
        owner.addListener(() => notifications++);
        records.values[InspectedFolderStore.key] = '[]';
        final blocked = switch (getter) {
          'stale' => owner.stale,
          'resultCurrent' => !owner.resultCurrent,
          'canOpenSdk' => !owner.canOpenSdk,
          _ => !owner.canCompare,
        };
        records.values.addAll(original);
        expect(blocked, isTrue);
        expect(notifications, 0);
        expect(owner.stale, isTrue);
        expect(owner.canCompare, isFalse);
        expect(owner.canOpenSdk, isFalse);
        expect(owner.resultCurrent, isFalse);
        if (result == null) {
          await owner.compare(request);
        } else {
          expect(await owner.verifySdkHandoff(request, result), isFalse);
          expect(owner.result, same(result));
          expect(owner.lastObserved, same(result));
          expect(owner.lastObservedRequest, same(request));
        }
        expect(records.writes, hasLength(count));
        expect(host.calls, calls);
        await owner.load();
        expect(owner.canCompare, isTrue);
        expect(owner.canOpenSdk, isFalse);
        await owner.compare(owner.request!);
        expect(owner.canOpenSdk, isTrue);
        expect(host.calls, calls + 1);
        expect(records.values, original);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }

  test('witnessed conflict cannot retire a reentrant reload', () async {
    final records = ready(), host = Host();
    final owner = controller(records, host);
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    await owner.load();
    await owner.compare(owner.request!);
    const key = InspectedFolderStore.key;
    final original = records.values[key]!;
    records.values[key] = '[]';
    late Future<void> reload;
    records.trigger = key;
    records.onGet = () {
      records.values[key] = original;
      reload = owner.load();
    };
    expect(owner.resultCurrent, isFalse);
    await reload;
    expect(owner.canCompare, isTrue);
    await owner.compare(owner.request!);
    expect(owner.canOpenSdk, isTrue);
    expect(host.calls, 2);
  });

  test('witnessed conflict during comparison rejects late success', () async {
    final records = ready(), host = Host();
    final owner = controller(records, host);
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    await owner.load();
    final pending = Completer<ImportedJointCommitEditComparisonObservation>();
    host.action = (_) => pending.future;
    final request = owner.request!, comparing = owner.compare(request);
    await until(() => host.calls == 1);
    const key = InspectedFolderStore.key;
    final original = records.values[key]!;
    records.values[key] = '[]';
    expect(owner.stale, isTrue);
    records.values[key] = original;
    pending.complete(observed(request));
    await comparing;
    expect(owner.result, isNull);
    expect(owner.canOpenSdk, isFalse);
    expect(owner.store.readBusy, isFalse);
  });

  test('SDK entry rejects replaced observations and foreign leases before verification', () async {
    final records = ready(), host = Host();
    final owner = controller(records, host);
    addTearDown(() async {
      owner.dispose();
      await owner.cleanupFuture;
    });
    await owner.load();
    await owner.compare(owner.request!);
    final oldRequest = owner.resultRequest!, oldResult = owner.result!;
    await owner.load();
    await owner.compare(owner.request!);
    final request = owner.resultRequest!, result = owner.result!;
    expect(request.requestJson, oldRequest.requestJson);
    final count = records.writes.length;
    expect(await owner.verifySdkHandoff(oldRequest, result), isFalse);
    expect(await owner.verifySdkHandoff(request, oldResult), isFalse);
    final other = owner.store.acquire();
    try {
      expect(await owner.verifySdkHandoff(request, result), isFalse);
      owner.store.requireLease(other);
    } finally {
      owner.store.release(other);
    }
    expect(records.writes, hasLength(count));
    expect(await owner.verifySdkHandoff(request, result), isTrue);
    expect(records.writes, hasLength(count + 1));
    expect(records.writes.last, isEmpty);
    expect(host.calls, 2);
  });

  for (final mode in [
    'Stop',
    'dispose',
    'post-update disposal',
    'post-update change',
  ]) {
    test('SDK verification rejects $mode without another host call', () async {
      final records = ready(), host = Host();
      final owner = controller(records, host);
      addTearDown(() async {
        if (!owner.isDisposed) owner.dispose();
        await owner.cleanupFuture;
      });
      await owner.load();
      await owner.compare(owner.request!);
      final request = owner.resultRequest!, result = owner.result!;
      var checks = 0;
      records.beforeCommit = () {
        checks++;
        expect(owner.busy, isTrue);
        expect(owner.canStop, isTrue);
        if (mode == 'Stop') unawaited(owner.stop());
        if (mode == 'dispose') owner.dispose();
        expect(owner.store.acquire, throwsStateError);
      };
      owner.addListener(() {
        if (owner.busy) return;
        if (mode == 'post-update disposal') owner.dispose();
        if (mode == 'post-update change') records.values.clear();
      });
      final pending = owner.verifySdkHandoff(request, result);
      expect(await owner.verifySdkHandoff(request, result), isFalse);
      expect(await pending, isFalse);
      await owner.cleanupFuture;
      expect(checks, 1);
      expect(owner.store.readBusy, isFalse);
      expect(host.calls, 1);
      expect(host.cancels, 0);
      expect(owner.lastObserved, same(result));
      if (mode == 'Stop') {
        records.beforeCommit = null;
        expect(await owner.verifySdkHandoff(request, result), isTrue);
      }
    });
  }

  for (final action in ['Stop', 'dispose']) {
    test(
      'actual $action inside conditional authorization prevents native dispatch',
      () async {
        final records = ready(),
            host = Host(),
            own = controller(ready(), Host());
        own.dispose();
        await own.cleanupFuture;
        final active = controller(records, host);
        await active.load();
        records.beforeCommit = () {
          if (action == 'Stop') {
            unawaited(active.stop());
          } else {
            active.dispose();
          }
        };
        await active.compare(active.request!);
        await active.cleanupFuture;
        expect(host.calls, 0);
        expect(active.store.readBusy, isFalse);
        expect(records.writes, everyElement(isEmpty));
        active.dispose();
        await active.cleanupFuture;
      },
    );
  }

  test(
    'storage getter retirement cannot resurrect canCompare or resultCurrent',
    () async {
      for (final stage in ['consent', 'result']) {
        final records = ready(), host = Host(), c = controller(ready(), Host());
        c.dispose();
        await c.cleanupFuture;
        final active = controller(records, host);
        await active.load();
        if (stage == 'result') await active.compare(active.request!);
        final lease = active.store.acquire(), r = intent();
        final selected = await active.store.read(
          r.root,
          lease: lease,
          selectedAttemptId: r.editAttemptId,
          comparisonId: r.comparisonId,
          alive: () {},
        );
        active.store.release(lease);
        records.trigger = selected.inputs.keys.last;
        records.onGet = active.dispose;
        expect(
          stage == 'consent' ? active.canCompare : active.resultCurrent,
          isFalse,
        );
        await active.cleanupFuture;
        expect(active.isDisposed, isTrue);
        expect(active.store.readBusy, isFalse);
      }
    },
  );

  test(
    'exact selected identity is one-use and comparison never changes journals',
    () async {
      final records = ready(), host = Host();
      final own = controller(records, host);
      await own.load();
      final r = own.request!;
      expect(own.canCompare, true);
      final before = Map.of(records.values);
      await own.compare(r);
      expect(own.resultCurrent, true);
      expect(own.lastObserved, own.result);
      expect(own.lastObservedRequest, same(r));
      expect(own.canCompare, false);
      await own.compare(r);
      expect(host.calls, 1);
      expect(records.values, before);
      expect(records.writes, everyElement(isEmpty));
      own.dispose();
    },
  );
  test('reload revokes old dialog even when bound wire is equal', () async {
    final host = Host();
    final own = controller(ready(), host);
    await own.load();
    final old = own.request!;
    await own.load();
    expect(old.matches(own.request!), true);
    expect(identical(old, own.request), false);
    await own.compare(old);
    expect(host.calls, 0);
    expect(own.result, isNull);
    own.dispose();
  });
  test('input change after consent selection prevents host dispatch', () async {
    final records = ready(), host = Host();
    final own = controller(records, host);
    await own.load();
    final r = own.request!;
    records.values[InspectedFolderStore.key] = '[]';
    await own.compare(r);
    expect(host.calls, 0);
    expect(own.resultCurrent, false);
    own.dispose();
  });
  test('optimistic host cleanup cannot override receipt uncertainty', () async {
    final records = ready(),
        host = Host()..action = (r) async => observed(r, 'cleanup_uncertain');
    final c = controller(records, host);
    await c.load();
    await c.compare(c.request!);
    expect(c.cleanupUncertain, true);
    expect(c.store.readBusy, true);
    expect(c.resultCurrent, false);
    await c.load();
    expect(host.calls, 1);
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(c.store.readBusy, true);
  });
  test(
    'Stop latches late receipt uncertainty before rejecting stale success',
    () async {
      final gate = Completer<ImportedJointCommitEditComparisonObservation>(),
          host = Host()..action = (_) => gate.future;
      final c = controller(ready(), host);
      await c.load();
      final r = c.request!, pending = c.compare(c.request!);
      await until(() => host.calls == 1);
      await c.stop();
      gate.complete(observed(r, 'cleanup_uncertain'));
      await pending;
      expect(c.cleanupUncertain, true);
      expect(c.store.readBusy, true);
      expect(c.resultCurrent, false);
      c.dispose();
    },
  );
  test('dispose retains shared lease until late host settlement despite optimistic dispose', () async {
    final gate = Completer<ImportedJointCommitEditComparisonObservation>(),
        host = Host()..action = (_) => gate.future;
    final c = controller(ready(), host);
    await c.load();
    final r = c.request!, pending = c.compare(c.request!);
    await until(() => host.calls == 1);
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(c.store.readBusy, true);
    gate.complete(observed(r));
    await pending;
    expect(c.store.readBusy, false);
    expect(c.resultCurrent, false);
    expect(c.result, isNull);
  });
  test(
    'previous successful observation stays historical after later refusal',
    () async {
      final host = Host();
      final own = controller(ready(), host);
      await own.load();
      await own.compare(own.request!);
      final before = own.lastObserved;
      await own.load();
      host.action = (r) async => observed(r, 'input_changed');
      await own.compare(own.request!);
      expect(own.lastObserved, same(before));
      expect(
        own.result!.status,
        ImportedJointCommitEditComparisonStatus.refused,
      );
      own.dispose();
    },
  );
  for (final disposing in [false, true]) {
    test(
      'linked comparison retains original cleanup response disposing=$disposing',
      () async {
        final records = ready(), host = Host(), ack = Completer<void>();
        final gate = Completer<ImportedJointCommitEditComparisonObservation>();
        host.action = (_) => gate.future;
        if (disposing) {
          host.disposal = () => ack.future;
        } else {
          host.cancellation = () => ack.future;
        }
        final c = controller(records, host);
        await c.load();
        final before = Map.of(records.values),
            request = c.request!,
            pending = c.compare(c.request!);
        await until(() => host.calls == 1);
        Future<void>? stopping;
        if (disposing) {
          c.dispose();
          await until(() => host.disposals == 1);
        } else {
          stopping = c.stop();
          await until(() => host.cancels == 1);
        }
        gate.complete(observed(request));
        await until(() => host.lastObservation != null);
        await Future<void>.delayed(Duration.zero);
        try {
          expect(c.busy, true);
          expect(c.store.readBusy, true);
          expect(
            () => ImportedJointCommitEditComparisonStore(records).acquire(),
            throwsStateError,
          );
        } finally {
          ack.complete();
          await stopping;
          await pending;
          c.dispose();
          await Future<void>.delayed(Duration.zero);
        }
        expect(c.store.readBusy, false);
        expect(c.resultCurrent, false);
        expect(records.values, before);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }
  for (final fromStop in [false, true]) {
    test(
      'linked comparison notification disposal is safe fromStop=$fromStop',
      () async {
        final records = ready(),
            host = Host(),
            gate = Completer<ImportedJointCommitEditComparisonObservation>();
        host.action = (_) => gate.future;
        final c = controller(records, host);
        await c.load();
        final request = c.request!;
        final errors = <Object>[], oldHandler = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exception);
        addTearDown(() => FlutterError.onError = oldHandler);
        var notifications = 0;
        c.addListener(() {
          notifications++;
          if (notifications == (fromStop ? 2 : 1)) c.dispose();
        });
        final pending = c.compare(request);
        if (fromStop) {
          await until(() => host.calls == 1);
          await c.stop();
        }
        gate.complete(observed(request));
        await pending;
        await Future<void>.delayed(Duration.zero);
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        expect(c.store.readBusy, false);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }
  for (final disposeFirst in [false, true]) {
    test(
      'linked comparison crossed cleanup keeps exact original frames disposeFirst=$disposeFirst',
      () async {
        final records = ready(),
            host = Host(),
            cancelAck = Completer<void>(),
            disposeAck = Completer<void>();
        final gate = Completer<ImportedJointCommitEditComparisonObservation>();
        host.action = (_) => gate.future;
        host.cancellation = () => cancelAck.future;
        host.disposal = () => disposeAck.future;
        final c = controller(records, host);
        await c.load();
        final request = c.request!,
            before = Map.of(records.values),
            pending = c.compare(c.request!);
        await until(() => host.calls == 1);
        final stopping = c.stop();
        await until(() => host.cancels == 1);
        c.dispose();
        await until(() => host.disposals == 1);
        gate.complete(observed(request));
        await until(() => host.lastObservation != null);
        await Future<void>.delayed(Duration.zero);
        expect(c.store.readBusy, true);
        if (disposeFirst) {
          disposeAck.complete();
          await c.cleanupFuture;
        } else {
          cancelAck.complete();
          await stopping;
        }
        expect(c.store.readBusy, true);
        if (disposeFirst) {
          cancelAck.complete();
          await stopping;
        } else {
          disposeAck.complete();
          await c.cleanupFuture;
        }
        await pending;
        expect(c.store.readBusy, false);
        expect(records.values, before);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }
  for (final lateCancel in [false, true]) {
    test(
      'linked comparison cleanup failure stays monotonic lateCancel=$lateCancel',
      () async {
        final records = ready(),
            host = Host(),
            cancelAck = Completer<void>(),
            disposeAck = Completer<void>();
        final gate = Completer<ImportedJointCommitEditComparisonObservation>();
        host.action = (_) => gate.future;
        host.cancellation = () => cancelAck.future;
        host.disposal = () => disposeAck.future;
        final store = TrackingComparisonStore(records),
            c = trackedController(records, host, store);
        await c.load();
        final request = c.request!, pending = c.compare(c.request!);
        await until(() => host.calls == 1);
        final stopping = c.stop();
        await until(() => host.cancels == 1);
        c.dispose();
        await until(() => host.disposals == 1);
        gate.complete(observed(request));
        if (lateCancel) {
          disposeAck.complete();
          await c.cleanupFuture;
          cancelAck.completeError(StateError('private cancel'));
        } else {
          cancelAck.complete();
          await stopping;
          disposeAck.completeError(StateError('private dispose'));
        }
        await stopping;
        await c.cleanupFuture;
        await pending;
        expect(c.cleanupUncertain, true);
        expect(store.readBusy, true);
        expect(
          () => ImportedJointCommitEditComparisonStore(records).acquire(),
          throwsStateError,
        );
        expect(records.writes, everyElement(isEmpty));
        store.release(
          store.acquired!,
        ); // Reconcile only this supplied fixture token.
      },
    );
  }
  test('linked comparison replacement token cannot be released by original cleanup', () async {
    final records = ready(),
        host = Host(),
        gate = Completer<ImportedJointCommitEditComparisonObservation>();
    host.action = (_) => gate.future;
    final store = TrackingComparisonStore(records),
        c = trackedController(records, host, store);
    await c.load();
    final request = c.request!,
        before = Map.of(records.values),
        pending = c.compare(c.request!);
    await until(() => host.calls == 1);
    store.release(store.acquired!);
    final replacement = ImportedJointCommitEditComparisonStore(records),
        token = replacement.acquire();
    try {
      gate.complete(observed(request));
      await pending;
      c.dispose();
      await c.cleanupFuture;
      replacement.requireLease(token);
      expect(c.cleanupUncertain, true);
      expect(records.values, before);
      expect(records.writes, everyElement(isEmpty));
    } finally {
      replacement.release(token);
    }
  });
  test(
    'linked comparison coalesced cleanup announces Stop immediately',
    () async {
      final records = ready(), host = Host(), ack = Completer<void>();
      host.action = (_) async {
        host.cleanupConfirmed = false;
        throw StateError('private');
      };
      host.cancellation = () async {
        await ack.future;
        host.cleanupConfirmed = true;
      };
      final c = controller(records, host);
      await c.load();
      final before = Map.of(records.values), pending = c.compare(c.request!);
      await until(() => host.cancels == 1);
      expect(c.canStop, true);
      var notifications = 0;
      c.addListener(() {
        notifications++;
      });
      final stopping = c.stop();
      expect(c.canStop, false);
      expect(notifications, 1);
      expect(c.busy, true);
      await c.stop();
      expect(host.cancels, 1);
      ack.complete();
      await stopping;
      await pending;
      expect(c.store.readBusy, false);
      expect(records.values, before);
      expect(records.writes, everyElement(isEmpty));
      c.dispose();
      await c.cleanupFuture;
    },
  );
  test(
    'existing active linked load codec retains ownership after clean disposal',
    () async {
      final records = ready(), host = Host(), gate = Completer<void>();
      var enteredCodec = false;
      final r = intent();
      final store = ImportedJointCommitEditComparisonStore(
        records,
        selectionRunner: (job) async {
          enteredCodec = true;
          await gate.future;
          return runJointComparisonSelectionJob(job);
        },
      );
      final c = ImportedJointCommitEditComparisonController(
        root: r.root,
        selectedAttemptId: r.editAttemptId,
        store: store,
        host: host,
        comparisonId: () => r.comparisonId,
      );
      final before = Map.of(records.values), pending = c.load();
      await until(() => enteredCodec);
      c.dispose();
      await c.cleanupFuture;
      expect(store.readBusy, true);
      expect(
        () => ImportedJointCommitEditComparisonStore(records).acquire(),
        throwsStateError,
      );
      gate.complete();
      await pending;
      expect(store.readBusy, false);
      expect(c.request, isNull);
      expect(host.calls, 0);
      expect(records.values, before);
      expect(records.writes, everyElement(isEmpty));
    },
  );
  test('Stop receipt warns before the comparison settles', () async {
    final records = ready(), host = Host();
    final gate = Completer<ImportedJointCommitEditComparisonObservation>();
    host.action = (_) => gate.future;
    final store = TrackingComparisonStore(records);
    final c = trackedController(records, host, store);
    addTearDown(() async {
      c.dispose();
      await c.cleanupFuture;
      if (store.readBusy) store.release(store.acquired!);
    });
    await c.load();
    final request = c.request!;
    host.cancellation = () async {
      host.lastObservation = observed(request, 'cleanup_uncertain');
    };
    final pending = c.compare(request);
    try {
      await until(() => host.calls == 1);
      await c.stop();
      expect(c.cleanupUncertain, isTrue);
      expect(store.readBusy, isTrue);
      expect(c.error, contains('cleanup is unconfirmed'));
    } finally {
      gate.complete(observed(request));
      await pending;
    }
    expect(c.error, contains('cleanup is unconfirmed'));
    expect(c.result, isNull);
    expect(c.canCompare, isFalse);
    expect(store.readBusy, isTrue);
  });
  test(
    'failed original cancellation is not erased by later clean disposal',
    () async {
      final records = ready(),
          host = Host(),
          gate = Completer<ImportedJointCommitEditComparisonObservation>();
      host.action = (_) => gate.future;
      host.cancellation = () async {
        throw StateError('private cancel');
      };
      final store = TrackingComparisonStore(records),
          c = trackedController(records, host, store);
      await c.load();
      final request = c.request!, pending = c.compare(c.request!);
      await until(() => host.calls == 1);
      await c.stop();
      expect(c.cleanupUncertain, true);
      gate.complete(observed(request));
      await pending;
      c.dispose();
      await c.cleanupFuture;
      expect(host.cleanupConfirmed, true);
      expect(c.cleanupUncertain, true);
      expect(store.readBusy, true);
      expect(records.writes, everyElement(isEmpty));
      store.release(store.acquired!);
    },
  );
}
