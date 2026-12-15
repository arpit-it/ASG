// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'fixtures/source_review_fixture.dart';

void main() {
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
}
