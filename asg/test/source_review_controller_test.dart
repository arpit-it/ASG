// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/model_connection_preset.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';

import 'fixtures/source_review_fixture.dart';

class _CachedRecords extends RecoveryRecords {
  bool stale = true;

  @override
  String? getString(String key) => stale && key == ModelSettingsStore.activeKey
      ? null
      : super.getString(key);
}

void main() {
  test('stale global settings refuse source capture until refreshed', () async {
    final data = await seed();
    final records = _CachedRecords()..values.addAll(data.records.values);
    await ModelSettingsStore(records)
        .save(const LocalModelConfig(baseUrl: 'http://127.0.0.1:9876/private'));
    final f = ReviewFixture(records, data.basis);
    addTearDown(f.controller.dispose);
    final before = Map.of(records.values);
    await f.request();
    expect(f.provider.requests, 0);
    expect(f.reads, 0);
    expect(f.controller.proposal, isNull);
    expect(f.controller.error, contains('Reopen ASG'));
    expect(f.controller.error, isNot(contains('private')));
    expect(records.values, before);

    records.stale = false;
    await f.request();
    expect(f.provider.requests, 1);
    expect(
      f.controller.proposal!.modelRequest!.model,
      LocalModelConfig.defaultModel,
    );
    expect(records.values, before);
  });
  test('explicit preset is independent of a stale global record', () async {
    final data = await seed();
    final records = _CachedRecords()..values.addAll(data.records.values);
    final settings = ModelSettingsStore(records);
    await settings.save(const LocalModelConfig(model: 'other-model'));
    await settings.savePresets([
      const ModelConnectionPreset(
        name: 'Coding',
        config: LocalModelConfig(baseUrl: 'http://127.0.0.1:9876/v1'),
      ),
    ]);
    final f = ReviewFixture(records, data.basis);
    addTearDown(f.controller.dispose);
    f.controller.choosePreset(f.controller.presets.single);
    final before = Map.of(records.values);
    await f.request();
    expect(f.provider.requests, 1);
    expect(
      f.controller.proposal!.modelRequest!.model,
      LocalModelConfig.defaultModel,
    );
    expect(records.values, before);
  });
  test('approval refresh cannot overlap two connection checks', () async {
    final f = await fixture();
    addTearDown(f.controller.dispose);
    late Future<void> second;
    void requestAgain() {
      f.controller.removeListener(requestAgain);
      second = f.request();
    }

    f.controller.addListener(requestAgain);
    await f.request();
    await second;
    expect(f.reads, 1);
    expect(f.provider.requests, 1);
    expect(f.controller.error, isNull);
  });
  for (final action in ['Stop', 'dispose', 'approval']) {
    test('held connection check respects $action before capture', () async {
      final f = await fixture();
      final entered = f.records.entered = Completer<void>();
      final admission = f.records.admission = Completer<void>();
      final pending = f.request();
      try {
        await entered.future.timeout(const Duration(seconds: 2));
        expect(f.controller.busy, true);
        expect(f.controller.canChooseConnection, false);
        if (action == 'Stop') await f.controller.cancel();
        if (action == 'dispose') f.controller.dispose();
        if (action == 'approval') {
          f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
          admission.complete();
        }
        final before = Map.of(f.records.values);
        await pending.timeout(const Duration(seconds: 2));
        expect(f.controller.busy, false);
        if (!admission.isCompleted) admission.complete();
        await Future<void>.delayed(Duration.zero);
        expect(f.reads, 0);
        expect(f.provider.requests, 0);
        expect(f.controller.proposal, isNull);
        expect(f.records.values, before);
      } finally {
        if (!admission.isCompleted) admission.complete();
        await pending;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    });
  }
  test('a later global edit preserves the already admitted request', () async {
    final f = await fixture();
    addTearDown(f.controller.dispose);
    final committed = f.records.committed = Completer<void>();
    final acknowledgment = f.records.acknowledgment = Completer<void>();
    final pending = f.request();
    try {
      await committed.future.timeout(const Duration(seconds: 2));
      expect(f.reads, 0);
      await ModelSettingsStore(f.records)
          .save(const LocalModelConfig(model: 'later-model'));
    } finally {
      acknowledgment.complete();
      await pending;
    }
    expect(f.provider.requests, 1);
    expect(
      f.controller.proposal!.modelRequest!.model,
      LocalModelConfig.defaultModel,
    );
    expect(ModelSettingsStore(f.records).load().model, 'later-model');
  });
  test(
    'actual approved proposer binds current task path approval and model',
    () async {
      final f = await fixture();
      final before = Map.of(f.records.values);
      await f.request();
      final proposal = f.controller.proposal!;
      expect(proposal.projectId, project.id);
      expect(proposal.boardTaskId, 'Tanalyze');
      expect(proposal.approval.matches(f.basis.evidence.approval), true);
      expect(proposal.proposal.changes.single.path, 'lib/main.dart');
      expect(proposal.proposal.changes.single.before, 'void main() {}');
      expect(proposal.modelRequest!.model, 'Qwen3.8-27B-4bit');
      expect(f.provider.requests, 1);
      expect(f.reads, 1);
      expect(f.prepares, 0);
      expect(f.hosts, 0);
      expect(f.records.values, before);
      if (!f.controller.isDisposed) f.controller.dispose();
    },
  );
  for (final refusal in ['task', 'path', 'approval', 'working']) {
    test('$refusal refusal starts no source capture or transport', () async {
      final f = await fixture();
      if (refusal == 'approval') {
        f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
      }
      if (refusal == 'working') {
        f.records.values['studio.generation.v1.${project.id}'] = 'changed';
      }
      final before = Map.of(f.records.values);
      await f.request(
        task: refusal == 'task' ? 'foreign' : 'Tanalyze',
        paths: refusal == 'path' ? ['lib/foreign.dart'] : ['lib/main.dart'],
      );
      expect(f.provider.requests, 0);
      expect(f.reads, 0);
      expect(f.controller.proposal, isNull);
      expect(f.records.values, before);
      if (!f.controller.isDisposed) f.controller.dispose();
    });
  }
  for (final withdrawal in ['approval', 'working', 'Stop', 'dispose']) {
    test(
      'held snapshot $withdrawal refuses late proposal and preserves complete records',
      () async {
        final f = await fixture();
        f.snapshot = Completer<void>();
        final pending = f.request();
        try {
          for (var n = 0; n < 50 && f.reads == 0; n++) {
            await Future<void>.delayed(Duration.zero);
          }
          expect(f.reads, 1);
          if (withdrawal == 'approval') {
            f.records.values['studio.planApproval.v1.${project.id}'] =
                'changed';
          }
          if (withdrawal == 'working') {
            f.records.values['studio.generation.v1.${project.id}'] = 'changed';
          }
          if (withdrawal == 'Stop') await f.controller.cancel();
          if (withdrawal == 'dispose' && !f.controller.isDisposed) {
            f.controller.dispose();
          }
          final before = Map.of(f.records.values);
          f.snapshot!.complete();
          await pending;
          expect(f.provider.requests, 0);
          expect(f.controller.proposal, isNull);
          expect(f.records.values, before);
        } finally {
          if (!f.snapshot!.isCompleted) f.snapshot!.complete();
          await pending;
          if (!f.controller.isDisposed) f.controller.dispose();
        }
      },
    );
  }
  test(
    'transport failure is private and preserves retained working bytes',
    () async {
      final f = await fixture();
      f.provider.fail = true;
      final before = Map.of(f.records.values);
      await f.request();
      expect(f.controller.proposal, isNull);
      expect(f.controller.error, isNot(contains('private')));
      expect(f.provider.requests, 1);
      expect(f.records.values, before);
      expect(f.hosts, 0);
      if (!f.controller.isDisposed) f.controller.dispose();
    },
  );
  test('separate candidate requires explicit folder consent and has no duplicate preparation', () async {
    final f = await fixture();
    await f.request();
    final before = Map.of(f.records.values);
    await f.controller.prepareCandidate();
    expect(f.prepares, 0);
    expect(f.picker.calls, 0);
    await f.controller.selectCandidateParent();
    expect(f.picker.calls, 1);
    f.preparing = Completer<void>();
    final pending = f.controller.prepareCandidate();
    try {
      for (var n = 0; n < 50 && f.prepares == 0; n++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(f.prepares, 1);
      await f.controller.prepareCandidate();
      expect(f.prepares, 1);
      f.preparing!.complete();
      await pending;
      expect(f.hosts, 1);
      expect(f.controller.candidateSession, isNotNull);
      expect(f.host.verifications, 0);
      expect(f.host.unexpected, 0);
      expect(f.records.values, before);
    } finally {
      if (!f.preparing!.isCompleted) f.preparing!.complete();
      await pending;
      if (!f.controller.isDisposed) f.controller.dispose();
    }
  });
  test(
    'valid no-change response creates no proposal and retains working map',
    () async {
      final f = await fixture();
      final before = Map.of(f.records.values);
      f.provider.noChanges = true;
      await f.request();
      expect(f.controller.proposal, isNull);
      expect(f.provider.requests, 1);
      expect(f.records.values, before);
      if (!f.controller.isDisposed) f.controller.dispose();
    },
  );
  for (final withdrawal in ['Stop', 'dispose']) {
    test('held transport $withdrawal ignores returned proposal', () async {
      final f = await fixture();
      f.provider.gate = Completer<void>();
      final before = Map.of(f.records.values);
      final pending = f.request();
      try {
        for (var n = 0; n < 50 && f.provider.requests == 0; n++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(f.provider.requests, 1);
        if (withdrawal == 'Stop') {
          await f.controller.cancel();
        } else {
          f.controller.dispose();
        }
        expect(f.provider.cancellations, greaterThanOrEqualTo(1));
        f.provider.gate!.complete();
        await pending;
        expect(f.controller.proposal, isNull);
        expect(f.records.values, before);
      } finally {
        if (!f.provider.gate!.isCompleted) f.provider.gate!.complete();
        await pending;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    });
  }
  test(
    'held candidate preparation rejects changed approval before host adoption',
    () async {
      final f = await fixture();
      await f.request();
      await f.controller.selectCandidateParent();
      f.preparing = Completer<void>();
      final pending = f.controller.prepareCandidate();
      try {
        for (var n = 0; n < 50 && f.prepares == 0; n++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(f.prepares, 1);
        f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
        final before = Map.of(f.records.values);
        f.preparing!.complete();
        await pending;
        expect(f.hosts, 0);
        expect(f.controller.candidateSession, isNull);
        expect(f.records.values, before);
      } finally {
        if (!f.preparing!.isCompleted) f.preparing!.complete();
        await pending;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    },
  );
  for (final action in ['Stop', 'dispose']) {
    test('picker busy notification $action admits no picker', () async {
      final f = await fixture();
      await f.request();
      final before = Map.of(f.records.values);
      final errors = <FlutterErrorDetails>[], previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      var acted = false;
      Future<void>? stopping;
      try {
        f.controller.addListener(() {
          if (!acted && f.controller.reviewBusy) {
            acted = true;
            if (action == 'Stop') {
              stopping = f.controller.cancel();
            } else {
              f.controller.dispose();
            }
          }
        });
        await f.controller.selectCandidateParent();
        await stopping;
        expect(acted, true);
        expect(errors, isEmpty);
        expect(f.picker.calls, 0);
        expect(f.controller.candidateParent, isNull);
        expect(f.prepares, 0);
        expect(f.records.values, before);
      } finally {
        FlutterError.onError = previous;
        if (!f.controller.isDisposed) f.controller.dispose();
      }
    });
  }
  for (final lateError in [false, true]) {
    test(
      'stopped pending picker ignores late ${lateError ? 'error' : 'folder'} and allows explicit retry',
      () async {
        final f = await fixture();
        await f.request();
        await f.controller.selectCandidateParent();
        expect(f.controller.candidateParent, '/supplied-parent');
        final before = Map.of(f.records.values);
        f.picker.gate = Completer<String?>();
        final pending = f.controller.selectCandidateParent();
        try {
          expect(f.picker.calls, 2);
          await f.controller.selectCandidateParent();
          expect(f.picker.calls, 2);
          await f.controller.cancel();
          final stoppedError = f.controller.error;
          if (lateError) {
            f.picker.gate!.completeError(
              StateError('private late picker failure'),
            );
          } else {
            f.picker.gate!.complete('/cancelled-parent');
          }
          await pending;
          expect(f.controller.candidateParent, '/supplied-parent');
          expect(f.controller.error, stoppedError);
          expect(f.prepares, 0);
          expect(f.hosts, 0);
          expect(f.records.values, before);
          f.picker.gate = null;
          f.picker.result = '/fresh-explicit-parent';
          await f.controller.selectCandidateParent();
          expect(f.picker.calls, 3);
          expect(f.controller.candidateParent, '/fresh-explicit-parent');
          expect(f.controller.error, isNull);
          expect(f.records.values, before);
        } finally {
          if (f.picker.gate != null && !f.picker.gate!.isCompleted) {
            f.picker.gate!.complete(null);
          }
          await pending;
          if (!f.controller.isDisposed) f.controller.dispose();
        }
      },
    );
  }
  for (final withdrawal in ['Stop', 'dispose', 'approval', 'working']) {
    test('host factory $withdrawal rejects newly returned owner', () async {
      final f = await fixture();
      await f.request();
      await f.controller.selectCandidateParent();
      f.onCreateHost = () {
        if (withdrawal == 'Stop') unawaited(f.controller.cancel());
        if (withdrawal == 'dispose') f.controller.dispose();
        if (withdrawal == 'approval') {
          f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
        }
        if (withdrawal == 'working') {
          f.records.values['studio.generation.v1.${project.id}'] = 'changed';
        }
      };
      final before = Map.of(f.records.values);
      await f.controller.prepareCandidate();
      final expected = Map.of(before);
      if (withdrawal == 'approval') {
        expected['studio.planApproval.v1.${project.id}'] = 'changed';
      }
      if (withdrawal == 'working') {
        expected['studio.generation.v1.${project.id}'] = 'changed';
      }
      expect((f.controller.candidateSession, f.host.disposals), (null, 1));
      expect(f.controller.candidate!.directory, '/candidate');
      expect(f.host.verifications, 0);
      expect(f.host.unexpected, 0);
      expect(f.records.values, expected);
      if (!f.controller.isDisposed) f.controller.dispose();
    });
  }
  test(
    'constructor record callback retirement cannot adopt returned child',
    () async {
      final f = await fixture();
      await f.request();
      await f.controller.selectCandidateParent();
      final before = Map.of(f.records.values);
      var triggered = false;
      f.onCreateHost = () {
        f.records.onRead = (key) {
          if (key.startsWith('studio.candidateChecks.v1.')) {
            f.records.onRead = null;
            triggered = true;
            f.controller.dispose();
          }
        };
      };
      await f.controller.prepareCandidate();
      expect(triggered, true);
      expect((f.controller.candidateSession, f.host.disposals), (null, 1));
      expect(f.host.verifications, 0);
      expect(f.records.values, before);
    },
  );
  test('old child disposal withdrawal refuses another factory', () async {
    final f = await fixture();
    await f.request();
    await f.controller.selectCandidateParent();
    await f.controller.prepareCandidate();
    final old = f.controller.candidateSession;
    expect(old, isNotNull);
    await f.controller.selectCandidateParent();
    f.nextHost = SuppliedHost();
    f.host.onDispose = () {
      f.records.values['studio.planApproval.v1.${project.id}'] = 'changed';
    };
    final before = Map.of(f.records.values);
    await f.controller.prepareCandidate();
    expect(f.hosts, 1);
    expect(f.nextHost!.disposals, 0);
    expect(old!.isDisposed, true);
    expect(f.records.values, {
      ...before,
      'studio.planApproval.v1.${project.id}': 'changed',
    });
    if (!f.controller.isDisposed) f.controller.dispose();
  });
  for (final failure in ['sync', 'async', 'reentry']) {
    test('rejected returned host cleanup isolates $failure', () async {
      final f = await fixture();
      await f.request();
      await f.controller.selectCandidateParent();
      final before = Map.of(f.records.values);
      f.host.cleanupFailure = failure;
      f.host.onDispose = () {
        if (failure == 'reentry') f.controller.dispose();
      };
      f.onCreateHost = f.controller.dispose;
      await f.controller.prepareCandidate();
      await Future<void>.delayed(Duration.zero);
      expect(f.host.disposals, 1);
      expect(f.host.verifications, 0);
      expect(f.host.unexpected, 0);
      expect(f.controller.candidateSession, isNull);
      expect(f.controller.candidate!.directory, '/candidate');
      expect(f.records.values, before);
    });
  }
  test(
    'throwing factory without a returned owner invents no cleanup identity',
    () async {
      final f = await fixture();
      await f.request();
      await f.controller.selectCandidateParent();
      final before = Map.of(f.records.values);
      f.onCreateHost = () => throw StateError('supplied factory failure');
      await f.controller.prepareCandidate();
      expect(f.hosts, 1);
      expect(f.host.disposals, 0);
      expect(f.controller.candidateSession, isNull);
      expect(f.controller.candidate!.directory, '/candidate');
      expect(f.records.values, before);
      f.controller.dispose();
      expect(f.host.disposals, 0);
    },
  );
}
