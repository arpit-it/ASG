// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/models/generation_event.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class AdmissionRecords implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class AdmissionWorkspace extends AppWorkspaceController {
  AdmissionWorkspace(super.project, {super.openStore, super.editor});
  void Function()? afterThinkingNotification;
  @override
  void update() {
    super.update();
    if (phase == GenerationPhase.thinking) {
      final callback = afterThinkingNotification;
      afterThinkingNotification = null;
      callback?.call();
    }
  }
}

class AdmissionClient extends MockClient {
  AdmissionClient(super.fn);
  int closes = 0;
  @override
  void close() {
    closes++;
    super.close();
  }
}

void main() {
  for (final action in ['normal', 'stop', 'dispose', 'retry']) {
    test(
      'workspace request admission $action preserves ownership and data',
      () async {
        final records = AdmissionRecords();
        final store = ApplicationStore(records);
        final requests = <String>[], clients = <AdmissionClient>[];
        var factories = 0;
        const project = StudioProject(
          id: 'admission',
          name: 'Fixture',
          description: 'Fixed',
          type: 'Flutter',
          platforms: ['Web'],
          location: '',
        );
        final owner = AdmissionWorkspace(
          project,
          openStore: () async => store,
          editor: ApplicationEditor(
            allowBuiltInEdits: false,
            createProvider: (config) {
              factories++;
              // Every request owns a fresh client. A cancelled provider is not reused.
              final client = AdmissionClient((request) async {
                requests.add(request.body);
                return http.Response(
                  jsonEncode({
                    'model': config.model,
                    'choices': [
                      {
                        'message': {
                          'content': jsonEncode({
                            'summary': 'Fixed completed edit',
                            'edits': [
                              {'op': 'setTitle', 'value': 'Changed'},
                            ],
                          }),
                        },
                        'finish_reason': 'stop',
                      },
                    ],
                  }),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              });
              clients.add(client);
              return LocalModelProvider(config, client: client);
            },
          ),
        );
        await owner.load();
        final before = Map<String, String>.from(records.values);
        final original = owner.definition!.toJson();
        var stopped = false;
        if (action == 'stop' || action == 'retry') {
          // Actual listener Stop is legal during notification; it does not dispose
          // the ChangeNotifier or alter a view's ownership.
          owner.addListener(() {
            if (!stopped &&
                owner.busy &&
                owner.phase == GenerationPhase.thinking) {
              stopped = true;
              owner.cancelGeneration();
            }
          });
        } else if (action == 'dispose') {
          // Disposal occurs only after the notification has fully unwound.
          owner.afterThinkingNotification = owner.dispose;
        }
        try {
          final result = await owner.apply('Fixed authored instruction');
          final factoriesAfterFirst = factories,
              requestsAfterFirst = requests.length;
          expect(result, action == 'normal');
          expect(owner.busy, false);
          expect(owner.phase, GenerationPhase.idle);
          expect(owner.pendingInstruction, isNull);
          expect(owner.draftResponse, isEmpty);
          if (action != 'normal') {
            expect(records.values, before);
            expect(owner.definition!.toJson(), original);
            expect(owner.messages, isEmpty);
          }
          if (action == 'retry') {
            expect(await owner.apply('Fresh authored retry'), true);
          }
          if (action == 'normal' || action == 'retry') {
            expect(owner.definition!.title, 'Changed');
            expect(owner.messages.map((message) => message.role), [
              'user',
              'assistant',
            ]);
            expect(owner.messages.last.modelRequest!.model, 'Qwen3.8-27B-4bit');
            expect(
              owner.messages.last.modelRequest!.responseModel,
              'Qwen3.8-27B-4bit',
            );
            expect(store.load(project).definition.title, 'Changed');
          }
          expect(
            {
              'firstFactories': factoriesAfterFirst,
              'firstRequests': requestsAfterFirst,
              'totalFactories': factories,
              'totalRequests': requests.length,
            },
            {
              'firstFactories': action == 'normal' ? 1 : 0,
              'firstRequests': action == 'normal' ? 1 : 0,
              'totalFactories': action == 'normal' || action == 'retry' ? 1 : 0,
              'totalRequests': action == 'normal' || action == 'retry' ? 1 : 0,
            },
          );
          expect(clients.every((client) => client.closes > 0), true);
        } finally {
          if (!owner.isDisposed) owner.dispose();
          for (final client in clients) {
            client.close();
          }
        }
      },
    );
  }
}
