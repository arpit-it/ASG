// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/controllers/runtime_recovery_controller.dart';
import 'package:asg/controllers/runtime_setup_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_download.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/managed_runtime_service.dart';
import 'package:asg/services/model_download_host.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_recovery.dart';
import 'package:asg/services/runtime_setup_store.dart';
import 'package:asg/views/runtime_setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'model_settings_save_confirmation_test.dart' show Probe;
import 'runtime_setup_save_confirmation_test.dart' as fixture;
import 'studio_home_test.dart' show verifyRetryRoute;

class _IdentityProbe extends Probe implements ModelResponseIdentityProvider {
  _IdentityProbe(this.completedResponseModel);

  @override
  final String? completedResponseModel;
}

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

class _RetryHost extends _SetupHost implements ManagedRuntimeService {
  @override
  bool get serviceLoading => false;
  @override
  Object? get serviceIdentity => null;
}

class _UnusedRecovery extends Fake implements RuntimeRecovery {}

class _RetryController extends RuntimeRecoveryController {
  _RetryController(_RetryHost host, ModelSettingsStore settings)
    : super(
        host: host,
        settings: settings,
        recovery: _UnusedRecovery(),
        connection: _SetupConnection(host),
      ) {
    phase = RecoveryPhase.error;
    message = 'Runtime startup timed out.';
  }

  int retries = 0;

