// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/candidate_verification_run.dart';
import 'package:asg/models/plan_approval.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/candidate_receipt_native.dart';

class ReservationRoot implements Directory {
  ReservationRoot(
    this.delegate, {
    this.barrier = false,
    this.failAllocation = false,
  });
  final Directory delegate;
  final bool barrier;
  bool failAllocation;
  final gate = Completer<void>();
  int scans = 0;
  @override
  String get path => delegate.path;
  @override
  Directory get parent => delegate.parent;
  @override
  Directory get absolute => delegate.absolute;
  @override
  Future<bool> exists() => delegate.exists();
  @override
  Future<String> resolveSymbolicLinks() => delegate.resolveSymbolicLinks();
  @override
  Future<Directory> create({bool recursive = false}) =>
      delegate.create(recursive: recursive);
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    yield* delegate.list(recursive: recursive, followLinks: followLinks);
    if (barrier) {
      scans++;
      if (scans == 2) gate.complete();
      await gate.future.timeout(const Duration(seconds: 2));
    }
  }

  @override
  Future<Directory> createTemp([String? prefix]) {
    if (failAllocation) {
      throw const FileSystemException('Owned allocation failure.');
    }
    return delegate.createTemp(prefix);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  if (Platform.isWindows) {
    test(
      'POSIX receipt reservation',
      () {},
      skip: 'Unavailable platform acceptance remains deferred under #400.',
    );
    return;
  }
  late Directory temporary, root, candidate, sdk;
  setUp(() async {
    final created = await Directory.systemTemp.createTemp(
      'asg-receipt-reservation-',
    );
    temporary = Directory(await created.resolveSymbolicLinks());
    root = await Directory('${temporary.path}/receipts').create();
    candidate = await Directory('${temporary.path}/candidate').create();
    sdk = await Directory('${temporary.path}/sdk').create();
  });
  tearDown(() async => temporary.delete(recursive: true));
  CandidateVerificationRun run(String id) => CandidateVerificationRun(
    number: 1,
    startedAt: DateTime.utc(2026),
    finished: false,
    dispatchId: id,
    snapshot: GeneratedProject(
      directory: candidate.path,
      sdk: sdk.path,
      python: 'python3',
      sources: {'lib/main.dart': 'a' * 64},
      confined: true,
      checkpointVersion: 1,
      phase: SourceGenerationPhase.verifying,
      pendingOperation: 'resolve',
      approval: PlanApproval(
        messageIndex: 0,
        content: 'fixture approval',
        context: 'inputs',
        approved: true,
        recordedAt: DateTime.utc(2026),
      ),
    ),
  );
  File marker(String id) =>
      File('${root.path}/.${sha256.convert(utf8.encode(id))}.reserved');

  test(
    'concurrent empty checks admit exactly one same-dispatch preparation',
    () async {
      final observed = ReservationRoot(root, barrier: true);
      final files = CandidateReceiptFiles(root: () async => observed);
      Future<Object> prepare() async {
        try {
          return await files.prepare(run('owned:3'), () {});
        } catch (error) {
          return error;
        }
      }

      final results = await Future.wait([prepare(), prepare()]);
      expect(results.whereType<String>(), hasLength(1));
      expect(results.whereType<StateError>(), hasLength(1));
      expect(
        (results.whereType<StateError>().single).message,
        'Candidate receipt dispatch already reserved.',
      );
      expect(await marker('owned:3').exists(), isTrue);
      final contexts = await root
          .list(recursive: true)
          .where((entry) => entry.path.endsWith('/context.json'))
          .toList();
      expect(contexts, hasLength(1));
      expect(await files.read(run('owned:3')), isEmpty);
    },
  );

  test('independent dispatches reserve independently and legacy directories still refuse', () async {
    final files = CandidateReceiptFiles(root: () async => root);
    final paths = await Future.wait([
      files.prepare(run('owned:3'), () {}),
      files.prepare(run('owned:4'), () {}),
    ]);
    expect(paths.toSet(), hasLength(2));
    // Removing only this fixture's marker models a version-1 legacy directory.
    await marker('owned:3').delete();
    await expectLater(files.prepare(run('owned:3'), () {}), throwsStateError);
    expect(await File('${paths.first}/context.json').exists(), isTrue);
  });

  test(
    'existing reservation files and links are never overwritten or followed',
    () async {
      final files = CandidateReceiptFiles(root: () async => root);
      await marker('owned:3').writeAsString('retained reservation');
      await expectLater(files.prepare(run('owned:3'), () {}), throwsStateError);
      expect(await marker('owned:3').readAsString(), 'retained reservation');
      final target = File('${temporary.path}/owned-target');
      await target.writeAsString('preserved');
      await Link(marker('owned:4').path).create(target.path);
      await expectLater(files.prepare(run('owned:4'), () {}), throwsStateError);
      expect(await target.readAsString(), 'preserved');
    },
  );

  test(
    'allocation failure retains reservation and refuses same-dispatch replay',
    () async {
      final observed = ReservationRoot(root, failAllocation: true);
      final files = CandidateReceiptFiles(root: () async => observed);
      await expectLater(
        files.prepare(run('owned:3'), () {}),
        throwsA(isA<FileSystemException>()),
      );
      expect(await marker('owned:3').exists(), isTrue);
      observed.failAllocation = false;
      await expectLater(files.prepare(run('owned:3'), () {}), throwsStateError);
      expect(await files.prepare(run('owned:4'), () {}), isNotEmpty);
    },
  );

  test('revoked consent after reservation leaves no context and no reusable dispatch', () async {
    final files = CandidateReceiptFiles(root: () async => root);
    await expectLater(
      files.prepare(run('owned:3'), () {
        if (marker('owned:3').existsSync()) {
          throw StateError('Owned cancellation.');
        }
      }),
      throwsStateError,
    );
    expect(await marker('owned:3').exists(), isTrue);
    expect(
      await root.list().where((entry) => entry is Directory).toList(),
      isEmpty,
    );
    await expectLater(files.prepare(run('owned:3'), () {}), throwsStateError);
  });
}
