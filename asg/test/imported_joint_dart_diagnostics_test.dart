// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
// Supplied immutable data only; no SDK, native owner, producer or grant.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_dart_diagnostics.dart';
import 'package:asg/models/imported_joint_commit_copy_record.dart';
import 'package:asg/models/imported_joint_commit_copy_request.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_observation.dart';
import 'package:asg/models/imported_joint_commit_copy_recheck_request.dart';
import 'package:asg/models/imported_joint_commit_edit_comparison_observation.dart';
import 'package:asg/models/imported_joint_commit_edit_request.dart';
import 'package:asg/models/imported_joint_commit_proposal.dart';
import 'package:asg/models/imported_joint_commit_proposal_record.dart';
import 'package:asg/models/imported_joint_dart_sdk_review.dart';
import 'package:asg/models/imported_joint_dart_diagnostics.dart';
import 'package:asg/models/imported_source_proposal.dart'
    show ImportedSourceProposal;

import 'imported_joint_commit_copy_recheck_observation_test.dart'
    show jointRecheckReceiptData;
import 'imported_joint_commit_copy_wire_test.dart'
    show jointCopyRequest, linkedCopyReceipt;
import 'imported_joint_commit_edit_comparison_observation_test.dart'
    show receipt;
import 'imported_joint_commit_edit_comparison_request_test.dart'
    show at, history, intent;
import 'imported_joint_dart_sdk_review_wire_test.dart' show sdkRequest;

// Rebuild the saved comparison and its receipts for the actual proposed text.
ImportedJointDartSdkReviewRequest _reviewForText(String text) {
  final base = jointCopyRequest();
  final proposal = base.saved.proposal;
  final saved = ImportedJointCommitProposalRecord.create(
    proposal: ImportedJointCommitProposal.fromHistoricalPlan(
      root: proposal.root,
      planRaw: proposal.planRaw,
      path: proposal.source.path,
      replacement: text,
    ),
    recordedAt: base.saved.recordedAt,
  );
  final copy = ImportedJointCommitCopyRequest.create(
    saved: saved,
    sourceRecord: base.sourceRecord,
    destination: base.destination,
    attemptId: base.attemptId,
  );
  final copies = ImportedJointCommitCopyRecord.empty(copy.root)
      .begin(copy, at)
      .settle(copy, linkedCopyReceipt(copy), at);
  final read = ImportedJointCommitCopyRecheckRequest.create(
    history: copies,
    python: '/trusted/python3',
    recheckId: 'c' * 32,
  );
  final edit = ImportedJointCommitEditRequest.create(
    copyHistory: copies,
    saved: saved,
    currentPlan: saved.proposal.plan,
    reviewed: read,
    observation: ImportedJointCommitCopyRecheckObservation.fromJson(
      jsonEncode(jointRecheckReceiptData(read)),
      request: read,
    ),
    python: read.python,
    destination: '/proposed-output',
    attemptId: 'd' * 32,
  );
  final pair = intent(copies: copies, edits: history(edit));
  return ImportedJointDartSdkReviewRequest.create(
    copyHistory: copies,
    editHistory: pair.editHistory,
    compared: pair,
    observation: ImportedJointCommitEditComparisonObservation.fromJson(
      jsonEncode(receipt(pair)),
      request: pair,
    ),
    python: pair.python,
    sdkRoot: '/sdk',
    reviewId: 'a' * 32,
  );
}

ImportedJointDartDiagnosticsRequest suppliedRequest({
  String sdkRoot = '/sdk',
  String recordedAt = '2026-12-17T00:00:00.000Z',
  String? runId,
}) {
  return _reviewedRequest(sdkRequest(sdk: sdkRoot), recordedAt, runId);
}

