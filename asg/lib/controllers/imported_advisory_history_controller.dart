// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/imported_advisory_record.dart';
import '../services/imported_advisory_store.dart';
import 'base_controller.dart';

/// Reads historical answers without capturing source or creating a model client.
class ImportedAdvisoryHistoryController extends BaseController {
  ImportedAdvisoryHistoryController({required this.root, required this.store});

  bool _retired = false, _notifierDisposed = false;
  int _notificationDepth = 0;
  @override
  bool get isDisposed => _retired || super.isDisposed;
  @override
  void update() {
    if (isDisposed) return;
    _notificationDepth++;
    try {
      super.update();
    } finally {
      _notificationDepth--;
      _disposeNotifier();
    }
  }

  void _disposeNotifier() {
    if (!_retired || _notificationDepth != 0 || _notifierDisposed) return;
    _notifierDisposed = true;
    super.dispose();
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _disposeNotifier();
  }

  final String root;
  final ImportedAdvisoryStore store;
  ImportedAdvisoryRecord? _saved;
  String? _error;
  ImportedAdvisoryRecord? get saved => _saved;
  String? get error => _error;

  void load() {
    if (isDisposed) return;
    try {
      _saved = store.load(root);
      _error = null;
    } catch (_) {
      _error = 'Saved advisory answer could not be loaded. Previous data has not been overwritten.';
    }
    update();
  }
}
