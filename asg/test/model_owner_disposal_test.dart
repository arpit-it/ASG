// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/models/project.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/record_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class OwnerRecords implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class OwnerClient extends http.BaseClient {
  final body = StreamController<List<int>>();
  final started = Completer<void>();
  void Function()? onClose;
  int closes = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    started.complete();
    return http.StreamedResponse(body.stream, 200);
  }

  @override
  void close() {
    closes++;
    unawaited(body.close());
    final callback = onClose;
    onClose = null;
    callback?.call();
  }
}

void main() {
  for (final workspace in [false, true]) {
    for (final reenter in [false, true]) {
      test(
        '${workspace ? 'Workspace' : 'Chat'} closed-first disposal reentry=$reenter',
        () async {
          final records = OwnerRecords();
          final client = OwnerClient();
          const project = StudioProject(
            id: 'owner-fixture',
            name: 'Fixture',
            description: 'Authored',
            type: 'Flutter',
            platforms: ['Web'],
            location: '',
          );
          final appStore = ApplicationStore(records);
          final chat = workspace
              ? null
              : ChatController(
                  project,
                  openStore: () async => ConversationStore(records),
                  createProvider: (config) =>
                      LocalModelProvider(config, client: client),
                );
          final app = workspace
              ? AppWorkspaceController(
                  project,
                  openStore: () async => appStore,
                  editor: ApplicationEditor(
                    allowBuiltInEdits: false,
                    createProvider: (config) =>
                        LocalModelProvider(config, client: client),
                  ),
                )
              : null;
          bool getClosed() => chat?.isDisposed ?? app!.isDisposed;
          void disposeOwner() {
            if (chat != null) {
              chat.dispose();
            } else {
              app!.dispose();
            }
          }

          if (chat != null) {
            await chat.load();
          } else {
            await app!.load();
          }
          final definition = app?.definition!.toJson();
          final beforeRequest = Map<String, String>.from(records.values);
          final pending =
              chat?.send('Fixed saved question') ??
              app!.apply('Fixed edit instruction');
          await client.started.future.timeout(const Duration(seconds: 2));
          final retained = Map<String, String>.from(records.values);
          final escaped = <Object>[];
          bool? closedAtCallback;
          // Deliberate injected transport callback, not a normal IOClient event.
          client.onClose = () {
            closedAtCallback = getClosed();
            if (reenter) disposeOwner();
          };
          try {
            try {
              disposeOwner();
            } catch (error) {
              escaped.add(error);
            }
            final closesAtReturn = client.closes;
            final result = await pending.timeout(const Duration(seconds: 2));
            expect(getClosed(), true);
            expect(records.values, retained);
            if (workspace) {
              expect(result, false);
              expect(records.values, beforeRequest);
              expect(app!.definition!.toJson(), definition);
              expect(app.messages, isEmpty);
            } else {
              expect(chat!.messages, hasLength(1));
              expect(chat.messages.single.role, 'user');
              expect(chat.messages.single.content, 'Fixed saved question');
            }
            // Request finalization may close the provider again. Only repeat
            // owner disposal after that settlement must introduce no new cleanup.
            final settledCloses = client.closes;
            try {
              disposeOwner();
            } catch (error) {
              escaped.add(error);
            }
            expect(
              {
                'closedAtCallback': closedAtCallback,
                'escaped': escaped
                    .map((error) => error.runtimeType.toString())
                    .toList(),
                'closesAtReturn': closesAtReturn,
                'repeatCloseDelta': client.closes - settledCloses,
              },
              {
                'closedAtCallback': true,
                'escaped': <String>[],
                'closesAtReturn': 1,
                'repeatCloseDelta': 0,
              },
            );
          } finally {
            if (!getClosed()) disposeOwner();
            client.close();
          }
        },
      );
    }
  }
}
