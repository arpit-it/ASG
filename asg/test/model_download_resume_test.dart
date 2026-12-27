// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/models/model_download.dart';
import 'package:asg/services/model_downloader_native.dart';
import 'package:flutter_test/flutter_test.dart';

const _missing = '{"v":1,"event":"missing_resume_folder"}\n';
const _progress = '{"v":1,"event":"progress","bytes":0,"total":1,"speed":0}\n';

void main() {
  group('missing resume folder', () {
    late Directory root;
    late File helper, ready;
    late NativeModelDownloader transfer;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('asg resume ');
      addTearDown(() => root.delete(recursive: true));
      ready = File('${root.path}/ready');
      helper = File('${root.path}/fixture.py');
      // Only emit the provided fixture bytes. No Hub, weights or download.
      await helper.writeAsString('''
import pathlib, sys, time
mode = sys.argv[sys.argv.index('--repository') + 1]
payload = sys.argv[sys.argv.index('--revision') + 1]
sys.stdout.buffer.write(payload.encode('utf-8'))
sys.stdout.buffer.flush()
if mode == 'wait':
    pathlib.Path(__file__).with_name('ready').touch()
    time.sleep(10)
if mode == 'error':
    print('PRIVATE /private/models', file=sys.stderr)
sys.exit({'success': 0, 'other': 1}.get(mode, 2))
''');
      transfer = NativeModelDownloader();
    });

    Future<void> run(
      String output, {
      bool resume = true,
      String mode = 'refuse',
      Duration timeout = const Duration(seconds: 5),
    }) => transfer.run(
      'python3',
      helper.path,
      mode,
      output,
      '${root.path}/PRIVATE',
      resume: resume,
      timeout: timeout,
    );

    test(
      'packaged helper reports the missing folder without creating it',
      () async {
        // Run the shipped entry point with only the Hub replaced. No network.
        await File('tools/download_model.py')
            .copy('${root.path}/download_model.py');
        await helper.writeAsString('''
import pathlib, runpy, sys
from types import SimpleNamespace as Record

class Hub:
    def model_info(self, repository, revision, files_metadata):
        names = ['config.json', 'tokenizer.json', 'tokenizer_config.json', 'model.safetensors']
        return Record(sha='a' * 40, siblings=[Record(rfilename=n, size=512) for n in names])

sys.modules['huggingface_hub'] = Record(HfApi=Hub)
runpy.run_path(str(pathlib.Path(__file__).with_name('download_model.py')), run_name='__main__')
''');
        final target = Directory('${root.path}/PRIVATE');
        await expectLater(run('main', mode: 'owner/model'), throwsStateError);
        expect(transfer.progress.problem, contains('Download parent folder'));
        expect(await target.exists(), isFalse);

        // An existing unowned folder must never be treated as absent.
        await target.create();
        await expectLater(run('main', mode: 'owner/model'), throwsStateError);
        expect(
          transfer.progress.problem,
          ModelDownloadProgress.transferFailure,
        );
        expect(await target.list().toList(), isEmpty);
      },
    );

    test(
      'only an explicit failed Resume offers the correct next steps',
      () async {
        await expectLater(
          run(_missing),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'guidance',
              contains('Download parent folder'),
            ),
          ),
        );
        final advice = transfer.progress.problem!;
        expect(transfer.progress.phase, DownloadPhase.failed);
        expect(advice, contains('Download model & validate'));
        expect(advice, contains('new download'));
        expect(advice, isNot(contains('PRIVATE')));
        expect(advice, isNot(contains(root.path)));
        expect(
          ModelDownloadProgress(problem: '$advice PRIVATE').problem,
          ModelDownloadProgress.transferFailure,
        );
        expect(await Directory('${root.path}/PRIVATE').exists(), isFalse);
        await run(_missing, mode: 'success');
        expect(transfer.progress.phase, DownloadPhase.complete);
        expect(transfer.progress.problem, isNull);
      },
    );

    test(
      'requires the sole exact event, failed Resume and exit code 2',
      () async {
        for (final line in [
          '{"v":1,"event":"unknown"}\n',
          '{"v":1,"event":"missing_resume_folder","detail":"PRIVATE"}\n',
          '{"v":1,"event":"PRIVATE","event":"missing_resume_folder"}\n',
          '{"v":2,"event":"missing_resume_folder"}\n',
          ' $_missing',
          _missing.trim(),
          'PRIVATE\n$_missing',
          '${_missing}PRIVATE',
          'é$_missing',
          '$_missing\u0085',
          '$_missing${'x' * 1025}\n',
          '$_missing$_missing',
          '$_missing$_progress',
          '$_progress$_missing',
        ]) {
          await expectLater(run(line), throwsStateError);
          expect(
            transfer.progress.problem,
            ModelDownloadProgress.transferFailure,
            reason: line,
          );
        }
        await expectLater(run(_missing, resume: false), throwsStateError);
        expect(
          transfer.progress.problem,
          ModelDownloadProgress.transferFailure,
        );
        await expectLater(run(_missing, mode: 'other'), throwsStateError);
        expect(
          transfer.progress.problem,
          ModelDownloadProgress.transferFailure,
        );
        await expectLater(run('', mode: 'error'), throwsStateError);
        expect(
          transfer.progress.problem,
          ModelDownloadProgress.transferFailure,
        );
        for (final other in [
          'invalid_checkpoint_metadata',
          'missing_dependency',
        ]) {
          final event = '{"v":1,"event":"$other"}\n';
          for (final mixed in ['$_missing$event', '$event$_missing']) {
            await expectLater(run(mixed), throwsStateError);
            expect(
              transfer.progress.problem,
              isNot(contains('Download parent folder')),
            );
          }
        }
      },
    );

    for (final pause in [true, false]) {
      test('owned interruption takes priority pause=$pause', () async {
        final result = expectLater(
          run(_missing, mode: 'wait'),
          throwsA(isA<DownloadInterrupted>()),
        );
        final waiting = Stopwatch()..start();
        while (!await ready.exists() &&
            waiting.elapsed < const Duration(seconds: 3)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await transfer.interrupt(pause: pause);
        await result;
        expect(await ready.exists(), isTrue);
        expect(
          transfer.progress.phase,
          pause ? DownloadPhase.paused : DownloadPhase.stopped,
        );
        expect(transfer.progress.problem, isNull);
      });
    }

    test('a timeout cannot publish the refusal', () async {
      await expectLater(
        run(_missing, mode: 'wait', timeout: const Duration(seconds: 1)),
        throwsA(isA<TimeoutException>()),
      );
      expect(transfer.progress.problem, ModelDownloadProgress.transferFailure);
    });
  }, skip: Platform.isWindows);
}
