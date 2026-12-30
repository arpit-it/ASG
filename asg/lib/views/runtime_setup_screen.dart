// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/runtime_setup_controller.dart';
import '../controllers/runtime_recovery_controller.dart';
import '../controllers/model_catalog_controller.dart';
import '../models/model_catalog.dart';
import 'model_catalog_screen.dart';
import 'model_download_panel.dart';
import '../models/local_model_config.dart';
import '../models/runtime_setup.dart';
import 'runtime_capability_panel.dart';
import 'cpu_checkpoint_inspection_panel.dart';
import 'cpu_environment_preparation_panel.dart';
import 'cpu_runtime_launch_panel.dart';

class RuntimeSetupScreen extends StatefulWidget {
  const RuntimeSetupScreen({
    super.key,
    required this.controller,
    this.createCatalog,
  });
  final RuntimeSetupController controller;
  final ModelCatalogController Function()? createCatalog;
  @override
  State<RuntimeSetupScreen> createState() => _RuntimeSetupScreenState();
}

class _RuntimeSetupScreenState extends State<RuntimeSetupScreen> {
  RuntimeSetupController get controller => widget.controller;
  final python = TextEditingController(),
      folder = TextEditingController(),
      repository = TextEditingController(),
      destination = TextEditingController(),
      revision = TextEditingController(),
      endpoint = TextEditingController(),
      model = TextEditingController();
  final _setupDraft = ValueNotifier<int>(0);
  final _destinationDraft = ValueNotifier<int>(0);
  final _pythonDraft = ValueNotifier<int>(0);
  final _scanDraft = ValueNotifier<int>(0);
  final _downloadDraft = ValueNotifier<int>(0);
  final _connectionDraft = ValueNotifier<int>(0);
  // A reverted edit must still retire queued preparation and launch actions.
  int _runtimeDraft = 0;
  late String lastPythonText;
  late String lastFolder;
  ModelSource source = ModelSource.local;
  RuntimeBackend backend = RuntimeBackend.auto;
  LocalModelConfig? lastConnection;
  @override
  void initState() {
    super.initState();
    controller.initialize();
    controller.addListener(refresh);
    final saved = controller.setup;
    python.text = saved.python;
    backend = saved.backend;
    folder.text = saved.modelPath;
    repository.text = saved.repository;
    destination.text = saved.downloadParent;
    revision.text = saved.revision;
    lastConnection = controller.connectionConfig;
    endpoint.text = controller.connectionConfig.baseUrl;
    model.text = controller.connectionConfig.model;
    // Whitespace can distinguish two different checkpoint folders.
    lastFolder = folder.text;
    folder.addListener(folderChanged);
    lastPythonText = python.text;
    python.addListener(pythonChanged);
    _downloadDraft.addListener(controller.invalidateDownloadRetry);
    _watchDraft(_destinationDraft, [destination]);
    _watchDraft(_pythonDraft, [python]);
    _watchDraft(_setupDraft, [
      folder,
      repository,
      revision,
      destination,
      python,
    ]);
    _watchDraft(_downloadDraft, [repository, revision, destination, python]);
    _watchDraft(_connectionDraft, [endpoint, model]);
  }

  // Include programmatic fills and reverted edits, but ignore caret moves.
  void _watchDraft(
    ValueNotifier<int> draft,
    List<TextEditingController> inputs,
  ) {
    for (final input in inputs) {
      var previous = input.text;
      input.addListener(() {
        if (input.text == previous) return;
        previous = input.text;
        draft.value++;
      });
    }
  }

  void changeSource(ModelSource next) {
    if (source == next) return;
    // Retire both pending choices even if the user switches straight back.
    controller.invalidateDirectoryPicker();
    controller.pythonEdited();
    _downloadDraft.value++;
    _scanDraft.value++;
    _destinationDraft.value++;
    _pythonDraft.value++;
    source = next;
  }

  void folderChanged() {
    final path = folder.text;
    if (lastFolder == path) return;
    lastFolder = path;
    _scanDraft.value++;
    controller.modelFolderChanged();
  }