  @override
  Future<void> retry() async {
    retries++;
    phase = RecoveryPhase.ready;
    update();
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

class _SelectionHost extends _SetupHost {
  final records = fixture.ConditionalRecords();
  final discoveries = <String>[];

  @override
  Future<Never> discover(String python) async {
    discoveries.add(python);
    throw StateError('Mock offline inspection');
  }

  int folders = 0, interpreters = 0;
  bool failScan = false;
  Completer<String?>? pending;

  @override
  Future<List<ModelCandidate>> scan(String path) {
    scans++;
    if (failScan) throw StateError('PRIVATE_SCAN $path');
    return super.scan(path);
  }

  @override
  Future<String?> chooseDirectory() {
    folders++;
    return pending?.future ?? Future.value('/picked/folder');
  }

  @override
  Future<String?> choosePython() {
    interpreters++;
    return pending?.future ?? Future.value('/picked/python');
  }
}

Future<RuntimeSetupController> _showSelection(
  WidgetTester t,
  _SelectionHost host,
) async {
  t.view.physicalSize = const Size(1000, 3000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final store = RuntimeSetupStore(host.records);
  await store.save(
    const RuntimeSetup(modelPath: '/local', repository: 'owner/model'),
  );
  host.records.writes = 0;
  final setup = RuntimeSetupController(
    store: store,
    modelStore: ModelSettingsStore(host.records),
    host: host,
    connection: _SetupConnection(host),
  );
  await t.pumpWidget(const MaterialApp(home: Scaffold()));
  final navigator = t.state<NavigatorState>(find.byType(Navigator));
  unawaited(
    navigator.push<void>(
      MaterialPageRoute(builder: (_) => RuntimeSetupScreen(controller: setup)),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text('Find local models'));
  await t.pumpAndSettle();
  expect(setup.selected?.path, '/local');
  return setup;
}

VoidCallback _scanAction(
  WidgetTester t, [
  String label = 'Find local models',
]) => t
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!;

VoidCallback _picker(WidgetTester t, String tooltip) => t
    .widget<IconButton>(
      find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip),
    )
    .onPressed!;

void main() {
  for (final closing in [false, true]) {
    testWidgets(
      'Setup Retry connection ignores a ${closing ? 'closing' : 'covered'} route',
      (tester) async {
        final host = _RetryHost();
        final records = fixture.ConditionalRecords();
        final settings = ModelSettingsStore(records);
        final recovery = _RetryController(host, settings);
        final setup = RuntimeSetupController(
          store: RuntimeSetupStore(records),
          modelStore: settings,
          host: host,
          connection: _SetupConnection(host),
        );
        await verifyRetryRoute(
          tester,
          screen: RuntimeSetupScreen(controller: setup),
          closing: closing,
          recovery: recovery,
          retries: () => recovery.retries,
        );
        expect(host.unexpected, 0);
      },
    );
  }

  for (final reported in ['saved', null, 'PRIVATE_OTHER_MODEL']) {
    testWidgets('Test inference shows only returned identity for $reported', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = fixture.ConditionalRecords();
      final settings = ModelSettingsStore(records);
      await settings.save(const LocalModelConfig(model: 'saved'));
      final before = Map.of(records.values);
      records.writes = 0;
      final probe = _IdentityProbe(reported);
      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: settings,
        host: _ConnectOnlyHost(),
        connection: fixture.SuppliedConnection(),
        createProvider: (_) => probe,
      );
      await tester.pumpWidget(
        MaterialApp(home: RuntimeSetupScreen(controller: setup)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test inference'));
      await tester.pump();
      probe.output.add('PRIVATE_ANSWER');
      unawaited(probe.output.close());
      await tester.pumpAndSettle();
      expect(probe.calls, 1);
      await tester.scrollUntilVisible(
        find.text(setup.status),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(setup.status), findsOneWidget);
      expect(setup.status, isNot(contains('PRIVATE')));
      if (reported == 'PRIVATE_OTHER_MODEL') {
        expect(setup.status, contains('different model ID'));
        expect(setup.status, isNot(contains('completed the connection test')));
      } else {
        expect(setup.status, contains('Requested model ID: saved.'));
        expect(
          setup.status,
          contains(
            reported == null
                ? 'Response model ID unavailable.'
                : 'Server-reported model ID: saved.',
          ),
        );
      }
      await tester.enterText(
        find.widgetWithText(TextField, 'Exact runtime model ID'),
        'edited',
      );
      await tester.pump();
      expect(setup.status, ModelSettingsController.draftChangedGuidance);
      expect(records.values, before);
      expect(records.writes, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('MLX guidance distinguishes model IDs from compatibility', (
    t,
  ) async {
    final host = _SelectionHost();
    await _showSelection(t, host);
    final help = find.textContaining('mlx-lm');
    expect(help, findsOneWidget);
    final text = t.widget<Text>(help).data!;
    expect(text, contains('compatible 4-bit Qwen checkpoints'));
    expect(text, contains('Apple Silicon'));
    expect(text, isNot(contains('Qwen3.5')));
    expect(host.preparations, 0);
    expect(host.downloads, 0);
  });

  for (final field in [
    'Model folder / local repository',
    'Python executable',
    'Download parent folder',
  ]) {
    for (final change in ['edit', 'reverted', 'source']) {
      testWidgets('queued picker for $field expires after $change', (t) async {
        final host = _SelectionHost();
        await _showSelection(t, host);
        final remote = field == 'Download parent folder';
        final python = field == 'Python executable';
        final tooltip = python ? 'Choose Python executable' : 'Choose folder';
        Future<void> pane(String label) async {
          await t.tap(find.text(label));
          await t.pumpAndSettle();
        }

        if (remote) await pane('Repository');
        final input = t
            .widget<TextField>(find.widgetWithText(TextField, field))
            .controller!;
        final old = _picker(t, tooltip);
        if (change == 'source') {
          await pane(remote ? 'Local files' : 'Repository');
          await pane(remote ? 'Repository' : 'Local files');
        } else {
          final original = input.text;
          input.text = '/replacement';
          if (change == 'reverted') input.text = original;
        }
        final expected = input.text;
        old();
        await t.pumpAndSettle();
        expect((host.folders, host.interpreters), (0, 0));
        expect(input.text, expected);
        final current = _picker(t, tooltip);
        input.selection = const TextSelection.collapsed(offset: 0);
        current();
        await t.pumpAndSettle();
        expect(input.text, python ? '/picked/python' : '/picked/folder');
        expect(host.records.writes, 0);
      });
    }
  }

  for (final label in ['Save runtime setup', 'Inspect capabilities']) {
    final saving = label == 'Save runtime setup';
    for (final change in [
      'Python executable',
      'reverted',
      'backend',
      if (saving) ...[
        'Model folder / local repository',
        'Model repository',
        'Revision / branch',
        'Download parent folder',
      ],
    ]) {
      testWidgets('queued setup $label expires after $change', (t) async {
        final host = _SelectionHost();
        final setup = await _showSelection(t, host);
        if ([
          'Model repository',
          'Revision / branch',
          'Download parent folder',
        ].contains(change)) {
          await t.tap(find.text('Repository'));
          await t.pumpAndSettle();
        }
        final old = _scanAction(t, label);
        final field = ['backend', 'reverted'].contains(change)
            ? 'Python executable'
            : change;
        final input = t
            .widget<TextField>(
              find.byWidgetPredicate(
                (w) => w is TextField && w.decoration?.labelText == field,
              ),
            )
            .controller!;
        if (change == 'backend') {
          await t.tap(find.byType(DropdownButtonFormField<RuntimeBackend>));
          await t.pumpAndSettle();
          await t.tap(find.text(RuntimeBackend.torch.label).last);
          await t.pumpAndSettle();
        } else {
          final original = input.text;
          input.text = change == 'Model repository'
              ? 'owner/replaced'
              : 'replacement';
          if (change == 'reverted') input.text = original;
        }
        old();
        await t.pumpAndSettle();
        expect(host.records.writes, 0);
        expect(host.discoveries, isEmpty);
        expect(setup.error, isNull);
        final current = _scanAction(t, label);
        input.selection = const TextSelection.collapsed(offset: 0);
        current();
        await t.pumpAndSettle();
        expect(host.records.writes, saving ? 1 : 0);
        expect(
          host.discoveries,
          saving ? isEmpty : [RuntimeSetup.pythonExecutable(input.text)],
        );
      });
    }
  }

  for (final change in ['folder', 'reverted', 'source']) {
    testWidgets('queued local scan expires after $change', (t) async {
      final host = _SelectionHost();
      final setup = await _showSelection(t, host);
      final old = _scanAction(t);
      final folder = t
          .widget<TextField>(
            find.byWidgetPredicate(
              (w) =>
                  w is TextField &&
                  w.decoration?.labelText == 'Model folder / local repository',
            ),
          )
          .controller!;
      if (change == 'source') {
        await t.tap(find.text('Repository'));
        await t.pumpAndSettle();
        await t.tap(find.text('Local files'));
        await t.pumpAndSettle();
      } else {
        final original = folder.text;
        folder.text = '/replacement';
        if (change == 'reverted') folder.text = original;
      }
      final selected = setup.selected;
      old();
      await t.pumpAndSettle();
      expect(host.scans, 1);
      expect(setup.selected, same(selected));
      final current = _scanAction(t);
      folder.selection = const TextSelection.collapsed(offset: 0);
      current();
      await t.pumpAndSettle();
      expect(host.scans, 2);
      expect(setup.selected?.path, folder.text);
    });
  }

  for (final label in ['Prepare runtime helper', 'Start selected model']) {
    for (final edit in ['python', 'reverted', 'backend']) {
      testWidgets('queued runtime $label expires after $edit', (t) async {
        final host = _SelectionHost();
        final setup = await _showSelection(t, host);
        await setup.inspect(fixture.setup.modelPath);
        await t.pumpAndSettle();
        final input = t
            .widget<TextField>(
              find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.labelText == 'Python executable',
              ),
            )
            .controller!;
        final old = _scanAction(t, label);
        if (edit == 'backend') {
          await t.tap(find.byType(DropdownButtonFormField<RuntimeBackend>));
          await t.pumpAndSettle();
          await t.tap(find.text(RuntimeBackend.torch.label).last);
          await t.pumpAndSettle();
        } else {
          final original = input.text;
          input.text = '/new/python';
          if (edit == 'reverted') input.text = original;
        }
        old();
        await t.pumpAndSettle();
        expect(host.preparations, 0);
        expect(host.ownsProcess, isFalse);
        final current = _scanAction(t, label);
        input.selection = const TextSelection.collapsed(offset: 0);
        current();
        await t.pumpAndSettle();
        expect(host.preparations, label.startsWith('Prepare') ? 1 : 0);
        expect(host.ownsProcess, label.startsWith('Start'));
      });
    }
  }

  for (final change in ['retry', 'draft', 'source', 'route']) {
    testWidgets('Retry folder scan respects $change', (t) async {
      final host = _SelectionHost();
      final setup = await _showSelection(t, host);
      final original = setup.selected;
      const label = 'Retry folder scan';
      final retry = find.text(label);
      expect(retry, findsNothing);
      await t.tap(find.text('Repository'));
      await t.pumpAndSettle();
      host.failScan = true;
      await t.tap(find.text('Download model & validate'));
      await t.pumpAndSettle();
      expect(setup.selected, same(original));
      expect(find.textContaining('PRIVATE'), findsNothing);
      expect(find.textContaining(fixture.setup.modelPath), findsNothing);
      expect(retry, findsOneWidget);
      final saved = _scanAction(t, label);
      host.failScan = false;

      if (change == 'retry') {
        await t.ensureVisible(retry);
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(setup.selected?.path, fixture.setup.modelPath);
        expect(setup.error, isNull);
      } else if (change == 'draft') {
        final revision = t
            .widget<TextField>(
              find.widgetWithText(TextField, 'Revision / branch'),
            )
            .controller!;
        final previous = revision.text;
        revision.text = 'changed';
        revision.text = previous;
      } else if (change == 'source') {
        for (final source in ['Local files', 'Repository']) {
          await t.tap(find.text(source));
          await t.pumpAndSettle();
        }
      } else {
        final navigator = t.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(builder: (_) => const Scaffold()),
          ),
        );
        await t.pumpAndSettle();
        saved();
        await t.pump();
        expect(host.scans, 2);
        await t.pumpWidget(const SizedBox());
      }
      saved();
      await t.pumpAndSettle();
      expect(retry, findsNothing);
      expect(host.scans, change == 'retry' ? 3 : 2);
      if (change != 'retry') expect(setup.selected, same(original));
      expect((host.downloads, host.resumes, host.records.writes), (1, 0, 1));
      expect(host.ownsProcess, isFalse);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a folder picker preserves a distinct trailing space', (t) async {
    final host = _SelectionHost();
    final setup = await _showSelection(t, host);
    host.pending = Completer<String?>();
    _picker(t, 'Choose folder')();
    host.pending!.complete('/local ');
    await t.pumpAndSettle();
    expect(setup.selected, isNull);
    expect(setup.candidates, isEmpty);

    await t.tap(find.text('Find local models'));
    await t.pumpAndSettle();
    expect(setup.selected?.path, '/local ');
    expect(host.records.writes, 0);
    expect(host.ownsProcess, isFalse);
  });

  for (final closing in [true, false]) {
    for (final pending in [true, false]) {
      testWidgets(
        'setup ${closing ? 'closing' : 'covered'} ignores ${pending ? 'late picker results' : 'queued scan and pickers'}',
        (t) async {
          final host = _SelectionHost();
          final setup = await _showSelection(t, host);
          final selected = setup.selected!;
          final scan = _scanAction(t);
          final folder = _picker(t, 'Choose folder');
          final python = _picker(t, 'Choose Python executable');
          final input = t
              .widget<TextField>(
                find.widgetWithText(TextField, 'Python executable'),
              )
              .controller!;
          final original = input.text;
          if (pending) {
            host.pending = Completer<String?>();
            folder();
            python();
            await t.pump();
          }
          final navigator = t.state<NavigatorState>(find.byType(Navigator));
          if (closing) {
            navigator.pop();
          } else {
            unawaited(
              navigator.push<void>(
                MaterialPageRoute(builder: (_) => const Scaffold()),
              ),
            );
            await t.pumpAndSettle();
          }
          expect(setup.isDisposed, isFalse);
          if (pending) {
            host.pending!.complete('/obsolete');
            host.pending = null;
          } else {
            scan();
            await t.pump();
            folder();
            python();
          }
          await t.pump();
          expect((
            host.scans,
            host.folders,
            host.interpreters,
          ), pending ? (1, 1, 1) : (1, 0, 0));
          expect(setup.selected, same(selected));
          expect(input.text, original);
          expect(host.records.writes, 0);
          if (!closing) {
            navigator.pop();
            await t.pumpAndSettle();
            await t.tap(find.byTooltip('Choose folder'));
            await t.pumpAndSettle();
            expect(setup.selected, isNull);
            await t.tap(find.byTooltip('Choose Python executable'));
            await t.pumpAndSettle();
            expect(input.text, '/picked/python');
            await t.tap(find.text('Find local models'));
            await t.pumpAndSettle();
            expect(setup.selected?.path, '/picked/folder');
            expect(host.scans, 2);
          }
          await t.pumpWidget(const SizedBox());
          scan();
          folder();
          python();
          expect(host.records.writes, 0);
        },
      );
    }
  }

  for (final failed in [false, true]) {
    testWidgets('source round trip retires the Python picker failed=$failed', (
      t,
    ) async {
      final host = _SelectionHost()..pending = Completer<String?>();
      final setup = await _showSelection(t, host);
      final picker = find.byTooltip('Choose Python executable');
      final input = t
          .widget<TextField>(
            find.widgetWithText(TextField, 'Python executable'),
          )
          .controller!;
      final original = input.text;
      await t.tap(picker);
      await t.pump();
      expect(host.interpreters, 1);
      for (final source in ['Repository', 'Local files']) {
        await t.tap(find.text(source));
        await t.pumpAndSettle();
      }
      if (failed) {
        host.pending!.completeError(StateError('obsolete'));
      } else {
        host.pending!.complete('/obsolete');
      }
      host.pending = null;
      await t.pumpAndSettle();
      expect(input.text, original);
      expect(setup.error, isNull);
      await t.tap(picker);
      await t.pumpAndSettle();
      expect(host.interpreters, 2);
      expect(input.text, '/picked/python');
      expect(host.records.writes, 0);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'hidden local scan and pickers preserve a repository checkpoint',
    (t) async {
      final host = _SelectionHost();
      final setup = await _showSelection(t, host);
      final scan = _scanAction(t);
      final localFolder = _picker(t, 'Choose folder');
      final localPython = _picker(t, 'Choose Python executable');
      host.pending = Completer<String?>();
      localPython();
      await t.pump();
      await t.tap(find.text('Repository'));
      await t.pumpAndSettle();
      host.pending!.complete('/obsolete');
      host.pending = null;
      await t.pumpAndSettle();
      expect(find.text('/obsolete'), findsNothing);
      await t.tap(find.text('Download model & validate'));
      await t.pumpAndSettle();
      final selected = setup.selected!;
      expect(selected.path, fixture.setup.modelPath);
      final destination = _picker(t, 'Choose folder');
      scan();
      await t.pump();
      localFolder();
      localPython();
      await t.pumpAndSettle();
      expect((host.scans, host.folders, host.interpreters), (2, 0, 1));
      expect(setup.selected, same(selected));
      await t.tap(find.byTooltip('Choose folder'));
      await t.pumpAndSettle();
      expect(find.text('/picked/folder'), findsOneWidget);
      await t.tap(find.byTooltip('Choose Python executable'));
      await t.pumpAndSettle();
      expect(find.text('/picked/python'), findsOneWidget);
      await t.tap(find.text('Local files'));
      await t.pumpAndSettle();
      destination();
      await t.pumpAndSettle();
      expect((host.folders, host.interpreters), (1, 2));
      expect(setup.selected, same(selected));
      expect(host.records.writes, 1);
      await t.pumpWidget(const SizedBox());
    },
  );

  for (final label in ['Download model & validate', 'Resume download']) {
    for (final change in [
      'Model repository',
      'Revision / branch',
      'Download parent folder',
      'Python executable',
      'reverted edit',
      'source round trip',
    ]) {
      testWidgets('$label rejects a replaced target after $change', (t) async {
        final host = _SelectionHost();
        final setup = await _showSelection(t, host);
        Future<void> pane(String name) async {
          await t.tap(find.text(name));
          await t.pumpAndSettle();
        }

        await pane('Repository');
        VoidCallback action() => t
            .widget<ButtonStyleButton>(
              find.ancestor(
                of: find.text(label),
                matching: find.bySubtype<ButtonStyleButton>(),
              ),
            )
            .onPressed!;
        TextEditingController input(String name) => t
            .widget<TextField>(
              find.byWidgetPredicate(
                (w) => w is TextField && w.decoration?.labelText == name,
              ),
            )
            .controller!;
        if (change == 'Download parent folder') {
          input(change).text = '/picked/folder';
          await t.pumpAndSettle();
        }
        final before = Map.of(host.records.values);
        final old = action();
        if (change == 'source round trip') {
          await pane('Local files');
          await pane('Repository');
        } else if (change == 'reverted edit') {
          final revision = input('Revision / branch');
          final original = revision.text;
          revision.text = 'other';
          revision.text = original;
        } else {
          input(change).text = switch (change) {
            'Model repository' => 'another/model',
            'Revision / branch' => 'a' * 40,
            'Download parent folder' => '/picked/folder ',
            _ => '/picked/python ',
          };
        }
        await t.pumpAndSettle();
        old();
        await t.pumpAndSettle();
        expect((host.downloads, host.resumes, host.records.writes), (0, 0, 0));
        expect(host.records.values, before);
        expect(setup.error, isNull);

        final current = action();
        final repo = input('Model repository');
        repo.selection = const TextSelection.collapsed(offset: 1);
        await t.pumpAndSettle();
        current();
        await t.pumpAndSettle();
        final resume = label == 'Resume download';
        expect((host.downloads, host.resumes), resume ? (0, 1) : (1, 0));
        expect(host.records.writes, 1);
        expect(setup.setup.repository, repo.text);
        expect(setup.setup.revision, input('Revision / branch').text);
        expect(
          setup.setup.downloadParent,
          input('Download parent folder').text,
        );
        expect(setup.setup.python, input('Python executable').text);
        expect(setup.error, isNull);
        await t.pumpWidget(const SizedBox());
      });
    }
  }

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
    ('Exact runtime model ID', ' 模型 🚀 '),
    ('Local API base URL', 'http://127.0.0.1:8766/v1'),
  ]) {
    for (final connect in [true, false]) {
      final label = connect ? 'Connect & save' : 'Test inference';
      for (final revert in [false, true]) {
        testWidgets('queued $label ignores edits to $field revert=$revert', (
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
          final probe = Probe();
          addTearDown(() => unawaited(probe.output.close()));
          final requests = <LocalModelConfig>[];
          final setup = RuntimeSetupController(
            store: RuntimeSetupStore(records),
            modelStore: settings,
            host: _ConnectOnlyHost(),
            connection: connection,
            createProvider: (config) {
              requests.add(config);
              return probe;
            },
          );
          await tester.pumpWidget(
            MaterialApp(home: RuntimeSetupScreen(controller: setup)),
          );
          await tester.pumpAndSettle();
          final input = tester
              .widget<TextField>(find.widgetWithText(TextField, field))
              .controller!;
          final button = find.widgetWithText(
            connect ? FilledButton : OutlinedButton,
            label,
          );
          VoidCallback action() =>
              tester.widget<ButtonStyleButton>(button).onPressed!;
          final queued = action();
          final checks = connection.checks;
          final original = input.text;
          input.text = value;
          if (revert) input.text = original;
          queued();
          await tester.pump();
          expect(connection.checks, checks);
          expect(records.writes, 0);
          expect(records.values, before);
          expect(requests, isEmpty);
          expect(probe.calls, 0);
          expect(setup.error, isNull);

          final current = action();
          input.selection = const TextSelection.collapsed(offset: 1);
          await tester.pump();
          current();
          await tester.pump();
          if (connect) {
            expect(connection.checks, checks + 1);
            expect(records.writes, 1);
            expect(requests, isEmpty);
          } else {
            expect(probe.calls, 1);
            await tester.tap(find.text('Stop test'));
            await tester.pumpAndSettle();
            expect(probe.cancels, 1);
            expect(records.values, before);
          }
          final target = connect ? settings.load() : requests.single;
          expect(
            field == 'Exact runtime model ID' ? target.model : target.baseUrl,
            revert ? original : value,
          );
          await tester.pumpWidget(const SizedBox());
        });
      }
    }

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

  for (final field in ['Exact runtime model ID', 'Local API base URL']) {
    testWidgets('editing $field retires a refused Connect without retrying', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(480, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final records = fixture.ConditionalRecords();
      final settings = ModelSettingsStore(records);
      const saved = LocalModelConfig(model: 'saved');
      await settings.save(saved);
      records.writes = 0;
      final before = Map.of(records.values);
      var checks = 0;
      final setup = RuntimeSetupController(
        store: RuntimeSetupStore(records),
        modelStore: settings,
        host: _ConnectOnlyHost(),
        connection: RuntimeConnection(
          client: MockClient((request) async {
            checks++;
            expect(request.url.path, '/health');
            return http.Response(
              '{"status":"ready","phase":"idle","model":"saved"}',
              200,
            );
          }),
        ),
        createProvider: (_) => throw StateError('Unexpected inference'),
      );
      await tester.pumpWidget(
        MaterialApp(home: RuntimeSetupScreen(controller: setup)),
      );
      await tester.pumpAndSettle();
      final model = find.widgetWithText(TextField, 'Exact runtime model ID');
      final url = find.widgetWithText(TextField, 'Local API base URL');
      final connect = find.text('Connect & save');
      await tester.enterText(model, 'unavailable');
      await tester.pump();
      await tester.tap(connect);
      await tester.pumpAndSettle();
      expect(find.textContaining('No ready runtime'), findsOneWidget);
      expect(setup.status, 'Project chat connection unchanged.');
      expect(find.textContaining('Bad state:'), findsNothing);
      final afterRefusal = checks;
      if (field == 'Exact runtime model ID') {
        await tester.enterText(model, saved.model);
      } else {
        await tester.enterText(url, 'http://127.0.0.1:8767/v1');
      }
      await tester.pump();
      expect(setup.error, isNull);
      expect(find.textContaining('No ready runtime'), findsNothing);
      expect(setup.status, ModelSettingsController.draftChangedGuidance);
      expect(checks, afterRefusal);
      expect(records.values, before);
      expect(records.writes, 0);
      expect(setup.connectionConfig.model, saved.model);

      // A lost acknowledgement may have committed. Editing cannot dismiss it.
      await tester.enterText(model, saved.model);
      await tester.enterText(url, 'http://127.0.0.1:8767/v1');
      await tester.pump();
      records.fail = true;
      await tester.tap(connect);
      await tester.pumpAndSettle();
      final warning = setup.error;
      expect(warning, contains('save could not be confirmed'));
      expect(warning, isNot(contains('PRIVATE_ACK')));
      await tester.enterText(model, 'another');
      await tester.pump();
      expect(setup.error, warning);
      expect(setup.status, isNot(contains('settings are unchanged')));
      expect(records.writes, 1);
      expect(checks, afterRefusal + 1);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Setup reconnect requires the exact saved model ID', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const exact = ' 模型 🚀 ';
    final records = fixture.ConditionalRecords();
    final settings = ModelSettingsStore(records);
    await settings.save(
      const LocalModelConfig(model: exact, chatOutputTokens: 512),
    );
    final before = Map.of(records.values);
    records.writes = 0;
    var reported = exact.trim();
    var checks = 0, probes = 0;
    final setup = RuntimeSetupController(
      store: RuntimeSetupStore(records),
      modelStore: settings,
      host: _ConnectOnlyHost(),
      connection: RuntimeConnection(
        client: MockClient((request) async {
          checks++;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'status': 'ready',
                'model': reported,
                'phase': 'idle',
              }),
            ),
            200,
          );
        }),
      ),
      createProvider: (_) {
        probes++;
        throw StateError('Unexpected inference');
      },
    );
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: setup)),
    );
    await tester.pumpAndSettle();
    final input = tester
        .widget<TextField>(
          find.widgetWithText(TextField, 'Exact runtime model ID'),
        )
        .controller!;
    expect(input.text, exact);
    final connect = find.text('Connect & save');
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(setup.error, contains('No ready runtime'));
    expect(records.values, before);
    expect(records.writes, 0);

    final priorChecks = checks;
    input.text = 'PRIVATE\n';
    await tester.pump();
    await tester.tap(find.text('Test inference'));
    await tester.pumpAndSettle();
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(probes, 0);
    expect(checks, priorChecks);
    expect(records.values, before);

    expect(setup.error, contains('Invalid connection settings'));
    reported = exact;
    await tester.enterText(
      find.widgetWithText(TextField, 'Exact runtime model ID'),
      exact,
    );
    await tester.pump();
    expect(setup.error, isNull);
    expect(checks, priorChecks);
    expect(records.writes, 0);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(setup.error, isNull);
    expect(records.writes, 1);
    expect(settings.load().model, exact);
    expect(settings.load().chatOutputTokens, 512);
    expect(setup.health.model, exact);
  });

