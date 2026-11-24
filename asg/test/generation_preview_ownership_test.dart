// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:asg/services/generation_fingerprint_reader_native.dart';

import 'package:asg/models/source_generation.dart';
import 'package:asg/services/generation_host_native.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void previewFault(List<Object?> _) {
  throw StateError('private fixture worker failure');
}

void heldPreviewCandidate(List<Object?> request) async {
  final events = request[0] as SendPort, witness = request[1] as SendPort;
  final commands = ReceivePort();
  events.send(['ready', commands.sendPort]);
  await for (final command in commands) {
    if (command == 'begin') {
      events.send([
        'closed',
        Uint8List.fromList([1]),
        null,
        null,
      ]);
      witness.send(commands.sendPort);
    }
    if (command == 'finish') {
      commands.close();
      return;
    }
  }
}

void main() {
  test('Stop invalidates a preview start still inspecting source', () async {
    final temp = await Directory.systemTemp.createTemp(
      'asg-preview-start-stop-',
    );
    final root = await temp.resolveSymbolicLinks();
    final host = NativeGenerationHost();
    try {
      await File('$root/main.dart').writeAsBytes([7]);
      await Directory('$root/build/web').create(recursive: true);
      await File('$root/build/web/asset.bin').writeAsBytes([1]);
      final project = GeneratedProject(
        directory: root,
        sdk: '/unused',
        python: 'unused',
        sources: {
          'main.dart': sha256.convert([7]).toString(),
        },
        outputs: {
          'asset.bin': sha256.convert([1]).toString(),
        },
        phase: SourceGenerationPhase.ready,
      );
      final starting = host.startPreview(project);
      final observed = expectLater(starting, throwsStateError);
      await host.stopPreview();
      await observed;
    } finally {
      await host.dispose();
      await temp.delete(recursive: true);
    }
  });
  Future<GeneratedProject> fixture() async {
    final temp = await Directory.systemTemp.createTemp(
      'asg-preview-request-fixture-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final root = await temp.resolveSymbolicLinks();
    await File('$root/main.dart').writeAsBytes([7]);
    await Directory('$root/build/web').create(recursive: true);
    await File('$root/build/web/asset.bin').writeAsBytes([1]);
    return GeneratedProject(
      directory: root,
      sdk: '/unused',
      python: 'unused',
      sources: {
        'main.dart': sha256.convert([7]).toString(),
      },
      outputs: {
        'asset.bin': sha256.convert([1]).toString(),
      },
      phase: SourceGenerationPhase.ready,
    );
  }

  Future<void> refused(Future<HttpClientResponse> response) =>
      response.then<void>((r) async {
        expect(r.statusCode, isNot(200));
        await r.drain<void>();
      }, onError: (Object _, StackTrace _) {});
  Future<void> get(HttpClient client, Uri uri) async {
    final response = await (await client.getUrl(uri.resolve('asset.bin')))
        .close();
    expect(response.statusCode, 200);
    expect(await response.fold<List<int>>([], (all, c) => all..addAll(c)), [1]);
  }

  test(
    'actual HTTP Stop coalesces and awaits delayed read startup before restart',
    () async {
      final p = await fixture(),
          entered = Completer<void>(),
          release = Completer<void>();
      final host = NativeGenerationHost(
        createPreviewReader: () =>
            NativeGenerationFingerprintReader.forTesting((launch) async {
              if (!entered.isCompleted) entered.complete();
              await release.future;
              return launch.start();
            }),
      );
      final client = HttpClient();
      Future<void>? stopping, observed;
      try {
        final uri = await host.startPreview(p);
        observed = refused(
          client.getUrl(uri.resolve('asset.bin')).then((r) => r.close()),
        );
        await entered.future.timeout(const Duration(seconds: 3));
        var settled = false;
        final first = host.stopPreview(), second = host.stopPreview();
        expect(identical(first, second), isTrue);
        stopping = first.then((_) {
          settled = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(settled, isFalse);
        release.complete();
        await stopping;
        await observed;
        final next = await host.startPreview(p);
        expect(next, isNot(uri));
        await get(client, next);
        expect(await File('${p.directory}/main.dart').readAsBytes(), [7]);
      } finally {
        if (!release.isCompleted) release.complete();
        await stopping;
        await observed;
        client.close(force: true);
        await host.dispose();
      }
    },
  );
  test(
    'six actual pending readers refuse excess request before acquisition',
    () async {
      final p = await fixture(),
          entered = Completer<void>(),
          release = Completer<void>();
      var readers = 0;
      final host = NativeGenerationHost(
        createPreviewReader: () {
          readers++;
          return NativeGenerationFingerprintReader.forTesting((launch) async {
            if (readers == 6 && !entered.isCompleted) entered.complete();
            await release.future;
            return launch.start();
          });
        },
      );
      final client = HttpClient()..maxConnectionsPerHost = 8;
      final pending = <Future<void>>[];
      try {
        final uri = (await host.startPreview(p)).resolve('asset.bin');
        for (var i = 0; i < 6; i++) {
          pending.add(refused(client.getUrl(uri).then((r) => r.close())));
        }
        await entered.future.timeout(const Duration(seconds: 3));
        final response = await (await client.getUrl(uri)).close();
        expect(response.statusCode, 503);
        await response.drain<void>();
        expect(readers, 6);
        final stopping = host.stopPreview();
        release.complete();
        await stopping;
        await Future.wait(pending);
      } finally {
        if (!release.isCompleted) release.complete();
        client.close(force: true);
        await host.dispose();
        await Future.wait(pending);
      }
    },
  );
  test(
    'known startup failure settles HTTP request and permits clean restart',
    () async {
      final p = await fixture();
      var starts = 0;
      final host = NativeGenerationHost(
        createPreviewReader: () =>
            NativeGenerationFingerprintReader.forTesting((launch) {
              if (starts++ == 0) {
                return Future.error(
                  const FileSystemException('fixture start failure'),
                );
              }
              return launch.start();
            }),
      );
      final client = HttpClient();
      try {
        final uri = await host.startPreview(p);
        final response = await (await client.getUrl(uri.resolve('asset.bin')))
            .close();
        expect(response.statusCode, 500);
        await response.drain<void>();
        await host.stopPreview();
        await get(client, await host.startPreview(p));
      } finally {
        client.close(force: true);
        await host.dispose();
      }
    },
  );
  test(
    'unknown request cleanup refuses restart and remains visible to disposal',
    () async {
      final p = await fixture();
      final host = NativeGenerationHost(
        createPreviewReader: () => NativeGenerationFingerprintReader.forTesting(
          (launch) => Isolate.spawn(
            previewFault,
            <Object?>[],
            onExit: launch.events,
            onError: launch.errors,
            errorsAreFatal: true,
          ),
        ),
      );
      final client = HttpClient();
      try {
        final uri = await host.startPreview(p);
        final response = await (await client.getUrl(uri.resolve('asset.bin')))
            .close();
        expect(response.statusCode, 500);
        await response.drain<void>();
        await expectLater(host.stopPreview(), throwsStateError);
        await expectLater(host.startPreview(p), throwsStateError);
      } finally {
        client.close(force: true);
        await expectLater(host.dispose(), throwsStateError);
      }
    },
  );
  test(
    'actual HTTP disposal waits for delayed reader and prevents restart',
    () async {
      final p = await fixture(),
          entered = Completer<void>(),
          release = Completer<void>();
      final host = NativeGenerationHost(
        createPreviewReader: () =>
            NativeGenerationFingerprintReader.forTesting((launch) async {
              entered.complete();
              await release.future;
              return launch.start();
            }),
      );
      final client = HttpClient();
      Future<void>? disposed, observed;
      try {
        final uri = (await host.startPreview(p)).resolve('asset.bin');
        observed = refused(client.getUrl(uri).then((r) => r.close()));
        await entered.future.timeout(const Duration(seconds: 3));
        var settled = false;
        disposed = host.dispose().then((_) {
          settled = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(settled, isFalse);
        release.complete();
        await disposed;
        await observed;
        await expectLater(host.startPreview(p), throwsStateError);
      } finally {
        if (!release.isCompleted) release.complete();
        await disposed;
        await observed;
        client.close(force: true);
        await host.dispose();
      }
    },
  );
  test('actual HTTP late candidate remains quarantined until exit and Stop rejects its bytes', () async {
    final p = await fixture(), witness = ReceivePort();
    addTearDown(witness.close);
    SendPort? finish;
    final host = NativeGenerationHost(
      createPreviewReader: () => NativeGenerationFingerprintReader.forTesting(
        (launch) => Isolate.spawn(
          heldPreviewCandidate,
          [launch.events, witness.sendPort],
          onExit: launch.events,
          onError: launch.errors,
          errorsAreFatal: true,
        ),
      ),
    );
    final client = HttpClient();
    Future<void>? stopping, observed;
    try {
      final uri = (await host.startPreview(p)).resolve('asset.bin');
      observed = refused(client.getUrl(uri).then((r) => r.close()));
      finish =
          await witness.first.timeout(const Duration(seconds: 3)) as SendPort;
      var settled = false;
      stopping = host.stopPreview().then((_) {
        settled = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      finish.send('finish');
      await stopping;
      await observed;
    } finally {
      finish?.send('finish');
      await stopping;
      await observed;
      client.close(force: true);
      await host.dispose();
    }
  });
  test(
    'preview Stop leaves independent source inspection owned by its caller',
    () async {
      final p = await fixture(), host = NativeGenerationHost();
      try {
        final source = host.checkSources(p);
        final preview = expectLater(host.startPreview(p), throwsStateError);
        await host.stopPreview();
        await source;
        await preview;
      } finally {
        await host.dispose();
      }
    },
  );
}
