// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'interaction_persistence_test.dart' show project, initial;

const privateDetail = 'PRIVATE_PROMPT token=secret /private/workspace';

class FailingWorkspaceStore extends ApplicationStore {
  FailingWorkspaceStore(super.records);
  bool failLoad = false, failSave = false;
  @override
  ApplicationSnapshot load(project) {
    if (failLoad) throw StateError(privateDetail);
    return super.load(project);
  }

  @override
  Future<void> save(String id, ApplicationSnapshot state) async {
    if (failSave) throw StateError(privateDetail);
    await super.save(id, state);
  }
}

class FailingWorkspaceEditor extends ApplicationEditor {
  Completer<ApplicationUpdate>? pending;
  @override
  Future<ApplicationUpdate> apply(
    LocalModelConfig config,
    AppDefinition current,
    String instruction, {
    void Function(GenerationEvent)? onProgress,
  }) async {
    if (pending != null) return pending!.future;
    throw const FormatException(privateDetail, privateDetail);
  }
}

class _CancellationRecords implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class _BrokenCancellationProvider implements ModelProvider {
  _BrokenCancellationProvider(this.synchronous);
  final bool synchronous;
  final started = Completer<void>();
  final body = StreamController<String>();
  bool failCancellation = true;
  int cancels = 0;
  @override
  Stream<String> generate(String prompt) {
    started.complete();
    return body.stream;
  }

  @override
  Future<void> cancel() {
    cancels++;
    unawaited(body.close());
    if (!failCancellation) return Future<void>.value();
    if (synchronous) throw StateError('PRIVATE_CANCEL');
    return Future<void>.error(StateError('PRIVATE_CANCEL'));
  }
}

class _CompletedWorkspaceProvider implements ModelResponseIdentityProvider {
  _CompletedWorkspaceProvider({
    required this.synchronous,
    this.failCancellation = true,
  });
  final bool synchronous, failCancellation;
  int cancels = 0;
  @override
  String? completedResponseModel;
  @override
  Stream<String> generate(String prompt) async* {
    yield jsonEncode({'app': initial.toJson(), 'summary': 'Updated safely'});
    completedResponseModel = 'requested-model';
  }

  @override
  Future<void> cancel() {
    cancels++;
    completedResponseModel = null;
    if (!failCancellation) return Future<void>.value();
    if (synchronous) throw StateError('PRIVATE_CANCEL');
    return Future<void>.error(StateError('PRIVATE_CANCEL'));
  }
}

