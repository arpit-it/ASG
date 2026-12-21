// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'package:flutter/material.dart';

import '../controllers/imported_linked_commit_source_controller.dart';
import '../controllers/imported_linked_source_document_advisory_controller.dart';
import '../controllers/project_instruction_controller.dart';
import '../models/project_inspection.dart';
import '../services/record_storage.dart';
import '../services/runtime_setup_store.dart';
import 'project_instruction_panel.dart';
import 'imported_advisory_screen.dart';
import 'imported_plan_screen.dart';
import 'imported_joint_commit_proposal_screen.dart';
import '../controllers/imported_joint_commit_proposal_controller.dart';

class ImportedLinkedSourceDocumentAdvisoryScreen extends StatefulWidget {
  const ImportedLinkedSourceDocumentAdvisoryScreen({
    super.key,
    required this.source,
    required this.inspection,
    required this.records,
    this.controller,
  });
  final ImportedLinkedCommitSourceController source;
  final ProjectInspection inspection;
  final RecordStorage records;
  final ImportedLinkedSourceDocumentAdvisoryController? controller;
  @override
  State<ImportedLinkedSourceDocumentAdvisoryScreen> createState() =>
      _JointState();
}

class _JointState extends State<ImportedLinkedSourceDocumentAdvisoryScreen> {
  late ImportedLinkedSourceDocumentAdvisoryController controller;
  ImportedLinkedSourceDocumentAdvisoryController _create() {
    final supplied = widget.controller;
    if (widget.source.isDisposed ||
        widget.inspection.root != widget.source.root ||
        !identical(widget.source.store.records, widget.records) ||
        (supplied != null &&
            (!identical(supplied.source, widget.source) ||
                !identical(supplied.inspection, widget.inspection) ||
                supplied.isDisposed))) {
      throw StateError('Matching joint advisory owner is required.');
    }
    return supplied ??
        ImportedLinkedSourceDocumentAdvisoryController(
          source: widget.source,
          documents: ProjectInstructionController(
            root: widget.inspection.root,
            setupStore: RuntimeSetupStore(widget.records),
          ),
          inspection: widget.inspection,
        );
  }

  @override
  void initState() {
    super.initState();
    controller = _create();
  }

  @override
  void didUpdateWidget(
    covariant ImportedLinkedSourceDocumentAdvisoryScreen old,
  ) {
    super.didUpdateWidget(old);
    if (!identical(old.source, widget.source) ||
        !identical(old.records, widget.records) ||
        !identical(old.inspection, widget.inspection) ||
        !identical(old.controller, widget.controller)) {
      final prior = controller;
      controller = _create();
      if (!identical(prior, controller)) prior.dispose();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  bool _current(ImportedLinkedSourceDocumentAdvisoryController owner) =>
      mounted &&
      identical(controller, owner) &&
      !owner.isDisposed &&
      ModalRoute.of(context)?.isCurrent == true;

  VoidCallback? _entry(VoidCallback open) {
    final owner = controller;
    if (!owner.canPrepare) return null;
    return () {
      if (_current(owner)) open();
    };
  }

  void _review() {
    final owner = controller;
    final advisory = owner.prepareAdvisory();
    if (advisory == null) return;
    if (!_current(owner)) {
      advisory.dispose();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedAdvisoryScreen(controller: advisory),
      ),
    );
  }

  void _plan() {
    final owner = controller;
    final plan = owner.preparePlan();
    if (plan == null) return;
    if (!_current(owner)) {
      plan.dispose();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ImportedPlanScreen(
          controller: plan,
          onJointProposal: () {
            final comparison = ImportedJointCommitProposalController.fromPlan(
              plan,
            );
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    ImportedJointCommitProposalScreen(controller: comparison),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Review source with repository documents'),
    ),
    body: ListenableBuilder(
      listenable: controller,
      builder: (context, _) => SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Keep saved immutable source as historical context and separately read selected repository documents. Opening this screen does not read files or send a question. Repository text grants no permissions.',
              ),
              ProjectInstructionPanel(
                root: widget.inspection.root,
                records: widget.records,
                inspection: widget.inspection,
                controller: controller.documents,
              ),
              if (controller.error case final error?) Text(error),
              FilledButton(
                onPressed: _entry(_review),
                child: const Text('Review joint question context'),
              ),
              OutlinedButton(
                onPressed: _entry(_plan),
                child: const Text('Review joint change plan'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
