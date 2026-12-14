// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/imported_linked_dart_diagnostics_controller.dart';
import 'package:asg/models/saved_linked_dart_observation.dart';
import 'package:asg/services/imported_linked_dart_diagnostics_store.dart';
import 'package:asg/services/imported_linked_commit_copy_store.dart';
import 'package:asg/services/imported_linked_commit_edit_store.dart';
import 'package:asg/services/imported_linked_commit_edit_comparison_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/saved_linked_dart_observation_store.dart';
import 'package:asg/models/runtime_setup.dart';

import 'saved_linked_dart_observation_store_test.dart' show SavingRecords;

import '../tools/fixtures/native_linked_history_restart.dart';
import 'saved_linked_dart_observation_store_test.dart' show linkedSavedFixture;

void main() {
  test(
    'fixed compressed historical seed matches typed supplied fixture only',
    () {
      final raw = suppliedLinkedHistory();
      expect(utf8.encode(raw), hasLength(88024));
      expect(raw, linkedSavedFixture().recordJson);
      expect(raw, isNot(contains('/Users/')));
      expect(raw, isNot(contains('/private/')));
      expect(raw, isNot(contains('/tmp/')));
      expect(
        sha256.convert(utf8.encode(raw)).toString(),
        'e1a06b89cb65089733f9e535644ad2850f07f72ba9caa9b8e351a66e20b74dfb',
      );
    },
  );
  test('challenge bounds and exact schema fail closed', () {
    final value = {'mode': 'linked-history', 'nonce': 'a' * 32, 'launch': 1};
    expect(LinkedHistoryChallenge.decode(jsonEncode(value)).launch, 1);
    for (final d in [
      {...value, 'launch': true},
      {...value, 'launch': 3},
      {...value, 'nonce': '../foreign'},
      {...value, 'mode': 'other'},
      {...value, 'extra': 1},
    ]) {
      expect(
        () => LinkedHistoryChallenge.decode(jsonEncode(d)),
        throwsFormatException,
      );
    }
    expect(
      () => LinkedHistoryChallenge.decode(
        '{"mode":"linked-history","mode":"linked-history"}',
      ),
      throwsFormatException,
    );
    expect(
      () => LinkedHistoryChallenge.decode('x' * 2049),
      throwsFormatException,
    );
  });
  test('supplied history remains visible with unavailable physical context and zero host calls', () async {
    final historical = SavedLinkedDartObservation.decode(
      suppliedLinkedHistory(),
    );
    final compared = historical.request.comparison;
    final records = SavingRecords()
      ..values.addAll({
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
      });
    final before = Map.of(records.values);
    final host = LinkedHistoryRefusalHost();
    final c = ImportedLinkedDartDiagnosticsController(
      compared: compared,
      observation: historical.request.sdkReviewRequest.comparisonObservation,
      store: ImportedLinkedDartDiagnosticsStore(records),
      host: host,
    );
    try {
      await c.load();
      expect(c.savedObservation!.recordJson, historical.recordJson);
      expect(c.sdkReviewCurrent, false);
      expect(c.canDiagnose, false);
      expect(host.untouched, true);
      expect(records.values, before);
    } finally {
      c.dispose();
      await c.cleanupFuture;
    }
    expect(host.untouched, true);
  });
  test('full-map digest is ordered and value-sensitive', () {
    expect(
      linkedHistoryMapDigest({'a': '1', 'b': '2'}),
      linkedHistoryMapDigest({'b': '2', 'a': '1'}),
    );
    expect(
      linkedHistoryMapDigest({'a': '1', 'b': '3'}),
      isNot(linkedHistoryMapDigest({'a': '1', 'b': '2'})),
    );
  });
}
