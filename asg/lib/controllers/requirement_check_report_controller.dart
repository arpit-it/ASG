// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../models/project.dart';
import '../models/artifact_inspection.dart';
import '../models/requirement_check_report.dart';
import '../services/requirement_artifact_inspector.dart';
import '../services/requirement_check_report_store.dart';
import '../services/requirement_named_test_runner.dart';
import '../services/named_test_session.dart';
import 'base_controller.dart';

class RequirementCheckReportController extends BaseController {
  RequirementCheckReportController(
    this.project,
    this.store, {
    ArtifactInspector? inspector,
    DateTime Function()? clock,
    NamedTestSession Function()? createNamedTestSession,
  }) : _inspector = inspector ?? RequirementArtifactInspector(),
       _clock = clock ?? DateTime.now,
       _namedTestRunner = RequirementNamedTestRunner(
         store,
         createSession: createNamedTestSession,
       );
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

  // Retire immediately; super.dispose runs once after active notifications.
  @override
  // ignore: must_call_super
  void dispose() {
    if (isDisposed) return;
    _retired = true;
    _revision++;
    _disposeNotifier();
  }

  final RequirementNamedTestRunner _namedTestRunner;
  bool _runningTest = false;
  bool get runningTest => _runningTest;
  String? _testNotice;
  String? get testNotice => _testNotice;

  Future<void> runNamedTest(String requirementId, String checkId) async {
    final selected = _report;
    if (isDisposed ||
        _runningTest ||
        _saving ||
        _inspecting ||
        selected == null) {
      return;
    }
    final revision = _revision;
    _runningTest = true;
    _testNotice =
        'Running $checkId. Saved inputs and files are checked around execution; acceptance remains unverified.';
    _error = null;
    update();
    try {
      await _namedTestRunner.run(
        project,
        selected,
        requirementId,
        checkId,
        authorized: () => !isDisposed && revision == _revision,
      );
      if (!isDisposed && revision == _revision) {
        load();
        if (!isDisposed) {
          _testNotice = 'Named-test result saved. Review the selected check below; acceptance remains unverified.';
        }
      }
    } on UnsupportedError {
      if (!isDisposed && revision == _revision) {
        _error = 'Confined named tests require a supported desktop host. Existing evidence was retained.';
        _testNotice = null;
      }
    } catch (_) {
      if (!isDisposed && revision == _revision) {
        _error = 'Named test could not be completed or saved. Existing evidence was retained. Reload approved evidence, verify current files and retry.';
        _testNotice = null;
      }
    } finally {
      _runningTest = false;
      update();
    }
  }

  final ArtifactInspector _inspector;
  final DateTime Function() _clock;
  final StudioProject project;
  final RequirementCheckReportStore store;
  RequirementCheckReport? _report;
  RequirementCheckReport? get report => _report;
  String? _error;
  String? get error => _error;
  bool _inspecting = false;
  bool get inspecting => _inspecting;
  RequirementArtifactObservation? _observation;
  ArtifactInspection? get inspection => _observation?.outcome;
  DateTime? get inspectedAt => _observation?.observedAt;
  String? get evidenceJson => _report?.evidenceWithInspection(_observation);
  String? _inspectionNotice;
  String? get inspectionNotice => _inspectionNotice;
  bool _saving = false;
  bool get saving => _saving;
  Future<void> recordManualObservation(
    String requirementId,
    String checkId,
    bool passed,
  ) async {
    final selected = _report;
    if (isDisposed ||
        _saving ||
        _inspecting ||
        _runningTest ||
        selected == null) {
      return;
    }
    _saving = true;
    final revision = _revision;
    update();
    try {
      await store.recordManualObservation(
        project,
        selected,
        requirementId,
        checkId,
        passed,
        _clock().toUtc(),
        authorized: () => !isDisposed && revision == _revision,
      );
      if (!isDisposed) load();
    } catch (_) {
      if (!isDisposed) {
        _error = 'Manual observation could not be saved. Existing evidence was retained. Reload current evidence and retry.';
      }
    } finally {
      _saving = false;
      update();
    }
  }

  int _revision = 0;
  void load() {
    if (isDisposed) return;
    _revision++;
    _observation = null;
    _inspectionNotice = null;
    _testNotice = null;
    try {
      _report = store.load(project);
      _error = null;
    } catch (_) {
      _report = null;
      _error = 'Saved review evidence is unavailable or unreadable. Records have not been changed. Check saved project data, then reload.';
    }
    update();
  }

  Future<void> inspectArtifacts() async {
    if (isDisposed || _inspecting || _saving || _runningTest) return;
    _inspecting = true;
    // Always inspect the current durable pointer, rather than an old screen.
    load();
    if (isDisposed) return;
    final selected = _report;
    final saved = selected?.savedProject;
    if (selected == null || saved == null) {
      _inspecting = false;
      update();
      return;
    }
    final revision = _revision;
    update();
    try {
      if (isDisposed) return;
      ArtifactInspection outcome;
      try {
        outcome = await _inspector.inspectArtifacts(saved);
      } catch (_) {
        outcome = ArtifactInspection.unavailable;
      }
      final observedAt = _clock().toUtc();
      if (isDisposed || revision != _revision) return;
      final current = store.load(project);
      _report = current;
      if (current.snapshotFingerprint != selected.snapshotFingerprint) {
        _inspectionNotice = 'Saved evidence changed during inspection. Current evidence was reloaded; inspect again.';
      } else {
        _observation = RequirementArtifactObservation(outcome, observedAt);
      }
    } catch (_) {
      // A newly corrupt record must clear the formerly successful report.
      load();
    } finally {
      if (!isDisposed) {
        _inspecting = false;
        update();
      }
    }
  }
}
