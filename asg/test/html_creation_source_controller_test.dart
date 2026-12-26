// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:io';

import 'package:asg/controllers/html_source_review_controller.dart';
import 'package:asg/controllers/html_reviewed_export_controller.dart';
import 'package:asg/controllers/html_reviewed_registration_controller.dart';
import 'package:asg/services/html/html_reviewed_project_store.dart';
import 'package:asg/controllers/project_wizard_controller.dart';
import 'package:asg/models/html/html_creation_draft.dart';
import 'package:asg/models/html/html_export_request.dart';
import 'package:asg/services/html/html_source_export_native.dart';
import 'package:asg/services/html/html_reviewed_source_check_native.dart';
import 'package:asg/models/html/html_reference_report.dart';
import 'package:asg/models/html/html_source_proposal.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/services/html/html_source_proposer.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'html_source_draft_test.dart' show Records;
import 'html_source_proposer_test.dart' show Provider;
import 'html_source_review_test.dart' show response;
import 'html_reviewed_registration_test.dart' show Checker;
import 'html_reviewed_export_flow_test.dart' show Exporter, Picker;
import 'html_planning_test.dart' as html;

HtmlReferenceReport report() =>
    HtmlReferenceReport(elements: 1, references: 0, findings: 0, messages: []);
HtmlCreationDraft idea([String text = 'A portfolio for local artists']) =>
    HtmlCreationDraft(idea: text, experience: 'Web', features: ['Gallery']);

