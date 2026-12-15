// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/project_instruction_controller.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/project_instruction_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

class InstructionRecords implements RecordStorage {
  final values = <String, String>{};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }
}

ProjectInstructionObservation instructionReply(List<String> paths) =>
    ProjectInstructionObservation.fromJson(
      jsonEncode({
        'version': 1,
        'scope': 'project-instruction-documents',
        'status': 'observed',
        'reason': null,
        'selected_paths': paths,
        'source_verified': false,
        'documents': [
          for (final path in paths)
            {
              'path': path,
              'byte_length': utf8
                  .encode('Untrusted [$path](file://private)\n')
                  .length,
              'sha256': sha256
                  .convert(utf8.encode('Untrusted [$path](file://private)\n'))
                  .toString(),
              'content_base64': base64Encode(
                utf8.encode('Untrusted [$path](file://private)\n'),
              ),
            },
        ],
      }),
    );

class InstructionHost implements ProjectInstructionHost {
  @override
  bool supported = true;
  int reads = 0, cancels = 0, disposals = 0;
  ProjectInstructionReadRequest? request;
  Future<ProjectInstructionObservation> Function(ProjectInstructionReadRequest)?
  onRead;
  Future<void> Function()? onCancel;
  @override
  Future<ProjectInstructionObservation> inspect(
    ProjectInstructionReadRequest value,
  ) async {
    reads++;
    request = value;
    return onRead == null
        ? instructionReply(value.selectedPaths)
        : await onRead!(value);
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await onCancel?.call();
  }

  @override
  Future<void> dispose() async {
    disposals++;
    await cancel();
  }
}

Future<InstructionRecords> instructionRecords() async {
  final records = InstructionRecords();
  await RuntimeSetupStore(records)
      .save(const RuntimeSetup(python: '/trusted/python'));
  records.writes = 0;
  return records;
}

