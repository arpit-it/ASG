// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/imported_document_context.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class Provider implements ModelResponseIdentityProvider {
  final stream = StreamController<String>();
  int calls = 0, cancels = 0;
  Completer<void>? closing;
  @override
  String? get completedResponseModel => LocalModelConfig.defaultModel;
  @override
  Stream<String> generate(String prompt) {
    calls++;
    return stream.stream;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    await closing?.future;
  }
}

Future<ImportedAdvisoryController> make(
  Records records,
  Provider provider,
) async {
  final inspection = ProjectInspection(
    root: '/supplied',
    packageName: 'example',
    dartSdk: '^3.0.0',
    runners: ['web'],
  );
  final data = utf8.encode('Supplied instructions');
  final context = ImportedDocumentContext.capture(
    inspection: inspection,
    requirements: RequirementsBoard(),
    request: ProjectInstructionReadRequest(
      root: '/supplied',
      python: '/supplied/python',
      selectedPaths: ['AGENTS.md'],
    ),
    observation: ProjectInstructionObservation.fromJson(
      jsonEncode({
        'version': 1,
        'scope': 'project-instruction-documents',
        'status': 'observed',
        'reason': null,
        'source_verified': false,
        'selected_paths': ['AGENTS.md'],
        'documents': [
          {
            'path': 'AGENTS.md',
            'byte_length': data.length,
            'sha256': sha256.convert(data).toString(),
            'content_base64': base64Encode(data),
          },
        ],
      }),
    ),
  );
  await InspectedFolderStore(records).save('/supplied');
  return ImportedAdvisoryController(
    inspection: inspection,
    context: context,
    store: ImportedAdvisoryStore(records),
    createProvider: (_) => provider,
  )..load();
}

Future<void> tick() => Future<void>.delayed(Duration.zero);
void main() {
  for (final phase in ['load', 'busy', 'success', 'failure']) {
    test('$phase own notification retires without framework error', () async {
      final records = Records();
      final p = Provider();
      final c = await make(records, p);
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = previous);
      c.addListener(() {
        if (phase == 'load' || (phase == 'busy' ? c.busy : !c.busy)) {
          c.dispose();
        }
      });
      if (phase == 'load') {
        c.load();
      } else {
        final work = c.ask('Question', confirm: (_) async => true);
        await tick();
        if (phase == 'success') {
          p.stream.add('Answer');
          await p.stream.close();
        } else if (phase == 'failure') {
          p.stream.addError(StateError('PRIVATE'));
          await p.stream.close();
        }
        await work;
      }
      expect(c.isDisposed, isTrue);
      expect(errors, isEmpty);
      if (phase == 'load' || phase == 'busy') {
        expect(p.calls, 0);
        expect(p.cancels, 0);
      }
      c.dispose();
    });
  }
  test(
    'admitted cleanup holds lease until settlement and rejects late answer',
    () async {
      final records = Records();
      final p = Provider()..closing = Completer<void>();
      final c = await make(records, p);
      final before = Map.of(records.values);
      final work = c.ask('Question', confirm: (_) async => true);
      await tick();
      expect(p.calls, 1);
      c.dispose();
      p.stream.add('late');
      await tick();
      expect(p.cancels, 1);
      final secondProvider = Provider();
      final second = await make(records, secondProvider);
      await second.ask('Blocked', confirm: (_) async => true);
      expect(secondProvider.calls, 0);
      expect(second.error, contains('Another imported advisory'));
      p.closing!.complete();
      await work;
      expect(c.saved, isNull);
      expect(records.values, before);
      await second.ask('Declined', confirm: (_) async => false);
      expect(second.error, isNot(contains('Another imported advisory')));
      second.dispose();
      await p.stream.close();
    },
  );
}
