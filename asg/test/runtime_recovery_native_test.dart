// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/runtime_recovery_native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final change in ['replace', 'remove']) {
    test(
      'pending interpreter verification refuses launch record changes ($change)',
      () async {
        final root = await Directory.systemTemp.createTemp('asg-launch-');
        addTearDown(() => root.delete(recursive: true));
        final python = File('${root.path}/python');
        final setup = RuntimeSetup(
          python: python.path,
          modelPath: await root.resolveSymbolicLinks(),
        );
        final recovery = NativeRuntimeRecovery(() async => root);
        final record = File('${root.path}/managed-launch-v1.json');
        final other = File('${root.path}/other-launch');
        Future<void> remember(String version) async {
          await python.writeAsString(version);
          await recovery.remember(
            setup,
            'fixture',
            LoadedRuntimeDevice.mlxMetal,
          );
        }

        await remember('other');
        await record.rename(other.path);
        await remember('selected');
        expect((await recovery.trusted('fixture'))?.python, python.path);

        // The paths and backend stay the same. Another app replaces the
        // launch record after it is read but before verification completes.
        var replaced = false;
        final result = IOOverrides.runZoned(
          () => recovery.trusted('fixture'),
          createFile: (path) {
            if (path == record.path) return record;
            expect(path, python.path);
            if (!replaced) {
              if (change == 'remove') {
                record.deleteSync();
              } else {
                other.renameSync(record.path);
              }
              replaced = true;
            }
            return python;
          },
        );
        await expectLater(result, throwsFormatException);
        expect(replaced, isTrue);
        if (change == 'remove') {
          expect(await recovery.trusted('fixture'), isNull);
        } else {
          await expectLater(recovery.trusted('fixture'), throwsFormatException);
        }
        await remember('selected');
        expect((await recovery.trusted('fixture'))?.python, python.path);
      },
      skip: Platform.isWindows,
    );
  }

  test(
    'invalid saved model cannot disable checkpoint matching on reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('runtime-identity-');
      addTearDown(() => root.delete(recursive: true));
      final python = await File('${root.path}/python').writeAsString('fixture');
      final setup = RuntimeSetup(
        python: python.path,
        modelPath: await root.resolveSymbolicLinks(),
      );
      NativeRuntimeRecovery reopen() => NativeRuntimeRecovery(() async => root);
      final file = File('${root.path}/managed-launch-v1.json');
      expect(await reopen().identity('model'), isNull);
      await reopen().remember(setup, 'model', LoadedRuntimeDevice.mlxMetal);
      final original = await file.readAsString();
      final saved = jsonDecode(original) as Map<String, dynamic>;
      expect(await reopen().identity('other'), isNull);

      for (final badId in [' ', 'model ', 'x' * 257]) {
        await expectLater(
          reopen().remember(setup, badId, LoadedRuntimeDevice.mlxMetal),
          throwsFormatException,
        );
        expect(await file.readAsString(), original);
      }

      for (final invalid in [
        jsonEncode({...saved}..remove('model')),
        for (final id in [
          null,
          42,
          '   ',
          'bad\nid',
          'model ',
          ' model',
          'x' * 257,
          'x' * 4097,
          '\ud800',
        ])
          jsonEncode({...saved, 'model': id}),
        '{"model":"unfinished',
        '[]',
        '{"model":"other","model":"model"}',
      ]) {
        await file.writeAsString(invalid);
        await expectLater(reopen().identity('model'), throwsFormatException);
        await expectLater(reopen().trusted('model'), throwsFormatException);
        expect(await file.readAsString(), invalid);
      }
      await file.writeAsString(original);
      expect(
        (await reopen().identity('model'))?.setup.modelPath,
        setup.modelPath,
      );
      expect((await reopen().trusted('model'))?.python, python.path);

      final boundary = 'x' * 256;
      await reopen().remember(setup, boundary, LoadedRuntimeDevice.mlxMetal);
      expect((await reopen().trusted(boundary))?.python, python.path);
      expect(await reopen().identity('model'), isNull);
    },
    skip: Platform.isWindows,
  );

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
    expect((await reopen().identity('model'))?.hasFingerprint, isTrue);
    await executable.writeAsString('changed');
    expect(
      (await reopen().identity('model'))?.setup.modelPath,
      setup.modelPath,
    );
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
    expect((await reopen().identity('model'))?.setup.modelPath, different.path);
    expect((await reopen().identity('model'))?.hasFingerprint, isFalse);
    expect(await reopen().trusted('model'), isNull);
    final record = File('${root.path}/managed-launch-v1.json');
    expect((await record.stat()).mode & 63, 0);
    final invalid =
        jsonDecode(await record.readAsString()) as Map<String, dynamic>;
    invalid['fingerprint'] = 'broken';
    await record.writeAsString(jsonEncode(invalid));
    await expectLater(reopen().identity('model'), throwsFormatException);
    await expectLater(reopen().trusted('model'), throwsFormatException);
    await record.writeAsString('{"model":"a","model":"b"}');
    await expectLater(reopen().trusted('model'), throwsA(anything));
    await record.delete();
    await Link(record.path).create(executable.path);
    await expectLater(reopen().trusted('model'), throwsFormatException);
  }, skip: Platform.isWindows);
}
