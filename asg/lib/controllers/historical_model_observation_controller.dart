// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import '../models/historical_model_observation.dart';
import '../services/historical_model_observation_store.dart';
import 'base_controller.dart';

class HistoricalModelObservationController extends BaseController {
  HistoricalModelObservationController({HistoricalModelObservationStore? store})
    : _store = store ?? HistoricalModelObservationStore();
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

  final HistoricalModelObservationStore _store;
  HistoricalModelObservation? _observation;
  HistoricalModelObservation? get observation => _observation;
  bool _loading = false;
  bool get loading => _loading;
  String? _error;
  String? get error => _error;

  Future<void> load() async {
    if (isDisposed || loading || observation != null) return;
    _loading = true;
    _error = null;
    update();
    try {
      if (isDisposed) return;
      final result = await _store.load();
      if (!isDisposed) _observation = result;
    } catch (_) {
      if (!isDisposed) _error = 'Historical observation unavailable. Retry loading the bundled report.';
    } finally {
      _loading = false;
      update();
    }
  }
}
