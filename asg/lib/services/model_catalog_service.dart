// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:http/http.dart' as http;

import '../models/model_catalog.dart';
import '../models/runtime_setup.dart' show isBlankTensorName;
import '../models/structured_proposal_json.dart';

const codingModelCatalog = [
  ModelCatalogEntry(
    repository: 'mlx-community/Qwen3.5-27B-4bit',
    name: 'Qwen3.5 27B · 4-bit',
    description:
        'Larger general engineering candidate; measure before relying on it.',
    github: 'https://github.com/QwenLM/Qwen3.5',
  ),
  ModelCatalogEntry(
    repository: 'mlx-community/Qwen3.8-27B-4bit',
    name: 'Qwen3.8 27B · 4-bit',
    description: 'Newer same-architecture candidate; one-Mac coding comparison favored correctness, with variable speed. Validate your workload.',
    github: 'https://github.com/AlibabaCloud-Official/Qwen3.8-27B',
  ),
  ModelCatalogEntry(
    repository: 'mlx-community/Qwen2.5-Coder-7B-Instruct-4bit',
    name: 'Qwen2.5 Coder 7B · 4-bit',
    description:
        'Coding specialist; requires another managed architecture adapter.',
    github: 'https://github.com/QwenLM/Qwen2.5-Coder',
  ),
  ModelCatalogEntry(
    repository: 'mlx-community/Qwen2.5-Coder-14B-Instruct-4bit',
    name: 'Qwen2.5 Coder 14B · 4-bit',
    description:
        'Coding specialist; requires another managed architecture adapter.',
    github: 'https://github.com/QwenLM/Qwen2.5-Coder',
  ),
  ModelCatalogEntry(
    repository: 'mlx-community/Qwen2.5-Coder-32B-Instruct-4bit',
    name: 'Qwen2.5 Coder 32B · 4-bit',
    description:
        'Larger coding specialist; requires another architecture adapter.',
    github: 'https://github.com/QwenLM/Qwen2.5-Coder',
  ),
  ModelCatalogEntry(
    repository: 'mlx-community/Qwen3-Coder-30B-A3B-Instruct-4bit',
    name: 'Qwen3 Coder 30B A3B · 4-bit',
    description:
        'MoE coding candidate. All resident weights count toward memory.',
    github: 'https://github.com/QwenLM/Qwen3-Coder',
  ),
  ModelCatalogEntry(
    repository: 'mlx-community/Devstral-Small-2507-4bit',
    name: 'Devstral Small 2507 · 4-bit',
    description:
        'Engineering candidate; requires another managed architecture adapter.',
    github: 'https://github.com/mistralai/mistral-inference',
  ),
];

class ModelCatalogFailure implements Exception {
  const ModelCatalogFailure(this.message);
  static const oversizedMetadata = 'Model metadata exceeds the supported size.';
  static const oversizedConfig =
      'Model configuration exceeds the 1 MiB setup limit.';
  static const oversizedIndex =
      'Model weight index exceeds the 2 MiB catalog limit.';
  static const undersizedWeights =
      'Required model weights are too small. Choose a complete checkpoint.';
  static const unsupportedWeightPath =
      'Unsupported model weight path. Choose a complete checkpoint.';
  static const conflictingNames =
      'Model files have conflicting names. Choose a different revision.';
  static const customModelFile =
      'Managed MLX cannot run custom model code. Choose a checkpoint without a custom model file.';
  static const missingTokenizer =
      'Required tokenizer files are missing. Choose a complete checkpoint.';
  static const invalidShards =
      'Weight index references missing or invalid shards.';
  static const blankTensorName =
      'Weight index contains a blank tensor name. Choose a complete checkpoint.';
  final String message;
  @override
  String toString() => message;
}

class ModelCatalogService {
  ModelCatalogService({http.Client? client, DateTime Function()? now})
    : _createClient = (client == null ? http.Client.new : () => client),
      _now = now ?? DateTime.now;
  final http.Client Function() _createClient;
  final _active = <_CatalogRequest>{};
  bool _closed = false;
  final _known = codingModelCatalog.map((e) => e.repository).toSet();
  final DateTime Function() _now;
  void close() {
    _closed = true;
    for (final request in _active) {
      request.close();
    }
    _active.clear();
  }

  // Native checkpoint discovery reads at most 1 MiB of config.json.
  static const _metadataLimit = 2 * 1024 * 1024;
  static const _configLimit = 1024 * 1024;

