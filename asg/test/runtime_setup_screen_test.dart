// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_download.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/model_download_host.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/views/runtime_setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_settings_save_confirmation_test.dart' show Probe;
import 'runtime_setup_save_confirmation_test.dart' as fixture;

class _ConnectOnlyHost extends fixture.SuppliedHost {
  @override
  bool get supported => false;
}

class _SetupHost extends fixture.ManagedHost implements ModelDownloadHost {
  int downloads = 0, resumes = 0, preparations = 0;
  @override
  ModelDownloadProgress downloadProgress = const ModelDownloadProgress();
  @override
  Stream<ModelDownloadProgress> get downloadEvents => const Stream.empty();

  @override
  Future<String> download(RuntimeSetup setup) async {
    downloads++;
    return fixture.setup.modelPath;
  }

  @override
  Future<String> resumeDownload(RuntimeSetup setup) async {
    resumes++;
    return fixture.setup.modelPath;
  }

  @override
  Future<void> prepare(
    String python, {
    RuntimeBackend backend = RuntimeBackend.auto,
  }) async {
    preparations++;
  }
}

class _SetupConnection extends fixture.SuppliedConnection {
  _SetupConnection(this.host);
  final _SetupHost host;

  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async => host.ownsProcess
      ? super.check(config)
      : const RuntimeHealth(ready: false, detail: 'Offline');
}

