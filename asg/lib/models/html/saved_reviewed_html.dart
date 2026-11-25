// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../structured_proposal_json.dart';
import 'html_source_proposal.dart';

/// An untrusted saved snapshot, never execution or browser approval.
class SavedReviewedHtml {
  SavedReviewedHtml({
    required this.projectId,
    required this.directory,
    required this.proposal,
    required this.locallyEdited,
  }) {
    final model = proposal.responseModel;
    if (model != null &&
        (model.trim().isEmpty ||
            model.length > 256 ||
            model.runes.any((r) => r < 32 || r == 127))) {
      throw const FormatException('Invalid reported source model.');
    }
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$').hasMatch(projectId) ||
        directory.length > 4096 ||
        !directory.startsWith('/') ||
        directory.contains('\\') ||
        directory.runes.any((r) => r < 32 || r == 127) ||
        directory
            .split('/')
            .skip(1)
            .any((p) => p.isEmpty || p == '.' || p == '..')) {
      throw const FormatException('Invalid reviewed HTML binding.');
    }
  }
  static const prefix = 'studio.reviewedHtmlProject.v1.';
  static const adapterId = 'asg-reviewed-html-passive-v1';
  static const runnerId = 'asg-reviewed-html-passive';
  static const runnerVersion = '1.0.0';
  final String projectId, directory;
  final HtmlSourceProposal proposal;
  final bool locallyEdited;

  String encode() {
    final raw = jsonEncode({
      'schemaVersion': 1,
      'adapterId': adapterId,
      'runnerId': runnerId,
      'runnerVersion': runnerVersion,
      'projectId': projectId,
      'directory': directory,
      'locallyEdited': locallyEdited,
      'proposal': {
        'summary': proposal.summary,
        'files': proposal.files,
        'responseModel': proposal.responseModel,
      },
    });
    if (utf8.encode(raw).length > 140000) {
      throw const FormatException('Saved source is too large.');
    }
    return raw;
  }

  factory SavedReviewedHtml.decode(String raw) {
    if (raw.length > 140000 || utf8.encode(raw).length > 140000) {
      throw const FormatException('Saved source is too large.');
    }
    rejectDuplicateJsonMembers(raw);
    final value = jsonDecode(raw);
    if (value is! Map ||
        value.length != 8 ||
        value['schemaVersion'] is! int ||
        value['schemaVersion'] != 1 ||
        value['adapterId'] != adapterId ||
        value['runnerId'] != runnerId ||
        value['runnerVersion'] != runnerVersion ||
        value['projectId'] is! String ||
        value['directory'] is! String ||
        value['locallyEdited'] is! bool) {
      throw const FormatException(
        'Unknown or damaged reviewed HTML registration.',
      );
    }
    final source = value['proposal'];
    if (source is! Map ||
        source.length != 3 ||
        !source.containsKey('responseModel')) {
      throw const FormatException('Invalid saved reviewed proposal.');
    }
    final model = source['responseModel'];
    if (model != null &&
        (model is! String ||
            model.trim().isEmpty ||
            model.length > 256 ||
            model.runes.any((r) => r < 32 || r == 127))) {
      throw const FormatException('Invalid reported source model.');
    }
    return SavedReviewedHtml(
      projectId: value['projectId'] as String,
      directory: value['directory'] as String,
      locallyEdited: value['locallyEdited'] as bool,
      proposal: HtmlSourceProposal.decode(
        jsonEncode({'summary': source['summary'], 'files': source['files']}),
        responseModel: model as String?,
      ),
    );
  }
}