  Future<Object?> _json(
    _CatalogRequest request,
    Uri uri, {
    int maxBytes = _metadataLimit,
    bool checkpointFile = false,
  }) async {
    request.ensureOpen();
    // Keep ownership after a send deadline: late headers still need their body
    // cancelled even when the transport no longer tracks that response.
    void Function()? discardResponse;
    final pending = request.client.send(http.Request('GET', uri)).then((
      response,
    ) {
      if (request.closed) {
        _cancelMetadataBody(response.stream);
        request.ensureOpen();
      }
      void discard() => _cancelMetadataBody(response.stream);
      discardResponse = discard;
      request.readers.add(discard);
      return response;
    });
    final response = await request.wait(
      pending,
      timeout: const Duration(seconds: 15),
    );
    request.ensureOpen();
    const oversized = ModelCatalogFailure(
      ModelCatalogFailure.oversizedMetadata,
    );
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > maxBytes) {
      request.readers.remove(discardResponse);
      discardResponse?.call();
      if (response.statusCode == 200) throw oversized;
      throw const ModelCatalogFailure(
        'Public model metadata is unavailable. Check connection/access and retry.',
      );
    }
    final body = Completer<List<int>>();
    final bytes = <int>[];
    StreamSubscription<List<int>>? subscription;
    Timer? idle;
    void stopReader() {
      idle?.cancel();
      final owned = subscription;
      subscription = null;
      if (owned != null) {
        try {
          _ignoreMetadataCleanup(owned.cancel());
        } catch (_) {
          // A synchronous cleanup failure must not escape the deadline callback.
        }
      }
    }

    void fail(Object error, [StackTrace? stack]) {
      if (!body.isCompleted) body.completeError(error, stack);
      stopReader();
    }

    void cancel() =>
        fail(const ModelCatalogFailure('Catalog request is closed.'));
    void resetIdle() {
      idle?.cancel();
      idle = Timer(const Duration(seconds: 15), () {
        fail(TimeoutException('Metadata body deadline'));
      });
    }

