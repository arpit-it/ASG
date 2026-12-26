// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/controllers/source_review_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/views/prototype_connection_view.dart';
import 'package:asg/views/source_connection_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ask_controller_test.dart' show AskRecords;

const _project = StudioProject(
  id: 'demo',
  name: 'Demo',
  description: 'A task planner',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);

ModelConnectionPreset _preset({
  String url = 'http://localhost:8765/private-route/v1',
  String model = 'coding-model',
  int tokens = 512,
  bool disabled = false,
}) => ModelConnectionPreset(
  name: 'Coding',
  config: LocalModelConfig(
    model: model,
    baseUrl: url,
    chatOutputTokens: tokens,
    disablePrototypeEdits: disabled,
  ),
);

void main() {
  final selection = _preset();

  test('prototype permission affects only prototype and chat limits affect only chat', () {
    final permissions = [_preset(disabled: true)];
    final limits = [_preset(tokens: 1024)];
    expect(selection.compareChatPresets(permissions), ChatPresetMatch.matching);
    expect(selection.compareChatPresets(limits), ChatPresetMatch.changed);
    for (final use in RunConnectionUse.values) {
      expect(
        selection.compareRunPresets(permissions, use: use),
        use == RunConnectionUse.prototype
            ? ConnectionPresetMatch.changed
            : ConnectionPresetMatch.matching,
      );
      expect(
        selection.compareRunPresets(limits, use: use),
        ConnectionPresetMatch.matching,
      );
    }
  });

  for (final use in RunConnectionUse.values) {
    test('$use compares the full endpoint and requested model', () {
      for (final replacement in [
        _preset(url: 'http://localhost:8765/other-route/v1'),
        _preset(url: 'http://127.0.0.1:8765/private-route/v1'),
        _preset(url: 'http://localhost:9000/private-route/v1'),
        _preset(model: 'Coding-model'),
      ]) {
        expect(
          selection.compareRunPresets([replacement], use: use),
          ConnectionPresetMatch.changed,
        );
      }
      final same = _preset(url: 'http://localhost:8765/private-route/v1///');
      expect(
        selection.compareRunPresets([same], use: use),
        ConnectionPresetMatch.matching,
      );
    });

    test(
      '$use does not imply removal for unreadable or duplicate preset data',
      () {
        final broken = _preset(url: 'http://invalid.example/private');
        for (final invalid in [
          null,
          [selection, selection],
          [broken],
        ]) {
          expect(
            selection.compareRunPresets(invalid, use: use),
            ConnectionPresetMatch.unavailable,
          );
        }
        expect(
          broken.compareRunPresets([], use: use),
          ConnectionPresetMatch.invalidSelection,
        );
        expect(
          selection.compareRunPresets([], use: use),
          ConnectionPresetMatch.missing,
        );
      },
    );
  }

  for (final prototype in [true, false]) {
    final scope = prototype ? 'prototype' : 'source';
    testWidgets(
      'narrow $scope view keeps the original server until explicit reselection',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = AskRecords();
        final settings = ModelSettingsStore(records);
        await settings.savePresets([_preset(disabled: true)]);

        final workspace = AppWorkspaceController(
          _project,
          openStore: () async => ApplicationStore(records),
        );
        addTearDown(workspace.dispose);
        await workspace.load();
        final review = SourceReviewController(
          project: _project,
          generated: GeneratedProject(
            directory: '/saved',
            sdk: '',
            python: '',
            sources: {'lib/main.dart': 'hash'},
          ),
          records: records,
        );
        addTearDown(review.dispose);
        if (prototype) {
          workspace.choosePreset(workspace.presets.single);
        } else {
          review.choosePreset(review.presets.single);
        }
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: prototype ? workspace : review,
                    builder: (context, _) => prototype
                        ? PrototypeConnectionView(controller: workspace)
                        : SourceConnectionView(controller: review),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Selected: Coding · coding-model'), findsOneWidget);
        expect(find.textContaining('http://localhost:8765'), findsOneWidget);
        expect(find.textContaining('private-route'), findsNothing);
        expect(
          find.textContaining('Model edits are disabled'),
          prototype ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);

        Future<void> tap(Finder target) async {
          await Scrollable.ensureVisible(
            tester.element(target),
            alignment: 0.5,
          );
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap(
          find.text(
            prototype
                ? 'Prototype request connection'
                : 'Source/repair request connection',
          ),
        );
        final refresh = find.text(
          prototype
              ? 'Refresh prototype connection presets'
              : 'Refresh source/repair connection presets',
        );
        await settings.savePresets([
          _preset(url: 'http://localhost:9000/other-route', disabled: true),
        ]);
        final replacement = records.values[ModelSettingsStore.presetsKey]!;
        final writes = records.writes;
        await tap(refresh);
        expect(
          find.textContaining('last loaded preset differs'),
          findsOneWidget,
        );
        expect(find.textContaining('http://localhost:8765'), findsOneWidget);
        expect(find.textContaining('9000'), findsNothing);

        records.values[ModelSettingsStore.presetsKey] = '{private-broken';
        await tap(refresh);
        expect(
          find.textContaining('Could not compare saved presets'),
          findsOneWidget,
        );
        expect(find.textContaining('missing'), findsNothing);
        expect(find.textContaining('private-broken'), findsNothing);
        records.values.remove(ModelSettingsStore.presetsKey);
        await tap(refresh);
        expect(
          find.textContaining('missing from the last loaded list'),
          findsOneWidget,
        );
        expect(find.textContaining('http://localhost:8765'), findsOneWidget);
        records.values[ModelSettingsStore.presetsKey] = replacement;
        await tap(refresh);
        expect(
          find.textContaining('last loaded preset differs'),
          findsOneWidget,
        );
        final dropdown = find.byKey(ValueKey('${scope}Connection'));
        await tap(dropdown);
        await tester.tap(find.text('Coding').last);
        await tester.pumpAndSettle();
        expect(find.textContaining('http://localhost:9000'), findsOneWidget);
        expect(find.textContaining('other-route'), findsNothing);
        expect(find.textContaining('last loaded preset differs'), findsNothing);
        expect(records.writes, writes);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
