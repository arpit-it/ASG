// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:io';
import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/model_download_host.dart';
import 'package:asg/views/runtime_setup_screen.dart';

import 'runtime_setup_test.dart' as setup;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/model_download.dart';
import 'package:asg/services/model_downloader_native.dart';
import 'package:asg/views/model_download_panel.dart';

class ControlledTransfer extends setup.FakeRuntimeHost
    implements ModelDownloadHost {
  @override
  ModelDownloadProgress downloadProgress = const ModelDownloadProgress();
  final updates = StreamController<ModelDownloadProgress>.broadcast();
  @override
  Stream<ModelDownloadProgress> get downloadEvents => updates.stream;
  Completer<String>? pending;
  int resumes = 0;
  bool failPause = false;
  Completer<void>? pauseResult;
  @override
  Future<String> download(RuntimeSetup values) {
    pending = Completer<String>();
    downloadProgress = const ModelDownloadProgress(
      phase: DownloadPhase.downloading,
      bytes: 1024,
      total: 2048,
      bytesPerSecond: 512,
    );
    updates.add(downloadProgress);
    return pending!.future;
  }

  @override
  Future<String> resumeDownload(RuntimeSetup values) {
    resumes++;
    return download(values);
  }

  @override
  Future<void> pauseDownload() async {
    if (failPause) throw StateError('PRIVATE_PAUSE');
    downloadProgress = downloadProgress.withPhase(DownloadPhase.paused);
    updates.add(downloadProgress);
    pending?.completeError(const DownloadInterrupted());
    pending = null;
    if (pauseResult != null) await pauseResult!.future;
  }

  @override
  Future<void> stopDownload() async {
    downloadProgress = downloadProgress.withPhase(DownloadPhase.stopped);
    updates.add(downloadProgress);
    pending?.completeError(const DownloadInterrupted());
    pending = null;
  }
}

