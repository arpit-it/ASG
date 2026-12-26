// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_runtime_metrics.dart';
import 'package:asg/models/model_test_observation.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/views/model_test_observation_view.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/views/model_runtime_metrics_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const metrics = {
  'finish_reason': 'stop',
  'prompt_tokens': 17,
  'completion_tokens': 2,
  'tokens_per_second': 12.5,
  'peak_memory_gb': 6.25,
  'private_debug': 'never display this',
};
Map<String, Object> response({Object? reported = metrics}) => {
  'choices': [
    {
      'message': {'content': 'Ready'},
      'finish_reason': 'stop',
    },
  ],
  'metrics': ?reported,
};
String event(Object value) => 'data: ${jsonEncode(value)}\n\n';
String streamStart({String reason = 'stop'}) =>
    event({
      'choices': [
        {
          'delta': {'content': 'Ready'},
        },
      ],
    }) +
    event({
      'choices': [
        {'delta': <String, Object>{}, 'finish_reason': reason},
      ],
      'metrics': metrics,
    });

LocalModelProvider completionProvider(
  LocalModelConfig config, {
  required bool streaming,
  required Map<String, Object?> finish,
  String text = 'Ready',
  bool explicitError = false,
  Map<String, Object?> metadata = const {},
}) {
  final endEvent = explicitError ? 'event: error\n' : '';
  final terminal = {
    'error': !streaming && explicitError ? {'message': 'private error'} : null,
    ...metadata,
    'model': config.model,
    'choices': [
      {
        if (streaming)
          'delta': <String, Object>{}
        else
          'message': {'content': text},
        ...finish,
      },
    ],
    'metrics': metrics,
  };
  final content = {
    'error': null,
    'choices': [
      {
        'delta': {'content': text},
        'finish_reason': null,
      },
    ],
  };
  return LocalModelProvider(
    config,
    client: MockClient(
      (_) async => http.Response(
        streaming
            ? '${event(content)}${event(terminal)}${endEvent}data: [DONE]\n\n'
            : jsonEncode(terminal),
        200,
        headers: {
          'content-type': streaming ? 'text/event-stream' : 'application/json',
        },
      ),
    ),
  );
}

