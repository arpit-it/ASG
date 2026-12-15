// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/imported_source_proposal_controller.dart';
import 'package:asg/controllers/imported_commit_proposal_controller.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/imported_source_context.dart';
import 'package:asg/models/imported_commit_context.dart';
import 'package:asg/models/imported_commit_source_observation.dart';
import 'package:asg/models/project_source_observation.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/requirements_board.dart';
import 'package:asg/services/imported_plan_store.dart';
import 'package:asg/services/imported_source_proposal_store.dart';
import 'package:asg/services/imported_commit_proposal_store.dart';
import 'package:asg/services/inspected_folder_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/record_storage.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

ProjectInspection finding() => ProjectInspection(
  root: '/project',
  packageName: 'example',
  dartSdk: '^3.0.0',
  runners: ['web'],
);
ImportedSourceContext capturedSourcePlan({String text = 'Synthetic source'}) {
  final data = utf8.encode(text);
  return ImportedSourceContext.capture(
    inspection: finding(),
    requirements: RequirementsBoard(),
    request: ProjectSourceReadRequest(
      root: '/project',
      python: '/python',
      selectedPaths: ['lib/main.dart'],
    ),
    observation: ProjectSourceObservation.fromJson(
      jsonEncode({
        'version': 1,
        'scope': 'project-source-files',
        'status': 'observed',
        'reason': null,
        'source_verified': false,
        'selected_paths': ['lib/main.dart'],
        'files': [
          {
            'path': 'lib/main.dart',
            'byte_length': data.length,
            'sha256': sha256.convert(data).toString(),
            'content_base64': base64Encode(data),
          },
        ],
      }),
    ),
  );
}

ImportedCommitContext capturedCommitPlan({
  String text = 'Synthetic source',
  Map<String, String>? texts,
}) {
  final selected = texts ?? {'lib/main.dart': text};
  final request = ImportedCommitReadRequest(
    root: '/project',
    python: '/trusted/python',
    commit: 'a' * 40,
    selectedPaths: selected.keys.toList(),
  );
  final observation = ImportedCommitSourceObservation.fromJson(
    jsonEncode({
      'version': 1,
      'scope': 'imported-commit-source',
      'status': 'observed',
      'reason': null,
      'root': request.root,
      'commit': request.commit,
      'selected_paths': request.selectedPaths,
      'tree': 'b' * 40,
      'manifest_sha256': 'c' * 64,
      'manifest_files': selected.length,
      'source_verified': false,
      'working_tree': 'unknown',
      'conflict': 'unknown',
      'files': [
        for (final e in selected.entries)
          (() {
            final bytes = utf8.encode(e.value);
            return {
              'path': e.key,
              'mode': '100644',
              'git_blob': sha1.convert([
                ...utf8.encode('blob ${bytes.length}\u0000'),
                ...bytes,
              ]).toString(),
              'byte_length': bytes.length,
              'sha256': sha256.convert(bytes).toString(),
              'content_base64': base64Encode(bytes),
            };
          })(),
      ],
    }),
  );
  return ImportedCommitContext.capture(
    inspection: ProjectInspection(
      root: '/project',
      packageName: 'example',
      dartSdk: '^3.0.0',
      runners: ['web'],
    ),
    requirements: RequirementsBoard(),
    request: request,
    observation: observation,
  );
}

class Records implements ConditionalRecordStorage {
  Records(this.durable) : cache = Map.of(durable);
  final Map<String, String> durable, cache;
  Completer<void>? entered, gate;
  int writes = 0;
  Map<String, String>? lastUpdate;
  @override
  String? getString(String key) => cache[key];
  @override
  Future<bool> setString(String key, String value) async {
    durable[key] = value;
    cache[key] = value;
    return true;
  }

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    if (updates.isNotEmpty && gate != null) {
      entered!.complete();
      await gate!.future.timeout(const Duration(seconds: 3));
    }
    if (expected.entries.any((e) => durable[e.key] != e.value)) {
      throw StateError('PRIVATE_DURABLE_CONFLICT');
    }
    authorize();
    if (updates.isNotEmpty) {
      writes++;
      lastUpdate = Map.of(updates);
    }
    durable.addAll(updates);
    cache.addAll(updates);
  }
}

