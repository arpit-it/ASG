// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/record_storage.dart';

import 'imported_linked_commit_edit_comparison_store_test.dart'
    show Records, ready;
import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;
import 'imported_linked_commit_edit_comparison_request_test.dart' show intent;

ImportedLinkedCommitEditComparisonObservation observed(
  ImportedLinkedCommitEditComparisonRequest r, [
  String? reason,
]) {
  final d = receipt(r);
  if (reason != null) {
    d['status'] = 'refused';
    d['reason'] = reason;
    for (final k
        in ImportedLinkedCommitEditComparisonRequest.observationFacts) {
      d[k] = null;
    }
  }
  return ImportedLinkedCommitEditComparisonObservation.fromJson(
    jsonEncode(d),
    request: r,
  );
}

class Host implements ImportedLinkedCommitEditComparisonHost {
  @override
  bool supported = true;
  @override
  bool cleanupConfirmed = true;
  @override
  ImportedLinkedCommitEditComparisonObservation? lastObservation;
  var calls = 0, cancels = 0, disposals = 0;
  Future<void> Function()? cancellation, disposal;
  Future<ImportedLinkedCommitEditComparisonObservation> Function(
    ImportedLinkedCommitEditComparisonRequest,
  )?
  action;
  @override
  Future<ImportedLinkedCommitEditComparisonObservation> compare(
    ImportedLinkedCommitEditComparisonRequest r,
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

ImportedLinkedCommitEditComparisonController controller(
  Records records,
  Host host,
) {
  final r = intent();
  return ImportedLinkedCommitEditComparisonController(
    root: r.root,
    selectedAttemptId: r.editAttemptId,
    store: ImportedLinkedCommitEditComparisonStore(
      records,
      selectionRunner: (j) async => runLinkedComparisonSelectionJob(j),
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

class TrackingComparisonStore extends ImportedLinkedCommitEditComparisonStore {
  TrackingComparisonStore(super.records)
    : super(
        selectionRunner: (job) async => runLinkedComparisonSelectionJob(job),
      );
  Object? acquired;
  @override
  Object acquire() => acquired = super.acquire();

  Future<void> Function()? onRefresh, afterVerification;
  @override
  Future<void>? refresh(String root) =>
      onRefresh?.call() ?? super.refresh(root);

  @override
  Future<void> verify(
    ImportedLinkedCommitEditComparisonSelection selected,
    void Function() alive, {
    required Object lease,
  }) async {
    await super.verify(selected, alive, lease: lease);
    if (afterVerification != null) await afterVerification!();
  }
}

ImportedLinkedCommitEditComparisonController trackedController(
  Records records,
  Host host,
  TrackingComparisonStore store,
) {
  final r = intent();
  return ImportedLinkedCommitEditComparisonController(
    root: r.root,
    selectedAttemptId: r.editAttemptId,
    store: store,
    host: host,
    comparisonId: () => r.comparisonId,
  );
}

class _Snapshot extends Records implements SourceReadScope {
  _Snapshot(this.sourceReadScope);
  @override
  final Object sourceReadScope;
}

void main() {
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
      expect(own.canCompare, false);
      await own.compare(r);
      expect(host.calls, 1);
      expect(records.values, before);
      expect(records.writes, everyElement(isEmpty));
      own.dispose();
    },
  );
  for (final phase in ['refresh', 'verification']) {
    test(
      'Stop reload during $phase keeps the previous comparison historical',
      () async {
        final records = ready(), host = Host();
        final store = TrackingComparisonStore(records);
        final owner = trackedController(records, host, store);
        addTearDown(owner.dispose);
        final before = Map.of(records.values);
        await owner.load();
        final old = owner.request!;
        await owner.compare(old);
        final previous = owner.result!;
        final entered = Completer<void>(), gate = Completer<void>();
        Future<void> hold() {
          entered.complete();
          return gate.future;
        }

        if (phase == 'refresh') {
          store.onRefresh = hold;
        } else {
          store.afterVerification = hold;
        }
        final pending = owner.load();
        late Future<void> Function() stop;
        try {
          await entered.future;
          expect(owner.canStop, isTrue);
          stop = owner.stopAction!;
          await stop();
          expect(owner.stopAction, isNull);
          expect(owner.busy, isTrue);
          expect(owner.request, isNull);
          store.requireLease(store.acquired!);
        } finally {
          gate.complete();
          await pending;
        }
        expect(store.readBusy, isFalse);
        expect(owner.error, contains('stopped'));
        expect(owner.canCompare, isFalse);
        expect(owner.request, isNull);
        expect(owner.resultCurrent, isFalse);
        expect(owner.result, same(previous));
        expect(owner.lastObserved, same(previous));
        expect((host.calls, host.cancels), (1, 0));

        store.onRefresh = store.afterVerification = null;
        await owner.load();
        expect(owner.canCompare, isTrue);
        await owner.compare(old);
        expect(host.calls, 1);
        final retry = owner.compare(owner.request!);
        await stop();
        await retry;
        expect(owner.resultCurrent, isTrue);
        expect((host.calls, host.cancels), (2, 0));
        expect(records.values, before);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }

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
      final gate = Completer<ImportedLinkedCommitEditComparisonObservation>(),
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
    final gate = Completer<ImportedLinkedCommitEditComparisonObservation>(),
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
        ImportedLinkedCommitEditComparisonStatus.refused,
      );
      own.dispose();
    },
  );
  for (final disposing in [false, true]) {
    test(
      'linked comparison retains original cleanup response disposing=$disposing',
      () async {
        final records = ready(), host = Host(), ack = Completer<void>();
        final gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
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
            () => ImportedLinkedCommitEditComparisonStore(records).acquire(),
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
            gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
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
        final gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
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
        final gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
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
          () => ImportedLinkedCommitEditComparisonStore(records).acquire(),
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
        gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
    host.action = (_) => gate.future;
    final store = TrackingComparisonStore(records),
        c = trackedController(records, host, store);
    await c.load();
    final request = c.request!,
        before = Map.of(records.values),
        pending = c.compare(c.request!);
    await until(() => host.calls == 1);
    store.release(store.acquired!);
    final replacement = ImportedLinkedCommitEditComparisonStore(records),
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
  for (final dispose in [true, false]) {
    test(
      'peer waits for comparison load after ${dispose ? 'disposal' : 'Stop'}',
      () async {
        final scope = Object();
        final records = _Snapshot(scope)..values.addAll(ready().values);
        final peer = ImportedLinkedCommitEditComparisonStore(
          _Snapshot(scope)..values.addAll(records.values),
        );
        final host = Host(), gate = Completer<void>();
        var enteredCodec = false;
        final r = intent();
        final store = ImportedLinkedCommitEditComparisonStore(
          records,
          selectionRunner: (job) async {
            enteredCodec = true;
            await gate.future;
            return runLinkedComparisonSelectionJob(job);
          },
        );
        final c = ImportedLinkedCommitEditComparisonController(
          root: r.root,
          selectedAttemptId: r.editAttemptId,
          store: store,
          host: host,
          comparisonId: () => r.comparisonId,
        );
        final before = Map.of(records.values), pending = c.load();
        await until(() => enteredCodec);
        if (dispose) {
          c.dispose();
          await c.cleanupFuture;
        } else {
          addTearDown(c.dispose);
          await c.stop();
        }
        try {
          expect(peer.readBusy, isTrue);
          expect(peer.acquire, throwsStateError);
          expect(store.readBusy, true);
          expect(
            () => ImportedLinkedCommitEditComparisonStore(records).acquire(),
            throwsStateError,
          );
        } finally {
          gate.complete();
          await pending;
        }
        final retry = peer.acquire();
        peer.release(retry);
        expect(store.readBusy, false);
        expect(c.request, isNull);
        expect(host.calls, 0);
        expect(records.values, before);
        expect(records.writes, everyElement(isEmpty));
      },
    );
  }
  test('Stop receipt warns before the comparison settles', () async {
    final records = ready(), host = Host();
    final gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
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
          gate = Completer<ImportedLinkedCommitEditComparisonObservation>();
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
