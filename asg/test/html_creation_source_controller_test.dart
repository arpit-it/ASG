// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/controllers/project_wizard_controller.dart';
import 'package:asg/models/html/html_creation_draft.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/html/html_source_proposer.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_source_draft_test.dart' show Records;
import 'html_source_proposer_test.dart' show Provider;
import 'html_source_review_test.dart' show response;
import 'html_planning_test.dart' as html;

HtmlReferenceReport report() =>
    HtmlReferenceReport(elements: 1, references: 0, findings: 0, messages: []);
HtmlCreationDraft idea([String text = 'A portfolio for local artists']) =>
    HtmlCreationDraft(idea: text, experience: 'Web', features: ['Gallery']);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('typed wizard intent is transient and HTML remains planned', () {
    final c = ProjectWizardController();
    addTearDown(c.dispose);
    expect(c.htmlCreationDraft(), isNull);
    c.discover('A portfolio for local artists');
    c.selectType('HTML');
    final draft = c.htmlCreationDraft()!;
    expect(draft.idea, c.idea);
    expect(draft.features, c.features);
    expect(() => draft.features.add('extra'), throwsUnsupportedError);
    expect(c.review(), false);
    expect(c.create('Portfolio', 'Source'), isNull);
    expect(() => HtmlCreationDraft(idea: 'x' * 2001), throwsFormatException);
  });

  test(
    'opening, cancelling and draft actions make zero calls/writes',
    () async {
      final records = Records();
      var calls = 0;
      final c = HtmlSourceReviewController.creation(
        draft: idea(),
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return Provider();
          },
        ),
      );
      expect(c.project, isNull);
      expect(c.supportsSavedDrafts, false);
      expect(c.savedDraftAvailable, false);
      await c.saveDraft();
      await c.restoreDraft();
      c.stop();
      c.dispose();
      expect(calls, 0);
      expect(records.values, isEmpty);
    },
  );

  test('one explicit request uses current configured model and typed idea; export needs current identity', () async {
    final records = Records();
    await ModelSettingsStore(records)
        .save(const LocalModelConfig(model: 'fixture-current'));
    final before = Map.of(records.values);
    final provider = Provider()..completedResponseModel = 'fixture-current';
    var calls = 0;
    LocalModelConfig? used;
    final c = HtmlSourceReviewController.creation(
      draft: idea(),
      records: records,
      proposer: HtmlSourceProposer(
        createProvider: (config) {
          calls++;
          used = config;
          return provider;
        },
      ),
      inspectReferences: (_) async => report(),
    );
    addTearDown(c.dispose);
    final pending = c.request('Make it responsive');
    expect(calls, 1);
    expect(used?.model, 'fixture-current');
    expect(provider.prompt, contains('A portfolio for local artists'));
    expect(provider.prompt, contains('Gallery'));
    provider.stream.add(response());
    await provider.stream.close();
    await pending;
    final source = c.proposal!;
    c.authorizeProposal(source);
    expect(c.provenance?.model, 'fixture-current');
    expect(records.values, before);
    await c.saveDraft();
    expect(records.values, before);
    c.changeCreationDraft(idea('An entirely different website'));
    expect(c.proposal, isNull);
    expect(c.lastCompletedSource, same(source));
    expect(() => c.authorizeProposal(source), throwsStateError);
    c.changeCreationDraft(idea());
    expect(
      c.proposal,
      isNull,
      reason: 'returning to old intent does not restore consent',
    );
  });

  for (final changed in ['settings', 'idea', 'stop', 'dispose']) {
    test(
      '$changed during a replacement refuses late result and retains last source',
      () async {
        final records = Records();
        var provider = Provider();
        final c = HtmlSourceReviewController.creation(
          draft: idea(),
          records: records,
          proposer: HtmlSourceProposer(createProvider: (_) => provider),
          inspectReferences: (_) async => report(),
        );
        if (changed != 'dispose') addTearDown(c.dispose);
        var pending = c.request('Initial source');
        provider.stream.add(response());
        await provider.stream.close();
        await pending;
        final first = c.proposal!;
        provider = Provider();
        pending = c.request('Replacement');
        if (changed == 'settings') {
          await ModelSettingsStore(records)
              .save(const LocalModelConfig(model: 'changed-fixture'));
        }
        if (changed == 'idea') c.changeCreationDraft(idea('New gallery idea'));
        if (changed == 'stop') c.stop();
        if (changed == 'dispose') c.dispose();
        provider.stream.add(response());
        await provider.stream.close();
        await pending;
        expect(c.proposal, isNull);
        expect(c.lastCompletedSource, same(first));
        expect(() => c.authorizeProposal(first), throwsStateError);
        expect(
          records.values.keys.every(
            (key) => key == ModelSettingsStore.activeKey,
          ),
          true,
        );
      },
    );
  }

  for (final invalid in ['malformed', 'oversized', 'wrong model']) {
    test(
      '$invalid replacement retains completed source and does not write',
      () async {
        final records = Records();
        var provider = Provider();
        final c = HtmlSourceReviewController.creation(
          draft: idea(),
          records: records,
          proposer: HtmlSourceProposer(createProvider: (_) => provider),
          inspectReferences: (_) async => report(),
        );
        addTearDown(c.dispose);
        var pending = c.request('Initial source');
        provider.stream.add(response());
        await provider.stream.close();
        await pending;
        final first = c.proposal!;
        provider = Provider();
        if (invalid == 'wrong model') {
          provider.completedResponseModel = 'another-model';
        }
        pending = c.request('Replacement source');
        provider.stream.add(
          invalid == 'oversized'
              ? 'x' * (HtmlSourceProposal.maxResponse + 1)
              : invalid == 'malformed'
              ? '{bad JSON'
              : response(),
        );
        await provider.stream.close();
        await pending;
        expect(
          c.error,
          contains('Check the current idea and local model settings'),
        );
        expect(c.error, isNot(contains('project records')));
        expect(c.proposal?.files, first.files);
        expect(c.lastCompletedSource, same(first));
        expect(records.values, isEmpty);
        expect(() => c.authorizeProposal(first), throwsStateError);
      },
    );
  }

  test('settings change after success revokes export without losing retained bytes', () async {
    final records = Records();
    final provider = Provider();
    final c = HtmlSourceReviewController.creation(
      draft: idea(),
      records: records,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
      inspectReferences: (_) async => report(),
    );
    addTearDown(c.dispose);
    final pending = c.request('Initial source');
    provider.stream.add(response());
    await provider.stream.close();
    await pending;
    final first = c.proposal!;
    await ModelSettingsStore(records)
        .save(const LocalModelConfig(model: 'new-model'));
    expect(c.proposal, isNull);
    expect(c.lastCompletedSource, same(first));
    expect(() => c.authorizeProposal(first), throwsStateError);
    records.values.remove(ModelSettingsStore.activeKey);
    expect(
      c.proposal,
      isNull,
      reason: 'observed settings edits cannot revive old export consent',
    );
  });

  for (final invalid in ['😀' * 1500, '👩‍💻' * 500, '']) {
    test('raw over-budget or empty idea blocks old-context requests and preserves source', () async {
      final records = Records();
      var provider = Provider();
      var calls = 0;
      final c = HtmlSourceReviewController.creation(
        draft: idea(),
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
        inspectReferences: (_) async => report(),
      );
      addTearDown(c.dispose);
      var pending = c.request('Initial source');
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      final first = c.proposal!;
      provider = Provider();
      pending = c.request('Replacement that will finish late');
      c.changeCreationIdea(invalid);
      expect(c.error, isNotNull);
      expect(c.creationIdeaInput, invalid);
      expect(c.proposal, isNull);
      expect(c.lastCompletedSource, same(first));
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      await c.request('Must not reuse old valid context');
      expect(calls, 2);
      expect(c.proposal, isNull);
      expect(c.lastCompletedSource, same(first));
      c.changeCreationIdea(idea().idea);
      expect(c.error, isNull);
      expect(
        c.proposal,
        isNull,
        reason: 'correcting input does not revive earlier consent',
      );
      provider = Provider();
      pending = c.request('Explicit corrected request');
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      expect(calls, 3);
      expect(c.proposal, isNotNull);
      expect(() => c.authorizeProposal(first), throwsStateError);
      expect(records.values, isEmpty);
    });
  }

  test('registered source guard still refuses unregistered projects', () async {
    final records = Records();
    var calls = 0;
    final c = HtmlSourceReviewController(
      project: html.project,
      records: records,
      proposer: HtmlSourceProposer(
        createProvider: (_) {
          calls++;
          return Provider();
        },
      ),
    );
    addTearDown(c.dispose);
    await c.request('Create a site');
    expect(calls, 0);
    expect(c.error, isNotNull);
    expect(records.values, isEmpty);
  });

  test(
    'empty idea and combined oversized instructions refuse dispatch',
    () async {
      final records = Records();
      var calls = 0;
      final c = HtmlSourceReviewController.creation(
        draft: idea(''),
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return Provider();
          },
        ),
      );
      addTearDown(c.dispose);
      await c.request('Initial source');
      c.changeCreationDraft(idea());
      await c.request('x' * 7900);
      expect(calls, 0);
      expect(c.error, isNotNull);
    },
  );

  test(
    'combined instruction limit preserves source and permits corrected retry',
    () async {
      final records = Records();
      var provider = Provider();
      var calls = 0;
      final draft = idea('A gallery with "quoted" labels');
      final c = HtmlSourceReviewController.creation(
        draft: draft,
        records: records,
        proposer: HtmlSourceProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
        inspectReferences: (_) async => report(),
      );
      addTearDown(c.dispose);
      var pending = c.request('Initial source');
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      final first = c.proposal!;
      final capacity =
          8000 - '${draft.instruction}\nAdditional instructions: '.length;
      await c.request('x' * (capacity + 1));
      expect(calls, 1);
      expect(c.error, contains('together exceed 8000'));
      expect(c.proposal, same(first));
      expect(c.lastCompletedSource, same(first));
      provider = Provider();
      pending = c.request('x' * capacity);
      expect(calls, 2);
      provider.stream.add(response());
      await provider.stream.close();
      await pending;
      expect(c.error, isNull);
      expect(c.proposal, isNotNull);
      expect(records.values, isEmpty);
    },
  );

  test('idea changes while reference inspection is pending reject late diagnostics', () async {
    final records = Records();
    final provider = Provider();
    final inspection = Completer<HtmlReferenceReport>();
    final c = HtmlSourceReviewController.creation(
      draft: idea(),
      records: records,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
      inspectReferences: (_) => inspection.future,
    );
    addTearDown(c.dispose);
    final pending = c.request('Initial source');
    provider.stream.add(response());
    await provider.stream.close();
    await Future<void>.delayed(Duration.zero);
    c.changeCreationDraft(idea('Changed while inspecting'));
    inspection.complete(report());
    await pending;
    expect(c.proposal, isNull);
    expect(c.lastCompletedSource, isNull);
    expect(records.values, isEmpty);
  });
}
