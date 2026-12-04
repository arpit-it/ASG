// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_source_export_native.dart';

class CleanupFaultProcess implements Process {
  final exited = Completer<int>();
  int exitReads = 0, killCalls = 0;
  void Function()? onKill;
  @override
  int get pid => 424242;
  @override
  Future<int> get exitCode {
    exitReads++;
    return exited.future;
  }

  @override
  Stream<List<int>> get stdout => Stream.error(StateError('PRIVATE_CAPTURE'));
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  IOSink get stdin => throw UnsupportedError('No input for mkdir.');
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killCalls++;
    final f = onKill;
    onKill = null;
    f?.call();
    throw StateError('PRIVATE_KILL');
  }
}

void main() {
  for (final reviewed in [false, true]) {
    for (final outcome in ['pending', 'exited', 'exitError']) {
      test(
        '${reviewed ? 'reviewed' : 'fixed'} kill fault preserves $outcome ownership',
        () async {
          final tmp = await Directory.systemTemp.createTemp(
            'asg402-export-cleanup-',
          );
          final parent = await tmp.resolveSymbolicLinks();
          final child = CleanupFaultProcess();
          var starts = 0;
          final exporter = HtmlSourceExportNative(
            startDirectoryProcess: (_) async {
              if (++starts > 1) {
                throw ProcessException(
                  '/bin/mkdir',
                  [],
                  'fixed fixture refuses second start',
                );
              }
              return child;
            },
          );
          final fixed = HtmlExportRequest(
            input: HtmlSiteInput(
              title: 'Fixture',
              description: 'Never execute',
            ),
            parent: parent,
            folderName: 'fixture_site',
          );
          final untrusted = HtmlReviewedExportRequest(
            parent: parent,
            folderName: 'fixture_site',
            proposal: HtmlSourceProposal.decode(
              jsonEncode({
                'summary': 'Fixture',
                'files': {
                  'index.html': '<p>Fixture</p>',
                  'styles.css': 'p {color:black;}',
                },
              }),
            ),
          );
          Future<String> export() => reviewed
              ? exporter.exportReviewed(
                  request: untrusted,
                  confirmedRequest: untrusted,
                  authorizeWrite: () {},
                )
              : exporter.export(
                  request: fixed,
                  confirmedRequest: fixed,
                  authorizeWrite: () {},
                );
          Future<Object?> capture(Future<String> work) async {
            try {
              await work;
              return null;
            } catch (e) {
              return e;
            }
          }

          Future<Object?>? replay;
          child.onKill = () {
            // New export admission must already be blocked before calling external kill.
            replay = capture(export());
            if (outcome == 'exited') child.exited.complete(-9);
            if (outcome == 'exitError') {
              child.exited.completeError(StateError('PRIVATE_EXIT'));
            }
          };
          try {
            final failure = await capture(export());
            await replay;
            final pending = outcome != 'exited';
            expect(
              {
                'typed': failure is HtmlExportFailure,
                'private': !failure.toString().contains('PRIVATE'),
                'starts': starts,
                'pending': exporter.pendingDirectoryProcessIds,
              },
              {
                'typed': true,
                'private': true,
                'starts': 1,
                'pending': pending ? [child.pid] : <int>[],
              },
            );
            expect(
              (failure as HtmlExportFailure).directory,
              '$parent/fixture_site',
            );
            expect(
              failure.pendingDirectoryProcessId,
              pending ? child.pid : null,
            );
            expect(child.killCalls, 1);
            expect(await tmp.list().toList(), isEmpty);
            if (outcome == 'pending') {
              expect(await capture(export()), isA<StateError>());
              expect(starts, 1);
              child.exited.complete(-9);
              await Future<void>.delayed(Duration.zero);
              expect(exporter.pendingDirectoryProcessIds, isEmpty);
            }
            if (outcome == 'exitError') {
              expect(await capture(export()), isA<StateError>());
              expect(starts, 1);
            }
          } finally {
            if (!child.exited.isCompleted) child.exited.complete(-9);
            await Future<void>.delayed(Duration.zero);
            await tmp.delete(recursive: true);
          }
        },
        skip: Platform.isMacOS
            ? false
            : 'Native HTML export requires macOS; #400 acceptance deferred.',
      );
    }
  }
}
