// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:asg/views/model_download_panel.dart';

import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_download.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/model_download_host.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_host.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _Records implements RecordStorage {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class _Subscription<T> implements StreamSubscription<T> {
  _Subscription(this.inner, this.fail, this.synchronous, this.onCancel);
  final StreamSubscription<T> inner;
  final bool fail, synchronous;
  final void Function() onCancel;
  @override
  Future<void> cancel() {
    onCancel();
    final pending = inner.cancel();
    if (!fail) return pending;
    unawaited(pending);
    if (synchronous) throw StateError('PRIVATE_SUBSCRIPTION');
    return Future<void>.error(StateError('PRIVATE_SUBSCRIPTION'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Stream<T> extends Stream<T> {
  _Stream(this.inner, this.fail, this.synchronous, this.onCancel);
  final Stream<T> inner;
  final bool fail, synchronous;
  final void Function() onCancel;
  @override
  StreamSubscription<T> listen(
    void Function(T)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _Subscription(
    inner.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
    fail,
    synchronous,
    onCancel,
  );
}

class _Host implements RuntimeHost, ModelDownloadHost {
  _Host(this.downloadFailure, this.synchronous);
  final bool downloadFailure, synchronous;
  final lines = StreamController<String>();
  final progress = StreamController<ModelDownloadProgress>();
  int eventCancels = 0, downloadCancels = 0, stops = 0;
  @override
  bool get supported => false;
  @override
  bool get ownsProcess => false;
  @override
  bool get loading => false;
  @override
  bool get working => false;
  @override
  Stream<String> get events => _Stream(
    lines.stream,
    !downloadFailure,
    synchronous,
    () => eventCancels++,
  );
  @override
  Stream<ModelDownloadProgress> get downloadEvents => _Stream(
    progress.stream,
    downloadFailure,
    synchronous,
    () => downloadCancels++,
  );
  @override
  ModelDownloadProgress get downloadProgress =>
      const ModelDownloadProgress(phase: DownloadPhase.downloading);
  @override
  Future<void> pauseDownload() {
    if (synchronous) throw StateError('PRIVATE_PAUSE');
    return Future<void>.error(StateError('PRIVATE_PAUSE'));
  }

  @override
  Future<void> stopDownload() {
    stops++;
    if (synchronous) throw StateError('PRIVATE_TRANSFER_STOP');
    return Future<void>.error(StateError('PRIVATE_TRANSFER_STOP'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Connection extends RuntimeConnection {
  int closes = 0;
  final health = Completer<RuntimeHealth>();
  @override
  Future<RuntimeHealth> check(LocalModelConfig config) => health.future;
  @override
  void close() {
    closes++;
  }
}

class _Provider implements ModelProvider {
  final started = Completer<void>();
  final body = StreamController<String>();
  int cancels = 0;
  @override
  Stream<String> generate(String prompt) {
    started.complete();
    return body.stream;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    unawaited(body.close());
  }
}

void main() {
  for (final pause in [false, true]) {
    for (final synchronous in [false, true]) {
      testWidgets(
        'download control failure stays private pause=$pause sync=$synchronous',
        (tester) async {
          final records = _Records();
          final host = _Host(false, synchronous);
          final connection = _Connection();
          final controller = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: ModelSettingsStore(records),
            host: host,
            connection: connection,
          );
          final before = Map<String, String>.from(records.values);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ModelDownloadPanel(
                  progress: host.downloadProgress,
                  busy: true,
                  onPause: controller.pauseDownload,
                  onResume: () {},
                  onStop: controller.stopDownload,
                ),
              ),
            ),
          );
          await tester.tap(
            find.text(pause ? 'Pause download' : 'Stop download'),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(controller.error, contains('Check the transfer status'));
          expect(controller.error, isNot(contains('PRIVATE')));
          expect(host.downloadProgress.phase, DownloadPhase.downloading);
          expect(records.values, before);
          controller.dispose();
          await tester.pump();
          final stopped = host.stops;
          await controller.stopDownload();
          await controller.pauseDownload();
          expect(host.stops, stopped);
          expect(controller.isDisposed, isTrue);
          expect(connection.closes, 1);
        },
      );
    }
  }

  for (final downloadFailure in [false, true]) {
    for (final synchronous in [false, true]) {
      test(
        'disposal isolates transfer/subscription faults download=$downloadFailure sync=$synchronous',
        () async {
          final uncaught = <Object>[], scenarioErrors = <Object>[];
          final done = Completer<void>();
          Future<void> scenario() async {
            final records = _Records();
            final host = _Host(downloadFailure, synchronous);
            final connection = _Connection();
            final provider = _Provider();
            final controller = RuntimeSetupController(
              store: RuntimeSetupStore(records),
              modelStore: ModelSettingsStore(records),
              host: host,
              connection: connection,
              createProvider: (_) => provider,
            );
            controller.initialize();
            var notifications = 0;
            controller.addListener(() => notifications++);
            final testRequest = controller.test(const LocalModelConfig());
            await provider.started.future.timeout(const Duration(seconds: 1));
            final before = Map<String, String>.from(records.values);
            controller.dispose();
            final atDispose = notifications;
            connection.health.complete(
              const RuntimeHealth(ready: false, detail: 'late health'),
            );
            host.lines.add('late private runtime line');
            host.progress.add(const ModelDownloadProgress());
            await testRequest.timeout(const Duration(seconds: 1));
            await Future<void>.delayed(Duration.zero);
            expect(controller.isDisposed, isTrue);
            expect(host.stops, 1);
            expect(host.eventCancels, 1);
            expect(host.downloadCancels, 1);
            expect(provider.cancels, 1);
            expect(connection.closes, 1);
            expect(notifications, atDispose);
            expect(records.values, before);
            expect('${controller.error}', isNot(contains('PRIVATE')));
            await host.lines.close();
            await host.progress.close();
          }

          runZonedGuarded(() {
            scenario().then(
              (_) => done.complete(),
              onError: (Object error) {
                scenarioErrors.add(error);
                done.complete();
              },
            );
          }, (error, stack) => uncaught.add(error));
          await done.future.timeout(const Duration(seconds: 3));
          expect(scenarioErrors, isEmpty);
          expect(uncaught, isEmpty);
        },
      );
    }
  }
}