void main() {
  for (final disposing in [false, true]) {
    for (final synchronous in [false, true]) {
      test(
        'workspace cancellation stays private dispose=$disposing sync=$synchronous',
        () async {
          final escaped = <Object>[],
              uncaught = <Object>[],
              setupErrors = <Object>[];
          final done = Completer<void>();
          var disposedAtAction = false,
              preserved = false,
              privateState = false,
              followup = false;
          var lateNotifications = 0;
          Future<void> scenario() async {
            final records = _CancellationRecords();
            final store = ApplicationStore(records);
            await store.save(
              project.id,
              const ApplicationSnapshot(initial, [], 7),
            );
            await ModelSettingsStore(records)
                .save(const LocalModelConfig(model: 'requested-model'));
            final before = Map<String, String>.from(records.values);
            final broken = _BrokenCancellationProvider(synchronous);
            ModelProvider current = broken;
            final editor = ApplicationEditor(
              allowBuiltInEdits: false,
              createProvider: (_) => current,
            );
            final workspace = AppWorkspaceController(
              project,
              openStore: () async => store,
              editor: editor,
            );
            var notifications = 0;
            workspace.addListener(() {
              notifications++;
            });
            try {
              await workspace.load();
              final applying = workspace.apply(
                'Use the selected model to update layout',
              );
              await broken.started.future.timeout(const Duration(seconds: 1));
              broken.body.add('Incomplete JSON');
              await Future<void>.delayed(Duration.zero);
              try {
                if (disposing) {
                  workspace.dispose();
                } else {
                  workspace.cancelGeneration();
                }
              } catch (error) {
                escaped.add(error);
              }
              disposedAtAction = workspace.isDisposed;
              final atAction = notifications;
              await applying.timeout(const Duration(seconds: 1));
              await Future<void>.delayed(Duration.zero);
              lateNotifications = notifications - atAction;
              preserved =
                  records.values.length == before.length &&
                  before.entries.every(
                    (e) => records.values[e.key] == e.value,
                  ) &&
                  workspace.revision == 7 &&
                  workspace.messages.isEmpty;
              privateState =
                  !('${workspace.error} ${jsonEncode(records.values)}')
                      .contains('PRIVATE_CANCEL');
              if (!disposing) {
                current = _CompletedWorkspaceProvider(
                  synchronous: false,
                  failCancellation: false,
                );
                followup =
                    await workspace.apply('Fresh selected-model update') &&
                    workspace.revision == 8 &&
                    workspace.messages.last.modelRequest?.responseModel ==
                        'requested-model';
              }
            } finally {
              broken.failCancellation = false;
              if (!workspace.isDisposed) workspace.dispose();
              await Future<void>.delayed(Duration.zero);
            }
          }

          runZonedGuarded(
            () {
              scenario().then(
                (_) {
                  done.complete();
                },
                onError: (Object error) {
                  setupErrors.add(error);
                  done.complete();
                },
              );
            },
            (error, stack) {
              uncaught.add(error);
            },
          );
          await done.future.timeout(const Duration(seconds: 3));
          expect(setupErrors, isEmpty);
          expect(escaped, isEmpty);
          expect(uncaught, isEmpty);
          expect(preserved, isTrue);
          expect(privateState, isTrue);
          if (disposing) {
            expect(disposedAtAction, isTrue);
            expect(lateNotifications, 0);
          } else {
            expect(followup, isTrue);
          }
        },
      );
    }
  }

  for (final synchronous in [false, true]) {
    test(
      'failed editor cleanup detaches provider and permits a fresh request sync=$synchronous',
      () async {
        final failed = _CompletedWorkspaceProvider(synchronous: synchronous);
        ModelProvider current = failed;
        final editor = ApplicationEditor(
          allowBuiltInEdits: false,
          createProvider: (_) => current,
        );
        const config = LocalModelConfig(model: 'requested-model');
        await expectLater(
          editor.apply(config, initial, 'Fixed public update'),
          throwsStateError,
        );
        final failedCalls = failed.cancels;
        editor.cancel();
        await Future<void>.delayed(Duration.zero);
        expect(
          failed.cancels,
          failedCalls,
          reason: 'Completed cleanup must detach its provider',
        );
        final fresh = _CompletedWorkspaceProvider(
          synchronous: false,
          failCancellation: false,
        );
        current = fresh;
        final result = await editor.apply(
          config,
          initial,
          'Fresh public update',
        );
        expect(result.summary, 'Updated safely');
        expect(result.modelRequest?.responseModel, 'requested-model');
        expect(fresh.cancels, 1);
        editor.cancel();
        await Future<void>.delayed(Duration.zero);
        expect(fresh.cancels, 1);
      },
    );
  }

  Future<FailingWorkspaceStore> store() async {
    SharedPreferences.setMockInitialValues({});
    final result = FailingWorkspaceStore(
      PreferenceRecords(await SharedPreferences.getInstance()),
    );
    await result.save(project.id, const ApplicationSnapshot(initial, [], 7));
    return result;
  }

  void privateError(AppWorkspaceController controller) {
    expect(controller.error, isNotNull);
    for (final marker in ['PRIVATE_PROMPT', 'token=secret', '/private/']) {
      expect(controller.error, isNot(contains(marker)));
    }
  }

  test(
    'open and load failures stay private; retry restores saved state',
    () async {
      final records = await store();
      var failOpen = true;
      final controller = AppWorkspaceController(
        project,
        openStore: () async {
          if (failOpen) throw StateError(privateDetail);
          return records;
        },
      );
      addTearDown(controller.dispose);
      final before = records.records.getString('studio.application.v1.p');
      await controller.load();
      privateError(controller);
      expect(controller.definition, isNull);
      failOpen = false;
      records.failLoad = true;
      await controller.load();
      privateError(controller);
      expect(controller.definition, isNull);
      records.failLoad = false;
      await controller.load();
      expect(controller.error, isNull);
      expect(controller.definition!.title, initial.title);
      expect(controller.revision, 7);
      expect(records.records.getString('studio.application.v1.p'), before);
    },
  );

  test('late disposed open failure cannot publish error', () async {
    final pending = Completer<ApplicationStore>();
    final controller = AppWorkspaceController(
      project,
      openStore: () => pending.future,
    );
    final loading = controller.load();
    controller.dispose();
    pending.completeError(StateError(privateDetail));
    await loading;
    expect(controller.error, isNull);
  });

  test(
    'editor and save failures preserve working state and stay private',
    () async {
      final records = await store();
      final before = records.records.getString('studio.application.v1.p');
      final editor = FailingWorkspaceEditor();
      final controller = AppWorkspaceController(
        project,
        openStore: () async => records,
        editor: editor,
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(await controller.apply('change layout'), false);
      privateError(controller);
      expect(controller.revision, 7);
      expect(controller.messages, isEmpty);
      expect(controller.definition!.title, initial.title);
      expect(records.records.getString('studio.application.v1.p'), before);
      editor.pending = Completer<ApplicationUpdate>()
        ..complete(const ApplicationUpdate(initial, 'Updated'));
      records.failSave = true;
      expect(await controller.apply('change layout'), false);
      privateError(controller);
      expect(controller.revision, 7);
      expect(controller.messages, isEmpty);
      expect(records.records.getString('studio.application.v1.p'), before);
      records.failSave = false;
      expect(await controller.apply('change layout'), true);
      expect(controller.error, isNull);
      expect(controller.revision, 8);
    },
  );

  for (final dispose in [false, true]) {
    test(
      'late edit failure after ${dispose ? 'disposal' : 'cancellation'}',
      () async {
        final records = await store();
        final before = records.records.getString('studio.application.v1.p');
        final editor = FailingWorkspaceEditor()
          ..pending = Completer<ApplicationUpdate>();
        final controller = AppWorkspaceController(
          project,
          openStore: () async => records,
          editor: editor,
        );
        await controller.load();
        final editing = controller.apply('change layout');
        await Future<void>.delayed(Duration.zero);
        if (dispose) {
          controller.dispose();
        } else {
          controller.cancelGeneration();
        }
        editor.pending!.completeError(StateError(privateDetail));
        expect(await editing, false);
        if (dispose) {
          expect(controller.error, isNull);
        } else {
          privateError(controller);
          expect(controller.error, contains('cancelled'));
          controller.dispose();
        }
        expect(controller.revision, 7);
        expect(records.records.getString('studio.application.v1.p'), before);
      },
    );
  }
}
