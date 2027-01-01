// SPDX-License-Identifier: MPL-2.0
// Copyright 2027 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/public_git_ref_controller.dart';
import 'package:asg/services/public_git_ref_client_native.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_client_test.dart' show PublicHttp, PublicResponse;
import 'public_git_ref_controller_test.dart' show preparePublic;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicSelection;

const _root = '/workspace';

PublicHttp _refused(int status, {String? remaining}) {
  final reply = PublicResponse(
    statusCode: status,
    stream: Stream.value(utf8.encode('PRIVATE error detail')),
  );
  reply.headers.set('x-request-id', 'PRIVATE request id');
  if (remaining != null) reply.headers.set('x-ratelimit-remaining', remaining);
  return PublicHttp(response: reply);
}

void main() {
  for (final (status, remaining, guidance) in [
    (404, null, 'exact branch name'),
    (401, null, 'public access'),
    (403, 'PRIVATE', 'public access'),
    (403, '0', 'rate limit'),
    (429, null, 'rate limit'),
    (503, null, 'service error'),
    (301, null, 'review failed'),
  ]) {
    test(
      'public branch refusal $status ($remaining) gives safe recovery',
      () async {
        final records = PublicRecords();
        final http = _refused(status, remaining: remaining);
        final c = PublicGitRefController(
          root: _root,
          store: PublicGitRefSelectionStore(records, _root),
          client: NativePublicGitRefClient(
            supported: true,
            createClient: () => http,
          ),
        );
        addTearDown(c.dispose);
        final request = preparePublic(c);
        await c.inspect(request, confirmed: true);
        expect(c.error, contains(guidance));
        expect(c.error, isNot(contains('PRIVATE')));
        expect(c.canSave, isFalse);
        expect(c.busy, isFalse);
        expect(c.cleanupUncertain, isFalse);
        await c.inspect(request, confirmed: true);
        expect(http.request.closes, 1);
        expect(http.closes, 1);
      },
    );
  }

  test(
    'uncertain cleanup overrides rate limit guidance and blocks retry',
    () async {
      final http = _refused(429)..failClose = true;
      final controller = PublicGitRefController(
        root: _root,
        store: PublicGitRefSelectionStore(PublicRecords(), _root),
        client: NativePublicGitRefClient(
          supported: true,
          createClient: () => http,
        ),
      );
      addTearDown(controller.dispose);
      await controller.inspect(preparePublic(controller), confirmed: true);
      expect(controller.cleanupUncertain, isTrue);
      expect(controller.error, contains('cleanup'));
      expect(controller.error, isNot(contains('PRIVATE')));
      expect(controller.canSave, isFalse);
      expect(
        controller.prepare(
          owner: 'example',
          repository: 'repo',
          branch: 'main',
        ),
        isNull,
      );
      expect(http.request.closes, 1);
    },
  );

  testWidgets('a rate limit keeps the draft and requires a new confirmation', (
    t,
  ) async {
    final records = PublicRecords();
    final key = PublicGitRefSelectionStore.key(_root);
    final saved = publicSelection().encode();
    records.values[key] = saved;
    final attempts = [_refused(429), PublicHttp()];
    var opened = 0;
    final controller = PublicGitRefController(
      root: _root,
      store: PublicGitRefSelectionStore(records, _root),
      client: NativePublicGitRefClient(
        supported: true,
        createClient: () => attempts[opened++],
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        home: PublicGitRefScreen(
          root: _root,
          records: records,
          controller: controller,
        ),
      ),
    );
    Future<void> tap(String label) async {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('Use saved branch');
    await tap('Review public branch');
    await tap('Read public branch');
    expect(find.textContaining('rate limit'), findsOneWidget);
    expect(find.textContaining('PRIVATE'), findsNothing);
    expect(
      t
          .widgetList<TextField>(find.byType(TextField))
          .map((f) => f.controller!.text),
      ['example', 'repo', 'feature/fix'],
    );
    expect(controller.canSave, isFalse);
    expect(opened, 1);
    expect(records.values[key], saved);
    await tap('Review public branch');
    await tap('Cancel');
    await tap('Review public branch');
    expect(opened, 1);
    await tap('Read public branch');
    expect(opened, 2);
    expect(controller.error, isNull);
    expect(controller.canSave, isTrue);
    expect(records.values[key], saved);
    await t.pumpWidget(const SizedBox());
  });
}
