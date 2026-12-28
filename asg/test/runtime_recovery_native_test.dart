// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/runtime_recovery_native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only the verified launch survives reopen and interpreter changes revoke startup', () async {
    final root = await Directory.systemTemp.createTemp('runtime-recovery-');
    addTearDown(() => root.delete(recursive: true));
    final executable = await File('${root.path}/python-real')
        .writeAsString('fixture');
    final python = await Link('${root.path}/python').create(executable.path);
    final setup = RuntimeSetup(
      python: python.path,
      modelPath: await root.resolveSymbolicLinks(),
    );
    NativeRuntimeRecovery reopen() => NativeRuntimeRecovery(() async => root);
    expect(await reopen().trusted('model'), isNull);
    await reopen().remember(setup, 'model', LoadedRuntimeDevice.mlxMetal);
    expect((await reopen().trusted('model'))?.backend, RuntimeBackend.mlx);
    expect(await reopen().trusted('other'), isNull);
    await expectLater(
      reopen().remember(
        const RuntimeSetup(),
        'model',
        LoadedRuntimeDevice.mlxMetal,
      ),
      throwsFormatException,
    );
    expect((await reopen().trusted('model'))?.python, python.path);
    await executable.writeAsString('changed');
    expect((await reopen().identity('model'))?.modelPath, setup.modelPath);
    await expectLater(reopen().trusted('model'), throwsFormatException);
    final different = await Directory('${setup.modelPath}/other').create();
    await expectLater(
      reopen().remember(
        RuntimeSetup(modelPath: different.path),
        'model',
        LoadedRuntimeDevice.mlxMetal,
      ),
      throwsFormatException,
    );
    expect((await reopen().identity('model'))?.modelPath, different.path);
    expect(await reopen().trusted('model'), isNull);
    final record = File('${root.path}/managed-launch-v1.json');
    expect((await record.stat()).mode & 63, 0);
    await record.writeAsString('{"model":"a","model":"b"}');
    await expectLater(reopen().trusted('model'), throwsA(anything));
    await record.delete();
    await Link(record.path).create(executable.path);
    await expectLater(reopen().trusted('model'), throwsFormatException);
  }, skip: Platform.isWindows);
}
