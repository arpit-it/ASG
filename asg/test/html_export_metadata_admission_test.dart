// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_site_template.dart';
import 'package:asg/services/html/html_source_export_native.dart';

class ExitedDirectoryProcess implements Process {
  @override
  int get pid => 424242;
  @override
  Future<int> get exitCode => Future.value(0);
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  IOSink get stdin => throw UnsupportedError('No input.');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => false;
}

class CheckedDirectory implements Directory {
  CheckedDirectory(this.real, this.resolve);
  final Directory real;
  final Future<String> Function(Directory) resolve;
  @override
  String get path => real.path;
  @override
  Future<String> resolveSymbolicLinks() => resolve(real);
  @override
  Future<Directory> create({bool recursive = false}) =>
      real.create(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final reviewed in [false, true]) {
    for (final boundary in ['control', 'initialParent', 'createdDirectory']) {
      test(
        '${reviewed ? 'reviewed' : 'fixed'} $boundary metadata admission',
        () async {
          final revoke = boundary != 'control';
          final temp = await Directory.systemTemp.createTemp(
            'asg402-export-directory-',
          );
          final parent = await temp.resolveSymbolicLinks();
          final destination = '$parent/fixture_site';
          final dest = Directory(destination),
              root = Directory(parent),
              assets = Directory('$destination/assets');
          final real = {parent: root, destination: dest, assets.path: assets};
          final sentinel = File('$parent/retained.txt');
          await sentinel.writeAsString('preserved');
          final input = HtmlSiteInput(
            title: 'Fixture',
            description: 'No process execution',
          );
          final proposal = HtmlSourceProposal.decode(
            jsonEncode({
              'summary': 'Fixture',
              'files': {
                'index.html': '<p>Fixture</p>',
                'styles.css': 'p {color:black;}',
              },
            }),
          );
          final fixed = HtmlExportRequest(
            input: input,
            parent: parent,
            folderName: 'fixture_site',
          );
          final untrusted = HtmlReviewedExportRequest(
            proposal: proposal,
            parent: parent,
            folderName: 'fixture_site',
          );
          final entered = Completer<void>(), release = Completer<void>();
          var revoked = false,
              gated = false,
              postRevokedParentResolves = 0,
              postRevokedTypes = 0,
              starts = 0;
          try {
            await IOOverrides.runZoned(
              () async {
                final exporter = HtmlSourceExportNative(
                  startDirectoryProcess: (_) async {
                    starts++;
                    await dest.create();
                    return ExitedDirectoryProcess();
                  },
                );
                void authorize() {
                  if (revoked) throw StateError('revoked');
                }

                final pending = reviewed
                    ? exporter.exportReviewed(
                        request: untrusted,
                        confirmedRequest: untrusted,
                        authorizeWrite: authorize,
                      )
                    : exporter.export(
                        request: fixed,
                        confirmedRequest: fixed,
                        authorizeWrite: authorize,
                      );
                if (revoke) {
                  await entered.future;
                  revoked = true;
                  release.complete();
                  await expectLater(
                    pending,
                    boundary == 'initialParent'
                        ? throwsStateError
                        : throwsA(isA<HtmlExportFailure>()),
                  );
                } else {
                  expect(await pending, destination);
                }
              },
              createDirectory: (p) => CheckedDirectory(real[p]!, (d) async {
                if (revoked && d.path == parent) postRevokedParentResolves++;
                // Hold delivery after real resolution; admitted kernel IO is not canceled.
                final actual = await d.resolveSymbolicLinks();
                if (revoke &&
                    !gated &&
                    d.path ==
                        (boundary == 'initialParent' ? parent : destination)) {
                  gated = true;
                  entered.complete();
                  await release.future;
                }
                return actual;
              }),
              fseGetType: (p, follow) {
                if (revoked) postRevokedTypes++;
                return Zone.root.run(
                  () => FileSystemEntity.type(p, followLinks: follow),
                );
              },
            );
            expect(starts, boundary == 'initialParent' ? 0 : 1);
            expect(await sentinel.readAsString(), 'preserved');
            if (revoke) {
              if (boundary == 'initialParent') {
                expect(await dest.exists(), false);
              } else {
                expect(await dest.list().toList(), isEmpty);
              }
              expect(
                {
                  'parentResolves': postRevokedParentResolves,
                  'destinationTypes': postRevokedTypes,
                },
                {'parentResolves': 0, 'destinationTypes': 0},
              );
            } else {
              final sources = reviewed
                  ? proposal.files
                  : HtmlSiteTemplate().generate(input);
              for (final e in sources.entries) {
                expect(
                  await File('$destination/${e.key}').readAsString(),
                  e.value,
                );
              }
            }
          } finally {
            await temp.delete(recursive: true);
          }
        },
        skip: Platform.isMacOS
            ? false
            : 'Native HTML export requires macOS; #400 acceptance deferred.',
      );
    }
  }
}
