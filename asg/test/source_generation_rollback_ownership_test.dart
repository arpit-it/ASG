// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/build_history_entry.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryRecords implements ConditionalRecordStorage {
  final values = <String, String>{
    'unrelated': 'preserved',
    'studio.planApproval.v1.working': 'retained approval bytes',
  };
  Completer<void>? entered, admission, committed, acknowledgment;
  void Function()? afterCommit;
  int commits = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    commits++;
    entered?.complete();
    await admission?.future;
    if (expected.entries.any((e) => values[e.key] != e.value)) {
      throw StateError('supplied CAS refusal');
    }
    authorize();
    values.addAll(updates);
    committed?.complete();
    await acknowledgment?.future;
    afterCommit?.call();
  }
}

class SuppliedHost implements GenerationHost {
  int starts = 0, disposals = 0, unexpected = 0;
  bool failStart = false;
  @override
  bool get supported => true;
  @override
  Future<Uri> startPreview(GeneratedProject value) async {
    starts++;
    if (failStart) throw StateError('supplied source refusal');
    return Uri.parse('http://127.0.0.1:123/supplied/');
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('unexpected execution');
  }
}

const project = StudioProject(
  id: 'working',
  name: 'Working',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
const definition = AppDefinition(
  title: 'Working',
  theme: 'green',
  elements: [
    AppElement(id: 'heading', kind: ElementKind.heading, label: 'Working'),
  ],
);
const key = 'studio.generation.v1.working';

class Fixture {
  final records = MemoryRecords(),
      old = SuppliedHost(),
      replacement = SuppliedHost();
  late final store = SourceGenerationStore(records);
  late final SourceGenerationController controller;
  late final GeneratedProject current;
  late final BuildHistoryEntry selected;
  late final Map<String, String> before;
  late final String published;
  int factories = 0;
  Future<void> seed() async {
    final ready = GeneratedProject(
      directory: '/supplied-ready',
      sdk: '/supplied-sdk',
      python: 'python3',
      sources: {'lib/main.dart': 'a' * 64},
      phase: SourceGenerationPhase.ready,
      steps: [
        for (final op in ['resolve', 'analyze', 'test', 'build'])
          GenerationStep(operation: op, exitCode: 0, output: 'supplied'),
      ],
      outputs: {'index.html': 'b' * 64, 'main.dart.js': 'c' * 64},
    );
    await store.save(project.id, ready);
    selected = store.history(project.id).single;
    current = ready.copy(
      phase: SourceGenerationPhase.failed,
      steps: [],
      outputs: {},
      failedOperation: 'resolve',
    );
    await store.save(project.id, current);
    before = Map.of(records.values);
    published = store.encodeRollback(project.id, selected);
    controller = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: old,
      createRollbackHost: () {
        factories++;
        return replacement;
      },
    );
    expect(controller.available, true);
    expect(controller.result!.toJson(), current.toJson());
  }

  Future<bool> rollback({GeneratedProject? expected, bool confirmed = true}) =>
      controller.rollback(
        selected,
        expectedWorking: expected ?? current,
        confirmed: confirmed,
      );
  void noExecution() {
    expect(old.unexpected, 0);
    expect(replacement.unexpected, 0);
  }
}

