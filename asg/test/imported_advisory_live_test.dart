// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/project_inspector.dart';
import 'package:asg/services/project_metadata_host_native.dart';
import 'package:asg/models/project_source_observation.dart';
import 'package:asg/models/imported_source_context.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/project_source_host_native.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'imported_advisory_test.dart'
    show capturedSource, SuppliedAdvisoryTransportClient;
import 'imported_plan_test.dart' show finding;
import 'initial_request_live_readiness.dart';
import 'live_model_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> exercise({
    required bool live,
    bool mismatched = false,
    bool nativeCapture = false,
  }) async {
    // The operator assigns the exclusive runtime before opting into this test.
    if (live) {
      // The widget binding returns HTTP 400 for every request by default.
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() {
        HttpOverrides.global = previous;
      });
      await checkSourceRequestLiveReadiness(
        timeout: const Duration(seconds: 3),
      );
    }
    final directory = await Directory.systemTemp.createTemp(
      'asg-advisory-live-',
    );
    var preserve = false;
    addTearDown(() async {
      if (!preserve && await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final path = '${directory.path}/records.db';
    var database = await databaseFactoryIo.openDatabase(path);
    ImportedAdvisoryController? active;
    final supplied = SuppliedAdvisoryTransportClient(
      liveModelId,
      'Supplied response for the owned acceptance fixture.',
    );
    final wrong = SuppliedAdvisoryTransportClient(
      'PRIVATE_WRONG_RESPONSE_MODEL',
      'This response must never replace the saved answer.',
    );
    try {
      var records = await StudioDatabase.migrate(database, prefs);
      var inspection = finding();
      var context = capturedSource();
      if (nativeCapture) {
        final createdRoot = await Directory('${directory.path}/source')
            .create();
        final root = Directory(await createdRoot.resolveSymbolicLinks());
        final source = File('${root.path}/lib/main.dart');
        await source.parent.create();
        const text = 'void main() {}\n';
        await source.writeAsString(text);
        await File('${root.path}/pubspec.yaml').writeAsString(
          'name: owned_fixture\nenvironment:\n  sdk: ^3.0.0\ndependencies:\n  flutter:\n    sdk: flutter\n',
        );
        await Directory('${root.path}/web').create();
        final inspector = ProjectInspector(
          host: NativeProjectMetadataHost(
            loadAsset: () => File('tools/project_metadata.py').readAsString(),
          ),
        );
        try {
          inspection = await inspector.inspect(
            root.path,
            python: '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
          );
          expect(inspection.packageName, 'owned_fixture');
          expect(inspection.runners, ['web']);
        } finally {
          await inspector.dispose();
        }
        final request = ProjectSourceReadRequest(
          root: root.path,
          python: '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
          selectedPaths: ['lib/main.dart'],
        );
        final sourceHost = NativeProjectSourceHost();
        try {
          final observation = await sourceHost.inspect(request);
          expect(observation.files.single.text, text);
          context = ImportedSourceContext.capture(
            inspection: inspection,
            requirements: RequirementsBoard(),
            request: request,
            observation: observation,
          );
          expect(await source.readAsString(), text);
          expect(context.sourceVerified, false);
        } finally {
          await sourceHost.dispose();
        }
      }
      await InspectedFolderStore(records).save(inspection.root);
      await ModelSettingsStore(
        records,
      ).save(const LocalModelConfig(model: liveModelId, chatOutputTokens: 512));
      var factories = 0;
      active = ImportedAdvisoryController(
        inspection: inspection,
        context: context,
        store: ImportedAdvisoryStore(records),
        createProvider: (config) {
          factories++;
          expect(config.model, liveModelId);
          expect(config.endpoint, Uri.parse('http://127.0.0.1:8765/v1/'));
          expect(config.chatOutputTokens, 512);
          return live
              ? LiveResponseModelProvider(
                  config,
                  maxTokens: 512,
                  totalTimeout: const Duration(minutes: 2),
                )
              : LocalModelProvider(
                  config,
                  client: mismatched && factories > 1 ? wrong : supplied,
                  maxTokens: 512,
                );
        },
        requestLimit: const Duration(minutes: 2),
      );
      await active.load();
      Future<Map<String, String>> snapshot() async => {
        for (final row in await StoreRef<String, String>(
          'records',
        ).find(database))
          row.key: row.value,
      };
      final beforeDenied = await snapshot();
      await active.ask(
        'Explain this owned fixture.',
        confirm: (_) async => false,
      );
      expect(factories, 0);
      expect(supplied.requests, isEmpty);
      expect(active.saved, isNull);
      expect(await snapshot(), beforeDenied);
      await active.ask(
        'Explain the captured Dart source in two sentences. Do not claim you ran it.',
        confirm: (_) async {
          if (live) {
            await checkSourceRequestLiveReadiness(
              timeout: const Duration(seconds: 3),
            );
          }
          return true;
        },
      );
      expect(active.error, isNull);
      expect(active.cleanupUncertain, isFalse);
      expect(factories, 1);
      final saved = active.saved!;
      expect(saved.model, liveModelId);
      expect(saved.responseModel, liveModelId);
      expect(saved.contextDigest, context.digest);
      expect(saved.answer.trim(), isNotEmpty);
      if (!live) {
        expect(supplied.requests, hasLength(1));
        final request = supplied.requests.single;
        expect(
          request.url,
          Uri.parse('http://127.0.0.1:8765/v1/chat/completions'),
        );
        expect(request.followRedirects, isFalse);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], liveModelId);
        expect(body['max_tokens'], 512);
      }
      final encoded = saved.encode();
      final completedRecords = await snapshot();
      if (mismatched) {
        await active.ask('Reject the wrong model.', confirm: (_) async => true);
        expect(active.error, isNotNull);
        expect(active.error, isNot(contains('PRIVATE_WRONG_RESPONSE_MODEL')));
        expect(active.saved!.encode(), encoded);
        expect(active.unsaved, isNull);
        expect(active.draft, isEmpty);
        expect(wrong.requests, hasLength(1));
        expect(await snapshot(), completedRecords);
      }
      active.dispose();
      active = null;
      await database.close();
      database = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(database, prefs);
      active = ImportedAdvisoryController(
        inspection: inspection,
        context: context,
        store: ImportedAdvisoryStore(records),
        createProvider: (_) => throw StateError('Reopening must not dispatch.'),
      );
      await active.load();
      expect(active.saved!.encode(), encoded);
      expect(await snapshot(), completedRecords);
      expect(factories, mismatched ? 2 : 1);
    } finally {
      preserve = active?.cleanupUncertain ?? false;
      try {
        active?.dispose();
        supplied.close();
        wrong.close();
        await database.close();
      } catch (_) {
        preserve = true;
        rethrow;
      }
    }
  }

  test(
    'original native captured source binds advisory to cold reopened storage',
    () => exercise(live: false, nativeCapture: true),
    skip: !Platform.isMacOS,
  );

  test(
    'native prior advisory survives mismatched response model and cold reopen',
    () => exercise(live: false, mismatched: true),
  );

  for (final mode in ['error', 'stop', 'dispose']) {
    test(
      'native source advisory retains saved answer after readiness $mode',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'asg-advisory-ready-',
        );
        var preserve = false;
        addTearDown(() async {
          if (!preserve && await directory.exists()) {
            await directory.delete(recursive: true);
          }
        });
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final path = '${directory.path}/records.db';
        var database = await databaseFactoryIo.openDatabase(path);
        final supplied = SuppliedAdvisoryTransportClient(
          liveModelId,
          'Saved owned answer.',
        );
        ImportedAdvisoryController? active;
        Completer<bool>? gate;
        Future<void>? pending;
        try {
          var records = await StudioDatabase.migrate(database, prefs);
          await InspectedFolderStore(records).save('/project');
          await ModelSettingsStore(records).save(
            const LocalModelConfig(model: liveModelId, chatOutputTokens: 512),
          );
          final context = capturedSource();
          var factories = 0;
          active = ImportedAdvisoryController(
            inspection: finding(),
            context: context,
            store: ImportedAdvisoryStore(records),
            createProvider: (config) {
              factories++;
              return LocalModelProvider(
                config,
                client: supplied,
                maxTokens: 512,
              );
            },
          );
          await active.load();
          await active.ask('Seed owned answer.', confirm: (_) async => true);
          expect(active.error, isNull);
          final encoded = active.saved!.encode();
          Future<Map<String, String>> snapshot() async => {
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(database))
              row.key: row.value,
          };
          final before = await snapshot();
          gate = Completer<bool>();
          final entered = Completer<void>();
          pending = active.ask(
            'Held readiness question.',
            confirm: (_) {
              entered.complete();
              return gate!.future;
            },
          );
          await entered.future;
          expect(active.confirming, isTrue);
          expect(factories, 1);
          expect(supplied.requests, hasLength(1));
          expect(await snapshot(), before);
          if (mode == 'error') {
            gate.completeError(StateError('PRIVATE_READINESS_CANARY'));
          } else {
            if (mode == 'stop') {
              active.stop();
            } else {
              active.dispose();
            }
            gate.complete(true);
          }
          await pending;
          pending = null;
          expect(active.busy, isFalse);
          if (mode == 'error') expect(active.error, isNotNull);
          if (mode == 'stop') expect(active.error, contains('Stopped'));
          expect(active.saved!.encode(), encoded);
          expect(
            active.error ?? '',
            isNot(contains('PRIVATE_READINESS_CANARY')),
          );
          expect(factories, 1);
          expect(supplied.requests, hasLength(1));
          expect(await snapshot(), before);
          if (!active.isDisposed) active.dispose();
          active = null;
          await database.close();
          database = await databaseFactoryIo.openDatabase(path);
          records = await StudioDatabase.migrate(database, prefs);
          active = ImportedAdvisoryController(
            inspection: finding(),
            context: context,
            store: ImportedAdvisoryStore(records),
            createProvider: (_) =>
                throw StateError('Cold reopen must not dispatch.'),
          );
          await active.load();
          expect(active.saved!.encode(), encoded);
          expect(await snapshot(), before);
          expect(factories, 1);
          expect(supplied.requests, hasLength(1));
        } finally {
          try {
            if (gate != null && !gate.isCompleted) gate.complete(false);
            await pending;
          } finally {
            preserve = active?.cleanupUncertain ?? false;
            try {
              if (active != null && !active.isDisposed) active.dispose();
              supplied.close();
              await database.close();
            } catch (_) {
              preserve = true;
              rethrow;
            }
          }
        }
      },
    );
  }

  test(
    'owned advisory acceptance fixture with supplied transport',
    () => exercise(live: false),
  );
  test(
    'original native captured source binds one live response to reopened storage',
    () => exercise(live: true, nativeCapture: true),
    skip:
        !Platform.isMacOS || !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'owned captured-source advisory binds one live response to reopened storage',
    () => exercise(live: true),
    skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
