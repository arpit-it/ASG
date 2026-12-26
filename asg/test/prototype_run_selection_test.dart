// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/app_workspace_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/services/application_editor.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/views/project_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ask_controller_test.dart' show AskRecords, tick;
import 'application_loop_test.dart' show project, changed, ReplyProvider;
import 'application_model_provenance_test.dart'
    show PendingProvider, validReply;

const preset = ModelConnectionPreset(
  name: 'Coding',
  config: LocalModelConfig(model: 'chosen', chatOutputTokens: 512),
);
Future<AppWorkspaceController> open(
  AskRecords r, {
  ApplicationEditor? editor,
}) async {
  final c = AppWorkspaceController(
    project,
    openStore: () async => ApplicationStore(r),
    editor:
        editor ??
        ApplicationEditor(
          allowBuiltInEdits: false,
          createProvider: (_) => ReplyProvider(validReply),
        ),
  );
  await c.load();
  return c;
}

class _DispatchRecords extends AskRecords implements ConditionalRecordStorage {
  final durable = <String, String>{};
  int checks = 0;
  Completer<void>? gateCheck;
  bool failCheck = false;
  void Function()? afterCheck;

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.isEmpty) {
      checks++;
      await gateCheck?.future;
      if (failCheck) throw StateError('PRIVATE_SETTINGS_FAILURE');
    }
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('PRIVATE_STALE_RECORD');
    }
    authorize();
    if (updates.isEmpty) {
      afterCheck?.call();
      return;
    }
    writes++;
    values.addAll(updates);
    durable.addAll(updates);
  }
}

class _CountedReply extends ReplyProvider {
  _CountedReply() : super(validReply);
  int requests = 0, cancellations = 0;
  @override
  Stream<String> generate(String prompt) {
    requests++;
    return super.generate(prompt);
  }

  @override
  Future<void> cancel() async {
    cancellations++;
  }
}

Future<_DispatchRecords> _seed() async {
  final records = _DispatchRecords();
  final store = ApplicationStore(records);
  await store.save(
    project.id,
    ApplicationSnapshot(store.starter(project), const [], 4),
  );
  await ModelSettingsStore(records).save(const LocalModelConfig(model: 'old'));
  await ModelSettingsStore(records).savePresets([preset]);
  records.durable.addAll(records.values);
  records.writes = 0;
  return records;
}

