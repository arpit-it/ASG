// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/runtime_host_native.dart';

import 'runtime_capabilities_test.dart' as fixture;

class PortableDiscoveryHost extends NativeRuntimeHost {
  PortableDiscoveryHost({
    required super.supportDirectory,
    required super.loadAsset,
    super.discoveryTimeout,
  });
  @override
  bool get supported => true;
}

void main() {
  test(
    'scanner accepts exact metadata byte limits and refuses one byte more',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'asg metadata byte limits ',
      );
      addTearDown(() => root.delete(recursive: true));
      for (final name in [
        'model.safetensors',
        'tokenizer.json',
        'tokenizer_config.json',
      ]) {
        await File('${root.path}/$name').writeAsString('x' * 600);
      }
      final config = File('${root.path}/config.json');
      final index = File('${root.path}/model.safetensors.index.json');
      final valid = jsonEncode({
        'architectures': ['Qwen3_5ForConditionalGeneration'],
      });
      final manifest = jsonEncode({
        'weight_map': {'a': 'model.safetensors'},
      });
      final host = PortableDiscoveryHost(
        supportDirectory: () async => root,
        loadAsset: (_) async => '',
      );
      for (final entry in [
        (config, valid, 1024 * 1024),
        (index, manifest, 8 * 1024 * 1024),
      ]) {
        for (final extra in [0, 1]) {
          await config.writeAsString(valid);
          await index.writeAsString(manifest);
          final payload =
              entry.$2 +
              ' ' * (entry.$3 + extra - utf8.encode(entry.$2).length);
          await entry.$1.writeAsString(payload);
          expect((await host.scan(root.path)).single.supported, extra == 0);
          expect(await entry.$1.length(), entry.$3 + extra);
        }
      }
    },
  );
  test('scanner refuses ambiguous config and index metadata without changing bytes', () async {
    final root = await Directory.systemTemp.createTemp(
      'asg ambiguous checkpoint ',
    );
    addTearDown(() => root.delete(recursive: true));
    for (final name in [
      'model.safetensors',
      'tokenizer.json',
      'tokenizer_config.json',
    ]) {
      await File('${root.path}/$name').writeAsString('x' * 600);
    }
    final config = File('${root.path}/config.json');
    final index = File('${root.path}/model.safetensors.index.json');
    final valid = jsonEncode({
      'architectures': ['Qwen3_5ForConditionalGeneration'],
    });
    final host = PortableDiscoveryHost(
      supportDirectory: () async => root,
      loadAsset: (_) async => '',
    );
    for (final raw in [
      '{"architectures":["Other"],"architectures":["Qwen3_5ForConditionalGeneration"]}',
      r'{"architectures":["Other"],"architec\u0074ures":["Qwen3_5ForConditionalGeneration"]}',
      '{"architectures":["Qwen3_5ForConditionalGeneration"],"extra":{"x":1,"x":2}}',
    ]) {
      await config.writeAsString(raw);
      expect((await host.scan(root.path)).single.supported, false);
      expect(await config.readAsString(), raw);
    }
    await config.writeAsString(valid);
    const badIndex =
        '{"weight_map":{"a":"missing.safetensors"},"weight_map":{"a":"model.safetensors"}}';
    await index.writeAsString('{"weight_map":{"":"model.safetensors"}}');
    expect((await host.scan(root.path)).single.supported, false);
    await index.writeAsString(badIndex);
    expect((await host.scan(root.path)).single.supported, false);
    expect(await index.readAsString(), badIndex);
    await index.writeAsString(
      jsonEncode({
        'weight_map': {'a': 'model.safetensors'},
      }),
    );
    expect((await host.scan(root.path)).single.supported, true);
  });
  test(
    'native helper report refuses literal escaped and nested duplicate members',
    () async {
      final good = jsonEncode(fixture.report());
      for (final raw in [
        good.replaceFirst('{', '{"schema_version":999,'),
        good.replaceFirst('{', r'{"schema_versi\u006fn":999,'),
        good.replaceFirst(
          '"system":"Darwin"',
          '"system":"Other","system":"Darwin"',
        ),
      ]) {
        final root = await Directory.systemTemp.createTemp(
          'asg duplicate helper ',
        );
        try {
          final host = PortableDiscoveryHost(
            supportDirectory: () async => root,
            loadAsset: (name) async => name == 'qwen_server.py'
                ? 'import sys\nsys.stdout.write(${jsonEncode(raw)})\n'
                : '# fixture\n',
          );
          await expectLater(
            host.discover('/usr/bin/python3'),
            throwsA(anything),
          );
          expect(host.ownsProcess, false);
        } finally {
          await root.delete(recursive: true);
        }
      }
    },
  );

  test(
    'shipped helper discovers actual environment without model arguments',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'asg actual discovery ',
      );
      addTearDown(() => support.delete(recursive: true));
      final host = PortableDiscoveryHost(
        supportDirectory: () async => support,
        loadAsset: (name) => File('tools/$name').readAsString(),
      );
      final report = await host.discover('/usr/bin/python3');
      expect(report.backends.length, 2);
      expect(
        report.backends.every(
          (entry) =>
              entry.availability.contains('unverified') ||
              entry.availability.contains('Missing') ||
              entry.availability.contains('Unavailable'),
        ),
        true,
      );
      expect(host.ownsProcess, false);
    },
  );

  test(
    'scanner records format and refuses extra unsupported architectures',
    () async {
      final folder = await Directory.systemTemp.createTemp('asg model format ');
      addTearDown(() => folder.delete(recursive: true));
      for (final name in [
        'model.safetensors',
        'tokenizer.json',
        'tokenizer_config.json',
      ]) {
        await File('${folder.path}/$name').writeAsString('x' * 600);
      }
      final host = PortableDiscoveryHost(
        supportDirectory: () async => folder,
        loadAsset: (_) async => '',
      );
      for (final field in [
        'quantization',
        'quantization_config',
        'unquantized',
      ]) {
        await File('${folder.path}/config.json').writeAsString(
          jsonEncode({
            'architectures': ['Qwen3_5ForConditionalGeneration'],
            if (field != 'unquantized') field: {'bits': 4},
          }),
        );
        final model = (await host.scan(folder.path)).single;
        expect(model.supported, true);
        expect(model.quantized, field != 'unquantized');
      }
      await File('${folder.path}/config.json').writeAsString(
        jsonEncode({
          'architectures': ['Qwen3_5ForConditionalGeneration', 'Unknown'],
        }),
      );
      expect((await host.scan(folder.path)).single.supported, false);
    },
  );

  test(
    'actual discovery process uses no-model arguments and hides stderr',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'asg discovery with spaces ',
      );
      addTearDown(() => support.delete(recursive: true));
      final host = PortableDiscoveryHost(
        supportDirectory: () async => support,
        loadAsset: (name) async => name == 'qwen_backends.py'
            ? '# unused fixture'
            : '''import sys
assert sys.argv[1:] == ['--capabilities', '--probe-devices']
print('PRIVATE token=secret /private', file=sys.stderr)
print(${jsonEncode(jsonEncode(fixture.report()))})
''',
      );
      final events = <String>[];
      final subscription = host.events.listen(events.add);
      addTearDown(subscription.cancel);
      expect((await host.discover('/usr/bin/python3')).host, 'macOS / ARM64');
      expect(host.ownsProcess, false);
      expect(host.working, false);
      expect(events, isEmpty);
    },
  );
  for (final scenario in ['oversize', 'malformed', 'timeout', 'exit']) {
    test(
      'actual $scenario discovery reaps process and permits retry',
      () async {
        final support = await Directory.systemTemp.createTemp(
          'asg discovery failure ',
        );
        addTearDown(() => support.delete(recursive: true));
        final pidFile = File('${support.path}/pid');
        var fail = true;
        final host = PortableDiscoveryHost(
          supportDirectory: () async => support,
          discoveryTimeout: const Duration(seconds: 1),
          loadAsset: (name) async {
            if (name == 'qwen_backends.py') return '# unused fixture';
            final action = switch (scenario) {
              'oversize' => "print('PRIVATE' * 20000, flush=True)",
              'malformed' => "print('PRIVATE not JSON')",
              'timeout' => 'time.sleep(60)',
              _ => 'sys.exit(1)',
            };
            return '''import os, pathlib, sys, time
pathlib.Path(${jsonEncode(pidFile.path)}).write_text(str(os.getpid()))
${fail ? action : 'print(${jsonEncode(jsonEncode(fixture.report()))})'}
''';
          },
        );
        await expectLater(host.discover('/usr/bin/python3'), throwsA(anything));
        final childPid = int.parse(await pidFile.readAsString());
        expect(Process.killPid(childPid, ProcessSignal.sigkill), false);
        expect(host.working, false);
        expect(host.ownsProcess, false);
        fail = false;
        expect((await host.discover('/usr/bin/python3')).host, 'macOS / ARM64');
      },
    );
  }
}