Future<void> _waitForDispatch(Provider provider) async {
  if (provider.stream.hasListener) return;
  final started = Completer<void>();
  provider.stream.onListen = started.complete;
  await started.future.timeout(const Duration(seconds: 2));
}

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
    await _waitForDispatch(provider);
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
        await _waitForDispatch(provider);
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

  test('provider initialization failure keeps review recoverable without automatic retry', () async {
    final records = Records();
    var calls = 0;
    var unavailable = true;
    final provider = Provider();
    final c = HtmlSourceReviewController.creation(
      draft: idea(),
      records: records,
      proposer: HtmlSourceProposer(
        createProvider: (_) {
          calls++;
          if (unavailable) throw StateError('Runtime unavailable fixture');
          return provider;
        },
      ),
      inspectReferences: (_) async => report(),
    );
    addTearDown(c.dispose);
    await c.request('Create source');
    expect(calls, 1);
    expect(c.busy, isFalse);
    expect(c.proposal, isNull);
    expect(c.error, contains('local model settings'));
    expect(records.values, isEmpty);
    unavailable = false;
    final pending = c.request('Explicit retry');
    await _waitForDispatch(provider);
    expect(calls, 2);
    provider.stream.add(response());
    await provider.stream.close();
    await pending;
    expect(c.error, isNull);
    expect(c.proposal, isNotNull);
    expect(records.values, isEmpty);
  });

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
      await _waitForDispatch(provider);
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

  for (final change in ['idea', 'settings', 'dispose']) {
    test(
      'creation $change change revokes pending registration without writes',
      () async {
        final records = Records();
        final provider = Provider();
        final source = HtmlSourceReviewController.creation(
          draft: idea(),
          records: records,
          proposer: HtmlSourceProposer(createProvider: (_) => provider),
          inspectReferences: (_) async => report(),
        );
        addTearDown(() {
          if (!source.isDisposed) source.dispose();
        });
        final request = source.request('Create source');
        provider.stream.add(response());
        await provider.stream.close();
        await request;
        final proposal = source.proposal!;
        final gate = Completer<void>();
        final checker = Checker()..gate = gate;
        final registration = HtmlReviewedRegistrationController(
          proposal: proposal,
          directory: '/tmp/creation-registration-fixture',
          locallyEdited: false,
          authorizeSource: () => source.authorizeProposal(proposal),
          store: HtmlReviewedProjectStore(records),
          checker: checker,
        );
        addTearDown(registration.dispose);
        registration.editName('Local gallery');
        registration.prepareReview();
        expect(registration.review, isNotNull);
        final pending = registration.confirm(registration.review!);
        expect(checker.calls, 1);
        expect(records.values, isEmpty);
        if (change == 'idea') {
          source.changeCreationIdea('A different gallery');
        } else if (change == 'settings') {
          await ModelSettingsStore(records)
              .save(const LocalModelConfig(model: 'changed-fixture'));
        } else {
          source.dispose();
        }
        final before = Map<String, String>.of(records.values);
        gate.complete();
        await pending;
        expect(registration.registeredProject, isNull);
        expect(registration.error, isNotNull);
        expect(records.values, before);
        expect(source.lastCompletedSource, same(proposal));
      },
    );
  }

  test('edited creation source needs successful diagnostics before explicit registration', () async {
    final records = Records();
    final provider = Provider();
    var failInspection = false;
    final c = HtmlSourceReviewController.creation(
      draft: idea(),
      records: records,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
      inspectReferences: (_) async {
        if (failInspection) throw StateError('Inspection unavailable fixture');
        return report();
      },
    );
    addTearDown(c.dispose);
    final request = c.request('Initial source');
    provider.stream.add(response());
    await provider.stream.close();
    await request;
    final original = c.proposal!;
    final editedFiles = Map<String, String>.of(original.files)
      ..['styles.css'] = 'body { color: navy; }';
    failInspection = true;
    await c.revise(original, editedFiles);
    expect(c.proposal, isNull);
    expect(c.lastCompletedSource, same(original));
    expect(() => c.authorizeProposal(original), throwsStateError);
    expect(records.values, isEmpty);
    failInspection = false;
    await c.revise(original, editedFiles);
    final edited = c.proposal!;
    expect(c.locallyEdited, isTrue);
    expect(edited.files, editedFiles);
    expect(c.lastCompletedSource, same(edited));
    expect(() => c.authorizeProposal(original), throwsStateError);
    expect(records.values, isEmpty);
    final registration = HtmlReviewedRegistrationController(
      proposal: edited,
      directory: '/tmp/edited-creation-registration-fixture',
      locallyEdited: c.locallyEdited,
      authorizeSource: () => c.authorizeProposal(edited),
      store: HtmlReviewedProjectStore(records),
      checker: Checker(),
    );
    addTearDown(registration.dispose);
    registration.editName('Edited gallery');
    registration.prepareReview();
    expect(records.values, isEmpty);
    await registration.confirm(registration.review!);
    expect(registration.error, isNull);
    final saved = HtmlReviewedProjectStore(records)
        .resolve(registration.registeredProject!)!;
    expect(saved.proposal.files, editedFiles);
    expect(saved.locallyEdited, isTrue);
  });

  for (final failedDiagnostics in [false, true]) {
    test(
      'edited creation export requires fresh confirmation after diagnostics failure=$failedDiagnostics',
      () async {
        final records = Records();
        final provider = Provider();
        var failInspection = false;
        final source = HtmlSourceReviewController.creation(
          draft: idea(),
          records: records,
          proposer: HtmlSourceProposer(createProvider: (_) => provider),
          inspectReferences: (_) async {
            if (failInspection) {
              throw StateError('Inspection unavailable fixture');
            }
            return report();
          },
        );
        addTearDown(source.dispose);
        final pending = source.request('Create source');
        provider.stream.add(response());
        await provider.stream.close();
        await pending;
        final original = source.proposal!;
        final exporter = Exporter();
        final export = HtmlReviewedExportController(
          proposal: original,
          authorizeSource: () => source.authorizeProposal(original),
          exporter: exporter,
          picker: Picker(),
        );
        addTearDown(export.dispose);
        await export.pickParent();
        export.editFolder('gallery');
        export.prepareReview();
        final confirmation = export.review!;
        final edited = Map<String, String>.of(original.files)
          ..['styles.css'] = 'body { color: purple; }';
        failInspection = failedDiagnostics;
        await source.revise(original, edited);
        expect(source.proposal?.files, failedDiagnostics ? isNull : edited);
        await export.confirm(confirmation);
        expect(exporter.calls, 0);
        expect(export.destination, isNull);
        expect(export.error, isNotNull);
        expect(
          source.lastCompletedSource?.files,
          failedDiagnostics ? original.files : edited,
        );
        expect(records.values, isEmpty);
        if (failedDiagnostics) {
          failInspection = false;
          await source.revise(original, edited);
        }
        final current = source.proposal!;
        final fresh = HtmlReviewedExportController(
          proposal: current,
          authorizeSource: () => source.authorizeProposal(current),
          exporter: exporter,
          picker: Picker(),
        );
        addTearDown(fresh.dispose);
        await fresh.pickParent();
        fresh.editFolder('edited_gallery');
        fresh.prepareReview();
        expect(exporter.calls, 0);
        await fresh.confirm(fresh.review!);
        expect(exporter.calls, 1);
        expect(exporter.written?.proposal.files, edited);
        expect(fresh.destination, isNotNull);
        expect(records.values, isEmpty);
      },
    );
  }

  test('native creation export requires confirmation and registration refuses changed bytes', () async {
    final temporary = await Directory.systemTemp.createTemp(
      'asg_creation_export_',
    );
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final records = Records();
    final provider = Provider();
    final source = HtmlSourceReviewController.creation(
      draft: idea(),
      records: records,
      proposer: HtmlSourceProposer(createProvider: (_) => provider),
      inspectReferences: (_) async => report(),
    );
    addTearDown(source.dispose);
    final pending = source.request('Create source');
    provider.stream.add(response());
    await provider.stream.close();
    await pending;
    final proposal = source.proposal!;
    final request = HtmlReviewedExportRequest(
      proposal: proposal,
      parent: root.path,
      folderName: 'gallery',
    );
    final exporter = HtmlSourceExportNative();
    expect(root.listSync(), isEmpty);
    await expectLater(
      exporter.exportReviewed(
        request: request,
        confirmedRequest: null,
        authorizeWrite: () => source.authorizeProposal(proposal),
      ),
      throwsStateError,
    );
    expect(root.listSync(), isEmpty);
    final directory = await exporter.exportReviewed(
      request: request,
      confirmedRequest: request,
      authorizeWrite: () => source.authorizeProposal(proposal),
    );
    for (final file in proposal.files.entries) {
      expect(await File('$directory/${file.key}').readAsString(), file.value);
    }
    expect(Directory(directory).listSync().length, proposal.files.length);
    expect(records.values, isEmpty);
    final registration = HtmlReviewedRegistrationController(
      proposal: proposal,
      directory: directory,
      locallyEdited: false,
      authorizeSource: () => source.authorizeProposal(proposal),
      store: HtmlReviewedProjectStore(records),
      checker: NativeHtmlReviewedSourceChecker(),
    );
    addTearDown(registration.dispose);
    registration.editName('Native fixture gallery');
    registration.prepareReview();
    final confirmation = registration.review!;
    final stylesheet = File('$directory/styles.css');
    await stylesheet.writeAsString('body { color: red; }');
    await registration.confirm(confirmation);
    expect(registration.registeredProject, isNull);
    expect(registration.error, isNotNull);
    expect(records.values, isEmpty);
    expect(await stylesheet.readAsString(), 'body { color: red; }');
    await stylesheet.writeAsString(proposal.files['styles.css']!);
    registration.prepareReview();
    expect(registration.review, isNotNull);
    expect(records.values, isEmpty);
    await registration.confirm(registration.review!);
    expect(registration.error, isNull);
    final saved = HtmlReviewedProjectStore(records)
        .resolve(registration.registeredProject!)!;
    expect(saved.proposal.files, proposal.files);
    expect(saved.directory, directory);
    expect(saved.locallyEdited, isFalse);
  }, skip: !Platform.isMacOS);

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
      await _waitForDispatch(provider);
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
