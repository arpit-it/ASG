// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'base_controller.dart';
import 'imported_linked_source_document_plan_controller.dart';
import '../services/saved_linked_source_document_plan_store.dart';
import 'project_instruction_controller.dart';
import 'imported_linked_commit_source_controller.dart';
import 'imported_advisory_controller.dart';
import '../models/project_inspection.dart';
import '../models/saved_linked_source_document_context.dart';
import '../services/inspected_folder_store.dart';
import '../services/requirements_store.dart';
import '../services/model_provider.dart';
import '../services/saved_linked_source_document_advisory_store.dart';

/// Coordinates explicit joint-context selection only; no model or file dispatch.
class ImportedLinkedSourceDocumentAdvisoryController extends BaseController {
  ImportedLinkedSourceDocumentAdvisoryController({
    required this.source,
    required this.documents,
    required this.inspection,
    this._createProvider,
  }) {
    if (source.isDisposed ||
        documents.isDisposed ||
        inspection.root != source.root ||
        documents.root != source.root ||
        !documents.ownsRecords(source.store.records)) {
      throw StateError('Matching source and document owners are required.');
    }
    source.addListener(_changed);
    documents.addListener(_changed);
  }
  final ImportedLinkedCommitSourceController source;
  final ProjectInstructionController documents;
  final ProjectInspection inspection;
  final ProviderFactory? _createProvider;
  bool _retired = false, _notifierPending = false;
  int _depth = 0;
  String? _error;
  @override
  bool get isDisposed => _retired || super.isDisposed;
  @override
  void update() {
    if (isDisposed) return;
    _depth++;
    try {
      super.update();
    } finally {
      _depth--;
      if (_depth == 0 && _notifierPending) {
        _notifierPending = false;
        super.dispose();
      }
    }
  }

  void _changed() {
    update();
  }

  bool get canPrepare =>
      !isDisposed &&
      !source.isDisposed &&
      source.canCreateAdvisory &&
      !documents.isDisposed &&
      documents.canPreparePlan &&
      !documents.confirming &&
      documents.error == null;
  String? get error => _error;
  ImportedAdvisoryController? prepareAdvisory({
    ProviderFactory? createProvider,
  }) {
    if (!canPrepare) return null;
    try {
      final selected = source.captureAdvisoryStore(inspection);
      if (selected == null || isDisposed) throw StateError('Source changed.');
      final capture = documents.captureAdvisory(inspection);
      final context = SavedLinkedSourceDocumentContext(
        source: selected.context,
        documents: capture.context,
        inspection: inspection,
        requirements: RequirementsStore(selected.records)
            .load(InspectedFolderStore.workspaceId(source.root)),
      );
      final store = SavedLinkedSourceDocumentAdvisoryStore(
        source: selected,
        documents: capture,
        context: context,
        inspection: inspection,
      );
      capture.requireCurrent(inspection, selected.records);
      if (!canPrepare) throw StateError('Review changed.');
      _error = null;
      return ImportedAdvisoryController(
        inspection: inspection,
        context: context,
        store: store,
        createProvider: createProvider ?? _createProvider,
      );
    } catch (_) {
      if (!isDisposed) {
        _error = 'Joint source and document context cannot be prepared. Review matching captures or select fewer bytes; the combined limit is 20 KiB.';
        update();
      }
      return null;
    }
  }

  ImportedLinkedSourceDocumentPlanController? preparePlan() {
    if (!canPrepare) return null;
    try {
      final selected = source.captureAdvisoryStore(inspection);
      if (selected == null || !canPrepare) throw StateError('Source changed.');
      final capture = documents.captureAdvisory(inspection);
      final context = SavedLinkedSourceDocumentContext(
        source: selected.context,
        documents: capture.context,
        inspection: inspection,
        requirements: RequirementsStore(selected.records)
            .load(InspectedFolderStore.workspaceId(source.root)),
      );
      final selection = SavedLinkedSourceDocumentAdvisoryStore(
        source: selected,
        documents: capture,
        context: context,
        inspection: inspection,
      );
      capture.requireCurrent(inspection, selected.records);
      if (!canPrepare) throw StateError('Review changed.');
      final plan = ImportedLinkedSourceDocumentPlanController(
        source: source,
        documents: documents,
        inspection: inspection,
        store: SavedLinkedSourceDocumentPlanStore(selection: selection),
      );
      _error = null;
      return plan;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Joint plan cannot be prepared. Review matching source and document captures; the combined limit is 20 KiB.';
        update();
      }
      return null;
    }
  }

  @override
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    source.removeListener(_changed);
    documents.removeListener(_changed);
    documents.dispose();
    if (_depth == 0) {
      super.dispose();
    } else {
      _notifierPending = true;
    }
  }
}
