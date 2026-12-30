// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/ask_controller.dart';
import 'package:asg/controllers/runtime_recovery_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/ask_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_host_native.dart';
import 'package:asg/services/runtime_recovery_native.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'initial_request_live_readiness.dart';
import 'live_model_config.dart';

enum _Launch { refuse, correct, retry, verify }

class _AskClient extends http.BaseClient {
  _AskClient(this.authorize);
  final void Function() authorize;
  final _client = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    authorize();
    expect(request.method, 'POST');
    expect(request.followRedirects, isFalse);
    expect(request.url, Uri.parse('http://127.0.0.1:8765/v1/chat/completions'));
    expect(request.headers['x-asg-chat-context'], 'checkpoint');
    final body = jsonDecode((request as http.Request).body);
    expect(body['model'], liveModelId);
    expect(body['stream'], isTrue);
    expect(body, isNot(contains('max_tokens')));
    expect(body, isNot(contains('max_completion_tokens')));
    final response = await _client.send(request);
    expect(response.headers['x-asg-chat-context'], 'checkpoint');
    expect(response.headers['content-type'], startsWith('text/event-stream'));
    return response;
  }

  @override
  void close() => _client.close();
}

Future<void> _reconnect({bool wrongModel = false}) async {
  const unavailable = '$liveModelId-unavailable';
  const question = 'What is 31 plus 48? Reply with only the number.';
  final root = await Directory.systemTemp.createTemp('asg-ask-reconnect-');
  addTearDown(() => root.delete(recursive: true));
  final previous = LocalModelProvider.admission;
  addTearDown(() => LocalModelProvider.admission = previous);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  var posts = 0;
  String? saved;
  for (final launch in _Launch.values) {
    final db = await databaseFactoryIo.openDatabase('${root.path}/studio.db');
    try {
      final records = await StudioDatabase.migrate(db, prefs);
      final settings = ModelSettingsStore(records);
      final recovery = NativeRuntimeRecovery(() async => root);

      // Manual PATH launches can bind reconnect identity but must never
      // authorize another process, even if the original listener disappears.
      Future<void> remember(String path) async {
        await expectLater(
          recovery.remember(
            RuntimeSetup(modelPath: path),
            liveModelId,
            LoadedRuntimeDevice.mlxMetal,
          ),
          throwsFormatException,
        );
        expect((await recovery.identity(liveModelId))?.setup.modelPath, path);
        expect(await recovery.trusted(liveModelId), isNull);
      }

      final first = launch == _Launch.refuse;
      if (first && !wrongModel) {
        await selectLiveModel(records);
        await remember('${root.path}/other/$liveModelId');
      } else {
        await checkSourceRequestLiveReadiness();
        if (first) {
          await settings.save(const LocalModelConfig(model: unavailable));
        }
      }
      expect(records.getString(ModelSettingsStore.activeKey), isNotNull);
      expect(records.getString(AskStore.key), saved);
      final config = settings.load();
      final correcting = launch == _Launch.correct;
      expect(
        config.model,
        wrongModel && (first || correcting) ? unavailable : liveModelId,
      );
      expect(config.baseUrl, 'http://127.0.0.1:8765/v1');
      final host = NativeRuntimeHost(
        persistent: true,
        supportDirectory: () async => root,
      );
      final connection = RuntimeConnection();
      final monitor = RuntimeRecoveryController(
        host: host,
        settings: settings,
        recovery: recovery,
        connection: connection,
      );
      LocalModelProvider.admission = (
        permits: monitor.permits,
        canDispatch: monitor.canDispatch,
      );
      var explicitRetry = false;
      final ask = AskController(
        AskStore(records),
        createProvider: (config) => LocalModelProvider.chat(
          config,
          client: _AskClient(() {
            posts++;
            if (!explicitRetry || posts != 1) {
              throw StateError('Unexpected Ask replay.');
            }
          }),
        ),
      );
      try {
        await ask.load();
        expect(ask.ready, isTrue);
        monitor.initialize();
        await monitor.check();
        expect(host.ownsProcess, isFalse);
        expect(posts, launch == _Launch.verify ? 1 : 0);
        if (first) {
          expect(monitor.message, contains('Different model'));
          expect(await ask.send(question), isTrue);
          expect(ask.error, contains('Runtime setup'));
          expect(ask.messages.single.content, question);
          expect(posts, 0);
        } else if (correcting) {
          // Reopen the refused question before fixing anything. Retrying
          // the connection must never retry the unanswered turn.
          expect(monitor.message, contains('Different model'));
          expect(monitor.canDispatch(config), isFalse);
          await monitor.retry();
          expect(monitor.message, contains('Different model'));
          expect(monitor.canDispatch(config), isFalse);
          expect(settings.load().model, config.model);
          expect(records.getString(AskStore.key), saved);
          expect(posts, 0);
          if (wrongModel) {
            await selectLiveModel(records);
          } else {
            final health = await connection.check(config);
            expect(health.loadedDevice, LoadedRuntimeDevice.mlxMetal);
            expect(health.model, liveModelId);
            expect(health.idle, isTrue);
            expect(health.modelPath, endsWith('/$liveModelId'));
            expect(health.modelPath, isNot('${root.path}/other/$liveModelId'));
            await remember(health.modelPath!);
          }
          await monitor.check();
          expect(
            monitor.canDispatch(settings.load()),
            isTrue,
            reason: monitor.message,
          );
          if (wrongModel) expect(monitor.canDispatch(config), isFalse);
          expect(ask.canRetryAnswer, isTrue);
          expect(records.getString(AskStore.key), saved);
          expect(posts, 0);
        } else {
          expect(monitor.ready, isTrue, reason: monitor.message);
          expect(monitor.canDispatch(config), isTrue);
          if (wrongModel) {
            expect(monitor.message, contains('Automatic startup is off'));
          }
          if (launch == _Launch.retry) {
            expect(ask.messages.single.content, question);
            expect(ask.canRetryAnswer, isTrue);
            explicitRetry = true;
            expect(await ask.retryAnswer(), isTrue);
            explicitRetry = false;
          }
          expect(ask.error, isNull);
          expect(ask.messages, hasLength(2));
          expect(ask.messages.first.content, question);
          final answer = ask.messages.last;
          expect(answer.modelRequest?.checkpointChat, isTrue);
          expect(answer.modelRequest?.outputTokens, 0);
          expect(answer.modelRequest?.model, liveModelId);
          expect(answer.modelRequest?.responseModel, liveModelId);
          expect(answer.content.trim(), '79');
          expect(posts, 1);
        }
        expect(host.ownsProcess, isFalse);
        if (wrongModel) {
          expect(await recovery.identity(liveModelId), isNull);
          expect(await recovery.identity(unavailable), isNull);
        }
        saved = records.getString(AskStore.key);
        expect(saved, isNotNull);
      } finally {
        ask.dispose();
        monitor.dispose();
        LocalModelProvider.admission = previous;
      }
    } finally {
      await db.close();
    }
  }
}

