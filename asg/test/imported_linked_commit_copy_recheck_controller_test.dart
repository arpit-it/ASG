// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_linked_commit_copy_recheck_controller.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_host.dart';
import 'package:asg/services/imported_linked_commit_copy_recheck_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_copy_recheck_store_test.dart'
    show LinkedRecheckRecords, linkedRecheckRecords;
import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;

class LinkedRecheckHost implements ImportedLinkedCommitCopyRecheckHost {
  int calls = 0, cancels = 0;
  bool clean = true, fail = false, failCleanup = false, supportedValue = true;
  String? refusal;
  Completer<ImportedLinkedCommitCopyRecheckObservation>? gate;
  void Function()? onRead;
  ImportedLinkedCommitCopyRecheckRequest? received;
  @override
  bool get supported => supportedValue;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedLinkedCommitCopyRecheckObservation? get lastObservation => null;
  ImportedLinkedCommitCopyRecheckObservation value(
    ImportedLinkedCommitCopyRecheckRequest request,
  ) {
    final data = linkedRecheckReceiptData(request);
    if (refusal != null) {
      data.addAll({
        'status': 'refused',
        'reason': refusal,
        'observed_tree': null,
        'observed_fingerprint': null,
        'files': null,
        'directories': null,
        'bytes': null,
        'descriptor_peak': null,
      });
    }
    return ImportedLinkedCommitCopyRecheckObservation.fromJson(
      jsonEncode(data),
      request: request,
    );
  }

  @override
  Future<ImportedLinkedCommitCopyRecheckObservation> recheck(
    ImportedLinkedCommitCopyRecheckRequest request,
  ) async {
    calls++;
    received = request;
    onRead?.call();
    if (fail) throw StateError('host refused');
    return gate == null ? value(request) : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    if (failCleanup) throw StateError('cleanup unknown');
    clean = true;
  }

  @override
  Future<void> dispose() => cancel();
}

ImportedLinkedCommitCopyRecheckController linkedRecheckController(
  LinkedRecheckRecords records,
  LinkedRecheckHost host,
) {
  var id = 0;
  return ImportedLinkedCommitCopyRecheckController(
    root: '/project',
    store: ImportedLinkedCommitCopyRecheckStore(records),
    host: host,
    recheckId: () => (++id).toRadixString(16).padLeft(32, '0'),
  );
}