class PrivateFailureTransfer extends ControlledTransfer {
  @override
  Future<String> download(RuntimeSetup values) async {
    downloadProgress = const ModelDownloadProgress(
      phase: DownloadPhase.failed,
      problem: '/private/model token=PRIVATE_SENTINEL',
    );
    throw StateError('PRIVATE_SENTINEL');
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('only exact built-in dependency guidance survives', () {
    const guidance = ModelDownloadProgress.missingDependency;
    const known = ModelDownloadProgress(problem: guidance);
    const altered = ModelDownloadProgress(problem: '$guidance PRIVATE');
    expect(known.problem, contains('huggingface_hub'));
    expect(altered.problem, ModelDownloadProgress.transferFailure);
    expect(const ModelDownloadProgress().problem, isNull);
  });

  testWidgets('host diagnostics remain private in setup and panel', (t) async {
    final host = PrivateFailureTransfer();
    addTearDown(host.updates.close);
    final c = await setup.controller(host);
    addTearDown(c.dispose);
    await c.download(const RuntimeSetup(repository: 'owner/model'));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ModelDownloadPanel(
            progress: host.downloadProgress,
            busy: false,
            onPause: () {},
            onResume: () {},
            onStop: () {},
          ),
        ),
      ),
    );
    expect(find.textContaining('PRIVATE_SENTINEL'), findsNothing);
    expect(c.error, isNot(contains('/private')));
    expect(c.error, isNot(contains('PRIVATE_SENTINEL')));
    expect(c.error, contains('Resume'));
  });

  for (final phase in DownloadPhase.values) {
    if (phase == DownloadPhase.starting || phase == DownloadPhase.downloading) {
      continue;
    }
    for (final pause in [false, true]) {
      test('stale transfer control preserves $phase pause=$pause', () async {
        final host = ControlledTransfer();
        addTearDown(host.updates.close);
        final c = await setup.controller(host);
        addTearDown(c.dispose);
        await c.discover('/python');
        final diagnostic = c.error;
        expect(diagnostic, isNotNull);
        final progress = ModelDownloadProgress(phase: phase);
        host.downloadProgress = progress;
        await (pause ? c.pauseDownload() : c.stopDownload());
        expect(c.error, diagnostic);
        expect(host.downloadProgress, same(progress));
      });
    }
  }
  testWidgets('Only confirmed transfers show 100 percent', (t) async {
    for (final (phase, bytes) in [
      (DownloadPhase.downloading, 9999),
      (DownloadPhase.downloading, 10000),
      (DownloadPhase.failed, 10000),
      (DownloadPhase.failed, 0),
      (DownloadPhase.complete, 10000),
    ]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ModelDownloadPanel(
              progress: ModelDownloadProgress(
                phase: phase,
                bytes: bytes,
                total: 10000,
              ),
              busy: false,
              onPause: () {},
              onResume: () {},
              onStop: () {},
            ),
          ),
        ),
      );
      final done = phase == DownloadPhase.complete;
      expect(
        find.textContaining('100.0%'),
        done ? findsOneWidget : findsNothing,
      );
      expect(find.textContaining('partial files retained'), findsNothing);
      final bar = t.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value == 1, done);
      expect(bar.semanticsValue == '100.0%', done);
    }
  });

  testWidgets('Resume follows repository edits and programmatic fills', (
    t,
  ) async {
    final host = ControlledTransfer();
    addTearDown(host.updates.close);
    final c = await setup.controller(host);
    await t.pumpWidget(MaterialApp(home: RuntimeSetupScreen(controller: c)));
    await t.pump();
    await t.tap(find.text('Repository'));
    await t.pump();
    final field = find.widgetWithText(TextField, 'Model repository');
    final resume = find.widgetWithText(OutlinedButton, 'Resume download');
    bool enabled() => t.widget<OutlinedButton>(resume).onPressed != null;
    expect(enabled(), isFalse);
    await t.enterText(field, 'owner/model');
    await t.pump();
    expect(enabled(), isTrue);
    await t.enterText(field, 'https://example.org/owner/model.git');
    await t.pump();
    expect(enabled(), isFalse);
    final input = t.widget<TextField>(field).controller!;
    input.text = 'https://huggingface.co/owner/model';
    await t.pump();
    expect(enabled(), isTrue);
    input.text = 'invalid';
    await t.pump();
    expect(enabled(), isFalse);
    expect(host.resumes, 0);
    expect(host.pending, isNull);
    await t.pumpWidget(const SizedBox());
  });

  test('Git resume preserves settings and never dispatches', () async {
    final host = PrivateFailureTransfer();
    addTearDown(host.updates.close);
    final c = await setup.controller(host);
    addTearDown(c.dispose);
    await c.inspect('/existing');
    final selected = c.selected;
    final saved = c.setup;
    await c.download(
      const RuntimeSetup(repository: 'https://example.org/owner/model.git'),
      resume: true,
    );
    expect(host.resumes, 0);
    expect(c.error, contains('Hugging Face'));
    expect(c.setup, same(saved));
    expect(c.selected, same(selected));
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    await c.download(
      const RuntimeSetup(repository: 'https://huggingface.co/owner/model'),
      resume: true,
    );
    expect(host.resumes, 1);
  });

  test('unsupported resume never starts a new transfer', () async {
    final host = setup.DownloadRuntimeHost()..fail = false;
    final c = await setup.controller(host);
    addTearDown(c.dispose);
    await c.inspect('/existing');
    final selected = c.selected;
    final saved = c.setup;
    const values = RuntimeSetup(
      repository: 'owner/model',
      downloadParent: '/models',
    );
    await c.download(values, resume: true);
    expect(host.downloads, 0);
    expect(host.scans, 1);
    expect(c.error, contains('Resume'));
    expect(c.selected, same(selected));
    expect(c.setup, same(saved));
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    await c.download(values);
    expect(host.downloads, 1);
    expect(c.error, isNull);
    expect(c.selected?.path, '/models/downloaded');
  });

  for (final resume in [false, true]) {
    for (final pause in [false, true]) {
      test(
        'retained transfer control ignores a later attempt resume=$resume pause=$pause',
        () async {
          final host = ControlledTransfer();
          addTearDown(host.updates.close);
          final controller = await setup.controller(host);
          addTearDown(controller.dispose);
          controller.initialize();
          const values = RuntimeSetup(repository: 'owner/model');
          final first = controller.download(values);
          await Future<void>.delayed(Duration.zero);
          final retained = pause
              ? controller.pauseDownload
              : controller.stopDownload;
          final observer = await setup.controller(host);
          addTearDown(observer.dispose);
          observer.initialize();
          final shared = pause ? observer.pauseDownload : observer.stopDownload;
          await controller.pauseDownload();
          await first;

          final next = controller.download(
            resume ? values : const RuntimeSetup(repository: 'owner/other'),
            resume: resume,
          );
          await Future<void>.delayed(Duration.zero);
          final current = pause
              ? controller.pauseDownload
              : controller.stopDownload;
          final pending = host.pending!;
          await retained();
          await shared();
          expect(pending.isCompleted, isFalse);
          expect(controller.busy, isTrue);
          expect(controller.downloadProgress.phase, DownloadPhase.downloading);
          expect(host.resumes, resume ? 1 : 0);

          host.downloadProgress = const ModelDownloadProgress(
            phase: DownloadPhase.downloading,
            bytes: 1536,
            total: 2048,
          );
          host.updates.add(host.downloadProgress);
          await Future<void>.delayed(Duration.zero);
          await current();
          expect(pending.isCompleted, isTrue);
          await next;
          expect(
            controller.downloadProgress.phase,
            pause ? DownloadPhase.paused : DownloadPhase.stopped,
          );
          expect(controller.error, isNull);
        },
      );
    }
  }

  for (final fails in [false, true]) {
    test(
      'late shared Pause result ignores a resumed transfer fails=$fails',
      () async {
        final host = ControlledTransfer();
        addTearDown(host.updates.close);
        final controller = await setup.controller(host);
        addTearDown(controller.dispose);
        final observer = await setup.controller(host);
        addTearDown(observer.dispose);
        await observer.discover('/python');
        final diagnostic = observer.error;
        expect(diagnostic, isNotNull);

        const values = RuntimeSetup(repository: 'owner/model');
        final first = controller.download(values);
        await Future<void>.delayed(Duration.zero);
        final result = host.pauseResult = Completer<void>();
        final pause = observer.pauseDownload();
        await first;
        final resumed = controller.download(values, resume: true);
        await Future<void>.delayed(Duration.zero);
        expect(host.resumes, 1);
        if (fails) {
          result.completeError(StateError('PRIVATE_PAUSE'));
        } else {
          result.complete();
        }
        await pause;
        expect(observer.error, diagnostic);
        await observer.stopDownload();
        expect(observer.error, isNull);
        expect(host.downloadProgress.phase, DownloadPhase.stopped);
        await resumed;
      },
    );
  }

  test('a competing start during setup save keeps current controls', () async {
    final host = ControlledTransfer();
    addTearDown(host.updates.close);
    final controller = await setup.controller(host);
    addTearDown(controller.dispose);
    const values = RuntimeSetup(repository: 'owner/model');
    final pending = controller.download(values);
    final active = host.download(values);
    final interrupted = expectLater(
      active,
      throwsA(isA<DownloadInterrupted>()),
    );
    final stop = controller.stopDownload;
    await Future<void>.delayed(Duration.zero);
    expect(host.pending!.future, same(active));
    await stop();
    expect(host.downloadProgress.phase, DownloadPhase.stopped);
    await interrupted;
    await pending;
    expect(controller.status, contains('already in progress'));
  });

  test('opened transfer keeps Stop available after a failed Pause', () async {
    final host = ControlledTransfer()..failPause = true;
    addTearDown(host.updates.close);
    final interrupted = expectLater(
      host.download(const RuntimeSetup(repository: 'owner/model')),
      throwsA(isA<DownloadInterrupted>()),
    );
    final controller = await setup.controller(host);
    addTearDown(controller.dispose);
    controller.initialize();
    final stop = controller.stopDownload;
    await controller.pauseDownload();
    expect(controller.error, contains('control failed'));
    expect(controller.error, isNot(contains('PRIVATE')));
    await stop();
    expect(host.downloadProgress.phase, DownloadPhase.stopped);
    await interrupted;
    expect(controller.error, isNull);
  });

  test(
    'controller interruption retains settings and never scans partial files',
    () async {
      final host = ControlledTransfer(),
          c = await setup.controller(ControlledTransfer());
      c.dispose();
      final controller = await setup.controller(host);
      controller.initialize();
      const values = RuntimeSetup(
        repository: 'owner/model',
        revision: 'pin',
        downloadParent: '/models',
      );
      final transfer = controller.download(values);
      await Future<void>.delayed(Duration.zero);
      expect(controller.busy, isTrue);
      await controller.pauseDownload();
      await transfer;
      expect(controller.error, isNull);
      expect(controller.selected, isNull);
      expect(controller.setup.revision, 'pin');
      expect(controller.downloadProgress.bytes, 1024);
      final pausedStatus = controller.status;
      final resumed = controller.download(values, resume: true);
      await Future<void>.delayed(Duration.zero);
      expect(host.resumes, 1);
      await controller.stopDownload();
      await resumed;
      expect(controller.error, isNull);
      expect(controller.downloadProgress.phase, DownloadPhase.stopped);
      expect(controller.downloadProgress.bytes, 1024);
      final stoppedStatus = controller.status;
      final disposed = controller.download(values);
      await Future<void>.delayed(Duration.zero);
      controller.dispose();
      await disposed;
      expect(host.downloadProgress.phase, DownloadPhase.stopped);
      await host.updates.close();
      const guidance =
          'Use Resume if a matching partial folder exists. '
          'Otherwise start a new download.';
      expect(pausedStatus, 'Download paused. $guidance');
      expect(stoppedStatus, 'Download stopped. $guidance');
    },
  );
  testWidgets(
    'transfer panel is directly below download button and remains actionable while busy',
    (tester) async {
      final host = ControlledTransfer(),
          controller = await setup.controller(ControlledTransfer());
      controller.dispose();
      final c = await setup.controller(host);
      await tester.pumpWidget(
        MaterialApp(home: RuntimeSetupScreen(controller: c)),
      );
      await tester.pump();
      await tester.tap(find.text('Repository'));
      await tester.pump();
      final start = find.text('Download model & validate');
      final panel = find.byType(ModelDownloadPanel);
      await tester.ensureVisible(start);
      await tester.pump();
      expect(
        tester.getTopLeft(panel).dy,
        greaterThan(tester.getBottomLeft(start).dy),
      );
      expect(
        tester.getTopLeft(panel).dy - tester.getBottomLeft(start).dy,
        lessThan(60),
      );
      final running = c.download(const RuntimeSetup(repository: 'owner/model'));
      await tester.pump();
      await tester.pump();
      await tester.ensureVisible(find.text('Pause download'));
      await tester.pump();
      await tester.tap(find.text('Pause download'));
      await tester.pump();
      await running;
      expect(c.error, isNull);
      expect(find.text('Download paused'), findsOneWidget);
      expect(
        find.textContaining('Resume requires a partial download'),
        findsOneWidget,
      );
      final guidance = find.textContaining('Otherwise start a new download.');
      await tester.scrollUntilVisible(
        guidance,
        350,
        scrollable: find.byType(Scrollable).first,
      );
      expect(guidance, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await host.updates.close();
    },
  );
  test('numeric protocol rejects malformed private and impossible data', () {
    expect(
      ModelDownloadProgress.parse(
        '{"v":1,"event":"progress","bytes":1024,"total":2048,"speed":512}',
      )?.fraction,
      .5,
    );
    for (final line in [
      'PRIVATE',
      '{"v":999,"v":1,"event":"progress","bytes":1,"total":2,"speed":1}',
      r'{"v":999,"\u0076":1,"event":"progress","bytes":1,"total":2,"speed":1}',
      '{"v":1,"event":"progress","bytes":-1,"bytes":1,"total":2,"speed":1}',
      '{"v":1,"event":"progress","bytes":1,"total":2,"speed":1,"extra":{"x":1,"x":2}}',
      '{"v":1.0,"event":"progress","bytes":1,"total":2,"speed":1}',
      '{"v":1,"event":"progress","bytes":-1,"total":1,"speed":0}',
      '{"v":1,"event":"progress","bytes":2,"total":1,"speed":0}',
      '{"v":1,"event":"progress","bytes":2,"total":3,"speed":"PRIVATE"}',
      'x' * 2048,
    ]) {
      expect(ModelDownloadProgress.parse(line), isNull);
    }
  });
  test('checkpoint metadata refusal offers a different revision and clears on retry', () async {
    final root = await Directory.systemTemp.createTemp('asg metadata ');
    addTearDown(() => root.delete(recursive: true));
    final script = File('${root.path}/transfer.py');
    await script.writeAsString('''
import sys, time
revision = sys.argv[sys.argv.index('--revision') + 1]
if revision == 'interrupt':
    print('{"v":1,"event":"invalid_checkpoint_metadata"}')
    print('{"v":1,"event":"progress","bytes":1,"total":2,"speed":0}')
    time.sleep(5)
if revision != 'corrected':
    print(revision)
    print('PRIVATE destination', file=sys.stderr)
    sys.exit(1)
''');
    final transfer = NativeModelDownloader();
    Future<void> run(String revision) => transfer.run(
      'python3',
      script.path,
      'owner/model',
      revision,
      root.path,
    );
    Matcher failsWith(Object message) => throwsA(
      isA<StateError>().having((error) => error.message, 'message', message),
    );
    const refusal = '{"v":1,"event":"invalid_checkpoint_metadata"}';
    const progress = '{"v":1,"event":"progress","bytes":0,"total":2,"speed":0}';
    for (final line in [
      '$progress\n$refusal',
      '$refusal\n$progress',
      '{"v":1,"event":"PRIVATE"}',
      '{"v":1,"event":"invalid_checkpoint_metadata","detail":"PRIVATE"}',
      '{"v":2,"event":"invalid_checkpoint_metadata"}',
      '{"v":1,"event":"PRIVATE","event":"invalid_checkpoint_metadata"}',
      '{"v":1,"event":"invalid_checkpoint_metadata"} PRIVATE',
    ]) {
      await expectLater(run(line), failsWith(isNot(contains('PRIVATE'))));
      expect(transfer.progress.problem, ModelDownloadProgress.transferFailure);
    }
    await expectLater(
      run('{"v":1,"event":"missing_dependency"}'),
      throwsStateError,
    );
    expect(transfer.progress.problem, ModelDownloadProgress.missingDependency);

    await expectLater(
      run(refusal),
      failsWith(ModelDownloadProgress.invalidCheckpointMetadata),
    );
    expect(transfer.progress.phase, DownloadPhase.failed);
    final guidance = transfer.progress.problem!;
    expect(guidance, contains('Checkpoint metadata is invalid'));
    expect(guidance, contains('another revision'));
    expect(guidance, isNot(contains('PRIVATE')));
    expect(
      ModelDownloadProgress(problem: '$guidance PRIVATE').problem,
      ModelDownloadProgress.transferFailure,
    );

    await run('corrected');
    expect(transfer.progress.phase, DownloadPhase.complete);
    expect(transfer.progress.problem, isNull);

    final started = transfer.events.firstWhere((event) => event.bytes == 1);
    final stopped = expectLater(
      run('interrupt'),
      throwsA(isA<DownloadInterrupted>()),
    );
    await started.timeout(const Duration(seconds: 3));
    await transfer.interrupt(pause: false);
    await stopped;
    expect(transfer.progress.phase, DownloadPhase.stopped);
    expect(transfer.progress.problem, isNull);
  }, skip: Platform.isWindows);
  test('actual process pause stop and resume retain partial bytes', () async {
    final root = await Directory.systemTemp.createTemp('asg transfer ');
    addTearDown(() => root.delete(recursive: true));
    final script = File('${root.path}/transfer.py');
    await script.writeAsString('''
import argparse,json,time,os
from pathlib import Path
p=argparse.ArgumentParser()
for arg in ['repository','revision','destination']: p.add_argument('--'+arg)
p.add_argument('--resume',action='store_true');a=p.parse_args()
r=Path(a.destination);r.mkdir(exist_ok=True)
(r/'pid').write_text(str(os.getpid()))
f=r/'payload';n=f.stat().st_size if a.resume and f.exists() else 0
print('PRIVATE secret path',flush=True);print('x'*100000,flush=True)
while n<100:
 n+=1;f.write_bytes(b'x'*n)
 print(json.dumps(dict(v=1,event='progress',bytes=n,total=100,speed=10)),flush=True)
 time.sleep(.02)
''');
    final d = NativeModelDownloader();
    final destination = '${root.path}/data';
    Future<void> run({bool resume = false}) => d.run(
      'python3',
      script.path,
      'owner/model',
      'sha',
      destination,
      resume: resume,
    );
    final first = expectLater(run(), throwsA(isA<DownloadInterrupted>()));
    await d.events
        .firstWhere((e) => e.bytes >= 3)
        .timeout(const Duration(seconds: 10));
    await d.interrupt(pause: true);
    await first;
    expect(
      await File('$destination/payload').length(),
      inInclusiveRange(3, 99),
    );
    expect(d.progress.phase, DownloadPhase.paused);
    final pid = int.parse(await File('$destination/pid').readAsString());
    expect(Process.killPid(pid, ProcessSignal.sigcont), isFalse);
    await run(resume: true);
    expect(await File('$destination/payload').length(), 100);
    expect(d.progress.phase, DownloadPhase.complete);
    final third = expectLater(run(), throwsA(isA<DownloadInterrupted>()));
    await d.events
        .firstWhere((e) => e.phase == DownloadPhase.downloading && e.bytes >= 2)
        .timeout(const Duration(seconds: 10));
    await d.interrupt(pause: false);
    await third;
    expect(d.progress.phase, DownloadPhase.stopped);
  }, skip: Platform.isWindows);
  test(
    'deadline and Stop bound inherited pipe cleanup after helper exit',
    () async {
      final root = await Directory.systemTemp.createTemp('asg inherited pipe ');
      addTearDown(() => root.delete(recursive: true));
      final script = File('${root.path}/pipe.py');
      await script.writeAsString('''import subprocess,sys,json
from pathlib import Path
child=subprocess.Popen([sys.executable,'-c','import time;time.sleep(20)'])
Path('${root.path}/pid').write_text(str(child.pid))
print(json.dumps(dict(v=1,event='progress',bytes=1,total=10,speed=1)),flush=True)
''');
      Future<void> clean() async {
        final file = File('${root.path}/pid');
        if (await file.exists()) {
          Process.killPid(
            int.parse(await file.readAsString()),
            ProcessSignal.sigkill,
          );
        }
      }

      addTearDown(clean);
      final first = NativeModelDownloader();
      final result = expectLater(
        first.run(
          'python3',
          script.path,
          'owner/model',
          'pin',
          root.path,
          timeout: const Duration(milliseconds: 300),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await result.timeout(const Duration(seconds: 3));
      expect(first.progress.phase, DownloadPhase.failed);
      await clean();
      final second = NativeModelDownloader();
      final stopped = expectLater(
        second.run('python3', script.path, 'owner/model', 'pin', root.path),
        throwsA(isA<DownloadInterrupted>()),
      );
      await second.events
          .firstWhere((e) => e.bytes == 1)
          .timeout(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await second.interrupt(pause: false).timeout(const Duration(seconds: 1));
      await stopped;
      expect(second.progress.phase, DownloadPhase.stopped);
    },
    skip: Platform.isWindows,
  );
  testWidgets('narrow enlarged text shows progress speed and usable controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var pauses = 0, stops = 0, resumes = 0;
    Future<void> show(ModelDownloadProgress p, bool busy) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: SingleChildScrollView(
              child: ModelDownloadPanel(
                progress: p,
                busy: busy,
                onPause: () => pauses++,
                onResume: () => resumes++,
                onStop: () => stops++,
              ),
            ),
          ),
        ),
      ),
    );
    await show(
      const ModelDownloadProgress(
        phase: DownloadPhase.downloading,
        bytes: 1024,
        total: 2048,
        bytesPerSecond: 512,
      ),
      true,
    );
    expect(find.text('1.0 KiB / 2.0 KiB · 50.0%'), findsOneWidget);
    expect(find.text('512 B/s'), findsOneWidget);
    await tester.tap(find.text('Pause download'));
    await tester.tap(find.text('Stop download'));
    expect(pauses, 1);
    expect(stops, 1);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Resume download'),
          )
          .onPressed,
      isNull,
    );
    await show(
      const ModelDownloadProgress(
        phase: DownloadPhase.paused,
        bytes: 1024,
        total: 2048,
      ),
      false,
    );
    await tester.tap(find.text('Resume download'));
    expect(resumes, 1);
    await show(
      const ModelDownloadProgress(
        phase: DownloadPhase.failed,
        problem: ModelDownloadProgress.invalidCheckpointMetadata,
      ),
      false,
    );
    expect(find.textContaining('Choose a complete model'), findsOneWidget);
    expect(find.textContaining('Check Python dependencies'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
