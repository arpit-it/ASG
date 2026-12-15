// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/services/project_instruction_host_native.dart';
import 'package:flutter_test/flutter_test.dart';

class SuppliedProcess implements Process {
  final output = StreamController<List<int>>(),
      errors = StreamController<List<int>>();
  final exited = Completer<int>();
  int kills = 0;
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  int get pid => throw StateError('No PID authority');
  @override
  IOSink get stdin => throw StateError('No stdin');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    finish(-9);
    return true;
  }

  void finish(int code) {
    if (!exited.isCompleted) exited.complete(code);
    if (!output.isClosed) unawaited(output.close());
    if (!errors.isClosed) unawaited(errors.close());
  }
}

Map<String, Object?> refusal({
  String status = 'invalid',
  String reason = 'document_too_large',
  List<String> paths = const ['AGENTS.md'],
}) => {
  'version': 1,
  'scope': 'project-instruction-documents',
  'status': status,
  'reason': reason,
  'selected_paths': paths,
  'documents': <Object>[],
  'source_verified': false,
};
Map<String, Object?> observed() => {
  'version': 1,
  'scope': 'project-instruction-documents',
  'status': 'observed',
  'reason': null,
  'selected_paths': ['AGENTS.md'],
  'documents': [
    {
      'path': 'AGENTS.md',
      'byte_length': 0,
      'sha256':
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      'content_base64': '',
    },
  ],
  'source_verified': false,
};

class Fixture {
  late final Directory base, root;
  late final String inspectedExecutable;
  final temps = <Directory>[], children = <SuppliedProcess>[];
  int starts = 0;
  Future<void> initialize() async {
    // Only inspect an existing interpreter identity; the supplied starter never executes it.
    inspectedExecutable = await File('/usr/bin/python3').resolveSymbolicLinks();
    base = await Directory.systemTemp.createTemp('asg-instruction-supplied-');
    root = await Directory('${await base.resolveSymbolicLinks()}/project')
        .create();
    await File('${root.path}/sentinel').writeAsString('unchanged');
    expect(await root.resolveSymbolicLinks(), root.path);
    expect(
      await FileSystemEntity.type(root.path, followLinks: false),
      FileSystemEntityType.directory,
    );
    final executableInfo = await File(inspectedExecutable).stat();
    expect(executableInfo.type, FileSystemEntityType.file);
    expect(
      executableInfo.mode & 0x49,
      isNot(0),
      reason: 'Existing fixture identity must be executable',
    );
  }

  ProjectInstructionReadRequest get request => ProjectInstructionReadRequest(
    root: root.path,
    python: inspectedExecutable,
    selectedPaths: ['AGENTS.md'],
  );
  NativeProjectInstructionHost host(
    String output,
    int code, {
    String stderr = '',
    bool disruptCleanup = false,
  }) => NativeProjectInstructionHost(
    platformSupported: true,
    loadAsset: () async => '# supplied inert asset; never executed',
    createTemp: () async {
      final d = await Directory.systemTemp.createTemp(
        'asg-instruction-supplied-worker-',
      );
      temps.add(d);
      // Establish private mode only on this just-created disposable fixture.
      if (!Platform.isMacOS) {
        final permission = await Process.run(
          '/bin/chmod',
          ['0700', d.path],
          runInShell: false,
          includeParentEnvironment: false,
          environment: const {},
        );
        expect(permission.exitCode, 0);
      }
      expect(
        (await d.stat()).mode & 0x3f,
        0,
        reason: 'Worker fixture must be owner-only',
      );
      return d;
    },
    startProcess:
        (
          exe,
          args, {
          required workingDirectory,
          required runInShell,
          required includeParentEnvironment,
          required environment,
        }) async {
          starts++;
          expect(exe, inspectedExecutable);
          expect(runInShell, false);
          expect(includeParentEnvironment, false);
          expect(environment, isEmpty);
          expect(args.take(3), ['-I', '-S', '-B']);
          if (disruptCleanup) {
            await File('$workingDirectory/unexpected')
                .writeAsString('owned fixture');
          }
          final p = SuppliedProcess();
          children.add(p);
          p.output.add(utf8.encode(output));
          if (stderr.isNotEmpty) p.errors.add(utf8.encode(stderr));
          p.finish(code);
          return p;
        },
  );
  Future<void> cleanup() async {
    for (final p in children) {
      p.finish(-9);
    }
    for (final d in temps) {
      if (await d.exists()) await d.delete(recursive: true);
    }
    if (await base.exists()) await base.delete(recursive: true);
  }
}

