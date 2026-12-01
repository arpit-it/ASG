// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_receipt_native.dart';

/// Keep real filesystem identity checks, controlling only enumeration delivery.
class ObservedDirectory implements Directory {
  ObservedDirectory(this.delegate, this.entries);
  final Directory delegate;
  final Stream<FileSystemEntity> Function() entries;
  @override
  String get path => delegate.path;
  @override
  Directory get absolute => delegate.absolute;
  @override
  Future<bool> exists() => delegate.exists();
  @override
  Future<String> resolveSymbolicLinks() => delegate.resolveSymbolicLinks();
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    expect(recursive, isFalse);
    expect(followLinks, isFalse);
    return entries();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  if (Platform.isWindows) {
    test(
      'POSIX receipt discovery',
      () {},
      skip: 'Unavailable platform acceptance remains deferred under #400.',
    );
    return;
  }

  late Directory temporary, root;
  late CandidateVerificationRun run;
  setUp(() async {
    final created = await Directory.systemTemp.createTemp(
      'asg-receipt-discovery-',
    );
    temporary = Directory(await created.resolveSymbolicLinks());
    root = await Directory('${temporary.path}/receipts').create();
    run = CandidateVerificationRun(
      number: 1,
      startedAt: DateTime.utc(2026),
      finished: false,
      dispatchId: 'owned-task:3',
      snapshot: GeneratedProject(
        directory: '${temporary.path}/candidate',
        sdk: '${temporary.path}/sdk',
        python: 'python3',
        sources: {'lib/main.dart': 'a' * 64},
        confined: true,
        checkpointVersion: 1,
        phase: SourceGenerationPhase.verifying,
        pendingOperation: 'resolve',
      ),
    );
  });
  tearDown(() async => temporary.delete(recursive: true));

  test(
    'second matching dispatch cancels discovery before unrelated tail',
    () async {
      final prefix = '${sha256.convert(utf8.encode(run.dispatchId!))}-';
      final first = await root.createTemp(prefix);
      final second = await root.createTemp(prefix);
      // Directory.createTemp inherits platform permissions; receipt fixtures
      // must explicitly meet the same private-directory contract on Linux.
      for (final directory in [first, second]) {
        final result = await Process.run('/bin/chmod', ['700', directory.path]);
        expect(result.exitCode, 0);
        expect((await directory.stat()).mode & 0x3f, 0);
      }
      var delivered = 0;
      var closed = false;
      Stream<FileSystemEntity> entries() async* {
        try {
          delivered++;
          yield first;
          delivered++;
          yield second;
          throw StateError('Unrelated tail must not be consumed.');
        } finally {
          closed = true;
        }
      }

      final files = CandidateReceiptFiles(
        root: () async => ObservedDirectory(root, entries),
      );
      await expectLater(
        files.read(run),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'ambiguity',
            'Ambiguous candidate receipt dispatch.',
          ),
        ),
      );
      expect(delivered, 2);
      expect(closed, isTrue);
    },
  );

  test('large unrelated history remains absent without opening its entries', () async {
    for (var i = 0; i < 1024; i++) {
      await Directory('${root.path}/unrelated-$i').create();
    }
    // An unrelated dangling link is neither followed nor treated as a dispatch.
    await Link('${root.path}/unrelated-link')
        .create('${temporary.path}/absent');
    final files = CandidateReceiptFiles(root: () async => root);
    expect(await files.read(run), isEmpty);
  });

  test('matching link remains a refused dispatch', () async {
    final prefix = '${sha256.convert(utf8.encode(run.dispatchId!))}-';
    final outside = await temporary.createTemp('owned-target-');
    await Link('${root.path}/${prefix}linked').create(outside.path);
    final files = CandidateReceiptFiles(root: () async => root);
    await expectLater(
      files.read(run),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'linked dispatch',
          'Linked candidate receipt dispatch refused.',
        ),
      ),
    );
  });

  test('enumeration error cannot become missing receipt evidence', () async {
    Stream<FileSystemEntity> entries() async* {
      yield Directory('${root.path}/unrelated');
      throw const FileSystemException('Owned fixture listing failed.');
    }

    final files = CandidateReceiptFiles(
      root: () async => ObservedDirectory(root, entries),
    );
    await expectLater(files.read(run), throwsA(isA<FileSystemException>()));
  });
}
