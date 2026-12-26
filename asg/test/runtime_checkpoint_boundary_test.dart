// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/models/runtime_capabilities.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'runtime_capabilities_test.dart' show report;
import 'runtime_setup_test.dart'
    show FakeRuntimeHost, ScanningRuntimeHost, controller;

const _pointer =
    'version https://git-lfs.github.com/spec/v1\n'
    'oid sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n'
    'size 2048\n';

Future<void> _writeConfig(Directory root, Map<String, Object?> fields) async {
  await File('${root.path}/config.json').writeAsString(
    jsonEncode({
      'architectures': ['Qwen3_5ForConditionalGeneration'],
      ...fields,
    }),
  );
}

Future<Directory> _completeCheckpoint() async {
  final root = await Directory.systemTemp.createTemp('asg-private-tokenizer-');
  addTearDown(() => root.delete(recursive: true));
  await _writeConfig(root, {});
  for (final name in ['tokenizer.json', 'tokenizer_config.json']) {
    await File('${root.path}/$name').writeAsString('{}');
  }
  await File('${root.path}/model.safetensors')
      .writeAsBytes(List.filled(1024, 0));
  return root;
}

class _ScanOnlyHost extends FakeRuntimeHost {
  final _scanner = ScanningRuntimeHost();
  int scans = 0, starts = 0;

  @override
  Future<List<ModelCandidate>> scan(String path) {
    scans++;
    return _scanner.scan(path);
  }

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    starts++;
  }
}