void main() {
  for (final code in [0, 2]) {
    test(
      'exit $code preserves typed refusal only after original cleanup',
      () async {
        final f = Fixture();
        await f.initialize();
        final h = f.host(jsonEncode(refusal()), code);
        try {
          final result = await h.inspect(f.request);
          expect(result.status, ProjectInstructionStatus.invalid);
          expect(result.reason, 'document_too_large');
          expect(result.documents, isEmpty);
          expect(f.starts, 1);
          if (code == 2) {
            expect((await h.inspect(f.request)).reason, 'document_too_large');
            expect(f.starts, 2);
          }
          for (final d in f.temps) {
            expect(await d.exists(), false);
          }
          expect(
            await File('${f.root.path}/sentinel').readAsString(),
            'unchanged',
          );
        } finally {
          try {
            await h.dispose();
          } finally {
            await f.cleanup();
          }
        }
      },
    );
  }
  test('exit zero still accepts strictly typed observed response', () async {
    final f = Fixture();
    await f.initialize();
    final h = f.host(jsonEncode(observed()), 0);
    try {
      expect(
        (await h.inspect(f.request)).status,
        ProjectInstructionStatus.observed,
      );
    } finally {
      await h.dispose();
      await f.cleanup();
    }
  });
  for (final mode in [
    'observed2',
    'otherExit',
    'stderr',
    'malformed',
    'oversize',
    'wrongReadset',
    'unknownReason',
  ]) {
    test('$mode remains generic transport refusal', () async {
      final f = Fixture();
      await f.initialize();
      final payload = switch (mode) {
        'observed2' => jsonEncode(observed()),
        'malformed' => 'private malformed text',
        'oversize' => 'x' * (ProjectInstructionObservation.responseLimit + 1),
        'wrongReadset' => jsonEncode(refusal(paths: ['README.md'])),
        'unknownReason' => jsonEncode(
          refusal(reason: 'private unknown reason'),
        ),
        _ => jsonEncode(refusal()),
      };
      final h = f.host(
        payload,
        mode == 'otherExit' ? 1 : 2,
        stderr: mode == 'stderr' ? 'private stderr' : '',
      );
      try {
        await expectLater(
          h.inspect(f.request),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'safe guidance',
              allOf(
                contains('Instruction document inspection failed'),
                isNot(contains('private')),
              ),
            ),
          ),
        );
        expect(f.starts, 1);
        for (final d in f.temps) {
          expect(await d.exists(), false);
        }
      } finally {
        try {
          await h.dispose();
        } finally {
          await f.cleanup();
        }
      }
    });
  }
  test(
    'cleanup uncertainty takes precedence over typed helper refusal',
    () async {
      final f = Fixture();
      await f.initialize();
      final h = f.host(jsonEncode(refusal()), 2, disruptCleanup: true);
      try {
        await expectLater(
          h.inspect(f.request),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'cleanup',
              contains('cleanup could not be confirmed'),
            ),
          ),
        );
        await expectLater(h.inspect(f.request), throwsStateError);
        expect(f.starts, 1);
      } finally {
        try {
          await h.dispose();
        } catch (_) {
          /* Original known fake process is settled; owned fixture cleanup below. */
        }
        await f.cleanup();
      }
    },
  );
}
