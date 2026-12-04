// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'source_generation_controller_test.dart'
    show FixtureHost, project, definition;

class NativeProgressDelivery implements RecordStorage {
  NativeProgressDelivery(this.primary, this.publisher, this.mode);
  final StudioDatabase primary;
  final Future<StudioDatabase> Function() publisher;
  final String mode;
  bool triggered = false;
  String? attempted, before;
  int laterWrites = 0;
  static const key = 'studio.generation.v1.p';

  @override
  String? getString(String name) {
    if (triggered && name == key && mode == 'unreadable') {
      throw StateError('PRIVATE_NATIVE_PROGRESS_READ');
    }
    return primary.getString(name);
  }

  @override
  Future<bool> setString(String name, String value) async {
    if (triggered && name == key) laterWrites++;
    if (!triggered && name == key) {
      final data = jsonDecode(value) as Map<String, dynamic>;
      if (data['phase'] == 'verifying' && (data['steps'] as List).length == 1) {
        before = primary.getString(name);
        attempted = value;
        triggered = true;
        final target = mode == 'visible' ? primary : await publisher();
        await target.setString(name, value);
        throw StateError('PRIVATE_NATIVE_PROGRESS_DELIVERY');
      }
    }
    return primary.setString(name, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in ['visible', 'stale', 'unreadable']) {
    test('native observed result delivery $mode', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final folder = await Directory.systemTemp.createTemp('asg-progress-');
      final db = await databaseFactoryIo.openDatabase(
        '${folder.path}/studio.db',
      );
      SourceGenerationController? controller;
      try {
        final primary = await StudioDatabase.migrate(db, preferences);
        final records = NativeProgressDelivery(
          primary,
          () => StudioDatabase.migrate(db, preferences),
          mode,
        );
        await StudioStore(records).save([project]);
        await ApplicationStore(records)
            .save(project.id, const ApplicationSnapshot(definition, [], 1));
        final approvals = PlanApprovalStore(records);
        final plans = [
          ChatMessage(
            role: 'assistant',
            content: 'Fixed starter.\n${BuildPlan.starterContract}',
            planContext: approvals.contextFor(project),
          ),
        ];
        await ConversationStore(records).save(project.id, plans);
        await approvals.save(project, plans, true);
        final host = FixtureHost();
        controller = SourceGenerationController(
          project: project,
          definition: definition,
          store: SourceGenerationStore(records),
          host: host,
        );
        Future<bool> generate() => controller!.generate(
          parent: '/parent',
          name: 'new_app',
          sdk: '/sdk',
          python: 'python3',
          approved: true,
        );
        final success = await generate();
        expect(records.triggered, isTrue);
        expect(records.attempted, isNotNull);
        final fresh = await StudioDatabase.migrate(db, preferences);
        final durable = SourceGenerationStore(fresh).load(project.id)!;
        if (mode == 'visible') {
          expect(success, isTrue);
          expect(host.operations, ['resolve', 'analyze', 'test', 'build']);
          expect(durable.phase, SourceGenerationPhase.ready);
          expect(durable.steps, hasLength(4));
          expect(controller.error, isNull);
        } else {
          expect(success, isFalse);
          expect(controller.progressSaveUnconfirmed, isTrue);
          expect(controller.available, isFalse);
          expect(controller.result!.steps.single.operation, 'resolve');
          expect(controller.result!.steps.single.exitCode, 0);
          expect(durable.steps.single.operation, 'resolve');
          expect(durable.steps.single.exitCode, 0);
          expect(
            fresh.getString(NativeProgressDelivery.key),
            records.attempted,
          );
          expect(primary.getString(NativeProgressDelivery.key), records.before);
          expect(host.operations, ['resolve']);
          expect(records.laterWrites, 0);
          expect(controller.error, contains('could not be confirmed'));
          expect(controller.error, isNot(contains('PRIVATE')));
          final actualBefore = {
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          };
          expect(await controller.verifyAgain(approved: true), isFalse);
          expect(await generate(), isFalse);
          expect(host.operations, ['resolve']);
          expect(host.generations, 1);
          expect(records.laterWrites, 0);
          expect({
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          }, actualBefore);
        }
      } finally {
        controller?.dispose();
        await db.close();
        await folder.delete(recursive: true);
      }
    });
  }
}
