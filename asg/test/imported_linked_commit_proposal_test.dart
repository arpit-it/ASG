// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_proposal.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_plan.dart';
import 'package:asg/models/source_line_diff.dart';

import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningSource;
import 'imported_linked_commit_source_wire_test.dart'
    show sourceRequest, linkedSourceData, rehashManifest;

ImportedPlan linkedApprovedPlan(
  ImportedLinkedCommitContext c, {
  String text = 'Review linked historical source',
  bool approved = true,
  DateTime? time,
}) => ImportedPlan(
  text: text,
  context: c.recordJson,
  approved: approved,
  recordedAt: time ?? DateTime.utc(2026, 11, 22),
);
ImportedLinkedCommitContext contextWithText(String text) {
  final request = sourceRequest(),
      data = linkedSourceData(sourceRequest()),
      bytes = utf8.encode(text);
  final blob = sha1.convert([
    ...utf8.encode('blob ${bytes.length}\u0000'),
    ...bytes,
  ]).toString();
  data['files'] = [
    {
      'path': request.selectedPaths.single,
      'mode': '100644',
      'git_blob': blob,
      'byte_length': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'content_base64': base64Encode(bytes),
    },
  ];
  (data['manifest'] as List).last['git_blob'] = blob;
  rehashManifest(data);
  data['object_bytes'] = bytes.length + 100;
  data['object_acquisition']['expanded_bytes'] = bytes.length + 100;
  return linkedContext(
    source: ImportedLinkedCommitSourceRecord.capture(
      request,
      ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(data),
        request: request,
      ),
    ),
  );
}

ImportedLinkedCommitProposal preview(
  ImportedLinkedCommitContext c, {
  ImportedPlan? plan,
  String path = 'lib/main.dart',
  String replacement = '\ufeff// revised café\r\n',
}) => ImportedLinkedCommitProposal.create(
  context: c,
  plan: plan ?? linkedApprovedPlan(c),
  path: path,
  replacement: replacement,
);