void main() {
  for (final streaming in [false, true]) {
    const config = LocalModelConfig(model: 'selected');
    test(
      'non-null errors override a valid stop streaming=$streaming',
      () async {
        for (final error in [false, 0, '', {}, 'private error']) {
          final provider = completionProvider(
            config,
            streaming: streaming,
            finish: {'finish_reason': 'stop'},
            metadata: {'error': error},
          );
          addTearDown(provider.cancel);
          await expectLater(
            provider.generate('test').join(),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                isNot(contains('private')),
              ),
            ),
          );
          expect(provider.completedResponseModel, isNull);
          expect(provider.completedMetrics, isNull);
        }
      },
    );
    test(
      'rejects unsupported completion reasons privately streaming=$streaming',
      () async {
        for (final reason in [
          'content_filter',
          'tool_calls',
          'private-reason',
          'stop ',
          '',
          true,
          {'private': 1},
          0,
        ]) {
          final provider = completionProvider(
            config,
            streaming: streaming,
            finish: {'finish_reason': reason},
            text: 'private response',
          );
          addTearDown(provider.cancel);
          await expectLater(
            provider.generate('private prompt').join(),
            throwsA(
              isA<StateError>()
                  .having(
                    (error) => error is ModelOutputLimitFailure,
                    'truncated',
                    false,
                  )
                  .having(
                    (error) => error.toString(),
                    'message',
                    isNot(contains('private')),
                  ),
            ),
          );
          expect(provider.completedResponseModel, isNull);
          expect(provider.completedMetrics, isNull);
        }
      },
    );

    test(
      'null error preserves legacy, stopped and length outcomes streaming=$streaming',
      () async {
        for (final finish in const <Map<String, Object?>>[
          {},
          {'finish_reason': null},
          {'finish_reason': 'stop'},
          {'finish_reason': 'length'},
        ]) {
          final provider = completionProvider(
            config,
            streaming: streaming,
            finish: finish,
          );
          addTearDown(provider.cancel);
          final result = provider.generate('test').join();
          if (finish['finish_reason'] == 'length') {
            await expectLater(result, throwsA(isA<ModelOutputLimitFailure>()));
            expect(provider.completedResponseModel, isNull);
          } else {
            expect(await result, 'Ready');
            expect(provider.completedResponseModel, config.model);
          }
          expect(
            provider.completedMetrics?.promptTokens,
            finish['finish_reason'] == 'stop' ? 17 : null,
          );
        }
      },
    );
  }

  test('typed metrics omit invalid memory only for live responses', () {
    const reported = ModelRuntimeMetrics(
      promptTokens: 1,
      completionTokens: 2,
      tokensPerSecond: 12.5,
      peakMemoryGb: double.infinity,
    );
    final live = reported.forCompletedResponse(outputLimit: 2);
    expect(live?.tokensPerSecond, 12.5);
    expect(live?.peakMemoryGb, isNull);
    expect(reported.forCompletedResponse(outputLimit: 1), isNull);
    expect(reported.toJson, throwsFormatException);
  });

  test(
    'historical schema preserves legacy and strictly rejects damaged metrics',
    () {
      final legacy = ModelTestObservation(
        jsonFormat: false,
        observedAt: DateTime.utc(2026),
        firstTextMilliseconds: 1,
        completedMilliseconds: 2,
      );
      expect(
        ModelTestObservation.fromJson(legacy.toJson()).runtimeMetrics,
        isNull,
      );
      final saved = {
        ...legacy.toJson(),
        'runtimeMetrics': ModelRuntimeMetrics.parse(
          metrics,
          outputLimit: 256,
        )!.toJson(),
      };
      expect(
        ModelTestObservation.fromJson(saved).runtimeMetrics!.peakMemoryGb,
        6.25,
      );
      final valid = (saved['runtimeMetrics'] as Map).cast<String, Object?>();
      for (final bad in [
        null,
        {},
        {...valid, 'private': 'secret'},
        {...valid, 'completion_tokens': 257},
        {...valid, 'prompt_tokens': true},
        {...valid, 'tokens_per_second': -1},
        {...valid, 'peak_memory_gb': 'secret'},
      ]) {
        expect(
          () => ModelTestObservation.fromJson({
            ...legacy.toJson(),
            'runtimeMetrics': bad,
          }),
          throwsFormatException,
        );
      }
      expect(
        () => const ModelRuntimeMetrics(
          promptTokens: 1,
          completionTokens: 257,
        ).toJson(),
        throwsFormatException,
      );
    },
  );

  for (final historical in [false, true]) {
    testWidgets(
      'zero and missing readings remain distinct historical=$historical',
      (tester) async {
        for (final (speed, peak, speedLabel, peakLabel) in [
          (0.0, null, '0.00 tokens/s', 'unavailable'),
          (null, 0.0, 'unavailable', '0.00 GB'),
          (null, null, 'unavailable', 'unavailable'),
        ]) {
          final reading = ModelRuntimeMetrics(
            promptTokens: 17,
            completionTokens: 2,
            tokensPerSecond: speed,
            peakMemoryGb: peak,
          );
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: ModelRuntimeMetricsView(
                    metrics: historical
                        ? ModelRuntimeMetrics.fromJson(reading.toJson())
                        : reading,
                    historical: historical,
                  ),
                ),
              ),
            ),
          );
          expect(
            find.text('Server-reported generation speed: $speedLabel.'),
            findsOneWidget,
          );
          expect(
            find.text('Server-reported peak memory: $peakLabel.'),
            findsOneWidget,
          );
          expect(find.textContaining('unavailable GB'), findsNothing);
          expect(find.textContaining('unavailable tokens/s'), findsNothing);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets(
    'reopened historical metrics remain explicitly unverified at 320px 2x',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final preset = ModelConnectionPreset.fromJson(
        ModelConnectionPreset(
          name: 'Local',
          config: const LocalModelConfig(),
          testObservation: ModelTestObservation(
            jsonFormat: false,
            observedAt: DateTime.utc(2026),
            firstTextMilliseconds: 1,
            completedMilliseconds: 2,
            runtimeMetrics: ModelRuntimeMetrics.parse(
              metrics,
              outputLimit: 256,
            ),
          ),
        ).toJson(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: ModelTestObservationView(preset: preset),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('12.50 tokens/s'), findsOneWidget);
      expect(
        find.text('Server-reported peak memory: 6.25 GB.'),
        findsOneWidget,
      );
      expect(find.textContaining('process peak memory'), findsNothing);
      expect(find.textContaining('peak MLX allocations'), findsOneWidget);
      expect(
        find.textContaining('total process memory or available headroom'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.text(ModelRuntimeMetrics.historicalGuidance),
      );
      expect(find.text(ModelRuntimeMetrics.historicalGuidance), findsOneWidget);
      expect(find.text(ModelRuntimeMetrics.guidance), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'optional telemetry validates bounded numbers without private fields',
    () {
      final parsed = ModelRuntimeMetrics.parse(metrics, outputLimit: 256)!;
      expect(parsed.promptTokens, 17);
      expect(parsed.completionTokens, 2);
      expect(parsed.tokensPerSecond, 12.5);
      expect(parsed.peakMemoryGb, 6.25);
      for (final bad in [
        null,
        [],
        'secret',
        {...metrics, 'finish_reason': 'length'},
        {...metrics, 'prompt_tokens': 1.5},
        {...metrics, 'prompt_tokens': -1},
        {...metrics, 'completion_tokens': true},
        {...metrics, 'completion_tokens': 257},
      ]) {
        expect(ModelRuntimeMetrics.parse(bad, outputLimit: 256), isNull);
      }
      for (final bad in ['private', double.nan, double.infinity, -1, 1e10]) {
        final parsed = ModelRuntimeMetrics.parse({
          ...metrics,
          'tokens_per_second': bad,
          'peak_memory_gb': bad,
        }, outputLimit: 256)!;
        expect(parsed.tokensPerSecond, isNull);
        expect(parsed.peakMemoryGb, isNull);
      }
    },
  );

  test(
    'JSON text remains usable with absent or malformed optional metrics',
    () async {
      for (final reported in [
        metrics,
        null,
        'private-invalid',
        {...metrics, 'completion_tokens': 999},
      ]) {
        final provider = LocalModelProvider(
          const LocalModelConfig(),
          client: MockClient(
            (_) async =>
                http.Response(jsonEncode(response(reported: reported)), 200),
          ),
        );
        expect(provider.completedMetrics, isNull);
        expect(await provider.generate('test').join(), 'Ready');
        expect(
          provider.completedMetrics?.promptTokens,
          identical(reported, metrics) ? 17 : null,
        );
        await provider.cancel();
        expect(provider.completedMetrics, isNull);
      }
    },
  );

  test(
    'SSE holds telemetry until DONE and discards failures and truncation',
    () async {
      final lateRefusal = event({
        'choices': [
          {'delta': {}, 'finish_reason': 'tool_calls'},
        ],
      });
      for (final end in [
        'data: [DONE]\n\n',
        '',
        event({'error': 'private'}),
        'event: error\ndata: {"error":null}\n\ndata: [DONE]\n\n',
        '${lateRefusal}data: [DONE]\n\n',
        event({
          'choices': [
            {'delta': {}, 'finish_reason': 'length'},
          ],
        }),
      ]) {
        final bytes = StreamController<List<int>>();
        final provider = LocalModelProvider(
          const LocalModelConfig(),
          client: MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              bytes.stream,
              200,
              headers: {'content-type': 'text/event-stream'},
            ),
          ),
        );
        final completed = provider.generate('test').join();
        // Attach the failure assertion before delivering asynchronous errors.
        final checked = end == 'data: [DONE]\n\n'
            ? expectLater(completed, completion('Ready'))
            : expectLater(completed, throwsStateError);
        bytes.add(utf8.encode(streamStart()));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(provider.completedMetrics, isNull);
        bytes.add(utf8.encode(end));
        await bytes.close();
        await checked;
        expect(
          provider.completedMetrics?.completionTokens,
          end == 'data: [DONE]\n\n' ? 2 : null,
        );
        await provider.cancel();
      }
    },
  );

  testWidgets('telemetry and honest guidance remain readable at 320px and 2x', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ModelRuntimeMetricsView(
              metrics: ModelRuntimeMetrics.parse(metrics, outputLimit: 256)!,
            ),
          ),
        ),
      ),
    );
    final guidance = find.text(ModelRuntimeMetrics.guidance);
    await tester.ensureVisible(guidance);
    expect(guidance, findsOneWidget);
    expect(find.textContaining('12.50 tokens/s'), findsOneWidget);
    expect(find.text('Server-reported peak memory: 6.25 GB.'), findsOneWidget);
    expect(find.textContaining('process peak memory'), findsNothing);
    expect(find.textContaining('peak MLX allocations'), findsOneWidget);
    expect(
      find.textContaining('total process memory or available headroom'),
      findsOneWidget,
    );
    expect(find.textContaining('never display'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
