// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/html_reviewed_preview_controller.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_reviewed_preview_test.dart' as f;

const deadline = Duration(milliseconds: 50);
void blockPastDeadline() {
  final elapsed = Stopwatch()..start();
  while (elapsed.elapsedMilliseconds < 120) {}
}

class SlowPreview extends f.Preview {
  bool lateRead = false, lateResult = false, lateOpen = false;
  @override
  Future<Uri> start({
    required String directory,
    required HtmlSourceProposal proposal,
    required void Function() authorizeRead,
  }) {
    if (!lateRead && !lateResult) {
      return super.start(
        directory: directory,
        proposal: proposal,
        authorizeRead: authorizeRead,
      );
    }
    starts++;
    authority = authorizeRead;
    blockPastDeadline();
    if (lateRead) {
      authorizeRead();
      authorizedReads++;
    }
    return Future.value(Uri.parse('http://127.0.0.1:123/late/'));
  }

  @override
  Future<void> open() async {
    if (!lateOpen) return super.open();
    opens++;
    blockPastDeadline();
  }
}

HtmlReviewedPreviewController owner(
  f.Preview preview, {
  void Function()? authorize,
}) => HtmlReviewedPreviewController(
  proposal: f.source(),
  directory: '/fixture-only',
  preview: preview,
  deadline: deadline,
  authorizeSource: authorize ?? () {},
);
void complete(f.Preview p) {
  p.pending = Completer()..complete(Uri.parse('http://127.0.0.1:123/fresh/'));
}

void main() {
  test('elapsed startup authority refuses slow source callback before dispatch and allows fresh retry', () async {
    final p = f.Preview();
    complete(p);
    var slow = true;
    final c = owner(
      p,
      authorize: () {
        if (slow) blockPastDeadline();
      },
    );
    await c.confirm();
    expect(p.starts, 0);
    expect(c.url, isNull);
    expect(c.error, contains('deadline'));
    expect(c.busy, false);
    slow = false;
    await c.confirm();
    expect(p.starts, 1);
    expect(c.url, isNotNull);
    c.dispose();
  });
  for (final read in [true, false]) {
    test(
      'overdue startup ${read ? 'read authorization' : 'result'} is refused before Timer delivery',
      () async {
        final p = SlowPreview()
          ..lateRead = read
          ..lateResult = !read;
        final c = owner(p);
        await c.confirm();
        expect(p.starts, 1);
        expect(p.authorizedReads, 0);
        expect(c.url, isNull);
        expect(c.error, contains('deadline'));
        expect(c.locked, false);
        c.dispose();
      },
    );
  }
  test('expired retained read authority keeps startup owned until pending result settles', () async {
    final p = f.Preview();
    final c = owner(p);
    final pending = c.confirm();
    expect(p.starts, 1);
    blockPastDeadline();
    expect(p.authority!, throwsStateError);
    expect(c.busy, true);
    expect(c.locked, true);
    await c.confirm();
    expect(p.starts, 1);
    p.pending.complete(Uri.parse('http://127.0.0.1:123/late/'));
    await pending;
    expect(c.url, isNull);
    expect(c.locked, false);
    complete(p);
    await c.confirm();
    expect(c.url, isNotNull);
    c.dispose();
  });
  test('slow browser authority callback refuses launch and revokes preview without losing retry', () async {
    final p = f.Preview();
    complete(p);
    var slow = false;
    final c = owner(
      p,
      authorize: () {
        if (slow) blockPastDeadline();
      },
    );
    await c.confirm();
    slow = true;
    await c.open();
    expect(p.opens, 0);
    expect(c.url, isNull);
    expect(c.error, contains('Browser launch deadline reached'));
    expect(c.error, contains('cannot be recalled'));
    expect(c.locked, false);
    slow = false;
    complete(p);
    await c.confirm();
    await c.open();
    expect(p.opens, 1);
    c.dispose();
  });
  test('overdue completed browser launch revokes authority without claiming recall', () async {
    final p = SlowPreview()..lateOpen = true;
    complete(p);
    final c = owner(p);
    await c.confirm();
    await c.open();
    expect(p.opens, 1);
    expect(c.url, isNull);
    expect(c.opening, false);
    expect(c.error, contains('Browser launch deadline reached'));
    expect(c.error, contains('launch request has returned'));
    expect(c.error, contains('cannot be recalled'));
    c.dispose();
  });
  test('successful startup deadline does not expire the running preview source authority', () async {
    final p = f.Preview();
    complete(p);
    final c = owner(p);
    await c.confirm();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(p.authority!, returnsNormally);
    expect(c.url, isNotNull);
    await c.open();
    expect(p.opens, 1);
    expect(c.error, isNull);
    c.dispose();
  });
}
