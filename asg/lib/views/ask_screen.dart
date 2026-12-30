// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'worker_reply.dart';
import '../models/model_connection_preset.dart';
import '../controllers/ask_controller.dart';
import '../models/model_request_provenance.dart';
import 'chat_connection_snapshot.dart';

class AskScreen extends StatefulWidget {
  const AskScreen({super.key, required this.controller});
  final AskController controller;
  @override
  State<AskScreen> createState() => _AskScreenState();
}

class _AskScreenState extends State<AskScreen> {
  final transcript = ScrollController();
  final input = TextEditingController();
  late final inputFocus = FocusNode(onKeyEvent: _onComposerKey);
  AskController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    controller.addListener(refresh);
    controller.load();
  }

  bool _sending = false;
  bool _savingAnswer = false;

  void refresh() {
    if (!mounted) return;
    final follow =
        transcript.hasClients && transcript.position.extentAfter < 64;
    // A save can outlast the frame that displayed the last streaming
    // chunk. Model details and recovery actions change the final height.
    final finishedSave = _savingAnswer && !controller.saving;
    _savingAnswer = controller.saving && controller.unsavedReply != null;
    setState(() {});
    if ((controller.busy || finishedSave) && (follow || _sending)) {
      _sending = false;
      _followLatest();
    }
  }

  void _followLatest([double? previousTarget]) {
    final conversation = controller.selectedId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !transcript.hasClients) return;
      final position = transcript.position;
      if (conversation != null && conversation != controller.selectedId) return;
      if (previousTarget != null &&
          ((position.isScrollingNotifier.value && !position.outOfRange) ||
              position.pixels != previousTarget)) {
        return;
      }
      // ListView estimates the height of unseen messages. A long reply
      // can change that estimate as it comes into view. Follow only as
      // long as the reader stays where our last jump left them.
      final target = position.maxScrollExtent;
      if (!target.isFinite || position.pixels == target) return;
      position.jumpTo(target);
      _followLatest(target);
    });
  }

  static final _sendShortcuts = [
    for (final enter in const [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
    ]) ...[
      SingleActivator(enter, control: true, includeRepeats: false),
      SingleActivator(enter, meta: true, includeRepeats: false),
    ],
  ];

  KeyEventResult _onComposerKey(FocusNode node, KeyEvent event) {
    if (!mounted || !node.hasPrimaryFocus || !controller.canSend) {
      return KeyEventResult.ignored;
    }
    // The input method may need Enter to commit its current candidate.
    final value = input.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    for (final shortcut in _sendShortcuts) {
      if (shortcut.accepts(event, HardwareKeyboard.instance)) {
        send(fromKeyboard: true);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> send({bool fromKeyboard = false}) async {
    final text = input.text;
    _sending = true;
    final accepted = await controller.send(text);
    _sending = false;
    if (!mounted || !accepted || input.text != text) return;
    input.clear();
    if (!fromKeyboard || controller.error != null || !controller.canSend) {
      return;
    }

    // Disabling the composer during generation drops keyboard focus. Wait
    // for the enabled field, and leave any new focus or route alone.
    final saved = controller.messages;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          controller.canSend &&
          identical(saved, controller.messages) &&
          ModalRoute.isCurrentOf(context) == true &&
          FocusScope.of(context).hasPrimaryFocus) {
        inputFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    controller.removeListener(refresh);
    controller.dispose();
    transcript.dispose();
    inputFocus.dispose();
    input.dispose();
    super.dispose();
  }

  Widget _error() => Text(
    controller.error!,
    style: TextStyle(color: Theme.of(context).colorScheme.error),
  );

  Widget _retryAnswer() {
    // A retained callback must never retry a different saved question.
    final messages = controller.messages;
    return TextButton(
      onPressed: () async {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            identical(messages, controller.messages)) {
          _sending = true;
          await controller.retryAnswer();
          _sending = false;
        }
      },
      child: const Text('Retry answer'),
    );
  }

  bool get _showRecovery =>
      controller.canRetryAnswer ||
      (!controller.busy && controller.unsavedReply != null);

  VoidCallback _forCurrentReply(VoidCallback action) {
    final reply = controller.unsavedReply;
    return () {
      if (mounted &&
          ModalRoute.isCurrentOf(context) == true &&
          reply != null &&
          identical(reply, controller.unsavedReply)) {
        action();
      }
    };
  }

  Widget _recoveryBanner(double height) {
    final guidance = controller.error == null
        ? const Text('Last question has no saved answer.')
        : _error();
    // When a keyboard leaves too little room for the button and a line of
    // guidance, let the entire banner scroll instead of clipping the action.
    final compact =
        height <
        kMinInteractiveDimension +
            MediaQuery.textScalerOf(context).scale(32) +
            16;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (compact)
          guidance
        else
          Flexible(
            child: SingleChildScrollView(primary: false, child: guidance),
          ),
        if (controller.canRetryAnswer)
          _retryAnswer()
        else
          TextButton(
            onPressed: _forCurrentReply(controller.discardAnswer),
            child: const Text('Discard unsaved answer'),
          ),
      ],
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: compact
            ? SingleChildScrollView(primary: false, child: content)
            : content,
      ),
    );
  }

  Widget _composer(double height) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: height),
    child: Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: input,
                focusNode: inputFocus,
                enabled: controller.canSend,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(
                  isDense: true,
                  counterText: '',
                  labelText: 'Engineering question or pasted code',
                  hintText: 'Ask a question. Ctrl/⌘ + Enter to send.',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (!controller.busy)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.38,
                ),
                child: controller.unsavedReply != null
                    ? FilledButton(
                        onPressed: _forCurrentReply(controller.retrySaving),
                        child: const Text(
                          'Retry saving',
                          textAlign: TextAlign.center,
                        ),
                      )
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        child: FilledButton.icon(
                          onPressed: controller.canSend ? send : null,
                          icon: const Icon(Icons.send),
                          label: const Text('Ask model'),
                        ),
                      ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _withRecoveryBanner({required List<Widget> children}) => LayoutBuilder(
    builder: (context, bounds) => Column(
      children: [
        if (_showRecovery) _recoveryBanner(bounds.maxHeight * 0.6),
        ...children,
        _composer(bounds.maxHeight * 0.35),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !controller.busy && controller.unsavedAnswer == null,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Ask'),
        actions: [
          // Keep New in its own trailing slot when the stream finishes.
          if (controller.busy)
            OutlinedButton(
              onPressed: controller.saving ? null : controller.stop,
              child: const Text('Stop'),
            ),
          IconButton(
            tooltip: 'New Ask conversation',
            onPressed: controller.canChangeConversation
                ? () {
                    controller.select(null);
                    input.clear();
                  }
                : null,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: _withRecoveryBanner(
          children: [
            if (controller.loadingHistory || controller.busy)
              const LinearProgressIndicator(),
            Expanded(
              child: ListView(
                controller: transcript,
                padding: const EdgeInsets.all(16),
                children: [
                  const Text(
                    'Engineering questions · no project required',
                    style: TextStyle(fontSize: 20),
                  ),
                  const SizedBox(height: 8),
                  const Text(AskController.guidance),
                  const SizedBox(height: 8),
                  const Text(
                    'Code receives recent messages. Earlier messages stay saved. '
                    'Managed Qwen chat uses the remaining model context. Use Stop to end a reply.',
                  ),
                  const SizedBox(height: 12),
                  if (controller.ready)
                    DropdownButtonFormField<String>(
                      key: ValueKey(
                        '${controller.selectedId}:${controller.history.length}',
                      ),
                      initialValue: controller.selectedId ?? '',
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Saved Ask conversations',
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('New conversation'),
                        ),
                        ...controller.history.reversed.map(
                          (c) => DropdownMenuItem(
                            value: c.id,
                            child: Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: controller.canChangeConversation
                          ? (id) {
                              controller.select(id == '' ? null : id);
                              input.clear();
                            }
                          : null,
                    ),
                  if (controller.ready) ...[
                    const SizedBox(height: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Conversation model connection',
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<Object>(
                              value: controller.connectionPreset == null
                                  ? -1
                                  : -2,
                              isExpanded: true,
                              items: [
                                DropdownMenuItem(
                                  value: -1,
                                  child: Text(
                                    controller.connectionOutcomeUncertain &&
                                            controller.connectionPreset == null
                                        ? 'Last loaded: Global model settings'
                                        : 'Global model settings',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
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
                              onChanged: controller.canChangeConversation
                                  ? (selection) {
                                      if (selection == -1) {
                                        controller.choosePreset(null);
                                      } else if (selection
                                          is ModelConnectionPreset) {
                                        controller.choosePreset(selection);
                                      }
                                    }
                                  : null,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: controller.canChangeConversation
                              ? controller.refreshPresets
                              : null,
                          child: const Text('Refresh saved connection presets'),
                        ),
                        if (controller.connectionOutcomeUncertain)
                          const Text('Sending is paused for this conversation.')
                        else if (controller.connectionPreset
                            case final selection?)
                          ChatConnectionSnapshot(
                            selection: selection,
                            presets: controller.presetError == null
                                ? controller.presets
                                : null,
                          )
                        else
                          const Text(
                            'Uses current global settings for each request. New conversations start here.',
                          ),
                        const Text(
                          'Selection does not load or test a model, verify loaded weights, or change global settings. New conversation choices are saved with the first question.',
                        ),
                        if (controller.presetError != null)
                          Text(controller.presetError!),
                      ],
                    ),
                  ],
                  if (controller.error != null && !_showRecovery)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: _error(),
                    ),
                  if (controller.loadingHistory)
                    const Text('Loading Ask history…')
                  else if (!controller.ready)
                    TextButton(
                      onPressed: controller.load,
                      child: const Text('Retry loading Ask history'),
                    ),
                  const SizedBox(height: 16),
                  const Text(AskController.stopScope),
                  if (controller.busy || controller.unsavedAnswer != null)
                    const Text(
                      'Stop the request, or save/discard its completed answer, before leaving Ask.',
                    ),
                  if (controller.ready)
                    for (final message in controller.messages)
                      AskMessage(
                        role: message.role,
                        text: message.content,
                        modelRequest: message.modelRequest,
                      ),
                  if (controller.busy)
                    Text(
                      controller.saving
                          ? 'Saving locally…'
                          : controller.draft.isEmpty
                          ? 'Thinking…'
                          : 'Writing…',
                    ),
                  // Keep the retained answer in place during a save retry.
                  // Only the first write has a streaming draft to show.
                  if (controller.draft.isNotEmpty)
                    AskMessage(
                      role: 'Streaming suggestion',
                      text: controller.draft,
                    )
                  else if (controller.unsavedReply case final reply?) ...[
                    AskMessage(
                      role: 'Unsaved suggestion',
                      text: reply.content,
                      modelRequest: reply.modelRequest,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class AskMessage extends StatelessWidget {
  const AskMessage({
    super.key,
    required this.role,
    required this.text,
    this.modelRequest,
  });
  final String role, text;
  final ModelRequestProvenance? modelRequest;
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              role == 'user'
                  ? 'You'
                  : role == 'assistant'
                  ? 'Model suggestion · not tested'
                  : role,
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            if (role == 'assistant' || role == 'Unsaved suggestion')
              Text(
                modelRequest?.description ?? 'Requested model unavailable for this saved reply. Current settings do not identify past requests.',
              ),
            if (role == 'user') SelectableText(text) else WorkerReply(text),
          ],
        ),
      ),
    );
  }
}
