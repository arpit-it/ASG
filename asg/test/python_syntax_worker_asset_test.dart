// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asg/services/python/python_syntax_worker_asset.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<int> original;
  setUpAll(() async {
    final data = await rootBundle.load(PythonSyntaxWorkerAsset.assetPath);
    original = List<int>.from(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  });

  test(
    'actual bundled worker matches exact reviewed bytes and fixed policy',
    () async {
      final worker = await PythonSyntaxWorkerAsset.load(rootBundle.load);
      expect(worker.bytes, original);
      expect(worker.bytes.length, 7895);
      expect(worker.grantsExecution, false);
      expect(PythonSyntaxWorkerAsset.protocolVersion, 1);
      expect(PythonSyntaxWorkerAsset.requiredPythonVersion, '3.12');
      expect(PythonSyntaxWorkerAsset.isolationArguments, ['-I', '-S']);
      expect(
        () => PythonSyntaxWorkerAsset.isolationArguments.add('evil'),
        throwsUnsupportedError,
      );
    },
  );

  test('verified bytes are immutable and have no caller alias', () {
    final input = List<int>.from(original);
    final worker = PythonSyntaxWorkerAsset.verify(input);
    input[0] ^= 1;
    expect(worker.bytes, original);
    expect(() => worker.bytes[0] = 0, throwsUnsupportedError);
  });

  test(
    'loader uses only fixed bundle key and respects byte view offset',
    () async {
      final storage = Uint8List(original.length + 10)
        ..setRange(5, 5 + original.length, original);
      final data = ByteData.view(storage.buffer, 5, original.length);
      final keys = <String>[];
      final worker = await PythonSyntaxWorkerAsset.load((key) async {
        keys.add(key);
        return data;
      });
      storage[5] ^= 1;
      expect(keys, ['tools/python_syntax_worker.py']);
      expect(worker.bytes, original);
    },
  );

  test('missing or failing asset does not expose loader details or grant readiness', () async {
    await expectLater(
      PythonSyntaxWorkerAsset.load((_) async {
        throw StateError('private path');
      }),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'safe message',
          isNot(contains('private')),
        ),
      ),
    );
  });

  test('one changed byte refuses even at the same byte length', () {
    final changed = List<int>.from(original)..[100] ^= 1;
    expect(
      () => PythonSyntaxWorkerAsset.verify(changed),
      throwsFormatException,
    );
  });

  test('BOM, newline conversion, truncation and extension refuse', () {
    final text = utf8.decode(original);
    expect(text, contains('\n'));
    for (final bytes in [
      [239, 187, 191, ...original],
      utf8.encode(text.replaceAll('\n', '\r\n')),
      original.sublist(1),
      [...original, 10],
      List<int>.filled(160 * 1024, 32),
    ]) {
      expect(
        () => PythonSyntaxWorkerAsset.verify(bytes),
        throwsFormatException,
      );
    }
  });

  for (final invalid in [-1, 256]) {
    test('invalid byte $invalid refuses at exact source length', () {
      final bytes = List<int>.from(original)..[0] = invalid;
      expect(
        () => PythonSyntaxWorkerAsset.verify(bytes),
        throwsFormatException,
      );
    });
  }

  test(
    'loader refuses wrong-sized byte view rather than surrounding buffer',
    () async {
      final bytes = Uint8List.fromList(original);
      await expectLater(
        PythonSyntaxWorkerAsset.load(
          (_) async => ByteData.view(bytes.buffer, 1),
        ),
        throwsFormatException,
      );
    },
  );
}
