// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import '../controllers/project_inspection_controller.dart';
import '../services/inspected_folder_store.dart';
import 'project_inspection_screen.dart';
import '../controllers/ask_controller.dart';
import '../services/ask_store.dart';
import 'ask_screen.dart';

import 'package:flutter/material.dart';

import '../controllers/studio_session_controller.dart';
import '../controllers/runtime_setup_controller.dart';
import '../controllers/runtime_recovery_controller.dart';
import '../models/project.dart';
import '../services/studio_store.dart';
import '../services/studio_session_store.dart';
import '../services/runtime_setup_store.dart';
import '../services/model_settings_store.dart';
import '../services/runtime_host_factory.dart';
import '../controllers/project_details_controller.dart';
import '../services/project_details_store.dart';
import 'project_details_dialog.dart';
import 'dashboard.dart';
import 'project_wizard.dart';
import '../models/html/html_site_input.dart';
import '../controllers/html_export_controller.dart';
import '../services/html/html_source_export_factory.dart';
import '../services/html/html_starter_store.dart';
import 'html_export_screen.dart';
import 'project_workspace.dart';
import 'runtime_setup_screen.dart';
import 'app_licenses_button.dart';
import 'product_acceptance_screen.dart';

class StudioHome extends StatefulWidget {
  const StudioHome({super.key, required this.store, required this.projects});
  final StudioStore store;
  final List<StudioProject> projects;
  @override
  State<StudioHome> createState() => _StudioHomeState();
}

class _StudioHomeState extends State<StudioHome> {
  bool workspacePending = false;
  final toolbarScroll = ScrollController();
  late final controller = StudioSessionController(
    StudioSessionStore(widget.store),
    widget.projects,
  );
  @override
  void initState() {
    super.initState();
    controller.addListener(refresh);
    RuntimeRecoveryController.instance?.addListener(refresh);
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    RuntimeRecoveryController.instance?.removeListener(refresh);
    controller.removeListener(refresh);
    controller.dispose();
    toolbarScroll.dispose();
    super.dispose();
  }