void main() {
  for (final key in ['quantization', 'quantization_config']) {
    test('scanner checks root and text $key for Torch compatibility', () async {
      final root = await _completeCheckpoint();
      final host = ScanningRuntimeHost();
      final caps = RuntimeCapabilities.fromJson(report());
      const marker = {'bits': 4};
      for (final (outer, inner) in [
        (null, marker),
        (marker, null),
        (null, false),
        (null, null),
      ]) {
        await _writeConfig(root, {
          key: outer,
          'text_config': {key: inner},
        });
        final model = (await host.scan(root.path)).single;
        final quantized = outer != null || inner != null;
        expect(model.supported, isTrue);
        expect(model.quantized, quantized);
        expect(
          caps.backends.last.modelCompatibility(model),
          contains(quantized ? 'Incompatible' : 'remain unverified'),
        );
        expect(
          caps.backends.first.modelCompatibility(model),
          contains('remain unverified'),
        );
      }
    });
  }

  test('malformed text settings refuse selection until repaired', () async {
    final root = await _completeCheckpoint();
    final host = ScanningRuntimeHost();
    for (final invalid in [null, [], 'PRIVATE']) {
      await _writeConfig(root, {'text_config': invalid});
      final model = (await host.scan(root.path)).single;
      expect(model.supported, isFalse);
      expect(model.quantized, isNull);
      expect(model.detail, isNot(contains('PRIVATE')));
    }
    await _writeConfig(root, {'text_config': {}});
    final repaired = (await host.scan(root.path)).single;
    expect(repaired.supported, isTrue);
    expect(repaired.quantized, isFalse);
  });

  test(
    'Start rejects newly quantized text before saving or launching',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final root = await _completeCheckpoint();
      final host = _ScanOnlyHost();
      final setup = await controller(host);
      addTearDown(setup.dispose);
      await setup.inspect(root.path);
      expect(setup.selected?.quantized, isFalse);

      await _writeConfig(root, {
        'text_config': {
          'quantization_config': {'bits': 4},
        },
      });
      await setup.start(const RuntimeSetup(backend: RuntimeBackend.torch));
      expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
      expect(setup.selected, isNull);
      expect(setup.error, contains('Scan'));
      await setup.inspect(root.path);
      expect(setup.selected?.quantized, isTrue);
      expect(setup.error, isNull);
    },
  );

  for (final name in ['tokenizer.json', 'tokenizer_config.json']) {
    for (final (kind, content) in [('empty', ''), ('Git LFS', _pointer)]) {
      test(
        'tokenizer placeholder in $name ($kind) blocks selection until repaired',
        () async {
          final root = await _completeCheckpoint();
          final file = File('${root.path}/$name');
          await file.writeAsString(content);
          final host = ScanningRuntimeHost();
          final rejected = (await host.scan(root.path)).single;
          expect(rejected.supported, isFalse);
          expect(rejected.weightBytes, isNull);
          expect(rejected.detail.toLowerCase(), contains('tokenizer'));
          expect(rejected.detail, isNot(contains('asg-private-tokenizer')));
          expect(rejected.detail, isNot(contains('0123456789abcdef')));
          expect(await file.readAsString(), content);

          // A real tokenizer can be much larger than the header check.
          await file.writeAsString(jsonEncode({'data': 'x' * 65536}));
          final repaired = (await host.scan(root.path)).single;
          expect(repaired.supported, isTrue);
          expect(repaired.weightBytes, 1024);
          expect(host.ownsProcess, isFalse);
        },
      );
    }
  }

  test(
    'Start rescans a tokenizer placeholder before saving or launching',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final root = await _completeCheckpoint();
      final host = _ScanOnlyHost();
      final setup = await controller(host);
      addTearDown(setup.dispose);
      await setup.inspect(root.path);
      expect(setup.selected?.weightBytes, 1024);

      final file = File('${root.path}/tokenizer.json');
      await file.writeAsString(_pointer);
      await setup.start(const RuntimeSetup(python: '/python'));
      expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
      expect(setup.selected, isNull);
      expect(setup.candidates, isEmpty);
      expect(setup.error, contains('Scan'));
      expect(await file.readAsString(), _pointer);

      await file.writeAsString('{}');
      await setup.inspect(root.path);
      expect(setup.error, isNull);
      expect(setup.selected?.weightBytes, 1024);
      expect(host.starts, 0);
      expect(prefs.getKeys(), isEmpty);
    },
  );

  test('a standalone file cannot repair an empty weight index', () async {
    final root = await _completeCheckpoint();
    final index = File('${root.path}/model.safetensors.index.json');
    await index.writeAsString('{"weight_map":{}}');
    final host = ScanningRuntimeHost();
    final rejected = (await host.scan(root.path)).single;
    expect(rejected.supported, isFalse);
    expect(rejected.weightBytes, isNull);
    expect(rejected.detail, contains('no shards'));
  });

  test('Start notices standalone weights added beside an index', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final root = await _completeCheckpoint();
    final standalone = File('${root.path}/model.safetensors');
    await standalone.rename('${root.path}/part.safetensors');
    await File('${root.path}/model.safetensors.index.json')
        .writeAsString('{"weight_map":{"a":"part.safetensors"}}');
    final host = _ScanOnlyHost();
    final setup = await controller(host);
    addTearDown(setup.dispose);
    await setup.inspect(root.path);
    expect(setup.selected?.weightBytes, 1024);

    await standalone.writeAsBytes(List.filled(2048, 0));
    await setup.start(const RuntimeSetup(python: '/python'));
    expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
    expect(setup.selected, isNull);
    expect(setup.error, contains('Scan'));

    await setup.inspect(root.path);
    expect(setup.selected?.weightBytes, 3072);
    expect(setup.error, isNull);
  });

  for (final dangling in [true, false]) {
    test(
      '${dangling ? 'dangling link' : 'directory'} at weight index blocks standalone fallback',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'asg private index ',
        );
        addTearDown(() => root.delete(recursive: true));
        await File('${root.path}/config.json').writeAsString(
          jsonEncode({
            'architectures': ['Qwen3_5ForConditionalGeneration'],
          }),
        );
        for (final name in ['tokenizer.json', 'tokenizer_config.json']) {
          await File('${root.path}/$name').writeAsString('{}');
        }
        await File('${root.path}/model.safetensors')
            .writeAsBytes(List.filled(1024, 0));
        final host = ScanningRuntimeHost();
        expect((await host.scan(root.path)).single.weightBytes, 1024);

        final index = '${root.path}/model.safetensors.index.json';
        final target = dangling ? '${root.path}/private-target' : index;
        if (dangling) {
          await Link(index).create(target);
        } else {
          await Directory(index).create();
        }
        final rejected = (await host.scan(root.path)).single;
        expect(rejected.supported, isFalse);
        expect(rejected.weightBytes, isNull);
        expect(rejected.detail, contains('weight index'));
        expect(rejected.detail, isNot(contains('private')));

        if (!dangling) await Directory(index).delete();
        await File('${root.path}/shard.safetensors')
            .writeAsBytes(List.filled(2048, 0));
        await File(target).writeAsString(
          jsonEncode({
            'weight_map': {'weight': 'shard.safetensors'},
          }),
        );
        final repaired = (await host.scan(root.path)).single;
        expect(repaired.supported, isTrue);
        expect(repaired.weightBytes, 3072);
        await File('${root.path}/model.safetensors').delete();
        expect((await host.scan(root.path)).single.weightBytes, 2048);
        expect(host.ownsProcess, isFalse);
      },
      skip: dangling && Platform.isWindows,
    );
  }

  for (final metadata in [
    'config.json',
    'model.safetensors.index.json',
    'model.safetensors',
    'tokenizer.json',
    'tokenizer_config.json',
  ]) {
    for (final external in [true, false]) {
      test(
        'scanner ${external ? 'rejects external' : 'allows internal'} $metadata link',
        () async {
          final root = await Directory.systemTemp.createTemp(
            'asg checkpoint boundary ',
          );
          addTearDown(() => root.delete(recursive: true));
          final checkpoint = await Directory('${root.path}/checkpoint')
              .create();
          final other = await Directory('${root.path}/checkpoint-other')
              .create();
          final config = jsonEncode({
            'architectures': ['Qwen3_5ForConditionalGeneration'],
          });
          final index = jsonEncode({
            'weight_map': {'weight': 'model.safetensors'},
          });
          await File('${checkpoint.path}/config.json').writeAsString(config);
          await File('${checkpoint.path}/model.safetensors.index.json')
              .writeAsString(index);
          await File('${checkpoint.path}/model.safetensors')
              .writeAsBytes(List.filled(1024, 0));
          await File('${checkpoint.path}/tokenizer.json').writeAsString('{}');
          await File('${checkpoint.path}/tokenizer_config.json')
              .writeAsString('{}');
          final host = ScanningRuntimeHost();
          expect((await host.scan(checkpoint.path)).single.supported, isTrue);
          final target = File(
            '${external ? other.path : checkpoint.path}/metadata-target',
          );
          final content = await File('${checkpoint.path}/$metadata')
              .readAsBytes();
          await target.writeAsBytes(content);
          final linkPath = '${checkpoint.path}/$metadata';
          await File(linkPath).delete();
          await Link(linkPath).create(target.path);
          final candidate = (await host.scan(checkpoint.path)).single;
          expect(candidate.supported, !external);
          if (external) {
            expect(candidate.detail, contains('checkpoint folder'));
            expect(candidate.detail, isNot(contains(other.path)));
          }
          expect(await target.readAsBytes(), content);
          expect(await Link(linkPath).target(), target.path);
          expect(host.ownsProcess, isFalse);
        },
        skip: Platform.isWindows,
      );
    }
  }
  test(
    'empty scan explains MLX checkpoint metadata without denying MLX support',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'asg empty checkpoint ',
      );
      addTearDown(() => root.delete(recursive: true));
      final host = ScanningRuntimeHost();
      await expectLater(
        host.scan(root.path),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'guidance',
            allOf(
              contains('MLX'),
              contains('config.json'),
              isNot(contains('MLX runtimes are not yet supported')),
            ),
          ),
        ),
      );
    },
  );
}
