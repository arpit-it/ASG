// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/imported_advisory_history_controller.dart';
import 'advisory_plan_draft_screen.dart';

class ImportedAdvisoryHistoryScreen extends StatefulWidget {
  const ImportedAdvisoryHistoryScreen({super.key, required this.controller});
  final ImportedAdvisoryHistoryController controller;

  @override
  State<ImportedAdvisoryHistoryScreen> createState() => _HistoryState();
}

class _HistoryState extends State<ImportedAdvisoryHistoryScreen> {
  // Empty and failed refreshes can leave the same saved answer in place.
  Object _reloadToken = Object();

  void _retireReload() => _reloadToken = Object();

  VoidCallback? _reloadAction(ImportedAdvisoryHistoryController owner) {
    if (owner.loading || owner.isDisposed) return null;
    final token = _reloadToken;
    return () {
      if (!mounted ||
          !identical(owner, widget.controller) ||
          !identical(token, _reloadToken) ||
          owner.isDisposed ||
          owner.loading ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      unawaited(owner.load());
    };
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_retireReload);
    unawaited(widget.controller.load());
  }

  @override
  void didUpdateWidget(covariant ImportedAdvisoryHistoryScreen old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller.removeListener(_retireReload);
      old.controller.dispose();
      widget.controller.addListener(_retireReload);
      unawaited(widget.controller.load());
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_retireReload);
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saved advisory answer')),
    body: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller, saved = c.saved;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SelectableText('Folder: ${c.root}'),
            const Text(
              'Historical, unverified answer. Viewing this record does not read project source or contact a model.',
            ),
            if (c.error != null) Text(c.error!),
            if (c.loading) const Text('Loading saved advisory answer'),
            if (!c.loading && saved == null && c.error == null)
              const Text('No saved advisory answer for this folder.'),
            if (saved != null) ...[
              SelectableText('Question: ${saved.question}'),
              SelectableText(saved.answer),
              SelectableText(
                'Captured context SHA-256: ${saved.contextDigest}',
              ),
              SelectableText(
                'Requested model: ${saved.model} · server-reported model: ${saved.responseModel} · ${saved.outputTokens} output tokens',
              ),
              const Text(
                'Server-reported identity does not verify loaded weights. This saved answer is not a current-disk check or an approved plan.',
              ),
              if (c.inspection?.root == c.root)
                OutlinedButton(
                  onPressed: c.canReviewDraft
                      ? () {
                          if (!context.mounted ||
                              !identical(c, widget.controller) ||
                              !identical(saved, c.saved) ||
                              ModalRoute.of(context)?.isCurrent != true) {
                            return;
                          }
                          final draft = c.createPlanDraftReview();
                          if (draft == null) return;
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  AdvisoryPlanDraftScreen(controller: draft),
                            ),
                          );
                        }
                      : null,
                  child: const Text('Review as plan draft'),
                ),
            ],
            TextButton(
              onPressed: _reloadAction(c),
              child: const Text('Reload saved answer'),
            ),
          ],
        );
      },
    ),
  );
}
