// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';
import 'package:crypto/crypto.dart';
import 'package:asg/models/imported_linked_commit_context.dart';
import 'package:asg/models/imported_linked_commit_source_intent.dart';
import 'package:asg/models/imported_linked_commit_source_observation.dart';
import 'package:asg/models/imported_linked_commit_source_history.dart';

import 'imported_linked_commit_context_test.dart'
    show linkedContext, planningInspection;
import 'imported_linked_commit_source_wire_test.dart'
    show sourceRequest, linkedSourceData, rehashManifest;

import 'package:asg/models/imported_linked_dart_diagnostics.dart';
import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_observation.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_observation.dart';

import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceiptData;
import 'imported_linked_commit_copy_recheck_observation_test.dart'
    show linkedRecheckReceiptData;

import 'package:asg/models/imported_linked_commit_edit_record.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_request.dart';
import 'package:asg/models/imported_linked_commit_edit_comparison_observation.dart';
import 'package:asg/models/imported_linked_commit_proposal_record.dart';

import 'imported_linked_commit_edit_request_test.dart'
    show editBasis, editRequest, Basis;
import 'imported_linked_commit_edit_comparison_request_test.dart'
    show history, intent;
import 'imported_linked_commit_edit_comparison_observation_test.dart'
    show receipt;
import 'imported_linked_commit_edit_observation_test.dart'
    show linkedEditReceipt;
import 'imported_linked_commit_proposal_test.dart'
    show contextWithText, linkedApprovedPlan, preview;

final _at = DateTime.utc(2026, 11, 22);