  testWidgets('Connect & save keeps the draft while the runtime is busy', (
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
    var model = 'saved';
    var phase = 'idle';
    final host = _ConnectOnlyHost();
    final setup = RuntimeSetupController(
      store: RuntimeSetupStore(records),
      modelStore: settings,
      host: host,
      connection: RuntimeConnection(
        client: MockClient((request) async {
          expect(request.url.path, '/health');
          return http.Response(
            jsonEncode({
              'status': 'ready',
              'model': model,
              'phase': phase,
              'detail': 'PRIVATE_DETAIL',
            }),
            200,
          );
        }),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(home: RuntimeSetupScreen(controller: setup)),
    );
    await tester.pumpAndSettle();
    expect(setup.health.model, 'saved');

    final input = find.widgetWithText(TextField, 'Exact runtime model ID');
    final connect = find.text('Connect & save');
    model = 'new-model';
    phase = 'writing';
    await tester.enterText(input, model);
    await tester.pump(); // Use the Connect action for the edited model.
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(records.writes, 0);
    expect(records.values, before);
    expect(setup.connectionConfig.model, 'saved');
    expect(find.textContaining('runtime is busy'), findsOneWidget);
    expect(find.textContaining('PRIVATE_DETAIL'), findsNothing);
    final draft = tester.widget<TextField>(input);
    expect(draft.controller!.text, model);
    expect(draft.enabled, isNot(isFalse));

    await tester.enterText(input, 'edited');
    await tester.pump();
    expect(find.textContaining('runtime is busy'), findsNothing);
    expect(setup.error, isNull);
    await tester.enterText(input, model);
    await tester.pump();
    expect(records.writes, 0);
    phase = 'idle';
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(records.writes, 1);
    expect(settings.load().model, model);
    expect(setup.connectionConfig.model, model);
    expect(setup.error, isNull);
    expect(find.textContaining('runtime is busy'), findsNothing);
    expect(host.unexpected, 0);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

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
