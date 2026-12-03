// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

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
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    saving.complete();
    await release.future;
    if (fail) throw StateError('PRIVATE_PERSISTENCE');
    values[key] = value;
    return true;
  }
}

class _Host implements RuntimeHost, ModelDownloadHost {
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
  ModelDownloadProgress get downloadProgress => const ModelDownloadProgress();
  @override
  Future<String> download(RuntimeSetup setup) async {
    downloads++;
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

void main() {
  for (final resume in [false, true]) {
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
          } finally {
            controller.dispose();
          }
        },
      );
    }
  }
}
