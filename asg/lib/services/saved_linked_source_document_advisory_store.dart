// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_document_context.dart';
import '../models/saved_linked_source_document_context.dart';
import '../models/imported_repository_context.dart';
import '../models/imported_advisory_record.dart';
import '../models/imported_advisory_request.dart';
import '../models/project_inspection.dart';
import 'saved_linked_source_advisory_store.dart';
import 'imported_advisory_store.dart';
import 'imported_linked_commit_source_store.dart';
import 'public_git_ref_selection_store.dart';
import 'inspected_folder_store.dart';
import 'requirements_store.dart';
import 'record_storage.dart';

/// Specific captured-document ownership contract, not an arbitrary predicate or read set.
/// Implemented by the document workflow using its original typed capture identity.
abstract interface class ProjectInstructionAdvisoryCapture {
  ImportedDocumentContext get context;

  /// Identity comparison only; never grants read or planning authority.
  bool ownsDocumentReview(Object owner);
  String? get runtimeRaw;
  void requireCurrent(ProjectInspection inspection, RecordStorage records);
}

/// Exact source/public durable fences plus original view-owned document identity.
class SavedLinkedSourceDocumentAdvisoryStore extends ImportedAdvisoryStore {
  SavedLinkedSourceDocumentAdvisoryStore({
    required this.source,
    required this.documents,
    required this.context,
    required this.inspection,
  }) : super(source.records) {
    if (context.source.recordJson != source.context.recordJson ||
        context.documents.recordJson != documents.context.recordJson ||
        inspection.root != context.root) {
      throw StateError('Joint advisory inputs do not match.');
    }
    _requireDocuments();
  }
  final SavedLinkedSourceAdvisoryStore source;
  final ProjectInstructionAdvisoryCapture documents;
  final SavedLinkedSourceDocumentContext context;
  final ProjectInspection inspection;
  String get _sourceKey => ImportedLinkedCommitSourceStore.key(context.root);
  Set<String> get _keys => {
    InspectedFolderStore.key,
    RequirementsStore.key(InspectedFolderStore.workspaceId(context.root)),
    'studio.localModel.v1',
    ImportedAdvisoryStore.key(context.root),
    _sourceKey,
    'studio.runtimeSetup.v1',
    if (source.publicTarget != null)
      PublicGitRefSelectionStore.key(context.root),
  };
  void _requireDocuments() {
    if (records is! ConditionalRecordStorage) {
      throw StateError('Atomic joint advisory storage is unavailable.');
    }
    documents.requireCurrent(inspection, records);
  }

  @override
  ({ImportedAdvisoryRequest request, Map<String, String?> inputs}) prepare(
    ProjectInspection inspection,
    ImportedRepositoryContext context,
    String question,
    ImportedAdvisoryRecord? expected,
  ) {
    _requireDocuments();
    if (context is! SavedLinkedSourceDocumentContext ||
        context.recordJson != this.context.recordJson ||
        context.root != this.context.root ||
        inspection.root != this.inspection.root) {
      throw StateError('Joint advisory context changed.');
    }
    final base = source.prepare(inspection, source.context, question, expected);
    final request = ImportedAdvisoryRequest.prepare(
      question: question,
      context: context,
      config: base.request.config,
    );
    final inputs = Map<String, String?>.unmodifiable({
      ...base.inputs,
      'studio.runtimeSetup.v1': documents.runtimeRaw,
    });
    requireInputs(inputs);
    return (request: request, inputs: inputs);
  }

  @override
  void requireInputs(Map<String, String?> inputs) {
    _requireDocuments();
    if (inputs.length != _keys.length ||
        !inputs.keys.toSet().containsAll(_keys) ||
        inputs[_sourceKey] != source.historyRaw ||
        inputs['studio.runtimeSetup.v1'] != documents.runtimeRaw ||
        (source.publicTarget != null &&
            inputs[PublicGitRefSelectionStore.key(context.root)] !=
                source.publicTarget!.recordJson)) {
      throw StateError('Joint advisory read scope changed.');
    }
    super.requireInputs(inputs);
    _requireDocuments();
  }

  @override
  Future<void> save(
    ImportedAdvisoryRecord record,
    Map<String, String?> inputs,
    void Function() alive,
  ) async {
    if (record.root != context.root || record.contextDigest != context.digest) {
      throw StateError('Joint answer context changed.');
    }
    requireInputs(inputs);
    await super.save(record, inputs, alive);
    alive();
    requireInputs({
      ...inputs,
      ImportedAdvisoryStore.key(context.root): record.encode(),
    });
  }
}
