// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asg/models/imported_dart_support_manifest.dart';

ImportedDartSupportFile support(String path, {int bytes = 10}) =>
    ImportedDartSupportFile(path: path, byteLength: bytes, digest: 'a' * 64);
ImportedDartSupportManifest manifest(
  List<ImportedDartSupportFile> files, {
  String selected = 'lib/src/main.dart',
  int bytes = 20,
}) => ImportedDartSupportManifest.create(
  selectedPath: selected,
  selectedByteLength: bytes,
  files: files,
);
void main() {
  test('preserves nested geometry, deterministic identities and historical nonauthority', () {
    final a = manifest([
      support('test/peer.dart'),
      support('lib/src/helper.dart'),
    ]);
    final b = manifest([
      support('lib/src/helper.dart'),
      support('test/peer.dart'),
    ]);
    expect(a.recordJson, b.recordJson);
    expect(a.digest, b.digest);
    expect(a.selectedPath, 'lib/src/main.dart');
    expect(a.aggregateBytes, 40);
    expect(
      ImportedDartSupportManifest.decode(a.recordJson).recordJson,
      a.recordJson,
    );
    expect(a.authorizesExecution, false);
    expect(a.authorizesRead, false);
    expect(a.verifiesProject, false);
    expect(() => a.files.clear(), throwsUnsupportedError);
  });
  test('refuses path escapes, aliases, non-Dart/config paths and ancestor collisions', () {
    for (final path in [
      'lib/../helper.dart',
      '/lib/helper.dart',
      'lib/src/Main.dart',
      'lib/src/main.dart',
      'lib/src/main.dart/nested.dart',
      'pubspec.yaml',
      'lib/config.json',
      'lib/symlink/../../helper.dart',
    ]) {
      expect(
        () => manifest([support(path)]),
        throwsFormatException,
        reason: path,
      );
    }
    expect(
      () => manifest([support('lib/A.dart'), support('lib/a.dart')]),
      throwsFormatException,
    );
  });
  test('enforces all byte and file limits without dropping entries', () {
    expect(() => manifest([]), throwsFormatException);
    expect(
      () => manifest(List.generate(4, (i) => support('lib/f$i.dart'))),
      throwsFormatException,
    );
    expect(
      () => manifest([support('lib/helper.dart', bytes: 32769)]),
      throwsFormatException,
    );
    expect(
      () => manifest([
        support('lib/a.dart', bytes: 32768),
        support('lib/b.dart', bytes: 32768),
      ]),
      throwsFormatException,
    );
    expect(
      () => manifest([support('lib/helper.dart')], bytes: 16385),
      throwsFormatException,
    );
    expect(manifest([support('lib/empty.dart', bytes: 0)]).aggregateBytes, 20);
  });
  test('rejects duplicate/unknown/noncanonical fields, numeric and nested identity tampering', () {
    final valid = manifest([support('lib/helper.dart')]).recordJson;
    final d = jsonDecode(valid) as Map<String, dynamic>;
    for (final raw in [
      valid.replaceFirst('{', '{"version":1,'),
      '$valid\n',
      jsonEncode({...d, 'version': 1.0}),
      jsonEncode({...d, 'extra': true}),
      jsonEncode({
        ...d,
        'files': [
          {'path': 'lib/helper.dart', 'byte_length': true, 'sha256': 'a' * 64},
        ],
      }),
      jsonEncode({
        ...d,
        'files': [
          {'path': 'lib/helper.dart', 'byte_length': 10, 'sha256': 'bad'},
        ],
      }),
    ]) {
      expect(
        () => ImportedDartSupportManifest.decode(raw),
        throwsFormatException,
      );
    }
  });
}