  void ask() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          AskScreen(controller: AskController(AskStore(widget.store.records))),
    ),
  );

  Future<void> openHtmlDraft(HtmlSiteInput input) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => HtmlExportScreen(
            controller: HtmlExportController(
              exporter: createHtmlSourceExport(),
              starterStore: HtmlStarterStore(widget.store.records),
              initialInput: input,
            ),
          ),
        ),
      );

  Future<void> create() async {
    final project = await showDialog<StudioProject>(
      context: context,
      builder: (_) => ProjectWizard(onOpenHtmlStarter: openHtmlDraft),
    );
    if (project != null) await controller.create(project);
  }

  Future<void> editDetails() async {
    final project = controller.current;
    if (project == null || controller.busy || workspacePending) return;
    final detailsController = ProjectDetailsController(
      project,
      ProjectDetailsStore(widget.store),
    );
    final saved = await showDialog<StudioProject>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ProjectDetailsDialog(controller: detailsController),
    );
    if (saved != null && mounted) controller.refreshCurrent();
  }

  Future<void> projects() async {
    final selected = await Navigator.of(context).push<StudioProject>(
      MaterialPageRoute(
        builder: (pageContext) => Dashboard(
          store: widget.store,
          initialProjects: widget.store.load(),
          onSelect: (project) => Navigator.pop(pageContext, project),
        ),
      ),
    );
    if (selected != null) await controller.select(selected);
  }

  static const _compactWidth = 800.0;
  static const _workspaceTopInset = 56.0;

  // Keep room for the pane switcher and the preview's wrapped controls
  // even when the recovery message leaves only a short viewport.
  double _minimumWorkspaceHeight(BuildContext context) {
    const paneControls = 64.0;
    return _workspaceTopInset +
        paneControls +
        MediaQuery.textScalerOf(context).scale(240);
  }

  bool _usesInlineRuntimeSetup(BuildContext context) =>
      controller.current == null &&
      MediaQuery.sizeOf(context).width < _compactWidth;

  Widget _runtimeStatus(
    BuildContext context,
    RuntimeRecoveryController runtime,
  ) {
    final error = runtime.phase == RecoveryPhase.error;
    final status = Row(
      children: [
        const SizedBox(width: 16),
        Icon(
          runtime.ready ? Icons.check_circle_outline : Icons.memory,
          size: 18,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: error
              ? OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    Text(runtime.message),
                    TextButton(
                      onPressed: () async {
                        if (!context.mounted ||
                            ModalRoute.of(context)?.isCurrent != true ||
                            !identical(
                              runtime,
                              RuntimeRecoveryController.instance,
                            ) ||
                            runtime.phase != RecoveryPhase.error) {
                          return;
                        }
                        await runtime.retry();
                      },
                      child: const Text('Retry connection'),
                    ),
                  ],
                )
              : Text(runtime.message),
        ),
        SizedBox(width: _usesInlineRuntimeSetup(context) ? 16 : 64),
      ],
    );
    // A ready connection can still need setup for automatic startup.
    // Keep the full guidance reachable without pushing out the workspace.
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.4,
      ),
      child: SingleChildScrollView(
        key: ValueKey(runtime.phase),
        primary: false,
        child: status,
      ),
    );
  }

  Widget _runtimeSetupButton(BuildContext context) =>
      FloatingActionButton.small(
        tooltip: 'Set up runtime',
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => RuntimeSetupScreen(
              controller: RuntimeSetupController(
                store: RuntimeSetupStore(widget.store.records),
                modelStore: ModelSettingsStore(widget.store.records),
                host: createRuntimeHost(),
              ),
            ),
          ),
        ),
        child: const Icon(Icons.memory),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(controller.current?.name ?? 'Automated Software Generator'),
      actions: [
        SizedBox(
          width: (MediaQuery.sizeOf(context).width * 0.6).clamp(0.0, 336.0),
          child: Scrollbar(
            controller: toolbarScroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              key: const ValueKey('studio-toolbar-actions'),
              controller: toolbarScroll,
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Ask engineering questions',
                    onPressed: controller.busy || workspacePending ? null : ask,
                    icon: const Icon(Icons.question_answer_outlined),
                  ),
                  IconButton(
                    tooltip: 'Product acceptance evidence',
                    onPressed: controller.busy || workspacePending
                        ? null
                        : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const ProductAcceptanceScreen(),
                            ),
                          ),
                    icon: const Icon(Icons.fact_check_outlined),
                  ),
                  AppLicensesButton(
                    enabled: !controller.busy && !workspacePending,
                  ),
                  IconButton(
                    tooltip: 'Inspect existing Flutter project',
                    onPressed: controller.busy || workspacePending
                        ? null
                        : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => ProjectInspectionScreen(
                                controller: ProjectInspectionController(
                                  store: InspectedFolderStore(
                                    widget.store.records,
                                  ),
                                ),
                              ),
                            ),
                          ),
                    icon: const Icon(Icons.find_in_page_outlined),
                  ),
                  if (controller.current != null)
                    IconButton(
                      tooltip: 'Edit project details',
                      onPressed: controller.busy || workspacePending
                          ? null
                          : editDetails,
                      icon: const Icon(Icons.edit_note),
                    ),
                  IconButton(
                    tooltip: 'Projects',
                    onPressed: controller.busy || workspacePending
                        ? null
                        : projects,
                    icon: const Icon(Icons.folder_open),
                  ),
                  IconButton(
                    tooltip: 'New project',
                    onPressed:
                        controller.busy ||
                            workspacePending ||
                            controller.savedCreation != null
                        ? null
                        : create,
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
    floatingActionButtonLocation: const RuntimeFabLocation(),
    floatingActionButton: _usesInlineRuntimeSetup(context)
        ? null
        : _runtimeSetupButton(context),
    body: AbsorbPointer(
      absorbing: controller.busy,
      child: ExcludeFocus(
        excluding: controller.busy,
        child: Column(
          children: [
            if (RuntimeRecoveryController.instance case final runtime?)
              _runtimeStatus(context, runtime),
            if (controller.error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  controller.error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (controller.savedCreation != null)
              TextButton(
                onPressed: controller.busy || workspacePending
                    ? null
                    : controller.retrySavedCreation,
                child: const Text('Retry opening saved project'),
              ),
            if (controller.busy) const LinearProgressIndicator(),
            Expanded(
              child: controller.current != null
                  ? LayoutBuilder(
                      builder: (context, size) => SingleChildScrollView(
                        primary: false,
                        child: SizedBox(
                          height: size.maxHeight.clamp(
                            _minimumWorkspaceHeight(context),
                            double.infinity,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.only(
                              top: _workspaceTopInset,
                            ),
                            child: ProjectWorkspace(
                              records: widget.store.records,
                              onPendingChanged: (value) {
                                if (mounted && workspacePending != value) {
                                  setState(() => workspacePending = value);
                                }
                              },
                              key: ValueKey(controller.current!.id),
                              project: controller.current!,
                              embedded: true,
                            ),
                          ),
                        ),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, size) {
                        final welcome = Padding(
                          padding: const EdgeInsets.all(24),
                          child: ListView(
                            children: [
                              if (_usesInlineRuntimeSetup(context)) ...[
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: _runtimeSetupButton(context),
                                ),
                                const SizedBox(height: 12),
                              ],
                              const Text(
                                'What would you like to create?',
                                style: TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 16),
                              const Text(
                                'Describe your idea. I’ll suggest options and guide the project setup, then your instructions can update its live prototype.',
                              ),
                              const SizedBox(height: 20),
                              OutlinedButton.icon(
                                onPressed: ask,
                                icon: const Icon(
                                  Icons.question_answer_outlined,
                                ),
                                label: const Text('Ask without a project'),
                              ),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: controller.savedCreation != null
                                    ? null
                                    : create,
                                icon: const Icon(Icons.chat_bubble_outline),
                                label: const Text('Let’s create something'),
                              ),
                            ],
                          ),
                        );
                        const emptyPreview = Center(
                          child: SingleChildScrollView(
                            primary: false,
                            padding: EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.preview_outlined, size: 48),
                                SizedBox(height: 16),
                                Text(
                                  'Application preview',
                                  style: TextStyle(fontSize: 22),
                                ),
                                SizedBox(height: 8),
                                Text(
                                  'Create a project to start its live application. Your current project will reopen here next time.',
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        );
                        if (size.maxWidth < _compactWidth) return welcome;
                        return Row(
                          children: [
                            SizedBox(
                              width: size.maxWidth * 0.4,
                              child: welcome,
                            ),
                            const VerticalDivider(width: 1),
                            const Expanded(child: emptyPreview),
                          ],
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}
