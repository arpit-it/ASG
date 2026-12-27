// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/model_settings_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/models/model_profile_notes.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/model_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class PresetRecords implements RecordStorage {
  final values = <String, String>{};
  int writes = 0;
  bool fail = false;
  Completer<void>? held;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    await held?.future;
    if (fail) return false;
    values[key] = value;
    return true;
  }
}

const first = LocalModelConfig(model: 'first', chatOutputTokens: 512);
const second = LocalModelConfig(
  baseUrl: 'http://localhost:9876/v1',
  model: 'second',
  chatOutputTokens: 2048,
);

void main() {
  for (final action in ['select', 'edit', 'dispose']) {
    test('preset restore yields to listener $action', () async {
      final store = ModelSettingsStore(PresetRecords());
      await store.savePresets([
        const ModelConnectionPreset(name: 'First', config: first),
        const ModelConnectionPreset(name: 'Second', config: second),
      ]);
      final controller = ModelSettingsController(store);
      addTearDown(controller.dispose);
      controller.inventoryStatus = 'prior inspection';
      final seen = <String?>[];
      controller.addListener(() {
        seen.add(controller.selectedPreset);
        expect(controller.inventoryStatus, isNull);
        if (seen.length != 1) return;
        switch (action) {
          case 'select':
            expect(controller.selectPreset('Second')?.model, second.model);
          case 'edit':
            controller.connectionDraftChanged();
          case 'dispose':
            controller.dispose();
        }
      });
      expect(controller.selectPreset('First'), isNull);
      expect(seen, [
        'First',
        if (action != 'dispose') action == 'select' ? 'Second' : 'First',
      ]);
      expect(controller.selectedPreset, seen.last);
    });
  }

  test('chat output conflict uses only the current declared context', () {
    for (final limit in [null, 511, 512, 513]) {
      final preset = ModelConnectionPreset(
        name: 'Test',
        config: first,
        profileNotes: ModelProfileNotes(contextTokens: limit),
      );
      expect(
        preset.chatOutputConsumesDeclaredContext,
        limit == 511 || limit == 512,
      );
      expect(preset.config.chatOutputTokens, 512);
    }
  });

  for (final fails in [false, true]) {
    testWidgets(
      'prototype edit switch stays consistent during save fails=$fails',
      (tester) async {
        final records = PresetRecords();
        final store = ModelSettingsStore(records);
        await store.save(first);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: ModelSettings(store: store)),
          ),
        );
        SwitchListTile tile() =>
            tester.widget<SwitchListTile>(find.byType(SwitchListTile));
        tile().onChanged!(true);
        await tester.pump();
        final stale = tile().onChanged!;
        records.fail = fails;
        records.held = Completer<void>();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pump();
        stale(false);
        await tester.pump();
        expect(tile().value, isTrue);
        expect(tile().onChanged, isNull);
        records.held!.complete();
        await tester.pumpAndSettle();
        expect(store.load().disablePrototypeEdits, !fails);
        expect(tile().value, isTrue);
        if (fails) {
          expect(find.textContaining('could not be confirmed'), findsOneWidget);
          records.fail = false;
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await tester.pumpAndSettle();
          expect(store.load().disablePrototypeEdits, isTrue);
        }
        tile().onChanged!(false);
        await tester.pump();
        expect(tile().value, isFalse);
      },
    );
  }
  testWidgets('pending save ignores a retained token selection', (
    tester,
  ) async {
    final records = PresetRecords();
    final store = ModelSettingsStore(records);
    await store.save(first);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ModelSettings(store: store)),
      ),
    );
    final dropdown = find.byType(DropdownButtonFormField<int>);
    final stale = tester
        .widget<DropdownButtonFormField<int>>(dropdown)
        .onChanged!;
    records.held = Completer<void>();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump();
    stale(2048);
    await tester.pump();
    records.held!.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButtonFormField<int>>(dropdown).initialValue,
      first.chatOutputTokens,
    );
    expect(store.load().chatOutputTokens, first.chatOutputTokens);
    tester.widget<DropdownButtonFormField<int>>(dropdown).onChanged!(2048);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButtonFormField<int>>(dropdown).initialValue,
      2048,
    );
  });

  test('duplicate decoded preset keys refuse and preserve ambiguous storage', () async {
    final preset = jsonEncode(
      ModelConnectionPreset(name: 'First', config: first).toJson(),
    );
    final normal = '{"version":1,"presets":[$preset]}';
    final payloads = [
      '{"version":999,"version":1,"presets":[]}',
      '{"version":1,"presets":[],"presets":[$preset]}',
      '{"version":1,"presets":[${preset.replaceFirst('"name":', '"name":"hidden","name":')}]}',
      normal.replaceFirst('"model":', r'"\u006dodel":"hidden","model":'),
    ];
    for (final raw in payloads) {
      expect(
        () => ModelSettingsStore.decodePresets(raw),
        throwsFormatException,
      );
      final records = PresetRecords();
      records.values[ModelSettingsStore.presetsKey] = raw;
      final controller = ModelSettingsController(ModelSettingsStore(records));
      expect(controller.presetsLoadFailed, isTrue);
      await controller.savePreset('Replacement', second);
      expect(records.values[ModelSettingsStore.presetsKey], raw);
      controller.dispose();
    }
    expect(ModelSettingsStore.decodePresets(normal).single.name, 'First');
  });

  test(
    'create, explicit replace, remove, reopen leave active settings alone',
    () async {
      final records = PresetRecords();
      final store = ModelSettingsStore(records);
      await store.save(const LocalModelConfig(model: 'active'));
      final c = ModelSettingsController(store);
      await c.savePreset(' First ', first);
      expect(c.selectedPreset, 'First');
      await c.savePreset('Second', second);
      expect(c.selectedPreset, 'Second');
      expect(c.presets.map((p) => p.name), ['First', 'Second']);
      await c.savePreset('First', second);
      expect(c.selectedPreset, 'Second');
      expect(c.presets.first.config.model, 'first');
      expect(c.presetStatus, contains('already exists'));
      expect(c.selectPreset('First')?.model, 'first');
      await c.savePreset('First', second, replace: true);
      expect(c.selectPreset('First')?.chatOutputTokens, 2048);
      expect(store.load().model, 'active');
      final reopened = ModelSettingsController(ModelSettingsStore(records));
      expect(reopened.presets.length, 2);
      expect(reopened.selectPreset('First')?.baseUrl, second.baseUrl);
      await reopened.removePreset();
      expect(reopened.selectedPreset, isNull);
      expect(store.loadPresets().single.name, 'Second');
      expect(store.load().model, 'active');
      expect(() => c.presets.clear(), throwsUnsupportedError);
      reopened.dispose();
      c.dispose();
    },
  );

  test(
    'escaped bounded fields reject before writes and preserve the prior record',
    () async {
      final records = PresetRecords();
      final store = ModelSettingsStore(records);
      await store.savePresets([
        const ModelConnectionPreset(name: 'Original', config: first),
      ]);
      final original = records.values[ModelSettingsStore.presetsKey];
      final config = LocalModelConfig(
        baseUrl: 'http://localhost/${'\u0001' * 490}',
        model: '\u0001' * 256,
      );
      final oversized = List.generate(
        20,
        (i) => ModelConnectionPreset(name: 'Preset $i', config: config),
      );
      await expectLater(store.savePresets(oversized), throwsFormatException);
      expect(records.values[ModelSettingsStore.presetsKey], original);
      expect(store.loadPresets().single.name, 'Original');
    },
  );

  for (final field in ['name', 'model']) {
    test('preset Unicode validation preserves records for $field', () async {
      final records = PresetRecords();
      final store = ModelSettingsStore(records);
      const valid = ModelConnectionPreset(
        name: 'Local 🚀',
        config: LocalModelConfig(model: '模型-🚀'),
      );
      await store.savePresets([valid]);
      final saved = records.values[ModelSettingsStore.presetsKey];
      final restored = ModelSettingsStore(records).loadPresets().single;
      expect(restored.name, valid.name);
      expect(restored.config.model, valid.config.model);
      for (final malformed in ['bad\uD800', '\uDC00bad']) {
        final invalid = ModelConnectionPreset(
          name: field == 'name' ? malformed : valid.name,
          config: field == 'model' ? LocalModelConfig(model: malformed) : first,
        );
        await expectLater(store.savePresets([invalid]), throwsFormatException);
        expect(records.values[ModelSettingsStore.presetsKey], saved);
      }
    });
  }

  test(
    'invalid schema/config/duplicates/count preserve corrupt records',
    () async {
      final good = ModelConnectionPreset(name: 'One', config: first).toJson();
      for (final value in [
        '{}',
        'not json',
        for (final field in ['name', 'model'])
          jsonEncode({
            'version': 1,
            'presets': [
              {...good, field: 'bad\uD800'},
            ],
          }),
        jsonEncode({'version': 2, 'presets': []}),
        jsonEncode({'version': 1.0, 'presets': []}),
        jsonEncode({
          'version': 1,
          'presets': [good, good],
        }),
        jsonEncode({
          'version': 1,
          'presets': [
            {...good, 'baseUrl': 'https://remote.invalid'},
          ],
        }),
        jsonEncode({
          'version': 1,
          'presets': [
            {...good, 'chatOutputTokens': 4096},
          ],
        }),
        jsonEncode({
          'version': 1,
          'presets': [
            {...good, 'name': '  '},
          ],
        }),
        jsonEncode({
          'version': 1,
          'presets': [
            {...good, 'extra': true},
          ],
        }),
        jsonEncode({
          'version': 1,
          'presets': List.generate(21, (i) => {...good, 'name': '$i'}),
        }),
      ]) {
        final records = PresetRecords()
          ..values[ModelSettingsStore.presetsKey] = value;
        final store = ModelSettingsStore(records);
        final c = ModelSettingsController(store);
        expect(c.presetsLoadFailed, isTrue);
        await c.savePreset('New', first);
        await expectLater(store.savePresets([]), throwsFormatException);
        expect(records.values[ModelSettingsStore.presetsKey], value);
        await c.save(
          first,
        ); // Preset corruption does not block unrelated settings.
        expect(store.load().model, 'first');
        c.dispose();
      }
    },
  );

  test(
    'failed writes retain list; busy and disposed actions do not overlap',
    () async {
      final records = PresetRecords();
      final store = ModelSettingsStore(records);
      final c = ModelSettingsController(store);
      await c.savePreset('One', first);
      c.selectPreset('One');
      records.fail = true;
      await c.savePreset('Two', second);
      expect(c.selectedPreset, 'One');
      expect(c.presets.single.name, 'One');
      await c.savePreset('One', second, replace: true);
      await c.removePreset();
      expect(c.presets.single.config.model, 'first');
      expect(c.selectedPreset, 'One');
      expect(c.presetStatus, contains('retained'));
      records.fail = false;
      records.held = Completer<void>();
      final pending = c.savePreset('Two', second);
      expect(c.busy, isTrue);
      expect(c.selectPreset('One'), isNull);
      await c.removePreset();
      await c.save(first);
      await c.test(first);
      expect(records.values['studio.localModel.v1'], isNull);
      c.dispose();
      records.held!.complete();
      await pending;
      expect(c.presets.length, 1); // No post-disposal state publication.
      expect(c.selectedPreset, 'One');
      await c.savePreset('Three', first);
      expect(store.loadPresets().map((p) => p.name), ['One', 'Two']);
    },
  );

  test(
    'invalid new names and local configurations preserve existing presets',
    () async {
      final records = PresetRecords();
      final c = ModelSettingsController(ModelSettingsStore(records));
      await c.savePreset('Original', first);
      for (final name in ['', 'x' * 65, 'bad\nname']) {
        await c.savePreset(name, second);
        expect(c.presets.length, 1);
      }
      await c.savePreset(
        'Invalid',
        const LocalModelConfig(baseUrl: 'http://secret@localhost/v1'),
      );
      expect(c.presets.length, 1);
      expect(c.presetStatus, isNot(contains('secret')));
      c.dispose();
    },
  );

  for (final label in ['Save', 'Inspect draft model ID', 'Close']) {
    testWidgets('retired settings ignores $label after reopening', (
      tester,
    ) async {
      final records = PresetRecords();
      var inspections = 0;
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final host = tester.element(find.byType(Scaffold));
      void open() {
        showDialog<void>(
          context: host,
          builder: (_) => ModelSettings(
            store: ModelSettingsStore(records),
            inspectInventory: (_) async {
              inspections++;
              return 'checked';
            },
          ),
        );
      }

      VoidCallback button(String text) => tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text(text),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            ),
          )
          .onPressed!;
      open();
      await tester.pumpAndSettle();
      final stale = button(label);
      button('Close')();
      open();
      await tester.pump();
      stale();
      await tester.pumpAndSettle();
      expect(records.writes, 0);
      expect(inspections, 0);
      expect(find.byType(ModelSettings), findsOneWidget);
      button(label)();
      await tester.pumpAndSettle();
      expect(inspections, label == 'Inspect draft model ID' ? 1 : 0);
      expect(records.writes, label == 'Save' ? 1 : 0);
      expect(
        find.byType(ModelSettings),
        label == 'Close' ? findsNothing : findsOneWidget,
      );
    });
  }

  for (final path in ['different', 'same', 'return']) {
    for (final action in [
      'Save',
      'Save new preset',
      'Inspect draft model ID',
      'Test model',
      'Test JSON format',
      'prototype preference',
      'chat tokens',
      'preset picker',
    ]) {
      testWidgets('restored draft rejects old $action callback ($path)', (
        tester,
      ) async {
        final records = PresetRecords();
        final store = ModelSettingsStore(records);
        await store.savePresets([
          const ModelConnectionPreset(name: 'First', config: first),
          const ModelConnectionPreset(name: 'Second', config: second),
        ]);
        final inspections = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelSettings(
                store: store,
                inspectInventory: (config) async {
                  inspections.add(config.model);
                  return 'checked';
                },
              ),
            ),
          ),
        );
        DropdownButton<String> picker() =>
            tester.widget(find.byType(DropdownButton<String>));
        DropdownButtonFormField<int> tokens() =>
            tester.widget(find.byType(DropdownButtonFormField<int>));
        SwitchListTile preference() =>
            tester.widget(find.byType(SwitchListTile));
        Future<void> select(String name) async {
          picker().onChanged!(name);
          await tester.pumpAndSettle();
        }

        final different = path == 'different';
        final selected = different ? 'Second' : 'First';
        final expected = different ? second : first;
        final other = different ? 'First' : 'Second';
        VoidCallback capture() {
          switch (action) {
            case 'prototype preference':
              final change = preference().onChanged!;
              return () => change(true);
            case 'chat tokens':
              final change = tokens().onChanged!;
              return () => change(1024);
            case 'preset picker':
              final change = picker().onChanged!;
              return () => change(other);
            default:
              return tester
                  .widget<ButtonStyleButton>(
                    find.widgetWithText(
                      action == 'Save' ? FilledButton : OutlinedButton,
                      action,
                    ),
                  )
                  .onPressed!;
          }
        }

        await select('First');
        final stale = capture();
        if (path != 'same') await select('Second');
        if (!different) await select('First');
        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        // A fresh probe fails validation before any transport can be created.
        if (action.startsWith('Test ')) {
          fields.first.controller!.text = 'invalid';
        }
        if (action == 'Save new preset') fields[2].controller!.text = 'Copy';
        await tester.pumpAndSettle();
        final writes = records.writes;
        stale();
        await tester.pumpAndSettle();
        expect(records.writes, writes);
        expect(inspections, isEmpty);
        expect(picker().value, selected);
        expect(fields[1].controller!.text, expected.model);
        expect(preference().value, isFalse);
        expect(tokens().initialValue, expected.chatOutputTokens);
        expect(
          find.text(ModelSettingsController.draftChangedGuidance),
          findsOneWidget,
        );

        capture()();
        await tester.pumpAndSettle();
        switch (action) {
          case 'Save':
            expect(store.load().model, expected.model);
          case 'Save new preset':
            final copy = store.loadPresets().singleWhere(
              (p) => p.name == 'Copy',
            );
            expect(copy.config.model, expected.model);
          case 'Inspect draft model ID':
            expect(inspections, [expected.model]);
          case 'Test model':
          case 'Test JSON format':
            expect(
              find.textContaining('Invalid connection settings'),
              findsOneWidget,
            );
          case 'prototype preference':
            expect(preference().value, isTrue);
          case 'chat tokens':
            expect(tokens().initialValue, 1024);
          case 'preset picker':
            expect(picker().value, other);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final replace in [false, true]) {
    for (final path in ['different', 'same', 'return']) {
      testWidgets(
        'stale preset mutation cannot target selection path=$path replace=$replace',
        (tester) async {
          final records = PresetRecords();
          final store = ModelSettingsStore(records);
          await store.savePresets([
            const ModelConnectionPreset(name: 'First', config: first),
            const ModelConnectionPreset(name: 'Second', config: second),
          ]);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: ModelSettings(store: store)),
            ),
          );
          Future<void> select(String name) async {
            tester
                .widget<DropdownButton<String>>(
                  find.byType(DropdownButton<String>),
                )
                .onChanged!(name);
            await tester.pumpAndSettle();
          }

          VoidCallback action() => tester
              .widget<ButtonStyleButton>(
                find.widgetWithText(
                  replace ? OutlinedButton : TextButton,
                  replace ? 'Replace selected' : 'Remove selected',
                ),
              )
              .onPressed!;
          await select('First');
          final stale = action();
          if (path != 'same') await select('Second');
          if (path != 'different') await select('First');
          final before = records.writes;
          stale();
          await tester.pumpAndSettle();
          expect(records.writes, before);
          action()();
          await tester.pumpAndSettle();
          expect(records.writes, before + 1);
          expect(store.loadPresets().map((p) => p.name), [
            if (path == 'different') 'First' else 'Second',
            if (replace) path == 'different' ? 'Second' : 'First',
          ]);
        },
      );
    }
  }

  testWidgets(
    'restore updates all draft fields; only explicit Save applies them',
    (tester) async {
      final records = PresetRecords();
      final store = ModelSettingsStore(records);
      await store.save(first);
      await store.savePresets([
        const ModelConnectionPreset(name: 'Second', config: second),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ModelSettings(store: store)),
        ),
      );
      final picker = find.byType(DropdownButton<String>);
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Second').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<TextField>(find.byType(TextField))
            .map((w) => w.controller!.text),
        [second.baseUrl, second.model, 'Second'],
      );
      expect(find.text('2048'), findsOneWidget);
      expect(store.load().model, 'first');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(store.load().model, 'second');
      expect(store.load().chatOutputTokens, 2048);
      expect(tester.takeException(), isNull);
    },
  );
  for (final width in [280.0, 360.0]) {
    testWidgets(
      'preset workflow remains tappable at $width with enlarged text',
      (tester) async {
        tester.view.physicalSize = Size(width, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final records = PresetRecords();
        final store = ModelSettingsStore(records);
        await store.save(first);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(1.8)),
              child: child!,
            ),
            home: Scaffold(body: ModelSettings(store: store)),
          ),
        );
        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        fields[1].controller!.text = 'draft';
        fields[2].controller!.text = 'x' * 64;
        Future<void> tapVisible(Finder finder) async {
          await Scrollable.ensureVisible(
            tester.element(finder),
            alignment: 0.5,
          );
          await tester.pumpAndSettle();
          expect(finder.hitTestable(), findsOneWidget);
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        await tapVisible(
          find.widgetWithText(OutlinedButton, 'Save new preset'),
        );
        expect(store.loadPresets().single.config.model, 'draft');
        expect(
          tester
              .widget<DropdownButton<String>>(
                find.byType(DropdownButton<String>),
              )
              .value,
          'x' * 64,
        );
        await tapVisible(find.byType(DropdownButton<String>));
        await tester.tap(find.text('x' * 64).last);
        await tester.pumpAndSettle();
        fields[1].controller!.text = 'replacement';
        records.fail = true;
        final replace = find.widgetWithText(OutlinedButton, 'Replace selected');
        await tapVisible(replace);
        expect(store.loadPresets().single.config.model, 'draft');
        expect(fields[1].controller!.text, 'replacement');
        records.fail = false;
        await tapVisible(replace);
        expect(store.loadPresets().single.config.model, 'replacement');
        await tapVisible(find.widgetWithText(TextButton, 'Remove selected'));
        expect(store.loadPresets(), isEmpty);
        expect(store.load().model, 'first');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
