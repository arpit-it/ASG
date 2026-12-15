// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/controllers/saved_candidate_recovery_controller.dart';

import 'fixtures/saved_candidate_recovery_fixture.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('opening owns distinct supplied inspectors and leaves all durable records untouched', () async {
    final seeded = await f.seed(),
        working = f.SuppliedHost(),
        candidate = f.SuppliedHost();
    var factories = 0;
    final c = f.owner(
      seeded.records,
      seeded.session,
      () => factories++ == 0 ? working : candidate,
    );
    final before = Map.of(seeded.records.values);
    await c.open();
    expect(c.error, null);
    expect(c.candidate, isNotNull);
    expect(c.actionsEnabled, true);
    expect(working.inspected, ['/working']);
    expect(candidate.inspected, ['/candidate']);
    expect(factories, 2);
    expect(seeded.records.values, before);
    await c.open();
    expect(factories, 2);
    expect(seeded.records.values, before);
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(working.disposals, 1);
    expect(candidate.disposals, 1);
    expect(working.unexpected + candidate.unexpected, 0);
  });
  for (final held in [0, 1]) {
    test(
      'closing pending original inspector $held denies late adoption and retains full saved map',
      () async {
        final seeded = await f.seed(),
            working = f.SuppliedHost(),
            candidate = f.SuppliedHost();
        final gate = Completer<void>();
        (held == 0 ? working : candidate).inspection = gate;
        var factories = 0;
        final c = f.owner(
          seeded.records,
          seeded.session,
          () => factories++ == 0 ? working : candidate,
        );
        final before = Map.of(seeded.records.values);
        final pending = c.open();
        while ((held == 0 ? working : candidate).inspected.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        c.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(working.disposals, 1);
        expect(candidate.disposals, 1);
        gate.complete();
        await pending;
        expect(c.candidate, null);
        expect(c.actionsEnabled, false);
        expect(seeded.records.values, before);
        await c.open();
        expect(factories, 2);
        c.dispose();
        expect(working.disposals, 1);
        expect(candidate.disposals, 1);
      },
    );
  }
  test('source approval withdrawal between inspections preserves working output and refuses candidate adoption', () async {
    final seeded = await f.seed(),
        working = f.SuppliedHost()..inspection = Completer<void>(),
        candidate = f.SuppliedHost();
    var factories = 0;
    final c = f.owner(
      seeded.records,
      seeded.session,
      () => factories++ == 0 ? working : candidate,
    );
    final original =
        seeded.records.values['studio.generation.v1.${f.project.id}'];
    final pending = c.open();
    while (working.inspected.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    seeded.records.values['studio.planApproval.v1.${f.project.id}'] = 'changed';
    final changed = Map.of(seeded.records.values);
    working.inspection!.complete();
    await pending;
    expect(c.candidate, null);
    expect(c.actionsEnabled, false);
    expect(candidate.inspected, isEmpty);
    expect(working.disposals, 1);
    expect(candidate.disposals, 1);
    expect(seeded.records.values, changed);
    expect(
      seeded.records.values['studio.generation.v1.${f.project.id}'],
      original,
    );
    c.dispose();
  });
  for (final shared in [false, true]) {
    test(
      '${shared ? 'shared' : 'unsupported'} supplied host refuses read admission and drains only original instances',
      () async {
        final seeded = await f.seed(),
            working = f.SuppliedHost(),
            candidate = f.SuppliedHost();
        if (!shared) working.available = false;
        var factories = 0;
        final c = f.owner(seeded.records, seeded.session, () {
          factories++;
          return shared || factories == 1 ? working : candidate;
        });
        final before = Map.of(seeded.records.values);
        await c.open();
        expect(c.candidate, null);
        expect(c.actionsEnabled, false);
        expect(working.inspected, isEmpty);
        expect(candidate.inspected, isEmpty);
        expect(working.disposals, 1);
        expect(candidate.disposals, shared ? 0 : 1);
        expect(seeded.records.values, before);
        c.dispose();
      },
    );
  }
  for (final boundary in ['factory', 'supported']) {
    test(
      'closure during $boundary callback cannot admit late hosts or inspections',
      () async {
        final seeded = await f.seed(),
            working = f.SuppliedHost(),
            candidate = f.SuppliedHost();
        var factories = 0;
        late final SavedCandidateRecoveryController c;
        c = f.owner(seeded.records, seeded.session, () {
          factories++;
          if (boundary == 'factory' && factories == 1) c.dispose();
          return factories == 1 ? working : candidate;
        });
        if (boundary == 'supported') {
          working.onSupport = () {
            c.dispose();
          };
        }
        final before = Map.of(seeded.records.values);
        await c.open();
        await Future<void>.delayed(Duration.zero);
        expect(c.isDisposed, true);
        expect(c.candidate, null);
        expect(factories, boundary == 'factory' ? 1 : 2);
        expect(working.disposals, 1);
        expect(candidate.disposals, boundary == 'factory' ? 0 : 1);
        expect(working.inspected, isEmpty);
        expect(candidate.inspected, isEmpty);
        expect(seeded.records.values, before);
        c.dispose();
      },
    );
  }
  test(
    'failed read retains original history and private diagnostics do not leak',
    () async {
      final seeded = await f.seed(),
          working = f.SuppliedHost()..inspection = Completer<void>(),
          candidate = f.SuppliedHost();
      var factories = 0;
      final c = f.owner(
        seeded.records,
        seeded.session,
        () => factories++ == 0 ? working : candidate,
      );
      final before = Map.of(seeded.records.values);
      final pending = c.open();
      while (working.inspected.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      working.inspection!.completeError(
        StateError('PRIVATE_SOURCE /private/fixture'),
      );
      await pending;
      expect(c.candidate, null);
      expect(c.error, isNotNull);
      expect(c.error, isNot(contains('PRIVATE_SOURCE')));
      expect(candidate.inspected, isEmpty);
      expect(working.disposals, 1);
      expect(candidate.disposals, 1);
      expect(seeded.records.values, before);
      c.dispose();
    },
  );
}
