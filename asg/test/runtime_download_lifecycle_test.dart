// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/model_download.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/model_download_host.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_host.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _Records implements RecordStorage {
  final values = <String, String>{};
  final saving = Completer<void>(), release = Completer<void>();
  bool fail = false;
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    saving.complete();
    await release.future;
    if (fail) throw StateError('PRIVATE_PERSISTENCE');
    values[key] = value;
    return true;
  }
}

class _Host implements RuntimeHost, ModelDownloadHost {
  final control = Completer<void>();
  final started = Completer<void>();
  Completer<void>? finish;
  @override
  Future<void> stopDownload() => control.future;
  @override
  Future<void> pauseDownload() => control.future;

  int downloads = 0, resumes = 0, scans = 0;
  bool fail = false;
  @override
  bool get supported => true;
  @override
  bool get ownsProcess => false;
  @override
  bool get loading => false;
  @override
  bool get working => false;
  @override
  Stream<String> get events => const Stream.empty();
  @override
  Stream<ModelDownloadProgress> get downloadEvents => const Stream.empty();
  @override
  ModelDownloadProgress get downloadProgress => ModelDownloadProgress(
    phase: started.isCompleted && finish != null && !finish!.isCompleted
        ? DownloadPhase.downloading
        : DownloadPhase.idle,
  );
  @override
  Future<String> download(RuntimeSetup setup) async {
    downloads++;
    started.complete();
    await finish?.future;
    if (fail) throw StateError('PRIVATE_DOWNLOAD');
    return '/fixed-owned-fixture';
  }

  @override
  Future<String> resumeDownload(RuntimeSetup setup) async {
    resumes++;
    if (fail) throw StateError('PRIVATE_RESUME');
    return '/fixed-owned-fixture';
  }

  @override
  Future<List<ModelCandidate>> scan(String path) async {
    scans++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecoveryHost extends _Host {
  final inspected = <String>[];
  bool failScan = false;
  Future<void>? scanGate;
  int launches = 0;

  @override
  Future<void> stop() async => throw StateError('PRIVATE_STOP');

  @override
  Future<List<ModelCandidate>> scan(String path) async {
    inspected.add(path);
    await scanGate;
    if (failScan) throw StateError('PRIVATE_SCAN $path');
    return [
      ModelCandidate(
        path: path,
        name: 'Fixture',
        supported: true,
        detail: 'Complete checkpoint',
      ),
      if (path == '/choices')
        ModelCandidate(
          path: '/alternative',
          name: 'Alternative',
          supported: true,
          detail: 'Complete checkpoint',
        ),
    ];
  }

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    launches++;
  }
}

void main() {
  for (final resume in [false, true]) {
    test(
      'invalid download revisions preserve settings resume=$resume',
      () async {
        final records = _Records()..release.complete();
        records.values['studio.runtimeSetup.v1'] = jsonEncode(
          const RuntimeSetup(revision: 'working').toJson(),
        );
        final store = RuntimeSetupStore(records);
        final host = _Host();
        final controller = RuntimeSetupController(
          store: store,
          modelStore: ModelSettingsStore(records),
          host: host,
        );
        addTearDown(controller.dispose);
        Future<void> submit(String revision) => controller.download(
          RuntimeSetup(repository: 'owner/model', revision: revision),
          resume: resume,
        );
        for (final invalid in ['  ', '-PRIVATE', '  --PRIVATE']) {
          await submit(invalid);
          expect(store.load().revision, 'working');
          expect(records.writes, 0);
          expect(host.downloads + host.resumes, 0);
          expect(controller.error, contains('revision'));
          expect(controller.error, isNot(contains('PRIVATE')));
        }
        await submit('release/v2');
        expect(controller.error, isNull);
        expect(store.load().revision, 'release/v2');
        expect(records.writes, 1);
        expect((host.downloads, host.resumes), resume ? (0, 1) : (1, 0));
      },
    );
  }

  for (final change in ['select', 'draft', 'stop']) {
    test(
      'manual selection after a failed download scan respects $change',
      () async {
        final records = _Records()..release.complete();
        final host = _RecoveryHost();
        final controller = RuntimeSetupController(
          store: RuntimeSetupStore(records),
          modelStore: ModelSettingsStore(records),
          host: host,
        );
        addTearDown(controller.dispose);
        await controller.inspect('/choices');
        final alternative = controller.candidates.last;
        host.failScan = true;
        await controller.download(
          const RuntimeSetup(repository: 'owner/model'),
        );
        expect(controller.selected?.path, '/choices');
        expect(controller.error, contains('Local files'));
        final retry = controller.retryFolderScan!;
        if (change == 'draft') controller.invalidateDownloadRetry();
        if (change == 'stop') await controller.stop();
        controller.select(alternative);
        host.failScan = false;
        await retry();
        expect(controller.selected, same(alternative));
        expect(controller.retryFolderScan, isNull);
        expect(host.inspected, hasLength(2));
        if (change == 'stop') {
          expect(controller.error, contains('retry Stop'));
          expect(controller.status, 'Managed runtime stop failed.');
        } else {
          expect(controller.error, isNull);
          expect(controller.status, startsWith('Checkpoint selected.'));
        }
      },
    );
  }

  test(
    'draft replacement retires inspection but reports transfer completion',
    () async {
      final records = _Records()..release.complete();
      final host = _Host()..finish = Completer<void>();
      final controller = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: ModelSettingsStore(records),
        host: host,
      );
      addTearDown(controller.dispose);
      final pending = controller.download(
        const RuntimeSetup(repository: 'owner/model'),
      );
      await host.started.future;
      controller.invalidateDownloadRetry();
      host.finish!.complete();
      await pending;
      expect(controller.status, contains('Download complete'));
      expect(controller.retryFolderScan, isNull);
      expect(host.scans, 0);
    },
  );