    request.readers.add(cancel);
    request.readers.remove(discardResponse);
    try {
      resetIdle();
      subscription = response.stream.listen(
        (chunk) {
          if (body.isCompleted || chunk.isEmpty) return;
          if (bytes.length + chunk.length > maxBytes) {
            fail(oversized);
            return;
          }
          bytes.addAll(chunk);
          resetIdle();
        },
        onError: fail,
        onDone: () {
          if (!body.isCompleted) body.complete(bytes);
          idle?.cancel();
        },
      );
      final contents = await body.future;
      request.ensureOpen();
      return decodeUniqueJsonBytes(contents, allowLeadingBom: !checkpointFile);
    } finally {
      request.readers.remove(cancel);
      stopReader();
    }
  }

  static const invalidSearchTerm =
      'Enter 2–80 letters, numbers, spaces, periods, underscores or hyphens.';

  Future<List<ModelCatalogEntry>> search(String query) async {
    if (_closed) throw const ModelCatalogFailure('Catalog is closed.');
    final term = query.trim();
    if (!RegExp(r'^[A-Za-z0-9 ._-]{2,80}$').hasMatch(term)) {
      throw const ModelCatalogFailure(invalidSearchTerm);
    }
    final request = _CatalogRequest(_createClient());
    _active.add(request);
    try {
      final raw = await request.wait(
        _json(
          request,
          Uri.https('huggingface.co', '/api/models', {
            'author': 'mlx-community',
            'search': term,
            'limit': '40',
            'sort': 'downloads',
            'direction': '-1',
          }),
        ),
        timeout: const Duration(seconds: 20),
      );
      if (raw is! List || raw.length > 40) {
        throw const FormatException('Invalid search response');
      }
      final results = <ModelCatalogEntry>[];
      for (final item in raw) {
        final repo = item is Map<String, dynamic> ? item['id'] : null;
        if (repo is! String ||
            !RegExp(r'^mlx-community/[A-Za-z0-9_.-]{1,160}$').hasMatch(repo)) {
          throw const FormatException('Invalid result');
        }
        if (!repo.toLowerCase().contains('4bit')) continue;
        if (results.any((e) => e.repository == repo)) continue;
        results.add(
          ModelCatalogEntry(
            repository: repo,
            name: repo.split('/').last,
            description: 'Public search result. Check metadata, license and runtime architecture before choosing.',
            github: '',
          ),
        );
      }
      request.ensureOpen();
      _known.addAll(results.map((e) => e.repository));
      return List.unmodifiable(results);
    } on ModelCatalogFailure {
      rethrow;
    } catch (_) {
      throw const ModelCatalogFailure(
        'Public model search failed. Retry when online.',
      );
    } finally {
      _active.remove(request);
      request.close();
    }
  }

  Future<ModelCatalogMetadata> check(ModelCatalogEntry entry) async {
    if (_closed) throw const ModelCatalogFailure('Catalog is closed.');
    final request = _CatalogRequest(_createClient());
    _active.add(request);
    try {
      final result = await request.wait(
        _check(request, entry),
        timeout: const Duration(seconds: 35),
      );
      request.ensureOpen();
      return result;
    } on ModelCatalogFailure {
      rethrow;
    } catch (_) {
      throw const ModelCatalogFailure(
        'Could not validate public model metadata. Retry when online. Existing model settings are unchanged.',
      );
    } finally {
      _active.remove(request);
      request.close();
    }
  }

  Future<ModelCatalogMetadata> _check(
    _CatalogRequest request,
    ModelCatalogEntry entry,
  ) async {
    if (!_known.contains(entry.repository)) {
      throw const ModelCatalogFailure('Select a registered catalog source.');
    }
    final raw = await _json(
      request,
      Uri.https('huggingface.co', '/api/models/${entry.repository}', {
        'blobs': 'true',
      }),
    );
    if (raw is! Map<String, dynamic> || raw['id'] != entry.repository) {
      throw const FormatException('Wrong repository');
    }
    final revision = raw['sha'];
    if (revision is! String || !RegExp(r'^[a-f0-9]{40}$').hasMatch(revision)) {
      throw const FormatException('Invalid revision');
    }
    final files = raw['siblings'];
    if (files is! List || files.length > 2000) {
      throw const FormatException('Invalid files');
    }
    // Match the native scanner's minimum for required weight files.
    final undersized = <String>{};
    var weights = 0, download = 0;
    final names = <String>{};
    final transferPaths = <String>{};
    for (final value in files) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Invalid file');
      }
      final name = value['rfilename'];
      final size = value['size'];
      if (name is! String || name.length > 300 || !names.add(name)) {
        throw const FormatException('Invalid filename');
      }
      final weight = name.endsWith('.safetensors');
      if (weight && !_allowedTransferPath(name)) {
        throw const ModelCatalogFailure(
          ModelCatalogFailure.unsupportedWeightPath,
        );
      }
      // Keep the catalog's stricter check for embedded double dots as well.
      if (name.contains('..')) throw const FormatException('Invalid filename');
      final artifact =
          [
            '.json',
            '.safetensors',
            '.txt',
            '.model',
            '.jinja',
          ].any(name.endsWith) ||
          name == 'README.md' ||
          name.startsWith('LICENSE');
      if (artifact) {
        if (size is! int || size < 0 || size > 1024 * gib) {
          throw const FormatException('Unknown file size');
        }
        if (name == 'config.json' && size > _configLimit) {
          throw const ModelCatalogFailure(ModelCatalogFailure.oversizedConfig);
        }
        if (name == 'model.safetensors.index.json' && size > _metadataLimit) {
          throw const ModelCatalogFailure(ModelCatalogFailure.oversizedIndex);
        }
        final requiredArtifact =
            weight ||
            [
              'config.json',
              'tokenizer.json',
              'tokenizer_config.json',
              'model.safetensors.index.json',
            ].contains(name);
        if (requiredArtifact && size == 0) {
          throw const ModelCatalogFailure(
            'Required model artifacts are empty. Choose a complete checkpoint.',
          );
        }
        // Keep catalog metadata checks even for optional files that the
        // downloader skips. Only transferable artifacts add to the estimate.
        if (!requiredArtifact && !_allowedTransferPath(name)) continue;
        // Match the downloader on case-insensitive destinations. Keep the
        // original names for exact index lookups and pinned requests.
        if (!transferPaths.add(name.toLowerCase())) {
          throw const ModelCatalogFailure(ModelCatalogFailure.conflictingNames);
        }
        download += size;
        if (weight) {
          weights += size;
          if (size < 512) undersized.add(name);
        }
      }
    }
    // A selected file cannot also be a parent directory. Check the full set
    // so a child listed before its parent is rejected in the same way.
    for (final path in transferPaths) {
      for (final slash in '/'.allMatches(path)) {
        if (transferPaths.contains(path.substring(0, slash.start))) {
          throw const ModelCatalogFailure(ModelCatalogFailure.conflictingNames);
        }
      }
    }
    if (weights == 0 || !names.contains('config.json')) {
      throw const ModelCatalogFailure(
        'This repository has no complete model artifacts. Documentation-only GitHub projects are not downloadable checkpoints.',
      );
    }
    if (!names.contains('tokenizer.json') ||
        !names.contains('tokenizer_config.json')) {
      throw const ModelCatalogFailure(ModelCatalogFailure.missingTokenizer);
    }
    const smallWeight = ModelCatalogFailure(
      ModelCatalogFailure.undersizedWeights,
    );
    // MLX loads every top-level model*.safetensors, including files
    // outside the index. The listing already gives us their sizes.
    if (undersized.any(_mlxWeight)) throw smallWeight;
    if (names.contains('model.safetensors.index.json')) {
      final index = await _json(
        request,
        Uri.https(
          'huggingface.co',
          '/${entry.repository}/resolve/$revision/model.safetensors.index.json',
        ),
        checkpointFile: true,
      );
      final map = index is Map<String, dynamic> ? index['weight_map'] : null;
      if (map is! Map<String, dynamic> ||
          map.isEmpty ||
          map.values.any(
            (value) =>
                value is! String ||
                !value.endsWith('.safetensors') ||
                !names.contains(value),
          )) {
        throw const ModelCatalogFailure(ModelCatalogFailure.invalidShards);
      }
      if (map.values.any(undersized.contains)) throw smallWeight;
      if (map.keys.any(isBlankTensorName)) {
        throw const ModelCatalogFailure(ModelCatalogFailure.blankTensorName);
      }
    } else if (!names.contains('model.safetensors')) {
      throw const ModelCatalogFailure(
        'Missing weight index or standalone model.safetensors.',
      );
    }
    final config = await _json(
      request,
      Uri.https(
        'huggingface.co',
        '/${entry.repository}/resolve/$revision/config.json',
      ),
      maxBytes: _configLimit,
      checkpointFile: true,
    );
    if (config is! Map<String, dynamic>) {
      throw const FormatException('Invalid configuration');
    }
    // MLX treats any non-null top-level model_file as a custom module.
    // The managed loader keeps remote code disabled.
    if (config['model_file'] != null) {
      throw const ModelCatalogFailure(ModelCatalogFailure.customModelFile);
    }
    // Match runtime text-config precedence; never substitute a vision/top-level
    // limit or multiply a declaration by a RoPE scaling factor.
    final textConfig = config.containsKey('text_config')
        ? config['text_config']
        : config;
    if (textConfig is! Map<String, dynamic>) {
      throw const FormatException('Invalid text context configuration');
    }
    int? declaredContextTokens;
    if (textConfig.containsKey('max_position_embeddings')) {
      final declared = textConfig['max_position_embeddings'];
      // Bound public metadata independently of any runtime capability claim.
      if (declared is! int || declared < 1 || declared > 2147483647) {
        throw const FormatException('Invalid declared context');
      }
      declaredContextTokens = declared;
    }
    final architectures = config['architectures'];
    if (architectures is! List ||
        architectures.length != 1 ||
        architectures.single is! String ||
        !RegExp(r'^[A-Za-z0-9_]{1,100}$')
            .hasMatch(architectures.single as String)) {
      throw const FormatException('Missing architecture');
    }
    final quantization =
        config['quantization'] ?? config['quantization_config'];
    final bits = quantization is Map ? quantization['bits'] : null;
    // Do not equate AWQ/GPTQ's bits field with MLX's quantization layout.
    final mlx = config['quantization'];
    final mlxFormat =
        mlx is Map<String, dynamic> &&
        mlx['group_size'] is int &&
        [32, 64, 128].contains(mlx['group_size']) &&
        (mlx['mode'] == null || mlx['mode'] == 'affine') &&
        (mlx['quant_method'] == null || mlx['quant_method'] == 'mlx') &&
        _consistentQuantization(mlx, config['quantization_config']) &&
        (!config.containsKey('text_config') ||
            (_consistentQuantization(mlx, textConfig['quantization']) &&
                _consistentQuantization(
                  mlx,
                  textConfig['quantization_config'],
                )));
    final card = raw['cardData'];
    final license = card is Map ? card['license'] : null;
    if (license is! String ||
        !RegExp(r'^[a-z0-9.-]{1,80}$').hasMatch(license)) {
      throw const FormatException('Missing license');
    }
    final metadata = ModelCatalogMetadata(
      revision: revision,
      license: license,
      architecture: architectures.single as String,
      bits: bits is int ? bits : 0,
      mlxFormat: mlxFormat,
      weightBytes: weights,
      downloadBytes: download,
      checkedAt: _now().toUtc(),
      declaredContextTokens: declaredContextTokens,
    );
    // A valid index alone cannot supply the files MLX discovers by name.
    if (metadata.runtimeCompatible && !names.any(_mlxWeight)) {
      throw const ModelCatalogFailure(
        ModelCatalogFailure.unsupportedWeightPath,
      );
    }
    return metadata;
  }

  static bool _mlxWeight(String name) =>
      name.startsWith('model') &&
      name.endsWith('.safetensors') &&
      !name.contains('/');

  // Match tools/download_model.py allowed(). LICENSE* may also match an
  // ignored code or binary suffix. The hub interprets filenames as globs.
  static bool _allowedTransferPath(String name) {
    if (const ['.py', '.bin', '.pt', '.pth'].any(name.endsWith)) return false;
    final parts = name.split('/');
    final root = parts.first.toUpperCase();
    return root != '.CACHE' &&
        root != '.ASG-DOWNLOAD.JSON' &&
        !parts.any((part) => part.isEmpty || part == '.' || part == '..') &&
        !const ['\\', '*', '?', '[', '\x00'].any(name.contains);
  }

  // Partial mirrors at the root or in text_config can rule out a layout
  // but cannot establish one without the primary MLX declaration.
  static bool _consistentQuantization(
    Map<String, dynamic> mlx,
    Object? alternate,
  ) {
    if (alternate == null) return true;
    if (alternate is! Map<String, dynamic>) return false;
    for (final key in ['bits', 'group_size']) {
      if (!alternate.containsKey(key)) continue;
      final value = alternate[key];
      if (value is! int || value != mlx[key]) return false;
    }
    return (alternate['mode'] == null || alternate['mode'] == 'affine') &&
        (alternate['quant_method'] == null ||
            alternate['quant_method'] == 'mlx');
  }
}

