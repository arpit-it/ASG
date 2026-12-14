// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../models/imported_workfile_read_journal.dart';

/// Historical metadata has no action that restores or replays a read.
class ImportedWorkfileReadHistory extends StatelessWidget {
  const ImportedWorkfileReadHistory({
    super.key,
    required this.journal,
    required this.error,
    required this.uncertainWrite,
    required this.reload,
  });
  final ImportedWorkfileReadJournal? journal;
  final String? error;
  final bool uncertainWrite;
  final VoidCallback reload;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('Previous file-comparison attempts — history only'),
    children: [
      const Text(
        'Writer-recorded metadata, not authenticated helper provenance. Reload reads this session snapshot; reopen the app to load saved database bytes. It restores no current result, consent or cleanup proof.',
      ),
      const Text(
        'Up to 32 recent settled attempts, 32 uncompleted attempts and one previous returned summary are retained. Older settled metadata is omitted. Fingerprints can correlate reads; storage is bounded per folder, not globally.',
      ),
      TextButton(
        onPressed: reload,
        child: const Text('Reload session history'),
      ),
      if (error != null) Text(error!),
      if (uncertainWrite)
        const Text(
          'An attempt write was not acknowledged. Session history cannot resolve that uncertainty; no current comparison was accepted from that write.',
        ),
      if (journal?.attempts.isEmpty ?? false)
        const Text('No recorded file-comparison attempts.'),
      for (final attempt
          in journal?.attempts.reversed ?? <ImportedWorkfileReadAttempt>[])
        ExpansionTile(
          title: Text('Comparison ${attempt.sequence} · ${attempt.state.name}'),
          subtitle: Text(
            '${attempt.linked ? 'Linked' : 'Direct'} · ${attempt.startedAt.toIso8601String()}',
          ),
          children: [
            if (attempt.state == ImportedWorkfileReadState.reserved)
              const Text(
                'Completion was not recorded; whether the helper started, finished or cleaned up cannot be determined from this history.',
              ),
            if (attempt.finishedAt != null)
              Text('Recorded finish: ${attempt.finishedAt!.toIso8601String()}'),
            SelectableText('Request SHA-256: ${attempt.requestDigest}'),
            SelectableText('Input fingerprint: ${attempt.inputDigest}'),
            SelectableText(
              'Original index request: ${attempt.indexRequestDigest}',
            ),
            SelectableText(
              'Original index observation: ${attempt.indexObservationDigest}',
            ),
            Text('Selected files: ${attempt.selectedCount}'),
            if (attempt.summary case final summary?) ...[
              Text(
                'Recorded return: ${summary.status.name} · ${summary.returnedFileCount} files',
              ),
              SelectableText(
                'Observation SHA-256: ${summary.observationDigest}',
              ),
              Text('Compared bytes: ${summary.aggregateBytes}'),
            ],
          ],
        ),
    ],
  );
}
