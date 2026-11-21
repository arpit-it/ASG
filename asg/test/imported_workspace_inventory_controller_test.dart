// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/controllers/imported_workspace_inventory_controller.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:asg/services/imported_workspace_inventory_host.dart';
import 'package:asg/services/imported_workspace_inventory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';

import 'imported_index_controller_test.dart' as baseline;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_commit_copy_controller_test.dart' show waitUntil;
import 'imported_workspace_inventory_observation_test.dart'
    show inventoryObservationData;

class InventoryHost implements ImportedWorkspaceInventoryHost {
  int calls = 0, cancels = 0;
  bool clean = true, available = true, fail = false, failCancel = false;
  Completer<ImportedWorkspaceInventoryObservation>? gate;
  void Function()? onRead;
  Map<String, Object?> Function(ImportedWorkspaceInventoryRequest)? reply;
  @override
  bool get supported => available;
  @override
  bool get cleanupConfirmed => clean;
  @override
  ImportedWorkspaceInventoryObservation? get lastObservation => null;
  @override
  Future<ImportedWorkspaceInventoryObservation> inspect(
    ImportedWorkspaceInventoryRequest r,
  ) async {
    calls++;
    onRead?.call();
    if (fail) throw StateError('private error');
    return gate == null
        ? ImportedWorkspaceInventoryObservation.fromJson(
            jsonEncode(reply?.call(r) ?? inventoryObservationData(r)),
            request: r,
          )
        : await gate!.future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    if (failCancel) throw StateError('private cleanup');
    clean = true;
    if (gate != null && !gate!.isCompleted) {
      gate!.completeError(StateError('stopped'));
    }
  }

  @override
  Future<void> dispose() => cancel();
}

Future<ImportedIndexController> readyIndex(ProposalRecords r) async {
  final index = baseline.indexController(r, baseline.IndexHost());
  final request = await index.prepare();
  await index.inspect(request!, confirmed: true);
  expect(index.observationCurrent, true);
  return index;
}

ImportedWorkspaceInventoryController inventoryController(
  ProposalRecords r,
  InventoryHost h,
  ImportedIndexController index,
) {
  var n = 0;
  return ImportedWorkspaceInventoryController(
    root: '/project',
    store: ImportedWorkspaceInventoryStore(r),
    host: h,
    index: index,
    inventoryId: () => (++n).toRadixString(16).padLeft(32, '0'),
  );
}

