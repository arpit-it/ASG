// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/imported_document_context.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/project_instruction_observation.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/imported_advisory_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class Records implements ConditionalRecordStorage {
  Records(this.durable, this.updateCache) : cache = Map.of(durable);
  final Map<String, String> durable, cache;
  final bool updateCache;
  bool loseAck = false, failBefore = false;
  int writes = 0;
  @override
  String? getString(String key) => cache[key];
  @override
  Future<bool> setString(String key, String value) async {
    durable[key] = value;
    cache[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('PRIVATE_CONFLICT');
    }
    authorize();
    if (updates.isEmpty) return;
    if (failBefore) {
      failBefore = false;
      throw StateError('PRIVATE_BEFORE');
    }
    durable.addAll(updates);
    writes++;
    if (!loseAck || updateCache) cache.addAll(updates);
    if (loseAck) {
      loseAck = false;
      throw StateError('PRIVATE_ACK');
    }
  }
}

class Provider implements ModelResponseIdentityProvider {
  int calls = 0, cancels = 0;
  String answer = 'Retained synthetic answer';
  @override
  String get completedResponseModel => LocalModelConfig.defaultModel;
  @override
  Stream<String> generate(String prompt) {
    calls++;
    return Stream.value(answer);
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

final inspection = ProjectInspection(
  root: '/project',
  packageName: 'sample',
  dartSdk: '^3.0.0',
  runners: ['web'],
);
ImportedDocumentContext capture() {
  final data = utf8.encode('Historical synthetic document');
  return ImportedDocumentContext.capture(
    inspection: inspection,
    requirements: RequirementsBoard(),
    request: ProjectInstructionReadRequest(
      root: '/project',
      python: '/python',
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
}

ImportedAdvisoryController owner(Records records, Provider provider) =>
    ImportedAdvisoryController(
      inspection: inspection,
      context: capture(),
      store: ImportedAdvisoryStore(records),
      createProvider: (_) => provider,
    );
void main() {
  for (final updated in [false, true]) {
    for (final retry in [false, true]) {
      testWidgets(
        '${retry ? 'retry' : 'initial'} committed lost ACK ${updated ? 'updated' : 'stale'} cache retains local answer truthfully',
        (tester) async {
          final records = Records({
            InspectedFolderStore.key: jsonEncode(['/project']),
            'working': 'UNCHANGED',
            'unrelated': 'UNCHANGED',
          }, updated);
          final before = Map.of(records.durable), provider = Provider();
          final controller = owner(records, provider);
          await tester.pumpWidget(
            MaterialApp(home: ImportedAdvisoryScreen(controller: controller)),
          );
          if (retry) {
            records.failBefore = true;
          } else {
            records.loseAck = true;
          }
          await tester.runAsync(
            () => controller.ask(
              'Explain the captured document',
              confirm: (_) async => true,
            ),
          );
          if (retry) {
            expect(records.durable, before);
            expect(controller.unsaved, isNotNull);
            records.loseAck = true;
            await tester.runAsync(controller.retrySaving);
          }
          await tester.pumpAndSettle();
          final key = ImportedAdvisoryStore.key('/project');
          final committed = records.durable[key]!;
          expect(records.durable, {...before, key: committed});
          expect(records.writes, 1);
          expect(controller.unsaved!.answer, 'Retained synthetic answer');
          expect(controller.saved, isNull);
          expect(controller.canAsk, isFalse);
          expect(provider.calls, 1);
          expect(provider.cancels, 1);
          expect(controller.error, isNot(contains('PRIVATE')));
          final truthful =
              controller.error!.contains('could not be confirmed') &&
              controller.error!.contains('may already') &&
              controller.error!.contains('Copy this answer before discarding');
          await tester.drag(find.byType(ListView), const Offset(0, -1500));
          await tester.pumpAndSettle();
          final localCopy = find
              .text('Completed answer · retained local copy')
              .evaluate()
              .length;
          // A stale retry must not replay inference or replace committed history.
          await tester.runAsync(controller.retrySaving);
          expect(records.writes, 1);
          expect(provider.calls, 1);
          expect(records.durable, {...before, key: committed});
          controller.discardUnsaved();
          await tester.pumpWidget(const SizedBox());
          final freshRecords = Records(Map.of(records.durable), true),
              freshProvider = Provider();
          final fresh = owner(freshRecords, freshProvider)..load();
          expect(fresh.saved!.answer, 'Retained synthetic answer');
          expect(fresh.unsaved, isNull);
          expect(freshRecords.writes, 0);
          expect(freshProvider.calls, 0);
          fresh.dispose();
          expect(truthful, isTrue);
          expect(localCopy, 1);
        },
      );
    }
  }
  for (final updated in [false, true]) {
    testWidgets(
      'replacement lost ACK ${updated ? 'updated' : 'stale'} cache keeps last-confirmed old answer',
      (tester) async {
        final records = Records({
          InspectedFolderStore.key: jsonEncode(['/project']),
          'working': 'UNCHANGED',
          'unrelated': 'UNCHANGED',
        }, updated);
        final originalProvider = Provider()
          ..answer = 'Original confirmed answer';
        final original = owner(records, originalProvider)..load();
        await tester.runAsync(
          () => original.ask('Original question', confirm: (_) async => true),
        );
        final prior = original.saved!;
        original.dispose();
        final before = Map.of(records.durable);
        records.writes = 0;
        final provider = Provider();
        final controller = owner(records, provider);
        await tester.pumpWidget(
          MaterialApp(home: ImportedAdvisoryScreen(controller: controller)),
        );
        expect(controller.saved!.encode(), prior.encode());
        records.loseAck = true;
        await tester.runAsync(
          () => controller.ask(
            'Replacement question',
            confirm: (_) async => true,
          ),
        );
        await tester.pumpAndSettle();
        final key = ImportedAdvisoryStore.key('/project'),
            committed = records.durable[ImportedAdvisoryStore.key('/project')]!;
        expect(committed, isNot(prior.encode()));
        expect(records.durable, {...before, key: committed});
        expect(records.writes, 1);
        expect(controller.saved!.encode(), prior.encode());
        expect(controller.unsaved!.answer, provider.answer);
        expect(provider.calls, 1);
        await tester.drag(find.byType(ListView), const Offset(0, -2000));
        await tester.pumpAndSettle();
        final lastConfirmed = find
            .text('Last confirmed advisory answer · historical, unverified')
            .evaluate()
            .length;
        expect(find.text('Original confirmed answer'), findsOneWidget);
        await tester.runAsync(controller.retrySaving);
        expect(records.writes, 1);
        expect(provider.calls, 1);
        expect(records.durable, {...before, key: committed});
        controller.discardUnsaved();
        await tester.pumpWidget(const SizedBox());
        final freshRecords = Records(Map.of(records.durable), true),
            freshProvider = Provider();
        final fresh = owner(freshRecords, freshProvider)..load();
        expect(fresh.saved!.encode(), committed);
        expect(fresh.saved!.answer, provider.answer);
        expect(freshProvider.calls, 0);
        expect(freshRecords.writes, 0);
        fresh.dispose();
        expect(lastConfirmed, 1);
      },
    );
  }
}
