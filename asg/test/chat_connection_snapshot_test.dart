// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/model_profile_notes.dart';
import 'package:asg/models/model_test_observation.dart';
import 'package:asg/views/chat_connection_snapshot.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ModelConnectionPreset _preset({
  String name = 'Coding',
  String url = 'http://localhost:8765/private-route/v1',
  String model = 'coding-model',
  int tokens = 512,
}) => ModelConnectionPreset(
  name: name,
  config: LocalModelConfig(
    baseUrl: url,
    model: model,
    chatOutputTokens: tokens,
  ),
  profileNotes: const ModelProfileNotes(revision: 'private-revision'),
);

void main() {
  final selection = _preset();

  test('matching ignores trailing slashes and unrelated metadata', () {
    final loaded = ModelConnectionPreset(
      name: selection.name,
      config: const LocalModelConfig(
        baseUrl: 'http://localhost:8765/private-route/v1///',
        model: 'coding-model',
        chatOutputTokens: 512,
        disablePrototypeEdits: true,
      ),
      testObservation: ModelTestObservation(
        jsonFormat: false,
        observedAt: DateTime.utc(2026),
        firstTextMilliseconds: 1,
        completedMilliseconds: 2,
      ),
    );
    expect(
      selection.compareChatPresets([_preset(name: 'Other'), loaded]),
      ChatPresetMatch.matching,
    );
  });

  test('a changed host, port, path, model or token ceiling matters', () {
    for (final changed in [
      _preset(url: 'http://127.0.0.1:8765/private-route/v1'),
      _preset(url: 'http://localhost:9000/private-route/v1'),
      _preset(url: 'http://localhost:8765/different/v1'),
      _preset(model: 'Coding-model'),
      _preset(tokens: 1024),
    ]) {
      expect(selection.compareChatPresets([changed]), ChatPresetMatch.changed);
    }
    expect(
      selection.compareChatPresets([_preset(name: 'coding')]),
      ChatPresetMatch.missing,
    );
  });

  test('unreadable or ambiguous lists cannot establish removal or a match', () {
    for (final presets in [
      null,
      [_preset(url: 'http://example.invalid/private-route')],
      [selection, selection],
      [selection, _preset(name: 'Other', tokens: 1)],
    ]) {
      expect(
        selection.compareChatPresets(presets),
        ChatPresetMatch.unavailable,
      );
    }
  });

  Widget display(
    List<ModelConnectionPreset>? presets, {
    ModelConnectionPreset? retained,
  }) => MaterialApp(
    home: Scaffold(
      body: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: SingleChildScrollView(
          child: SizedBox(
            width: 220,
            child: ChatConnectionSnapshot(
              selection: retained ?? selection,
              presets: presets,
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('narrow changed selection shows only retained request details', (
    tester,
  ) async {
    await tester.pumpWidget(
      display([
        _preset(url: 'http://localhost:9000/new-route', model: 'other-model'),
      ]),
    );
    expect(tester.takeException(), isNull);
    expect(
      find.textContaining(
        'Requested model: coding-model · output ceiling 512 tokens',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('http://localhost:8765'), findsOneWidget);
    expect(find.textContaining('Choose the preset again'), findsOneWidget);
    for (final hidden in [
      'private-route',
      'private-revision',
      'new-route',
      'other-model',
      '9000',
    ]) {
      expect(find.textContaining(hidden), findsNothing);
    }
  });

  testWidgets('retained IPv6 origin and guidance track the last loaded list', (
    tester,
  ) async {
    final retained = _preset(url: 'http://[::1]:8765/private-route');
    await tester.pumpWidget(display([], retained: retained));
    expect(find.textContaining('http://[::1]:8765'), findsOneWidget);
    expect(find.textContaining('private-route'), findsNothing);
    expect(
      find.textContaining('missing from the last loaded list'),
      findsOneWidget,
    );
    expect(find.textContaining('global settings to switch'), findsOneWidget);
    await tester.pumpWidget(display(null, retained: retained));
    expect(find.textContaining('missing'), findsNothing);
    expect(
      find.textContaining('Could not compare saved presets'),
      findsOneWidget,
    );
    await tester.pumpWidget(display([retained], retained: retained));
    expect(find.textContaining('even if the preset changes'), findsOneWidget);
    expect(find.textContaining('Could not compare'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('malformed selection never renders raw settings', (tester) async {
    await tester.pumpWidget(
      display([], retained: _preset(url: 'http://private@localhost/path')),
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Review the selection'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.textContaining('Requested model'), findsNothing);
  });
}
