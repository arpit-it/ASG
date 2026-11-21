// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_head_index_controller.dart';
import 'package:asg/controllers/imported_linked_commit_source_controller.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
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
  bool clean = true, failCancel = false, available = true, refused = false;
  Completer<ImportedLinkedCommitSourceObservation>? gate;
  void Function()? onRead;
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
        'reason': 'changed',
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
    if (failCancel) throw StateError('private cleanup failure');
    clean = true;
    if (gate != null && !gate!.isCompleted) {
      gate!.completeError(StateError('stopped'));
    }
  }

  @override
  Future<void> dispose() => cancel();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
