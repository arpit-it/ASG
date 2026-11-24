// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:asg/services/generation_host_native.dart';
import 'package:asg/models/source_generation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'preview returns exact ordinary bytes and refuses a changed digest',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-preview-bytes-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/asset');
      final bytes = [1, 2, 3];
      await file.writeAsBytes(bytes);
      expect(
        await NativeGenerationHost.verifiedBytes(
          file.path,
          sha256.convert(bytes).toString(),
        ),
        bytes,
      );
      expect(
        await NativeGenerationHost.verifiedBytes(file.path, '0' * 64),
        isNull,
      );
    },
  );

  test('preview refuses an oversized regular file even with a matching digest', () async {
    final root = await Directory.systemTemp.createTemp('asg-preview-oversize-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/asset');
    final handle = await file.open(mode: FileMode.write);
    try {
      await handle.truncate(65 * 1024 * 1024);
    } finally {
      await handle.close();
    }
    final digest = (await sha256.bind(file.openRead()).first).toString();
    final result = await NativeGenerationHost.verifiedBytes(file.path, digest);
    // Compare only the length so a pre-fix failure never prints fixture bytes.
    expect(
      result?.length,
      isNull,
      reason: 'Preview reads must retain the 64MiB output cap.',
    );
    expect(await file.length(), 65 * 1024 * 1024);
  });

  test('preview keeps typed missing-file failure', () async {
    final root = await Directory.systemTemp.createTemp('asg-preview-missing-');
    addTearDown(() => root.delete(recursive: true));
    await expectLater(
      NativeGenerationHost.verifiedBytes('${root.path}/missing', '0' * 64),
      throwsA(isA<FileSystemException>()),
    );
  });

  test(
    'preview refuses links and special files before stream acquisition',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-preview-kind-');
      addTearDown(() => root.delete(recursive: true));
      final file = await File('${root.path}/asset').writeAsBytes([1]);
      final link = await Link('${root.path}/linked').create(file.path);
      expect(
        await NativeGenerationHost.verifiedBytes(
          link.path,
          sha256.convert([1]).toString(),
        ),
        isNull,
      );
      final pipe = '${root.path}/pipe';
      expect((await Process.run('/usr/bin/mkfifo', [pipe])).exitCode, 0);
      expect(
        await NativeGenerationHost.verifiedBytes(
          pipe,
          '0' * 64,
        ).timeout(const Duration(seconds: 3)),
        isNull,
      );
      expect(await file.readAsBytes(), [1]);
    },
  );

  test(
    'stream accepts exactly64MiB and preserves copied chunk bytes',
    () async {
      final chunk = Uint8List(1024 * 1024);
      final digest =
          (await sha256.bind(Stream.fromIterable(List.filled(64, chunk))).first)
              .toString();
      final bytes = await NativeGenerationHost.verifiedStreamBytes(
        Stream.fromIterable(List.filled(64, chunk)),
        digest,
      );
      expect(bytes?.length, 64 * 1024 * 1024);
      expect(sha256.convert(bytes!).toString(), digest);
      final mutable = [1, 2, 3];
      Stream<List<int>> reused() async* {
        yield mutable;
        mutable[0] = 9;
        yield [4];
      }

      expect(
        await NativeGenerationHost.verifiedStreamBytes(
          reused(),
          sha256.convert([1, 2, 3, 4]).toString(),
        ),
        [1, 2, 3, 4],
      );
    },
  );

  test(
    'actual streamed growth refuses oversize and waits for cancellation',
    () async {
      final cancelled = Completer<void>(), release = Completer<void>();
      late StreamController<List<int>> controller;
      controller = StreamController<List<int>>(
        onListen: () => scheduleMicrotask(() {
          final chunk = Uint8List(1024 * 1024);
          for (var i = 0; i < 64; i++) {
            controller.add(chunk);
          }
          controller.add([1]);
          unawaited(controller.close());
        }),
        onCancel: () {
          cancelled.complete();
          return release.future;
        },
      );
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      var settled = false;
      final reading =
          NativeGenerationHost.verifiedStreamBytes(
            controller.stream,
            '0' * 64,
          ).whenComplete(() {
            settled = true;
          });
      await cancelled.future.timeout(const Duration(seconds: 3));
      expect(settled, isFalse);
      release.complete();
      expect(await reading, isNull);
    },
  );

  test('stream errors remain failures after owned cancellation', () async {
    var cancelled = false;
    final controller = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final reading = NativeGenerationHost.verifiedStreamBytes(
      controller.stream,
      '0' * 64,
    );
    final checked = expectLater(reading, throwsA(isA<FileSystemException>()));
    controller.add([1]);
    controller.addError(const FileSystemException('owned fixture failure'));
    await checked;
    expect(cancelled, isTrue);
    await controller.close();
  });

  test(
    'actual preview refuses oversized replacement and serves restored output',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'asg-preview-http-bound-',
      );
      final root = Directory(await temporary.resolveSymbolicLinks());
      final host = NativeGenerationHost(), client = HttpClient();
      try {
        await File('${root.path}/main.dart').writeAsBytes([7]);
        await Directory('${root.path}/build/web').create(recursive: true);
        final asset = File('${root.path}/build/web/asset.bin');
        final original = [1, 2, 3];
        await asset.writeAsBytes(original);
        final project = GeneratedProject(
          directory: root.path,
          sdk: '/unused',
          python: 'unused',
          sources: {
            'main.dart': sha256.convert([7]).toString(),
          },
          outputs: {'asset.bin': sha256.convert(original).toString()},
          phase: SourceGenerationPhase.ready,
        );
        final uri = (await host.startPreview(project)).resolve('asset.bin');
        Future<List<int>> request(int expected) async {
          final response = await (await client.getUrl(uri)).close();
          expect(response.statusCode, expected);
          return response.fold<List<int>>(
            [],
            (all, chunk) => all..addAll(chunk),
          );
        }

        expect(await request(200), original);
        final handle = await asset.open(mode: FileMode.write);
        try {
          await handle.truncate(65 * 1024 * 1024);
        } finally {
          await handle.close();
        }
        expect(await request(409), isEmpty);
        expect(await asset.length(), 65 * 1024 * 1024);
        await asset.writeAsBytes(original);
        expect(await request(200), original);
        expect(await File('${root.path}/main.dart').readAsBytes(), [7]);
      } finally {
        client.close(force: true);
        await host.dispose();
        await temporary.delete(recursive: true);
      }
    },
  );
}