http.Client _supplied() => MockClient((request) async {
  switch (request.url.path) {
    case '/health':
      return http.Response(
        jsonEncode({
          'status': 'ready',
          'phase': 'idle',
          'backend': 'mlx',
          'device': 'metal',
          'model': liveModelId,
          'model_path': '/fixture/$liveModelId',
          'streaming': true,
        }),
        200,
      );
    case '/v1/models':
      return http.Response(
        jsonEncode({
          'data': [
            {
              'id': liveModelId,
              'asg_request_limits': {
                'schema_version': 1,
                'max_input_tokens': 4096,
                'max_output_tokens': 4096,
                'checkpoint_context_tokens': null,
              },
            },
          ],
        }),
        200,
      );
    case '/v1/chat/completions':
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['model'], liveModelId);
      expect(body['stream'], isTrue);
      return http.Response(
        'data: {"model":"$liveModelId","choices":[{"delta":{"content":"79"}}]}\n\n'
        'data: [DONE]\n\n',
        200,
        headers: {
          'content-type': 'text/event-stream',
          'x-asg-chat-context': 'checkpoint',
        },
      );
    default:
      throw StateError('Unexpected route.');
  }
});

void main() {
  test(
    'Ask reconnect preserves the refused question and waits for explicit retry',
    () => http.runWithClient(_reconnect, _supplied),
    skip: Platform.isWindows,
  );
  test(
    'Ask reconnect refuses the saved model ID until correction without replay',
    () => http.runWithClient(() => _reconnect(wrongModel: true), _supplied),
    skip: Platform.isWindows,
  );
  test(
    'real local Qwen Ask verifies the corrected saved ID without a launch record',
    () => _reconnect(wrongModel: true),
    skip:
        !Platform.isMacOS || !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'real local Qwen Ask verifies the corrected checkpoint after reopen without replay',
    _reconnect,
    skip:
        !Platform.isMacOS || !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
