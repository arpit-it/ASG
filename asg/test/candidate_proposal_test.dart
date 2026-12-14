// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/candidate_proposal_controller.dart';
import 'package:asg/models/candidate_source_proposal.dart';
import 'package:asg/services/folder_picker.dart';
import 'package:asg/views/candidate_proposal_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const header =
    '// SPDX-License-Identifier: MPL-2.0\n// Copyright 2026 Arpit Sinha\n\n';
const before = '${header}void main() {}\n';
const after = '${header}void main() { print("proposal"); }\n';
const file = 'asg/lib/main.dart';
final digest = 'a' * 64;
CandidateSourceFile source() => CandidateSourceFile.decode(
  jsonEncode({
    'schemaVersion': 1,
    'digest': digest,
    'path': file,
    'before': before,
    'beforeHash': candidateTextHash(before),
  }),
);
CandidateProposalResult result(
  CandidateSourceProposal proposal,
) => CandidateProposalResult.decode(
  jsonEncode({
    'schemaVersion': 1,
    'path':
        '/destination/${proposal.runName}/${proposal.snapshot.split('/').last}',
    'digest': 'b' * 64,
    'sourceDigest': proposal.source.digest,
    'file': file,
    'afterHash': proposal.afterHash,
  }),
);

class Picker extends FolderPicker {
  @override
  Future<String?> pick() async => '/destination';
}

class _PendingProposalPicker extends FolderPicker {
  final result = Completer<String?>();
  @override
  Future<String?> pick() => result.future;
}

CandidateProposalController _proposalOwner({
  ProposalRead? read,
  ProposalApply? apply,
}) => CandidateProposalController(
  snapshot: '/snapshot',
  python: '/python',
  read:
      read ??
      ({
        required snapshot,
        required file,
        required python,
        required stop,
        required stopped,
      }) async => source(),
  apply:
      apply ??
      ({required proposal, required stop, required stopped}) async =>
          result(proposal),
  canonicalize: (value) async => value,
);

