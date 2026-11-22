// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_linked_commit_edit_comparison_controller.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_host.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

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
  var calls = 0, cancels = 0;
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
  }

  @override
  Future<void> dispose() async {}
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
}
