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
  });
  final String root;
  final RecordStorage records;
  final PublicGitRefController? controller;
  @override
  State<PublicGitRefScreen> createState() => _PublicGitRefScreenState();
}

class _PublicGitRefScreenState extends State<PublicGitRefScreen> {
  late PublicGitRefController controller;
  final owner = TextEditingController(),
      repository = TextEditingController(),
      branch = TextEditingController();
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
  }

  @override
  void didUpdateWidget(covariant PublicGitRefScreen old) {
    super.didUpdateWidget(old);
    if (old.root != widget.root ||
        !identical(old.records, widget.records) ||
        !identical(old.controller, widget.controller)) {
      final previous = controller;
      final changedContext =
          old.root != widget.root || !identical(old.records, widget.records);
      if (changedContext) previous.dispose();
      controller = _create();
      if (!changedContext && !identical(previous, controller)) {
        previous.dispose();
      }
      owner.clear();
      repository.clear();
      branch.clear();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    owner.dispose();
    repository.dispose();
    branch.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    final current = controller;
    final request = current.prepare(
      owner: owner.text,
      repository: repository.text,
      branch: branch.text,
    );
    if (request == null) return;
    final consent = await showDialog<bool>(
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
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Read public branch'),
          ),
        ],
      ),
    );
    if (!mounted || !identical(current, controller)) return;
    await current.inspect(request, confirmed: consent == true);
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
            onChanged: (_) => controller.inputsChanged(),
            decoration: const InputDecoration(labelText: 'Public owner'),
          ),
          TextField(
            controller: repository,
            enabled: !controller.busy,
            onChanged: (_) => controller.inputsChanged(),
            decoration: const InputDecoration(labelText: 'Public repository'),
          ),
          TextField(
            controller: branch,
            enabled: !controller.busy,
            onChanged: (_) => controller.inputsChanged(),
            decoration: const InputDecoration(labelText: 'Literal branch'),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed:
                    controller.supported &&
                        !controller.busy &&
                        !controller.confirming &&
                        !controller.cleanupUncertain
                    ? _request
                    : null,
                child: const Text('Review public branch'),
              ),
              if (controller.busy)
                OutlinedButton(
                  onPressed: controller.stopping ? null : controller.cancel,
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
            FilledButton(
              onPressed: controller.canSave ? controller.save : null,
              child: const Text('Save historical selection'),
            ),
          ],
        ],
      ),
    ),
  );
}