Future<void> entered(LinkedRecheckHost host) async {
  for (var i = 0; i < 100 && host.received == null; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(host.received, isNotNull);
}

void main() {
  test('load reviews without host IO then one-use read uses pre/post zero-update CAS', () async {
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host),
        before = Map.of(records.values);
    await c.load();
    expect(host.calls, 0);
    expect(c.canRecheck, true);
    expect(c.store.readBusy, false);
    final shown = c.request!;
    await c.recheck(shown);
    expect(host.calls, 1);
    expect(c.result!.status, ImportedLinkedCommitCopyRecheckStatus.matching);
    expect(c.resultCurrent, true);
    expect(c.lastObserved, c.result);
    expect(c.canRecheck, false);
    await c.recheck(shown);
    expect(host.calls, 1);
    expect(records.values, before);
    expect(records.updatesSeen.length, 3);
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
    expect(c.resultCurrent, false);
  });
  test('equivalent request cannot replace reviewed object and changed inputs prevent dispatch', () async {
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host);
    await c.load();
    final shown = c.request!,
        equivalent = ImportedLinkedCommitCopyRecheckRequest.restore(
          c.request!.requestJson,
          history: c.request!.history,
          python: c.request!.python,
        );
    await c.recheck(equivalent);
    expect(host.calls, 0);
    expect(c.canRecheck, false);
    await c.recheck(shown);
    expect(host.calls, 0);
    await c.load();
    records.values[ImportedLinkedCommitCopyRecheckStore.runtimeKey] = 'changed';
    await c.recheck(c.request!);
    expect(host.calls, 0);
    expect(c.resultCurrent, false);
    c.dispose();
  });
  test('changed saved inputs during host read keep dated facts historical and never write history', () async {
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host),
        before = Map.of(records.values);
    await c.load();
    host.onRead = () => records.values[InspectedFolderStore.key] = 'changed';
    await c.recheck(c.request!);
    expect(host.calls, 1);
    expect(c.result, isNull);
    expect(c.resultCurrent, false);
    expect(c.lastObserved, isNotNull);
    expect(c.store.readBusy, false);
    expect(
      records.values.keys
          .where((k) => k != InspectedFolderStore.key)
          .every((k) => records.values[k] == before[k]),
      true,
    );
    expect(records.updatesSeen.every((m) => m.isEmpty), true);
    c.dispose();
  });
  test('late Stop and disposal cannot publish a current observation', () async {
    for (final dispose in [false, true]) {
      final records = await linkedRecheckRecords(),
          host = LinkedRecheckHost()..gate = Completer();
      final c = linkedRecheckController(records, host);
      await c.load();
      final running = c.recheck(c.request!);
      await entered(host);
      if (dispose) {
        c.dispose();
      } else {
        await c.stop();
      }
      host.gate!.complete(host.value(host.received!));
      await running;
      expect(c.result, isNull);
      expect(c.resultCurrent, false);
      expect(host.cancels, greaterThan(0));
      expect(c.store.readBusy, false);
      if (!dispose) c.dispose();
    }
  });
  test('cleanup uncertainty stays sticky across reload disposal and a replacement controller', () async {
    for (final receipt in [false, true]) {
      final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
      final c = linkedRecheckController(records, host);
      await c.load();
      if (receipt) {
        host.refusal = 'cleanup_uncertain'; // Even a falsely optimistic host flag cannot release ownership.
      } else {
        host.clean = false;
        host.failCleanup = true;
      }
      // Non-receipt host failure becomes uncertain only after admission.
      if (!receipt) {
        host.clean = true;
        host.onRead = () => host.clean = false;
      }
      await c.recheck(c.request!);
      expect(c.cleanupUncertain, true);
      expect(c.lastObserved, isNull);
      expect(c.store.readBusy, true);
      expect(c.resultCurrent, false);
      await c.load();
      expect(c.store.readBusy, true);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      final replacement = linkedRecheckController(records, LinkedRecheckHost());
      await replacement.load();
      expect(replacement.canRecheck, false);
      expect(replacement.workerBlocked, true);
      replacement.dispose();
    }
  });
  test(
    'disposal retains lease until a late cleanup-uncertain receipt settles',
    () async {
      final records = await linkedRecheckRecords(),
          host = LinkedRecheckHost()..gate = Completer();
      final c = linkedRecheckController(records, host);
      await c.load();
      final running = c.recheck(c.request!);
      await entered(host);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(c.store.readBusy, true);
      final replacement = linkedRecheckController(records, LinkedRecheckHost());
      await replacement.load();
      expect(replacement.canRecheck, false);
      host.refusal = 'cleanup_uncertain';
      host.gate!.complete(host.value(host.received!));
      await running;
      expect(c.cleanupUncertain, true);
      expect(c.store.readBusy, true);
      expect(c.resultCurrent, false);
      expect(c.lastObserved, isNull);
      replacement.dispose();
    },
  );
  test('refusal and failed admission consume review while previous observation stays historical', () async {
    final records = await linkedRecheckRecords(), host = LinkedRecheckHost();
    final c = linkedRecheckController(records, host);
    await c.load();
    await c.recheck(c.request!);
    final old = c.lastObserved;
    await c.load();
    expect(c.resultCurrent, false);
    host.refusal = 'stopped';
    await c.recheck(c.request!);
    expect(c.result!.status, ImportedLinkedCommitCopyRecheckStatus.refused);
    expect(c.lastObserved, old);
    expect(c.canRecheck, false);
    await c.load();
    records.fail = true;
    await c.recheck(c.request!);
    expect(host.calls, 2);
    expect(c.lastObserved, old);
    expect(c.resultCurrent, false);
    c.dispose();
  });
}
