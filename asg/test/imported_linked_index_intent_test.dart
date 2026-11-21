// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ImportedLinkedIndexIntent intent({
    String root = '/owned/worktree',
    String metadata = '/owned/private-metadata',
    String python = '/trusted/python',
  }) => ImportedLinkedIndexIntent(
    root: root,
    metadataRoot: metadata,
    python: python,
  );

  test('literal distinct roots retain exact spelling without authority', () {
    final value = intent();
    expect(value.root, '/owned/worktree');
    expect(value.metadataRoot, '/owned/private-metadata');
    expect(value.python, '/trusted/python');
    expect(value.authorizesMutation, false);
    expect(value.authorizesCommit, false);
    // Sibling names share a prefix without sharing directory authority.
    expect(intent(root: '/owned/work', metadata: '/owned/worktree'), isNotNull);
  });

  test('either reviewed root rejects unsupported literal declarations', () {
    for (final value in [
      '/',
      'relative',
      '//owned/root',
      '/owned/../root',
      '/owned/root/',
      '/owned/./root',
      '/owned/root\n',
      '/owned/é',
      '/owned/a:root',
      '/owned/A.APP/private',
      '/owned/${'x' * 1023}',
      '/${List.filled(33, 'a').join('/')}',
    ]) {
      expect(() => intent(root: value), throwsFormatException);
      expect(() => intent(metadata: value), throwsFormatException);
    }
    expect(intent(root: '/${'x' * 1022}'), isNotNull);
    expect(intent(root: '/${List.filled(32, 'a').join('/')}'), isNotNull);
  });

  test('case-insensitive equal and ancestor roots refuse in either order', () {
    for (final pair in [
      ('/owned/tree', '/OWNED/TREE'),
      ('/owned/tree', '/owned/tree/private'),
      ('/owned/tree/private', '/OWNED/tree'),
    ]) {
      expect(
        () => intent(root: pair.$1, metadata: pair.$2),
        throwsFormatException,
      );
    }
  });

  test('interpreter must be external to both roots including aliases', () {
    for (final python in [
      '/owned/WORKTREE/python',
      '/OWNED/private-metadata/python',
      '/owned/worktree',
      '/owned/private-metadata',
      '/OWNED',
      '/trusted/../python',
      'python',
      '/trusted/App.app/python',
    ]) {
      expect(() => intent(python: python), throwsFormatException);
    }
    expect(intent(python: '/owned/worktree-python'), isNotNull);
  });
}