void main() {
  test('preview binds exact linked context source plan and selected bytes without authority', () {
    final c = linkedContext(),
        plan = linkedApprovedPlan(linkedContext()),
        value = preview(linkedContext());
    final data = jsonDecode(value.recordJson);
    expect(value.contextDigest, c.digest);
    expect(value.sourceRecordDigest, c.sourceRecordDigest);
    expect(
      value.planDigest,
      sha256.convert(utf8.encode(jsonEncode(plan.toJson()))).toString(),
    );
    expect(value.source.source.bytes, utf8.encode('\ufeff// café\r\n'));
    expect(data['scope'], 'imported-linked-commit-proposal');
    expect(data['commit'], c.commit);
    expect(data['tree'], c.tree);
    expect(data['manifest_sha256'], c.manifestDigest);
    expect(data['before_mode'], c.files.single.mode);
    expect(data['before_git_blob'], c.files.single.gitBlob);
    expect(data['before_sha256'], c.files.single.source.digest);
    expect(data['before_byte_length'], c.files.single.source.byteLength);
    expect([
      value.sourceVerified,
      value.repositoryAuthenticated,
      value.gitStateVerified,
      value.authorizesMutation,
      value.authorizesCommit,
      value.authorizesExecution,
      value.authorizesModelSharing,
    ], everyElement(false));
    expect(value.workingTree, 'unknown');
    expect(value.conflict, 'unknown');
    expect(value.matches(preview(c)), true);
  });
  test('equal bytes with changed nonce dated parent proof or receipt cannot reuse identity', () {
    final c = linkedContext(), first = preview(linkedContext());
    for (final source in [
      planningSource(id: 'b'),
      planningSource(datedHead: true),
      planningSource(proof: true),
      planningSource(datedSource: true),
    ]) {
      final next = linkedContext(source: source),
          value = preview(linkedContext(source: source));
      expect(next.capturedFiles, c.capturedFiles);
      expect(value.digest, isNot(first.digest));
      expect(value.contextDigest, isNot(first.contextDigest));
      expect(value.sourceRecordDigest, isNot(first.sourceRecordDigest));
      expect(value.planDigest, isNot(first.planDigest));
      expect(value.matches(first), false);
    }
  });
  test('unapproved mismatched malformed plans refuse while full text and time bind identity', () {
    final c = linkedContext(), first = preview(linkedContext());
    for (final p in [
      linkedApprovedPlan(c, approved: false),
      linkedApprovedPlan(linkedContext(source: planningSource(id: 'b'))),
      linkedApprovedPlan(c, text: ''),
      linkedApprovedPlan(c, text: 'x' * 12001),
      linkedApprovedPlan(c, text: '\uD800'),
    ]) {
      expect(() => preview(c, plan: p), throwsFormatException);
    }
    for (final p in [
      linkedApprovedPlan(c, text: 'Other review'),
      linkedApprovedPlan(c, time: DateTime.utc(2026, 11, 23)),
      linkedApprovedPlan(c, text: '\ufeffReview'),
    ]) {
      expect(preview(c, plan: p).planDigest, isNot(first.planDigest));
    }
  });
  test('selection and both text byte Unicode control limits refuse without truncation', () {
    final c = linkedContext();
    for (final path in ['README.md', '../lib/main.dart']) {
      expect(() => preview(c, path: path), throwsFormatException);
    }
    expect(
      () => preview(c, replacement: c.files.single.source.text),
      throwsFormatException,
    );
    for (final text in [
      'x' * (16 * 1024 + 1),
      'é' * 8193,
      '\uD800',
      '\uDC00',
      'x\u0000',
      'x\u0085',
    ]) {
      expect(() => preview(c, replacement: text), throwsFormatException);
    }
    for (final text in ['x' * 32768, 'x\u0000']) {
      expect(() => preview(contextWithText(text)), throwsFormatException);
    }
    expect(
      preview(c, replacement: 'x' * (16 * 1024)).afterByteLength,
      16 * 1024,
    );
    expect(preview(c, replacement: 'é' * 8192).afterByteLength, 16 * 1024);
    expect(
      preview(contextWithText('x' * (16 * 1024))).source.source.byteLength,
      16 * 1024,
    );
  });
  test(
    'both sides enforce 500 lines and empty replacement is an exact removal',
    () {
      final c = linkedContext();
      for (final e in ['\r', '\n', '\r\n', '\u2028', '\u2029']) {
        final at = List.filled(500, 'x').join(e),
            over = List.filled(501, 'x').join(e);
        expect(preview(c, replacement: at).replacement, at);
        expect(() => preview(c, replacement: over), throwsFormatException);
        expect(() => preview(contextWithText(over)), throwsFormatException);
        expect(preview(contextWithText(at)).source.source.text, at);
      }
      final removed = preview(c, replacement: '');
      expect(removed.afterByteLength, 0);
      expect(removed.afterHash, sha256.convert(const <int>[]).toString());
      expect(removed.diff.lines.single.kind, SourceLineKind.removed);
      expect(removed.diff.lines.single.text, '\ufeff// café\r\n');
      final empty = contextWithText('');
      expect(() => preview(empty, replacement: ''), throwsFormatException);
      expect(preview(empty).diff.lines.single.kind, SourceLineKind.added);
    },
  );
  test('exact replacement hashes terminators immutable diff and coarse bounds retained', () {
    final c = linkedContext(), v = preview(linkedContext());
    expect(v.afterHash, sha256.convert(utf8.encode(v.replacement)).toString());
    expect(v.afterByteLength, utf8.encode(v.replacement).length);
    expect(v.digest, sha256.convert(utf8.encode(v.recordJson)).toString());
    expect(v.diff.display, contains('[CRLF]'));
    expect(() => v.diff.lines.clear(), throwsUnsupportedError);
    expect(() => v.source.source.bytes.clear(), throwsUnsupportedError);
    expect(
      preview(c, replacement: '\ufeff// revised café\n').digest,
      isNot(v.digest),
    );
    expect(
      preview(
        contextWithText(List.filled(300, 'before').join('\n')),
        replacement: List.filled(300, 'after').join('\n'),
      ).diff.coarse,
      true,
    );
    expect(
      utf8.encode(v.recordJson).length,
      lessThan(ImportedLinkedCommitProposal.recordByteLimit),
    );
  });
}