// Cancellation is best effort at the transport boundary. Cleanup errors remain
// private and cannot replace the operation's result or escape as unhandled work.
void _ignoreMetadataCleanup(Future<void> cleanup) {
  unawaited(cleanup.catchError((Object _) {}));
}

void _cancelMetadataBody(Stream<List<int>> stream) {
  try {
    _ignoreMetadataCleanup(
      stream.listen((_) {}, onError: (Object _) {}).cancel(),
    );
  } catch (_) {
    // A malformed injected transport must not expose diagnostics to callers.
  }
}

class _CatalogRequest {
  _CatalogRequest(this.client);

  final http.Client client;
  final readers = <void Function()>{};
  final _ended = Completer<void>();
  bool closed = false;

  void ensureOpen() {
    if (closed) throw const ModelCatalogFailure('Catalog request is closed.');
  }

  Future<T> wait<T>(Future<T> operation, {required Duration timeout}) async {
    final result = Completer<T>();
    void fail(Object error, [StackTrace? stack]) {
      if (!result.isCompleted) result.completeError(error, stack);
    }

    final timer = Timer(
      timeout,
      () => fail(TimeoutException('Metadata deadline')),
    );
    unawaited(
      operation.then<void>((value) {
        if (!result.isCompleted) result.complete(value);
      }, onError: fail),
    );
    unawaited(
      _ended.future.then<void>((_) {
        fail(const ModelCatalogFailure('Catalog request is closed.'));
      }),
    );
    try {
      return await result.future;
    } finally {
      timer.cancel();
    }
  }

  void close() {
    if (closed) return;
    closed = true;
    _ended.complete();
    for (final cancel in readers.toList()) {
      try {
        cancel();
      } catch (_) {
        // Continue cancelling the remaining owned readers and client.
      }
    }
    readers.clear();
    try {
      client.close();
    } catch (_) {
      // Client cleanup cannot expose transport diagnostics or mask the outcome.
    }
  }
}
