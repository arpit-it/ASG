// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/services/record_storage.dart';
import 'package:asg/models/imported_advisory_record.dart';
import 'package:asg/models/imported_advisory_request.dart';

import 'package:asg/controllers/imported_advisory_controller.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/public_git_ref_local_source_selection.dart';
import 'package:asg/services/saved_linked_source_advisory_store.dart';
import 'package:asg/services/imported_linked_commit_source_store.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/services/imported_advisory_store.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/local_model.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'saved_linked_source_advisory_context_test.dart';
import 'imported_advisory_test.dart'
    show AdvisoryProvider, SuppliedAdvisoryTransportClient;
import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'public_git_ref_local_source_selection_test.dart' show publicLocalRecord;
import 'initial_request_live_readiness.dart'
    show checkSourceRequestLiveReadiness;
import 'live_model_config.dart' show liveModelId, LiveResponseModelProvider;

String linkedAdvisoryHistory() => ImportedLinkedCommitSourceHistory(
  latest: linkedAdvisoryRecord(),
  lastObserved: linkedAdvisoryRecord(),
).recordJson;
Future<ProposalRecords> linkedAdvisoryRecords() async {
  final records = ProposalRecords();
  await InspectedFolderStore(records).save(linkedAdvisoryInspection().root);
  await ModelSettingsStore(records).save(const LocalModelConfig());
  records.values[ImportedLinkedCommitSourceStore.key(
        linkedAdvisoryInspection().root,
      )] =
      linkedAdvisoryHistory();
  records.updatesSeen.clear();
  return records;
}

ImportedAdvisoryController linkedQuestion(
  ProposalRecords records,
  AdvisoryProvider provider, {
  PublicGitRefLocalSourceSelection? target,
}) => ImportedAdvisoryController(
  inspection: linkedAdvisoryInspection(),
  context: linkedAdvisoryContext(),
  store: SavedLinkedSourceAdvisoryStore(
    records,
    context: linkedAdvisoryContext(),
    historyRaw: linkedAdvisoryHistory(),
    publicTarget: target,
  ),
  createProvider: (_) => provider,
)..load();

class LateSourceAdvisoryRecords extends ProposalRecords {
  bool hold = false;
  final entered = Completer<void>(), resume = Completer<void>();
  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    void Function()? authorize,
  }) async {
    await super.commitRecords(
      expected: expected,
      updates: updates,
      authorize: authorize,
    );
    if (hold &&
        updates.keys.any(
          (key) => key.startsWith(ImportedAdvisoryStore.prefix),
        )) {
      entered.complete();
      await resume.future;
    }
  }
}

class PlainSourceAdvisoryRecords implements RecordStorage {
  PlainSourceAdvisoryRecords(this.source);
  final ProposalRecords source;
  int writes = 0;
  @override
  String? getString(String key) => source.getString(key);
  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    throw StateError('Plain writes forbidden');
  }
}