ImportedJointDartDiagnosticsRequest _reviewedRequest(
  ImportedJointDartSdkReviewRequest review,
  String recordedAt,
  String? runId,
) {
  final compared = review.comparison;
  final identity = ImportedDartSdkIdentity.create(
    root: review.sdkRoot,
    version: '3.12.0',
    runtimeHash: '1' * 64,
    analyzerHash: '2' * 64,
    libraryHash: '3' * 64,
    libraryFiles: 1,
    libraryBytes: 0,
  );
  final observation = ImportedJointDartSdkReviewObservation.fromJson(
    jsonEncode({
      ...review.responseBinding,
      'status': 'reviewed',
      'reason': null,
      'sdk_identity': identity.recordJson,
      'descriptor_peak': 16,
      'read_bytes': 0,
      'metadata_bytes': 0,
      'source_verified': false,
      'project_verified': false,
      'mutation_authorized': false,
      'execution_authorized': false,
      'recorded_at': recordedAt,
    }),
    request: review,
  );
  return ImportedJointDartDiagnosticsRequest.create(
    copyHistory: compared.copyHistory,
    editHistory: compared.editHistory,
    compared: compared,
    observation: review.comparisonObservation,
    python: compared.python,
    sdkReviewRequest: review,
    sdkReviewObservation: observation,
    runId: runId ?? 'a' * 32,
  );
}

ImportedJointDartDiagnosticsRequest restore(
  String raw,
  ImportedJointDartDiagnosticsRequest r,
) {
  final c = r.comparison;
  return ImportedJointDartDiagnosticsRequest.restore(
    raw,
    copyHistory: c.copyHistory,
    editHistory: c.editHistory,
    compared: c,
    observation: r.sdkReviewRequest.comparisonObservation,
    python: c.python,
    sdkReviewRequest: r.sdkReviewRequest,
    sdkReviewObservation: r.sdkReviewObservation,
  );
}

Map<String, Object?> suppliedResult(ImportedJointDartDiagnosticsRequest r) => {
  ...r.responseBinding,
  'status': 'clean',
  'reason': null,
  'protocol_version': '1.40.1',
  'diagnostics': [],
  'source_verified': false,
  'project_verified': false,
  'mutation_authorized': false,
  'execution_authorized': false,
  'recorded_at': '2026-12-17T00:00:00.000Z',
};

Map<String, Object> suppliedFinding(int offset, int line, int column) => {
  'severity': 'ERROR',
  'type': 'COMPILE_TIME_ERROR',
  'code': 'undefined_identifier',
  'message': 'fixed supplied finding',
  'offset': offset,
  'length': 0,
  'line': line,
  'column': column,
};

