// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_linked_dart_bootstrap_launch.dart';

void main() {
  final assets = {
    for (final name in ImportedLinkedDartBootstrapLaunch.names)
      name: '# ASG fixed source\n',
  };
  ImportedLinkedDartBootstrapLaunch create({
    String root = '/private/tmp/owned',
    int device = 1,
    int inode = 2,
    String nonce = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    String request = '{}',
    Map<String, String>? files,
    int budget = 30000,
  }) => ImportedLinkedDartBootstrapLaunch.create(
    root: root,
    device: device,
    inode: inode,
    nonce: nonce,
    request: request,
    assets: files ?? assets,
    budgetMilliseconds: budget,
  );
  test(
    'immutable exact ordered context binds original witness and trusted bytes',
    () {
      final value = create(
        root: '/private/tmp/owned 😀',
        request: '{"text":"\ufeff😀\\r\\n"}',
      );
      final data = jsonDecode(value.contextJson) as Map<String, dynamic>;
      expect(
        data.keys.join('|'),
        'version|scope|root|device|inode|nonce|request_sha256|request_byte_length|assets|budget_ms',
      );
      expect(data['device'], 1);
      expect(data['inode'], 2);
      expect(data['nonce'], value.nonce);
      expect(data['request_sha256'], value.requestDigest);
      final rows = data['assets'] as List;
      expect(
        rows.map((row) => row['name']),
        ImportedLinkedDartBootstrapLaunch.names,
      );
      for (final row in rows) {
        expect(row.keys.join('|'), 'name|byte_length|sha256');
        expect(
          row['sha256'],
          sha256.convert(utf8.encode(assets[row['name']]!)).toString(),
        );
      }
      final mutable = {...assets};
      final retained = create(files: mutable);
      mutable.clear();
      expect(retained.contextJson, create().contextJson);
    },
  );
  test('invalid original roots witness nonces and budgets refuse', () {
    for (final root in [
      '/',
      'relative',
      '/a/../b',
      '/a//b',
      '/a/',
      '/a\u0000b',
      '/${'x' * 1024}',
    ]) {
      expect(() => create(root: root), throwsFormatException);
    }
    expect(() => create(inode: 0), throwsFormatException);
    expect(() => create(device: -1), throwsFormatException);
    expect(() => create(nonce: '0' * 32), throwsFormatException);
    expect(() => create(nonce: 'a' * 31), throwsFormatException);
    for (final budget in [0, -1, 30001]) {
      expect(() => create(budget: budget), throwsFormatException);
    }
  });
  test('launch nonce labels reject terminal and embedded separators', () {
    for (final suffix in [
      '\n',
      '\r',
      '\r\n',
      '\u2028',
      '\u2029',
      ' ',
      '\u0000',
    ]) {
      expect(() => create(nonce: '${'a' * 32}$suffix'), throwsFormatException);
      expect(
        () => create(nonce: '${'a' * 16}$suffix${'a' * 16}'),
        throwsFormatException,
      );
    }
  });
  test('fixed whitelist UTF8 and natural per-file/request limits', () {
    expect(
      () => create(files: {...assets, 'unknown.py': '# source'}),
      throwsFormatException,
    );
    expect(() => create(files: {}), throwsFormatException);
    expect(
      () => create(files: {...assets, assets.keys.first: ''}),
      throwsFormatException,
    );
    expect(
      () => create(files: {...assets, assets.keys.first: '\ud800'}),
      throwsFormatException,
    );
    expect(() => create(request: '\ud800'), throwsFormatException);
    expect(
      () =>
          create(files: {for (final name in assets.keys) name: 'x' * 1048576}),
      returnsNormally,
    );
    expect(
      () => create(files: {...assets, assets.keys.first: 'x' * 1048577}),
      throwsFormatException,
    );
    expect(() => create(request: 'x' * 65536), returnsNormally);
    expect(() => create(request: 'x' * 65537), throwsFormatException);
  });
}
