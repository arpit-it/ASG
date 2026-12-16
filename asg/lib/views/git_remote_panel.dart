// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../controllers/imported_git_remote_controller.dart';
import '../models/git_remote_observation.dart';
import '../services/git_remote_host_factory.dart';
import '../services/record_storage.dart';
import '../services/runtime_setup_store.dart';
import 'public_git_ref_screen.dart';

class GitRemotePanel extends StatefulWidget {
  const GitRemotePanel({
    super.key,
    required this.root,
    required this.records,
    this.controller,
  });
  final String root;
  final RecordStorage records;
  final ImportedGitRemoteController? controller;
  @override
  State<GitRemotePanel> createState() => _GitRemotePanelState();
}

class _GitRemotePanelState extends State<GitRemotePanel> {
  late ImportedGitRemoteController controller;
  @override
  void initState() {
    super.initState();
    controller = _createController();
  }

  ImportedGitRemoteController _createController() =>
      widget.controller ??
      ImportedGitRemoteController(
        root: widget.root,
        host: createGitRemoteHost(),
        setupStore: RuntimeSetupStore(widget.records),
      );

  @override
  void didUpdateWidget(covariant GitRemotePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.root != oldWidget.root ||
        !identical(widget.records, oldWidget.records) ||
        !identical(widget.controller, oldWidget.controller)) {
      final previous = controller;
      controller = _createController();
      if (!identical(previous, controller)) previous.dispose();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> _request({bool linked = false}) async {
    final current = controller;
    (String, String)? roots;
    if (linked) {
      roots = await showDialog<(String, String)>(
        context: context,
        builder: (_) => const _LinkedRemoteRootsDialog(),
      );
      if (!mounted || !identical(current, controller) || roots == null) return;
    }
    final request = current.prepare(
      metadataRoot: roots?.$1,
      commonRoot: roots?.$2,
    );
    if (request == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          request.linked
              ? 'Read linked-worktree common remotes?'
              : 'Read declared Git remotes?',
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (request.linked)
                const Text(
                  'Read only the separately named common folder’s config after checking this worktree’s .git pointer, private gitdir backlink and commondir markers. Markers must match the reviewed roots; no other paths are followed. Private config.worktree, global configuration and includes are not read. These declarations do not verify effective configuration, authentication or connection. Private URL components are omitted. Nothing is saved.',
                )
              else
                const Text(
                  'Read only this folder’s direct .git/config with the packaged helper. This is separate consent from reading HEAD metadata. No Git commands, network, includes, credentials or model requests are used. User names, passwords, query and fragment values are omitted; unsupported syntax remains unresolved. Nothing is saved.',
                ),
              const SizedBox(height: 12),
              SelectableText('Folder: ${request.root}'),
              SelectableText('Existing interpreter: ${request.python}'),
              if (request.linked) ...[
                SelectableText('Private metadata: ${request.metadataRoot}'),
                SelectableText(
                  'Common configuration: ${request.commonRoot}/config',
                ),
              ],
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
            child: const Text('Read declarations'),
          ),
        ],
      ),
    );
    if (!mounted || !identical(current, controller)) return;
    await current.inspect(request, confirmed: confirmed == true);
  }

  String _description(GitRemoteObservation value) => switch (value.status) {
    'observed' => 'Repository-local declarations only. Connection, credentials and effective Git configuration remain unverified.',
    'changed' =>
      'Configuration changed during the read. No declarations were accepted.',
    'unresolved' => 'Unsupported configuration syntax, includes, rewrites or multiple values. No declarations were accepted.',
    'not_present' =>
      value.requestDigest == null
          ? 'No direct .git/config was found.'
          : 'No config was found in the separately reviewed common folder.',
    'unsupported' => 'This metadata layout does not match the selected read profile and separately reviewed roots.',
    _ => 'The configuration could not be read. No declarations were accepted.',
  };

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Declared Git remotes',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'Explicit local configuration read. Viewing this panel does not read configuration.',
            ),
            const SizedBox(height: 12),
            if (!controller.supported)
              const Text(
                'Local inspection is available only on the verified Mac host with an existing configured interpreter.',
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed:
                      !controller.supported ||
                          controller.busy ||
                          controller.confirming ||
                          controller.cleanupUncertain
                      ? null
                      : () => _request(),
                  icon: const Icon(Icons.description_outlined),
                  label: const Text('Read declared remotes'),
                ),
                OutlinedButton(
                  onPressed:
                      !controller.supported ||
                          controller.busy ||
                          controller.confirming ||
                          controller.cleanupUncertain
                      ? null
                      : () => _request(linked: true),
                  child: const Text('Review linked-worktree remotes'),
                ),
                OutlinedButton(
                  onPressed:
                      controller.busy ||
                          controller.confirming ||
                          controller.cleanupUncertain
                      ? null
                      : () {
                          final root = widget.root;
                          final records = widget.records;
                          Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => PublicGitRefScreen(
                                root: root,
                                records: records,
                              ),
                            ),
                          );
                        },
                  child: const Text('Review a public GitHub branch'),
                ),
                if (controller.busy)
                  OutlinedButton(
                    onPressed: controller.stopping ? null : controller.cancel,
                    child: Text(
                      controller.stopping
                          ? 'Finishing cleanup…'
                          : 'Stop inspection',
                    ),
                  ),
              ],
            ),
            if (controller.busy)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
            if (controller.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(controller.error!),
              ),
            if (controller.observation case final value?) ...[
              const SizedBox(height: 12),
              if (controller.stale)
                const Text(
                  'Previous reading retained — it is not a current state check.',
                ),
              if (controller.readAt != null)
                Text('Read at ${controller.readAt!.toLocal()}'),
              if (value.requestDigest != null)
                const Text(
                  'Scope: reviewed linked-worktree common config only.',
                ),
              Text(_description(value)),
              for (final remote in value.remotes)
                SelectableText('${remote.name}: ${remote.displayIdentity}'),
            ],
          ],
        ),
      ),
    ),
  );
}

class _LinkedRemoteRootsDialog extends StatefulWidget {
  const _LinkedRemoteRootsDialog();
  @override
  State<_LinkedRemoteRootsDialog> createState() =>
      _LinkedRemoteRootsDialogState();
}

class _LinkedRemoteRootsDialogState extends State<_LinkedRemoteRootsDialog> {
  final privateRoot = TextEditingController(),
      commonRoot = TextEditingController();
  @override
  void dispose() {
    privateRoot.dispose();
    commonRoot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Review linked-worktree folders'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Enter both folders explicitly. This form reads no files. The next confirmation names all three folders and the common configuration scope before any inspection.',
          ),
          TextField(
            controller: privateRoot,
            decoration: const InputDecoration(
              labelText: 'Private metadata folder',
            ),
          ),
          TextField(
            controller: commonRoot,
            decoration: const InputDecoration(
              labelText: 'Common metadata folder',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () =>
            Navigator.pop(context, (privateRoot.text, commonRoot.text)),
        child: const Text('Review three folders'),
      ),
    ],
  );
}
