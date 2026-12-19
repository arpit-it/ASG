// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

/// Collects a literal separately reviewed folder; performs no filesystem reads.
Future<String?> showImportedLinkedIndexRoot(BuildContext context) =>
    showDialog<String>(
      context: context,
      builder: (_) => const _MetadataRootDialog(),
    );

class _MetadataRootDialog extends StatefulWidget {
  const _MetadataRootDialog();
  @override
  State<_MetadataRootDialog> createState() => _MetadataRootDialogState();
}

class _MetadataRootDialogState extends State<_MetadataRootDialog> {
  final text = TextEditingController();
  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void _answer({required bool accepted}) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.pop(context, accepted ? text.text : null);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Review private index folder'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Enter the private metadata folder for this linked worktree. The next review names both folders before any markers or index bytes are read.',
          ),
          TextField(
            controller: text,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Private metadata folder',
              hintText: '/absolute/private/metadata',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => _answer(accepted: false),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => _answer(accepted: true),
        child: const Text('Review both folders'),
      ),
    ],
  );
}
