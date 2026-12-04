// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/html/html_site_input.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/services/html/html_site_template.dart';
import 'package:asg/services/html/html_source_check_native.dart';
import 'package:asg/services/html/html_reviewed_source_check_native.dart';

class Counts {
  int resolves = 0, opens = 0, reads = 0;
}

class CheckedFile implements File {
  CheckedFile(this.real, this.counts);
  final File real;
  final Counts counts;
  @override
  String get path => real.path;
  @override
  Future<String> resolveSymbolicLinks() {
    counts.resolves++;
    return real.resolveSymbolicLinks();
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    counts.opens++;
    return CheckedReader(await real.open(mode: mode), counts);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class CheckedReader implements RandomAccessFile {
  CheckedReader(this.real, this.counts);
  final RandomAccessFile real;
  final Counts counts;
  @override
  Future<Uint8List> read(int bytes) {
    counts.reads++;
    return real.read(bytes);
  }

  @override
  Future<void> close() => real.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final reviewed in [false, true]) {
    for (final revoke in [false, true]) {
      test(
        '${reviewed ? 'reviewed' : 'fixed'} ${revoke ? 'revoked type delivery' : 'unchanged source control'}',
        () async {
          final temp = await Directory.systemTemp.createTemp(
            'asg402-metadata-',
          );
          final dir = Directory(await temp.resolveSymbolicLinks());
          final input = HtmlSiteInput(
            title: 'My site',
            description: 'Fixed fixture',
          );
          final proposal = HtmlSourceProposal.decode(
            jsonEncode({
              'summary': 'Fixture',
              'files': {
                'index.html': '<!doctype html><p>Fixture</p>',
                'styles.css': 'p { color: black; }',
              },
            }),
          );
          final sources = reviewed
              ? proposal.files
              : HtmlSiteTemplate().generate(input);
          final realFiles = <String, File>{};
          try {
            for (final e in sources.entries) {
              final f = File('${dir.path}/${e.key}');
              await f.parent.create(recursive: true);
              await f.writeAsString(e.value);
              realFiles[f.path] = f;
            }
            // Actual metadata operations are started outside the override zone. Only
            // their return delivery is held; this does not cancel kernel filesystem IO.
            final types = {
              for (final p in realFiles.keys)
                p: FileSystemEntity.type(p, followLinks: false),
            };
            final entered = Completer<void>(), release = Completer<void>();
            final counts = Counts();
            var revoked = false, gated = false;
            await IOOverrides.runZoned(
              () async {
                void authorize() {
                  if (revoked) throw StateError('HTML read authority revoked.');
                }

                final Future<Object> result = reviewed
                    ? NativeHtmlReviewedSourceChecker().check(
                        directory: dir.path,
                        proposal: proposal,
                        authorizeRead: authorize,
                      )
                    : NativeHtmlSourceChecker().check(
                        directory: dir.path,
                        input: input,
                        authorizeRead: authorize,
                      );
                if (revoke) {
                  await entered.future;
                  revoked = true;
                  release.complete();
                  await expectLater(result, throwsStateError);
                  expect(
                    {
                      'resolve': counts.resolves,
                      'open': counts.opens,
                      'read': counts.reads,
                    },
                    {'resolve': 0, 'open': 0, 'read': 0},
                  );
                } else {
                  await result;
                  expect(counts.resolves, sources.length);
                  expect(counts.opens, sources.length);
                  expect(counts.reads, sources.length);
                }
              },
              createFile: (p) => CheckedFile(realFiles[p]!, counts),
              fseGetType: (p, follow) async {
                final actual = await types[p]!;
                if (revoke && !gated) {
                  gated = true;
                  entered.complete();
                  await release.future;
                }
                return actual;
              },
            );
            // Checking is passive: all bytes remain exact, even after refused metadata.
            for (final e in sources.entries) {
              expect(
                await realFiles['${dir.path}/${e.key}']!.readAsString(),
                e.value,
              );
            }
          } finally {
            await dir.delete(recursive: true);
          }
        },
        skip: Platform.isMacOS ? false : 'Native HTML metadata verification requires macOS; acceptance remains deferred under #400.',
      );
    }
  }
}