void main() {
  for (final popping in [true, false]) {
    testWidgets(
      'managed actions ignore a ${popping ? 'closing' : 'covered'} setup route',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 3000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = fixture.ConditionalRecords();
        final store = RuntimeSetupStore(records);
        await store.save(const RuntimeSetup(repository: 'owner/model'));
        records.writes = 0;
        final host = _SetupHost();
        final setup = RuntimeSetupController(
          store: store,
          modelStore: ModelSettingsStore(records),
          host: host,
          connection: _SetupConnection(host),
        );
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => RuntimeSetupScreen(controller: setup),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await setup.inspect(fixture.setup.modelPath);
        await tester.tap(find.text('Repository'));
        await tester.pumpAndSettle();
        const labels = [
          'Download model & validate',
          'Resume download',
          'Save runtime setup',
          'Prepare runtime helper',
          'Start selected model',
        ];
        final queued = [
          for (final label in labels)
            tester
                .widget<ButtonStyleButton>(
                  find.ancestor(
                    of: find.text(label),
                    matching: find.bySubtype<ButtonStyleButton>(),
                  ),
                )
                .onPressed!,
        ];
        if (popping) {
          navigator.pop();
        } else {
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(builder: (_) => const Scaffold()),
            ),
          );
          await tester.pumpAndSettle();
        }
        for (final action in queued) {
          expect(setup.isDisposed, isFalse);
          action();
          await tester.pump();
        }

        void expectNoActions() {
          expect(host.downloads, 0);
          expect(host.resumes, 0);
          expect(host.preparations, 0);
          expect(host.ownsProcess, isFalse);
          expect(records.writes, 0);
          expect(setup.error, isNull);
        }

        expectNoActions();
        await tester.pumpAndSettle();
        if (popping) {
          expect(setup.isDisposed, isTrue);
          for (final action in queued) {
            action();
          }
          expectNoActions();
          return;
        }
        navigator.pop();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Local files'));
        await tester.pumpAndSettle();
        for (final action in queued.take(2)) {
          action();
          await tester.pump();
        }
        expectNoActions();
        await tester.tap(find.text('Repository'));
        await tester.pumpAndSettle();

        host.downloadProgress = const ModelDownloadProgress(
          phase: DownloadPhase.downloading,
        );
        for (final action in queued.take(2)) {
          action();
          await tester.pump();
        }
        host.downloadProgress = const ModelDownloadProgress();
        host.ownsProcess = true;
        queued.last();
        await tester.pump();
        host.ownsProcess = false;
        expectNoActions();

        await setup.inspect('/supplied/new-selection');
        queued.last();
        await tester.pump();
        expectNoActions();
        await tester.pumpAndSettle();
        for (final label in labels) {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }
        expect(host.downloads, 1);
        expect(host.resumes, 1);
        expect(host.preparations, 1);
        expect(host.ownsProcess, isTrue);
        expect(records.writes, 5);
        expect(setup.error, isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final (field, value) in [
    ('Exact runtime model ID', 'revised'),
    ('Local API base URL', 'http://127.0.0.1:8766/v1'),
  ]) {
    for (final failed in [false, true]) {
      testWidgets('editing $field retires the previous test failed=$failed', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = fixture.ConditionalRecords();
        final settings = ModelSettingsStore(records);
        await settings.save(const LocalModelConfig(model: 'saved'));
        final before = Map.of(records.values);
        records.writes = 0;
        final connection = fixture.SuppliedConnection();
        final probes = [Probe(), Probe()];
        final requests = <LocalModelConfig>[];
        final setup = RuntimeSetupController(
          store: RuntimeSetupStore(records),
          modelStore: settings,
          host: _ConnectOnlyHost(),
          connection: connection,
          createProvider: (config) {
            requests.add(config);
            return probes[requests.length - 1];
          },
        );
        await tester.pumpWidget(
          MaterialApp(home: RuntimeSetupScreen(controller: setup)),
        );
        await tester.pumpAndSettle();
        final input = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == field,
        );
        final testButton = find.text('Test inference');
        final initial = setup.status;
        await tester.enterText(
          input,
          field == 'Exact runtime model ID'
              ? 'original'
              : 'http://127.0.0.1:8767/v1',
        );
        await tester.pump();
        expect(setup.status, initial);
        await tester.tap(testButton);
        await tester.pump();
        if (failed) {
          probes.first.output.addError(StateError('PRIVATE_DETAIL'));
        } else {
          probes.first.output.add('ok');
        }
        unawaited(probes.first.output.close());
        await tester.pumpAndSettle();
        expect(setup.status, contains(failed ? 'test failed' : 'first text'));
        expect(setup.status, isNot(contains('PRIVATE_DETAIL')));
        final checks = connection.checks;
        await tester.enterText(input, value);
        await tester.pump();
        expect(
          find.text(ModelSettingsController.draftChangedGuidance),
          findsOneWidget,
        );
        expect(requests, hasLength(1));
        expect(connection.checks, checks);
        expect(records.writes, 0);
        expect(records.values, before);

        await tester.tap(testButton);
        await tester.pump();
        expect(requests, hasLength(2));
        expect(
          field == 'Exact runtime model ID'
              ? requests.last.model
              : requests.last.baseUrl,
          value,
        );
        await tester.tap(find.text('Stop test'));
        await tester.pumpAndSettle();
        expect(probes.last.cancels, 1);
        expect(setup.status, contains('test stopped'));
        unawaited(probes.last.output.close());
        await tester.tap(find.text('Connect & save'));
        await tester.pumpAndSettle();
        final connected = setup.status;
        expect(connected, contains('Connected.'));
        await tester.enterText(input, 'another draft');
        await tester.pump();
        expect(setup.status, connected);
        expect(records.writes, 1);
        expect(requests, hasLength(2));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  for (final connect in [true, false]) {
    final label = connect ? 'Connect & save' : 'Test inference';
    for (final popping in [true, false]) {
      testWidgets(
        '$label ignores a ${popping ? 'popping' : 'covered'} setup route',
        (tester) async {
          tester.view.physicalSize = const Size(1000, 1600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final records = fixture.ConditionalRecords();
          final settings = ModelSettingsStore(records);
          await settings.save(const LocalModelConfig(model: 'saved'));
          final before = Map.of(records.values);
          records.writes = 0;
          final connection = fixture.SuppliedConnection();
          final host = _ConnectOnlyHost();
          final probe = Probe();
          addTearDown(() => unawaited(probe.output.close()));
          final requests = <String>[];
          final setup = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: settings,
            host: host,
            connection: connection,
            createProvider: (config) {
              requests.add(config.model);
              return probe;
            },
          );
          await tester.pumpWidget(const MaterialApp(home: Scaffold()));
          final navigator = tester.state<NavigatorState>(
            find.byType(Navigator),
          );
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(
                builder: (_) => RuntimeSetupScreen(controller: setup),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(connection.checks, 1);
          await tester.enterText(
            find.byWidgetPredicate(
              (w) =>
                  w is TextField &&
                  w.decoration?.labelText == 'Exact runtime model ID',
            ),
            'draft',
          );
          final button = find.widgetWithText(
            connect ? FilledButton : OutlinedButton,
            label,
          );
          final stale = tester.widget<ButtonStyleButton>(button).onPressed!;
          if (popping) {
            navigator.pop();
          } else {
            unawaited(
              navigator.push<void>(
                MaterialPageRoute(builder: (_) => const Scaffold()),
              ),
            );
            await tester.pumpAndSettle();
          }
          expect(setup.isDisposed, isFalse);
          final checks = connection.checks;
          stale();
          await tester.pump();
          expect(connection.checks, checks);
          expect(records.writes, 0);
          expect(requests, isEmpty);
          expect(probe.calls, 0);
          expect(records.values, before);
          if (!popping) {
            navigator.pop();
            await tester.pumpAndSettle();
            final initialChecks = connection.checks;
            await tester.tap(button);
            await tester.pump();
            if (connect) {
              expect(connection.checks, initialChecks + 1);
              expect(records.writes, 1);
              expect(settings.load().model, 'draft');
              expect(requests, isEmpty);
            } else {
              expect(requests, ['draft']);
              expect(probe.calls, 1);
              await tester.tap(find.text('Stop test'));
              await tester.pumpAndSettle();
              expect(probe.cancels, 1);
              expect(records.values, before);
            }
          }
          await tester.pumpWidget(const SizedBox());
          expect(setup.isDisposed, isTrue);
          expect(host.unexpected, 0);
        },
      );
    }
  }
}
