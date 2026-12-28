// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/runtime_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final loading in [true, false]) {
    test('reopen private service and stop it while loading=$loading', () async {
      final root = await Directory.systemTemp.createTemp('asg service ');
      addTearDown(() => root.delete(recursive: true));
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      final source = await File('tools/qwen_server.py').readAsString();
      // Exercise the real detached bridge and control channel. Only replace
      // model loading and detection, and bound fixture lifetime independently.
      final script = source.replaceFirst("if __name__ == '__main__':", """
import signal
signal.alarm(35)
select_backend = lambda *args, **kwargs: 'mlx'
def load_backend(*args, **kwargs):
    time.sleep(${loading ? 30 : 0})
    return type('Fixture', (), dict(kind='mlx', device='metal'))()

if __name__ == '__main__':""");
      await File(
        '${root.path}/config.json',
      ).writeAsString('{"architectures":["Qwen3_5ForConditionalGeneration"]}');
      await File('${root.path}/model.safetensors')
          .writeAsBytes(List.filled(512, 0));
      NativeRuntimeHost open() => NativeRuntimeHost(
        port: port,
        persistent: true,
        supportDirectory: () async => root,
        loadAsset: (name) async => name == 'qwen_server.py'
            ? script
            : File('tools/$name').readAsString(),
      );
      final first = open();
      final setup = RuntimeSetup(
        python: '/usr/bin/python3',
        modelPath: root.path,
      );
      await first.start(setup, 'fixture');
      expect(first.ownsProcess, isTrue);
      final file = File('${root.path}/managed-$port/service.json');
      final original = await file.readAsString();
      final altered = jsonDecode(original) as Map<String, dynamic>;
      altered['key'] = '0' * 64;
      await file.writeAsString(jsonEncode(altered));
      final wrong = open();
      await wrong.restoreOwnership();
      expect(wrong.ownsProcess, isFalse);
      await expectLater(wrong.stop(), throwsStateError);
      await file.writeAsString(original);
      final reopened = open();
      final restored = reopened.events.first;
      await reopened.restoreOwnership();
      expect(
        await restored.timeout(const Duration(seconds: 2)),
        contains('Reconnected'),
      );
      expect(reopened.ownsProcess, isTrue);
      expect(reopened.loading, loading);
      await expectLater(reopened.start(setup, 'fixture'), throwsStateError);
      final stopped = reopened.stopRequests.first;
      await reopened.stop();
      await stopped.timeout(const Duration(seconds: 2));
      expect(reopened.ownsProcess, isFalse);
      final stale = open();
      await stale.restoreOwnership();
      expect(stale.ownsProcess, isFalse);
      await expectLater(first.stop(), throwsStateError);
    }, skip: !Platform.isMacOS);
  }
}
