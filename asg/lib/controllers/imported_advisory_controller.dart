// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/imported_advisory_request.dart';
import '../models/imported_advisory_record.dart';
import '../models/imported_repository_context.dart';
import '../models/project_inspection.dart';
import '../models/saved_diagnostics_advisory_context.dart';
import '../services/imported_advisory_store.dart';
import '../services/local_model.dart';
import '../services/model_provider.dart';
import 'base_controller.dart';

class ImportedAdvisoryController extends BaseController {
  ImportedAdvisoryController({
    required this.inspection,
    required this.context,
    required this.store,
    ProviderFactory? createProvider,
    this.requestLimit = const Duration(minutes: 3),
    this.cleanupLimit = const Duration(seconds: 2),
  }) : _createProvider =
           createProvider ??
           ((config) => LocalModelProvider(
             config,
             maxTokens: config.chatOutputTokens,
             totalTimeout: requestLimit,
           ));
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

  final ProjectInspection inspection;
  final ImportedRepositoryContext context;
  final ImportedAdvisoryStore store;
  final ProviderFactory _createProvider;
  final Duration requestLimit, cleanupLimit;
  static ImportedAdvisoryController? _owner;

  // A disposed connection owner cannot notify other open screens itself.
  static Object _connection = Object();
  static final _sharedState = ValueNotifier<Object>(_connection);

  static void _releaseOwner() {
    _owner = null;
    _connection = Object();
  }

  Listenable get sharedCleanupChanges => _sharedState;

  static void _refreshSharedCleanup() {
    final owner = _owner;
    _sharedState.value = owner != null && owner.isDisposed && !owner.busy
        ? owner._cleanupFailure ?? _connection
        : _connection;
  }

  bool ready = false,
      busy = false,
      loadingHistory = false,
      confirming = false,
      saving = false,
      cleanupUncertain = false;
  String? error;
  static const _ownershipWarning =
      'Another imported advisory request still owns its app connection. Stop or wait for it.';
  Object? _warningConnection;

  String? get visibleError {
    if (error == _ownershipWarning &&
        !identical(_warningConnection, _connection)) {
      return null;
    }
    if (error == _cleanupWarning && !canRetryStop) return null;
    return error;
  }

  String draft = '';
  ImportedAdvisoryRecord? saved, unsaved;
  Map<String, String?>? _inputs;
  Object? _activeQuestion;
  ModelProvider? _provider;
  StreamSubscription<String>? _subscription;
  Completer<void>? _done;
  Future<void>? _closing;
  bool _closeSettled = false, _stopped = false;
  bool get canRetryStop =>
      cleanupUncertain || (_owner?.isDisposed == true && _owner?.busy == false);
  bool get canAsk =>
      ready && !isDisposed && !busy && !cleanupUncertain && unsaved == null;

  // The folder shares one advisory answer across all captured contexts.
  bool get diagnosticAnswerMismatch {
    final answer = saved;
    return context is SavedDiagnosticsAdvisoryContext &&
        answer != null &&
        answer.contextDigest != context.digest;
  }

  bool get canReviewDraft =>
      canAsk && saved != null && !diagnosticAnswerMismatch;

  bool get canLoad =>
      !isDisposed && !busy && unsaved == null && !cleanupUncertain;

  Future<void> load() async {
    if (!canLoad) return;
    busy = true;
    loadingHistory = true;
    try {
      final pending = store.refresh(inspection.root);
      if (pending != null) {
        update();
        await pending;
        if (isDisposed) return;
      }
      saved = store.load(inspection.root);
      ready = true;
      error = null;
    } catch (_) {
      if (isDisposed) return;
      ready = false;
      error = 'Saved advisory answer could not be loaded. Previous data has not been overwritten.';
    }
    loadingHistory = false;
    busy = false;
    update();
  }

  void _alive() {
    if (isDisposed || _stopped) {
      throw StateError('Advisory request no longer active.');
    }
  }

  Future<void> ask(
    String question, {
    required Future<bool> Function(ImportedAdvisoryRequest) confirm,
  }) async {
    if (!canAsk) return;
    if (_owner != null) {
      _warningConnection = _connection;
      error = _ownershipWarning;
      update();
      return;
    }
    _owner = this;
    _activeQuestion = Object();
    busy = true;
    confirming = true;
    _stopped = false;
    error = null;
    draft = '';
    update();
    try {
      _alive();
      final prepared = store.prepare(inspection, context, question, saved);
      _inputs = prepared.inputs;
      if (!await confirm(prepared.request)) return;
      _alive();
      await store.authorize(prepared.inputs, _alive);
      _alive();
      confirming = false;
      update();
      _alive();
      final provider = _createProvider(prepared.request.config);
      _provider = provider;
      update();
      _alive();
      store.requireInputs(prepared.inputs);
      final completed = Completer<void>();
      _done = completed;
      final buffer = StringBuffer();
      _subscription = provider
          .generate(prepared.request.prompt)
          .listen(
            (text) {
              if (isDisposed || _stopped || completed.isCompleted) return;
              if (text.length >
                  ImportedAdvisoryRecord.answerLimit - buffer.length) {
                completed.completeError(
                  StateError('Advisory answer exceeded limit.'),
                );
                return;
              }
              buffer.write(text);
              draft = buffer.toString();
              update();
            },
            onError: (Object failure, StackTrace stack) {
              if (!completed.isCompleted) {
                completed.completeError(failure, stack);
              }
            },
            onDone: () {
              if (!completed.isCompleted) completed.complete();
            },
          );
      await completed.future.timeout(requestLimit);
      _alive();
      store.requireInputs(prepared.inputs);
      final identity = provider is ModelResponseIdentityProvider
          ? provider.completedResponseModel
          : null;
      if (identity != prepared.request.config.model) {
        throw StateError('Advisory response identity is unavailable.');
      }
      unsaved = ImportedAdvisoryRecord.complete(
        prepared.request,
        buffer.toString(),
        identity!,
      );
      draft = '';
      await _persist();
    } catch (failure) {
      if (!isDisposed && !_stopped) {
        if (unsaved != null) {
          error = 'Answer save could not be confirmed. It may already have been saved. The completed answer is retained here as a local copy. Retry saving without another model request. Copy this answer before discarding the local copy. Reopen to check saved data.';
        } else if (failure is ModelOutputLimitFailure) {
          error = 'The local model reached the answer limit. Shorten the question or choose a higher supported output budget, then retry. Previous saved answer remains.';
        } else {
          error = 'Advisory request failed or inputs changed. Check the captured context, local model, limits and response identity, then retry. Previous saved answer remains.';
        }
      }
    } finally {
      if (_done?.isCompleted == false) _done!.complete();
      _done = null;
      _activeQuestion = null;
      confirming = false;
      draft = '';
      await _cleanup();
      if (!cleanupUncertain && identical(_owner, this)) _releaseOwner();
      busy = false;
      saving = false;
      _refreshSharedCleanup();
      if (!isDisposed) update();
    }
  }

