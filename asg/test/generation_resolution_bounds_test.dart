// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:asg/services/generation_fingerprint_reader_native.dart';

import 'package:crypto/crypto.dart';

import 'package:asg/models/source_generation.dart';
import 'package:asg/services/generation_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resolution evidence refuses a metadata file above the admitted8MiB ceiling', () async {
    final temporary = await Directory.systemTemp.createTemp(
      'asg-resolution-limit-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final root = await temporary.resolveSymbolicLinks();
    final file = await File('$root/pubspec.lock').open(mode: FileMode.write);
    try {
      await file.truncate(9 * 1024 * 1024);
    } finally {
      await file.close();
    }
    final project = GeneratedProject(
      directory: root,
      sdk: '/unused',
      python: 'unused',
      sources: {},
    );
    await expectLater(
      NativeGenerationHost.resolutionFiles(project),
      throwsStateError,
    );
  });

  Future<Directory> fixture() async {
    final d = await Directory.systemTemp.createTemp('asg-resolution-fixture-');
    addTearDown(() => d.delete(recursive: true));
    return Directory(await d.resolveSymbolicLinks());
  }

  GeneratedProject project(Directory d) => GeneratedProject(
    directory: d.path,
    sdk: '/unused',
    python: 'unused',
    sources: {},
  );
  test(
    'optional absent records and exact fixed hashes remain compatible',
    () async {
      final d = await fixture();
      expect(await NativeGenerationHost.resolutionFiles(project(d)), isEmpty);
      for (final n in [
        'pubspec.lock',
        '.dart_tool/package_config.json',
        '.dart_tool/package_graph.json',
      ]) {
        final f = File('${d.path}/$n');
        await f.parent.create(recursive: true);
        await f.writeAsBytes([1, 2, 3]);
      }
      final result = await NativeGenerationHost.resolutionFiles(project(d));
      expect(result.length, 3);
      expect(result.values.toSet(), {
        sha256.convert([1, 2, 3]).toString(),
      });
      final f = File('${d.path}/pubspec.lock');
      final h = await f.open(mode: FileMode.write);
      try {
        await h.truncate(8 * 1024 * 1024);
      } finally {
        await h.close();
      }
      expect(
        (await NativeGenerationHost.resolutionFiles(
          project(d),
        ))['pubspec.lock'],
        (await sha256.bind(f.openRead()).first).toString(),
      );
    },
  );
  for (final kind in ['link', 'pipe', 'directory', 'cache-link']) {
    test('metadata refuses $kind before stream acquisition', () async {
      final d = await fixture();
      final target = File('${d.path}/pubspec.lock');
      if (kind == 'link') {
        await File('${d.path}/owned').writeAsString('retained');
        await Link(target.path).create('${d.path}/owned');
      }
      if (kind == 'pipe') {
        expect(
          (await Process.run('/usr/bin/mkfifo', [target.path])).exitCode,
          0,
        );
      }
      if (kind == 'directory') {
        await Directory(target.path).create();
      }
      if (kind == 'cache-link') {
        await Directory('${d.path}/cache').create();
        await Link('${d.path}/.dart_tool').create('${d.path}/cache');
      }
      await expectLater(
        NativeGenerationHost.resolutionFiles(project(d))
            .timeout(const Duration(seconds: 3)),
        throwsStateError,
      );
    });
  }
  test(
    'host disposal awaits pending resolution check and rejects late success',
    () async {
      final d = await fixture();
      await File('${d.path}/pubspec.lock').writeAsBytes([1]);
      final host = NativeGenerationHost();
      var settled = false;
      Object? failure;
      final checking = host
          .checkResolution(project(d))
          .then<void>(
            (_) {
              settled = true;
            },
            onError: (Object e, StackTrace _) {
              failure = e;
              settled = true;
            },
          );
      try {
        await host.dispose();
        expect(settled, isTrue);
        expect(failure, isA<StateError>());
      } finally {
        await checking;
      }
      await expectLater(host.checkResolution(project(d)), throwsStateError);
    },
  );
  test('oversized metadata refuses before any verification operation or record publication', () async {
    final d = await fixture(), sdk = await fixture();
    await Directory('${sdk.path}/bin').create();
    await File('${sdk.path}/bin/flutter').writeAsString('unused fixture');
    await File('${d.path}/main.dart').writeAsBytes([7]);
    final f = await File('${d.path}/pubspec.lock').open(mode: FileMode.write);
    try {
      await f.truncate(9 * 1024 * 1024);
    } finally {
      await f.close();
    }
    var calls = 0, records = 0;
    final host = NativeGenerationHost(
      runOperation: (_, operation) async {
        calls++;
        return GenerationStep(
          operation: operation,
          exitCode: 0,
          output: 'unused',
        );
      },
    );
    try {
      final p = GeneratedProject(
        directory: d.path,
        sdk: sdk.path,
        python: 'unused',
        sources: {
          'main.dart': sha256.convert([7]).toString(),
        },
      );
      await expectLater(
        host.verify(p, (_) async {
          records++;
        }),
        throwsStateError,
      );
      expect(calls, 0);
      expect(records, 0);
      expect(await File('${d.path}/main.dart').readAsBytes(), [7]);
      expect(await File('${d.path}/pubspec.lock').length(), 9 * 1024 * 1024);
    } finally {
      await host.dispose();
    }
  });
  test('actual chunk hashing refuses streamed growth and remaining total before digest publication', () async {
    final chunk = Uint8List(1024 * 1024);
    for (final total in [8 * 1024 * 1024, 7 * 1024 * 1024]) {
      final iterator = StreamIterator(
        Stream<List<int>>.fromIterable([
          ...List.filled(8, chunk),
          [1],
        ]),
      );
      try {
        await expectLater(
          hashFingerprintChunks(
            iterator,
            fileLimit: 8 * 1024 * 1024,
            remainingTotalBytes: total,
          ),
          throwsStateError,
        );
      } finally {
        await iterator.cancel();
      }
    }
    final iterator = StreamIterator(
      Stream<List<int>>.fromIterable([
        [1, 2, 3],
      ]),
    );
    try {
      final result = await hashFingerprintChunks(
        iterator,
        fileLimit: 3,
        remainingTotalBytes: 3,
      );
      expect(result.bytes, 3);
      expect(result.digest, sha256.convert([1, 2, 3]).toString());
    } finally {
      await iterator.cancel();
    }
  });
}