void main() {
  const key = ModelSettingsStore.activeKey;
  for (final mutation in ['changed', 'disabled', 'failed', 'missing']) {
    test(
      'unconfirmed global prototype edits preserve the saved preview: $mutation',
      () async {
        final records = await _seed();
        final models = <String>[];
        final c = await open(
          records,
          editor: ApplicationEditor(
            createProvider: (config) {
              models.add(config.model);
              return ReplyProvider(validReply);
            },
          ),
        );
        addTearDown(c.dispose);
        final initial = c.definition;
        if (mutation == 'failed') {
          records.failCheck = true;
        } else if (mutation == 'missing') {
          records.durable.remove(key);
        } else {
          final other = AskRecords();
          await ModelSettingsStore(other).save(
            LocalModelConfig(
              model: mutation == 'disabled' ? 'old' : 'new',
              disablePrototypeEdits: mutation == 'disabled',
            ),
          );
          records.durable[key] = other.values[key]!;
        }
        final saved = Map.of(records.durable);
        expect(await c.apply('Private custom edit'), false);
        expect(models, isEmpty);
        expect(records.durable, saved);
        expect(records.writes, 0);
        expect(c.definition, same(initial));
        expect(c.revision, 4);
        expect(c.messages, isEmpty);
        expect(c.error, contains('last working version'));
        expect(c.error, contains('Reopen'));
        expect(c.error, isNot(contains('PRIVATE')));
        records.failCheck = false;
        records.values
          ..clear()
          ..addAll(saved);
        await c.load();
        expect(await c.apply('Review my chart'), mutation != 'disabled');
        if (mutation == 'disabled') {
          expect(c.error, contains('disabled'));
          expect(models, isEmpty);
        } else {
          expect(models.single, ModelSettingsStore(records).load().model);
          expect(c.messages.last.modelRequest!.outputTokens, 2048);
        }
      },
    );
  }

  test(
    'built-in actions and explicit prototype choices skip global verification',
    () async {
      final records = await _seed()
        ..failCheck = true;
      final models = <String>[];
      final c = await open(
        records,
        editor: ApplicationEditor(
          createProvider: (config) {
            models.add(config.model);
            return ReplyProvider(validReply);
          },
        ),
      );
      addTearDown(c.dispose);
      records.durable.remove(key);
      records.values[key] = '{broken';
      expect(await c.apply('change the theme to green'), true);
      expect(c.messages.last.modelRequest, isNull);
      expect(models, isEmpty);
      c.choosePreset(c.presets.single);
      expect(await c.apply('Custom edit'), true);
      expect(models, ['chosen']);
      expect(records.checks, 0);
      expect(records.writes, 2);
      expect(c.messages.last.modelRequest!.outputTokens, 2048);
    },
  );

  for (final boundary in ['check', 'factory', 'progress']) {
    test(
      'a cached settings change at $boundary never sends the instruction',
      () async {
        final records = await _seed();
        final reply = _CountedReply();
        var created = false;
        void change() => records.values.remove(key);
        if (boundary == 'check') records.afterCheck = change;
        final c = await open(
          records,
          editor: ApplicationEditor(
            createProvider: (_) {
              created = true;
              if (boundary == 'factory') change();
              return reply;
            },
          ),
        );
        addTearDown(c.dispose);
        if (boundary == 'progress') {
          c.addListener(() {
            if (created) change();
          });
        }
        expect(await c.apply('Custom edit'), false);
        expect(created, boundary != 'check');
        expect(reply.requests, 0);
        expect(reply.cancellations, created ? 1 : 0);
        expect(records.writes, 0);
        expect(c.revision, 4);
      },
    );
  }

  for (final action in ['dispose', 'stop', 'timeout']) {
    testWidgets(
      'held prototype settings check settles before release on $action',
      (tester) async {
        final records = await _seed();
        final gate = records.gateCheck = Completer<void>();
        var factories = 0;
        final c = await open(
          records,
          editor: ApplicationEditor(
            createProvider: (_) {
              factories++;
              return ReplyProvider(validReply);
            },
          ),
        );
        final pending = c.apply('Custom edit');
        try {
          await tester.pump();
          expect(records.checks, 1);
          if (action == 'dispose') {
            c.dispose();
          } else if (action == 'stop') {
            c.cancelGeneration();
          } else {
            await tester.pump(const Duration(seconds: 15));
            expect(c.error, contains('Reopen'));
          }
          await tester.pump();
          expect(c.busy, false);
          expect(await pending, false);
          expect(c.pendingInstruction, isNull);
          records.failCheck = true;
          gate.complete();
          await tester.pump();
          expect(factories, 0);
          expect(records.writes, 0);
          expect(c.revision, 4);
        } finally {
          if (!gate.isCompleted) gate.complete();
          await pending;
          if (!c.isDisposed) c.dispose();
        }
      },
    );
  }

  test('session snapshot survives deletion; reset/reopen use global and history preserves request', () async {
    final r = AskRecords();
    final settings = ModelSettingsStore(r);
    await settings.savePresets([preset]);
    final configs = <LocalModelConfig>[];
    final c = await open(
      r,
      editor: ApplicationEditor(
        allowBuiltInEdits: false,
        createProvider: (config) {
          configs.add(config);
          return ReplyProvider(validReply);
        },
      ),
    );
    c.choosePreset(c.presets.single);
    final selected = c.connectionPreset;
    await settings.savePresets([]);
    await settings.save(const LocalModelConfig(model: 'global-new'));
    c.refreshPresets();
    expect(c.connectionPreset, same(selected));
    expect(c.presets, isEmpty);
    expect(await c.apply('custom one'), true);
    expect(configs.single.model, 'chosen');
    expect(c.messages.last.modelRequest!.model, 'chosen');
    expect(c.messages.last.modelRequest!.outputTokens, 2048);
    c.choosePreset(null);
    expect(await c.apply('custom two'), true);
    expect(configs.last.model, 'global-new');
    expect(settings.load().model, 'global-new');
    c.dispose();
    final reopened = await open(r);
    expect(reopened.connectionPreset, isNull);
    expect(reopened.messages[1].modelRequest!.model, 'chosen');
    reopened.dispose();
  });
  test(
    'streaming and disposal refuse selection; settings changes do not reroute',
    () async {
      final r = AskRecords();
      final settings = ModelSettingsStore(r);
      await settings.savePresets([preset]);
      final provider = PendingProvider('chosen');
      final c = await open(
        r,
        editor: ApplicationEditor(
          allowBuiltInEdits: false,
          createProvider: (_) => provider,
        ),
      );
      c.choosePreset(c.presets.single);
      final selected = c.connectionPreset;
      final pending = c.apply('custom');
      await provider.started.future;
      c.choosePreset(null);
      c.refreshPresets();
      expect(c.connectionPreset, same(selected));
      expect(c.canChooseConnection, false);
      await settings.save(const LocalModelConfig(model: 'other-global'));
      provider.reply.complete(validReply);
      expect(await pending, true);
      expect(c.messages.last.modelRequest!.model, 'chosen');
      c.dispose();
      c.choosePreset(null);
      expect(c.connectionPreset, same(selected));
    },
  );
  test(
    'Stop while saving a preview preserves it and prevents later dispatch',
    () async {
      final records = AskRecords();
      final reply = _CountedReply();
      final c = await open(
        records,
        editor: ApplicationEditor(createProvider: (_) => reply),
      );
      addTearDown(c.dispose);
      final gate = records.gate = Completer<void>();
      final saving = c.recordRuntimeState(changed);
      await tick();
      expect(c.savingInteractions, true);
      final instruction = c.apply('Custom edit');
      expect(c.busy, true);
      c.cancelGeneration();
      gate.complete();
      await saving;
      expect(await instruction, false);
      expect(reply.requests, 0);
      expect(c.busy, false);
      expect(c.hasUnsavedInteractions, false);
      expect(c.messages, isEmpty);
      expect(
        ApplicationStore(records).load(project).definition.toJson(),
        changed.toJson(),
      );
      records.gate = null;
      expect(await c.apply('Custom edit'), true);
      expect(reply.requests, 1);
    },
  );

  test('pending and failed preview save exclude switching; failed generation retains selection', () async {
    final r = AskRecords();
    await ModelSettingsStore(r).savePresets([preset]);
    final c = await open(r);
    c.choosePreset(c.presets.single);
    final selected = c.connectionPreset;
    r.gate = Completer<void>();
    r.failWrite = r.writes + 1;
    final pending = c.recordRuntimeState(changed);
    await tick();
    c.choosePreset(null);
    expect(c.connectionPreset, same(selected));
    r.gate!.complete();
    await pending;
    expect(c.hasUnsavedInteractions, true);
    c.choosePreset(null);
    expect(c.connectionPreset, same(selected));
    r.gate = null;
    r.failWrite = null;
    expect(await c.saveInteractions(), true);
    r.failWrite = r.writes + 1;
    expect(await c.apply('custom'), false);
    expect(c.connectionPreset, same(selected));
    expect(c.messages, isEmpty);
    c.choosePreset(null);
    expect(c.connectionPreset, isNull);
    c.dispose();
  });
  test(
    'corrupt refresh preserves snapshot/data and usable global fallback',
    () async {
      final r = AskRecords();
      await ModelSettingsStore(r).savePresets([preset]);
      final c = await open(r);
      c.choosePreset(c.presets.single);
      r.values[ModelSettingsStore.presetsKey] = 'corrupt';
      c.refreshPresets();
      expect(c.presetError, contains('could not be loaded'));
      expect(await c.apply('custom'), true);
      expect(c.messages.last.modelRequest!.model, 'chosen');
      c.choosePreset(null);
      expect(await c.apply('global custom'), true);
      expect(c.messages.last.modelRequest!.model, 'Qwen3.8-27B-4bit');
      expect(r.values[ModelSettingsStore.presetsKey], 'corrupt');
      c.dispose();
    },
  );
  testWidgets(
    '320px enlarged selector reselection/removal/reset remains controlled',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final r = AskRecords();
      await ModelSettingsStore(r).savePresets([preset]);
      final c = await open(r);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: ProjectWorkspace(project: project, controller: c),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('prototypeConnectionSettings')),
        150,
        scrollable: find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(find.text('Prototype request connection'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Prototype request connection'));
      await tester.pumpAndSettle();
      final dropdown = find.byKey(const ValueKey('prototypeConnection'));
      Future<void> select(String label) async {
        await Scrollable.ensureVisible(
          tester.element(dropdown),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await select('Coding');
      expect(c.connectionPreset!.config.model, 'chosen');
      await select('Coding');
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await ModelSettingsStore(r).savePresets([]);
      c.refreshPresets();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Coding').last);
      await tester.pumpAndSettle();
      expect(c.connectionPreset!.config.model, 'chosen');
      expect(tester.takeException(), isNull);
      final refresh = find.text('Refresh prototype connection presets');
      await Scrollable.ensureVisible(tester.element(refresh), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(c.presets, isEmpty);
      expect(tester.widget<DropdownButton<Object>>(dropdown).value, -2);
      await select('Global model settings');
      expect(c.connectionPreset, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