ImportedLinkedCommitContext supportContext({
  ImportedLinkedCommitSourceIntent? source,
}) {
  final original = source ?? sourceRequest();
  final request = ImportedLinkedCommitSourceIntent(
    headRequest: original.headRequest,
    headObservation: original.headObservation,
    commit: original.commit,
    paths: ['lib/main.dart', 'lib/helper.dart'],
    readId: 'c' * 32,
  );
  final data = linkedSourceData(request);
  final texts = {
    'lib/main.dart': 'void main() {}\n',
    'lib/helper.dart': 'const answer = 42;\n',
  };
  final files = [
    for (final path in request.selectedPaths)
      (() {
        final bytes = utf8.encode(texts[path]!);
        return <String, Object>{
          'path': path,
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
  ];
  data['files'] = files;
  data['manifest'] = [
    {'path': 'README.md', 'mode': '100644', 'git_blob': 'a' * 40},
    for (final f in files)
      {'path': f['path'], 'mode': f['mode'], 'git_blob': f['git_blob']},
  ];
  rehashManifest(data);
  data['object_count'] = 8;
  data['object_acquisition']['loose_object_count'] = 8;
  data['object_bytes'] = 400;
  data['object_acquisition']['expanded_bytes'] = 400;
  return linkedContext(
    inspection: planningInspection(root: request.roots.root),
    source: ImportedLinkedCommitSourceRecord.capture(
      request,
      ImportedLinkedCommitSourceObservation.fromJson(
        jsonEncode(data),
        request: request,
      ),
    ),
  );
}

Basis supportBasis(
  ImportedLinkedCommitProposalRecord saved, {
  String destination = '/owned-output',
  String python = '/trusted/python3',
}) {
  final original = linkedCopyIntent(saved: saved, destination: destination),
      data = linkedCopyReceiptData(original);
  data['object_count'] = 8;
  (data['object_acquisition'] as Map)['loose_object_count'] = 8;
  final receipt = ImportedLinkedCommitCopyObservation.fromJson(
    jsonEncode(data),
    request: original,
  );
  final copy = ImportedLinkedCommitCopyRecord.empty(saved.root)
      .begin(original, _at)
      .settle(original, receipt, _at);
  final read = ImportedLinkedCommitCopyRecheckRequest.create(
    history: copy,
    python: python,
    recheckId: 'b' * 32,
  );
  final observed = ImportedLinkedCommitCopyRecheckObservation.fromJson(
    jsonEncode(linkedRecheckReceiptData(read)),
    request: read,
  );
  return (saved: saved, history: copy, read: read, observed: observed);
}

final class Fixture {
  Fixture({
    String? replacement,
    String python = '/trusted/current-python',
    bool capturedSupport = false,
    ImportedLinkedCommitSourceIntent? supportSource,
    String copyDestination = '/owned-output',
    String editDestination = '/proposal-output',
  }) {
    final c = capturedSupport
            ? supportContext(source: supportSource)
            : contextWithText('void main() {}\n'),
        p = linkedApprovedPlan(c);
    final saved = replacement == null && !capturedSupport
        ? null
        : ImportedLinkedCommitProposalRecord.create(
            context: c,
            plan: p,
            proposal: preview(
              c,
              plan: p,
              replacement:
                  replacement ??
                  "import 'helper.dart';\nvoid main() { print(answer); }\n",
            ),
            recordedAt: _at,
          );
    final b = capturedSupport
            ? supportBasis(
                saved!,
                destination: copyDestination,
                python: supportSource == null ? '/trusted/python3' : python,
              )
            : editBasis(saved: saved),
        edit = editRequest(b, destination: editDestination);
    copies = b.history;
    edits = history(edit);
    compared = intent(
      copies: copies,
      edits: edits,
      selected: edit.attemptId,
      python: python,
    );
    observed = ImportedLinkedCommitEditComparisonObservation.fromJson(
      jsonEncode(receipt(compared)),
      request: compared,
    );
  }
  late final ImportedLinkedCommitCopyRecord copies;
  late final ImportedLinkedCommitEditRecord edits;
  late final ImportedLinkedCommitEditComparisonRequest compared;
  late final ImportedLinkedCommitEditComparisonObservation observed;
  ImportedLinkedDartSdkReviewRequest review({
    String root = '/sdk/dart',
    String id = 'a',
  }) => ImportedLinkedDartSdkReviewRequest.create(
    copyHistory: copies,
    editHistory: edits,
    compared: compared,
    observation: observed,
    python: compared.python,
    sdkRoot: root,
    reviewId: id * 32,
  );
  ImportedLinkedDartSdkReviewRequest restoreReview(
    String raw, {
    ImportedLinkedCommitEditRecord? current,
    String? python,
  }) => ImportedLinkedDartSdkReviewRequest.restore(
    raw,
    copyHistory: copies,
    editHistory: current ?? edits,
    compared: compared,
    observation: observed,
    python: python ?? compared.python,
  );
  ImportedLinkedDartDiagnosticsRequest diagnostics({
    ImportedLinkedDartSdkReviewRequest? reviewed,
    ImportedLinkedDartSdkReviewObservation? observation,
    bool includeCapturedSupport = false,
  }) {
    final r = reviewed ?? review(), o = observation ?? reviewObservation(r);
    return ImportedLinkedDartDiagnosticsRequest.create(
      copyHistory: copies,
      editHistory: edits,
      compared: compared,
      observation: observed,
      python: compared.python,
      sdkReviewRequest: r,
      sdkReviewObservation: o,
      runId: 'b' * 32,
      includeCapturedSupport: includeCapturedSupport,
    );
  }

  ImportedLinkedDartDiagnosticsRequest restoreDiagnostics(
    String raw, {
    ImportedLinkedCommitEditRecord? current,
    ImportedLinkedDartSdkReviewObservation? observation,
  }) {
    final r = review();
    return ImportedLinkedDartDiagnosticsRequest.restore(
      raw,
      copyHistory: copies,
      editHistory: current ?? edits,
      compared: compared,
      observation: observed,
      python: compared.python,
      sdkReviewRequest: r,
      sdkReviewObservation: observation ?? reviewObservation(r),
    );
  }
}

ImportedDartSdkIdentity sdk(String root) => ImportedDartSdkIdentity.create(
  root: root,
  version: '3.10.0',
  runtimeHash: 'c' * 64,
  analyzerHash: 'd' * 64,
  libraryHash: 'e' * 64,
  libraryFiles: 1,
  libraryBytes: 0,
);
Map<String, Object?> reviewData(ImportedLinkedDartSdkReviewRequest r) => {
  ...r.responseBinding,
  'status': 'reviewed',
  'reason': null,
  'sdk_identity': sdk(r.sdkRoot).recordJson,
  'descriptor_peak': 16,
  'read_bytes': 0,
  'metadata_bytes': 0,
  'source_verified': false,
  'project_verified': false,
  'mutation_authorized': false,
  'execution_authorized': false,
  'recorded_at': '2026-11-22T00:00:00.000Z',
};
ImportedLinkedDartSdkReviewObservation reviewObservation(
  ImportedLinkedDartSdkReviewRequest r,
) => ImportedLinkedDartSdkReviewObservation.fromJson(
  jsonEncode(reviewData(r)),
  request: r,
);
Map<String, Object?> diagnosticsData(ImportedLinkedDartDiagnosticsRequest r) =>
    {
      ...r.responseBinding,
      'status': 'clean',
      'reason': null,
      'protocol_version': '1.40.1',
      'diagnostics': <Object>[],
      'source_verified': false,
      'project_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
      'recorded_at': '2026-11-22T00:00:00.000Z',
    };
Map<String, Object> row({
  String code = 'unused_local_variable',
  int offset = 0,
  int length = 0,
}) => {
  'severity': 'WARNING',
  'type': 'STATIC_WARNING',
  'code': code,
  'message': 'Owned diagnostic',
  'offset': offset,
  'length': length,
  'line': 1,
  'column': 1,
};
Object? changed(Object? v) => v is bool
    ? !v
    : v is int
    ? v + 1
    : v == null
    ? 1
    : '$v-changed';
void main() {
  test('linked support v2 derives all captured peers while SDK review and legacy analysis stay v1', () {
    final f = Fixture(capturedSupport: true),
        legacy = f.diagnostics(),
        r = f.diagnostics(includeCapturedSupport: true);
    expect(jsonDecode(legacy.requestJson)['version'], 1);
    expect(legacy.supportManifest, isNull);
    expect(jsonDecode(r.sdkReviewRequest.requestJson)['version'], 1);
    expect(r.sdkReviewRequest.matches(legacy.sdkReviewRequest), true);
    expect(
      r.diagnosticsProfile,
      ImportedLinkedDartDiagnosticsRequest.supportProfile,
    );
    expect(r.supportManifest!.files.single.path, 'lib/helper.dart');
    final selected = f.copies.attempts
        .singleWhere((a) => a.request.attemptId == f.compared.copyAttemptId)
        .request
        .selectedFiles
        .singleWhere((f) => f.source.path == 'lib/helper.dart');
    expect(r.supportManifest!.files.single.digest, selected.source.digest);
    expect(
      r.supportManifest!.selectedByteLength,
      utf8.encode(r.replacement).length,
    );
    expect(f.restoreDiagnostics(r.requestJson).matches(r), true);
    final bad = jsonDecode(r.requestJson) as Map<String, dynamic>;
    final manifest =
        jsonDecode(bad['support_manifest'] as String) as Map<String, dynamic>;
    bad['support_manifest'] = jsonEncode({...manifest, 'files': []});
    expect(() => f.restoreDiagnostics(jsonEncode(bad)), throwsFormatException);
    expect(r.authorizesExecution, false);
    expect(r.verifiesProject, false);
  });
  test('linked support opt-in refuses an empty peer scope without widening legacy intent', () {
    final f = Fixture();
    expect(f.diagnostics().supportManifest, isNull);
    expect(
      () => f.diagnostics(includeCapturedSupport: true),
      throwsFormatException,
    );
  });
  test(
    'canonical current typed review and diagnostic joins carry no authority',
    () {
      final f = Fixture(),
          r = f.review(),
          o = reviewObservation(f.review()),
          d = f.diagnostics();
      expect(f.restoreReview(r.requestJson).matches(r), true);
      expect(f.restoreDiagnostics(d.requestJson).matches(d), true);
      expect(o.reviewed, true);
      expect(o.sdk!.recordJson, d.sdk.recordJson);
      expect(r.comparison.digest, f.compared.digest);
      expect(d.selectedPath, f.compared.selectedPath);
      expect(d.replacement, f.edits.lastPrepared!.request.replacement);
      expect(d.sdkReviewObservation.recordJson, o.recordJson);
      expect(r.refusalEnvelopeBytes, lessThanOrEqualTo(32768));
      expect(d.refusalEnvelopeBytes, lessThanOrEqualTo(32768));
      expect(() => r.responseBinding.clear(), throwsUnsupportedError);
      for (final flag in [
        r.authorizesRead,
        r.authorizesExecution,
        r.authorizesMutation,
        r.sourceVerified,
        d.authorizesRead,
        d.authorizesExecution,
        d.verifiesProject,
        o.authorizesRead,
        o.authorizesExecution,
      ]) {
        expect(flag, false);
      }
      expect(jsonDecode(d.requestJson)['sdk_review_request'], r.requestJson);
      expect(
        (jsonDecode(d.requestJson) as Map).containsKey('sdk_review_receipt'),
        false,
      );
    },
  );
  test(
    'literal empty text and BOM CRLF astral text remain exact UTF8 and UTF16',
    () {
      for (final text in ['', '// café 😀\n']) {
        final f = Fixture(replacement: text), r = f.diagnostics();
        expect(r.replacement, text);
        expect(f.restoreDiagnostics(r.requestJson).replacement, text);
        final data = diagnosticsData(r)
          ..['status'] = 'issues'
          ..['diagnostics'] = [row(offset: text.length, length: 0)];
        final o = ImportedLinkedDartDiagnosticsObservation.fromJson(
          jsonEncode(data),
          request: r,
        );
        expect(o.diagnostics.single.offset, text.length);
      }
      final f = Fixture(), r = f.diagnostics();
      expect(r.replacement.startsWith('\ufeff'), true);
      expect(r.replacement.contains('\r\n'), true);
      expect(f.restoreDiagnostics(r.requestJson).replacement, r.replacement);
    },
  );
  test('all request members unknown duplicate ordering framing numeric types refuse', () {
    final f = Fixture(), r = f.review(), d = f.diagnostics();
    for (final tuple in [
      (r.requestJson, f.restoreReview),
      (d.requestJson, f.restoreDiagnostics),
    ]) {
      final data = jsonDecode(tuple.$1) as Map<String, dynamic>;
      for (final key in data.keys.where(
        (k) => !['review_id', 'run_id', 'sdk_root'].contains(k),
      )) {
        expect(
          () => tuple.$2(jsonEncode(Map.of(data)..[key] = changed(data[key]))),
          throwsFormatException,
          reason: key,
        );
      }
      for (final raw in [
        '${tuple.$1}\n',
        ' ${tuple.$1}',
        jsonEncode(Map.fromEntries(data.entries.toList().reversed)),
        jsonEncode({...data, 'unknown': true}),
        tuple.$1.replaceFirst('{', '{"version":1,'),
        'x' * 65537,
      ]) {
        expect(() => tuple.$2(raw), throwsFormatException);
      }
      expect(
        () => tuple.$2(jsonEncode(Map.of(data)..['version'] = 1.0)),
        throwsFormatException,
      );
    }
  });
  test('SDK root rejects both directions all three roots copies destinations runtime parent and bundles', () {
    final f = Fixture(), c = f.compared;
    final paths = [
      ...c.protectedRoots,
      c.originalDestination,
      c.originalCopy,
      c.proposedDestination,
      c.proposedCopy,
      c.python,
      '/trusted',
    ];
    for (final p in paths) {
      for (final root in [p, '$p/sdk']) {
        expect(() => f.review(root: root), throwsFormatException, reason: root);
      }
    }
    for (final root in [
      '/',
      '/sdk/../dart',
      '/sdk/App.app/dart',
      '/sdk/tool.framework/dart',
      '/sdk/Suite.xctest/dart',
      'relative',
      '/SDK/DART/',
    ]) {
      expect(() => f.review(root: root), throwsFormatException, reason: root);
    }
    expect(() => f.review(root: '/SDK/Dart'), returnsNormally);
    for (final id in ['0', 'A', 'g', '']) {
      expect(() => f.review(id: id), throwsFormatException);
    }
  });
  test('current journal advancement selected attempt runtime and comparison receipt cannot revive review', () {
    final f = Fixture(),
        r = f.review(),
        d = f.diagnostics(),
        next = editRequest(editBasis(), attempt: 'e');
    final pending = f.edits.begin(next, _at),
        advanced = pending.settle(next, linkedEditReceipt(next), _at);
    for (final current in [pending, pending.acknowledge(_at), advanced]) {
      expect(
        () => f.restoreReview(r.requestJson, current: current),
        throwsFormatException,
      );
      expect(
        () => f.restoreDiagnostics(d.requestJson, current: current),
        throwsFormatException,
      );
    }
    expect(
      () => f.restoreReview(r.requestJson, python: '/other/python'),
      throwsFormatException,
    );
    final refused = receipt(f.compared)
      ..['status'] = 'refused'
      ..['reason'] = 'unavailable';
    for (final key
        in ImportedLinkedCommitEditComparisonRequest.observationFacts) {
      refused[key] = null;
    }
    final observation = ImportedLinkedCommitEditComparisonObservation.fromJson(
      jsonEncode(refused),
      request: f.compared,
    );
    expect(
      () => ImportedLinkedDartSdkReviewRequest.create(
        copyHistory: f.copies,
        editHistory: f.edits,
        compared: f.compared,
        observation: observation,
        python: f.compared.python,
        sdkRoot: '/sdk',
        reviewId: 'a' * 32,
      ),
      throwsFormatException,
    );
  });
  test('SDK response all bindings flags schema dates nested SDK canonical bytes and natural ranges are strict', () {
    final f = Fixture(), r = f.review(), data = reviewData(f.review());
    for (final k in r.responseBinding.keys) {
      expect(
        () => ImportedLinkedDartSdkReviewObservation.fromJson(
          jsonEncode(Map.of(data)..[k] = changed(data[k])),
          request: r,
        ),
        throwsFormatException,
        reason: k,
      );
    }
    for (final k in [
      'source_verified',
      'project_verified',
      'mutation_authorized',
      'execution_authorized',
    ]) {
      expect(
        () => ImportedLinkedDartSdkReviewObservation.fromJson(
          jsonEncode(Map.of(data)..[k] = true),
          request: r,
        ),
        throwsFormatException,
      );
    }
    for (final pair in [
      ('descriptor_peak', 15),
      ('descriptor_peak', 129),
      ('descriptor_peak', 16.0),
      ('read_bytes', -1),
      ('read_bytes', 1073741825),
      ('metadata_bytes', 16777217),
    ]) {
      expect(
        () => ImportedLinkedDartSdkReviewObservation.fromJson(
          jsonEncode(Map.of(data)..[pair.$1] = pair.$2),
          request: r,
        ),
        throwsFormatException,
      );
    }
    for (final value in [
      '2026-11-22T00:00:00Z',
      '2026-11-22T00:00:00.000+00:00',
      '0000-01-01T00:00:00.000Z',
    ]) {
      expect(
        () => ImportedLinkedDartSdkReviewObservation.fromJson(
          jsonEncode(Map.of(data)..['recorded_at'] = value),
          request: r,
        ),
        throwsFormatException,
      );
    }
    for (final value in [
      sdk('/other/sdk').recordJson,
      '${sdk(r.sdkRoot).recordJson}\n',
      jsonEncode(
        Map.fromEntries(
          (jsonDecode(sdk(r.sdkRoot).recordJson) as Map<String, dynamic>)
              .entries
              .toList()
              .reversed,
        ),
      ),
    ]) {
      expect(
        () => ImportedLinkedDartSdkReviewObservation.fromJson(
          jsonEncode(Map.of(data)..['sdk_identity'] = value),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
  test('SDK refusal clears every observed fact for every reason and changed receipt SDK cannot join diagnostics', () {
    final f = Fixture(), r = f.review();
    for (final reason
        in ImportedLinkedDartSdkReviewObservation.refusalReasons) {
      final data = reviewData(r)
        ..['status'] = 'refused'
        ..['reason'] = reason;
      for (final key in [
        'sdk_identity',
        'descriptor_peak',
        'read_bytes',
        'metadata_bytes',
      ]) {
        data[key] = null;
      }
      final o = ImportedLinkedDartSdkReviewObservation.fromJson(
        jsonEncode(data),
        request: r,
      );
      expect(o.cleanupUncertain, reason == 'cleanup_uncertain');
      expect(() => f.diagnostics(observation: o), throwsFormatException);
      for (final key in [
        'sdk_identity',
        'descriptor_peak',
        'read_bytes',
        'metadata_bytes',
      ]) {
        expect(
          () => ImportedLinkedDartSdkReviewObservation.fromJson(
            jsonEncode(Map.of(data)..[key] = 0),
            request: r,
          ),
          throwsFormatException,
        );
      }
    }
    final data = reviewData(r)..['read_bytes'] = 1;
    final changed = ImportedLinkedDartSdkReviewObservation.fromJson(
      jsonEncode(data),
      request: r,
    );
    expect(
      () => f.restoreDiagnostics(
        f.diagnostics().requestJson,
        observation: changed,
      ),
      throwsFormatException,
    );
  });
  test('diagnostic completion statuses protocol exact row schema and UTF16 spans are bounded', () {
    final r = Fixture(replacement: '// 😀\n').diagnostics();
    for (final code in ['unused_local_variable', 'uri_does_not_exist']) {
      final data = diagnosticsData(r)
        ..['status'] = code.startsWith('uri_') ? 'incomplete' : 'issues'
        ..['diagnostics'] = [row(code: code, offset: 3, length: 2)];
      final o = ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(data),
        request: r,
      );
      expect(o.completed, true);
      expect(o.diagnostics.single.length, 2);
      expect(() => o.diagnostics.clear(), throwsUnsupportedError);
      for (final pair in [
        ('offset', r.replacement.length + 1),
        ('length', r.replacement.length),
        ('offset', 0.0),
        ('line', 0),
        ('column', r.replacement.length + 2),
        ('message', '\uD800'),
        ('message', '\u0000'),
        ('code', 'URI_ERROR'),
        ('type', 'bad'),
      ]) {
        final changedRow = Map<String, Object>.of(
          row(code: code, offset: 3, length: 2),
        )..[pair.$1] = pair.$2;
        expect(
          () => ImportedLinkedDartDiagnosticsObservation.fromJson(
            jsonEncode(Map.of(data)..['diagnostics'] = [changedRow]),
            request: r,
          ),
          throwsFormatException,
          reason: pair.toString(),
        );
      }
      for (final pair in [
        ('status', 'clean'),
        ('protocol_version', '1.40.2'),
        ('reason', 'protocol'),
      ]) {
        expect(
          () => ImportedLinkedDartDiagnosticsObservation.fromJson(
            jsonEncode(Map.of(data)..[pair.$1] = pair.$2),
            request: r,
          ),
          throwsFormatException,
        );
      }
    }
  });
  test('diagnostic failure states clear findings and protocol; stopped is exclusive', () {
    final r = Fixture().diagnostics();
    for (final reason
        in ImportedLinkedDartDiagnosticsObservation.refusalReasons) {
      final data = diagnosticsData(r)
        ..['status'] = reason == 'stopped' ? 'stopped' : 'unavailable'
        ..['reason'] = reason
        ..['protocol_version'] = null;
      final o = ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(data),
        request: r,
      );
      expect(o.completed, false);
      expect(o.cleanupUncertain, reason == 'cleanup_uncertain');
      for (final pair in [
        ('protocol_version', '1.40.1'),
        ('diagnostics', [row()]),
        ('status', reason == 'stopped' ? 'unavailable' : 'stopped'),
      ]) {
        expect(
          () => ImportedLinkedDartDiagnosticsObservation.fromJson(
            jsonEncode(Map.of(data)..[pair.$1] = pair.$2),
            request: r,
          ),
          throwsFormatException,
        );
      }
    }
  });
  test('whole receipt limits duplicates order and per-field binding tampering refuse without truncation', () {
    final f = Fixture(), r = f.review(), d = f.diagnostics();
    final raw = jsonEncode(reviewData(r)),
        draw = jsonEncode(diagnosticsData(d));
    for (final v in [
      '$raw\n',
      raw.replaceFirst('{', '{"version":1,'),
      jsonEncode(Map.fromEntries(reviewData(r).entries.toList().reversed)),
      'x' * 32769,
    ]) {
      expect(
        () => ImportedLinkedDartSdkReviewObservation.fromJson(v, request: r),
        throwsFormatException,
      );
    }
    for (final v in [
      '$draw\n',
      draw.replaceFirst('{', '{"version":1,'),
      jsonEncode(Map.fromEntries(diagnosticsData(d).entries.toList().reversed)),
      'x' * 32769,
    ]) {
      expect(
        () => ImportedLinkedDartDiagnosticsObservation.fromJson(v, request: d),
        throwsFormatException,
      );
    }
    for (final k in d.responseBinding.keys) {
      expect(
        () => ImportedLinkedDartDiagnosticsObservation.fromJson(
          jsonEncode(diagnosticsData(d)..[k] = changed(d.responseBinding[k])),
          request: d,
        ),
        throwsFormatException,
        reason: k,
      );
    }
    final tooMany = diagnosticsData(d)
      ..['status'] = 'issues'
      ..['diagnostics'] = List.generate(101, (_) => row());
    expect(
      () => ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(tooMany),
        request: d,
      ),
      throwsFormatException,
    );
    final huge = diagnosticsData(d)
      ..['status'] = 'issues'
      ..['diagnostics'] = List.generate(
        100,
        (_) => row()..['message'] = 'é' * 2048,
      );
    expect(utf8.encode(jsonEncode(huge)).length, greaterThan(32768));
    expect(
      () => ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(huge),
        request: d,
      ),
      throwsFormatException,
    );
  });
  test('nested escaped request capacity refuses complete wire before native effects', () {
    final f = Fixture(
      replacement: '"' * 16000,
      python: '/runtime/${'"' * 4000}python',
    );
    final review = f.review(root: '/sdk/${'"' * 3800}dart');
    expect(utf8.encode(review.requestJson).length, lessThanOrEqualTo(65536));
    expect(review.refusalEnvelopeBytes, lessThanOrEqualTo(32768));
    final o = reviewObservation(review);
    final raw = jsonEncode({
      'version': 1,
      'scope': 'imported-linked-dart-diagnostics-request',
      'diagnostics_profile': 'explicit-linked-isolated-dart-diagnostics-v1',
      'sdk_review_request': review.requestJson,
      'sdk_review_receipt_sha256': 'a' * 64,
      'sdk_identity': o.sdk!.recordJson,
      'replacement': f.edits.lastPrepared!.request.replacement,
      'run_id': 'b' * 32,
      'source_verified': false,
      'project_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
    });
    expect(utf8.encode(raw).length, greaterThan(65536));
    expect(
      () => f.diagnostics(reviewed: review, observation: o),
      throwsFormatException,
    );
  });
  test(
    'unknown diagnostic status and nested row order refuse with format errors',
    () {
      final r = Fixture().diagnostics();
      expect(
        () => ImportedLinkedDartDiagnosticsObservation.fromJson(
          jsonEncode(diagnosticsData(r)..['status'] = 'other'),
          request: r,
        ),
        throwsFormatException,
      );
      final reversed = Map.fromEntries(row().entries.toList().reversed);
      expect(
        () => ImportedLinkedDartDiagnosticsObservation.fromJson(
          jsonEncode(
            diagnosticsData(r)
              ..['status'] = 'issues'
              ..['diagnostics'] = [reversed],
          ),
          request: r,
        ),
        throwsFormatException,
      );
    },
  );
  test('independent ordered wire keys match the separate linked protocol', () {
    final r = Fixture().review(), d = Fixture().diagnostics();
    expect((jsonDecode(r.requestJson) as Map).keys.toList(), [
      'version',
      'scope',
      'diagnostics_profile',
      'comparison_request',
      'comparison_receipt_sha256',
      'sdk_root',
      'review_id',
      'source_verified',
      'mutation_authorized',
      'execution_authorized',
    ]);
    expect(r.responseBinding.keys.toList(), [
      'version',
      'scope',
      'diagnostics_profile',
      'request_sha256',
      'review_id',
      'comparison_request_sha256',
      'comparison_receipt_sha256',
      'root',
      'metadata_root',
      'common_root',
      'python',
      'original_copy',
      'proposed_copy',
      'copy_history_sha256',
      'edit_history_sha256',
      'copy_attempt_id',
      'edit_attempt_id',
      'sdk_root',
    ]);
    expect((jsonDecode(d.requestJson) as Map).keys.toList(), [
      'version',
      'scope',
      'diagnostics_profile',
      'sdk_review_request',
      'sdk_review_receipt_sha256',
      'sdk_identity',
      'replacement',
      'run_id',
      'source_verified',
      'project_verified',
      'mutation_authorized',
      'execution_authorized',
    ]);
    expect(d.responseBinding.keys.toList(), [
      'version',
      'scope',
      'diagnostics_profile',
      'request_sha256',
      'run_id',
      'sdk_review_request_sha256',
      'sdk_review_receipt_sha256',
      'comparison_request_sha256',
      'comparison_receipt_sha256',
      'root',
      'metadata_root',
      'common_root',
      'python',
      'original_copy',
      'proposed_copy',
      'copy_history_sha256',
      'edit_history_sha256',
      'copy_attempt_id',
      'edit_attempt_id',
      'sdk_identity_sha256',
      'selected_path',
      'source_sha256',
    ]);
    expect(
      ImportedLinkedDartSdkReviewObservation.fromJson(
        jsonEncode(reviewData(r)),
        request: r,
      ).recordJson,
      jsonEncode(reviewData(r)),
    );
    expect(
      ImportedLinkedDartDiagnosticsObservation.fromJson(
        jsonEncode(diagnosticsData(d)),
        request: d,
      ).recordJson,
      jsonEncode(diagnosticsData(d)),
    );
  });
}
