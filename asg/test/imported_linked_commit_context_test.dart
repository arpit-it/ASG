// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_commit_context.dart';
import 'package:asg/models/imported_head_index_observation.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/project_inspection.dart';
import 'package:asg/models/requirements_board.dart';

import 'imported_linked_commit_source_wire_test.dart'
    show sourceRequest, linkedSourceData, rehashManifest;

ProjectInspection planningInspection({
  String root = '/project',
  String sdk = '^3.0.0',
  String package = 'owned_fixture',
  List<String> runners = const ['web'],
}) => ProjectInspection(
  root: root,
  packageName: package,
  dartSdk: sdk,
  runners: runners,
);

ImportedLinkedCommitSourceRecord planningSource({
  String id = 'a',
  bool datedHead = false,
  bool proof = false,
  bool datedSource = false,
  String? refused,
}) {
  final original = sourceRequest();
  final parentData =
      jsonDecode(original.headObservation.recordJson) as Map<String, dynamic>;
  if (datedHead) {
    parentData['recorded_at'] = DateTime.utc(2026, 3).toIso8601String();
  }
  if (proof) {
    parentData['layout_acquisition']['commondir_sha256'] = sha256
        .convert(utf8.encode('../..'))
        .toString();
    parentData['layout_acquisition']['commondir_byte_length'] = 5;
  }
  final parent = ImportedHeadIndexObservation.fromJson(
    jsonEncode(parentData),
    request: original.headRequest,
  );
  final request = ImportedLinkedCommitSourceIntent(
    headRequest: original.headRequest,
    headObservation: parent,
    commit: original.commit,
    paths: original.selectedPaths,
    readId: id * 32,
  );
  final data = linkedSourceData(request);
  if (datedSource) {
    data['recorded_at'] = DateTime.utc(2026, 11, 20).toIso8601String();
  }
  if (refused != null) {
    for (final key in [
      'commit',
      'tree',
      'index_sha256',
      'index_byte_length',
      'layout_acquisition',
      'manifest_sha256',
      'manifest_files',
      'manifest_directories',
      'object_acquisition',
    ]) {
      data[key] = null;
    }
    data.addAll({
      'status': refused == 'stopped' ? 'stopped' : 'refused',
      'reason': refused,
      'manifest': [],
      'files': [],
      'object_count': 0,
      'object_bytes': 0,
    });
  }
  return ImportedLinkedCommitSourceRecord.capture(
    request,
    ImportedLinkedCommitSourceObservation.fromJson(
      jsonEncode(data),
      request: request,
    ),
  );
}

ImportedLinkedCommitContext linkedContext({
  ImportedLinkedCommitSourceRecord? source,
  ProjectInspection? inspection,
  RequirementsBoard? board,
}) => ImportedLinkedCommitContext.capture(
  sourceRecord: source ?? planningSource(),
  inspection: inspection ?? planningInspection(),
  requirements: board ?? RequirementsBoard(),
);

