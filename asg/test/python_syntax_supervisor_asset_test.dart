// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/services/python/python_syntax_supervisor_asset.dart';
import 'package:asg/services/python/python_syntax_worker_asset.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, List<int>> original;
  setUpAll(() async {
    // Source identity fixtures are independent of pubspec registration. The
    // integration owner separately verifies the actual complete rootBundle.
    original = {
      for (final key in PythonSyntaxSupervisorAsset.assetPaths)
        key: await File(key).readAsBytes(),
    };
  });

  Map<String, List<int>> copy() => {
    for (final entry in original.entries)
      entry.key: List<int>.from(entry.value),
  };

  ByteData view(List<int> source, {int offset = 6}) {
    final storage = Uint8List(source.length + offset + 6)
      ..setRange(offset, offset + source.length, source);
    return ByteData.view(storage.buffer, offset, source.length);
  }

  test(
    'supervisor isolation metadata satisfies its no-bytecode bootstrap guard',
    () {
      expect(PythonSyntaxSupervisorAsset.isolationArguments, [
        '-I',
        '-S',
        '-B',
      ]);
      expect(PythonSyntaxWorkerAsset.isolationArguments, ['-I', '-S']);
      final asset = PythonSyntaxSupervisorAsset.verify(original);
      expect(asset.bootstrapSource, contains('sys.flags.dont_write_bytecode'));
      expect(
        () => PythonSyntaxSupervisorAsset.isolationArguments.clear(),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'bootstrap artifact verifies fixed sources before loader compilation',
    () {
      final asset = PythonSyntaxSupervisorAsset.verify(original);
      final source = asset.bootstrapSource;
      expect(source, asset.bootstrapSource);
      for (final guard in [
        "sys.implementation.name != 'cpython'",
        'sys.version_info[:2] != (3, 12)',
        'sys.flags.isolated',
        'sys.flags.no_site',
        'sys.flags.safe_path',
        'sys.flags.dont_write_bytecode',
        'hashlib.sha256(_loader_bytes)',
        '_loader_name in sys.modules',
        'exec(compile(',
      ]) {
        expect(source, contains(guard));
      }

      expect(
        source.indexOf('sys.flags.no_site'),
        lessThan(source.indexOf('import hashlib')),
      );
      expect(
        source.indexOf('hashlib.sha256(_loader_bytes)'),
        lessThan(source.indexOf('exec(compile(')),
      );
      expect(
        source.indexOf('_loader_name in sys.modules'),
        lessThan(source.indexOf('exec(compile(')),
      );
      expect(source, contains('sys.modules.get(_loader_name) is _loader'));
      expect(source, contains('_loader.load_supervisor_sources(_sources)'));
      expect(utf8.encode(source).length, lessThan(128 * 1024));
      final embedded = RegExp(
        r"base64.b64decode\('([A-Za-z0-9+/=]+)', validate=True\)",
      ).allMatches(source).map((match) => base64Decode(match[1]!)).toList();
      expect(embedded, [asset.loaderBytes, ...asset.moduleBytes.values]);
      expect(source, isNot(contains('stdin')));
      expect(source, isNot(contains('.main(')));
      expect(asset.grantsExecution, false);
      final damaged = copy();
      damaged[PythonSyntaxSupervisorAsset.loaderAssetPath]![0] ^= 1;
      expect(
        () => PythonSyntaxSupervisorAsset.verify(damaged).bootstrapSource,
        throwsFormatException,
      );
    },
  );

  test(
    'actual bundled supervisor includes every exact reviewed source',
    () async {
      final asset = await PythonSyntaxSupervisorAsset.load(rootBundle.load);
      expect(asset.bytes, original);
      expect(asset.bytes.keys.toList(), PythonSyntaxSupervisorAsset.assetPaths);
      expect(asset.grantsExecution, false);
      expect(asset.bytes, hasLength(6));
      expect(
        asset.moduleBytes.keys.toList(),
        PythonSyntaxSupervisorAsset.modulePaths,
      );
      expect(asset.moduleBytes, hasLength(5));
      expect(
        asset.loaderBytes,
        original[PythonSyntaxSupervisorAsset.loaderAssetPath],
      );
      expect(() => asset.moduleBytes.clear(), throwsUnsupportedError);
      expect(() => asset.loaderBytes.add(0), throwsUnsupportedError);
      expect(() => asset.bytes.clear(), throwsUnsupportedError);
      for (final bytes in asset.bytes.values) {
        expect(() => bytes[0] = 0, throwsUnsupportedError);
      }
    },
  );

  test(
    'complete reviewed sources verify with fixed identities and no readiness',
    () {
      final asset = PythonSyntaxSupervisorAsset.verify(original);
      expect(asset.bytes, original);
      expect(asset.bytes.keys.toList(), PythonSyntaxSupervisorAsset.assetPaths);
      expect(asset.bytes.values.map((bytes) => bytes.length), [
        7728,
        4570,
        26797,
        14729,
        9209,
        8543,
      ]);
      expect(asset.grantsExecution, false);
      expect(
        PythonSyntaxSupervisorAsset.protocolVersion,
        PythonSyntaxWorkerAsset.protocolVersion,
      );
      expect(
        PythonSyntaxSupervisorAsset.requiredPythonVersion,
        PythonSyntaxWorkerAsset.requiredPythonVersion,
      );
      expect(PythonSyntaxSupervisorAsset.isolationArguments, [
        '-I',
        '-S',
        '-B',
      ]);
      expect(
        PythonSyntaxWorkerAsset.verify(
          asset.bytes[PythonSyntaxWorkerAsset.assetPath]!,
        ).bytes,
        original[PythonSyntaxWorkerAsset.assetPath],
      );
      expect(
        () => PythonSyntaxSupervisorAsset.assetPaths.add('evil'),
        throwsUnsupportedError,
      );
      expect(
        () => PythonSyntaxSupervisorAsset.isolationArguments.add('evil'),
        throwsUnsupportedError,
      );
    },
  );

  test('complete package separates fixed definitions from loader without mutable aliases', () {
    final input = copy();
    final asset = PythonSyntaxSupervisorAsset.verify(input);
    final expectedModules = {
      for (final key in PythonSyntaxSupervisorAsset.modulePaths)
        key: original[key]!,
    };
    expect(asset.bytes, hasLength(6));
    expect(asset.moduleBytes, expectedModules);
    expect(
      asset.moduleBytes.keys.toList(),
      PythonSyntaxSupervisorAsset.modulePaths,
    );
    expect(asset.moduleBytes, hasLength(5));
    expect(
      asset.moduleBytes.containsKey(
        PythonSyntaxSupervisorAsset.loaderAssetPath,
      ),
      false,
    );
    expect(
      asset.loaderBytes,
      original[PythonSyntaxSupervisorAsset.loaderAssetPath],
    );
    expect(
      asset.loaderBytes,
      asset.bytes[PythonSyntaxSupervisorAsset.loaderAssetPath],
    );
    for (final bytes in input.values) {
      bytes[0] ^= 1;
    }
    input.clear();
    expect(asset.moduleBytes, expectedModules);
    expect(
      asset.loaderBytes,
      original[PythonSyntaxSupervisorAsset.loaderAssetPath],
    );
    expect(() => asset.moduleBytes.clear(), throwsUnsupportedError);
    expect(() => asset.moduleBytes['evil'] = [0], throwsUnsupportedError);
    for (final bytes in asset.moduleBytes.values) {
      expect(() => bytes[0] = 0, throwsUnsupportedError);
    }
    expect(() => asset.loaderBytes[0] = 0, throwsUnsupportedError);
    expect(
      () => PythonSyntaxSupervisorAsset.modulePaths.add('evil'),
      throwsUnsupportedError,
    );
    expect(
      () => PythonSyntaxSupervisorAsset.verify(asset.moduleBytes),
      throwsFormatException,
    );
  });

  test('verified map and every source are copied immutable snapshots', () {
    final input = copy();
    final asset = PythonSyntaxSupervisorAsset.verify(input);
    for (final key in PythonSyntaxSupervisorAsset.assetPaths) {
      input[key]![0] ^= 1;
      expect(() => asset.bytes[key]![0] = 0, throwsUnsupportedError);
    }
    input.clear();
    expect(asset.bytes, original);
    expect(() => asset.bytes.clear(), throwsUnsupportedError);
    expect(() => asset.bytes['evil'] = [0], throwsUnsupportedError);
  });

  test(
    'missing empty extra renamed and caller-selected keys refuse whole set',
    () {
      expect(
        () => PythonSyntaxSupervisorAsset.verify({}),
        throwsFormatException,
      );
      for (final key in PythonSyntaxSupervisorAsset.assetPaths) {
        expect(
          () => PythonSyntaxSupervisorAsset.verify(copy()..remove(key)),
          throwsFormatException,
        );
      }
      for (final key in [
        'evil.py',
        'tools/../python_syntax_worker.py',
        'python_syntax_worker.py',
      ]) {
        expect(
          () => PythonSyntaxSupervisorAsset.verify(copy()..[key] = [0]),
          throwsFormatException,
        );
        final renamed = copy()..remove(PythonSyntaxWorkerAsset.assetPath);
        renamed[key] = original[PythonSyntaxWorkerAsset.assetPath]!;
        expect(
          () => PythonSyntaxSupervisorAsset.verify(renamed),
          throwsFormatException,
        );
      }
    },
  );

  test('one altered byte refuses each fixed source at its exact length', () {
    for (final key in PythonSyntaxSupervisorAsset.assetPaths) {
      final input = copy();
      input[key]![100] ^= 1;
      expect(
        () => PythonSyntaxSupervisorAsset.verify(input),
        throwsFormatException,
      );
    }
  });

  test('out-of-range bytes refuse every source without normalization', () {
    for (final key in PythonSyntaxSupervisorAsset.assetPaths) {
      for (final invalid in [-1, 256]) {
        final input = copy();
        input[key]![0] = invalid;
        expect(
          () => PythonSyntaxSupervisorAsset.verify(input),
          throwsFormatException,
        );
      }
    }
  });

  test('BOM newline conversion truncation extension and oversize refuse', () {
    for (final key in PythonSyntaxSupervisorAsset.assetPaths) {
      final source = original[key]!;
      for (final changed in [
        <int>[],
        [239, 187, 191, ...source],
        utf8.encode(utf8.decode(source).replaceAll('\n', '\r\n')),
        source.sublist(1),
        [...source, 10],
        List<int>.filled(160 * 1024, 32),
      ]) {
        final input = copy()..[key] = changed;
        expect(
          () => PythonSyntaxSupervisorAsset.verify(input),
          throwsFormatException,
        );
      }
    }
  });

  test(
    'loader requests only fixed ordered keys and honors offset and view length',
    () async {
      final keys = <String>[];
      final loaded = await PythonSyntaxSupervisorAsset.load((key) async {
        keys.add(key);
        return view(original[key]!);
      });
      expect(keys, PythonSyntaxSupervisorAsset.assetPaths);
      expect(loaded.bytes, original);
      expect(loaded.grantsExecution, false);
      expect(() => loaded.bytes.clear(), throwsUnsupportedError);
      for (final key in keys) {
        expect(() => loaded.bytes[key]!.add(0), throwsUnsupportedError);
      }
    },
  );

  test('each view is copied before the next asynchronous asset gap', () async {
    final keys = PythonSyntaxSupervisorAsset.assetPaths;
    for (var index = 0; index < keys.length - 1; index++) {
      final retained = view(original[keys[index]]!);
      final nextRequested = Completer<void>();
      final next = Completer<ByteData>();
      final pending = PythonSyntaxSupervisorAsset.load((key) async {
        if (key == keys[index]) return retained;
        if (key == keys[index + 1]) {
          nextRequested.complete();
          return next.future;
        }
        return view(original[key]!);
      });
      await nextRequested.future;
      retained.setUint8(0, retained.getUint8(0) ^ 1);
      next.complete(view(original[keys[index + 1]]!));
      expect((await pending).bytes, original);
    }
    final last = view(original[keys.last]!);
    final loaded = await PythonSyntaxSupervisorAsset.load(
      (key) async => key == keys.last ? last : view(original[key]!),
    );
    last.setUint8(0, last.getUint8(0) ^ 1);
    expect(loaded.bytes, original);
  });

  test(
    'wrong-sized views refuse each module despite surrounding bytes',
    () async {
      final keys = PythonSyntaxSupervisorAsset.assetPaths;
      for (final failed in keys) {
        final requested = <String>[];
        await expectLater(
          PythonSyntaxSupervisorAsset.load((key) async {
            requested.add(key);
            if (key == failed) {
              final data = Uint8List.fromList(original[key]!);
              return ByteData.view(data.buffer, 1);
            }
            return view(original[key]!);
          }),
          throwsFormatException,
        );
        expect(requested, keys.take(keys.indexOf(failed) + 1));
      }
    },
  );

  test('synchronous loader errors also remain generic refusals', () async {
    await expectLater(
      PythonSyntaxSupervisorAsset.load((_) => throw StateError('PRIVATE')),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'safe message',
          isNot(contains('PRIVATE')),
        ),
      ),
    );
  });

  test(
    'loader tamper and missing failures refuse safely for each module',
    () async {
      for (final failed in PythonSyntaxSupervisorAsset.assetPaths) {
        for (final missing in [false, true]) {
          await expectLater(
            PythonSyntaxSupervisorAsset.load((key) async {
              if (key == failed) {
                if (missing) throw StateError('PRIVATE /owner/source.py');
                final changed = List<int>.from(original[key]!)..[100] ^= 1;
                return view(changed);
              }
              return view(original[key]!);
            }),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'safe message',
                allOf(isNot(contains('PRIVATE')), isNot(contains('/owner/'))),
              ),
            ),
          );
        }
      }
    },
  );
}
