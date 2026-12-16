// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/saved_linked_source_advisory_context.dart';
import '../models/public_git_ref_local_source_selection.dart';
import '../models/imported_linked_commit_source_history.dart';
import '../models/imported_advisory_record.dart';
import '../models/imported_advisory_request.dart';
import '../models/imported_repository_context.dart';
import '../models/project_inspection.dart';
import 'imported_advisory_store.dart';
import 'record_storage.dart';
import 'imported_linked_commit_source_store.dart';
import 'public_git_ref_selection_store.dart';

/// Adds only this typed source history and optional historical public selection.
class SavedLinkedSourceAdvisoryStore extends ImportedAdvisoryStore {
  SavedLinkedSourceAdvisoryStore(
    super.records, {
    required this.context,
    required this.historyRaw,
    this.publicTarget,
  }) {
    _decodeSource();
    if (publicTarget != null && publicTarget!.commit != context.commit) {
      throw StateError(
        'Public target does not match selected committed source.',
      );
    }
  }
  final SavedLinkedSourceAdvisoryContext context;
  final String historyRaw;
  final PublicGitRefLocalSourceSelection? publicTarget;
  String get _sourceKey => ImportedLinkedCommitSourceStore.key(context.root);
  void _decodeSource() {
    final history = ImportedLinkedCommitSourceHistory.decode(historyRaw);
    final digest = sha256
        .convert(utf8.encode(jsonEncode(history.latest.data)))
        .toString();
    if (!history.latest.observation.observed ||
        history.latest.request.roots.root != context.root ||
        digest != context.sourceRecordDigest) {
      throw StateError('Saved source capture changed.');
    }
  }

  void _requireSource() {
    if (records.getString(_sourceKey) != historyRaw) {
      throw StateError('Saved committed source changed. Reopen review.');
    }
    if (publicTarget case final target?) {
      PublicGitRefSelectionStore(
        records,
        context.root,
      ).requireLocalSource(target);
    }
  }

  @override
  ({ImportedAdvisoryRequest request, Map<String, String?> inputs}) prepare(
    ProjectInspection inspection,
    ImportedRepositoryContext context,
    String question,
    ImportedAdvisoryRecord? expected,
  ) {
    if (records is! ConditionalRecordStorage) {
      throw StateError(
        'Atomic committed-source advisory storage is unavailable.',
      );
    }
    if (context is! SavedLinkedSourceAdvisoryContext ||
        context.recordJson != this.context.recordJson ||
        context.root != this.context.root ||
        inspection.root != this.context.root) {
      throw StateError('Committed source advisory context changed.');
    }
    _requireSource();
    final selected = super.prepare(inspection, context, question, expected);
    final inputs = Map<String, String?>.unmodifiable({
      ...selected.inputs,
      _sourceKey: historyRaw,
      if (publicTarget != null)
        PublicGitRefSelectionStore.key(context.root): publicTarget!.recordJson,
    });
    _requireSource();
    requireInputs(inputs);
    return (request: selected.request, inputs: inputs);
  }

  @override
  Future<void> save(
    ImportedAdvisoryRecord record,
    Map<String, String?> inputs,
    void Function() alive,
  ) async {
    if (records is! ConditionalRecordStorage) {
      throw StateError(
        'Atomic committed-source advisory storage is unavailable.',
      );
    }
    if (record.root != context.root ||
        record.contextDigest != context.digest ||
        inputs[_sourceKey] != historyRaw ||
        (publicTarget != null &&
            inputs[PublicGitRefSelectionStore.key(context.root)] !=
                publicTarget!.recordJson)) {
      throw StateError('Committed source answer scope changed.');
    }
    _requireSource();
    await super.save(record, inputs, alive);
    alive();
    _requireSource();
    requireInputs({
      ...inputs,
      ImportedAdvisoryStore.key(context.root): record.encode(),
    });
  }
}
