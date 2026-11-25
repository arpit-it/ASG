// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import '../../models/project.dart';
import '../../models/html/saved_reviewed_html.dart';
import '../record_storage.dart';
import '../studio_store.dart';
import 'html_project_store.dart';
import 'html_starter_store.dart';

class HtmlReviewedProjectStore {
  HtmlReviewedProjectStore(this.records);
  final RecordStorage records;
  static const prefix = SavedReviewedHtml.prefix;
  static String key(String projectId) => '$prefix$projectId';

  SavedReviewedHtml? resolve(StudioProject project) {
    final raw = records.getString(key(project.id));
    if (raw == null) return null;
    final projects = StudioStore(records).load();
    final canonical = projects.where((p) => p.id == project.id).single;
    if (projects.where((p) => p.location == project.location).length != 1) {
      throw StateError('Ambiguous reviewed project location.');
    }
    if (canonical.type != 'HTML' ||
        canonical.location != project.location ||
        jsonEncode(canonical.toJson()) != jsonEncode(project.toJson())) {
      throw StateError('Reviewed project identity changed.');
    }
    final saved = SavedReviewedHtml.decode(raw);
    if (saved.projectId != canonical.id ||
        saved.directory != canonical.location ||
        HtmlStarterStore(records)
            .load()
            .any((s) => s.directory == saved.directory)) {
      throw StateError(
        'Reviewed HTML metadata is missing, changed or ambiguous.',
      );
    }
    return saved;
  }

  Future<StudioProject> register(
    SavedReviewedHtml saved,
    String name, {
    required void Function() authorize,
  }) async {
    final storage = records;
    if (storage is! ConditionalRecordStorage) {
      throw UnsupportedError('Registration requires transactional storage.');
    }
    final title = name.trim();
    if (StudioProject.validateName(title) != null ||
        title.length > 120 ||
        title.runes.any((r) => r < 32 || r == 127)) {
      throw const FormatException('Invalid project name.');
    }
    final projectRaw = storage.getString(HtmlProjectStore.projectsKey);
    final starterRaw = storage.getString(HtmlStarterStore.key);
    final savedKey = key(saved.projectId);
    final before = storage.getString(savedKey);
    final projects = StudioStore(storage).load();
    if (projects.map((p) => p.id).toSet().length != projects.length ||
        before != null ||
        projects.any(
          (p) => p.id == saved.projectId || p.location == saved.directory,
        ) ||
        HtmlStarterStore(storage)
            .load()
            .any((s) => s.directory == saved.directory)) {
      throw StateError(
        'Destination or identity already registered; existing records retained.',
      );
    }
    final project = StudioProject(
      id: saved.projectId,
      name: title,
      description: 'Registered untrusted HTML source. Passive preview only.',
      type: 'HTML',
      platforms: const ['Web'],
      location: saved.directory,
    );
    final encoded = saved.encode();
    authorize();
    await storage.commitRecords(
      expected: {
        HtmlProjectStore.projectsKey: projectRaw,
        HtmlStarterStore.key: starterRaw,
        savedKey: before,
      },
      updates: {
        HtmlProjectStore.projectsKey: jsonEncode(
          [...projects, project].map((p) => p.toJson()).toList(),
        ),
        savedKey: encoded,
      },
      authorize: authorize,
    );
    // The intentional project-list write revokes the old source review. Verify
    // the new binding instead of asking that old review to authorize its own effect.
    if (resolve(project)?.encode() != encoded) {
      throw StateError('Registration changed after commit.');
    }
    return project;
  }
}
