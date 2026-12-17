// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:io';

import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/services/imported_joint_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';

import 'package:asg/services/imported_joint_commit_proposal_store.dart';

import 'imported_joint_commit_proposal_test.dart' show comparisonRecord;
import 'imported_joint_commit_copy_wire_test.dart' show jointCopyRequest;

import 'package:asg/models/imported_head_index_read_journal.dart';
import 'package:asg/services/imported_head_index_read_journal_store.dart';

import 'package:asg/models/imported_workspace_inventory_read_journal.dart';
import 'package:asg/services/imported_workspace_inventory_read_journal_store.dart';

import 'package:asg/models/imported_workfile_read_journal.dart';
import 'package:asg/services/imported_workfile_read_journal_store.dart';

import 'package:asg/models/imported_index_read_journal.dart';
import 'package:asg/services/imported_index_read_journal_store.dart';

import 'dart:convert';

import 'package:asg/services/model_settings_store.dart';
import 'package:asg/models/local_model_config.dart';

import 'package:asg/models/session_proposal_request.dart';
import 'package:asg/services/session_proposal_request_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'candidate_request_lineage_test.dart' show lineageFixture;

import 'package:asg/services/candidate_request_lineage_store.dart';

import 'session_proposal_request_test.dart' show requestMetadata;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('joint copy journal binds root and refuses cross-profile records', () {
    const root = '/joint-copy-project';
    final raw = ImportedJointCommitCopyRecord.empty(root).recordJson;
    final key = ImportedJointCommitCopyStore.key(root);
    expect(() => StudioDatabase.validate(key, raw), returnsNormally);
    expect(
      () => StudioDatabase.validate(
        ImportedJointCommitCopyStore.key('/other'),
        raw,
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(key.replaceFirst('.v1.', '.v2.'), raw),
      throwsFormatException,
    );
    final legacyRaw = ImportedLinkedCommitCopyRecord.empty(root).recordJson;
    final legacyKey = ImportedLinkedCommitCopyStore.key(root);
    expect(
      () => StudioDatabase.validate(key, legacyRaw),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(legacyKey, raw),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(legacyKey, legacyRaw),
      returnsNormally,
    );
    final fields = jsonDecode(raw) as Map<String, dynamic>;
    expect(
      () =>
          StudioDatabase.validate(key, jsonEncode({...fields, 'version': 1.0})),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(
        key,
        jsonEncode({...fields, 'authorizes_copy': true}),
      ),
      throwsFormatException,
    );
  });

  test(
    'joint copy history real reopen retains rows and isolates corruption',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'asg-joint-copy-db-',
      );
      final databasePath = '${directory.path}/records.db';
      final request = jointCopyRequest();
      final key = ImportedJointCommitCopyStore.key(request.root);
      final pending = ImportedJointCommitCopyRecord.empty(request.root)
          .begin(request, DateTime.utc(2026, 12, 17));
      final raw = pending.recordJson;
      final legacyKey = ImportedLinkedCommitCopyStore.key(request.root);
      final legacyRaw = ImportedLinkedCommitCopyRecord.empty(request.root)
          .recordJson;
      final rows = StoreRef<String, String>('records');
      var database = await databaseFactoryIo.openDatabase(databasePath);
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      try {
        var records = await StudioDatabase.migrate(database, preferences);
        await ModelSettingsStore(records).save(const LocalModelConfig());
        await records.setString(key, raw);
        await records.setString(legacyKey, legacyRaw);
        final before = {
          for (final row in await rows.find(database)) row.key: row.value,
        };
        await database.close();
        database = await databaseFactoryIo.openDatabase(databasePath);
        records = await StudioDatabase.migrate(database, preferences);
        expect(records.getString(key), raw);
        expect(records.getString(legacyKey), legacyRaw);
        final restored = ImportedJointCommitCopyRecord.decode(
          records.getString(key)!,
        );
        expect(restored.needsRecovery, true);
        expect(restored.latest!.request.requestJson, request.requestJson);
        expect(
          restored.latest!.request.sourceRecord.data,
          request.sourceRecord.data,
        );
        expect(restored.latest!.request.saved.encode(), request.saved.encode());
        expect(restored.latest!.request.authorizesCopy, false);

        expect({
          for (final row in await rows.find(database)) row.key: row.value,
        }, before);
        await rows.record(key).put(database, 'corrupt joint copy journal');
        await database.close();
        database = await databaseFactoryIo.openDatabase(databasePath);
        records = await StudioDatabase.migrate(database, preferences);
        expect(() => records.getString(key), throwsFormatException);
        expect(
          await rows.record(key).get(database),
          'corrupt joint copy journal',
        );
        expect(records.getString(legacyKey), legacyRaw);
        expect(
          ModelSettingsStore(records).load().model,
          LocalModelConfig.defaultModel,
        );
      } finally {
        await database.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test('joint comparison registry binds exact root and leaves legacy prefixes strict', () {
    final record = comparisonRecord(),
        key = ImportedJointCommitProposalStore.key(comparisonRecord().root);
    expect(
      () => StudioDatabase.validate(key, record.encode()),
      returnsNormally,
    );
    expect(
      () => StudioDatabase.validate(
        ImportedJointCommitProposalStore.key('/other'),
        record.encode(),
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(
        key.replaceFirst('.v1.', '.v2.'),
        record.encode(),
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(
        key.replaceFirst(
          'importedJointCommitProposal',
          'importedLinkedCommitProposal',
        ),
        record.encode(),
      ),
      throwsFormatException,
    );
  });
  test('corrupt optional joint comparison survives migration without blocking unrelated records', () async {
    final dir = await Directory.systemTemp.createTemp('asg-joint-registry-');
    final database = await databaseFactoryIo.openDatabase(
      '${dir.path}/records.db',
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final key = ImportedJointCommitProposalStore.key(comparisonRecord().root);
    try {
      var records = await StudioDatabase.migrate(database, prefs);
      await ModelSettingsStore(records).save(const LocalModelConfig());
      await StoreRef<String, String>('records')
          .record(key)
          .put(database, 'corrupt joint record');
      records = await StudioDatabase.migrate(database, prefs);
      expect(() => records.getString(key), throwsFormatException);
      expect(
        ModelSettingsStore(records).load().model,
        LocalModelConfig.defaultModel,
      );
      expect(
        await StoreRef<String, String>('records').record(key).get(database),
        'corrupt joint record',
      );
    } finally {
      await database.close();
      await dir.delete(recursive: true);
    }
  });

  test('declared-object history registry binds exact workspace key and strict schema', () {
    final key = ImportedHeadIndexReadJournalStore.key('/project');
    final raw = ImportedHeadIndexReadJournal.empty(
      key.substring(ImportedHeadIndexReadJournalStore.prefix.length),
    ).encode();
    expect(() => StudioDatabase.validate(key, raw), returnsNormally);
    expect(
      () => StudioDatabase.validate(
        ImportedHeadIndexReadJournalStore.key('/other'),
        raw,
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(key, '{"private":"bad"}'),
      throwsFormatException,
    );
  });

  test('inventory journal strict key binding and malformed row refusal', () {
    final key = ImportedWorkspaceInventoryReadJournalStore.key('/project');
    final raw = ImportedWorkspaceInventoryReadJournal.empty(
      key.substring(ImportedWorkspaceInventoryReadJournalStore.prefix.length),
    ).encode();
    expect(() => StudioDatabase.validate(key, raw), returnsNormally);
    expect(
      () => StudioDatabase.validate(
        ImportedWorkspaceInventoryReadJournalStore.key('/other'),
        raw,
      ),
      throwsFormatException,
    );
    expect(
      () => StudioDatabase.validate(key, '{"private":"bad"}'),
      throwsFormatException,
    );
  });

  test(
    'working-file journal registry validates key binding and malformed row',
    () {
      final key = ImportedWorkfileReadJournalStore.key('/project');
      final raw = ImportedWorkfileReadJournal.empty(
        key.substring(ImportedWorkfileReadJournalStore.prefix.length),
      ).encode();
      expect(() => StudioDatabase.validate(key, raw), returnsNormally);
      expect(
        () => StudioDatabase.validate(
          ImportedWorkfileReadJournalStore.key('/other'),
          raw,
        ),
        throwsFormatException,
      );
      expect(
        () => StudioDatabase.validate(key, '{"private":"bad"}'),
        throwsFormatException,
      );
    },
  );

  test(
    'index history strict prefix binds workspace and rejects malformed records',
    () {
      final key = ImportedIndexReadJournalStore.key('/project');
      final raw = ImportedIndexReadJournal.empty(
        key.substring(ImportedIndexReadJournalStore.prefix.length),
      ).encode();
      expect(() => StudioDatabase.validate(key, raw), returnsNormally);
      expect(
        () => StudioDatabase.validate(
          ImportedIndexReadJournalStore.key('/other'),
          raw,
        ),
        throwsFormatException,
      );
      expect(
        () => StudioDatabase.validate(key, '{"private":"bad"}'),
        throwsFormatException,
      );
    },
  );

  test('unreadable active model recovery retains exact backup across native reopen', () async {
    final root = await Directory.systemTemp.createTemp('asg-model-recovery-');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    const raw = '{"model":"first","model":"second"}';
    final persisted = StoreRef<String, String>('records');
    try {
      final initial = await StudioDatabase.migrate(db, prefs);
      await initial.setString('studio.lastProject.v1', 'unrelated');
      await persisted.record(ModelSettingsStore.activeKey).put(db, raw);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, prefs);
      final store = ModelSettingsStore(reopened);
      expect(store.load, throwsFormatException);
      expect(reopened.getString('studio.lastProject.v1'), 'unrelated');
      expect(store.unreadableActiveRecord(), raw);
      await persisted
          .record(ModelSettingsStore.activeKey)
          .put(db, 'newer unreadable');
      await expectLater(
        store.recoverActive(expectedRaw: raw, authorize: () {}),
        throwsStateError,
      );
      expect(
        await persisted.record(ModelSettingsStore.activeKey).get(db),
        'newer unreadable',
      );
      expect(
        (await persisted.find(db))
            .where((e) => e.key.startsWith(ModelSettingsStore.recoveryPrefix)),
        isEmpty,
      );
      await persisted.record(ModelSettingsStore.activeKey).put(db, raw);
      await store.recoverActive(expectedRaw: raw, authorize: () {});
      expect(store.load().disablePrototypeEdits, isTrue);
      final saved = (await persisted.find(db))
          .where((e) => e.key.startsWith(ModelSettingsStore.recoveryPrefix))
          .single;
      expect(jsonDecode(saved.value)['raw'], raw);
      await expectLater(
        reopened.setString(
          '${ModelSettingsStore.recoveryPrefix}wrong',
          saved.value,
        ),
        throwsFormatException,
      );
      await expectLater(
        reopened.setString(
          saved.key,
          saved.value.replaceFirst('"version":1', '"version":2'),
        ),
        throwsFormatException,
      );
      expect(await persisted.record(saved.key).get(db), saved.value);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final again = await StudioDatabase.migrate(db, prefs);
      expect(ModelSettingsStore(again).load().disablePrototypeEdits, isTrue);
      expect(jsonDecode(again.getString(saved.key)!)['raw'], raw);
      expect(again.getString('studio.lastProject.v1'), 'unrelated');
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
  test('native reopen isolates corrupt optional lineage and preserves other records', () async {
    final f = await lineageFixture();
    final root = await Directory.systemTemp.createTemp(
      'asg-lineage-corruption-',
    );
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    final key = f.lineage.storageKey;
    const corrupt = '{private invalid lineage';
    try {
      final initial = await StudioDatabase.migrate(db, preferences);
      await initial.setString(key, f.lineage.encode());
      await initial.setString('studio.lastProject.v1', 'unrelated');
      final persisted = StoreRef<String, String>('records');
      await persisted.record(key).put(db, corrupt);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, preferences);
      expect(reopened.getString('studio.lastProject.v1'), 'unrelated');
      expect(
        () => CandidateRequestLineageStore(
          reopened,
          f.request.projectId,
        ).load(f.run),
        throwsFormatException,
      );
      expect(await persisted.record(key).get(db), corrupt);
      expect(
        () => StudioDatabase.validate('$key.extra', f.lineage.encode()),
        throwsFormatException,
      );
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
  test(
    'database validates bounded canonical journal and exact storage identity',
    () {
      const key = '${SessionProposalRequestStore.prefix}project.session';
      final raw = SessionProposalRequestJournal([requestMetadata()]).encode();
      StudioDatabase.validate(key, raw);
      for (final entry in {
        key: '$raw ',
        '${SessionProposalRequestStore.prefix}project.other': raw,
        '${SessionProposalRequestStore.prefix}project.session.extra': raw,
        '${SessionProposalRequestStore.prefix}../session': raw,
      }.entries) {
        expect(
          () => StudioDatabase.validate(entry.key, entry.value),
          throwsFormatException,
        );
      }
    },
  );
  test('native reopen isolates corrupt request history while preserving its bytes and other records', () async {
    final root = await Directory.systemTemp.createTemp(
      'asg-request-corruption-',
    );
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
    const key = '${SessionProposalRequestStore.prefix}project.session';
    const raw = '{"version":1,"requests":"corrupt"}';
    try {
      final initial = await StudioDatabase.migrate(db, preferences);
      await initial.setString('studio.lastProject.v1', 'unrelated-project');
      final persisted = StoreRef<String, String>('records');
      await persisted.record(key).put(db, raw);
      await db.close();
      db = await databaseFactoryIo.openDatabase('${root.path}/records.db');
      final reopened = await StudioDatabase.migrate(db, preferences);
      expect(reopened.getString('studio.lastProject.v1'), 'unrelated-project');
      expect(
        () =>
            SessionProposalRequestStore(reopened, 'project', 'session').load(),
        throwsFormatException,
      );
      expect(await persisted.record(key).get(db), raw);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
}
