// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/models/imported_linked_commit_copy_record.dart';
import 'package:asg/models/imported_linked_commit_copy_recheck_request.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_linked_commit_copy_request_test.dart' show linkedCopyIntent;
import 'imported_linked_commit_copy_observation_test.dart'
    show linkedCopyReceipt;

void main() {
  final at = DateTime.utc(2026, 11, 22);
  ImportedLinkedCommitCopyRecord ready() {
    final copy = linkedCopyIntent();
    return ImportedLinkedCommitCopyRecord.empty('/project')
        .begin(copy, at)
        .settle(copy, linkedCopyReceipt(copy), at);
  }

  ImportedLinkedCommitCopyRecheckRequest request(
    ImportedLinkedCommitCopyRecord h,
  ) => ImportedLinkedCommitCopyRecheckRequest.create(
    history: h,
    python: '/trusted/python3',
    recheckId: 'c' * 32,
  );
  test('compact read intent binds exact prepared history without authority or bodies', () {
    final h = ready(), r = request(ready());
    final restored = ImportedLinkedCommitCopyRecheckRequest.restore(
      r.requestJson,
      history: h,
      python: r.python,
    );
    expect(restored.matches(r), true);
    expect(r.historyDigest, h.digest);
    expect(r.copyRequestDigest, h.lastPrepared!.request.digest);
    expect(r.expectedBytes, h.lastPrepared!.observation!.bytes);
    expect(r.protectedRoots, h.lastPrepared!.request.protectedRoots);
    expect(() => r.protectedRoots.add('/other'), throwsUnsupportedError);
    expect(r.sourceVerified, false);
    expect(r.authorizesMutation, false);
    expect(r.authorizesExecution, false);
    expect(r.authorizesCommit, false);
    expect(r.authorizesModelSharing, false);
    expect(r.workingTree, 'unknown');
    expect(r.conflict, 'unknown');
    final wire = jsonDecode(r.requestJson) as Map<String, dynamic>;
    expect(wire.containsKey('source_request'), false);
    expect(wire.containsKey('saved_comparison'), false);
    expect(wire.containsKey('replacement'), false);
    expect(utf8.encode(r.requestJson).length, lessThan(32768));
  });
  test('pending unconfirmed and newer unresolved histories refuse without mutation', () {
    final copy = linkedCopyIntent();
    final pending = ImportedLinkedCommitCopyRecord.empty('/project')
        .begin(copy, at);
    final unconfirmed = pending.settle(
      copy,
      linkedCopyReceipt(copy),
      at,
      unconfirmed: true,
    );
    final newer = ready().begin(linkedCopyIntent(id: 'b' * 32), at);
    for (final h in [
      ImportedLinkedCommitCopyRecord.empty('/project'),
      pending,
      unconfirmed,
      unconfirmed.acknowledge(at),
      newer,
    ]) {
      final raw = h.recordJson;
      expect(() => request(h), throwsFormatException);
      expect(h.recordJson, raw);
    }
  });
  test('acknowledged newer uncertainty selects older confirmed copy but binds new whole history', () {
    final old = ready(), second = linkedCopyIntent(id: 'b' * 32);
    final updated = old
        .begin(second, at)
        .settle(second, linkedCopyReceipt(second), at, unconfirmed: true)
        .acknowledge(at);
    final r = request(updated);
    expect(r.copyAttemptId, old.lastPrepared!.request.attemptId);
    expect(r.historyDigest, updated.digest);
    expect(r.historyDigest, isNot(old.digest));
    expect(
      () => ImportedLinkedCommitCopyRecheckRequest.restore(
        request(old).requestJson,
        history: updated,
        python: r.python,
      ),
      throwsFormatException,
    );
  });
  test(
    'every serialized fact is reconstructed and malformed envelopes refuse',
    () {
      final h = ready(), r = request(ready());
      void refuses(String raw) => expect(
        () => ImportedLinkedCommitCopyRecheckRequest.restore(
          raw,
          history: h,
          python: r.python,
        ),
        throwsFormatException,
      );
      final data = jsonDecode(r.requestJson) as Map<String, dynamic>;
      for (final key in data.keys) {
        final changed = {...data};
        final value = changed[key];
        changed[key] = value is String
            ? '${value}x'
            : value is int
            ? value + 1
            : true;
        refuses(jsonEncode(changed));
      }
      refuses(jsonEncode({...data, 'extra': false}));
      refuses('{"version":1,${r.requestJson.substring(1)}');
      refuses(const JsonEncoder.withIndent(' ').convert(data));
      refuses(' ' * 32769);
      expect(
        () => ImportedLinkedCommitCopyRecheckRequest.restore(
          r.requestJson,
          history: h,
          python: '/other/python3',
        ),
        throwsFormatException,
      );
    },
  );
  test('invalid nonce and runtime overlaps refuse before any host work', () {
    final h = ready(), r = request(ready());
    for (final python in [
      ...r.protectedRoots.map((p) => '$p/python3'),
      '${r.destination}/python3',
      '/python3',
      '/tools/runtime.app/python3',
      '/tools/../python3',
    ]) {
      expect(
        () => ImportedLinkedCommitCopyRecheckRequest.create(
          history: h,
          python: python,
          recheckId: 'c' * 32,
        ),
        throwsFormatException,
      );
    }
    for (final id in ['', '0' * 32, 'C' * 32, 'c' * 31]) {
      expect(
        () => ImportedLinkedCommitCopyRecheckRequest.create(
          history: h,
          python: r.python,
          recheckId: id,
        ),
        throwsFormatException,
      );
    }
    final next = ImportedLinkedCommitCopyRecheckRequest.create(
      history: h,
      python: r.python,
      recheckId: 'd' * 32,
    );
    expect(next.matches(r), false);
  });
  test('configured framework Python remains eligible while its storage is protected', () {
    final r = ImportedLinkedCommitCopyRecheckRequest.create(
      history: ready(),
      python:
          '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12',
      recheckId: 'e' * 32,
    );
    expect(r.python, contains('Python.framework'));
    expect(
      ImportedLinkedCommitCopyRecheckRequest.restore(
        r.requestJson,
        history: r.history,
        python: r.python,
      ).matches(r),
      true,
    );
  });
}
