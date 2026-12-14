// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
// Disposable entrypoint only; never imported by production main.dart.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/saved_linked_dart_observation.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/models/structured_proposal_json.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_host.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/services/studio_database.dart';

const linkedHistoryBundle = 'com.arsinha.asg.restartfixture';
// Fixed supplied historical fixture compressed only to avoid deeply escaped
// nested journal JSON. It is not previous native analysis or inference evidence.
const _historicalGzip =
    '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';
String suppliedLinkedHistory() {
  final bytes = gzip.decode(base64Decode(_historicalGzip));
  if (bytes.length != 88024) {
    throw const FormatException('Historical seed size.');
  }
  return SavedLinkedDartObservation.decode(utf8.decode(bytes)).recordJson;
}

final class LinkedHistoryChallenge {
  LinkedHistoryChallenge(this.nonce, this.launch);
  final String nonce;
  final int launch;
  static LinkedHistoryChallenge decode(String raw) {
    if (utf8.encode(raw).length > 2048) throw const FormatException();
    rejectDuplicateJsonMembers(raw);
    final d = jsonDecode(raw);
    if (d is! Map<String, dynamic> ||
        d.length != 3 ||
        d['mode'] != 'linked-history' ||
        d['nonce'] is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(d['nonce'] as String) ||
        d['launch'] is! int ||
        ![1, 2].contains(d['launch'])) {
      throw const FormatException('Invalid linked history challenge.');
    }
    return LinkedHistoryChallenge(d['nonce'] as String, d['launch'] as int);
  }
}

class LinkedHistoryRefusalHost implements ImportedLinkedDartDiagnosticsHost {
  int reviews = 0, analyses = 0, cancels = 0, recoveries = 0;
  @override
  bool get supported => true;
  @override
  bool get analysisSupported => true;
  @override
  bool get cleanupConfirmed => true;
  @override
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest r,
  ) async {
    reviews++;
    throw StateError('Historical startup cannot review SDK.');
  }

  @override
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest r,
  ) async {
    analyses++;
    throw StateError('Historical startup cannot analyze.');
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  Future<void> recover() async {
    recoveries++;
  }

  @override
  Future<void> dispose() async {}
  bool get untouched => reviews + analyses + cancels + recoveries == 0;
}

String linkedHistoryMapDigest(Map<String, String> rows) {
  final keys = rows.keys.toList()..sort();
  return sha256
      .convert(utf8.encode(jsonEncode({for (final k in keys) k: rows[k]})))
      .toString();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    if (!Platform.isMacOS) throw StateError('Mac fixture only.');
    final executable = File(Platform.resolvedExecutable);
    final plist = path.join(executable.parent.parent.path, 'Info.plist');
    final identity = await Process.run('/usr/bin/plutil', [
      '-extract',
      'CFBundleIdentifier',
      'raw',
      '-o',
      '-',
      plist,
    ]);
    if (identity.exitCode != 0 ||
        '${identity.stdout}'.trim() != linkedHistoryBundle) {
      throw StateError('Disposable bundle required.');
    }
    final root = Directory(
      Platform.environment['ASG_LINKED_HISTORY_ROOT'] ?? '',
    );
    final temporary = await Directory.systemTemp.resolveSymbolicLinks();
    final canonical = await root.resolveSymbolicLinks();
    if (canonical != path.normalize(root.absolute.path) ||
        !path.isWithin(temporary, canonical) ||
        !path.basename(canonical).startsWith('asg-linked-history-') ||
        (await root.stat()).mode & 0x3f != 0) {
      throw StateError('Private control root required.');
    }
    final challenge = File(path.join(canonical, 'challenge.json'));
    if (await FileSystemEntity.type(challenge.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await challenge.length() > 2048) {
      throw const FormatException();
    }
    final c = LinkedHistoryChallenge.decode(await challenge.readAsString());
    final dbFile = File(path.join(canonical, 'history-${c.nonce}.db'));
    final kind = await FileSystemEntity.type(dbFile.path, followLinks: false);
    if (kind !=
        (c.launch == 1
            ? FileSystemEntityType.notFound
            : FileSystemEntityType.file)) {
      throw StateError('Unexpected database stage.');
    }
    SharedPreferences.setPrefix('asg.linkedHistory.${c.nonce}.');
    final preferences = await SharedPreferences.getInstance();
    final database = await databaseFactoryIo.openDatabase(dbFile.path);
    try {
      Future<Map<String, String>> rows() async => {
        for (final row in await StoreRef<String, String>(
          'records',
        ).find(database))
          row.key: row.value,
      };
      final original = await rows();
      final records = await StudioDatabase.migrate(database, preferences);
      final historical = SavedLinkedDartObservation.decode(
        suppliedLinkedHistory(),
      );
      final compared = historical.request.comparison;
      if (c.launch == 1) {
        if (original.isNotEmpty) throw StateError('Seed target not empty.');
        final seed = {
          ImportedLinkedCommitCopyStore.key(compared.root):
              compared.copyHistory.recordJson,
          ImportedLinkedCommitEditStore.key(compared.root):
              compared.editHistory.recordJson,
          InspectedFolderStore.key: jsonEncode([compared.root]),
          ImportedLinkedCommitEditComparisonStore.runtimeKey: jsonEncode(
            RuntimeSetup(python: historical.request.python).toJson(),
          ),
          SavedLinkedDartObservationStore.key(compared.root):
              historical.recordJson,
        };
        for (final entry in seed.entries) {
          await records.setString(entry.key, entry.value);
        }
      } else if (linkedHistoryMapDigest(original) !=
          linkedHistoryMapDigest(await rows())) {
        throw StateError('Migration changed historical records.');
      }
      final before = await rows();
      final host = LinkedHistoryRefusalHost();
      final controller = ImportedLinkedDartDiagnosticsController(
        compared: compared,
        observation: historical.request.sdkReviewRequest.comparisonObservation,
        store: ImportedLinkedDartDiagnosticsStore(records),
        host: host,
      );
      try {
        await controller.load();
        // Historical fixture paths are unavailable; no current physical copy or
        // interpreter inspection is claimed. Saved history must remain visible.
        if (controller.savedObservation?.recordJson != historical.recordJson ||
            controller.savedHistoryError != null ||
            controller.sdkReviewCurrent ||
            controller.canDiagnose ||
            controller.canPrepareSave ||
            !host.untouched ||
            controller.result != null ||
            controller.lastObserved != null) {
          throw StateError('Historical authority restored.');
        }
      } finally {
        controller.dispose();
        await controller.cleanupFuture;
      }
      if (!host.untouched ||
          linkedHistoryMapDigest(before) !=
              linkedHistoryMapDigest(await rows())) {
        throw StateError('Read-only startup changed state.');
      }
      final report = File(path.join(canonical, 'launch-${c.launch}.json'));
      await report.create(exclusive: true);
      await report.writeAsString(
        jsonEncode({
          'version': 1,
          'bundle': linkedHistoryBundle,
          'mode': 'linked-history',
          'nonce': c.nonce,
          'launch': c.launch,
          'pid': pid,
          'mapSha256': linkedHistoryMapDigest(before),
          'historySha256': sha256
              .convert(utf8.encode(historical.recordJson))
              .toString(),
          'records': before.length,
          'historicalOnly': true,
          'currentAuthority': false,
          'workerCalls': 0,
          'physicalContextVerified': false,
        }),
        flush: true,
      );
    } finally {
      await database.close();
    }
    exit(0);
  } catch (_) {
    stderr.writeln('Linked history restart fixture refused or failed.');
    exit(2);
  }
}
