// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/public_git_ref_controller.dart';
import '../services/public_git_ref_client_factory.dart';
import '../services/public_git_ref_selection_store.dart';
import '../services/record_storage.dart';

class PublicGitRefScreen extends StatefulWidget {
  const PublicGitRefScreen({
    super.key,
    required this.root,
    required this.records,
    this.controller,
    this.workspaceCurrent,
  });
  final bool Function()? workspaceCurrent;
  final String root;
  final RecordStorage records;
  final PublicGitRefController? controller;
  @override
  State<PublicGitRefScreen> createState() => _PublicGitRefScreenState();
}

class _PublicGitRefScreenState extends State<PublicGitRefScreen> {
  late PublicGitRefController controller;
  late TextEditingController owner, repository, branch;

  TextEditingController _field() {
    final input = TextEditingController(), current = controller;
    var text = input.text;
    input.addListener(() {
      if (text == input.text) return;
      text = input.text;
      current.inputsChanged();
    });
    return input;
  }

  void _createFields() {
    owner = _field();
    repository = _field();
    branch = _field();
  }

  void _disposeFields() {
    owner.dispose();
    repository.dispose();
    branch.dispose();
  }

  PublicGitRefController _create() {
    final provided = widget.controller;
    if (provided != null) {
      if (provided.root != widget.root ||
          !identical(provided.store.records, widget.records)) {
        throw ArgumentError('Public ref screen workspace mismatch.');
      }
      return provided;
    }
    return PublicGitRefController(
      root: widget.root,
      client: createPublicGitRefClient(),
      store: PublicGitRefSelectionStore(widget.records, widget.root),
    );
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
    _createFields();
  }

  @override
  void didUpdateWidget(covariant PublicGitRefScreen old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.controller, widget.controller)) {
      _retirePrompt();
      final previous = controller;
      final changedContext =
          old.root != widget.root || !identical(old.records, widget.records);
      if (changedContext) previous.dispose();
      controller = _create();
      if (!changedContext && !identical(previous, controller)) {
        previous.dispose();
      }
      _disposeFields();
      _createFields();
    }
  }

  void _retirePrompt() {
    final prompt = _prompt;
    _prompt = null;
    if (prompt != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (prompt.isActive) prompt.navigator?.removeRoute(prompt);
      });
    }
  }

  @override
  void dispose() {
    _retirePrompt();
    controller.dispose();
    _disposeFields();
    super.dispose();
  }

  DialogRoute<bool>? _prompt;
  bool get _workspaceCurrent =>
      mounted && (widget.workspaceCurrent?.call() ?? true);

  VoidCallback _onCurrentPage(
    PublicGitRefController current,
    VoidCallback action,
  ) {
    final route = ModalRoute.of(context);
    return () {
      if (_workspaceCurrent &&
          identical(current, controller) &&
          route?.isCurrent == true) {
        action();
      }
    };
  }

  VoidCallback? get _stopAction {
    final current = controller;
    final stop = current.stopAction;
    return stop == null ? null : _onCurrentPage(current, stop);
  }

  int _saveGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Returning to this page cannot renew an earlier Save authorization.
    if (ModalRoute.isCurrentOf(context) != true) _saveGeneration++;
  }

  VoidCallback? get _saveAction {
    final current = controller;
    if (!current.canSave) return null;
    final page = ModalRoute.of(context);
    if (page?.isCurrent != true) return null;
    final generation = _saveGeneration;
    return current.saveAction(
      stillCurrent: () =>
          _workspaceCurrent &&
          generation == _saveGeneration &&
          identical(controller, current) &&
          page?.isCurrent == true,
    );
  }

  VoidCallback? get _reviewAction {
    final current = controller;
    if (!current.supported ||
        current.busy ||
        current.confirming ||
        current.cleanupUncertain) {
      return null;
    }
    return _onCurrentPage(current, () => _request(current));
  }

  void _answer(BuildContext dialog, bool consent) {
    if (dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, consent);
    }
  }

  Future<void> _request(PublicGitRefController current) async {
    final page = ModalRoute.of(context);
    bool active() =>
        _workspaceCurrent &&
        identical(current, controller) &&
        !current.isDisposed &&
        page?.isCurrent == true;
    final request = current.prepare(
      owner: owner.text,
      repository: repository.text,
      branch: branch.text,
    );
    if (request == null) return;
    if (!active()) {
      await current.inspect(request, confirmed: false);
      return;
    }
    final prompt = DialogRoute<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read this public GitHub branch?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Send only the identifiers below to api.github.com over HTTPS without account credentials. No local files, model requests, Git commands, clone or authenticated connection. Redirects are refused. Nothing is saved until a separate Save action.',
              ),
              SelectableText(
                'Public repository: ${request.owner}/${request.repository}',
              ),
              SelectableText('Branch: ${request.branch}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _answer(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => _answer(context, true),
            child: const Text('Read public branch'),
          ),
        ],
      ),
    );
    _prompt = prompt;
    final consent = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(prompt);
    if (identical(_prompt, prompt)) _prompt = null;
    await current.inspect(
      request,
      confirmed: consent == true && active(),
      stillCurrent: active,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Public GitHub branch')),
    body: AnimatedBuilder(
      animation: controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Review one public branch head. Saved selections are local history, not a verified connection or clone permission. Viewing or reopening makes no network request.',
          ),
          if (!controller.supported)
            const Text(
              'Public branch review is currently available only on macOS. Other hosts remain unavailable.',
            ),
          if (controller.historical case final saved?) ...[
            const SizedBox(height: 12),
            const Text(
              'Historical saved selection — refresh requires new explicit review.',
            ),
            SelectableText(
              '${saved.observation.request.owner}/${saved.observation.request.repository} · ${saved.observation.request.branch}',
            ),
            SelectableText('Historical commit: ${saved.observation.commit}'),
            Text('Observed: ${saved.observation.observedAt.toLocal()}'),
          ],
          TextField(
            controller: owner,
            enabled: !controller.busy,
            decoration: const InputDecoration(labelText: 'Public owner'),
          ),
          TextField(
            controller: repository,
            enabled: !controller.busy,
            decoration: const InputDecoration(labelText: 'Public repository'),
          ),
          TextField(
            controller: branch,
            enabled: !controller.busy,
            decoration: const InputDecoration(labelText: 'Literal branch'),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: _reviewAction,
                child: const Text('Review public branch'),
              ),
              if (controller.busy)
                OutlinedButton(
                  onPressed: _stopAction,
                  child: Text(
                    controller.stopping
                        ? 'Finishing cleanup…'
                        : 'Stop public request',
                  ),
                ),
            ],
          ),
          if (controller.busy) const LinearProgressIndicator(),
          if (controller.error case final error?) Text(error),
          if (controller.observation case final value?) ...[
            const SizedBox(height: 12),
            const Text(
              'Retained public reading — a dated server assertion, not verified local source.',
            ),
            SelectableText(
              '${value.request.owner}/${value.request.repository} · ${value.request.branch}',
            ),
            SelectableText('Observed commit: ${value.commit}'),
            Text('Observed: ${value.observedAt.toLocal()}'),
            FilledButton(
              onPressed: _saveAction,
              child: const Text('Save historical selection'),
            ),
          ],
        ],
      ),
    ),
  );
}
