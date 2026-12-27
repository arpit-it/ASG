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

Future<Directory> _completeCheckpoint({String? folderName}) async {
  final temp = await Directory.systemTemp.createTemp('asg-private-tokenizer-');
  addTearDown(() => temp.delete(recursive: true));
  final root = folderName == null
      ? temp
      : await Directory('${temp.path}/$folderName').create();
  await _writeCheckpointFiles(root);
  return root;
}

Future<void> _writeCheckpointFiles(Directory root) async {
  await _writeConfig(root, {});
  for (final name in ['tokenizer.json', 'tokenizer_config.json']) {
    await File('${root.path}/$name').writeAsString('{}');
  }
  await File('${root.path}/model.safetensors')
      .writeAsBytes(List.filled(1024, 0));
}

class _ScanOnlyHost extends FakeRuntimeHost {
  final _scanner = ScanningRuntimeHost();
  int scans = 0, starts = 0;
  void Function()? onScan;

  @override
  Future<List<ModelCandidate>> scan(String path) {
    scans++;
    onScan?.call();
    return _scanner.scan(path);
  }

  @override
  Future<void> start(RuntimeSetup setup, String modelId) async {
    starts++;
  }
}

void main() {
  for (final entry in {'tab': '\t', 'newline': '\n'}.entries) {
    test(
      'managed model ID refuses a folder containing a ${entry.key} until renamed',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final root = await _completeCheckpoint(
          folderName: 'PRIVATE${entry.value}model',
        );
        final host = _ScanOnlyHost();
        final setup = await controller(host);
        addTearDown(setup.dispose);

        await setup.inspect(root.path);
        final rejected = (await ScanningRuntimeHost().scan(root.path)).single;
        expect(setup.candidates.single.supported, isFalse);
        await setup.start(const RuntimeSetup(python: '/python'));
        expect((host.scans, host.starts, prefs.getKeys().length), (1, 0, 0));
        expect(setup.selected, isNull);
        expect(rejected.supported, isFalse);
        expect(rejected.weightBytes, isNull);
        expect(rejected.detail, contains('model ID'));
        expect(rejected.detail, isNot(contains('PRIVATE')));

        const correctedId = ' 模型 🚀';
        final corrected = await root.rename('${root.parent.path}/$correctedId');
        await setup.inspect(corrected.path);
        expect(setup.error, isNull);
        expect(setup.selected?.name, correctedId);
        expect(setup.selected?.weightBytes, 1024);
        expect((host.starts, prefs.getKeys().length), (0, 0));
      },
      skip: Platform.isWindows,
    );
  }

  test('managed model ID selects and rechecks the exact folder next to a trimmed sibling', () async {
    SharedPreferences.setMockInitialValues({});
    const exact = ' 模型 🚀 ';
    final root = await _completeCheckpoint(folderName: exact);
    final sibling = await Directory(root.path.trimRight()).create();
    await _writeCheckpointFiles(sibling);
    final host = _ScanOnlyHost();
    final setup = await controller(host);
    addTearDown(setup.dispose);

    await setup.inspect(root.parent.path);
    final selected = setup.candidates.singleWhere((m) => m.name == exact);
    setup.select(selected);
    await setup.start(const RuntimeSetup(python: '/python'));
    expect(host.starts, 1);
    expect(setup.setup.modelPath, await root.resolveSymbolicLinks());
    await setup.inspect(root.path);
    expect(setup.selected?.name, exact);
    await expectLater(host.scan('  '), throwsFormatException);
    await expectLater(host.scan('${sibling.path}\t'), throwsFormatException);
  }, skip: Platform.isWindows);

  for (final metadata in ['config.json', 'model.safetensors.index.json']) {
    test('checkpoint BOM in $metadata blocks Start until corrected', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final root = await _completeCheckpoint(folderName: 'selected');
      final other = await Directory('${root.parent.path}/other').create();
      await _writeCheckpointFiles(other);
      // U+FEFF inside valid JSON strings is data, including in shard names.
      const shard = 'model-模型\uFEFF🚀.safetensors';
      await File('${root.path}/model.safetensors')
          .rename('${root.path}/$shard');
      await _writeConfig(root, {'note': 'PRIVATE模型\uFEFF🚀'});
      await File('${root.path}/model.safetensors.index.json').writeAsString(
        jsonEncode({
          'weight_map': {'PRIVATE': shard},
        }),
      );
      final host = _ScanOnlyHost();
      final setup = await controller(host);
      addTearDown(setup.dispose);
      await setup.inspect(root.parent.path);
      setup.select(setup.candidates.singleWhere((m) => m.name == 'selected'));
      expect(setup.selected?.weightBytes, 1024);
      final before = setup.setup;

      final file = File('${root.path}/$metadata');
      final valid = await file.readAsBytes();
      final prefixed = [0xef, 0xbb, 0xbf, ...valid];
      await file.writeAsBytes(prefixed);
      await setup.start(const RuntimeSetup(python: '/unused'));
      expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
      expect(setup.setup, same(before));
      expect(setup.selected, isNull);
      expect(setup.candidates.single.name, 'other');
      expect(setup.error, isNot(contains('PRIVATE')));
      final rejected = (await host.scan(root.path)).single;
      expect(rejected.supported, isFalse);
      expect(rejected.weightBytes, isNull);
      expect(rejected.detail, isNot(contains('PRIVATE')));
      expect(await file.readAsBytes(), prefixed);

      await file.writeAsBytes(valid);
      await setup.inspect(root.path);
      expect(setup.selected?.weightBytes, 1024);
      expect(setup.error, isNull);
      expect(host.starts, 0);
      await setup.start(const RuntimeSetup(python: '/unused'));
      expect(host.starts, 1);
    });
  }

  test('a truncated folder listing cannot claim complete weights', () async {
    final root = await _completeCheckpoint();
    final host = ScanningRuntimeHost();
    // Four checkpoint files plus these unrelated entries fill the scan budget.
    for (var i = 0; i < 1996; i++) {
      File('${root.path}/extra-$i').createSync();
    }
    expect((await host.scan(root.path)).single.weightBytes, 1024);
    await File('${root.path}/one-more').create();
    final rejected = (await host.scan(root.path)).single;
    expect(rejected.supported, isFalse);
    expect(rejected.weightBytes, isNull);
    expect(rejected.detail, contains('2000'));
  });

  for (final indexed in [false, true]) {
    test('count every top-level MLX weight once (indexed=$indexed)', () async {
      final root = await _completeCheckpoint();
      final standalone = File('${root.path}/model.safetensors');
      if (indexed) {
        await standalone.rename('${root.path}/model-01.safetensors');
        await File('${root.path}/model.safetensors.index.json').writeAsString(
          '{"weight_map":{"a":"model-01.safetensors","b":"model-01.safetensors"}}',
        );
      }
      final extra = File('${root.path}/model-extra.safetensors');
      await extra.writeAsBytes(List.filled(2048, 0));
      await File('${root.path}/other.safetensors').writeAsString(_pointer);
      await File('${root.path}/model.safetensors.tmp').writeAsString(_pointer);
      final nested = await Directory('${root.path}/backup').create();
      await File('${nested.path}/model-old.safetensors')
          .writeAsString(_pointer);
      final host = ScanningRuntimeHost();
      final complete = (await host.scan(root.path)).single;
      expect(complete.supported, isTrue);
      expect(complete.weightBytes, 3072);

      // Extra weights cannot stand in for the required file.
      await File('${root.path}/${indexed ? 'model-01' : 'model'}.safetensors')
          .delete();
      final missing = (await host.scan(root.path)).single;
      expect(missing.supported, isFalse);
      expect(missing.weightBytes, isNull);
    });
  }

  for (final backend in [RuntimeBackend.mlx, RuntimeBackend.auto]) {
    final launch = RuntimeSetup(python: '/unused', backend: backend);
    final quantized = backend == RuntimeBackend.auto;
    test(
      'MLX admission rechecks model_file without changing setup for $backend',
      () async {
        const key = 'studio.runtimeSetup.v1';
        final saved = jsonEncode(
          const RuntimeSetup(modelPath: '/working').toJson(),
        );
        SharedPreferences.setMockInitialValues({key: saved});
        final prefs = await SharedPreferences.getInstance();
        final root = await _completeCheckpoint(folderName: 'selected');
        final other = await Directory('${root.parent.path}/alternative')
            .create();
        await _writeCheckpointFiles(other);
        final fields = {
          'text_config': {
            if (quantized) 'quantization_config': {'bits': 4},
            'model_file': 'ignored',
          },
        };
        await _writeConfig(root, fields);
        final host = _ScanOnlyHost();
        final setup = await controller(host);
        addTearDown(setup.dispose);
        final before = setup.setup;
        await setup.inspect(root.parent.path);
        setup.select(setup.candidates.singleWhere((m) => m.name == 'selected'));
        expect(setup.selected?.quantized, quantized);

        for (final marker in ['PRIVATE_module.py', false, '']) {
          await _writeConfig(root, {...fields, 'model_file': marker});
          await setup.start(launch);
          expect(host.starts, 0);
          expect(prefs.getString(key), saved);
          expect(setup.setup, same(before));
          expect(setup.selected?.mlxIssue, MlxCheckpointIssue.customModelFile);
          expect(setup.error, contains('model_file'));
          expect(setup.error, isNot(contains('PRIVATE')));
          expect(
            setup.candidates.any((m) => m.name == 'alternative' && m.supported),
            isTrue,
          );
        }

        await _writeConfig(root, {...fields, 'model_file': null});
        await setup.inspect(root.path);
        expect(setup.error, isNull);
        expect(host.starts, 0);
        await setup.start(launch);
        expect(host.starts, 1);
        expect(setup.setup.backend, backend);
      },
    );

    test('MLX admission needs a real top-level weight for $backend', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final root = await _completeCheckpoint();
      await _writeConfig(root, {
        if (quantized) 'quantization': {'bits': 4},
      });
      final host = _ScanOnlyHost();
      final setup = await controller(host);
      addTearDown(setup.dispose);
      await setup.inspect(root.path);
      // An indexed path can match the prefix and suffix without matching the
      // loader's directory listing. The weight size remains unchanged.
      await Directory('${root.path}/model-parts').create();
      final nested = await File('${root.path}/model.safetensors')
          .rename('${root.path}/model-parts/model-1.safetensors');
      final index = File('${root.path}/model.safetensors.index.json');
      await index.writeAsString(
        '{"weight_map":{"w":"model-parts/model-1.safetensors"}}',
      );
      await setup.start(launch);
      expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
      expect(setup.selected?.mlxIssue, MlxCheckpointIssue.missingWeights);
      expect(setup.error, contains('model*.safetensors'));
      await nested.rename('${root.path}/model-1.safetensors');
      await index.writeAsString('{"weight_map":{"w":"model-1.safetensors"}}');
      await setup.inspect(root.path);
      expect(setup.selected?.weightBytes, 1024);
      await setup.start(launch);
      expect(host.starts, 1);
    });
  }

  test(
    'MLX admission checks resolved parent folders for glob characters',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      for (final character in ['*', '?', '[']) {
        final root = await _completeCheckpoint(folderName: 'PRIVATE$character');
        final child = await Directory('${root.path}/model').create();
        await _writeCheckpointFiles(child);
        final alias = await Link('${root.parent.path}/alias')
            .create(child.path);
        final host = _ScanOnlyHost();
        final setup = await controller(host);
        addTearDown(setup.dispose);
        await setup.inspect(alias.path);
        expect(setup.selected?.name, 'model');
        await setup.start(const RuntimeSetup(backend: RuntimeBackend.mlx));
        expect((host.starts, prefs.getKeys().length), (0, 0));
        expect(setup.selected?.mlxIssue, MlxCheckpointIssue.wildcardFolder);
        expect(setup.error, contains('wildcard'));
        expect(setup.error, isNot(contains('PRIVATE')));
      }
    },
    skip: Platform.isWindows,
  );

  test(
    'MLX admission leaves unquantized Torch and Auto choices intact',
    () async {
      final root = await _completeCheckpoint();
      await _writeConfig(root, {'model_file': false});
      for (final backend in [RuntimeBackend.torch, RuntimeBackend.auto]) {
        SharedPreferences.setMockInitialValues({});
        final host = _ScanOnlyHost();
        final setup = await controller(host);
        addTearDown(setup.dispose);
        await setup.inspect(root.path);
        expect(setup.selected?.quantized, isFalse);
        await setup.start(RuntimeSetup(python: '/unused', backend: backend));
        expect(host.starts, 1);
        expect(setup.setup.backend, backend);
      }
    },
  );

  test(
    'MLX admission cannot restore a selection retired during rescan',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final root = await _completeCheckpoint();
      final host = _ScanOnlyHost();
      final setup = await controller(host);
      addTearDown(setup.dispose);
      await setup.inspect(root.path);
      await _writeConfig(root, {'model_file': false});
      host.onScan = setup.modelFolderChanged;
      await setup.start(const RuntimeSetup(backend: RuntimeBackend.mlx));
      expect(setup.selected, isNull);
      expect(setup.candidates, isEmpty);
      expect(setup.status, contains('Scan the new folder'));
      expect((host.starts, prefs.getKeys().length), (0, 0));
    },
  );

  test('Start refuses an extra MLX placeholder until a new scan', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final root = await _completeCheckpoint();
    final host = _ScanOnlyHost();
    final setup = await controller(host);
    addTearDown(setup.dispose);
    await setup.inspect(root.path);
    expect(setup.selected?.weightBytes, 1024);

    final extra = File('${root.path}/model-old.safetensors');
    await extra.writeAsString(_pointer);
    await setup.start(const RuntimeSetup(python: '/python'));
    expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
    expect(setup.selected, isNull);
    expect(setup.error, contains('Scan'));
    expect(await extra.readAsString(), _pointer);

    await extra.writeAsBytes(List.filled(512, 0));
    await setup.inspect(root.path);
    expect(setup.selected?.weightBytes, 1536);
    expect(setup.error, isNull);
    expect(host.starts, 0);
    expect(prefs.getKeys(), isEmpty);
  });

  test('an extra MLX directory cannot be a weight', () async {
    final root = await _completeCheckpoint();
    await Directory('${root.path}/model-old.safetensors').create();
    final model = (await ScanningRuntimeHost().scan(root.path)).single;
    expect(model.supported, isFalse);
    expect(model.weightBytes, isNull);
  });

  test('extra MLX links respect containment and metadata boundaries', () async {
    final root = await _completeCheckpoint();
    final other = await _completeCheckpoint();
    final host = ScanningRuntimeHost();
    final link = Link('${root.path}/model-link.safetensors');
    await File('${root.path}/tokenizer.json').writeAsString('x' * 1024);
    for (final target in [
      '${other.path}/model.safetensors',
      '${root.path}/missing',
      '${root.path}/tokenizer.json',
    ]) {
      await link.create(target);
      final rejected = (await host.scan(root.path)).single;
      expect(rejected.supported, isFalse);
      expect(rejected.weightBytes, isNull);
      expect(rejected.detail, isNot(contains('asg-private-tokenizer')));
      expect(await link.target(), target);
      await link.delete();
    }
    await link.create('${root.path}/model.safetensors');
    final repaired = (await host.scan(root.path)).single;
    expect(repaired.supported, isTrue);
    expect(repaired.weightBytes, 1024);
  }, skip: Platform.isWindows);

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

  const limit = 'max_position_embeddings';
  for (final nested in [false, true]) {
    test(
      'declared context rejects malformed limits and retries, nested=$nested',
      () async {
        final root = await _completeCheckpoint();
        final host = ScanningRuntimeHost();
        Future<ModelCandidate> scan(Object? value) async {
          await _writeConfig(
            root,
            nested
                ? {
                    limit: 4096,
                    'text_config': {limit: value},
                  }
                : {limit: value},
          );
          return (await host.scan(root.path)).single;
        }

        for (final invalid in [
          null,
          true,
          false,
          0,
          -1,
          8.0,
          1.5,
          '8',
          'PRIVATE',
          [],
          {},
        ]) {
          final rejected = await scan(invalid);
          expect(rejected.supported, isFalse, reason: 'value=$invalid');
          expect(rejected.weightBytes, isNull);
          expect(rejected.detail, isNot(contains('PRIVATE')));
        }
        for (final valid in [1, 2147483648]) {
          final repaired = await scan(valid);
          expect(repaired.supported, isTrue);
          expect(repaired.weightBytes, 1024);
        }
      },
    );
  }

  test(
    'declared context allows omission and gives the text tower precedence',
    () async {
      final root = await _completeCheckpoint();
      final host = ScanningRuntimeHost();
      for (final fields in <Map<String, Object?>>[
        {},
        {limit: null, 'text_config': {}},
        {
          limit: 'PRIVATE',
          'text_config': {limit: 128},
        },
      ]) {
        await _writeConfig(root, fields);
        final result = (await host.scan(root.path)).single;
        expect(result.supported, isTrue);
        expect(result.detail, isNot(contains('PRIVATE')));
      }
    },
  );

  test('Start rechecks declared context before saving or launching', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final root = await _completeCheckpoint(folderName: 'selected');
    final other = await Directory('${root.parent.path}/other').create();
    await _writeCheckpointFiles(other);
    final host = _ScanOnlyHost();
    final setup = await controller(host);
    addTearDown(setup.dispose);
    final before = setup.setup;
    await setup.inspect(root.parent.path);
    setup.select(setup.candidates.singleWhere((m) => m.name == 'selected'));

    await _writeConfig(root, {
      limit: 4096,
      'text_config': {limit: 'PRIVATE'},
    });
    await setup.start(const RuntimeSetup(python: '/unused'));
    expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
    expect(setup.setup, same(before));
    expect(setup.selected, isNull);
    expect(setup.error, contains('Scan'));
    expect(setup.error, isNot(contains('PRIVATE')));
    expect(setup.candidates.single.name, 'other');
    expect(setup.candidates.single.supported, isTrue);

    await _writeConfig(root, {
      'text_config': {limit: 4096},
    });
    await setup.inspect(root.path);
    expect(setup.error, isNull);
    expect(setup.selected?.name, 'selected');
    expect(host.starts, 0);
    await setup.start(const RuntimeSetup(python: '/unused'));
    expect(host.starts, 1);
  });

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

  for (final (kind, valid, invalid) in [
    (
      'NUL',
      'PRIVATE-🚀.safetensors',
      'PRIVATE-🚀.safetensors\u0000-extra.safetensors',
    ),
    (
      'high surrogate',
      'PRIVATE-\ufffd.safetensors',
      'PRIVATE-\ud800.safetensors',
    ),
    (
      'low surrogate',
      'PRIVATE-\ufffd.safetensors',
      'PRIVATE-\udfff.safetensors',
    ),
  ]) {
    test(
      'indexed shard path with $kind cannot alias an existing file',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final root = await _completeCheckpoint();
        final shard = File('${root.path}/$valid');
        await shard.writeAsBytes(List.filled(512, 1));
        final index = File('${root.path}/model.safetensors.index.json');
        Future<File> writeIndex(String name) => index.writeAsString(
          jsonEncode({
            'weight_map': {'weight': name},
          }),
        );
        await writeIndex(valid);
        final host = _ScanOnlyHost();
        final setup = await controller(host);
        addTearDown(setup.dispose);
        await setup.inspect(root.path);
        expect(setup.selected?.weightBytes, 1536);
        final before = setup.setup;

        await writeIndex(invalid);
        await setup.start(const RuntimeSetup(python: '/unused'));
        expect((host.scans, host.starts, prefs.getKeys().length), (2, 0, 0));
        expect(setup.selected, isNull);
        expect(setup.setup, same(before));
        final rejected = (await host.scan(root.path)).single;
        expect(rejected.supported, isFalse);
        expect(rejected.weightBytes, isNull);
        expect(rejected.detail, isNot(contains('PRIVATE')));
        expect(await shard.readAsBytes(), List.filled(512, 1));

        await writeIndex(valid);
        await setup.inspect(root.path);
        expect(setup.selected?.weightBytes, 1536);
        expect(host.starts, 0);
        await setup.start(const RuntimeSetup(python: '/unused'));
        expect(host.starts, 1);
      },
    );
  }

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
