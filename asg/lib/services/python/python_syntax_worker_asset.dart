// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Exact reviewed worker data. Does not establish interpreter or host readiness.
class PythonSyntaxWorkerAsset {
  PythonSyntaxWorkerAsset._(this.bytes);

  static const assetPath = 'tools/python_syntax_worker.py';
  static const byteLength = 7728;
  static const digest =
      'f3abea04b56a83480a2d733495086b92e328c9357be293d1de85e2d1436a7383';
  static const protocolVersion = 1;
  static const requiredPythonVersion = '3.12';
  static const isolationArguments = ['-I', '-S'];

  final List<int> bytes;
  bool get grantsExecution => false;

  factory PythonSyntaxWorkerAsset.verify(List<int> bytes) {
    if (bytes.length != byteLength ||
        bytes.any((byte) => byte < 0 || byte > 255)) {
      throw const FormatException('Fixed Python syntax worker is unavailable.');
    }
    final copy = List<int>.unmodifiable(bytes);
    if (sha256.convert(copy).toString() != digest) {
      throw const FormatException('Fixed Python syntax worker is unavailable.');
    }
    return PythonSyntaxWorkerAsset._(copy);
  }

  /// The loader supplies bytes for a single fixed bundle key, never a user path.
  /// Preserve ByteData offsets and exact BOM/newline identity before validation.
  static Future<PythonSyntaxWorkerAsset> load(
    Future<ByteData> Function(String) loadAsset,
  ) async {
    try {
      final data = await loadAsset(assetPath);
      if (data.lengthInBytes != byteLength) {
        throw const FormatException('Wrong fixed worker length.');
      }
      return PythonSyntaxWorkerAsset.verify(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } catch (_) {
      throw const FormatException('Fixed Python syntax worker is unavailable.');
    }
  }
}
