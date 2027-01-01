// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/public_git_ref_controller.dart';
import '../services/public_git_ref_client_factory.dart';
import '../services/public_git_ref_selection_store.dart';
import '../services/record_storage.dart';
import 'git_review_route.dart';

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

  bool _filling = false;

  TextEditingController _field() {
    final input = TextEditingController(), current = controller;
    var text = input.text;
    input.addListener(() {
      if (text == input.text) return;
      text = input.text;
      if (_filling) return;
      if (identical(current, controller)) _retirePrompt();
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
    // A parent can withdraw consent without replacing this controller.
    if (!_workspaceCurrent) {
      _actionGeneration++;
      _retirePrompt();
    }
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

  VoidCallback? _onCurrentPage(
    PublicGitRefController current,
    VoidCallback action,
  ) {
    if (!_workspaceCurrent) return null;
    final route = ModalRoute.of(context);
    final generation = _actionGeneration;
    return () {
      if (_workspaceCurrent &&
          generation == _actionGeneration &&
          identical(current, controller) &&
          gitReviewRouteIsCurrent(route)) {
        action();
      }
    };
  }

  bool get _emptyDraft =>
      owner.text.isEmpty && repository.text.isEmpty && branch.text.isEmpty;

  VoidCallback? get _reuseAction {
    final current = controller;
    final reuse = current.savedBranchAction;
    if (reuse == null || !_emptyDraft) return null;
    return _onCurrentPage(current, () {
      final request = reuse();
      if (request == null || !_emptyDraft) return;
      // Publish a single input change after all three fields are ready.
      _filling = true;
      try {
        owner.text = request.owner;
        repository.text = request.repository;
        branch.text = request.branch;
      } finally {
        _filling = false;
      }
      current.inputsChanged();
    });
  }

  VoidCallback? get _reloadAction {
    final current = controller;
    final reload = current.reloadAction;
    return reload == null ? null : _onCurrentPage(current, reload);
  }

  VoidCallback? get _stopAction {
    final current = controller;
    final stop = current.stopAction;
    return stop == null ? null : _onCurrentPage(current, stop);
  }

  int _actionGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Returning to this page cannot reactivate previously displayed actions.
    if (ModalRoute.isCurrentOf(context) != true) _actionGeneration++;
  }

  VoidCallback? get _saveAction {
    final current = controller;
    if (!current.canSave || !_workspaceCurrent) return null;
    final page = ModalRoute.of(context);
    if (page?.isCurrent != true) return null;
    final generation = _actionGeneration;
    var withdrawn = false;
    bool active() =>
        !withdrawn &&
        _workspaceCurrent &&
        generation == _actionGeneration &&
        identical(controller, current) &&
        gitReviewRouteIsCurrent(page);
    final save = current.saveAction(stillCurrent: active);
    return () {
      if (active()) {
        _whileVisible(active, () => withdrawn = true, save);
      }
    };
  }

  // Parent ownership and enclosing routes can change without a local
  // navigation event. A return must not renew permission during storage I/O.
  Future<void> _whileVisible(
    bool Function() active,
    VoidCallback withdraw,
    Future<void> Function() action,
  ) async {
    var pending = true;
    void checkVisibility(Duration _) {
      if (!pending || !mounted) return;
      if (!active()) {
        withdraw();
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback(checkVisibility);
    }

    if (widget.workspaceCurrent != null ||
        Navigator.of(context) != Navigator.of(context, rootNavigator: true)) {
      WidgetsBinding.instance.addPostFrameCallback(checkVisibility);
    }
    try {
      await action();
    } finally {
      pending = false;
    }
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
        gitReviewRouteIsCurrent(page);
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
    final owned = identical(_prompt, prompt);
    if (owned) _prompt = null;
    if (!owned || consent != true || !active()) {
      await current.inspect(request, confirmed: false);
      return;
    }
    // Capture after our own confirmation route has left the page.
    final generation = _actionGeneration;
    var withdrawn = false;
    bool admitted() =>
        !withdrawn && generation == _actionGeneration && active();
    await _whileVisible(
      admitted,
      () => withdrawn = true,
      () => current.inspect(request, confirmed: true, stillCurrent: admitted),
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
            if (saved.observation.request.supportsBranchLookup)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _reuseAction,
                  child: const Text('Use saved branch'),
                ),
              ),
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
              if (controller.supportsReload)
                OutlinedButton(
                  onPressed: _reloadAction,
                  child: const Text('Reload saved history'),
                ),
              if (controller.busy)
                OutlinedButton(
                  onPressed: _stopAction,
                  child: Text(
                    controller.stopping
                        ? 'Finishing cleanup…'
                        : controller.supportsReload
                        ? 'Stop branch review'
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