  for (final resume in [false, true]) {
    test('retry rechecks only the downloaded folder resume=$resume', () async {
      final records = _Records()..release.complete();
      final host = _RecoveryHost();
      final controller = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: ModelSettingsStore(records),
        host: host,
      );
      addTearDown(controller.dispose);
      await controller.inspect('/before');
      final previous = controller.selected;
      host.failScan = true;
      await controller.download(
        const RuntimeSetup(repository: 'owner/model'),
        resume: resume,
      );
      final first = controller.retryFolderScan!;
      await first();
      expect(controller.selected, same(previous));
      expect(controller.error, contains('Local files'));
      expect(controller.error, isNot(contains('PRIVATE_SCAN')));
      final second = controller.retryFolderScan!;
      host.failScan = false;
      await first();
      expect(host.inspected, hasLength(3));
      await second();
      await second();

      const path = '/fixed-owned-fixture';
      expect(host.inspected, ['/before', path, path, path]);
      expect(controller.retryFolderScan, isNull);
      expect(controller.error, isNull);
      expect(controller.selected?.path, path);
      expect(records.writes, 1);
      expect(host.downloads, resume ? 0 : 1);
      expect(host.resumes, resume ? 1 : 0);
      expect(host.launches, 0);
    });
  }

  for (final pending in [false, true]) {
    for (final change in ['transfer', 'draft', 'stop', 'dispose']) {
      test('retire downloaded scan on $change pending=$pending', () async {
        final host = _RecoveryHost()..failScan = true;
        RuntimeSetupController screen() {
          final records = _Records()..release.complete();
          final controller = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: ModelSettingsStore(records),
            host: host,
          );
          addTearDown(controller.dispose);
          return controller;
        }

        const values = RuntimeSetup(repository: 'owner/model');
        final first = screen();
        await first.download(values);
        final retry = first.retryFolderScan!;
        host.failScan = change == 'draft';
        final gate = Completer<void>();
        host.scanGate = gate.future;
        final started = pending ? retry() : null;
        expect(host.inspected, hasLength(pending ? 2 : 1));
        host.scanGate = null;
        if (change == 'transfer') {
          await screen().download(values, resume: true);
        } else if (change == 'draft') {
          first.invalidateDownloadRetry();
        } else if (change == 'stop') {
          await first.stop();
        } else {
          first.dispose();
        }
        gate.complete();
        await started;
        await retry();
        if (change == 'stop') {
          expect(first.status, 'Managed runtime stop failed.');
          expect(first.error, contains('retry Stop'));
        } else if (pending) {
          expect(first.error, isNull);
        }
        expect(first.selected, isNull);
        expect(first.retryFolderScan, isNull);
        expect(host.inspected, hasLength(1 + (pending ? 1 : 0) + host.resumes));
        expect(host.launches, 0);
      });
    }
  }

  for (final fails in [false, true]) {
    test(
      'late transfer control preserves download failure fails=$fails',
      () async {
        final records = _Records();
        final host = _Host()
          ..fail = true
          ..finish = Completer<void>();
        final controller = RuntimeSetupController(
          store: RuntimeSetupStore(records),
          modelStore: ModelSettingsStore(records),
          host: host,
        );
        addTearDown(controller.dispose);
        final pending = controller.download(
          const RuntimeSetup(repository: 'owner/model'),
        );
        records.release.complete();
        await host.started.future;
        final control = fails
            ? controller.pauseDownload()
            : controller.stopDownload();
        host.finish!.complete();
        await pending;
        final failure = controller.error;
        expect(failure, contains('Could not download'));
        if (fails) {
          host.control.completeError(StateError('PRIVATE'));
        } else {
          host.control.complete();
        }
        await control;
        expect(controller.error, failure);
      },
    );
  }

  for (final resume in [false, true]) {
    for (final previous in [false, true]) {
      test(
        'downloaded folder scan recovery resume=$resume previous=$previous',
        () async {
          final records = _Records()..release.complete();
          final host = _RecoveryHost();
          final controller = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: ModelSettingsStore(records),
            host: host,
          );
          addTearDown(controller.dispose);
          if (previous) await controller.inspect('/previous');
          final selected = controller.selected;
          host.failScan = true;
          await controller.download(
            const RuntimeSetup(repository: 'owner/model'),
            resume: resume,
          );

          const destination = '/fixed-owned-fixture';
          expect(host.inspected, [if (previous) '/previous', destination]);
          expect(controller.busy, isFalse);
          expect(controller.selected, same(selected));
          expect(controller.status, contains('Download complete'));
          expect(controller.status, contains('scan failed'));
          expect(
            controller.status,
            contains(
              previous ? 'previous selection' : 'No checkpoint selected',
            ),
          );
          expect(controller.error, contains('Local files'));
          expect(controller.error, contains('newly downloaded model folder'));
          expect(controller.error, contains('Find local models'));
          final message = '${controller.status} ${controller.error}';
          expect(message, isNot(contains('PRIVATE_SCAN')));
          expect(message, isNot(contains(destination)));
          expect(message, isNot(contains('/previous')));

          final retry = controller.retryFolderScan!;
          host.failScan = false;
          await controller.inspect(destination);
          await retry();
          expect(host.inspected, [
            if (previous) '/previous',
            destination,
            destination,
          ]);
          expect(controller.retryFolderScan, isNull);
          expect(controller.selected?.path, destination);
          expect(controller.status, contains('found'));
          expect(controller.error, isNull);
          expect(host.downloads, resume ? 0 : 1);
          expect(host.resumes, resume ? 1 : 0);
          expect(host.launches, 0);
        },
      );
    }
    for (final failSave in [false, true]) {
      test(
        'closed setup admits no transfer after save resume=$resume fail=$failSave',
        () async {
          final records = _Records()..fail = failSave;
          final host = _Host();
          final controller = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: ModelSettingsStore(records),
            host: host,
          );
          var notifications = 0;
          controller.addListener(() => notifications++);
          const values = RuntimeSetup(repository: 'owner/model');
          final pending = controller.download(values, resume: resume);
          await records.saving.future.timeout(const Duration(seconds: 1));
          expect(host.downloads + host.resumes, 0);
          controller.dispose();
          final atDispose = notifications;
          records.release.complete();
          await pending.timeout(const Duration(seconds: 1));
          expect(host.downloads + host.resumes, 0);
          expect(host.scans, 0);
          expect(notifications, atDispose);
          expect(controller.setup.repository, isNot(values.repository));
          expect('${controller.error}', isNot(contains('PRIVATE')));
          if (failSave) {
            expect(records.values, isEmpty);
          } else {
            expect(
              RuntimeSetupStore(records).load().repository,
              values.repository,
            );
          }
        },
      );
    }
    for (final failHost in [false, true]) {
      test(
        'current setup retains transfer behavior resume=$resume fail=$failHost',
        () async {
          final records = _Records();
          final host = _Host()..fail = failHost;
          final controller = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: ModelSettingsStore(records),
            host: host,
          );
          try {
            const values = RuntimeSetup(repository: 'owner/model');
            final pending = controller.download(values, resume: resume);
            await records.saving.future;
            records.release.complete();
            await pending.timeout(const Duration(seconds: 1));
            expect(host.downloads, resume ? 0 : 1);
            expect(host.resumes, resume ? 1 : 0);
            expect(host.scans, failHost ? 0 : 1);
            expect(controller.setup.repository, values.repository);
            expect(
              RuntimeSetupStore(records).load().repository,
              values.repository,
            );
            expect(controller.busy, isFalse);
            expect('${controller.error}', isNot(contains('PRIVATE')));
            expect(controller.error, failHost ? isNotNull : isNull);
            expect(controller.retryFolderScan, isNull);
          } finally {
            controller.dispose();
          }
        },
      );
    }
  }
}