void main() {
  test('nonconditional source advisory refuses before provider and never falls back to writes', () async {
    final seed = await linkedAdvisoryRecords(),
        records = PlainSourceAdvisoryRecords(seed),
        context = linkedAdvisoryContext();
    var providers = 0;
    final actualStore = SavedLinkedSourceAdvisoryStore(
      records,
      context: context,
      historyRaw: linkedAdvisoryHistory(),
    );
    final c = ImportedAdvisoryController(
      inspection: linkedAdvisoryInspection(),
      context: context,
      store: actualStore,
      createProvider: (_) {
        providers++;
        throw StateError('Provider forbidden');
      },
    )..load();
    final before = Map.of(seed.values);
    await c.ask('No nonatomic requests', confirm: (_) async => true);
    expect(providers, 0);
    expect(seed.values, before);
    expect(records.writes, 0);
    final request = ImportedAdvisoryRequest.prepare(
      question: 'No nonatomic save',
      context: context,
      config: const LocalModelConfig(),
    );
    final record = ImportedAdvisoryRecord.complete(
      request,
      'Answer',
      request.config.model,
    );
    await expectLater(actualStore.save(record, {}, () {}), throwsStateError);
    expect(records.writes, 0);
    c.dispose();
  });

  test('source change after completed atomic answer commit refuses stale acknowledgement', () async {
    final seed = await linkedAdvisoryRecords(),
        records = LateSourceAdvisoryRecords();
    records.values.addAll(seed.values);
    final provider = AdvisoryProvider(), c = linkedQuestion(records, provider);
    await c.ask('Prior answer', confirm: (_) async => true);
    final prior = c.saved!.encode();
    records.hold = true;
    final pending = c.ask('Retained new answer', confirm: (_) async => true);
    await records.entered.future;
    records.values[ImportedLinkedCommitSourceStore.key(
          linkedAdvisoryInspection().root,
        )] =
        '${linkedAdvisoryHistory()} ';
    records.resume.complete();
    await pending;
    expect(c.saved!.encode(), prior);
    expect(c.unsaved, isNotNull);
    expect(c.error, isNotNull);
    expect(
      records.values[ImportedAdvisoryStore.key(
        linkedAdvisoryInspection().root,
      )],
      isNot(prior),
    );
    c.dispose();
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('source raw history is added to inherited authorization and prior answer survives changed consent', () async {
    final records = await linkedAdvisoryRecords(),
        provider = AdvisoryProvider(),
        c = linkedQuestion(await linkedAdvisoryRecords(), AdvisoryProvider());
    c.dispose();
    final owner = linkedQuestion(records, provider);
    await owner.ask('Initial answer', confirm: (_) async => true);
    final prior = owner.saved!.encode(), calls = provider.calls;
    await owner.ask(
      'No stale source',
      confirm: (_) async {
        records.values[ImportedLinkedCommitSourceStore.key(
              linkedAdvisoryInspection().root,
            )] =
            '${linkedAdvisoryHistory()} ';
        return true;
      },
    );
    expect(provider.calls, calls);
    expect(owner.saved!.encode(), prior);
    expect(owner.error, isNotNull);
    owner.dispose();
  });
  test('changed/deleted source at provider return or atomic save retains previous durable answer', () async {
    for (final stage in ['return', 'save']) {
      final records = await linkedAdvisoryRecords(),
          provider = AdvisoryProvider(),
          c = linkedQuestion(await linkedAdvisoryRecords(), AdvisoryProvider());
      c.dispose();
      final owner = linkedQuestion(records, provider);
      await owner.ask('Initial', confirm: (_) async => true);
      final key = ImportedAdvisoryStore.key(linkedAdvisoryInspection().root),
          prior = records.values[key];
      final stream = StreamController<String>();
      provider.source = stream.stream;
      if (stage == 'save') records.writeGate = Completer<void>();
      final work = owner.ask('Next', confirm: (_) async => true);
      await Future<void>.delayed(Duration.zero);
      stream.add('New advisory');
      if (stage == 'return') {
        records.values.remove(
          ImportedLinkedCommitSourceStore.key(linkedAdvisoryInspection().root),
        );
      }
      await stream.close();
      if (stage == 'save') {
        await Future<void>.delayed(Duration.zero);
        records.values[ImportedLinkedCommitSourceStore.key(
              linkedAdvisoryInspection().root,
            )] =
            '${linkedAdvisoryHistory()} ';
        records.writeGate!.complete();
      }
      await work;
      expect(records.values[key], prior);
      expect(owner.saved!.encode(), prior);
      owner.dispose();
    }
  });
  test('completed unsaved answer retries without another provider and refuses changed public target', () async {
    final records = await linkedAdvisoryRecords(),
        provider = AdvisoryProvider();
    final root = linkedAdvisoryInspection().root,
        key = PublicGitRefSelectionStore.key(linkedAdvisoryInspection().root);
    records.values[key] = publicLocalRecord(
      root: root,
      commit: linkedAdvisoryRecord().request.commit,
    );
    final target = PublicGitRefSelectionStore(
      records,
      root,
    ).captureLocalSource();
    final c = linkedQuestion(records, provider, target: target);
    records.failWrites = true;
    await c.ask('Explain', confirm: (_) async => true);
    expect(c.unsaved, isNotNull);
    expect(c.saved, isNull);
    records.failWrites = false;
    records.values[key] = publicLocalRecord(
      root: root,
      commit: target.commit,
      branch: 'changed',
    );
    await c.retrySaving();
    expect(provider.calls, 1);
    expect(c.unsaved, isNotNull);
    expect(
      records.values.containsKey(ImportedAdvisoryStore.key(root)),
      isFalse,
    );
    records.values[key] = target.recordJson;
    await c.retrySaving();
    expect(provider.calls, 1);
    expect(c.saved, isNotNull);
    c.dispose();
  });

  Future<void> durable({required bool live}) async {
    if (live) {
      await checkSourceRequestLiveReadiness(
        timeout: const Duration(seconds: 3),
      );
    }
    final directory = await Directory.systemTemp.createTemp(
      'asg-linked-source-advisory-live-',
    );
    var preserve = false;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final path = '${directory.path}/records.db';
    var database = await databaseFactoryIo.openDatabase(path);
    ImportedAdvisoryController? active;
    final supplied = SuppliedAdvisoryTransportClient(
      liveModelId,
      'This is an advisory explanation of the supplied historical greeting.',
    );
    try {
      var records = await StudioDatabase.migrate(database, prefs);
      final context = linkedAdvisoryContext(),
          inspection = linkedAdvisoryInspection();
      await InspectedFolderStore(records).save(inspection.root);
      await records.setString(
        ImportedLinkedCommitSourceStore.key(inspection.root),
        linkedAdvisoryHistory(),
      );
      await ModelSettingsStore(
        records,
      ).save(const LocalModelConfig(model: liveModelId, chatOutputTokens: 512));
      var factories = 0;
      active = ImportedAdvisoryController(
        inspection: inspection,
        context: context,
        store: SavedLinkedSourceAdvisoryStore(
          records,
          context: context,
          historyRaw: linkedAdvisoryHistory(),
        ),
        createProvider: (config) {
          factories++;
          expect(config.model, liveModelId);
          expect(config.endpoint.toString(), 'http://127.0.0.1:8765/v1/');
          return live
              ? LiveResponseModelProvider(
                  config,
                  maxTokens: 512,
                  totalTimeout: const Duration(minutes: 2),
                )
              : LocalModelProvider(config, client: supplied, maxTokens: 512);
        },
        requestLimit: const Duration(minutes: 2),
      );
      await active.load();
      Future<Map<String, String>> snapshot() async => {
        for (final row in await StoreRef<String, String>(
          'records',
        ).find(database))
          row.key: row.value,
      };
      final before = await snapshot();
      await active.ask(
        'Explain the historical greeting.',
        confirm: (_) async => false,
      );
      expect(factories, 0);
      expect(await snapshot(), before);
      await active.ask(
        'Explain this historical selected source in two sentences. Do not claim execution.',
        confirm: (_) async {
          if (live) {
            await checkSourceRequestLiveReadiness(
              timeout: const Duration(seconds: 3),
            );
          }
          return true;
        },
      );
      expect(active.error, isNull);
      expect(active.cleanupUncertain, isFalse);
      expect(factories, 1);
      final saved = active.saved!;
      expect(saved.responseModel, liveModelId);
      expect(saved.model, liveModelId);
      expect(saved.contextDigest, context.digest);
      expect(saved.answer.trim(), isNotEmpty);
      final raw = saved.encode(), completed = await snapshot();
      active.dispose();
      active = null;
      await database.close();
      database = await databaseFactoryIo.openDatabase(path);
      records = await StudioDatabase.migrate(database, prefs);
      active = ImportedAdvisoryController(
        inspection: inspection,
        context: context,
        store: SavedLinkedSourceAdvisoryStore(
          records,
          context: context,
          historyRaw: linkedAdvisoryHistory(),
        ),
        createProvider: (_) => throw StateError('Reopen must not dispatch'),
      );
      await active.load();
      expect(active.saved!.encode(), raw);
      expect(await snapshot(), completed);
      expect(factories, 1);
    } finally {
      preserve = active?.cleanupUncertain ?? false;
      try {
        active?.dispose();
        supplied.close();
        await database.close();
      } catch (_) {
        preserve = true;
        rethrow;
      }
      if (!preserve) await directory.delete(recursive: true);
    }
  }

  test(
    'saved linked source advisory supplied transport persists across real database reopen',
    () => durable(live: false),
  );
  test(
    'saved linked committed source advisory binds one live response to reopened storage',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        await durable(live: true);
      } finally {
        HttpOverrides.global = previous;
      }
    },
    skip:
        !Platform.isMacOS || !const bool.fromEnvironment('ASG_REAL_INFERENCE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
