// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'python_syntax_worker_asset.dart';

/// Complete reviewed supervisor source bytes, not interpreter or host readiness.
/// No source is extracted, imported, launched or selected by a caller path.
class PythonSyntaxSupervisorAsset {
  PythonSyntaxSupervisorAsset._(this.bytes)
    : moduleBytes = Map.unmodifiable({
        for (final key in modulePaths) key: bytes[key] ?? (throw _invalid),
      }),
      loaderBytes = bytes[loaderAssetPath] ?? (throw _invalid);

  static const modulePaths = [
    PythonSyntaxWorkerAsset.assetPath,
    'tools/python_syntax_supervisor_protocol.py',
    'tools/python_syntax_supervisor_core.py',
    'tools/python_syntax_child_guard.py',
    'tools/python_syntax_child_bridge.py',
  ];
  static const loaderAssetPath = 'tools/python_syntax_supervisor_loader.py';
  static const assetPaths = [...modulePaths, loaderAssetPath];
  static const protocolVersion = PythonSyntaxWorkerAsset.protocolVersion;
  static const requiredPythonVersion =
      PythonSyntaxWorkerAsset.requiredPythonVersion;
  // The supervisor bootstrap additionally requires no bytecode writes.
  static const isolationArguments = ['-I', '-S', '-B'];
  static const _identities = <String, ({int length, String digest})>{
    PythonSyntaxWorkerAsset.assetPath: (
      length: PythonSyntaxWorkerAsset.byteLength,
      digest: PythonSyntaxWorkerAsset.digest,
    ),
    'tools/python_syntax_supervisor_protocol.py': (
      length: 4570,
      digest:
          'b783cf5f51b056839acabb1f483220154657447891cd4a5f4a5ebb7ef8eba3bd',
    ),
    'tools/python_syntax_supervisor_core.py': (
      length: 26797,
      digest:
          'dd088a61e446592eb08ed17ed6c6d88bd72a39d0a7315471b8b2d1fd94bb5373',
    ),
    'tools/python_syntax_child_guard.py': (
      length: 14729,
      digest:
          'bc942a90a8c70bd01f8e8498cd94ea66fe4b3d6687d7d64a999e1153848c6e96',
    ),
    'tools/python_syntax_child_bridge.py': (
      length: 9209,
      digest:
          '84d934df4f9cd1ae51124a0aa392d49601cbe58a0333a0922ced9c12a0d31ecc',
    ),
    loaderAssetPath: (
      length: 8543,
      digest:
          '7dcb11d324b0e8cddbe748508409c66758dff602f900bfc81586e98dc6b44612',
    ),
  };
  static const _invalid = FormatException(
    'Fixed Python syntax supervisor sources are unavailable.',
  );

  /// Complete fixed package, including the independently pinned loader.
  final Map<String, List<int>> bytes;

  /// Five fixed definitions consumed by the loader, excluding the loader itself.
  final Map<String, List<int>> moduleBytes;

  /// Separately verified loader data; no bootstrap is performed here.
  final List<int> loaderBytes;

  /// Fixed source artifact only. Producing it performs no Python work or IO.
  /// Interpreter and standard-library trust remain external prerequisites.
  /// A future owner must close the returned module handle and independently
  /// remove its retained loader registry entry by identity; neither is a native
  /// cleanup receipt. The artifact does not invoke the worker or signal ready.
  String get bootstrapSource {
    final verified = PythonSyntaxSupervisorAsset.verify(bytes);
    final loader = _identities[loaderAssetPath]!;
    final modules = [
      for (final path in modulePaths)
        "    '$path': base64.b64decode('${base64Encode(verified.moduleBytes[path]!)}', validate=True),",
    ].join('\n');
    final source =
        '''import sys
if (sys.implementation.name != 'cpython' or sys.version_info[:2] != (3, 12)
        or not sys.flags.isolated or not sys.flags.no_site
        or not sys.flags.safe_path or not sys.flags.dont_write_bytecode):
    raise RuntimeError('Fixed isolated interpreter required')
import hashlib
import types
import base64
_loader_bytes = base64.b64decode('${base64Encode(verified.loaderBytes)}', validate=True)
if (len(_loader_bytes) != ${loader.length}
        or hashlib.sha256(_loader_bytes).hexdigest() != '${loader.digest}'):
    raise RuntimeError('Fixed loader unavailable')
_loader_name = '_asg_syntax_bootstrap_loader'
if _loader_name in sys.modules:
    raise RuntimeError('Fixed loader already reserved')
_loader = types.ModuleType(_loader_name)
sys.modules[_loader_name] = _loader
try:
    exec(compile(_loader_bytes, '<fixed supervisor loader>', 'exec'), _loader.__dict__)
    _sources = {
$modules
    }
    _supervisor = _loader.load_supervisor_sources(_sources)
except BaseException:
    if sys.modules.get(_loader_name) is _loader:
        del sys.modules[_loader_name]
    raise RuntimeError('Fixed supervisor unavailable') from None
''';
    // Keep this fixed source artifact within a conservative single-argument
    // byte budget. This does not establish any platform launch acceptance.
    if (utf8.encode(source).length >= 128 * 1024) throw _invalid;
    return source;
  }

  bool get grantsExecution => false;

  factory PythonSyntaxSupervisorAsset.verify(Map<String, List<int>> input) {
    try {
      if (input.length != assetPaths.length) throw _invalid;
      final snapshot = Map<String, List<int>>.of(input);
      if (snapshot.length != assetPaths.length ||
          snapshot.keys.any((key) => !_identities.containsKey(key))) {
        throw _invalid;
      }
      final verified = <String, List<int>>{};
      for (final key in assetPaths) {
        final source = snapshot[key];
        if (source == null) throw _invalid;
        verified[key] = _verifySource(key, source);
      }
      return PythonSyntaxSupervisorAsset._(Map.unmodifiable(verified));
    } catch (_) {
      throw _invalid;
    }
  }

  static List<int> _verifySource(String key, List<int> source) {
    final identity = _identities[key];
    if (identity == null || source.length != identity.length) throw _invalid;
    if (key == PythonSyntaxWorkerAsset.assetPath) {
      return PythonSyntaxWorkerAsset.verify(source).bytes;
    }
    // Hash the immutable copy, never a mutable alias retained across an await.
    final copy = List<int>.unmodifiable(source);
    if (copy.any((byte) => byte < 0 || byte > 255) ||
        sha256.convert(copy).toString() != identity.digest) {
      throw _invalid;
    }
    return copy;
  }

  /// Only fixed bundle keys are requested. Each view is copied and verified
  /// before invoking the next loader or crossing another asynchronous gap.
  static Future<PythonSyntaxSupervisorAsset> load(
    Future<ByteData> Function(String) loadAsset,
  ) async {
    try {
      final verified = <String, List<int>>{};
      for (final key in assetPaths) {
        final data = await loadAsset(key);
        final identity = _identities[key];
        if (identity == null || data.lengthInBytes != identity.length) {
          throw _invalid;
        }
        verified[key] = _verifySource(
          key,
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      }
      return PythonSyntaxSupervisorAsset._(Map.unmodifiable(verified));
    } catch (_) {
      throw _invalid;
    }
  }
}
