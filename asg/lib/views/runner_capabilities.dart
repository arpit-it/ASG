// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'package:flutter/material.dart';

import '../models/project_runner.dart';

/// Read-only description shared by creation and the starter workflow.
class RunnerCapabilities extends StatelessWidget {
  const RunnerCapabilities({
    super.key,
    required this.descriptor,
    this.description,
  });
  final ProjectRunnerDescriptor descriptor;
  final String? description;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('Runner capabilities'),
    subtitle: Text('${descriptor.id} v${descriptor.version}'),
    children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          description ??
              (descriptor.outputStack == 'HTML'
                  ? 'Adapter: ${descriptor.adapterId}. Fixed starter only. Availability '
                        'describes an action, not a passed check or verified browser. No '
                        'external compiler or package manager is used. A browser is needed '
                        'to view the preview; browser installation and version are not '
                        'verified here. Full HTML project synthesis and approved-task '
                        'integration remain planned.'
                  : 'Availability describes an action, not a passed check or a verified toolchain. '
                        'Review the runner-specific requirements before using an available action. '
                        'This panel does not grant approval to run code.'),
        ),
      ),
      for (final operation in RunnerOperation.values)
        ListTile(
          title: Text(switch (operation) {
            RunnerOperation.checkSources =>
              descriptor.outputStack == 'HTML'
                  ? 'Source identity'
                  : 'Source checks',
            RunnerOperation.resolveDependencies => 'Resolve dependencies',
            RunnerOperation.compile => 'Compile',
            RunnerOperation.test => 'Project tests',
            RunnerOperation.run =>
              descriptor.outputStack == 'HTML' ? 'Preview host' : 'Run',
            RunnerOperation.open =>
              descriptor.outputStack == 'HTML'
                  ? 'Browser launch'
                  : 'Open output',
            RunnerOperation.stop =>
              descriptor.outputStack == 'HTML' ? 'Preview cleanup' : 'Stop',
          }),
          subtitle: Text(
            '${switch (descriptor.capability(operation).availability) {
              RunnerAvailability.available => 'Available',
              RunnerAvailability.unavailableHost => 'Unavailable on this host',
              RunnerAvailability.notApplicable => 'Not applicable',
              RunnerAvailability.notImplemented => 'Not implemented',
            }}: ${descriptor.capability(operation).reason}',
          ),
        ),
    ],
  );
}