void main() {
  for (final commit in [false, true]) {
    for (final mutation in ['none', 'plan', 'requirements', 'folder']) {
      test(
        '${commit ? 'commit' : 'source'} proposal durable admission $mutation',
        () async {
          final sourceContext = capturedSourcePlan(),
              commitContext = capturedCommitPlan();
          final planKey = ImportedPlanStore.key('/project');
          final records = Records({
            InspectedFolderStore.key: jsonEncode(['/project']),
            planKey: jsonEncode(
              ImportedPlan(
                text: 'Reviewed replacement',
                context: commit
                    ? commitContext.recordJson
                    : sourceContext.recordJson,
                approved: true,
                recordedAt: DateTime.utc(2026),
              ).toJson(),
            ),
            'working': 'UNCHANGED',
            'unrelated': 'UNCHANGED',
          });
          dynamic create(Records r) => commit
              ? ImportedCommitProposalController(
                  inspection: finding(),
                  context: commitContext,
                  store: ImportedCommitProposalStore(r),
                )
              : ImportedSourceProposalController(
                  inspection: finding(),
                  context: sourceContext,
                  store: ImportedSourceProposalStore(r),
                );
          final dynamic controller = create(records);
          try {
            await controller.load();
            expect(controller.canPreview, isTrue);
            await controller.preview('lib/main.dart', 'First replacement');
            await controller.save(controller.proposal);
            final String prior = controller.saved.encode();
            final target = commit
                ? ImportedCommitProposalStore.key('/project')
                : ImportedSourceProposalStore.key('/project');
            expect(records.durable[target], prior);
            await controller.preview('lib/main.dart', 'Second replacement');
            records.writes = 0;
            final before = Map.of(records.durable),
                cacheBefore = Map.of(records.cache);
            records.entered = Completer<void>();
            records.gate = Completer<void>();
            final Future<void> pending = controller.save(controller.proposal);
            try {
              await records.entered!.future.timeout(const Duration(seconds: 3));
              if (mutation == 'plan') {
                final plan = jsonDecode(
                  records.durable[planKey]!,
                ) as Map<String, dynamic>;
                plan['approved'] = false;
                records.durable[planKey] = jsonEncode(plan);
              } else if (mutation == 'requirements') {
                records.durable[RequirementsStore.key(
                  InspectedFolderStore.workspaceId('/project'),
                )] = jsonEncode(
                  RequirementsBoard(revision: 1).toJson(),
                );
              } else if (mutation == 'folder') {
                records.durable[InspectedFolderStore.key] = jsonEncode([
                  '/other',
                ]);
              }
              final winner = Map.of(records.durable);
              expect(records.cache, cacheBefore);
              records.gate!.complete();
              await pending;
              if (mutation == 'none') {
                final String saved = controller.saved.encode();
                expect(saved, isNot(prior));
                expect(records.durable, {...before, target: saved});
                expect(records.lastUpdate, {target: saved});
                expect(records.writes, 1);
                expect(controller.error, isNull);
              } else {
                expect(records.durable, winner);
                expect(records.writes, 0);
                expect(controller.saved.encode(), prior);
                expect(controller.proposal.replacement, 'Second replacement');
                expect(controller.error, isNotNull);
                expect(controller.error, isNot(contains('PRIVATE')));
                final freshRecords = Records(Map.of(records.durable));
                final dynamic fresh = create(freshRecords);
                try {
                  await fresh.load();
                  expect(fresh.canPreview, isFalse);
                  expect(fresh.saved.encode(), prior);
                  expect(freshRecords.writes, 0);
                  expect(freshRecords.durable, winner);
                } finally {
                  fresh.dispose();
                }
              }
            } finally {
              if (!records.gate!.isCompleted) records.gate!.complete();
              await pending;
            }
          } finally {
            controller.dispose();
          }
        },
      );
    }
  }
}