  void pythonChanged() {
    if (python.text == lastPythonText) return;
    lastPythonText = python.text;
    _runtimeDraft++;
    controller.invalidateCapabilities();
  }

  void refresh() {
    if (!mounted) return;
    final current = controller.connectionConfig;
    if (current.baseUrl != lastConnection?.baseUrl ||
        current.model != lastConnection?.model) {
      endpoint.text = current.baseUrl;
      model.text = current.model;
      lastConnection = current;
    }
    setState(() {});
  }

  RuntimeSetup get values => RuntimeSetup(
    python: RuntimeSetup.pythonExecutable(python.text),
    modelPath: folder.text,
    repository: repository.text.trim(),
    downloadParent: destination.text,
    revision: revision.text.trim(),
    backend: backend,
  );
  LocalModelConfig get connection =>
      LocalModelConfig(baseUrl: endpoint.text.trim(), model: model.text);

  // A covered or closing setup route can still be mounted.
  bool _currentSetup(RuntimeSetupController owner) =>
      mounted &&
      identical(owner, controller) &&
      !owner.isDisposed &&
      !owner.busy &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _setupAction(
    Future<void> Function() action, {
    bool Function()? enabled,
  }) {
    final owner = controller;
    bool allowed() => enabled?.call() ?? true;
    if (owner.isDisposed || owner.busy || !allowed()) return null;
    return () async {
      if (!_currentSetup(owner) || !allowed()) return;
      await action();
    };
  }

  VoidCallback? _downloadAction(int draft, {bool resume = false}) =>
      _setupAction(
        () => controller.download(values, resume: resume),
        enabled: () =>
            draft == _downloadDraft.value &&
            source == ModelSource.remote &&
            !controller.downloadProgress.active &&
            (!resume || controller.canResumeRepository(repository.text)),
      );

  VoidCallback? _runtimeAction(Future<void> Function() action) {
    final draft = _runtimeDraft;
    return _setupAction(action, enabled: () => draft == _runtimeDraft);
  }

  VoidCallback? _startAction() {
    final draft = _runtimeDraft;
    final selected = controller.selected;
    if (selected == null) return null;
    return _setupAction(
      () => controller.start(values),
      enabled: () =>
          draft == _runtimeDraft &&
          identical(selected, controller.selected) &&
          !controller.health.ready &&
          !controller.host.ownsProcess,
    );
  }

  @override
  void dispose() {
    folder.removeListener(folderChanged);
    python.removeListener(pythonChanged);
    _setupDraft.dispose();
    _scanDraft.dispose();
    _destinationDraft.dispose();
    _pythonDraft.dispose();
    _downloadDraft.dispose();
    _connectionDraft.dispose();
    controller.removeListener(refresh);
    controller.dispose();
    for (final input in [
      python,
      folder,
      repository,
      destination,
      revision,
      endpoint,
      model,
    ]) {
      input.dispose();
    }
    super.dispose();
  }

  Widget field(
    TextEditingController input,
    String label, {
    String? hint,
    Widget? suffix,
    VoidCallback? onEdit,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextField(
      controller: input,
      onChanged: onEdit == null ? null : (_) => onEdit(),
      enabled: !controller.busy,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
        suffixIcon: suffix,
      ),
    ),
  );

  Widget browse(TextEditingController target) {
    final owner = controller;
    final pane = source;
    final interpreter = identical(target, python);
    final draft = interpreter
        ? _pythonDraft
        : identical(target, folder)
        ? _scanDraft
        : _destinationDraft;
    return ValueListenableBuilder(
      valueListenable: draft,
      builder: (context, generation, _) {
        bool current() => source == pane && draft.value == generation;
        return IconButton(
          tooltip: interpreter ? 'Choose Python executable' : 'Choose folder',
          onPressed: _setupAction(() async {
            final path = await (interpreter
                ? owner.choosePython()
                : owner.chooseDirectory());
            if (path != null && _currentSetup(owner) && current()) {
              target.text = path;
            }
          }, enabled: current),
          icon: const Icon(Icons.folder_open),
        );
      },
    );
  }

