// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import '../models/requirements_board.dart';
import '../services/requirements_store.dart';
import 'base_controller.dart';

class RequirementsController extends BaseController {
  RequirementsController(this.projectId, this.store);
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

  // Superclass teardown occurs once after the owner's notification unwinds.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _disposeNotifier();
  }

  final String projectId;
  final RequirementsStore store;
  RequirementsBoard? _board;
  RequirementsBoard? get board => _board;
  bool _busy = false;
  bool get busy => _busy;
  String? _error;
  String? get error => _error;
  void load() {
    if (busy || isDisposed) return;
    try {
      _board = store.load(projectId);
      _error = null;
    } catch (_) {
      _board = null;
      _error = 'Saved requirements are unreadable. Records have not been overwritten. Check local storage or restore valid records, then Retry loading.';
    }
    update();
  }

  Future<bool> _save(
    RequirementsBoard draft, {
    bool preserveUnchanged = false,
  }) async {
    if (busy || isDisposed || _board == null) return false;
    // Only this pure model validation owns the messages shown to the user.
    // Storage exceptions can embed private records, paths or backend details.
    try {
      draft.validate();
    } on FormatException catch (error) {
      _error = error.message;
      update();
      return false;
    }
    _busy = true;
    _error = null;
    update();
    try {
      if (isDisposed) return false;
      final saved = await store.save(
        projectId,
        _board!,
        draft,
        preserveUnchanged: preserveUnchanged,
        authorize: () {
          if (isDisposed) throw StateError('Requirements owner is retired.');
        },
      );
      if (isDisposed) return false;
      _board = saved;
      return true;
    } catch (_) {
      if (!isDisposed) {
        _error = 'Requirements could not be saved. Check local storage and retry. Reopen the board if another editor changed it; your last loaded revision is retained.';
      }
      return false;
    } finally {
      _busy = false;
      update();
    }
  }

  // Reopening or changing a prerequisite reopens every dependent, transitively.
  List<DevelopmentTask> _reopen(
    List<DevelopmentTask> tasks,
    Set<String> affected,
  ) {
    bool changed;
    do {
      changed = false;
      for (final t in tasks) {
        if (!affected.contains(t.id) && t.dependencies.any(affected.contains)) {
          affected.add(t.id);
          changed = true;
        }
      }
    } while (changed);
    return [
      for (final t in tasks)
        affected.contains(t.id) ? t.withStatus(TaskStatus.queued) : t,
    ];
  }

  Future<bool> saveRequirement(
    ProjectRequirement requirement, {
    bool editing = false,
  }) async {
    if (busy || isDisposed) return false;
    final current = _board;
    if (current == null) return false;
    if (!editing && current.requirements.any((r) => r.id == requirement.id)) {
      _error = 'Requirement ID already exists. Use Edit to change it.';
      update();
      return false;
    }
    ProjectRequirement? previous;
    for (final value in current.requirements) {
      if (value.id == requirement.id) previous = value;
    }
    final unchanged =
        editing &&
        previous != null &&
        jsonEncode(previous.toJson()) == jsonEncode(requirement.toJson());
    final affected = current.tasks
        .where((t) => t.requirementId == requirement.id)
        .map((t) => t.id)
        .toSet();
    return _save(
      RequirementsBoard(
        requirements: [
          for (final r in current.requirements)
            if (r.id == requirement.id) requirement else r,
          if (previous == null) requirement,
        ],
        tasks: unchanged ? current.tasks : _reopen(current.tasks, affected),
      ),
      preserveUnchanged: editing,
    );
  }

  Future<bool> saveTask(DevelopmentTask task, {bool editing = false}) async {
    if (busy || isDisposed) return false;
    final current = _board;
    if (current == null) return false;
    if (!editing && current.tasks.any((t) => t.id == task.id)) {
      _error = 'Task ID already exists. Use Edit to change it.';
      update();
      return false;
    }
    final previous = current.tasks.where((t) => t.id == task.id).firstOrNull;
    final unchanged =
        editing &&
        previous != null &&
        jsonEncode(previous.toJson()) == jsonEncode(task.toJson());
    final tasks = [
      for (final t in current.tasks)
        if (t.id == task.id) task else t,
      if (previous == null) task,
    ];
    final scopeChanged =
        previous != null &&
        (previous.requirementId != task.requirementId ||
            previous.title != task.title ||
            previous.dependencies.join(',') != task.dependencies.join(','));
    return _save(
      RequirementsBoard(
        requirements: current.requirements,
        tasks: unchanged
            ? current.tasks
            : task.status == TaskStatus.queued || scopeChanged
            ? _reopen(tasks, {task.id})
            : tasks,
      ),
      preserveUnchanged: editing,
    );
  }
}