void main() {
  test('capture retains full linked record and canonical source bytes without authority', () {
    final source = planningSource(), context = linkedContext();
    expect(context.sourceRecord.data, source.data);
    expect(
      context.sourceRecordDigest,
      sha256.convert(utf8.encode(jsonEncode(source.data))).toString(),
    );
    expect(
      context.digest,
      sha256.convert(utf8.encode(context.recordJson)).toString(),
    );
    expect(context.root, '/project');
    expect(context.commit, source.request.commit);
    expect(context.tree, source.observation.source!.tree);
    expect(context.manifestDigest, source.observation.source!.manifestDigest);
    expect(context.manifestFiles, source.observation.manifest.length);
    expect(context.capturedFiles.single.text, '\ufeff// café\r\n');
    expect(
      context.capturedFiles.single.byteLength,
      utf8.encode('\ufeff// café\r\n').length,
    );
    expect(context.includesSource, true);
    expect(
      context.sourceVerified ||
          context.repositoryAuthenticated ||
          context.gitStateVerified ||
          context.authorizesMutation ||
          context.authorizesCommit ||
          context.authorizesExecution ||
          context.authorizesModelSharing ||
          context.authorizesPlanningApproval,
      false,
    );
    expect(context.workingTree, 'unknown');
    expect(context.conflict, 'unknown');
    expect(
      ImportedLinkedCommitContext.restore(context.recordJson).recordJson,
      context.recordJson,
    );
  });
  test('nonce dated parents proof and source receipt identity cannot collapse into an older context', () {
    final first = linkedContext();
    for (final source in [
      planningSource(id: 'b'),
      planningSource(datedHead: true),
      planningSource(proof: true),
      planningSource(datedSource: true),
    ]) {
      final changed = linkedContext(source: source);
      expect(changed.digest, isNot(first.digest));
      expect(changed.sourceRecordDigest, isNot(first.sourceRecordDigest));
      expect(changed.capturedFiles, first.capturedFiles);
      expect(changed.commit, first.commit);
    }
  });
  test('planning metadata and requirements are frozen and compared independently from disk', () {
    final context = linkedContext();
    expect(
      context.matchesPlanningInputs(planningInspection(), RequirementsBoard()),
      true,
    );
    for (final inspection in [
      planningInspection(root: '/other'),
      planningInspection(sdk: 'changed'),
      planningInspection(package: 'changed'),
      planningInspection(runners: ['macos']),
    ]) {
      expect(
        context.matchesPlanningInputs(inspection, RequirementsBoard()),
        false,
      );
    }
    expect(
      context.matchesPlanningInputs(
        planningInspection(),
        RequirementsBoard(revision: 1),
      ),
      false,
    );
    expect(
      context.digest,
      isNot(linkedContext(board: RequirementsBoard(revision: 1)).digest),
    );
    expect(
      context.digest,
      isNot(
        linkedContext(inspection: planningInspection(sdk: 'changed')).digest,
      ),
    );
    final runners = ['web'];
    final captured = linkedContext(
      inspection: planningInspection(runners: runners),
    );
    runners.clear();
    expect(captured.recordJson, context.recordJson);
    expect(() => captured.capturedFiles.clear(), throwsUnsupportedError);
    expect(() => captured.files.clear(), throwsUnsupportedError);
    expect(
      () => captured.files.single.source.bytes.clear(),
      throwsUnsupportedError,
    );
    final data = captured.sourceRecord.data;
    data.clear();
    expect(captured.sourceRecord.data, isNotEmpty);
  });
  test('refused stopped uncertain and foreign records cannot create a planning capture', () {
    for (final reason in ['changed', 'stopped', 'cleanup_uncertain']) {
      expect(
        () => linkedContext(source: planningSource(refused: reason)),
        throwsFormatException,
      );
    }
    expect(
      () => linkedContext(inspection: planningInspection(root: '/other')),
      throwsFormatException,
    );
  });
  test('empty requirements roundtrip but unsaved nonempty revision zero is not canonical history', () {
    final empty = linkedContext();
    expect(
      ImportedLinkedCommitContext.restore(empty.recordJson).digest,
      empty.digest,
    );
    final requirement = ProjectRequirement(
      id: 'R1',
      title: 'Review',
      acceptance: 'Retain lineage',
    );
    final unsaved = RequirementsBoard(requirements: [requirement]);
    unsaved.validate();
    expect(() => linkedContext(board: unsaved), throwsFormatException);
    final saved = linkedContext(
      board: RequirementsBoard(revision: 1, requirements: [requirement]),
    );
    expect(
      ImportedLinkedCommitContext.restore(saved.recordJson).digest,
      saved.digest,
    );
    expect(
      () => linkedContext(board: RequirementsBoard(revision: -1)),
      throwsFormatException,
    );
  });
  test('strict restore refuses malformed duplicate noncanonical lineage and authority changes', () {
    final context = linkedContext(),
        data = jsonDecode(linkedContext().recordJson) as Map<String, dynamic>;
    final mutations = <String, Object?>{
      'version': 1.0,
      'scope': 'captured-imported-commit-context',
      'source_record': null,
      'extra': false,
      for (final key in [
        'source_verified',
        'repository_authenticated',
        'git_state_verified',
        'mutation_authorized',
        'commit_authorized',
      ])
        key: true,
    };
    for (final entry in mutations.entries) {
      expect(
        () => ImportedLinkedCommitContext.restore(
          jsonEncode({...data, entry.key: entry.value}),
        ),
        throwsFormatException,
        reason: entry.key,
      );
    }
    for (final key in data.keys) {
      expect(
        () => ImportedLinkedCommitContext.restore(
          jsonEncode({...data}..remove(key)),
        ),
        throwsFormatException,
        reason: key,
      );
    }
    final source = Map<String, dynamic>.from(data['source_record'] as Map);
    final request = jsonDecode(source['request']) as Map<String, dynamic>;
    request['read_id'] = 'f' * 32;
    source['request'] = jsonEncode(request);
    expect(
      () => ImportedLinkedCommitContext.restore(
        jsonEncode({...data, 'source_record': source}),
      ),
      throwsFormatException,
    );
    for (final invalid in [
      '',
      'null',
      '[]',
      '{',
      context.recordJson.replaceFirst('{', '{"version":1,'),
      context.recordJson.replaceFirst(
        '"source_record":{',
        '"source_record":{"request":"x",',
      ),
      const JsonEncoder.withIndent('  ').convert(data),
      '${' ' * ImportedLinkedCommitContext.byteLimit}${context.recordJson}',
    ]) {
      expect(
        () => ImportedLinkedCommitContext.restore(invalid),
        throwsFormatException,
      );
    }
  });
  test('Unicode scalars are preserved and unpaired metadata or requirements are refused', () {
    final bad = String.fromCharCode(0xd800);
    expect(
      () => linkedContext(inspection: planningInspection(package: bad)),
      throwsFormatException,
    );
    expect(
      () => linkedContext(
        board: RequirementsBoard(
          revision: 1,
          requirements: [
            ProjectRequirement(id: 'R1', title: 'Owned', acceptance: bad),
          ],
        ),
      ),
      throwsFormatException,
    );
    final value = linkedContext(
      inspection: planningInspection(package: 'café 🐈'),
    );
    expect(
      ImportedLinkedCommitContext.restore(value.recordJson).digest,
      value.digest,
    );
    final data = jsonDecode(value.recordJson) as Map<String, dynamic>;
    data['metadata']['runners'] = [1];
    expect(
      () => ImportedLinkedCommitContext.restore(jsonEncode(data)),
      throwsFormatException,
    );
  });
  test('full aggregate source fits while a natural large valid board refuses the new bound', () {
    final original = sourceRequest();
    final request = ImportedLinkedCommitSourceIntent(
      headRequest: original.headRequest,
      headObservation: original.headObservation,
      commit: original.commit,
      paths: ['lib/a.dart', 'lib/b.dart'],
      readId: 'e' * 32,
    );
    final data = linkedSourceData(request), files = <Map<String, Object>>[];
    for (final path in request.selectedPaths) {
      final bytes = utf8.encode(
        (path.endsWith('a.dart') ? 'a' : 'b') * (32 * 1024),
      );
      files.add({
        'path': path,
        'mode': '100644',
        'git_blob': sha1.convert([
          ...utf8.encode('blob ${bytes.length}\u0000'),
          ...bytes,
        ]).toString(),
        'byte_length': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
        'content_base64': base64Encode(bytes),
      });
    }
    data['files'] = files;
    data['manifest'] = [
      for (final file in files)
        {
          'path': file['path'],
          'mode': file['mode'],
          'git_blob': file['git_blob'],
        },
    ];
    rehashManifest(data);
    data['object_count'] = 5;
    data['object_bytes'] = 66000;
    data['object_acquisition']['loose_object_count'] = 5;
    data['object_acquisition']['expanded_bytes'] = 66000;
    final source = ImportedLinkedCommitSourceRecord.capture(
      request,
      ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(data),
        request: request,
      ),
    );
    final context = linkedContext(source: source);
    expect(
      context.capturedFiles.fold<int>(0, (n, f) => n + f.byteLength),
      64 * 1024,
    );
    expect(
      utf8.encode(context.recordJson).length,
      lessThan(ImportedLinkedCommitContext.byteLimit),
    );
    expect(
      ImportedLinkedCommitContext.restore(context.recordJson).recordJson,
      context.recordJson,
    );
    final board = RequirementsBoard(
      revision: 1,
      requirements: [
        for (var i = 0; i < 100; i++)
          ProjectRequirement(id: 'R$i', title: 'Owned', acceptance: 'x' * 2000),
      ],
    );
    board.validate();
    expect(
      () => linkedContext(source: source, board: board),
      throwsFormatException,
    );
  });
  test('legacy commit context and the linked context cannot be reinterpreted as each other', () {
    final source = planningSource();
    final old = ImportedCommitContext.capture(
      inspection: planningInspection(),
      requirements: RequirementsBoard(),
      request: source.request.commitRequest,
      observation: source.observation.source!,
    );
    final linked = linkedContext(source: source);
    expect(
      () => ImportedLinkedCommitContext.restore(old.recordJson),
      throwsFormatException,
    );
    expect(
      () => ImportedCommitContext.restore(linked.recordJson),
      throwsFormatException,
    );
    expect(old.digest, isNot(linked.digest));
  });
}
