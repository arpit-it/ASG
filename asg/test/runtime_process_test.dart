// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/runtime_host_native.dart';

class _ManagedHost extends NativeRuntimeHost {
  _ManagedHost({required super.port, required super.supportDirectory});

  @override
  bool get supported => true;
}

void main() {
  test(
    'managed model ID is checked before binding or extracting helpers',
    () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(socket.close);
      var writes = 0;
      final host = _ManagedHost(
        port: socket.port,
        supportDirectory: () async {
          writes++;
          throw StateError('Unexpected helper access');
        },
      );
      for (final id in [
        ' ',
        'PRIVATE\tmodel',
        'model\n',
        '\udfff',
        'a' * 4097,
      ]) {
        await expectLater(
          host.start(const RuntimeSetup(python: '/unused'), id),
          throwsFormatException,
        );
      }
      expect(writes, 0);
      expect(host.working, isFalse);
      expect(host.ownsProcess, isFalse);
    },
  );

  test('native launch forwards exact backend and paths with spaces', () async {
    final support = await Directory.systemTemp.createTemp(
      'asg backend arguments ',
    );
    addTearDown(() => support.delete(recursive: true));
    for (final backend in RuntimeBackend.values) {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final marker = File('${support.path}/arguments-${backend.argument}');
      final host = NativeRuntimeHost(
        port: port,
        supportDirectory: () async => support,
        loadAsset: (name) async => name == 'qwen_backends.py'
            ? '# fixture\n'
            : "import argparse, sys, pathlib, time\n"
                  "args = sys.argv[1:]\n"
                  "assert args[args.index('--backend') + 1] == '${backend.argument}'\n"
                  "assert args[args.index('--model') + 1] == '/unused model with spaces'\n"
                  "parser = argparse.ArgumentParser()\n"
                  "parser.add_argument('--model-id', required=True)\n"
                  "assert parser.parse_known_args(args)[0].model_id == ' 模型 🚀 '\n"
                  "pathlib.Path(r'${marker.path}').write_text('validated')\n"
                  "print('validated', flush=True)\ntime.sleep(60)\n",
      );
      addTearDown(() async {
        if (host.ownsProcess) await host.stop();
      });
      final activity = host.events.firstWhere(
        (line) => line.contains('output received'),
      );
      await host.start(
        RuntimeSetup(
          python: '/usr/bin/python3',
          modelPath: '/unused model with spaces',
          backend: backend,
        ),
        ' 模型 🚀 ',
      );
      await activity.timeout(const Duration(seconds: 10));
      expect(await marker.readAsString(), 'validated');
      await host.stop();
    }
  }, skip: !Platform.isMacOS);
  test(
    'process diagnostics omit raw stdout, stderr and malformed bytes',
    () async {
      final support = await Directory.systemTemp.createTemp(
        'asg-private-output-',
      );
      addTearDown(() => support.delete(recursive: true));
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final host = NativeRuntimeHost(
        port: port,
        supportDirectory: () async => support,
        loadAsset: (_) async => r'''import os, time
for _ in range(100):
    os.write(1, b"PRIVATE_PROMPT /private/checkpoint token=secret\n")
    os.write(2, b"PRIVATE_STDERR password=secret\xff\n")
time.sleep(60)
''',
      );
      final events = <String>[];
      final activity = Completer<void>();
      final stopped = Completer<void>();
      final subscription = host.events.listen((event) {
        events.add(event);
        if (event == 'Managed runtime stopped.' && !stopped.isCompleted) {
          stopped.complete();
        }
        if (event.contains('output received') && !activity.isCompleted) {
          activity.complete();
        }
      });
      addTearDown(subscription.cancel);
      addTearDown(() async {
        if (host.ownsProcess) await host.stop();
      });
      await host.start(
        const RuntimeSetup(python: '/usr/bin/python3', modelPath: '/unused'),
        'fixture',
      );
      await activity.future.timeout(const Duration(seconds: 10));
      await host.stop();
      await stopped.future.timeout(const Duration(seconds: 10));
      final diagnostics = events.join(' ');
      for (final private in [
        'PRIVATE_PROMPT',
        '/private/checkpoint',
        'token=',
        'PRIVATE_STDERR',
        'password=',
      ]) {
        expect(diagnostics, isNot(contains(private)));
      }
      expect(
        events.where((e) => e.contains('output received')).length,
        lessThanOrEqualTo(2),
      );
      expect(diagnostics, contains('Runtime process started.'));
      expect(diagnostics, contains('Runtime exited ('));
      expect(diagnostics, contains('Managed runtime stopped.'));
    },
    skip: !Platform.isMacOS,
  );

  test('native host starts and stops only its own process', () async {
    final support = await Directory.systemTemp.createTemp(
      'asg-runtime-process-',
    );
    addTearDown(() => support.delete(recursive: true));
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    final host = NativeRuntimeHost(
      port: port,
      supportDirectory: () async => support,
      loadAsset: (name) async => name == 'qwen_backends.py'
          ? File('tools/qwen_backends.py').readAsString()
          : 'from qwen_backends import discover_capabilities\n'
                'import time\n'
                'assert discover_capabilities()["schema_version"] == 1\n'
                'print("fixture ready", flush=True)\ntime.sleep(60)\n',
    );
    expect(host.ownsProcess, false);
    await expectLater(host.stop(), throwsStateError);
    final ready = host.events.firstWhere(
      (line) =>
          line ==
          'Runtime process output received. Raw output is hidden for privacy.',
    );
    await host.start(
      const RuntimeSetup(python: '/usr/bin/python3', modelPath: '/unused'),
      'fixture',
    );
    await ready.timeout(const Duration(seconds: 10));
    expect(host.ownsProcess, true);
    expect(await File('${support.path}/qwen_backends.py').exists(), isTrue);
    await host.stop();
    expect(host.ownsProcess, false);
  }, skip: !Platform.isMacOS);
}