void main() {
  test('completed Unicode result matches the Python protocol bytes', () {
    final request = suppliedRequest();
    final row = {
      ...suppliedFinding(0, 1, 1),
      'severity': 'WARNING',
      'type': 'STATIC_WARNING',
      'code': 'unused_local_variable',
      'message': 'é😀\n"quoted"',
      'length': 1,
    };
    final wire = utf8.encode(
      jsonEncode({
        ...suppliedResult(request),
        'status': 'issues',
        'diagnostics': [row],
      }),
    );
    expect(wire.length, 3008);
    expect(
      sha256.convert(wire).toString(),
      '6f2ed74729be861fde20dbd1f6d386c9ae01dbfae40a8583d6febf50114f2708',
    );
    final parsed = ImportedJointDartDiagnosticsObservation.fromBytes(
      wire,
      request: request,
    );
    expect(parsed.diagnostics.single.message, row['message']);
    expect(utf8.encode(parsed.recordJson), wire);
  });

  test('file details identify the compared bytes for each exact request', () {
    String digest(String text) => sha256.convert(utf8.encode(text)).toString();
    final request = suppliedRequest();
    final raw = request.requestJson;
    final receipt = request.sdkReviewRequest.comparisonObservation.recordJson;
    final pair = jsonDecode(receipt) as Map<String, dynamic>;
    final original = request.comparison.copyHistory.lastPrepared!.request;
    final selected = original.selectedFiles.singleWhere(
      (file) => file.source.path == 'lib/main.dart',
    );
    final before = selected.source.text;
    final edit = request.comparison.editHistory.lastPrepared!.request;
    final after = edit.replacement;
    final bytes = utf8.encode(after);
    final proposedBlob = sha1.convert([
      ...ascii.encode('blob ${bytes.length}'),
      0,
      ...bytes,
    ]).toString();
    JointDiagnosticsFileDetails expected(String requestDigest) => (
      commit: original.commit,
      diagnosticsProfile: 'explicit-joint-source-only-diagnostics-v1',
      python: pair['python'] as String,
      selectedPath: 'lib/main.dart',
      originalCopy: pair['original_copy'] as String,
      proposedCopy: pair['proposed_copy'] as String,
      beforeGitBlob: selected.gitBlob,
      afterGitBlob: proposedBlob,
      beforeMode: selected.mode,
      afterMode: edit.mode,
      beforeByteLength: utf8.encode(before).length,
      afterByteLength: bytes.length,
      beforeSha256: digest(before),
      afterSha256: digest(after),
      comparedAt: DateTime.utc(2026, 11, 22),
      comparisonReceiptDigest: digest(receipt),
      requestDigest: requestDigest,
    );

    final details = request.fileDetails;
    expect(details, expected(digest(raw)));
    expect(details.comparedAt, isNot(request.reviewDetails.recordedAt));
    expect(details.beforeByteLength, isNot(request.comparison.originalBytes));
    expect(details.afterByteLength, isNot(request.comparison.proposedBytes));
    final restored = restore(raw, request);
    expect(restored.fileDetails, details);
    expect(restored.requestJson, raw);
    // Same v1 request as the supplied Python protocol fixture.
    expect(
      restored.digest,
      '77414362e9f0ec82e1804f57cbe34bc9ad82a40184032162392d6602260ece45',
    );
    final next = suppliedRequest(runId: '0123456789abcdef' * 2);
    expect(next.fileDetails.requestDigest, isNot(details.requestDigest));
    expect(next.fileDetails, expected(digest(next.requestJson)));
    final display = next.fileDetails.toString();
    for (final hidden in [
      before,
      after,
      edit.saved.proposal.plan.text,
      '/PRIVATE_LITERAL/document',
      next.runId,
      next.requestJson,
      next.sdkReviewRequest.requestJson,
    ]) {
      expect(display, isNot(contains(hidden)));
    }
  });

  test('the selected text limit counts UTF-8 bytes', () {
    const limit = ImportedJointDartDiagnosticsRequest.sourceByteLimit;
    expect(limit, 16 * 1024);
    final boundary = 'Ω' * (limit ~/ 2);
    expect(ImportedSourceProposal.validText(boundary), isTrue);
    expect(ImportedSourceProposal.validText('${boundary}a'), isFalse);
  });

  test('review details contain only the dated SDK and request identities', () {
    String digest(String raw) => sha256.convert(utf8.encode(raw)).toString();
    final request = suppliedRequest(sdkRoot: '/sdk-Ω');
    final raw = request.requestJson;
    final intent = jsonDecode(raw) as Map<String, dynamic>;
    final nested = intent['sdk_review_request'] as String;
    final review = jsonDecode(nested) as Map<String, dynamic>;
    final JointDiagnosticsReviewDetails expected = (
      requestDigest: digest(raw),
      sdkRoot: '/sdk-Ω',
      sdkDigest: digest(intent['sdk_identity'] as String),
      sdkReviewRequestDigest: digest(nested),
      sdkReviewReceiptDigest: digest(request.sdkReviewObservation.recordJson),
      comparisonDigest: digest(review['comparison_request'] as String),
      recordedAt: DateTime.utc(2026, 12, 17),
    );
    expect(request.reviewDetails, expected);
    expect(restore(raw, request).reviewDetails, expected);
  });

  test('a new run changes only the diagnostics request identity', () {
    final first = suppliedRequest().reviewDetails;
    final next = suppliedRequest(runId: 'b' * 32).reviewDetails;
    expect(next.requestDigest, isNot(first.requestDigest));
    expect(next, (
      requestDigest: next.requestDigest,
      sdkRoot: first.sdkRoot,
      sdkDigest: first.sdkDigest,
      sdkReviewRequestDigest: first.sdkReviewRequestDigest,
      sdkReviewReceiptDigest: first.sdkReviewReceiptDigest,
      comparisonDigest: first.comparisonDigest,
      recordedAt: first.recordedAt,
    ));
  });

  test('the same comparison distinguishes a newer receipt and another SDK', () {
    final first = suppliedRequest().reviewDetails;
    final later = suppliedRequest(recordedAt: '2026-12-18T01:02:03.000Z')
        .reviewDetails;
    final other = suppliedRequest(sdkRoot: '/another-sdk').reviewDetails;
    for (final details in [later, other]) {
      expect(details.comparisonDigest, first.comparisonDigest);
      expect(details.requestDigest, isNot(first.requestDigest));
      expect(
        details.sdkReviewReceiptDigest,
        isNot(first.sdkReviewReceiptDigest),
      );
    }
    expect(later.recordedAt, DateTime.utc(2026, 12, 18, 1, 2, 3));
    expect(later.sdkDigest, first.sdkDigest);
    expect(later.sdkReviewRequestDigest, first.sdkReviewRequestDigest);
    expect(other.sdkRoot, '/another-sdk');
    expect(other.sdkDigest, isNot(first.sdkDigest));
    expect(other.sdkReviewRequestDigest, isNot(first.sdkReviewRequestDigest));
  });

  test('strict source-only v1 retains joint provenance without authority', () {
    final r = suppliedRequest(),
        data =
            jsonDecode(suppliedRequest().requestJson) as Map<String, dynamic>;
    expect(data['version'], 1);
    expect(data.containsKey('support_manifest'), false);
    expect(r.diagnosticsProfile, 'explicit-joint-source-only-diagnostics-v1');
    expect(r.responseBinding['document_context_sha256'], isNotNull);
    expect(r.responseBinding['fresh_read_receipt_sha256'], isNotNull);
    expect(restore(r.requestJson, r).requestJson, r.requestJson);
    expect(r.authorizesRead, false);
    expect(r.authorizesExecution, false);
    expect(r.authorizesMutation, false);
    expect(r.verifiesProject, false);
  });
  test('support version or manifest is rejected before restoration', () {
    final r = suppliedRequest(),
        d = jsonDecode(suppliedRequest().requestJson) as Map<String, dynamic>;
    for (final change in [
      {'version': 2},
      {'version': 2, 'support_manifest': '{}'},
      {'support_manifest': '{}'},
      {'version': 1.0},
      {'version': true},
    ]) {
      expect(
        () => restore(jsonEncode({...d, ...change}), r),
        throwsFormatException,
      );
    }
  });
  test('legacy and SDK-only scopes cannot become joint source intent', () {
    final r = suppliedRequest(),
        d = jsonDecode(suppliedRequest().requestJson) as Map<String, dynamic>;
    for (final change in [
      {'scope': 'imported-linked-dart-diagnostics-request'},
      {'scope': 'imported-joint-dart-sdk-review-request'},
      {'diagnostics_profile': 'explicit-linked-isolated-dart-diagnostics-v1'},
      {'sdk_review_request': '{}'},
      {'extra_authority': true},
      {'execution_authorized': true},
    ]) {
      expect(
        () => restore(jsonEncode({...d, ...change}), r),
        throwsFormatException,
      );
    }
  });
  test('duplicate keys changed source and nonce cannot restore', () {
    final r = suppliedRequest(),
        d = jsonDecode(suppliedRequest().requestJson) as Map<String, dynamic>;
    expect(
      () => restore(
        '${r.requestJson.substring(0, r.requestJson.length - 1)},"version":1}',
        r,
      ),
      throwsFormatException,
    );
    for (final change in [
      {'replacement': 'different unapproved bytes'},
      {'run_id': '0' * 32},
    ]) {
      expect(
        () => restore(jsonEncode({...d, ...change}), r),
        throwsFormatException,
      );
    }
  });
  test('legacy result and changed joint identity never decode', () {
    final r = suppliedRequest(), data = suppliedResult(suppliedRequest());
    expect(
      ImportedJointDartDiagnosticsObservation.fromJson(
        jsonEncode(data),
        request: r,
      ).completed,
      true,
    );
    for (final change in [
      {'scope': 'imported-linked-dart-diagnostics'},
      {'document_context_sha256': '0' * 64},
      {'request_sha256': '0' * 64},
      {'execution_authorized': true},
    ]) {
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromJson(
          jsonEncode({...data, ...change}),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
  test('every result identity and authority flag remains bound', () {
    final r = suppliedRequest();
    final data = suppliedResult(r);
    for (final entry in r.responseBinding.entries) {
      final changed = entry.value is int ? 999 : 'different-bound-value';
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromJson(
          jsonEncode({...data, entry.key: changed}),
          request: r,
        ),
        throwsFormatException,
        reason: entry.key,
      );
    }
    for (final flag in [
      'source_verified',
      'project_verified',
      'mutation_authorized',
      'execution_authorized',
    ]) {
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromJson(
          jsonEncode({...data, flag: true}),
          request: r,
        ),
        throwsFormatException,
        reason: flag,
      );
    }
  });
  test('findings match UTF-16 positions across mixed line endings', () {
    const text = '😀A\r\n\nB\rC\n';
    final request = _reviewedRequest(
      _reviewForText(text),
      '2026-12-17T00:00:00.000Z',
      null,
    );
    expect(request.replacement, text);
    final result = {...suppliedResult(request), 'status': 'issues'};
    final valid = [
      suppliedFinding(10, 5, 1), // Trailing empty line at EOF.
      suppliedFinding(4, 1, 5), // LF within CRLF.
      suppliedFinding(1, 1, 2), // Second UTF-16 unit of the emoji.
      suppliedFinding(8, 4, 1),
      suppliedFinding(2, 1, 3),
      suppliedFinding(5, 2, 1),
      suppliedFinding(6, 3, 1),
      suppliedFinding(0, 1, 1),
    ];
    final raw = jsonEncode({...result, 'diagnostics': valid});
    final parsed = ImportedJointDartDiagnosticsObservation.fromJson(
      raw,
      request: request,
    );
    expect(parsed.recordJson, raw);
    expect(parsed.diagnostics.map((row) => row.offset), [
      10,
      4,
      1,
      8,
      2,
      5,
      6,
      0,
    ]);
    for (final bad in [
      suppliedFinding(0, 2, 1),
      suppliedFinding(0, 1, 2),
      suppliedFinding(1, 1, 1),
      suppliedFinding(2, 1, 2),
      suppliedFinding(4, 2, 1),
      suppliedFinding(5, 1, 6),
      suppliedFinding(8, 3, 3),
      suppliedFinding(10, 4, 3),
    ]) {
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromJson(
          jsonEncode({
            ...result,
            'diagnostics': [...valid, bad],
          }),
          request: request,
        ),
        throwsFormatException,
        reason: bad.toString(),
      );
    }
  });

  test(
    'complete results must fit the UTF-8 budget even below 100 findings',
    () {
      const limit = ImportedJointDartDiagnosticsObservation.responseLimit;
      expect(limit, 32768);
      final request = suppliedRequest();
      final rows = List.generate(
        16,
        (_) => suppliedFinding(0, 1, 1)..['message'] = 'é',
      );
      String encode() => jsonEncode({
        ...suppliedResult(request),
        'status': 'issues',
        'diagnostics': rows,
      });
      // Fill the space left by this request's metadata and the finding fields.
      final remaining = limit - utf8.encode(encode()).length;
      final groupBytes = 2 * rows.length;
      final message = 'é' * (1 + remaining ~/ groupBytes);
      for (final row in rows) {
        row['message'] = message;
      }
      final last = message + 'x' * (remaining % groupBytes);
      rows.last['message'] = last;
      final raw = encode();
      expect(utf8.encode(raw), hasLength(limit));
      final accepted = ImportedJointDartDiagnosticsObservation.fromJson(
        raw,
        request: request,
      );
      expect(accepted.recordJson, raw);
      expect(accepted.diagnostics, hasLength(rows.length));
      expect(accepted.diagnostics.last.message, last);
      final frame = utf8.encode(raw);
      final fromBytes = ImportedJointDartDiagnosticsObservation.fromBytes(
        frame,
        request: request,
      );
      frame.fillRange(0, frame.length, 0);
      expect(fromBytes.recordJson, raw);
      expect(fromBytes.diagnostics.last.message, last);

      rows.last['message'] = '${last}x';
      final overflow = encode();
      expect(overflow.length, lessThan(limit));
      expect(utf8.encode(overflow), hasLength(limit + 1));
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromBytes(
          utf8.encode(overflow),
          request: request,
        ),
        throwsFormatException,
      );
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromJson(
          overflow,
          request: request,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'a UTF-8 signature cannot disappear from a supplied diagnostics result',
    () {
      final request = suppliedRequest();
      final raw = jsonEncode(suppliedResult(request));
      final bytes = Uint8List.fromList([0xef, 0xbb, 0xbf, ...utf8.encode(raw)]);
      // A string-only check cannot distinguish these two inputs.
      expect(utf8.decode(bytes), raw);
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromBytes(
          bytes,
          request: request,
        ),
        throwsFormatException,
      );
    },
  );

  test('supplied diagnostics bytes require one complete canonical object', () {
    final request = suppliedRequest();
    final data = suppliedResult(request);
    final row = suppliedFinding(0, 1, 1)..['message'] = 'a\ufeffé😀';
    final raw = jsonEncode({
      ...data,
      'status': 'issues',
      'diagnostics': [row],
    });
    final frame = utf8.encode(raw);
    final accepted = ImportedJointDartDiagnosticsObservation.fromBytes(
      frame,
      request: request,
    );
    expect(accepted.diagnostics.single.message, row['message']);
    final badUtf8 = Uint8List.fromList(frame);
    badUtf8[frame.indexOf(0xc3)] = 0xff;
    for (final invalid in [
      Uint8List(0),
      badUtf8,
      Uint8List.sublistView(frame, 0, frame.length - 1),
      utf8.encode(' $raw'),
      utf8.encode('$raw\n'),
      utf8.encode('$raw$raw'),
    ]) {
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromBytes(
          invalid,
          request: request,
        ),
        throwsFormatException,
      );
    }
  });

  test('output limit refusal cannot include partial findings', () {
    final request = suppliedRequest();
    final refusal = {
      ...suppliedResult(request),
      'status': 'unavailable',
      'reason': 'output_limit',
      'protocol_version': null,
    };
    final result = ImportedJointDartDiagnosticsObservation.fromJson(
      jsonEncode(refusal),
      request: request,
    );
    expect(result.completed, isFalse);
    expect(result.reason, 'output_limit');
    expect(result.diagnostics, isEmpty);
    expect(result.authorizesExecution, isFalse);
    expect(
      () => ImportedJointDartDiagnosticsObservation.fromJson(
        jsonEncode({
          ...refusal,
          'diagnostics': [suppliedFinding(0, 1, 1)],
        }),
        request: request,
      ),
      throwsFormatException,
    );
  });

  test('finding count and UTF16 ranges are bounded supplied data', () {
    final r = suppliedRequest(), data = suppliedResult(suppliedRequest());
    final row = suppliedFinding(0, 1, 1);
    final valid = {
      ...data,
      'status': 'issues',
      'diagnostics': [row],
    };
    expect(
      ImportedJointDartDiagnosticsObservation.fromJson(
        jsonEncode(valid),
        request: r,
      ).diagnostics.length,
      1,
    );
    const limit = ImportedJointDartDiagnosticsObservation.findingLimit;
    expect(limit, 100);
    expect(
      ImportedJointDartDiagnosticsObservation.fromJson(
        jsonEncode({...valid, 'diagnostics': List.filled(limit, row)}),
        request: r,
      ).diagnostics,
      hasLength(limit),
    );
    expect(
      () => ImportedJointDartDiagnosticsObservation.fromJson(
        jsonEncode({...valid, 'diagnostics': List.filled(limit + 1, row)}),
        request: r,
      ),
      throwsFormatException,
    );
    for (final change in [
      {'offset': r.replacement.length + 1},
      {'line': 0},
      {'severity': 'error'},
    ]) {
      expect(
        () => ImportedJointDartDiagnosticsObservation.fromJson(
          jsonEncode({
            ...valid,
            'diagnostics': [
              {...row, ...change},
            ],
          }),
          request: r,
        ),
        throwsFormatException,
      );
    }
  });
}