void main() {
  testWidgets('candidate owner replacement revokes an open apply dialog', (
    tester,
  ) async {
    final writes = <String>[];
    final first = _proposalOwner(
      apply: ({required proposal, required stop, required stopped}) async {
        writes.add('first');
        return result(proposal);
      },
    );
    final second = _proposalOwner(
      apply: ({required proposal, required stop, required stopped}) async {
        writes.add('second');
        return result(proposal);
      },
    );
    var owner = first;
    final picker = Picker();
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return CandidateProposalScreen(
              key: const ValueKey('candidate-owner'),
              controller: owner,
              picker: picker,
            );
          },
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (!first.isDisposed) first.dispose();
      if (!second.isDisposed) second.dispose();
    });
    await tester.tap(find.text('Read candidate source'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(
        TextField,
        'Complete replacement (16 KiB, 500 lines maximum)',
      ),
      after,
    );
    final choose = find.text('Choose new snapshot destination');
    await tester.scrollUntilVisible(
      choose,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(choose);
    await tester.pumpAndSettle();
    final review = find.text('Review replacement and destination');
    await tester.scrollUntilVisible(
      review,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.text('Create a new unverified snapshot?'), findsOneWidget);
    rebuild(() => owner = second);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create new snapshot'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(first.isDisposed, true);
    expect(second.result, isNull);
    expect(find.text('/destination'), findsNothing);
  });

  testWidgets('candidate owner replacement rejects a late source read', (
    tester,
  ) async {
    final pending = Completer<CandidateSourceFile>();
    final first = _proposalOwner(
      read: ({
        required snapshot,
        required file,
        required python,
        required stop,
        required stopped,
      }) => pending.future,
    );
    final second = _proposalOwner();
    await second.load(file);
    var owner = first;
    final picker = Picker();
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return CandidateProposalScreen(
              key: const ValueKey('candidate-load-owner'),
              controller: owner,
              picker: picker,
            );
          },
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (!first.isDisposed) first.dispose();
      if (!second.isDisposed) second.dispose();
    });
    await tester.tap(find.text('Read candidate source'));
    await tester.pump();
    rebuild(() => owner = second);
    await tester.pump();
    pending.complete(source());
    await tester.pumpAndSettle();
    final replacement = tester.widget<TextField>(
      find.widgetWithText(
        TextField,
        'Complete replacement (16 KiB, 500 lines maximum)',
      ),
    );
    expect(replacement.controller!.text, isEmpty);
    expect(first.isDisposed, true);
    expect(second.source!.before, before);
  });

  testWidgets('candidate owner replacement rejects a late picker result', (
    tester,
  ) async {
    final first = _proposalOwner(), second = _proposalOwner();
    await second.load(file);
    final retained = (await second.review(
      replacement: after,
      destination: '/destination',
    ))!;
    var owner = first;
    final picker = _PendingProposalPicker();
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return CandidateProposalScreen(
              key: const ValueKey('candidate-picker-owner'),
              controller: owner,
              picker: picker,
            );
          },
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (!first.isDisposed) first.dispose();
      if (!second.isDisposed) second.dispose();
    });
    final choose = find.text('Choose new snapshot destination');
    await tester.scrollUntilVisible(
      choose,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(choose);
    await tester.pump();
    rebuild(() => owner = second);
    await tester.pump();
    picker.result.complete('/late-destination');
    await tester.pumpAndSettle();
    expect(second.isCurrent(retained), true);
    expect(find.text('/late-destination'), findsNothing);
    expect(first.isDisposed, true);
  });

  for (final action in ['normal', 'stop', 'invalidate']) {
    test('proposal apply listener $action gates service admission', () async {
      var applies = 0;
      var acted = false;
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
        canonicalize: (value) async => value,
        apply: ({required proposal, required stop, required stopped}) async {
          applies++;
          return result(proposal);
        },
      );
      addTearDown(c.dispose);
      await c.load(file);
      final proposal = (await c.review(
        replacement: after,
        destination: '/destination',
      ))!;
      c.addListener(() {
        if (acted ||
            !c.busy ||
            c.status != 'Creating a new unverified snapshot…') {
          return;
        }
        acted = true;
        if (action == 'stop') c.stop();
        if (action == 'invalidate') c.invalidate();
      });
      await c.apply(proposal, approved: true);
      expect(acted, isTrue);
      expect(applies, action == 'normal' ? 1 : 0);
      expect(c.busy, isFalse);
      expect(c.stopping, isFalse);
      expect(c.source, isNull);
      expect(c.isCurrent(proposal), isFalse);
      expect(c.result, action == 'normal' ? isNotNull : isNull);
      if (action == 'stop') expect(c.status, contains('Proposal stopped.'));
      if (action == 'invalidate') expect(c.status, isNull);
    });
  }
  for (final action in ['normal', 'stop', 'invalidate']) {
    test('source loading listener $action gates service admission', () async {
      var reads = 0;
      var acted = false;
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
        canonicalize: (value) async => value,
      );
      addTearDown(c.dispose);
      await c.load(file);
      final captured = c.source;
      final oldProposal = (await c.review(
        replacement: after,
        destination: '/destination',
      ))!;
      expect(c.isCurrent(oldProposal), isTrue);
      final previousReads = reads;
      c.addListener(() {
        if (acted || !c.busy || c.status != 'Reading candidate source…') return;
        acted = true;
        if (action == 'stop') c.stop();
        if (action == 'invalidate') c.invalidate(sourceChanged: true);
      });
      await c.load(file);
      expect(acted, isTrue);
      expect(reads - previousReads, action == 'normal' ? 1 : 0);
      expect(c.busy, isFalse);
      expect(c.stopping, isFalse);
      expect(c.result, isNull);
      expect(c.isCurrent(oldProposal), isFalse);
      if (action == 'normal') {
        expect(c.source!.before, captured!.before);
      } else {
        expect(c.source, isNull);
      }
      if (action == 'stop') expect(c.status, 'Source read stopped.');
      if (action == 'invalidate') expect(c.status, isNull);
    });
  }
  for (final action in ['normal', 'stop', 'invalidate']) {
    test('review listener $action gates the first canonical read', () async {
      final reads = <String>[];
      final c = CandidateProposalController(
        snapshot: '/snapshot',
        python: '/python',
        trustedSource: '/trusted',
        read: ({
          required snapshot,
          required file,
          required python,
          required stop,
          required stopped,
        }) async => source(),
        canonicalize: (value) async {
          reads.add(value);
          return value;
        },
      );
      addTearDown(c.dispose);
      await c.load(file);
      var notified = false;
      c.addListener(() {
        if (notified || !c.busy) return;
        notified = true;
        if (action == 'stop') c.stop();
        if (action == 'invalidate') c.invalidate();
      });
      final proposal = await c.review(
        replacement: after,
        destination: '/destination',
      );
      expect(notified, isTrue);
      expect(proposal, action == 'normal' ? isNotNull : isNull);
      expect(
        reads,
        action == 'normal' ? ['/destination', '/trusted'] : isEmpty,
      );
      expect(c.busy, isFalse);
      expect(c.source, isNotNull);
      if (action == 'stop') expect(c.status, 'Proposal review stopped.');
    });
  }
  for (final action in ['normal', 'stop', 'dispose', 'invalidate']) {
    test(
      'proposal review $action gates the next trusted-source read',
      () async {
        final started = Completer<void>();
        final release = Completer<String>();
        final reads = <String>[];
        var writes = 0;
        final c = CandidateProposalController(
          snapshot: '/snapshot',
          python: '/python',
          trustedSource: '/trusted',
          read: ({
            required snapshot,
            required file,
            required python,
            required stop,
            required stopped,
          }) async => source(),
          canonicalize: (value) async {
            reads.add(value);
            if (reads.length == 1) {
              started.complete();
              return release.future;
            }
            return value;
          },
          apply: ({required proposal, required stop, required stopped}) async {
            writes++;
            return result(proposal);
          },
        );
        addTearDown(() {
          if (!c.isDisposed) c.dispose();
        });
        await c.load(file);
        final pending = c.review(
          replacement: after,
          destination: '/destination',
        );
        await started.future;
        if (action == 'stop') c.stop();
        if (action == 'dispose') c.dispose();
        if (action == 'invalidate') c.invalidate();
        release.complete('/destination');
        final proposal = await pending;
        expect(proposal, action == 'normal' ? isNotNull : isNull);
        expect(
          reads,
          action == 'normal' ? ['/destination', '/trusted'] : ['/destination'],
        );
        expect(c.busy, isFalse);
        expect(c.source, isNotNull);
        expect(c.result, isNull);
        expect(writes, 0);
        if (action == 'stop') expect(c.status, 'Proposal review stopped.');
      },
    );
  }
  test('proposal validates exact bytes and legal prefix', () {
    CandidateSourceProposal create(String text) =>
        CandidateSourceProposal.create(
          snapshot: '/snapshot',
          python: '/python',
          trustedSource: '/trusted',
          source: source(),
          replacement: text,
          destination: '/destination',
          runName: 'asg-self-candidate-1234abcd',
        );
    final p = create(after);
    expect(p.payload['expectedDigest'], digest);
    expect(p.afterHash, candidateTextHash(after));
    for (final text in [
      before,
      'void main() {}',
      '',
      '$header${'é' * 9000}',
      '$header${'x\n' * 501}',
      '$header\u0000',
    ]) {
      expect(() => create(text), throwsFormatException);
    }
    expect(isCandidateSourcePath('asg/tools/run.dart'), isFalse);
    expect(isCandidateSourcePath('asg/lib/../main.dart'), isFalse);
    expect(
      () => CandidateSourceFile.decode(
        jsonEncode({
          'schemaVersion': 1.0,
          'digest': digest,
          'path': file,
          'before': before,
          'beforeHash': candidateTextHash(before),
        }),
      ),
      throwsFormatException,
    );
  });
  test('writes require current consent and old result clears', () async {
    var writes = 0;
    var fail = false;
    final c = CandidateProposalController(
      snapshot: '/snapshot',
      python: '/python',
      trustedSource: '/trusted',
      read: ({
        required snapshot,
        required file,
        required python,
        required stop,
        required stopped,
      }) async => source(),
      canonicalize: (v) async => v,
      apply: ({required proposal, required stop, required stopped}) async {
        writes++;
        if (fail) throw StateError('fixture');
        return result(proposal);
      },
    );
    addTearDown(c.dispose);
    await c.load(file);
    final p = (await c.review(
      replacement: after,
      destination: '/destination',
    ))!;
    await c.apply(p, approved: false);
    expect(writes, 0);
    await c.apply(p, approved: true);
    expect(writes, 1);
    expect(c.result, isNotNull);
    await c.apply(p, approved: true);
    expect(writes, 1);
    c.invalidate();
    expect(c.result, isNull);
    await c.load(file);
    final old = (await c.review(
      replacement: after,
      destination: '/destination',
    ))!;
    c.invalidate();
    await c.apply(old, approved: true);
    expect(writes, 1);
    final fresh = (await c.review(
      replacement: after,
      destination: '/destination',
    ))!;
    fail = true;
    await c.apply(fresh, approved: true);
    expect(c.result, isNull);
    expect(c.status, contains('Inspect the destination'));
  });
  test('Stop and disposal suppress late read and apply results', () async {
    for (final dispose in [false, true]) {
      final pending = Completer<CandidateSourceFile>();
      final c = CandidateProposalController(
        snapshot: '/snapshot',
        python: '/python',
        read: ({
          required snapshot,
          required file,
          required python,
          required stop,
          required stopped,
        }) => pending.future,
      );
      final op = c.load(file);
      if (dispose) {
        c.dispose();
      } else {
        c.stop();
      }
      pending.complete(source());
      await op;
      expect(c.source, isNull);
      if (!dispose) c.dispose();
    }
    final pending = Completer<CandidateProposalResult>();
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
      canonicalize: (v) async => v,
      apply: ({required proposal, required stop, required stopped}) =>
          pending.future,
    );
    addTearDown(c.dispose);
    await c.load(file);
    final p = (await c.review(
      replacement: after,
      destination: '/destination',
    ))!;
    final op = c.apply(p, approved: true);
    c.stop();
    pending.complete(result(p));
    await op;
    expect(c.result, isNull);
    expect(c.status, contains('unverified output'));
  });
  test('changed inputs revoke pending destination review', () async {
    final pending = Completer<String>();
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
      canonicalize: (_) => pending.future,
    );
    addTearDown(c.dispose);
    await c.load(file);
    final op = c.review(replacement: after, destination: '/destination');
    c.invalidate();
    pending.complete('/destination');
    expect(await op, isNull);
  });
  testWidgets('narrow explicit review Cancel makes no write', (tester) async {
    tester.view.physicalSize = const Size(320, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var writes = 0;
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
      canonicalize: (v) async => v,
      apply: ({required proposal, required stop, required stopped}) async {
        writes++;
        return result(proposal);
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: CandidateProposalScreen(controller: c, picker: Picker()),
      ),
    );
    await tester.tap(find.text('Read candidate source'));
    await tester.pumpAndSettle();
    final editor = find.widgetWithText(
      TextField,
      'Complete replacement (16 KiB, 500 lines maximum)',
    );
    await tester.scrollUntilVisible(
      editor,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(editor, after);
    final choose = find.text('Choose new snapshot destination');
    await tester.scrollUntilVisible(
      choose,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(choose);
    await tester.pumpAndSettle();
    final review = find.text('Review replacement and destination');
    await tester.scrollUntilVisible(
      review,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.text('Create a new unverified snapshot?'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(writes, 0);
    await tester.tap(review);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create new snapshot'));
    await tester.pumpAndSettle();
    expect(writes, 1);
    expect(c.result, isNotNull);
    expect(tester.takeException(), isNull);
  });
  for (final replaceOwner in [false, true]) {
    for (final failure in [false, true]) {
      testWidgets(
        'candidate stale picker owner=$replaceOwner failure=$failure keeps current pick pending',
        (tester) async {
          final first = _proposalOwner(), second = _proposalOwner();
          await first.load(file);
          await second.load(file);
          var owner = first;
          final oldPicker = _PendingProposalPicker(),
              newPicker = _PendingProposalPicker();
          FolderPicker picker = oldPicker;
          late StateSetter rebuild;
          await tester.pumpWidget(
            MaterialApp(
              home: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return CandidateProposalScreen(
                    key: const ValueKey('candidate-pending-picker'),
                    controller: owner,
                    picker: picker,
                  );
                },
              ),
            ),
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            if (!first.isDisposed) first.dispose();
            if (!second.isDisposed) second.dispose();
          });
          final editor = find.widgetWithText(
            TextField,
            'Complete replacement (16 KiB, 500 lines maximum)',
          );
          await tester.enterText(editor, after);
          final choose = find.text('Choose new snapshot destination');
          await tester.scrollUntilVisible(
            choose,
            150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(choose);
          await tester.pump();
          rebuild(() {
            if (replaceOwner) owner = second;
            picker = newPicker;
          });
          await tester.pumpAndSettle();
          expect(first.isDisposed, replaceOwner);
          expect(
            tester.widget<TextField>(editor).controller!.text,
            replaceOwner ? '' : after,
          );
          await tester.scrollUntilVisible(
            choose,
            150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(choose);
          await tester.pump();
          if (failure) {
            oldPicker.result.completeError(StateError('PRIVATE_OLD_PICKER'));
          } else {
            oldPicker.result.complete('/old-destination');
          }
          await tester.pumpAndSettle();
          expect(find.text('/old-destination'), findsNothing);
          expect(find.text('Could not choose the destination.'), findsNothing);
          expect(
            tester
                .widget<OutlinedButton>(
                  find.widgetWithText(
                    OutlinedButton,
                    'Choose new snapshot destination',
                  ),
                )
                .onPressed,
            isNull,
          );
          newPicker.result.complete('/new-destination');
          await tester.pumpAndSettle();
          expect(find.text('/new-destination'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'candidate same-owner rebuild preserves editor and pending apply',
    (tester) async {
      final pending = Completer<CandidateProposalResult>();
      late CandidateSourceProposal dispatched;
      var applies = 0;
      final owner = _proposalOwner(
        apply: ({required proposal, required stop, required stopped}) {
          dispatched = proposal;
          applies++;
          return pending.future;
        },
      );
      final picker = Picker();
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return CandidateProposalScreen(
                key: const ValueKey('candidate-same-owner'),
                controller: owner,
                picker: picker,
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('Read candidate source'));
      await tester.pumpAndSettle();
      final editor = find.widgetWithText(
        TextField,
        'Complete replacement (16 KiB, 500 lines maximum)',
      );
      await tester.enterText(editor, after);
      final choose = find.text('Choose new snapshot destination');
      await tester.scrollUntilVisible(
        choose,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(choose);
      await tester.pumpAndSettle();
      rebuild(() {});
      await tester.pumpAndSettle();
      expect(owner.isDisposed, false);
      expect(tester.widget<TextField>(editor).controller!.text, after);
      expect(find.text('/destination'), findsOneWidget);
      final review = find.text('Review replacement and destination');
      await tester.scrollUntilVisible(
        review,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(review);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create new snapshot'));
      await tester.pumpAndSettle();
      expect(applies, 1);
      expect(owner.busy, true);
      rebuild(() {});
      await tester.pumpAndSettle();
      expect(owner.isDisposed, false);
      expect(owner.busy, true);
      pending.complete(result(dispatched));
      await tester.pumpAndSettle();
      expect(owner.result!.path, result(dispatched).path);
      expect(applies, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(owner.isDisposed, true);
    },
  );

  testWidgets(
    'candidate owner replacement suppresses pending destination review',
    (tester) async {
      final pending = Completer<String>();
      final first = CandidateProposalController(
        snapshot: '/snapshot',
        python: '/python',
        read: ({
          required snapshot,
          required file,
          required python,
          required stop,
          required stopped,
        }) async => source(),
        canonicalize: (_) => pending.future,
      );
      final second = _proposalOwner();
      var owner = first;
      final picker = Picker();
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return CandidateProposalScreen(
                key: const ValueKey('candidate-pending-review'),
                controller: owner,
                picker: picker,
              );
            },
          ),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        if (!first.isDisposed) first.dispose();
        if (!second.isDisposed) second.dispose();
      });
      await tester.tap(find.text('Read candidate source'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(
          TextField,
          'Complete replacement (16 KiB, 500 lines maximum)',
        ),
        after,
      );
      final choose = find.text('Choose new snapshot destination');
      await tester.scrollUntilVisible(
        choose,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(choose);
      await tester.pumpAndSettle();
      final review = find.text('Review replacement and destination');
      await tester.scrollUntilVisible(
        review,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(review);
      await tester.pumpAndSettle();
      rebuild(() => owner = second);
      await tester.pumpAndSettle();
      pending.complete('/destination');
      await tester.pumpAndSettle();
      expect(first.isDisposed, true);
      expect(find.byType(AlertDialog), findsNothing);
      expect(second.result, isNull);
      expect(second.status, isNull);
    },
  );
}
