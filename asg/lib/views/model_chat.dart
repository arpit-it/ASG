// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import 'worker_reply.dart';
import '../models/model_connection_preset.dart';
import '../models/project.dart';
import '../models/conversation_mode.dart';
import '../models/generation_event.dart';
import '../controllers/chat_controller.dart';
import 'chat_connection_snapshot.dart';
import 'generation_status_view.dart';
import '../services/conversation_store.dart';

class ModelChat extends StatefulWidget {
  const ModelChat({
    super.key,
    required this.project,
    this.openStore,
    this.controller,
  });
  final StudioProject project;
  final ChatController? controller;
  final Future<ConversationStore> Function()? openStore;
  @override
  State<ModelChat> createState() => _ModelChatState();
}

class _ModelChatState extends State<ModelChat> {
  final input = TextEditingController();
  final _historyScroll = ScrollController();
  late final controller =
      widget.controller ??
      ChatController(widget.project, openStore: widget.openStore);
  @override
  void initState() {
    super.initState();
    controller.addListener(refresh);
    controller.load();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  Future<void> send() async {
    final accepted = await controller.send(input.text);
    if (!mounted || !accepted) return;
    input.clear();
    // An offscreen error near the start of a lazy history has no element to
    // reveal. Scroll the active viewport once, only after the send settles.
    if (controller.error != null &&
        !controller.cancelled &&
        !controller.hasUnsavedResponse &&
        _historyScroll.hasClients &&
        ModalRoute.of(context)?.isCurrent == true) {
      _historyScroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    controller.removeListener(refresh);
    controller.dispose();
    input.dispose();
    _historyScroll.dispose();
    super.dispose();
  }

  String get _connectionSubtitle {
    if (!controller.ready) return 'No connection loaded';
    final error = controller.connectionError;
    if (error != null) return error;
    final selected = controller.connectionPreset;
    final label = selected == null
        ? 'Global model settings'
        : '${selected.name} · ${selected.config.model}';
    if (controller.connectionOutcomeUncertain) {
      return 'Last loaded: $label · saved selection unconfirmed';
    }
    return selected == null ? label : 'Selected: $label';
  }

  Widget history(bool compact) => ListView(
    controller: compact ? null : _historyScroll,
    shrinkWrap: compact,
    primary: false,
    physics: compact ? const NeverScrollableScrollPhysics() : null,
    padding: const EdgeInsets.all(16),
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          controller.mode == ConversationMode.plan
              ? controller.isHtml
                    ? 'Review fixed HTML operation Plans and save consent for their exact context. Execution integration remains unavailable; approval starts nothing. Proposed board tasks need explicit import.'
                    : 'Review the saved draft. Build needs a structured fixed-starter Plan; starting it requires separate operation consent. Request fixed Flutter web starter generation and verification. Other plans are advisory. Messages stay on this device.'
              : controller.mode == ConversationMode.review
              ? 'Advisory review of the current prototype and saved build evidence. No source inspection or new checks. Reports are saved on this device.'
              : 'Code uses recent messages. Full history stays on this device. No file changes or commands are executed.',
        ),
      ),
      if (controller.error != null)
        Padding(
          padding: const EdgeInsets.all(12),
          child: SelectableText(controller.error!),
        ),

      if (controller.mode == ConversationMode.plan)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                controller.approvalError ??
                    (controller.approvalOutcomeUncertain
                        ? 'Plan approval update could not be confirmed. Reopen the project to review the saved decision.'
                        : controller.planApproved
                        ? (controller.isHtml
                              ? 'Latest HTML Plan consent saved. Execution remains unavailable.'
                              : 'Latest saved plan approved for these requirements.')
                        : controller.outdatedApproval
                        ? 'Earlier approval is outdated. Review a current draft.'
                        : 'No current plan approval. Only newly saved Plan drafts can be approved.'),
              ),
              if (controller.latestPlan != null) ...[
                const SizedBox(height: 12),
                Text(
                  controller.isHtml
                      ? 'Execution availability'
                      : 'Executable tasks — review before approval',
                ),
                SelectableText(controller.executionPlanPreview),
                const SizedBox(height: 12),
              ],
              if (controller.latestPlan?.content.contains('```asg-tasks') ==
                  true) ...[
                const SizedBox(height: 12),
                const Text('Proposed tasks — review before adding'),
                SelectableText(controller.taskProposalPreview),
                const Text(
                  'Additive planning data only. Existing tasks are preserved. Adding tasks '
                  'changes the requirements revision and invalidates approval. '
                  'Open Requirements and tasks to track them; draft a new Plan before Build.',
                ),
                TextButton(
                  onPressed: controller.canAddPlanTasks
                      ? controller.addPlanTasks
                      : null,
                  child: const Text('Add proposed tasks to board'),
                ),
              ],
              if (!controller.isHtml ||
                  controller.latestPlan?.content.contains('```asg-html-plan') ==
                      true ||
                  controller.hasApproval)
                Wrap(
                  spacing: 12,
                  children: [
                    FilledButton(
                      onPressed: controller.canApprovePlan
                          ? () => controller.setPlanApproval(true)
                          : null,
                      child: const Text('Approve latest saved plan'),
                    ),
                    if (controller.hasApproval)
                      TextButton(
                        onPressed:
                            controller.busy ||
                                controller.hasUnsavedResponse ||
                                controller.approvalError != null
                            ? null
                            : () => controller.setPlanApproval(false),
                        child: const Text('Withdraw approval'),
                      ),
                  ],
                ),
            ],
          ),
        ),
      if (controller.messages.isEmpty)
        Text(
          controller.mode == ConversationMode.plan
              ? 'Describe what you want to plan. Code will propose a draft for your review.'
              : controller.mode == ConversationMode.review
              ? 'Ask Code to compare your prototype with its requirements.'
              : 'Describe your idea or ask Code to clarify the requirements.',
        ),
      ...controller.messages.map(
        (m) => Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m.role == 'user' ? 'You' : 'Code',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                if (m.role == 'assistant')
                  WorkerReply(m.content)
                else
                  SelectableText(m.content),
                if (m.role == 'assistant') ...[
                  const SizedBox(height: 8),
                  Text(m.modelRequestDescription),
                ],
              ],
            ),
          ),
        ),
      ),
      if (controller.unsavedResponse case final response?)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Response not saved yet'),
                const SizedBox(height: 8),
                WorkerReply(response.content),
                const SizedBox(height: 8),
                Text(response.modelRequestDescription),
                const SizedBox(height: 8),
                const Text(
                  'Keep this screen open to retain the response. Retry saves it without asking the model again.',
                ),
              ],
            ),
          ),
        ),
      if (controller.busy)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        controller.phase == GenerationPhase.thinking
                            ? 'Thinking…'
                            : controller.phase == GenerationPhase.cancelling
                            ? 'Stopping…'
                            : controller.phase == GenerationPhase.applying
                            ? 'Saving response…'
                            : 'Writing response…',
                      ),
                    ),
                  ],
                ),
                if (controller.draftResponse.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  WorkerReply(controller.draftResponse),
                ],
              ],
            ),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: ExpansionTile(
          key: const ValueKey('chatRequestDiagnostics'),
          title: const Text('Chat request diagnostics'),
          subtitle: Text(controller.requestDiagnostic),
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '${controller.requestLimits}\n'
                '${ChatController.cancellationScope}',
              ),
            ),
          ],
        ),
      ),
      ExpansionTile(
        key: const ValueKey('projectChatConnectionSettings'),
        title: const Text('Project advisory-chat connection'),
        subtitle: Text(_connectionSubtitle),
        children: [
          if (controller.ready && controller.connectionError == null) ...[
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Project advisory-chat connection',
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<Object>(
                  key: const ValueKey('projectChatConnection'),
                  value: controller.connectionPreset == null ? -1 : -2,
                  isExpanded: true,
                  items: [
                    DropdownMenuItem(
                      value: -1,
                      child: Text(
                        controller.connectionOutcomeUncertain &&
                                controller.connectionPreset == null
                            ? 'Last loaded: Global model settings'
                            : 'Global model settings',
                      ),
                    ),
                    if (controller.connectionPreset != null)
                      DropdownMenuItem(
                        value: -2,
                        child: Text(
                          '${controller.connectionOutcomeUncertain ? 'Last loaded' : 'Selected'}: ${controller.connectionPreset!.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    for (final preset in controller.presets)
                      DropdownMenuItem(
                        value: preset,
                        child: Text(
                          preset.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: controller.canChooseConnection
                      ? (selection) {
                          if (selection == -1) {
                            controller.choosePreset(null);
                          } else if (selection is ModelConnectionPreset) {
                            controller.choosePreset(selection);
                          }
                        }
                      : null,
                ),
              ),
            ),
            if (controller.connectionOutcomeUncertain)
              const Text(
                'Last loaded choice only. The saved selection may differ. Reopen the project to review it before sending another request.',
              )
            else if (controller.connectionPreset case final selection?)
              ChatConnectionSnapshot(
                selection: selection,
                presets: controller.presetError == null
                    ? controller.presets
                    : null,
              )
            else
              const Text(
                'Discuss, Plan and Review use current global settings for each request.',
              ),
            const Text(
              'Applies to this project’s Discuss, Plan and Review only. Build, source and repair keep their existing connections. Selection does not load or test a model, verify loaded weights, or change global settings.',
            ),
            TextButton(
              onPressed: controller.canChooseConnection
                  ? controller.refreshPresets
                  : null,
              child: const Text('Refresh saved connection presets'),
            ),
            if (controller.presetError != null) Text(controller.presetError!),
          ],
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !controller.busy && !controller.hasUnsavedResponse,
    child: Scaffold(
      appBar: AppBar(
        title: Text('${controller.mode.label} · ${widget.project.name}'),
        automaticallyImplyLeading: false,
        leading: Navigator.of(context).canPop()
            ? IconButton(
                tooltip: 'Back',
                onPressed: controller.busy || controller.hasUnsavedResponse
                    ? null
                    : () => Navigator.of(context).maybePop(),
                icon: const BackButtonIcon(),
              )
            : null,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // Let the composer scroll with history when vertical space is tight.
          // Keep Stop and save recovery outside the scrolling transcript.
          final compact =
              constraints.maxHeight <
              520 * MediaQuery.textScalerOf(context).scale(1);
          final response = controller.unsavedResponse;
          final status = controller.busy
              ? GenerationStatusView(
                  phase: controller.phase,
                  label: controller.phase == GenerationPhase.applying
                      ? 'Saving response…'
                      : null,
                  onStop: controller.cancelGeneration,
                )
              : response != null
              ? FilledButton.icon(
                  onPressed: () async {
                    if (context.mounted &&
                        ModalRoute.of(context)?.isCurrent == true &&
                        identical(response, controller.unsavedResponse)) {
                      await controller.retrySavingResponse();
                    }
                  },
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('Retry saving response'),
                )
              : null;
          final content = Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<ConversationMode>(
                    segments: [
                      ButtonSegment(
                        value: ConversationMode.discuss,
                        label: Text('Discuss'),
                      ),
                      ButtonSegment(
                        value: ConversationMode.plan,
                        label: Text('Plan'),
                      ),
                      if (!controller.isHtml)
                        const ButtonSegment(
                          value: ConversationMode.review,
                          label: Text('Review'),
                        ),
                    ],
                    selected: {controller.mode},
                    onSelectionChanged:
                        controller.busy || controller.hasUnsavedResponse
                        ? null
                        : (selection) =>
                              controller.selectMode(selection.single),
                  ),
                ),
              ),
              if (compact) history(true) else Expanded(child: history(false)),
              if (!compact && status != null) status,
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: input,
                        minLines: 1,
                        maxLines: 4,
                        enabled: controller.canSend,
                        decoration: InputDecoration(
                          hintText: controller.mode == ConversationMode.plan
                              ? 'Ask Code for a draft plan'
                              : controller.mode == ConversationMode.review
                              ? 'Ask Code to review your prototype'
                              : 'Discuss your project with Code',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      tooltip: 'Send',
                      onPressed: controller.canSend ? send : null,
                      icon: const Icon(Icons.send),
                    ),
                  ],
                ),
              ),
            ],
          );
          if (!compact) return content;
          return Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  controller: _historyScroll,
                  child: content,
                ),
              ),
              if (status != null)
                ConstrainedBox(
                  constraints: constraints.loosen(),
                  child: status,
                ),
            ],
          );
        },
      ),
    ),
  );
}
