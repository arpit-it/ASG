// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/candidate_proposal_controller.dart';
import 'package:asg/models/candidate_source_proposal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Only pure typed data helpers are invoked, never this mixed file's test main.
import 'candidate_proposal_test.dart' show source, result, file, after;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'review Stop notification retires without reviving one-use proposal',
    () async {
      final canonical = Completer<String>(), entered = Completer<void>();
      var applies = 0;
      final c = CandidateProposalController(
        snapshot: '/snapshot',
        python: '/python',
        read: ({
          required snapshot,
          required file,
          required python,
          required stop,
          required stopped,
        }) async => source(),
        apply: ({required proposal, required stop, required stopped}) async {
          applies++;
          return result(proposal);
        },
        canonicalize: (value) {
          entered.complete();
          return canonical.future;
        },
      );
      await c.load(file);
      final prior = c.source;
      final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        final pending = c.review(
          replacement: after,
          destination: '/destination',
        );
        await entered.future;
        c.addListener(() {
          if (c.status == 'Proposal review stopped.') c.dispose();
        });
        c.stop();
        expect(errors, isEmpty);
        expect(c.isDisposed, true);
        canonical.complete('/destination');
        expect(await pending, null);
        expect(c.source, same(prior));
        expect(applies, 0);
      } finally {
        FlutterError.onError = old;
        c.dispose();
      }
    },
  );
  test(
    'existing busy Stop and one-use apply guards remain authoritative',
    () async {
      for (final stopAtBusy in [false, true]) {
        var applies = 0;
        final c = CandidateProposalController(
          snapshot: '/snapshot',
          python: '/python',
          read: ({
            required snapshot,
            required file,
            required python,
            required stop,
            required stopped,
          }) async => source(),
          apply: ({required proposal, required stop, required stopped}) async {
            applies++;
            return result(proposal);
          },
          canonicalize: (value) async => value,
        );
        await c.load(file);
        final proposal = (await c.review(
          replacement: after,
          destination: '/destination',
        ))!;
        await c.apply(proposal, approved: false);
        expect(applies, 0);
        expect(c.isCurrent(proposal), true);
        if (stopAtBusy) {
          c.addListener(() {
            if (c.busy) c.stop();
          });
        }
        await c.apply(proposal, approved: true);
        await c.apply(proposal, approved: true);
        expect(applies, stopAtBusy ? 0 : 1);
        expect(c.isCurrent(proposal), false);
        if (stopAtBusy) {
          expect(c.result, null);
        } else {
          expect(c.result!.afterHash, proposal.afterHash);
        }
        c.dispose();
      }
    },
  );
  for (final action in ['load', 'review', 'apply']) {
    for (final finalNotification in [false, true]) {
      test(
        '$action ${finalNotification ? 'final' : 'busy'} notification retires safely',
        () async {
          var reads = 0, canonicalizations = 0, applies = 0;
          final c = CandidateProposalController(
            snapshot: '/snapshot',
            python: '/python',
            read:
                ({
                  required snapshot,
                  required file,
                  required python,
                  required stop,
                  required stopped,
                }) async {
                  reads++;
                  return source();
                },
            apply:
                ({required proposal, required stop, required stopped}) async {
                  applies++;
                  return result(proposal);
                },
            canonicalize: (value) async {
              canonicalizations++;
              return value;
            },
          );
          await c.load(file);
          CandidateSourceProposal? proposal;
          if (action == 'apply') {
            proposal = await c.review(
              replacement: after,
              destination: '/destination',
            );
          }
          final beforeSource = c.source,
              beforeReads = reads,
              beforeCanonical = canonicalizations;
          final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
          FlutterError.onError = errors.add;
          try {
            var sawBusy = false;
            c.addListener(() {
              if (c.busy) sawBusy = true;
              if (finalNotification ? sawBusy && !c.busy : c.busy) c.dispose();
            });
            if (action == 'load') {
              await c.load(file);
            } else if (action == 'review') {
              final reviewed = await c.review(
                replacement: after,
                destination: '/destination',
              );
              if (reviewed != null) expect(c.isCurrent(reviewed), false);
            } else {
              await c.apply(proposal!, approved: true);
            }
            expect(errors, isEmpty);
            expect(c.isDisposed, true);
            expect(
              reads,
              beforeReads + (action == 'load' && finalNotification ? 1 : 0),
            );
            expect(
              canonicalizations,
              beforeCanonical +
                  (action == 'review' && finalNotification ? 1 : 0),
            );
            expect(applies, action == 'apply' && finalNotification ? 1 : 0);
            if (action == 'review') expect(c.source, same(beforeSource));
            if (action == 'apply' && finalNotification) {
              expect(c.result!.afterHash, proposal!.afterHash);
              expect(c.result!.sourceDigest, proposal.source.digest);
            } else {
              expect(c.result, null);
            }
            final previous = c.result;
            await c.load(file);
            await c.review(replacement: after, destination: '/destination');
            if (proposal != null) await c.apply(proposal, approved: true);
            expect(c.result, same(previous));
            expect(applies, action == 'apply' && finalNotification ? 1 : 0);
          } finally {
            FlutterError.onError = old;
            c.dispose();
          }
        },
      );
    }
  }
  for (final action in ['load', 'apply']) {
    test(
      'owned $action Stop notification retires safely without late publication',
      () async {
        final gate = Completer<void>(), started = Completer<void>();
        var reads = 0, applies = 0;
        Future<void>? ownedStop;
        final c = CandidateProposalController(
          snapshot: '/snapshot',
          python: '/python',
          read:
              ({
                required snapshot,
                required file,
                required python,
                required stop,
                required stopped,
              }) async {
                reads++;
                if (action == 'load') {
                  ownedStop = stop;
                  started.complete();
                  await gate.future;
                }
                return source();
              },
          apply: ({required proposal, required stop, required stopped}) async {
            applies++;
            ownedStop = stop;
            started.complete();
            await gate.future;
            return result(proposal);
          },
          canonicalize: (value) async => value,
        );
        CandidateSourceProposal? proposal;
        if (action == 'apply') {
          await c.load(file);
          proposal = await c.review(
            replacement: after,
            destination: '/destination',
          );
        }
        final errors = <FlutterErrorDetails>[], old = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          final pending = action == 'load'
              ? c.load(file)
              : c.apply(proposal!, approved: true);
          await started.future;
          var completed = false;
          ownedStop!.then((_) {
            completed = true;
          });
          c.addListener(() {
            if (c.stopping) c.dispose();
          });
          c.stop();
          await Future<void>.delayed(Duration.zero);
          expect(completed, true);
          expect(errors, isEmpty);
          expect(c.isDisposed, true);
          gate.complete();
          await pending;
          expect(c.result, null);
          expect(reads, 1);
          expect(applies, action == 'apply' ? 1 : 0);
        } finally {
          FlutterError.onError = old;
          c.dispose();
        }
      },
    );
  }
}
