// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/chat_controller.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_request_provenance.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/studio_database.dart';
import 'package:asg/services/studio_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'initial_request_live_readiness.dart';
import 'initial_request_live_readiness_test.dart' show readyLiveMetadataClient;
import 'live_model_config.dart';
import 'planning_conversation_test.dart' show project, checkpointStream;
import 'streaming_model_test.dart' show frame;

Stream<List<int>> _suppliedReply(bool stop, {String? marker}) async* {
  final chunks = switch ((stop, marker)) {
    (true, _) => ['Discard this draft.', 'Late text'],
    (false, null) => ['Which day should ', 'the week start on?'],
    (false, final String value) => ['Recorded ', value],
  };
  for (final text in chunks) {
    yield utf8.encode(
      frame('message', {
        'model': liveModelId,
        'choices': [
          {
            'delta': {'content': text},
          },
        ],
      }),
    );
  }
  yield utf8.encode('data: [DONE]\n\n');
}

// One draft alone could be a JSON fallback. Check the wire even on Stop.
class _DiscussClient extends http.BaseClient {
  _DiscussClient(this.inner, this.question);
  final http.Client inner;
  final String question;
  late String sentPrompt;
  int calls = 0;
  bool streamed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (++calls != 1) throw StateError('Unexpected Discuss replay');
    final body = jsonDecode((request as http.Request).body);
    if (body case {
      'model': liveModelId,
      'stream': true,
      'messages': [{'role': 'user', 'content': final String prompt}],
    }) {
      sentPrompt = prompt;
      expect(prompt.contains(question), isTrue);
      expect(prompt.contains('Discard this draft.'), isFalse);
    } else {
      fail('Unexpected Discuss request.');
    }
    final response = await inner.send(request);
    final type = response.headers['content-type']?.split(';').first;
    streamed = type?.trim().toLowerCase() == 'text/event-stream';
    return response;
  }

  @override
  void close() => inner.close();
}