void main() {
  late InstructionRecords records;
  late InstructionHost host;
  late ProjectInstructionController c;
  setUp(() async {
    records = await instructionRecords();
    host = InstructionHost();
    c = ProjectInstructionController(
      root: '/selected',
      setupStore: RuntimeSetupStore(records),
      host: host,
    );
  });
  tearDown(() => c.dispose());
  test(
    'no automatic read or absent-consent dispatch and no application writes',
    () async {
      expect(host.reads, 0);
      await c.read(['AGENTS.md']);
      expect(host.reads, 0);
      expect(records.writes, 0);
      await c.read(['AGENTS.md'], confirm: (_) async => false);
      expect(host.reads, 0);
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(host.reads, 1);
      expect(c.stale, false);
      expect(records.writes, 0);
    },
  );
  test(
    'relative interpreter and unsupported host refuse before consent',
    () async {
      await RuntimeSetupStore(records).save(const RuntimeSetup());
      var confirms = 0;
      await c.read(
        ['AGENTS.md'],
        confirm: (_) async {
          confirms++;
          return true;
        },
      );
      expect(confirms, 0);
      expect(host.reads, 0);
      host.supported = false;
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(host.reads, 0);
    },
  );
  test('confirmed request freezes setup and selected paths', () async {
    final paths = ['AGENTS.md'];
    await c.read(
      paths,
      confirm: (request) async {
        paths.add('README.md');
        await RuntimeSetupStore(records)
            .save(const RuntimeSetup(python: '/changed/python'));
        expect(request.python, '/trusted/python');
        return true;
      },
    );
    expect(host.request!.python, '/trusted/python');
    expect(host.request!.selectedPaths, ['AGENTS.md']);
  });
  test(
    'failure and cancelled refresh retain stale prior findings privately',
    () async {
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      final old = c.findings;
      host.onRead = (_) async => throw StateError('private-sentinel');
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(identical(old, c.findings), true);
      expect(c.stale, true);
      expect(c.error, isNot(contains('private-sentinel')));
      await c.read(['README.md'], confirm: (_) async => false);
      expect(identical(old, c.findings), true);
      expect(c.stale, true);
    },
  );
  test('Stop during confirmation prevents dispatch and waits for dialog settlement', () async {
    final consent = Completer<bool>();
    final entered = Completer<void>();
    final read = c.read(
      ['AGENTS.md'],
      confirm: (_) {
        entered.complete();
        return consent.future;
      },
    );
    await entered.future;
    await c.cancel();
    expect(c.busy, true);
    await c.read(['AGENTS.md'], confirm: (_) async => true);
    expect(host.reads, 0);
    consent.complete(true);
    await read;
    expect(host.reads, 0);
    expect(c.busy, false);
  });
  test('late host result is dropped while cleanup blocks overlap', () async {
    final result = Completer<ProjectInstructionObservation>(),
        entered = Completer<void>(),
        cleanup = Completer<void>();
    host.onRead = (_) {
      entered.complete();
      return result.future;
    };
    host.onCancel = () => cleanup.future;
    final read = c.read(['AGENTS.md'], confirm: (_) async => true);
    await entered.future;
    final stop = c.cancel();
    result.complete(instructionReply(['AGENTS.md']));
    await Future<void>.delayed(Duration.zero);
    expect(c.busy, true);
    expect(c.findings, isNull);
    await c.read(['README.md'], confirm: (_) async => true);
    expect(host.reads, 1);
    cleanup.complete();
    await stop;
    await read;
    expect(c.findings, isNull);
    expect(c.busy, false);
  });
  test(
    'cleanup uncertainty remains sticky and prevents new dispatch',
    () async {
      host.onCancel = () async => throw StateError('private');
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(c.cleanupUncertain, true);
      expect(c.stale, true);
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(host.reads, 1);
    },
  );
  test(
    'disposal during consent prevents dispatch and late publication',
    () async {
      final consent = Completer<bool>(), entered = Completer<void>();
      final read = c.read(
        ['AGENTS.md'],
        confirm: (_) {
          entered.complete();
          return consent.future;
        },
      );
      await entered.future;
      c.dispose();
      consent.complete(true);
      await read;
      expect(host.reads, 0);
      expect(c.findings, isNull);
    },
  );
  test(
    'synchronous busy listener can stop before consent or dispatch',
    () async {
      c.addListener(() {
        if (c.canStop) c.cancel();
      });
      var confirms = 0;
      await c.read(
        ['AGENTS.md'],
        confirm: (_) async {
          confirms++;
          return true;
        },
      );
      expect(confirms, 0);
      expect(host.reads, 0);
    },
  );
  test('wrong returned readset refuses and selection changes mark prior result stale', () async {
    await c.read(['AGENTS.md'], confirm: (_) async => true);
    final old = c.findings;
    c.invalidateSelection();
    expect(c.stale, true);
    host.onRead = (_) async => instructionReply(['README.md']);
    await c.read(['AGENTS.md'], confirm: (_) async => true);
    expect(identical(old, c.findings), true);
    expect(c.stale, true);
  });
  test('plan preparation requires a fresh capture and saved reference, without writing records', () async {
    final inspection = ProjectInspection(
      root: '/selected',
      packageName: 'fixture',
      dartSdk: '^3.0.0',
      runners: ['web'],
    );
    expect(c.preparePlan(inspection), isNull);
    await c.read(['AGENTS.md'], confirm: (_) async => true);
    expect(c.preparePlan(inspection), isNull);
    await InspectedFolderStore(records).save('/selected');
    final writes = records.writes;
    final prepared = c.preparePlan(inspection);
    expect(prepared, isNotNull);
    expect(records.writes, writes);
    expect(prepared!.documents.single.path, 'AGENTS.md');
    expect(c.acceptsPreparedPlan(prepared, inspection), true);
    c.invalidateSelection();
    expect(c.preparePlan(inspection), isNull);
    expect(c.canPreparePlan, false);
  });
  test('changed requirements invalidate planning consent without another document read', () async {
    await InspectedFolderStore(records).save('/selected');
    final inspection = ProjectInspection(
      root: '/selected',
      packageName: 'fixture',
      dartSdk: '^3.0.0',
      runners: ['web'],
    );
    await c.read(['AGENTS.md'], confirm: (_) async => true);
    final prepared = c.preparePlan(inspection)!;
    final store = RequirementsStore(records),
        id = InspectedFolderStore.workspaceId('/selected');
    await store.save(id, store.load(id), RequirementsBoard());
    expect(c.acceptsPreparedPlan(prepared, inspection), false);
    expect(c.error, contains('changed'));
    expect(host.reads, 1);
  });
  test('wrong metadata root corrupt requirements and disposed capture never admit a plan', () async {
    await InspectedFolderStore(records).save('/selected');
    await c.read(['AGENTS.md'], confirm: (_) async => true);
    final wrong = ProjectInspection(
      root: '/other',
      packageName: 'fixture',
      dartSdk: '^3.0.0',
      runners: ['web'],
    );
    expect(c.preparePlan(wrong), isNull);
    records.values[RequirementsStore.key(
          InspectedFolderStore.workspaceId('/selected'),
        )] =
        'private-sentinel';
    final right = ProjectInspection(
      root: '/selected',
      packageName: 'fixture',
      dartSdk: '^3.0.0',
      runners: ['web'],
    );
    expect(c.preparePlan(right), isNull);
    expect(c.error, isNot(contains('private-sentinel')));
    c.dispose();
    expect(c.preparePlan(right), isNull);
  });
  test(
    'synchronous selection invalidation prevents prepared context publication',
    () async {
      await InspectedFolderStore(records).save('/selected');
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      c.addListener(() {
        if (!c.stale) c.invalidateSelection();
      });
      final inspection = ProjectInspection(
        root: '/selected',
        packageName: 'fixture',
        dartSdk: '^3.0.0',
        runners: ['web'],
      );
      expect(c.preparePlan(inspection), isNull);
      expect(c.canPreparePlan, false);
    },
  );
  for (final scenario in [
    ('invalid', 'document_missing', 'not found'),
    ('invalid', 'document_too_large', '32 KiB'),
    ('invalid', 'documents_too_large', '64 KiB'),
    ('invalid', 'document_encoding', 'UTF-8'),
    ('changed', 'document_changed', 'read again'),
    ('unsupported', 'unsafe_document', 'unsupported'),
    ('unsupported', 'directory_indirection', 'unsupported'),
    ('unsupported', 'root_path_subset', 'unsupported'),
    ('unsupported', 'posix_nofollow_unavailable', 'unsupported'),
    ('changed', 'directory_changed', 'read again'),
    ('changed', 'missing_document_appeared', 'read again'),
    ('unavailable', 'invalid_root', 'could not be accessed'),
    ('unavailable', 'document_unavailable', 'could not be accessed'),
  ]) {
    test(
      'bound ${scenario.$2} refusal gives fixed safe guidance and preserves prior findings',
      () async {
        await c.read(['AGENTS.md'], confirm: (_) async => true);
        final previous = c.findings, before = Map.of(records.values);
        host.onRead = (request) async => ProjectInstructionObservation.fromJson(
          jsonEncode({
            'version': 1,
            'scope': 'project-instruction-documents',
            'status': scenario.$1,
            'reason': scenario.$2,
            'selected_paths': request.selectedPaths,
            'documents': <Object>[],
            'source_verified': false,
          }),
        );
        await c.read(['AGENTS.md'], confirm: (_) async => true);
        expect(c.error, contains(scenario.$3));
        expect(c.findings, same(previous));
        expect(c.stale, true);
        expect(c.canPreparePlan, false);
        expect(records.values, before);
        host.onRead = null;
        await c.read(['AGENTS.md'], confirm: (_) async => true);
        expect(c.error, isNull);
        expect(c.stale, false);
      },
    );
  }
  for (final mode in [
    'wrongReadset',
    'wrongPair',
    'unknownReason',
    'transport',
  ]) {
    test(
      '$mode refuses generic guidance without private diagnostics',
      () async {
        host.onRead = (request) async {
          if (mode == 'transport') throw StateError('private transport error');
          return ProjectInstructionObservation.fromJson(
            jsonEncode({
              'version': 1,
              'scope': 'project-instruction-documents',
              'status': mode == 'wrongPair' ? 'unsupported' : 'invalid',
              'reason': mode == 'unknownReason'
                  ? 'private unknown'
                  : 'document_too_large',
              'selected_paths': mode == 'wrongReadset'
                  ? ['README.md']
                  : request.selectedPaths,
              'documents': <Object>[],
              'source_verified': false,
            }),
          );
        };
        await c.read(['AGENTS.md'], confirm: (_) async => true);
        expect(c.error, contains('Documents could not be read'));
        expect(c.error, isNot(contains('private')));
        expect(c.canPreparePlan, false);
        expect(records.writes, 0);
      },
    );
  }
  test(
    'cleanup uncertainty overrides otherwise actionable bound refusal',
    () async {
      host.onRead = (request) async => ProjectInstructionObservation.fromJson(
        jsonEncode({
          'version': 1,
          'scope': 'project-instruction-documents',
          'status': 'invalid',
          'reason': 'document_too_large',
          'selected_paths': request.selectedPaths,
          'documents': <Object>[],
          'source_verified': false,
        }),
      );
      host.onCancel = () async => throw StateError('private cleanup');
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(c.cleanupUncertain, true);
      expect(c.error, contains('cleanup could not be confirmed'));
      expect(c.error, isNot(contains('32 KiB')));
      final reads = host.reads;
      await c.read(['AGENTS.md'], confirm: (_) async => true);
      expect(host.reads, reads);
    },
  );
  for (final action in ['Stop', 'dispose']) {
    test(
      'late bound refusal cannot replace $action state with new guidance',
      () async {
        final response = Completer<ProjectInstructionObservation>(),
            entered = Completer<void>();
        host.onRead = (_) {
          entered.complete();
          return response.future;
        };
        final before = Map.of(records.values),
            pending = c.read(['AGENTS.md'], confirm: (_) async => true);
        try {
          await entered.future.timeout(const Duration(seconds: 1));
          if (action == 'Stop') {
            await c.cancel();
          } else {
            c.dispose();
          }
          final error = c.error;
          response.complete(
            ProjectInstructionObservation.fromJson(
              jsonEncode({
                'version': 1,
                'scope': 'project-instruction-documents',
                'status': 'invalid',
                'reason': 'document_too_large',
                'selected_paths': ['AGENTS.md'],
                'documents': <Object>[],
                'source_verified': false,
              }),
            ),
          );
          await pending;
          expect(c.error, error);
          expect(c.findings, isNull);
          expect(c.canPreparePlan, false);
          expect(records.values, before);
        } finally {
          if (!response.isCompleted) {
            response.complete(instructionReply(['AGENTS.md']));
          }
          await pending;
        }
      },
    );
  }
}
