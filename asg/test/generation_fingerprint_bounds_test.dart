// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:asg/models/source_generation.dart';
import 'package:asg/services/generation_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'oversize source is refused before becoming retained evidence',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'asg-fingerprint-bound-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = await File('${directory.path}/oversize.dart')
          .open(mode: FileMode.write);
      await file.truncate(8 * 1024 * 1024 + 1);
      await file.close();
      await expectLater(
        NativeGenerationHost.fingerprints(
          await directory.resolveSymbolicLinks(),
          source: true,
        ),
        throwsStateError,
      );
    },
  );
  Future<Directory> temporary() async {
    final d = await Directory.systemTemp.createTemp('asg-hash-bounds-');
    addTearDown(() => d.delete(recursive: true));
    return Directory(await d.resolveSymbolicLinks());
  }

  Future<void> sparse(String name, int length) async {
    final f = await File(name).open(mode: FileMode.write);
    try {
      await f.truncate(length);
    } finally {
      await f.close();
    }
  }

  test('source inspection refuses completion after host disposal', () async {
    final d = await temporary();
    final bytes = [1, 2, 3];
    await File('${d.path}/main.dart').writeAsBytes(bytes);
    final host = NativeGenerationHost();
    final project = GeneratedProject(
      directory: d.path,
      sdk: '/sdk',
      python: 'python3',
      sources: {'main.dart': sha256.convert(bytes).toString()},
    );
    final checking = expectLater(host.checkSources(project), throwsStateError);
    await host.dispose();
    await checking;
  });

  test(
    'successful host disposal waits for pending source inspection to settle',
    () async {
      final d = await temporary();
      final bytes = [7];
      await File('${d.path}/main.dart').writeAsBytes(bytes);
      final host = NativeGenerationHost();
      final project = GeneratedProject(
        directory: d.path,
        sdk: '/sdk',
        python: 'python3',
        sources: {'main.dart': sha256.convert(bytes).toString()},
      );
      var settled = false;
      Object? failure;
      final observed = host
          .checkSources(project)
          .then<void>(
            (_) {
              settled = true;
            },
            onError: (Object error, StackTrace _) {
              failure = error;
              settled = true;
            },
          );
      try {
        await host.dispose();
        expect(
          settled,
          isTrue,
          reason: 'Successful disposal must not abandon its owned inspection.',
        );
        expect(failure, isA<StateError>());
      } finally {
        await observed;
      }
    },
  );

  for (final source in [true, false]) {
    test('FIFO is refused before source=$source stream acquisition', () async {
      final d = await temporary();
      final pipe = File('${d.path}/pipe');
      final created = await Process.run('/usr/bin/mkfifo', [pipe.path]);
      expect(created.exitCode, 0);
      expect((await pipe.stat()).type, FileSystemEntityType.pipe);
      final checking = NativeGenerationHost.fingerprints(
        d.path,
        source: source,
      );
      var settled = false;
      final observed = checking.then<void>(
        (_) {
          settled = true;
        },
        onError: (Object _, StackTrace _) {
          settled = true;
        },
      );
      try {
        await expectLater(
          checking.timeout(const Duration(seconds: 1)),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Unsupported generated filesystem entry.',
            ),
          ),
        );
      } finally {
        // Release the old reader when reproducing the pre-fix failure.
        if (!settled) {
          final writer = await pipe
              .open(mode: FileMode.write)
              .timeout(const Duration(seconds: 3));
          await writer.close();
        }
        await observed.timeout(const Duration(seconds: 3));
      }
    });
  }

  test('streamed hashes preserve bytes and source exclusions', () async {
    final d = await temporary();
    final bytes = List<int>.generate(150000, (i) => i % 251);
    await File('${d.path}/main.dart').writeAsBytes(bytes);
    await Directory('${d.path}/build').create();
    await sparse('${d.path}/build/large', 9 * 1024 * 1024);
    await Directory('${d.path}/.dart_tool').create();
    await File('${d.path}/.dart_tool/cache').writeAsString('ignored');
    await File('${d.path}/pubspec.lock').writeAsString('ignored');
    expect(await NativeGenerationHost.fingerprints(d.path, source: true), {
      'main.dart': sha256.convert(bytes).toString(),
    });
  });
  test(
    'source total budget refuses multiple individually accepted files',
    () async {
      final d = await temporary();
      for (var i = 0; i < 5; i++) {
        await sparse('${d.path}/$i.dart', 8 * 1024 * 1024);
      }
      await expectLater(
        NativeGenerationHost.fingerprints(d.path, source: true),
        throwsStateError,
      );
    },
  );
  test('output uses larger file budget but rejects over 64 MiB', () async {
    final d = await temporary();
    await sparse('${d.path}/bundle', 8 * 1024 * 1024 + 1);
    expect(
      (await NativeGenerationHost.fingerprints(d.path, source: false)).keys,
      ['bundle'],
    );
    await sparse('${d.path}/bundle', 64 * 1024 * 1024 + 1);
    await expectLater(
      NativeGenerationHost.fingerprints(d.path, source: false),
      throwsStateError,
    );
  });
  test('directory entries count toward the 4096 limit', () async {
    final d = await temporary();
    for (var i = 0; i < 4097; i++) {
      await Directory('${d.path}/$i').create();
    }
    await expectLater(
      NativeGenerationHost.fingerprints(d.path, source: true),
      throwsStateError,
    );
  });
  test('depth 32 is accepted and depth 33 refuses', () async {
    final d = await temporary();
    var path = d.path;
    for (var i = 0; i < 32; i++) {
      path += '/d';
    }
    await Directory(path).create(recursive: true);
    expect(
      await NativeGenerationHost.fingerprints(d.path, source: true),
      isEmpty,
    );
    await File('$path/deeper').writeAsString('x');
    await expectLater(
      NativeGenerationHost.fingerprints(d.path, source: true),
      throwsStateError,
    );
  });
  test('links still refuse rather than contributing hashes', () async {
    final d = await temporary();
    await File('${d.path}/target').writeAsString('safe');
    await Link('${d.path}/linked').create('${d.path}/target');
    await expectLater(
      NativeGenerationHost.fingerprints(d.path, source: false),
      throwsStateError,
    );
  });
}