void main() {
  test(
    'withdrawal before original CAS admission retains every original byte',
    () async {
      final f = Fixture();
      await f.seed();
      f.records.entered = Completer();
      f.records.admission = Completer();
      final pending = f.rollback();
      await f.records.entered!.future;
      expect(f.controller.host, same(f.old));
      expect(f.old.disposals, 0);
      expect(f.replacement.disposals, 0);
      f.controller.dispose();
      expect(f.old.disposals, 1);
      expect(f.replacement.disposals, 0);
      f.records.admission!.complete();
      expect(await pending, false);
      expect(f.records.values, f.before);
      expect(f.controller.host, same(f.old));
      expect(f.replacement.disposals, 1);
      expect(f.old.disposals, 1);
      f.noExecution();
    },
  );
  test(
    'legitimately committed ACK survives closure with exact publication bytes',
    () async {
      final f = Fixture();
      await f.seed();
      f.records.committed = Completer();
      f.records.acknowledgment = Completer();
      final pending = f.rollback();
      await f.records.committed!.future;
      final expected = {
        ...f.before,
        key: f.published,
        'studio.generationPrevious.v1.working': f.before[key]!,
      };
      expect(f.records.values, expected);
      expect(f.controller.host, same(f.old));
      f.controller.dispose();
      expect(f.old.disposals, 1);
      expect(f.replacement.disposals, 0);
      f.records.acknowledgment!.complete();
      expect(await pending, true);
      expect(f.records.values, expected);
      expect(f.controller.host, same(f.replacement));
      expect(f.controller.result!.toJson(), f.selected.project.toJson());
      // Observed requests, not an exactly-once host contract: close plus postcommit retirement.
      expect((f.old.disposals, f.replacement.disposals), (2, 1));
      f.noExecution();
    },
  );
  test('uncertain committed outcome retains both original owners until close without replay', () async {
    final f = Fixture();
    await f.seed();
    f.records.afterCommit = () {
      f.records.values[key] = '${f.records.values[key]} ';
      throw StateError('supplied delivery lost');
    };
    expect(await f.rollback(), false);
    final saved = Map.of(f.records.values);
    expect(f.controller.available, false);
    expect(f.controller.host, same(f.old));
    expect(f.controller.result!.toJson(), f.current.toJson());
    expect((f.old.disposals, f.replacement.disposals), (0, 0));
    expect(f.controller.error, contains('could not be confirmed'));
    expect(await f.rollback(), false);
    expect(f.records.commits, 1);
    expect(f.factories, 1);
    expect(f.records.values, saved);
    f.controller.dispose();
    await Future<void>.delayed(Duration.zero);
    expect((f.old.disposals, f.replacement.disposals), (1, 1));
    expect(f.records.values, saved);
    f.noExecution();
  });
  test('foreign history entry refuses before replacement creation', () async {
    final f = Fixture();
    await f.seed();
    final foreign = BuildHistoryEntry(
      recordedAt: null,
      project: GeneratedProject.fromJson({
        ...f.selected.project.toJson(),
        'directory': '/foreign-history',
      }),
    );
    expect(
      await f.controller.rollback(
        foreign,
        expectedWorking: f.current,
        confirmed: true,
      ),
      false,
    );
    expect(f.factories, 0);
    expect(f.replacement.starts, 0);
    expect(f.records.values, f.before);
    expect(f.records.commits, 0);
    f.noExecution();
    f.controller.dispose();
  });
  for (final refusal in ['consent', 'current', 'saved', 'CAS', 'source']) {
    test(
      '$refusal refusal preserves working and approval bytes without execution',
      () async {
        final f = Fixture();
        await f.seed();
        if (refusal == 'saved') {
          final changed =
              jsonDecode(f.records.values[key]!) as Map<String, dynamic>;
          changed['directory'] = '/different-working';
          f.records.values[key] = jsonEncode(changed);
        }
        if (refusal == 'source') f.replacement.failStart = true;
        if (refusal == 'CAS') {
          f.records.entered = Completer();
          f.records.admission = Completer();
        }
        final before = Map.of(f.records.values);
        final pending = f.rollback(
          confirmed: refusal != 'consent',
          expected: refusal == 'current' ? f.selected.project : null,
        );
        if (refusal == 'CAS') {
          await f.records.entered!.future;
          f.records.values[key] = '${f.records.values[key]} ';
          before[key] = f.records.values[key]!;
          f.records.admission!.complete();
        }
        expect(await pending, false);
        expect(f.records.values, before);
        expect(f.controller.host, same(f.old));
        expect(f.controller.result!.toJson(), f.current.toJson());
        expect(f.old.disposals, 0);
        expect(
          f.replacement.starts,
          ['source', 'CAS'].contains(refusal) ? 1 : 0,
        );
        f.noExecution();
        f.controller.dispose();
      },
    );
  }
}
