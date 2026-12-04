// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'build_history_test.dart' show result;
import 'source_generation_controller_test.dart'
    show FixtureHost, definition, project;

/// Fails delivery after an actual native transaction. The second native cache
/// can publish while the controller's primary read cache remains unchanged.
class RollbackDeliveryRecords implements ConditionalRecordStorage {
  RollbackDeliveryRecords(this.primary, this.publisher);
  final StudioDatabase primary, publisher;
  int commits = 0;

  @override
  String? getString(String key) => primary.getString(key);

  @override
  Future<bool> setString(String key, String value) =>
      primary.setString(key, value);

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    await publisher.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    throw StateError('PRIVATE_ROLLBACK_DELIVERY');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final stalePrimary in [false, true]) {
    test('native rollback delivery with stale primary=$stalePrimary', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final folder = await Directory.systemTemp.createTemp('asg-rollback-');
      final db = await databaseFactoryIo.openDatabase(
        '${folder.path}/studio.db',
      );
      SourceGenerationController? controller;
      try {
        final primary = await StudioDatabase.migrate(db, preferences);
        final initialStore = SourceGenerationStore(primary);
        await initialStore.save('p', result(SourceGenerationPhase.ready));
        final selected = initialStore.history('p').single;
        final current = result(SourceGenerationPhase.failed)
            .copy(failedOperation: 'resolve');
        await initialStore.save('p', current);
        const key = 'studio.generation.v1.p';
        final previous = primary.getString(key)!;
        final intended = initialStore.encodeRollback('p', selected);
        final publisher = stalePrimary
            ? await StudioDatabase.migrate(db, preferences)
            : primary;
        final records = RollbackDeliveryRecords(primary, publisher);
        final oldHost = FixtureHost();
        final replacement = FixtureHost();
        controller = SourceGenerationController(
          project: project,
          definition: definition,
          store: SourceGenerationStore(records),
          host: oldHost,
          createRollbackHost: () => replacement,
        );
        await controller.startPreview();
        final restored = await controller.rollback(
          selected,
          expectedWorking: current,
          confirmed: true,
        );
        final durable = await StudioDatabase.migrate(db, preferences);
        // Exact full record comparison includes unchanged build-history bytes.
        expect(durable.getString(key), intended);
        expect(durable.getString('studio.generationPrevious.v1.p'), previous);
        expect(
          SourceGenerationStore(durable).load('p')!.toJson(),
          selected.project.toJson(),
        );
        expect(records.commits, 1);
        expect(replacement.verifications + replacement.generations, 0);
        expect(oldHost.verifications + oldHost.generations, 0);
        expect(replacement.server, isTrue);

        if (stalePrimary) {
          expect(restored, isFalse);
          expect(primary.getString(key), previous);
          expect(controller.available, isFalse);
          expect(controller.result!.toJson(), current.toJson());
          expect(controller.error, contains('could not be confirmed'));
          expect(controller.error, isNot(contains('PRIVATE')));
          expect(oldHost.server, isTrue);
          expect(replacement.disposed, isFalse);
        } else {
          expect(restored, isTrue);
          expect(controller.result!.toJson(), selected.project.toJson());
          expect(controller.host, same(replacement));
          expect(oldHost.server, isFalse);
        }

        expect(
          await controller.rollback(
            selected,
            expectedWorking: current,
            confirmed: true,
          ),
          isFalse,
        );
        expect(records.commits, 1);
        final afterRepeat = await StudioDatabase.migrate(db, preferences);
        expect(afterRepeat.getString(key), intended);
        expect(
          afterRepeat.getString('studio.generationPrevious.v1.p'),
          previous,
        );
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(oldHost.disposed, isTrue);
        expect(replacement.disposed, isTrue);
      } finally {
        controller?.dispose();
        await db.close();
        await folder.delete(recursive: true);
      }
    });
  }
}