void main() {
  test(
    'no auto dispatch exact one-use selection consent and zero writes',
    () async {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = InventoryHost();
      final c = inventoryController(r, h, index);
      final before = Map.of(r.values);
      expect(h.calls, 0);
      final first = await c.prepare(['lib']);
      expect(h.calls, 0);
      await c.inspect(first!, confirmed: false);
      expect(h.calls, 0);
      final next = await c.prepare(['lib']);
      expect(next!.inventoryId, isNot(first.inventoryId));
      await c.inspect(
        ImportedWorkspaceInventoryRequest.restore(next.requestJson),
        confirmed: true,
      );
      expect(h.calls, 0);
      await c.inspect(next, confirmed: true);
      expect(h.calls, 1);
      expect(c.observationCurrent, true);
      await c.inspect(next, confirmed: true);
      expect(h.calls, 1);
      expect(r.values, before);
      expect(r.updatesSeen.every((m) => m.isEmpty), true);
      c.dispose();
      index.dispose();
    },
  );
  test('current index required and invalid scope never dispatches', () async {
    final r = await baseline.indexRecords();
    final index = baseline.indexController(r, baseline.IndexHost());
    final h = InventoryHost();
    final c = inventoryController(r, h, index);
    expect(await c.prepare(['lib']), null);
    expect(h.calls, 0);
    final request = await index.prepare();
    await index.inspect(request!, confirmed: true);
    expect(await c.prepare(['../missing']), null);
    expect(h.calls, 0);
    c.dispose();
    index.dispose();
  });
  test('replacing or disposing index during consent invalidates exact pending request', () async {
    for (final dispose in [false, true]) {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = InventoryHost();
      final c = inventoryController(r, h, index);
      final request = await c.prepare(['lib']);
      if (dispose) {
        index.dispose();
      } else {
        final newer = await index.prepare();
        await index.inspect(newer!, confirmed: true);
      }
      await c.inspect(request!, confirmed: true);
      expect(h.calls, 0);
      expect(c.observationCurrent, false);
      c.dispose();
      if (!dispose) index.dispose();
    }
  });
  test(
    'each durable input changed during consent or dispatch rejects publication',
    () async {
      for (final key in [
        ImportedWorkspaceInventoryStore.runtimeKey,
        InspectedFolderStore.key,
      ]) {
        for (final duringRead in [false, true]) {
          final r = await baseline.indexRecords();
          final index = await readyIndex(r);
          final h = InventoryHost();
          final c = inventoryController(r, h, index);
          final request = await c.prepare(['lib']);
          if (duringRead) {
            h.onRead = () => r.values[key] = 'changed';
          } else {
            r.values[key] = 'changed';
          }
          await c.inspect(request!, confirmed: true);
          expect(h.calls, duringRead ? 1 : 0);
          expect(c.observationCurrent, false);
          expect(c.observation, null);
          expect(c.error, isNot(contains('private')));
          expect(r.updatesSeen.every((m) => m.isEmpty), true);
          c.dispose();
          index.dispose();
        }
      }
    },
  );
  test('synchronous Stop listener blocks process entry without repeated notifications', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = InventoryHost();
    final c = inventoryController(r, h, index);
    final request = await c.prepare(['lib']);
    c.addListener(() {
      if (c.canStop) unawaited(c.cancel());
    });
    await c.inspect(request!, confirmed: true);
    expect(h.calls, 0);
    expect(c.observation, null);
    expect(ImportedWorkspaceInventoryStore(r).readBusy, false);
    c.dispose();
    index.dispose();
  });
  test('pending comparison holds shared source lease through Stop and blocks index reads', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = InventoryHost()..gate = Completer();
    final c = inventoryController(r, h, index);
    final request = await c.prepare(['lib']);
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    expect(await index.prepare(), null);
    expect(ImportedWorkspaceInventoryStore(r).readBusy, true);
    await c.cancel();
    await pending;
    expect(c.observation, null);
    expect(ImportedWorkspaceInventoryStore(r).readBusy, false);
    c.dispose();
    index.dispose();
  });
  test('dispose pending comparison excludes late completion and releases only clean ownership', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = InventoryHost()..gate = Completer();
    final c = inventoryController(r, h, index);
    final request = await c.prepare(['lib']);
    final pending = c.inspect(request!, confirmed: true);
    await waitUntil(() => h.calls == 1);
    c.dispose();
    await pending;
    await Future<void>.delayed(Duration.zero);
    expect(c.observation, null);
    expect(ImportedWorkspaceInventoryStore(r).readBusy, false);
    index.dispose();
  });
  test('failed retry retains historical comparison and uncertain cleanup holds ownership', () async {
    final r = await baseline.indexRecords();
    final index = await readyIndex(r);
    final h = InventoryHost();
    final c = inventoryController(r, h, index);
    var request = await c.prepare(['lib']);
    await c.inspect(request!, confirmed: true);
    final previous = c.lastObserved;
    request = await c.prepare(['lib']);
    h.onRead = () => h.clean = false;
    h.fail = true;
    h.failCancel = true;
    await c.inspect(request!, confirmed: true);
    expect(c.lastObserved, same(previous));
    expect(c.observationCurrent, false);
    expect(c.cleanupUncertain, true);
    expect(await c.prepare(['lib']), null);
    expect(ImportedWorkspaceInventoryStore(r).readBusy, true);
    h.clean = true;
    h.failCancel = false;
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(ImportedWorkspaceInventoryStore(r).readBusy, false);
    index.dispose();
  });
  test(
    'prepare durable fence after disposal opens no consent or worker',
    () async {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = InventoryHost();
      final c = inventoryController(r, h, index);
      r.gate = Completer();
      final pending = c.prepare(['lib']);
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      r.gate!.complete();
      expect(await pending, null);
      expect(h.calls, 0);
      expect(c.confirming, false);
      index.dispose();
    },
  );
  test('helper membership claims cannot bypass captured upstream index verification', () async {
    for (final missing in [false, true]) {
      final r = await baseline.indexRecords();
      final index = await readyIndex(r);
      final h = InventoryHost()
        ..reply = (q) => {
          ...inventoryObservationData(q),
          'files': missing
              ? <Object>[]
              : [
                  {
                    'path': 'lib/main.dart',
                    'index_declaration': 'not_declared',
                  },
                ],
        };
      final c = inventoryController(r, h, index);
      final request = await c.prepare(['lib']);
      await c.inspect(request!, confirmed: true);
      expect(c.observation, null);
      expect(c.observationCurrent, isFalse);
      expect(c.error, isNotNull);
      expect(ImportedWorkspaceInventoryStore(r).readBusy, isFalse);
      expect(r.updatesSeen.every((m) => m.isEmpty), isTrue);
      c.dispose();
      index.dispose();
    }
  });
}
