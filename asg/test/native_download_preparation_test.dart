// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/model_download.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/model_downloader_native.dart';
import 'package:asg/services/runtime_host_native.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Records implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

// Only exercise the local destination check. No backend or helper is needed.
class _DestinationHost extends NativeRuntimeHost {
  _DestinationHost({required super.supportDirectory, required super.loadAsset});

  @override
  bool get supported => true;
}

void main() {
  for (final mode in ['git', 'hub', 'resume']) {
    test('missing parent gives private guidance $mode', () async {
      final root = await Directory.systemTemp.createTemp('asg-PRIVATE-');
      addTearDown(() => root.delete(recursive: true));
      var helpers = 0;
      final host = _DestinationHost(
        supportDirectory: () async => root,
        loadAsset: (_) async {
          helpers++;
          throw StateError('Unexpected helper');
        },
      );
      final records = _Records();
      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: ModelSettingsStore(records),
        host: host,
      );
      addTearDown(setup.dispose);
      await setup.download(
        RuntimeSetup(
          repository: mode == 'git'
              ? 'https://example.invalid/owner/model.git'
              : 'owner/model',
          downloadParent: '${root.path}/missing',
        ),
        resume: mode == 'resume',
      );
      expect(helpers, 0);
      expect(await root.list().toList(), isEmpty);
      expect(setup.error, isNot(contains('PRIVATE')));
      expect(setup.error, contains('Download parent folder'));
      if (mode != 'git') expect(host.downloadProgress.problem, setup.error);
      expect(setup.busy, isFalse);
    });
  }

  for (final link in [false, true]) {
    test('occupied download path prevents helper launch link=$link', () async {
      final root = await Directory.systemTemp.createTemp('asg-PRIVATE-');
      addTearDown(() => root.delete(recursive: true));
      final path = '${root.path}/model';
      if (link) {
        await Link(path).create('missing');
      } else {
        await File(path).writeAsString('original');
      }
      var helpers = 0;
      final host = _DestinationHost(
        supportDirectory: () async => root,
        loadAsset: (_) async {
          helpers++;
          throw StateError('Unexpected helper');
        },
      );
      await expectLater(
        host.download(
          RuntimeSetup(repository: 'owner/model', downloadParent: root.path),
        ),
        throwsA(isA<DownloadDestinationExists>()),
      );
      expect(helpers, 0);
      expect(host.downloadProgress.problem, contains('already exists'));
      if (link) {
        expect(await Link(path).target(), 'missing');
        expect(await File('${root.path}/missing').exists(), isFalse);
      } else {
        expect(await File(path).readAsString(), 'original');
      }
    }, skip: link && Platform.isWindows);
  }

  for (final git in [false, true]) {
    test('existing download folder offers private recovery git=$git', () async {
      final root = await Directory.systemTemp.createTemp('asg-PRIVATE-');
      addTearDown(() => root.delete(recursive: true));
      final folder = await Directory('${root.path}/model').create();
      final marker = await File('${folder.path}/keep')
          .writeAsString('original');
      var helpers = 0;
      final host = _DestinationHost(
        supportDirectory: () async => root,
        loadAsset: (_) async {
          helpers++;
          throw StateError('PRIVATE helper must not run');
        },
      );
      final records = _Records();
      final controller = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: ModelSettingsStore(records),
        host: host,
      );
      addTearDown(controller.dispose);

      await controller.download(
        RuntimeSetup(
          repository: git
              ? 'https://example.invalid/PRIVATE/model.git'
              : 'PRIVATE/model',
          downloadParent: root.path,
          python: '${root.path}/absent-python',
        ),
      );

      expect(controller.busy, isFalse);
      expect(host.ownsProcess, isFalse);
      expect(helpers, 0);
      expect(await marker.readAsString(), 'original');
      expect(await folder.list().map((entry) => entry.path).toList(), [
        marker.path,
      ]);
      expect(controller.error, contains('already exists'));
      expect(controller.error, contains('Local files'));
      expect(controller.error, contains('Download parent folder'));
      expect(controller.error, isNot(contains('PRIVATE')));
      if (git) {
        expect(host.downloadProgress.phase, DownloadPhase.idle);
      } else {
        expect(host.downloadProgress.phase, DownloadPhase.failed);
        expect(host.downloadProgress.problem, contains('already exists'));
        expect(host.downloadProgress.problem, isNot(contains('PRIVATE')));
      }
    });
  }

  test('Git preparation clears previous artifact failure', () async {
    final host = NativeRuntimeHost();
    await expectLater(
      host.download(
        const RuntimeSetup(repository: 'owner/model', downloadParent: ''),
      ),
      throwsFormatException,
    );
    expect(host.downloadProgress.problem, isNotNull);
    final next = host.downloadEvents.first.timeout(const Duration(seconds: 2));
    await expectLater(
      host.download(
        const RuntimeSetup(
          repository: 'https://example.org/owner/model.git',
          downloadParent: '',
        ),
      ),
      throwsFormatException,
    );
    expect(host.downloadProgress.problem, isNull);
    expect((await next).phase, DownloadPhase.idle);
  }, skip: !Platform.isMacOS);

  for (final pause in [true, false]) {
    for (final fail in [true, false]) {
      test('terminal event preserves result pause=$pause fail=$fail', () async {
        final transfer = NativeModelDownloader();
        final phase = fail ? DownloadPhase.failed : DownloadPhase.complete;
        Future<void>? interrupt;
        final observed = Completer<ModelDownloadProgress>();
        final subscription = transfer.events.listen((event) {
          if (event.phase == phase && !observed.isCompleted) {
            observed.complete(event);
            interrupt = transfer.interrupt(pause: pause);
          }
        });
        addTearDown(subscription.cancel);
        final run = transfer.run(
          fail ? '/usr/bin/false' : '/usr/bin/true',
          'unused',
          'owner/model',
          'pin',
          'unused',
        );
        if (fail) {
          await expectLater(run, throwsStateError);
        } else {
          await run;
        }
        final terminal = await observed.future.timeout(
          const Duration(seconds: 2),
        );
        await interrupt;
        expect(transfer.progress, same(terminal));
      }, skip: Platform.isWindows);
    }
  }
  test(
    'invalid timeout refuses before preparation and preserves last progress',
    () async {
      for (final timeout in [Duration.zero, const Duration(microseconds: -1)]) {
        final downloader = NativeModelDownloader();
        const saved = ModelDownloadProgress(
          phase: DownloadPhase.complete,
          bytes: 7,
          total: 7,
        );
        downloader.progress = saved;
        var prepared = 0;
        final events = <ModelDownloadProgress>[];
        final subscription = downloader.events.listen(events.add);
        try {
          await expectLater(
            downloader.run(
              '/absent',
              '',
              'owner/model',
              'main',
              '',
              timeout: timeout,
              prepare: () async {
                prepared++;
                return (script: '/absent', destination: '/absent');
              },
            ),
            throwsArgumentError,
          );
          await Future<void>.delayed(Duration.zero);
          expect(prepared, 0);
          expect(events, isEmpty);
          expect(identical(downloader.progress, saved), isTrue);
          await expectLater(
            downloader.run(
              '/absent',
              '',
              'owner/model',
              'main',
              '',
              timeout: const Duration(seconds: 1),
              prepare: () async {
                prepared++;
                throw StateError('Owned preparation sentinel');
              },
            ),
            throwsStateError,
          );
          expect(prepared, 1);
        } finally {
          await subscription.cancel();
        }
      }
    },
  );
  test('expired preparation cannot launch a helper', () async {
    final downloader = NativeModelDownloader();
    final release = Completer<({String script, String destination})>();
    final running = downloader.run(
      '/absent-python',
      '',
      'owner/model',
      'main',
      '',
      timeout: const Duration(milliseconds: 10),
      prepare: () => release.future,
    );
    final refused = expectLater(running, throwsA(isA<TimeoutException>()));
    await Future<void>.delayed(const Duration(milliseconds: 25));
    release.complete((script: '/absent-script', destination: '/absent-output'));
    await refused;
    expect(downloader.progress.phase, DownloadPhase.failed);
  });

  test('Stop before start-handle delivery escalates owned termination', () async {
    final root = await Directory.systemTemp.createTemp('asg-late-start-');
    final script = File('${root.path}/fixed.py');
    final ready = File('${root.path}/ready');
    await script.writeAsString(
      'import signal,time\nfrom pathlib import Path\n'
      'signal.signal(signal.SIGTERM,signal.SIG_IGN)\n'
      'signal.alarm(6)\n'
      'Path(${"'${ready.path}'"}).write_text("ready")\n'
      'time.sleep(6)\n',
    );
    final downloader = NativeModelDownloader();
    final elapsed = Stopwatch();
    var gated = false, readyObserved = false;
    Future<void>? stop;
    final running = runZoned(
      () => downloader.run(
        'python3',
        script.path,
        'fixed/inert',
        'fixed',
        root.path,
        timeout: const Duration(seconds: 8),
      ),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          if (!gated && duration == Duration.zero) {
            gated = true;
            return parent.createTimer(zone, duration, () {
              // Let actual native start complete, then hold asynchronous handle
              // delivery until this fixed owned child has installed its handler.
              callback();
              final gate = Stopwatch()..start();
              while (!ready.existsSync() &&
                  gate.elapsed < const Duration(seconds: 2)) {}
              readyObserved = ready.existsSync();
              elapsed.start();
              stop = downloader.interrupt(pause: false);
            });
          }
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    try {
      await expectLater(
        running,
        throwsA(isA<DownloadInterrupted>()),
      ).timeout(const Duration(seconds: 9));
      await stop?.timeout(const Duration(seconds: 1));
      expect(readyObserved, isTrue);
      expect(downloader.progress.phase, DownloadPhase.stopped);
      expect(
        elapsed.elapsed,
        lessThan(const Duration(milliseconds: 4500)),
        reason: 'Late acquired child must use the ordinary two-second escalation, not its six-second fixture deadline.',
      );
    } finally {
      await root.delete(recursive: true);
    }
  }, skip: Platform.isWindows);

  for (final resume in [false, true]) {
    for (final action in ['pause', 'stop', 'dispose']) {
      test(
        'native preparation admits no process after $action resume=$resume',
        () async {
          final root = await Directory.systemTemp.createTemp(
            'asg-preparation-',
          );
          final preparing = Completer<void>(), release = Completer<String>();
          final host = NativeRuntimeHost(
            supportDirectory: () async => root,
            loadAsset: (_) {
              preparing.complete();
              return release.future;
            },
          );
          final records = _Records();
          final controller = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: ModelSettingsStore(records),
            host: host,
          );
          final phases = <DownloadPhase>[];
          final events = host.downloadEvents.listen(
            (value) => phases.add(value.phase),
          );
          final values = RuntimeSetup(
            repository: 'owner/model',
            downloadParent: root.path,
            python: '${root.path}/absent-python',
          );
          try {
            final pending = controller.download(values, resume: resume);
            expect(host.downloadProgress.phase, DownloadPhase.idle);
            await preparing.future.timeout(const Duration(seconds: 1));
            expect(host.downloadProgress.phase, DownloadPhase.starting);
            expect(host.downloadProgress.active, isTrue);
            final before = Map<String, String>.from(records.values);
            if (action == 'dispose') {
              controller.dispose();
            } else if (action == 'pause') {
              await host.pauseDownload().timeout(const Duration(seconds: 1));
            } else {
              await host.stopDownload().timeout(const Duration(seconds: 1));
            }
            expect(
              host.downloadProgress.phase,
              action == 'pause'
                  ? DownloadPhase.pausing
                  : DownloadPhase.stopping,
            );
            release.complete('# fixed fixture; no helper interpreter exists');
            await pending.timeout(const Duration(seconds: 1));
            expect(
              host.downloadProgress.phase,
              action == 'pause' ? DownloadPhase.paused : DownloadPhase.stopped,
            );
            expect(phases, isNot(contains(DownloadPhase.failed)));
            expect(
              phases.where((phase) => phase == DownloadPhase.starting),
              hasLength(1),
            );
            expect(records.values, before);
            expect(host.ownsProcess, isFalse);
            expect(await Directory('${root.path}/model').exists(), isFalse);
            if (action != 'dispose') {
              final result = action == 'pause' ? 'paused' : 'stopped';
              expect(controller.error, isNull);
              expect(
                controller.status,
                'Download $result. Use Resume if a matching partial folder exists. '
                'Otherwise start a new download.',
              );
            }
          } finally {
            if (!release.isCompleted) release.complete('');
            if (!controller.isDisposed) controller.dispose();
            await events.cancel();
            await root.delete(recursive: true);
          }
        },
        skip: !Platform.isMacOS
            ? 'Managed host acceptance requires macOS.'
            : false,
      );
    }
  }

  test(
    'preparation failure releases reservation for the next transfer',
    () async {
      final downloader = NativeModelDownloader();
      final reached = Completer<void>(),
          release = Completer<({String script, String destination})>();
      final first = downloader.run(
        '/absent',
        '',
        'owner/model',
        'main',
        '',
        prepare: () {
          reached.complete();
          return release.future;
        },
      );
      final failed = expectLater(first, throwsStateError);
      await reached.future;
      expect(downloader.progress.active, isTrue);
      await expectLater(
        downloader.run('/absent', '', 'owner/model', 'main', ''),
        throwsStateError,
      );
      release.completeError(StateError('fixed preparation failed'));
      await failed;
      var nextPrepared = false;
      await expectLater(
        downloader.run(
          '/absent',
          '',
          'owner/model',
          'main',
          '',
          prepare: () async {
            nextPrepared = true;
            throw StateError('second preparation');
          },
        ),
        throwsStateError,
      );
      expect(nextPrepared, isTrue);
    },
  );

  test(
    'cancelled preparation failure settles cancellation without launch',
    () async {
      final downloader = NativeModelDownloader();
      final reached = Completer<void>(),
          release = Completer<({String script, String destination})>();
      final running = downloader.run(
        '/absent',
        '',
        'owner/model',
        'main',
        '',
        prepare: () {
          reached.complete();
          return release.future;
        },
      );
      final interrupted = expectLater(
        running,
        throwsA(isA<DownloadInterrupted>()),
      );
      await reached.future;
      await downloader
          .interrupt(pause: false)
          .timeout(const Duration(seconds: 1));
      release.completeError(StateError('late private asset failure'));
      await interrupted;
      expect(downloader.progress.phase, DownloadPhase.stopped);
    },
  );
}