  Widget section(String title, List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Set up runtime')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            section('Local inference', [
              if (!controller.managedLoading)
                Row(
                  children: [
                    Icon(
                      controller.health.ready
                          ? Icons.check_circle_outline
                          : Icons.power_settings_new,
                      color: controller.health.ready
                          ? Colors.greenAccent
                          : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        controller.health.ready
                            ? 'Runtime reports ready'
                            : 'Runtime not ready',
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              if (!controller.managedLoading) Text(controller.health.detail),
              if (controller.recovery case final recovery?)
                ListenableBuilder(
                  listenable: recovery,
                  builder: (context, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        controller.managedLoading &&
                                recovery.phase != RecoveryPhase.error
                            ? 'Loading selected model…'
                            : recovery.message,
                      ),
                      if (recovery.phase == RecoveryPhase.error)
                        TextButton(
                          onPressed: _setupAction(
                            recovery.retry,
                            enabled: () =>
                                identical(controller.recovery, recovery) &&
                                recovery.phase == RecoveryPhase.error,
                          ),
                          child: const Text('Retry connection'),
                        ),
                      const Text(
                        'Starting a model with an absolute Python path enables automatic startup after verification. The managed MLX runtime shuts down after 30 seconds without an ASG connection. Reopen ASG within that time to reconnect. Stop pauses it until the next launch.',
                      ),
                    ],
                  ),
                ),
              if (!controller.managedLoading && controller.health.ready) ...[
                const SizedBox(height: 8),
                Text(switch (controller.health.model) {
                  final id when id == null || id.trim().isEmpty =>
                    'Runtime did not report a model ID.',
                  final id when id == controller.connectionConfig.model =>
                    'Reported model ID matches the saved connection.',
                  _ => 'Reported model ID differs from the saved connection.',
                }),
              ],
              const SizedBox(height: 8),
              if (!controller.managedLoading)
                Text(
                  controller.health.loadedDevice == null
                      ? 'Loaded backend/device: unknown. No device or memory adequacy check.'
                      : 'Runtime reports loaded backend/device: ${controller.health.loadedDevice!.label}. Memory adequacy is not verified.',
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: controller.refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Refresh status'),
                  ),
                  if (controller.host.ownsProcess)
                    OutlinedButton.icon(
                      onPressed: controller.stop,
                      icon: const Icon(Icons.stop),
                      label: const Text('Stop runtime'),
                    ),
                ],
              ),
              if (controller.health.ready && !controller.host.ownsProcess)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text(
                    'This runtime was started outside this app. Connect below; stop it in its original terminal.',
                  ),
                ),
            ]),
            if (controller.host.supported) ...[
              section('1 · Select model files', [
                OutlinedButton.icon(
                  onPressed: _setupAction(() async {
                    final owner = controller;
                    final createCatalog = widget.createCatalog;
                    final choice = await Navigator.push<ModelCatalogChoice>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ModelCatalogScreen(
                          controller:
                              createCatalog?.call() ??
                              ModelCatalogController(
                                inspectRunning:
                                    owner.inspectRunningCatalogModel,
                              ),
                        ),
                      ),
                    );
                    if (choice == null || !_currentSetup(owner)) return;
                    setState(() {
                      changeSource(ModelSource.remote);
                      repository.text = choice.entry.repository;
                      revision.text = choice.metadata.revision;
                    });
                  }),
                  icon: const Icon(Icons.manage_search),
                  label: const Text('Browse coding models for this computer'),
                ),
                const SizedBox(height: 16),
                SegmentedButton<ModelSource>(
                  segments: const [
                    ButtonSegment(
                      value: ModelSource.local,
                      icon: Icon(Icons.folder_outlined),
                      label: Text('Local files'),
                    ),
                    ButtonSegment(
                      value: ModelSource.remote,
                      icon: Icon(Icons.cloud_download_outlined),
                      label: Text('Repository'),
                    ),
                  ],
                  selected: {source},
                  onSelectionChanged: controller.busy
                      ? null
                      : (selection) =>
                            setState(() => changeSource(selection.single)),
                ),
                const SizedBox(height: 20),
                if (source == ModelSource.local) ...[
                  const Text(
                    'Use an existing downloaded checkpoint or a local Git repository. Select the folder containing config.json and all model weights, or a collection of model folders.',
                  ),
                  const SizedBox(height: 16),
                  field(
                    folder,
                    'Model folder / local repository',
                    onEdit: controller.invalidateDirectoryPicker,
                    suffix: browse(folder),
                  ),
                  ValueListenableBuilder(
                    valueListenable: _scanDraft,
                    builder: (context, draft, _) => FilledButton.tonalIcon(
                      onPressed: _setupAction(
                        () => controller.inspect(folder.text),
                        enabled: () =>
                            source == ModelSource.local &&
                            draft == _scanDraft.value,
                      ),
                      icon: const Icon(Icons.search),
                      label: const Text('Find local models'),
                    ),
                  ),
                ] else ...[
                  const Text(
                    'Download from a public Hugging Face model ID/URL or an HTTPS Git repository. No model is downloaded until you press Download. Large checkpoints can use many gigabytes; review the model license in its repository.',
                  ),
                  const SizedBox(height: 16),
                  field(
                    repository,
                    'Model repository',
                    hint:
                        'mlx-community/Qwen3.8-27B-4bit or https://…/model.git',
                  ),
                  field(revision, 'Revision / branch'),
                  field(
                    destination,
                    'Download parent folder',
                    onEdit: controller.invalidateDirectoryPicker,
                    suffix: browse(destination),
                  ),
                  ValueListenableBuilder<int>(
                    valueListenable: _downloadDraft,
                    builder: (context, draft, _) => FilledButton.tonalIcon(
                      onPressed: _downloadAction(draft),
                      icon: const Icon(Icons.download),
                      label: const Text('Download model & validate'),
                    ),
                  ),
                  if (controller.transferControls)
                    ValueListenableBuilder<int>(
                      valueListenable: _downloadDraft,
                      builder: (context, draft, _) => ModelDownloadPanel(
                        progress: controller.downloadProgress,
                        busy: controller.busy,
                        onPause: controller.pauseDownload,
                        onStop: controller.stopDownload,
                        onResume: _downloadAction(draft, resume: true),
                      ),
                    ),
                  const SizedBox(height: 8),
                  const Text(
                    'Download starts a new repository-named folder. Resume reuses only a matching ASG partial transfer. Other existing folders are never overwritten. Hugging Face downloads fetch model artifacts; other Git hosts need actual committed weights, not LFS pointers.',
                  ),
                ],
                const SizedBox(height: 16),
                ...controller.candidates.map(
                  (candidate) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      candidate.supported ? Icons.memory : Icons.info_outline,
                    ),
                    title: Text(candidate.name),
                    subtitle: Text('${candidate.detail}\n${candidate.path}'),
                    selected: controller.selected?.path == candidate.path,
                    trailing: candidate.supported
                        ? Icon(
                            controller.selected?.path == candidate.path
                                ? Icons.check_circle
                                : Icons.circle_outlined,
                          )
                        : const Text('Unsupported'),
                    onTap: candidate.supported && !controller.busy
                        ? () => controller.select(candidate)
                        : null,
                  ),
                ),
              ]),
              section('2 · Prepare & start', [
                const Text(
                  'On Apple Silicon, choose a Python environment with mlx-lm to run compatible 4-bit Qwen checkpoints. Prepare checks the selected backend environment. Only the legacy PyTorch/Transformers backend needs the Accelerate helper. Your existing Python packages are not replaced.',
                ),
                const SizedBox(height: 16),
                field(
                  python,
                  'Python executable',
                  hint: '/path/to/venv/bin/python',
                  onEdit: controller.pythonEdited,
                  suffix: browse(python),
                ),
                DropdownButtonFormField<RuntimeBackend>(
                  initialValue: backend,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Backend for next launch',
                  ),
                  items: [
                    for (final value in RuntimeBackend.values)
                      DropdownMenuItem(value: value, child: Text(value.label)),
                  ],
                  onChanged: controller.busy
                      ? null
                      : (value) {
                          if (value != null && value != backend) {
                            _runtimeDraft++;
                            _setupDraft.value++;
                            controller.invalidateCapabilities();
                            setState(() => backend = value);
                          }
                        },
                ),
                const SizedBox(height: 12),
                const Text(
                  'Auto keeps the legacy MLX-first dependency preference. Explicit choices never fall back to another backend. Torch/MPS needs compatible unquantized weights; MLX quantized weights cannot be reused by Torch. CPU/CUDA are unavailable as supported launch choices. Selection does not verify dependencies, devices or model compatibility; launch validates them. Changing this choice leaves the active connection unchanged.',
                ),
                const SizedBox(height: 12),
                RuntimeCapabilityPanel(
                  report: controller.capabilities,
                  memory: controller.memory,
                  selected: controller.selected,
                  backend: backend,
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: _runtimeAction(
                        () => controller.discover(python.text),
                      ),
                      child: const Text('Inspect capabilities'),
                    ),
                    ValueListenableBuilder(
                      valueListenable: _setupDraft,
                      builder: (context, draft, _) => OutlinedButton(
                        onPressed: _setupAction(
                          () => controller.saveSetup(values),
                          enabled: () => draft == _setupDraft.value,
                        ),
                        child: const Text('Save runtime setup'),
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _runtimeAction(
                        () => controller.prepare(
                          RuntimeSetup.pythonExecutable(python.text),
                          backend: backend,
                        ),
                      ),
                      child: const Text('Prepare runtime helper'),
                    ),
                    FilledButton.icon(
                      onPressed: _startAction(),
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Start selected model'),
                    ),
                  ],
                ),
              ]),
              if (controller.canLaunchCpuRuntime)
                CpuRuntimeLaunchPanel(controller: controller, python: python),
              if (controller.canPrepareCpuEnvironment)
                CpuEnvironmentPreparationPanel(
                  controller: controller,
                  python: python,
                ),
              if (controller.canInspectCpuCheckpoint)
                CpuCheckpointInspectionPanel(
                  controller: controller,
                  python: python,
                ),
            ] else
              section('Model setup on your Mac', [
                const Text(
                  'Choosing files, downloading weights and starting Apple Metal inference are available in the macOS app. On Android Emulator, connect to the Mac using http://10.0.2.2:8765/v1. A phone cannot use the Mac’s localhost address.',
                ),
              ]),
            section('Connect project chat', [
              field(
                endpoint,
                'Local API base URL',
                onEdit: controller.connectionDraftChanged,
              ),
              field(
                model,
                'Exact runtime model ID',
                onEdit: controller.connectionDraftChanged,
              ),
              ValueListenableBuilder<int>(
                valueListenable: _connectionDraft,
                builder: (context, draft, _) => Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _setupAction(
                        () => controller.connect(connection),
                        enabled: () => draft == _connectionDraft.value,
                      ),
                      child: const Text('Connect & save'),
                    ),
                    OutlinedButton(
                      onPressed: _setupAction(
                        () => controller.test(connection),
                        enabled: () => draft == _connectionDraft.value,
                      ),
                      child: const Text('Test inference'),
                    ),
                    if (controller.testing)
                      OutlinedButton(
                        onPressed: controller.stopTest,
                        child: const Text('Stop test'),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const Text(RuntimeSetupController.requestLimits),
              const SizedBox(height: 12),
              const Text(
                'Connecting checks the runtime’s /health endpoint before saving the model for project chat.',
              ),
            ]),
            if (controller.busy) const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(controller.status),
            ),
            if (controller.error != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(
                    controller.error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ),
            if (controller.retryFolderScan case final retry?)
              OutlinedButton.icon(
                onPressed: _setupAction(
                  retry,
                  enabled: () => source == ModelSource.remote,
                ),
                icon: const Icon(Icons.refresh),
                label: const Text('Retry folder scan'),
              ),
            if (controller.logs.isNotEmpty)
              section('Setup log', [
                SelectableText(
                  controller.logs.join('\n'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ]),
          ],
        ),
      ),
    ),
  );
}
