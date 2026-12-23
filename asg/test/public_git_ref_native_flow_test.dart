// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/public_git_ref_controller.dart';
import 'package:asg/services/public_git_ref_selection_store.dart';
import 'package:asg/views/public_git_ref_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'public_git_ref_client_test.dart'
    show PublicHttp, PublicResponse, nativeFixture;
import 'public_git_ref_screen_test.dart' show fillPublic;
import 'public_git_ref_selection_store_test.dart' show PublicRecords;
import 'public_git_ref_test.dart' show publicReply, publicRequest;

void main() {
  testWidgets(
    'native branch review separates read consent from durable selection',
    (t) async {
      const root = '/workspace';
      final records = PublicRecords();
      final store = PublicGitRefSelectionStore(records, root);
      Future<PublicGitRefController> open(PublicHttp http) async {
        final controller = PublicGitRefController(
          root: root,
          client: nativeFixture(http),
          store: store,
        );
        await t.pumpWidget(
          MaterialApp(
            home: PublicGitRefScreen(
              root: root,
              records: records,
              controller: controller,
            ),
          ),
        );
        await t.pumpAndSettle();
        return controller;
      }

      Future<void> tap(String label) async {
        final target = find.text(label);
        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
      }

      const review = 'Review public branch', read = 'Read public branch';
      final first = PublicHttp();
      final owner = await open(first);
      await fillPublic(t);
      await t.pumpAndSettle();
      await tap(review);
      await tap('Cancel');
      expect(first.url, isNull);
      expect(store.load(), isNull);
      await tap(review);
      expect(first.url, isNull);
      await tap(read);
      expect(first.url, publicRequest().endpoint);
      expect(first.closes, 1);
      expect(owner.canSave, isTrue);
      expect(store.load(), isNull);
      await tap('Save historical selection');
      final saved = store.load()!;
      expect(saved.observation.commit, 'a' * 40);
      expect(saved.observation.request.branch, 'feature/fix');
      final persisted = records.getString(
        PublicGitRefSelectionStore.key(root),
      )!;
      expect(persisted, isNot(contains('PRIVATE_CANARY')));
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      final other = PublicHttp(
        response: PublicResponse(
          stream: Stream.value(
            utf8.encode(publicReply(branch: 'another', sha: 'b' * 40)),
          ),
        ),
      );
      final reopened = await open(other);
      expect(other.url, isNull);
      expect(reopened.canSave, isFalse);
      await fillPublic(t);
      await t.pumpAndSettle();
      await tap(review);
      await tap(read);
      expect(other.url, publicRequest().endpoint);
      expect(other.closes, 1);
      expect(reopened.canSave, isFalse);
      expect(
        records.getString(PublicGitRefSelectionStore.key(root)),
        persisted,
      );
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
}
