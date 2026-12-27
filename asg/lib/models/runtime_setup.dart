// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

enum ModelSource { local, remote }

/// Auto preserves the original dependency-based choice; it is not a retry policy.
enum RuntimeBackend {
  auto('auto', 'Auto (legacy preference)'),
  mlx('mlx', 'MLX / Metal'),
  torch('torch', 'Torch / MPS');

  const RuntimeBackend(this.argument, this.label);
  final String argument, label;

  static RuntimeBackend parse(Object? value) {
    if (value == null) return RuntimeBackend.auto;
    for (final backend in values) {
      if (value == backend.argument) return backend;
    }
    throw const FormatException('Invalid saved runtime backend.');
  }
}

/// An allowlisted server report, never a local device probe or adequacy claim.
enum LoadedRuntimeDevice {
  mlxMetal('MLX / Metal'),
  torchMps('Torch / MPS'),
  torchCpu('Torch / CPU (experimental; real-host inference unverified)');

  const LoadedRuntimeDevice(this.label);
  final String label;

  static LoadedRuntimeDevice? reported(Object? backend, Object? device) =>
      switch ((backend, device)) {
        ('mlx', 'metal') => mlxMetal,
        ('torch', 'mps') => torchMps,
        ('torch', 'cpu') => torchCpu,
        _ => null,
      };
}

class RuntimeSetup {
  // macOS pickers return absolute paths. A trailing space can identify a
  // different executable. Keep legacy trimming for padded command names.
  static String pythonExecutable(String input) =>
      input.startsWith('/') ? input : input.trim();

  const RuntimeSetup({
    this.python = 'python3',
    this.modelPath = '',
    this.repository = '',
    this.downloadParent = '',
    this.revision = 'main',
    this.backend = RuntimeBackend.auto,
  });
  final String python, modelPath, repository, downloadParent, revision;

  void validateDownloadRevision() {
    final value = revision.trim();
    if (value.isEmpty || value.startsWith('-')) {
      throw const FormatException(
        'Enter a revision or branch that does not start with a dash.',
      );
    }
  }

  final RuntimeBackend backend;
  Map<String, String> toJson() => {
    'python': python,
    'modelPath': modelPath,
    'repository': repository,
    'downloadParent': downloadParent,
    'revision': revision,
    'backend': backend.argument,
  };
  factory RuntimeSetup.fromJson(Map<String, dynamic> value) => RuntimeSetup(
    python: value['python'] as String,
    modelPath: value['modelPath'] as String,
    repository: value['repository'] as String,
    downloadParent: value['downloadParent'] as String,
    revision: value['revision'] as String? ?? 'main',
    backend: RuntimeBackend.parse(value['backend']),
  );
}

// Python whitespace includes four separators and NEL beyond ECMAScript \s.
final _nonBlankTensorCharacter = RegExp(r'[^\s\u001c-\u001f\u0085\ufeff]');

/// A tensor key must contain something other than whitespace or a BOM.
/// Test the original name so padded and interior characters stay distinct.
bool isBlankTensorName(String name) => !_nonBlankTensorCharacter.hasMatch(name);

/// A known MLX loader restriction, independent of Torch compatibility.
enum MlxCheckpointIssue {
  customModelFile(
    'MLX requires a built-in architecture. Choose a checkpoint without a custom model_file.',
  ),
  wildcardFolder(
    'Choose an MLX checkpoint path without wildcard characters (*, ? or [) and scan again.',
  ),
  missingWeights(
    'MLX requires top-level model*.safetensors weights. Select a complete checkpoint and scan again.',
  );

  const MlxCheckpointIssue(this.guidance);
  final String guidance;
}

class ModelCandidate {
  const ModelCandidate({
    required this.path,
    required this.name,
    required this.supported,
    required this.detail,
    this.quantized,
    this.weightBytes,
    this.mlxIssue,
  });
  final String path, name, detail;
  final bool supported;

  /// Null for checkpoints that have not had their metadata inspected.
  final bool? quantized;

  /// Distinct validated weight files on disk, not runtime memory or model fit.
  final int? weightBytes;

  /// Null also covers hosts that have not checked MLX-specific restrictions.
  final MlxCheckpointIssue? mlxIssue;

  /// Known format restrictions only. Auto picks by dependency availability,
  /// so an MLX issue alone cannot rule out unquantized Torch weights.
  String? formatIssue(RuntimeBackend backend) => switch (backend) {
    RuntimeBackend.mlx => mlxIssue?.guidance,
    RuntimeBackend.auto => quantized == true ? mlxIssue?.guidance : null,
    RuntimeBackend.torch when quantized == true =>
      mlxIssue == null
          ? 'Torch/MPS requires unquantized weights. Select compatible weights or explicitly choose MLX.'
          : 'Torch/MPS requires unquantized weights. Select a different checkpoint.',
    RuntimeBackend.torch => null,
  };
}

class RuntimeHealth {
  const RuntimeHealth({
    required this.ready,
    required this.detail,
    this.model,
    this.modelPath,
    this.loadedDevice,
    this.invalidDeviceReport = false,
    this.idle = false,
    this.requestActive = false,
  });
  final bool ready;
  final bool idle;

  /// A ready server that omits its phase reports neither idle nor active.
  final bool requestActive;
  final String detail;
  final String? model, modelPath;
  final LoadedRuntimeDevice? loadedDevice;
  final bool invalidDeviceReport;

  /// Legacy servers may omit both fields. A reported device must match the
  /// managed launch choice, which never opts into experimental CPU execution.
  bool matchesManagedBackend(RuntimeBackend backend) => switch (loadedDevice) {
    null => !invalidDeviceReport,
    LoadedRuntimeDevice.mlxMetal =>
      backend == RuntimeBackend.auto || backend == RuntimeBackend.mlx,
    LoadedRuntimeDevice.torchMps =>
      backend == RuntimeBackend.auto || backend == RuntimeBackend.torch,
    LoadedRuntimeDevice.torchCpu => false,
  };
}

class ModelRepository {
  const ModelRepository._(this.location, this.name, this.huggingFace);
  final String location, name;
  final bool huggingFace;
  factory ModelRepository.parse(String input) {
    final text = input.trim();
    final id = RegExp(
      r'^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$',
    );
    if (id.hasMatch(text)) {
      return ModelRepository._(text, text.split('/').last, true);
    }
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.hasPort ||
        uri.pathSegments.any((p) => p == '..' || p == '.')) {
      throw const FormatException(
        'Enter owner/model or a public HTTPS Git repository URL without credentials.',
      );
    }
    final parts = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    if (uri.host == 'huggingface.co' && parts.length == 2) {
      final repo =
          '${parts[0]}/${parts[1].replaceFirst(RegExp(r'\.git$'), '')}';
      if (!id.hasMatch(repo)) {
        throw const FormatException('Invalid Hugging Face repository.');
      }
      return ModelRepository._(repo, repo.split('/').last, true);
    }
    if (parts.length < 2 ||
        !RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(parts.last)) {
      throw const FormatException('Enter a model repository URL.');
    }
    final name = parts.last.replaceFirst(RegExp(r'\.git$'), '');
    if (name.isEmpty || name == '.' || name == '..') {
      throw const FormatException('Invalid repository name.');
    }
    return ModelRepository._(uri.toString(), name, false);
  }
}