// A disconnected stream may leave the worker finishing the original request.
Future<void> _waitForFollowUp(
  LocalModelConfig settings,
  http.Client Function()? createClient,
) async {
  final connection = RuntimeConnection(client: createClient?.call());
  final clock = Stopwatch()..start();
  try {
    while (clock.elapsed < const Duration(seconds: 30)) {
      final health = await connection.check(settings);
      if (!health.ready ||
          health.model != liveModelId ||
          health.loadedDevice != LoadedRuntimeDevice.mlxMetal) {
        throw StateError('Cannot verify Discuss worker after Stop.');
      }
      if (health.idle) {
        await checkSourceRequestLiveReadiness(createClient: createClient);
        return;
      }
      if (!health.requestActive) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw StateError('Discuss worker did not return to idle.');
  } finally {
    connection.close();
  }
}

enum _Session { stop, send, verify }

Future<void> _exerciseDiscuss({
  required bool live,
  bool stopFirst = false,
  http.Client Function()? afterStop,
}) async {
  final root = await Directory.systemTemp.createTemp('asg-discuss-');
  addTearDown(() => root.delete(recursive: true));
  final path = '${root.path}/studio.db';
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  var requests = 0;
  const original =
      'Which calendar settings should be configurable for our weekly planner? List five options.';
  const question =
      'Ask one short clarifying question about the start of the week for this weekly planner. Include the word week.';
  late String answer;
  String? history;

  for (final session in [
    if (stopFirst) _Session.stop,
    _Session.send,
    _Session.verify,
  ]) {
    final stop = session == _Session.stop;
    final prompt = stop ? original : question;
    final db = await databaseFactoryIo.openDatabase(path);
    try {
      final records = await StudioDatabase.migrate(db, preferences);
      if (history == null) {
        await selectLiveModel(
          records,
          createMetadataClient: live ? null : readyLiveMetadataClient,
        );
        await StudioStore(records).save([project]);
      }
      final saved = StudioStore(records).load().single;
      expect(saved.id, project.id);
      final key = 'studio.chat.v1.${saved.id}';
      final settings = ModelSettingsStore(records).load();
      expect(settings.model, liveModelId);
      expect(settings.baseUrl == 'http://127.0.0.1:8765/v1', isTrue);
      var allow = false;
      late _DiscussClient client;
      final controller = ChatController(
        saved,
        openStore: () async => ConversationStore(records),
        createProvider: (config) {
          requests++;
          if (!allow) throw StateError('Unexpected Discuss replay');
          allow = false;
          expect(config.model, liveModelId);
          expect(config.baseUrl == settings.baseUrl, isTrue);
          client = _DiscussClient(
            live ? http.Client() : checkpointStream(_suppliedReply(stop)),
            prompt,
          );
          return LocalModelProvider.chat(config, client: client);
        },
      );

      void checkHistory() {
        expect(records.getString(key) == history, isTrue);
        final encoded = jsonEncode(
          controller.messages.map((m) => m.toJson()).toList(),
        );
        expect(encoded == (history ?? '[]'), isTrue);
        expect(controller.draftResponse, isEmpty);
        expect(controller.hasUnsavedResponse, isFalse);
        expect(controller.canSend, isTrue);
      }

      try {
        await controller.load();
        expect(controller.mode, ConversationMode.discuss);
        expect(controller.error, isNull);
        checkHistory();
        if (session != _Session.verify) {
          if (stopFirst && !stop) {
            expect(requests, 1);
            expect(controller.messages.single.content == original, isTrue);
            try {
              await _waitForFollowUp(
                settings,
                live ? null : afterStop ?? readyLiveMetadataClient,
              );
            } catch (_) {
              expect(requests, 1);
              checkHistory();
              rethrow;
            }
          }
          expect(requests, stopFirst && !stop ? 1 : 0);
          final drafts = <String>{};
          controller.addListener(() {
            final draft = controller.draftResponse;
            if (draft.isEmpty || !drafts.add(draft)) return;
            if (stop && drafts.length == 1) controller.cancelGeneration();
          });
          allow = true;
          expect(await controller.send(prompt), isTrue);
          expect(client.calls, 1);
          expect(client.streamed, isTrue);
          expect(controller.error, isNull);
          history = records.getString(key)!;
          checkHistory();
          if (stop) {
            expect(drafts, hasLength(1));
            expect(controller.cancelled, isTrue);
            expect(controller.messages.single.modelRequest, isNull);
            expect(controller.messages.single.role, 'user');
            expect(controller.messages.single.content == original, isTrue);
            continue;
          }
          expect(
            controller.messages.last.modelRequest?.responseModel,
            liveModelId,
          );
          expect(drafts.length, greaterThan(1));
          answer = drafts.last.trim();
          expect(answer.isNotEmpty, isTrue);
          if (!stopFirst) {
            expect(answer.toLowerCase().contains('week'), isTrue);
            expect(answer.contains('?'), isTrue);
          }
          if (!live) expect(answer, 'Which day should the week start on?');
        }
        expect(requests, stopFirst ? 2 : 1);
        expect(controller.messages, hasLength(stopFirst ? 3 : 2));
        if (stopFirst) {
          expect(controller.messages.first.role, 'user');
          expect(controller.messages.first.content == original, isTrue);
        }
        final followUp = controller.messages[stopFirst ? 1 : 0];
        expect(followUp.role, 'user');
        expect(followUp.content == question, isTrue);
        final reply = controller.messages.last;
        expect(reply.role, 'assistant');
        expect(reply.content == answer, isTrue);
        expect(reply.planContext, isNull);
        expect(reply.modelRequest?.checkpointChat, isTrue);
        expect(reply.modelRequest?.model, liveModelId);
        expect(reply.modelRequest?.responseModel, liveModelId);
        expect(reply.modelRequest?.outputTokens, 0);
      } finally {
        controller.dispose();
      }
    } finally {
      await db.close();
    }
  }
  expect(requests, stopFirst ? 2 : 1);
}

Future<void> _exerciseLongDiscuss() async {
  final root = await Directory.systemTemp.createTemp('asg-discuss-long-');
  addTearDown(() => root.delete(recursive: true));
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  const provenance = ModelRequestProvenance(
    model: liveModelId,
    responseModel: liveModelId,
    checkpointChat: true,
    outputTokens: 0,
  );
  final expected = <ChatMessage>[];
  var sends = 0;
  var requests = 0;
  String marker(int turn) => 'W${8200 + turn}';

  // Reopen immediately after Stop, again mid-conversation, then just to read.
  for (final turns in [6, 3, 3, 0]) {
    final db = await databaseFactoryIo.openDatabase('${root.path}/studio.db');
    try {
      final records = await StudioDatabase.migrate(db, preferences);
      if (sends == 0) {
        await selectLiveModel(
          records,
          createMetadataClient: readyLiveMetadataClient,
        );
        await StudioStore(records).save([project]);
      }
      final saved = StudioStore(records).load().single;
      expect(saved.id, project.id);
      late _DiscussClient client;
      final controller = ChatController(
        saved,
        openStore: () async => ConversationStore(records),
        createProvider: (config) {
          if (++requests != sends) {
            throw StateError('Unexpected Discuss replay');
          }
          expect(config.model, liveModelId);
          expect(config.baseUrl, 'http://127.0.0.1:8765/v1');
          client = _DiscussClient(
            checkpointStream(_suppliedReply(sends == 6, marker: marker(sends))),
            expected.last.content,
          );
          return LocalModelProvider.chat(config, client: client);
        },
      );

      void checkHistory() {
        expect(requests, sends);
        expect(controller.mode, ConversationMode.discuss);
        expect(controller.error, isNull);
        expect(controller.draftResponse, isEmpty);
        expect(controller.hasUnsavedResponse, isFalse);
        expect(controller.canSend, isTrue);
        final encoded = jsonEncode(expected);
        expect(jsonEncode(controller.messages), encoded);
        expect(
          records.getString('studio.chat.v1.${saved.id}'),
          expected.isEmpty ? null : encoded,
        );
      }

      try {
        await controller.load();
        checkHistory();
        if (sends == 6) {
          await _waitForFollowUp(
            ModelSettingsStore(records).load(),
            readyLiveMetadataClient,
          );
        }
        final stoppedDrafts = <String>{};
        controller.addListener(() {
          if (sends == 6 && controller.draftResponse.isNotEmpty) {
            stoppedDrafts.add(controller.draftResponse);
            if (!controller.cancelled) controller.cancelGeneration();
          }
        });
        for (var i = 0; i < turns; i++) {
          sends++;
          final question =
              'Question $sends. '
              '${'Keep this weekly planner discussion available. ' * 8}'
              'Record ${marker(sends)}.';
          expected.add(ChatMessage(role: 'user', content: question));
          expect(await controller.send(question), isTrue);
          expect(client.calls, 1);
          expect(client.streamed, isTrue);
          expect(controller.cancelled, sends == 6);
          if (sends == 7) {
            expect(client.sentPrompt, contains('Record ${marker(6)}.'));
          }
          if (sends == 6) {
            expect(stoppedDrafts, {'Discard this draft.'});
          } else {
            expected.add(
              ChatMessage(
                role: 'assistant',
                content: 'Recorded ${marker(sends)}',
                modelRequest: provenance,
              ),
            );
          }
          checkHistory();
          if (sends == 12) {
            expect(client.sentPrompt, isNot(contains(expected.first.content)));
            expect(client.sentPrompt, contains('Recorded ${marker(11)}'));
          }
        }
      } finally {
        controller.dispose();
      }
    } finally {
      await db.close();
    }
  }
  expect(requests, 12);
  expect(expected, hasLength(23));
  expect(
    utf8.encode(expected.map((m) => m.content).join()).length,
    greaterThan(3000),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Discuss streaming fixture survives native database reopen', () {
    return _exerciseDiscuss(live: false);
  });

  test(
    'Discuss keeps all twelve questions and eleven replies across Stop and three native reopens',
    _exerciseLongDiscuss,
  );

  for (final refuse in [false, true]) {
    test(
      'Discuss Stop waits for idle after reopen, inventory refused=$refuse',
      () async {
        final paths = <String>[];
        final run = _exerciseDiscuss(
          live: false,
          stopFirst: true,
          afterStop: () => MockClient((request) async {
            paths.add(request.url.path);
            final client = readyLiveMetadataClient();
            try {
              final response = await client.get(request.url);
              if (paths.length == 1) {
                final health =
                    jsonDecode(response.body) as Map<String, dynamic>;
                health['phase'] = 'writing';
                return http.Response(jsonEncode(health), 200);
              }
              if (refuse && request.url.path == '/v1/models') {
                return http.Response('{"data":[]}', 200);
              }
              return response;
            } finally {
              client.close();
            }
          }),
        );
        if (refuse) {
          await expectLater(run, throwsStateError);
        } else {
          await run;
        }
        expect(paths, ['/health', '/health', '/health', '/v1/models']);
      },
    );
  }

  for (final stop in [false, true]) {
    test(
      stop
          ? 'real local Qwen Discuss stops mid-stream and reopens before a distinct follow-up'
          : 'real local Qwen Discuss streams one project reply and survives native reopen',
      () async {
        final previous = HttpOverrides.current;
        HttpOverrides.global = null;
        try {
          await _exerciseDiscuss(live: true, stopFirst: stop);
        } finally {
          HttpOverrides.global = previous;
        }
      },
      skip: !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
      timeout: Timeout(Duration(minutes: stop ? 7 : 4)),
    );
  }
}