  Future<void> _persist() async {
    _alive();
    saving = true;
    update();
    _alive();
    final record = unsaved!;
    await store.save(record, _inputs!, _alive);
    if (!isDisposed) {
      saved = record;
      unsaved = null;
      error = null;
    }
    saving = false;
  }

  Future<void> retrySaving() async {
    if (isDisposed || busy || cleanupUncertain || unsaved == null) return;
    busy = true;
    error = null;
    update();
    try {
      await _persist();
    } catch (_) {
      if (!isDisposed) error = 'Answer save could not be confirmed. It may already have been saved, or inputs may have changed. The completed answer is retained here as a local copy. Copy this answer before discarding the local copy. Reopen to check saved data before trying again.';
    } finally {
      if (!isDisposed) {
        busy = false;
        saving = false;
        update();
      }
    }
  }

  bool get _canStop =>
      _activeQuestion != null && !isDisposed && !_stopped && !saving;

  /// Confirmation and streaming belong to one question, even before repaint.
  void Function()? get stopAction {
    if (!_canStop) return null;
    final question = _activeQuestion;
    return () {
      if (identical(question, _activeQuestion)) stop();
    };
  }

  void stop() {
    if (!_canStop) return;
    _stopped = true;
    draft = '';
    error = 'Stopped. Partial answer discarded; saved answer retained. Server inference may continue.';
    if (_done?.isCompleted == false) _done!.complete();
    update();
  }

  Future<void> _cleanup() async {
    final p = _provider, s = _subscription;
    if (p == null && s == null) return;
    if (_closing == null) {
      _closeSettled = false;
      _closing =
          Future.wait<void>([
            if (p != null) Future<void>.sync(p.cancel),
            if (s != null) Future<void>.sync(s.cancel),
          ]).then<void>(
            (_) {
              _closeSettled = true;
            },
            onError: (Object e, StackTrace st) {
              _closeSettled = true;
              Error.throwWithStackTrace(e, st);
            },
          );
    }
    try {
      await _closing!.timeout(cleanupLimit);
      _provider = null;
      _subscription = null;
      _closing = null;
      cleanupUncertain = false;
    } catch (_) {
      if (_closeSettled) _closing = null;
      _cleanupFailure = Object();
      cleanupUncertain = true;
      if (!isDisposed) error = _cleanupWarning;
    }
  }

  static const _cleanupWarning =
      'App connection cleanup is unconfirmed. Retry Stop before another advisory request. Server inference may continue.';
  Object? _cleanupFailure;

  // One controller can own several failed cleanups over its lifetime.
  Future<void> Function()? get retryStopAction {
    if (isDisposed || busy || !canRetryStop) return null;
    final owner = cleanupUncertain ? this : _owner!;
    final failure = owner._cleanupFailure;
    return () async {
      if (!identical(owner, _owner) ||
          !identical(failure, owner._cleanupFailure)) {
        return;
      }
      await retryStop();
    };
  }

  Future<void> retryStop() async {
    if (isDisposed || busy || !canRetryStop) return;
    final owner = cleanupUncertain ? this : _owner!;
    busy = true;
    update();
    await owner._cleanup();
    if (owner.cleanupUncertain) {
      if (!isDisposed) error = _cleanupWarning;
    } else {
      // Only one caller releases the connection, but every waiter recovers.
      if (identical(_owner, owner)) _releaseOwner();
      if (!isDisposed) error = unsaved == null ? null : 'Completed answer retained. Retry saving without another model request.';
    }
    _refreshSharedCleanup();
    if (!isDisposed) {
      busy = false;
      update();
    }
  }

  void discardUnsaved() {
    if (isDisposed || busy || cleanupUncertain) return;
    unsaved = null;
    _inputs = null;
    error = null;
    update();
  }

  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _stopped = true;
    if (_done?.isCompleted == false) _done!.complete();
    // A pending dialog has no app connection; stale consent cannot dispatch.
    if (_provider == null && identical(_owner, this)) {
      _releaseOwner();
      scheduleMicrotask(_refreshSharedCleanup);
    }
    // The owning ask retains any connection lease until cleanup settles.
    if (!busy) {
      unawaited(
        _cleanup().then((_) {
          if (!cleanupUncertain && identical(_owner, this)) _releaseOwner();
          _refreshSharedCleanup();
        }),
      );
    }
    _disposeNotifier();
  }
}
