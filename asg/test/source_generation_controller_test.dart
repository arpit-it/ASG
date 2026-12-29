// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/models/generation_directory_failure.dart';
import 'package:asg/models/generation_preview_launch_failure.dart';

import 'package:asg/services/folder_picker.dart';

import 'board_mapped_build_plan_test.dart'
    show mappedBoard, boardContent, boardContract, sharedBoard, sharedContract;

import 'package:asg/models/requirements_board.dart';

import 'package:asg/models/build_plan.dart';

import 'package:asg/models/build_task.dart';

import 'package:asg/models/chat_message.dart';
import 'package:asg/services/generation_input.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/artifact_inspection.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/models/generation_toolchain.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/views/source_generation_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const project = StudioProject(
  id: 'p',
  name: 'App',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
const definition = AppDefinition(
  title: 'App',
  theme: 'green',
  elements: [
    AppElement(id: 'heading', kind: ElementKind.heading, label: 'Welcome'),
  ],
);
final generated = GeneratedProject(
  directory: '/generated',
  sdk: '/sdk',
  python: 'python3',
  sources: {
    ...GenerationInput(project, definition).fingerprints,
    'lib/main.dart':
        '0000000000000000000000000000000000000000000000000000000000000000',
  },
);

class FixtureHost implements GenerationHost, ArtifactInspector {
  Completer<ArtifactInspection>? inspectionGate;
  int inspections = 0;
  @override
  Future<ArtifactInspection> inspectArtifacts(GeneratedProject project) async {
    inspections++;
    return inspectionGate?.future ?? ArtifactInspection.matching;
  }

  Completer<GeneratedProject>? generationGate;
  Completer<Uri>? previewGate;
  Completer<void>? previewStopGate;
  bool failPreviewStop = false;
  int previewStops = 0;
  Future<void> Function()? afterResolve;
  Future<void> Function()? beforeGenerationWrite;
  int cancellations = 0;
  @override
  void cancelVerification() {
    cancellations++;
  }

  int writes = 0;
  bool failAfterResolveEvidence = false;
  bool throwAnalyze = false;
  Object? analyzeError;
  Future<void> Function()? afterFailureReport;
  Object? verificationError;
  final operations = <String>[];
  int generations = 0, verifications = 0;
  bool? lastResume;
  bool failVerification = false, disposed = false, server = false;
  @override
  bool supported = true;
  @override
  Future<GeneratedProject> generate({
    required StudioProject project,
    required AppDefinition definition,
    required String parent,
    required String name,
    required String sdk,
    required String python,
    void Function()? authorizeWrite,
  }) async {
    generations++;
    await beforeGenerationWrite?.call();
    authorizeWrite?.call();
    writes++;
    return generationGate == null ? generated : generationGate!.future;
  }

  @override
  Future<GeneratedProject> verify(
    GeneratedProject project,
    GenerationProgress progress, {
    bool resume = false,
  }) async {
    verifications++;
    lastResume = resume;
    await progress(
      project.copy(phase: SourceGenerationPhase.verifying, failedOperation: ''),
    );
    if (verificationError case final error?) throw error;
    if (failVerification) throw StateError('Missing interpreter');
    var current = project.copy(
      steps: resume ? project.steps : const [],
      failedOperation: '',
      checkpointVersion: 1,
    );
    for (final operation in [
      'resolve',
      'analyze',
      'test',
      'build',
    ].skip(current.steps.length)) {
      await progress(current.copy(phase: SourceGenerationPhase.verifying));
      operations.add(operation);
      if ((throwAnalyze || analyzeError != null) && operation == 'analyze') {
        final error = analyzeError ?? StateError('Interpreter unavailable');
        await progress(
          current.copy(
            phase: SourceGenerationPhase.failed,
            failedOperation: operation,
            error: 'Analyze could not complete. $error',
          ),
        );
        await afterFailureReport?.call();
        throw error;
      }
      current = current.copy(
        steps: [
          ...current.steps,
          GenerationStep(operation: operation, exitCode: 0, output: 'fixture'),
        ],
      );
      if (operation == 'resolve') await afterResolve?.call();
      await progress(current.copy(phase: SourceGenerationPhase.verifying));
      if (operation == 'resolve' && failAfterResolveEvidence) {
        throw StateError('Linked dependency metadata is not accepted.');
      }
    }
    final ready = current.copy(
      phase: SourceGenerationPhase.ready,
      outputs: {'index.html': '0' * 64, 'main.dart.js': '0' * 64},
    );
    await progress(ready);
    return ready;
  }

  @override
  Future<Uri> startPreview(GeneratedProject project) async {
    final uri = previewGate == null
        ? Uri.parse('http://127.0.0.1:1234/token/')
        : await previewGate!.future;
    server = true;
    return uri;
  }

  @override
  Future<void> openPreview(Uri uri) async {}
  @override
  Future<void> stopPreview() async {
    previewStops++;
    final gate = previewStopGate;
    if (gate != null) await gate.future;
    if (failPreviewStop) throw StateError('Stop unknown');
    server = false;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await stopPreview();
  }
}

class CancellationFailureHost extends FixtureHost {
  void Function()? onCancel;
  @override
  void cancelVerification() {
    super.cancelVerification();
    onCancel?.call();
    throw StateError('PRIVATE_CANCELLATION_SIGNAL');
  }
}

class BuildFolderPicker extends FolderPicker {
  Future<String?> Function() action = () async => '/selected';
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<String?> pick() {
    calls++;
    return action();
  }
}

class GenerationCleanupFailureHost extends FixtureHost {
  GenerationCleanupFailureHost(this.mode);
  final String mode;
  int cleanupRequests = 0;
  void Function()? onDispose;
  @override
  Future<void> dispose() {
    cleanupRequests++;
    onDispose?.call();
    if (mode == 'sync') throw StateError('PRIVATE disposal');
    if (mode == 'async') {
      return Future<void>.error(StateError('PRIVATE disposal'));
    }
    return super.dispose();
  }
}

class PreviewDispatchHost extends FixtureHost {
  Object? openError;
  int starts = 0, opens = 0;
  @override
  Future<Uri> startPreview(GeneratedProject project) {
    starts++;
    return super.startPreview(project);
  }

  @override
  Future<void> openPreview(Uri uri) async {
    opens++;
    if (openError case final error?) throw error;
  }
}

class PreviewDispatchController extends SourceGenerationController {
  PreviewDispatchController({
    required super.project,
    required super.definition,
    required super.store,
    required super.host,
  });
  void Function()? afterNotification;
  @override
  void update() {
    super.update();
    final action = afterNotification;
    afterNotification = null;
    action?.call();
  }
}

class ProgressDeliveryRecords implements RecordStorage {
  ProgressDeliveryRecords(
    this.source,
    this.mode, {
    this.targetPhase = 'verifying',
    this.targetSteps = 1,
  });
  final RecordStorage source;
  final String mode, targetPhase;
  final int targetSteps;
  bool triggered = false;
  String? attempted, before;
  int laterWrites = 0;
  Future<void> Function()? afterTargetSave;
  static const key = 'studio.generation.v1.p';
  @override
  String? getString(String name) {
    if (triggered && name == key) {
      if (mode == 'stale') return before;
      if (mode == 'unreadable') throw StateError('PRIVATE_PROGRESS_READ');
    }
    return source.getString(name);
  }

  @override
  Future<bool> setString(String name, String value) async {
    if (triggered && name == key) laterWrites++;
    if (!triggered && name == key) {
      final data = jsonDecode(value) as Map<String, dynamic>;
      if (data['phase'] == targetPhase &&
          (data['steps'] as List).length == targetSteps) {
        triggered = true;
        attempted = value;
        before = source.getString(name);
        if (mode == 'refused') return false;
        if (mode == 'throwBefore') throw StateError('PRIVATE_PROGRESS_REFUSED');
        final saved = await source.setString(name, value);
        await afterTargetSave?.call();
        if (mode != 'normal') throw StateError('PRIVATE_PROGRESS_DELIVERY');
        return saved;
      }
    }
    return source.setString(name, value);
  }
}

class ConditionalProgressRecords extends ProgressDeliveryRecords
    implements ConditionalRecordStorage {
  ConditionalProgressRecords(RecordStorage source, this.outcome)
    : super(source, 'normal', targetPhase: 'ready', targetSteps: 4);

  final String outcome;
  int corrections = 0;
  String? expectedReady;

  @override
  Future<void> commitRecords({
    required Map<String, String?> expected,
    required Map<String, String> updates,
    required void Function() authorize,
  }) async {
    corrections++;
    expectedReady = expected[ProgressDeliveryRecords.key];
    if (outcome == 'refused' ||
        source.getString(ProgressDeliveryRecords.key) != expectedReady) {
      throw StateError('PRIVATE_COMMIT_REFUSAL');
    }
    authorize();
    await source.setString(
      ProgressDeliveryRecords.key,
      updates[ProgressDeliveryRecords.key]!,
    );
    if (outcome == 'lost') throw StateError('PRIVATE_RESULT_LOST');
  }
}

void main() {
  late FixtureHost host;
  late SourceGenerationStore store;
  late SourceGenerationController c;
  Future<bool> generate(bool approved) => c.generate(
    parent: '/parent',
    name: 'new_app',
    sdk: '/sdk',
    python: 'python3',
    approved: approved,
  );
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    host = FixtureHost();
    store = SourceGenerationStore(
      PreferenceRecords(await SharedPreferences.getInstance()),
    );
    await StudioStore(store.records).save([project]);
    await ApplicationStore(store.records)
        .save(project.id, const ApplicationSnapshot(definition, [], 1));
    final plans = [
      ChatMessage(
        role: 'assistant',
        content:
            'Build the fixed Flutter starter.\n${BuildPlan.starterContract}',
        planContext: PlanApprovalStore(store.records).contextFor(project),
      ),
    ];
    await ConversationStore(store.records).save('p', plans);
    await PlanApprovalStore(store.records).save(project, plans, true);
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: host,
    );
  });
  tearDown(() {
    if (!c.isDisposed) c.dispose();
  });

  test('committed progress result survives lost save delivery without stale failure overwrite', () async {
    c.dispose();
    host = FixtureHost();
    final records = ProgressDeliveryRecords(store.records, 'lost');
    store = SourceGenerationStore(records);
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: host,
    );
    expect(await generate(true), isTrue);
    expect(records.attempted, isNotNull);
    expect(host.operations, ['resolve', 'analyze', 'test', 'build']);
    expect(store.load('p')!.steps, hasLength(4));
    expect(c.result!.steps, hasLength(4));
    expect(c.error, isNull);
  });

  for (final action in ['stop', 'withdraw', 'dispose']) {
    test('confirmed save delivery cannot override $action', () async {
      c.dispose();
      host = FixtureHost();
      final records = ProgressDeliveryRecords(store.records, 'lost');
      store = SourceGenerationStore(records);
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      records.afterTargetSave = () async {
        switch (action) {
          case 'stop':
            c.stopVerification();
          case 'withdraw':
            final messages = ConversationStore(records).load('p');
            await PlanApprovalStore(records).save(project, messages, false);
          case 'dispose':
            c.dispose();
        }
      };
      expect(await generate(true), isFalse);
      expect(host.operations, ['resolve']);
      expect(store.load('p')!.steps.single.operation, 'resolve');
      expect(c.progressSaveUnconfirmed, isFalse);
      if (action != 'dispose') {
        expect(store.load('p')!.phase, SourceGenerationPhase.failed);
        expect(
          c.error,
          contains(
            action == 'stop' ? 'stopped by user' : 'current Plan approval',
          ),
        );
      }
    });
  }

  for (final mode in ['stale', 'unreadable', 'refused', 'throwBefore']) {
    test(
      'unconfirmed observed-result save $mode preserves evidence without compensation',
      () async {
        c.dispose();
        host = FixtureHost();
        final records = ProgressDeliveryRecords(store.records, mode);
        store = SourceGenerationStore(records);
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: store,
          host: host,
        );
        expect(await generate(true), isFalse);
        expect(records.triggered, isTrue);
        expect(c.progressSaveUnconfirmed, isTrue);
        expect(c.available, isFalse);
        expect(c.result!.steps.single.operation, 'resolve');
        expect(c.result!.steps.single.exitCode, 0);
        expect(host.operations, ['resolve']);
        expect(records.laterWrites, 0);
        expect(c.error, contains('could not be confirmed'));
        expect(c.error, isNot(contains('PRIVATE')));
        expect(
          c.error,
          isNot(contains('previous durable history remains intact')),
        );
        final durable = records.source.getString(ProgressDeliveryRecords.key);
        expect(
          durable,
          mode == 'refused' || mode == 'throwBefore'
              ? records.before
              : records.attempted,
        );
        final operations = List.of(host.operations);
        expect(await c.verifyAgain(approved: true), isFalse);
        expect(await generate(true), isFalse);
        expect(host.operations, operations);
        expect(records.laterWrites, 0);
        expect(records.source.getString(ProgressDeliveryRecords.key), durable);
      },
    );
  }

  test(
    'confirmed Ready delivery preserves one terminal history entry',
    () async {
      c.dispose();
      host = FixtureHost();
      final records = ProgressDeliveryRecords(
        store.records,
        'lost',
        targetPhase: 'ready',
        targetSteps: 4,
      );
      store = SourceGenerationStore(records);
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(await generate(true), isTrue);
      expect(records.triggered, isTrue);
      expect(store.load('p')!.phase, SourceGenerationPhase.ready);
      expect(
        store
            .history('p')
            .where(
              (entry) => entry.project.phase == SourceGenerationPhase.ready,
            ),
        hasLength(1),
      );
      expect(c.result!.steps, hasLength(4));
      expect(c.error, isNull);
    },
  );

  test(
    'unconfirmed failure-outcome save does not claim old history intact',
    () async {
      c.dispose();
      host = FixtureHost()..failAfterResolveEvidence = true;
      final records = ProgressDeliveryRecords(
        store.records,
        'stale',
        targetPhase: 'failed',
        targetSteps: 1,
      );
      store = SourceGenerationStore(records);
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(await generate(true), isFalse);
      expect(records.triggered, isTrue);
      expect(
        records.source.getString(ProgressDeliveryRecords.key),
        records.attempted,
      );
      expect(c.progressSaveUnconfirmed, isTrue);
      expect(c.result!.steps.single.operation, 'resolve');
      expect(c.error, contains('could not be confirmed'));
      expect(
        c.error,
        isNot(contains('previous durable history remains intact')),
      );
      expect(records.laterWrites, 0);
      expect(host.operations, ['resolve']);
    },
  );

  testWidgets(
    'uncertain unreadable progress renders observation without reading saved history',
    (tester) async {
      c.dispose();
      host = FixtureHost();
      final records = ProgressDeliveryRecords(store.records, 'unreadable');
      store = SourceGenerationStore(records);
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(await generate(true), isFalse);
      await tester.pumpWidget(
        MaterialApp(home: SourceGenerationScreen(controller: c)),
      );
      await tester.pump();
      final guidance = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            (widget.data ?? '').contains(
              'Build progress save could not be confirmed',
            ),
      );
      await tester.scrollUntilVisible(
        guidance,
        300,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 30,
      );
      expect(guidance, findsOneWidget);
      expect(find.textContaining('PRIVATE_PROGRESS'), findsNothing);
      expect(tester.takeException(), isNull);
      expect(host.operations, ['resolve']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final mode in ['sync', 'async', 'reentry']) {
    test('working generation disposal isolates cleanup $mode', () async {
      c.dispose();
      final cleanupHost = GenerationCleanupFailureHost(mode);
      host = cleanupHost;
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      final before = store.records.getString(
        'studio.generation.v1.${project.id}',
      );
      var revokedAtCleanup = false;
      var notifications = 0;
      c.addListener(() => notifications++);
      cleanupHost.onDispose = () {
        revokedAtCleanup = c.isDisposed;
        if (mode == 'reentry') c.dispose();
      };
      expect(c.dispose, returnsNormally);
      expect(c.isDisposed, isTrue);
      expect(revokedAtCleanup, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(await generate(true), isFalse);
      c.update();
      c.dispose();
      expect(cleanupHost.cleanupRequests, 1);
      expect(host.generations, 0);
      expect(notifications, 0);
      expect(
        store.records.getString('studio.generation.v1.${project.id}'),
        before,
      );
    });
  }

  for (final unsettled in [false, true]) {
    test(
      'folder creation uncertainty stays private and preserves working output $unsettled',
      () async {
        expect(await generate(true), isTrue);
        final before = store.records.getString(
          'studio.generation.v1.${project.id}',
        );
        final working = c.result;
        final failure = GenerationDirectoryFailure(
          'PRIVATE directory diagnostic',
          unsettled: unsettled,
        );
        host.beforeGenerationWrite = () async => throw failure;
        expect(await generate(true), isFalse);
        expect(c.error, failure.guidance);
        expect(c.error, isNot(contains('PRIVATE')));
        expect(c.busy, isFalse);
        expect(c.result, same(working));
        expect(
          store.records.getString('studio.generation.v1.${project.id}'),
          before,
        );
      },
    );
  }

  test(
    'custom host without report stays uninspected despite supported flag',
    () async {
      expect(
        c.capabilities.operations.any((entry) => entry.implemented),
        isFalse,
      );
      expect(c.capabilities.host, 'Uninspected host');
    },
  );

  test('Build and Verify save missing SDK cache guidance', () async {
    host.verificationError = FlutterSdkCacheMissing();
    expect(await generate(true), isFalse);
    expect(c.error, contains(FlutterSdkCacheMissing.guidance));
    expect(
      store.load(project.id)?.error,
      contains(FlutterSdkCacheMissing.guidance),
    );

    expect(await c.verifyAgain(approved: true), isFalse);
    expect(host.verifications, 2);
    expect(c.error, contains(FlutterSdkCacheMissing.guidance));
    expect(
      store.load(project.id)?.error,
      contains(FlutterSdkCacheMissing.guidance),
    );
  });

  test(
    'Verify explains a missing launcher and keeps the working output',
    () async {
      expect(await generate(true), isTrue);
      final working = c.result!;
      host.verificationError = const MissingFlutterLauncher();
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(c.error, contains('missing bin/flutter'));
      expect(store.load(project.id)?.error, contains('missing bin/flutter'));
      expect(store.load(project.id)?.directory, working.directory);
      expect(host.generations, 1);
    },
  );

  test('Verify explains Python launch failure and retains output', () async {
    expect(await generate(true), isTrue);
    final working = c.result!;
    host.verificationError = const VerificationPythonUnavailable();

    expect(await c.verifyAgain(approved: true), isFalse);
    expect(c.error, contains('Restore it at the saved path'));
    final saved = store.load(project.id)!;
    expect(
      saved.error,
      contains('Could not start the selected Python executable'),
    );
    expect(saved.directory, working.directory);
    expect(host.generations, 1);
  });

  test('new preparation failure does not inherit previous Stop', () async {
    host.afterResolve = () async => c.stopVerification();
    expect(await generate(true), isFalse);
    expect(c.error, contains('stopped by user'));
    host.afterResolve = null;
    host.beforeGenerationWrite = () async {
      throw StateError('private-prompt token-secret /private/model');
    };
    expect(await generate(true), isFalse);
    expect(c.error, contains('Check'));
    expect(c.error, isNot(contains('stopped by user')));
    expect(c.error, isNot(contains('private-prompt')));
    host.beforeGenerationWrite = null;
    expect(await generate(true), isTrue);
  });

  test('execution exception is private, durable and retryable', () async {
    host.verificationError = StateError(
      'private-prompt token-secret /private/model',
    );
    expect(await generate(true), isFalse);
    expect(c.error, isNotNull);
    for (final marker in ['private-prompt', 'token-secret', '/private/model']) {
      expect(c.error, isNot(contains(marker)));
      expect(
        store.records.getString('studio.generation.v1.p'),
        isNot(contains(marker)),
      );
    }
    c.dispose();
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: host,
    );
    expect(c.result!.phase, SourceGenerationPhase.failed);
    expect(c.result!.error, contains('Check'));
    host.verificationError = null;
    expect(await c.verifyAgain(approved: true), isTrue);
    expect(c.error, isNull);
  });

  test(
    'corrupt execution preflight preserves output and preview privately',
    () async {
      expect(await generate(true), isTrue);
      await c.startPreview();
      final working = c.result;
      final preview = c.preview;
      final history = store.records.getString('studio.generation.v1.p');
      const key = 'studio.planApproval.v1.p';
      final approval = store.records.getString(key)!;
      await store.records.setString(
        key,
        'private-prompt token-secret /private/model',
      );
      expect(await c.verifyAgain(approved: true), isFalse);
      for (final marker in [
        'private-prompt',
        'token-secret',
        '/private/model',
      ]) {
        expect(c.error, isNot(contains(marker)));
      }
      expect(c.result, same(working));
      expect(c.preview, preview);
      expect(host.server, isTrue);
      expect(host.verifications, 1);
      expect(store.records.getString('studio.generation.v1.p'), history);
      await store.records.setString(key, approval);
      expect(await c.verifyAgain(approved: true), isTrue);
      expect(c.error, isNull);
    },
  );

  test('disposed late execution exception stays silent', () async {
    host.beforeGenerationWrite = () async {
      c.dispose();
      throw StateError('private-prompt token-secret /private/model');
    };
    var notifications = 0;
    c.addListener(() => notifications++);
    expect(await generate(true), isFalse);
    expect(c.error, isNull);
    expect(store.load('p'), isNull);
    expect(host.verifications, 0);
    expect(notifications, 1);
  });

  for (final key in ['studio.planApproval.v1.p', 'studio.chat.v1.p']) {
    test('Build plan status keeps corrupt $key private and recovers', () async {
      expect(await generate(true), isTrue);
      await c.startPreview();
      final working = c.result;
      final preview = c.preview;
      final history = store.records.getString('studio.generation.v1.p');
      final original = store.records.getString(key)!;
      const privateDetails = 'private-prompt token-secret /private/model';
      await store.records.setString(key, privateDetails);
      var notifications = 0;
      c.addListener(() => notifications++);
      for (var read = 0; read < 2; read++) {
        final status = c.planStatus;
        expect(status, contains('Build is locked'));
        for (final marker in [
          'private-prompt',
          'token-secret',
          '/private/model',
        ]) {
          expect(status, isNot(contains(marker)));
        }
        expect(status, contains('Plan'));
        expect(store.records.getString(key), privateDetails);
        expect(c.result, same(working));
        expect(c.preview, preview);
        expect(store.records.getString('studio.generation.v1.p'), history);
      }
      expect(notifications, 0);
      await store.records.setString(key, original);
      expect(c.planStatus, contains('Current saved plan approved'));
      expect(host.generations, 1);
      expect(host.verifications, 1);
      c.dispose();
      await store.records.setString(key, privateDetails);
      expect(c.planStatus, isNot(contains('private-prompt')));
      expect(notifications, 0);
    });
  }

  for (final failure in ['history', 'settings']) {
    test(
      'Build $failure initialization failure is private and recoverable',
      () async {
        expect(await generate(true), isTrue);
        final saved = store.records.getString('${store.prefix}p');
        final runtime = store.records.getString('studio.runtimeSetup.v1');
        const privateDetails = 'private-prompt token-secret /private/model';
        final failingStore = InitializationHistory(store.records);
        if (failure == 'settings') {
          await store.records.setString(
            'studio.runtimeSetup.v1',
            privateDetails,
          );
        } else {
          failingStore.fail = true;
        }
        c.dispose();
        host = FixtureHost();
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: failingStore,
          host: host,
        );
        expect(c.available, isFalse);
        expect(c.error, isNotNull);
        for (final marker in privateDetails.split(' ')) {
          expect(c.error, isNot(contains(marker)));
        }
        expect(c.error, contains('Reopen Build'));
        final error = c.error;
        final picker = BuildFolderPicker();
        expect(await generate(true), isFalse);
        expect(await c.verifyAgain(approved: true), isFalse);
        expect(await c.chooseDirectory(picker), isNull);
        expect(c.canRollback(store.history('p').first), isFalse);
        expect(c.createSourceReview(), isNull);
        expect(picker.calls, 0);
        expect(host.generations, 0);
        expect(host.verifications, 0);
        expect(c.error, error);
        expect(store.records.getString('${store.prefix}p'), saved);
        if (failure == 'settings') {
          expect(
            store.records.getString('studio.runtimeSetup.v1'),
            privateDetails,
          );
          await store.records.setString(
            'studio.runtimeSetup.v1',
            runtime ??
                jsonEncode({
                  'python': 'python3',
                  'modelPath': '',
                  'repository': '',
                  'downloadParent': '',
                  'revision': 'main',
                }),
          );
        }
        failingStore.fail = false;
        expect(await generate(true), isFalse);
        expect(c.error, error);
        c.dispose();
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: failingStore,
          host: FixtureHost(),
        );
        expect(c.available, isTrue);
        expect(c.error, isNull);
        expect(
          jsonEncode(c.result!.toJson()),
          jsonEncode(store.load('p')!.toJson()),
        );
        expect(store.records.getString('${store.prefix}p'), saved);
      },
    );
  }

  test('disposed destination request never dispatches the picker', () async {
    c.dispose();
    host = FixtureHost();
    final controller = PreviewDispatchController(
      project: project,
      definition: definition,
      store: store,
      host: host,
    );
    c = controller;
    expect(await generate(true), isTrue);
    final saved = store.records.getString('studio.generation.v1.p');
    final working = c.result;
    final picker = BuildFolderPicker();
    controller.afterNotification = c.dispose;
    expect(await c.chooseDirectory(picker), isNull);
    expect(picker.calls, 0);
    expect(c.busy, isFalse);
    expect(c.result, same(working));
    expect(store.records.getString('studio.generation.v1.p'), saved);
  });

  test(
    'Build picker failure is private and retry preserves generated history',
    () async {
      expect(await generate(true), isTrue);
      final result = c.result;
      final history = jsonEncode(
        c.buildHistory.map((e) => e.toJson()).toList(),
      );
      final picker = BuildFolderPicker()
        ..action = () async =>
            throw StateError('private-prompt token-secret /private/model');
      expect(await c.chooseDirectory(picker), isNull);
      expect(c.error, isNotNull);
      for (final marker in [
        'private-prompt',
        'token-secret',
        '/private/model',
      ]) {
        expect(c.error, isNot(contains(marker)));
      }
      expect(c.error, contains('Retry'));
      expect(c.result, same(result));
      expect(
        jsonEncode(c.buildHistory.map((e) => e.toJson()).toList()),
        history,
      );
      picker.action = () async => '/selected';
      expect(await c.chooseDirectory(picker), '/selected');
      expect(c.error, isNull);
      expect(c.result, same(result));
      picker.action = () async => null;
      expect(await c.chooseDirectory(picker), isNull);
      expect(c.error, isNull);
    },
  );

  test(
    'Build picker excludes overlap and suppresses disposed late failures',
    () async {
      final gate = Completer<String?>();
      final picker = BuildFolderPicker()..action = () => gate.future;
      var notifications = 0;
      c.addListener(() => notifications++);
      final pending = c.chooseDirectory(picker);
      expect(c.busy, isTrue);
      expect(await c.chooseDirectory(picker), isNull);
      expect(picker.calls, 1);
      c.dispose();
      final before = notifications;
      gate.completeError(
        StateError('private-prompt token-secret /private/model'),
      );
      expect(await pending, isNull);
      expect(c.error, isNull);
      expect(c.busy, isFalse);
      expect(notifications, before);
    },
  );

  test('artifact inspection is read-only, excludes overlap and ignores disposed results', () async {
    expect(await generate(true), isTrue);
    final entry = c.buildHistory.single;
    final stored = store.records.getString('studio.generation.v1.p');
    await c.startPreview();
    final preview = c.preview;
    host.inspectionGate = Completer<ArtifactInspection>();
    final inspecting = c.inspectArtifacts(entry);
    expect(c.busy, isTrue);
    await c.inspectArtifacts(entry);
    expect(host.inspections, 1);
    expect(await generate(true), isFalse);
    host.inspectionGate!.complete(ArtifactInspection.stale);
    await inspecting;
    expect(c.artifactInspection(entry), ArtifactInspection.stale);
    expect(c.preview, preview);
    expect(store.records.getString('studio.generation.v1.p'), stored);
    host.inspectionGate = Completer<ArtifactInspection>();
    final delayed = c.inspectArtifacts(entry);
    c.dispose();
    host.inspectionGate!.complete(ArtifactInspection.matching);
    await delayed;
    expect(c.artifactInspection(entry), ArtifactInspection.stale);
  });

  Future<void> savedCheckpoint({int version = 1, String pending = ''}) async {
    final approval = PlanApprovalStore(store.records)
        .requireCurrentApproval(project);
    await store.save(
      'p',
      generated.copy(
        phase: SourceGenerationPhase.verifying,
        checkpointVersion: version,
        pendingOperation: pending,
        approval: approval,
        tasks: BuildTask.starter,
        steps: const [
          GenerationStep(operation: 'resolve', exitCode: 0, output: 'saved'),
        ],
      ),
    );
    c.dispose();
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: host,
    );
  }

  test(
    'resume reopens successful evidence and requires separate consent',
    () async {
      await savedCheckpoint();
      expect(await c.verifyAgain(approved: false, resume: true), isFalse);
      expect(host.verifications, 0);
      expect(await c.verifyAgain(approved: true, resume: true), isTrue);
      expect(host.lastResume, isTrue);
      expect(host.operations, ['analyze', 'test', 'build']);
      expect(store.load('p')!.steps.first.output, 'saved');
      expect(await c.verifyAgain(approved: true, resume: true), isFalse);
      expect(host.verifications, 1);
    },
  );

  test('resume rejects legacy, uncertain, changed toolchain and stale approval before host work', () async {
    await savedCheckpoint(version: 0);
    expect(await c.verifyAgain(approved: true, resume: true), isFalse);
    await savedCheckpoint(pending: 'analyze');
    expect(await c.verifyAgain(approved: true, resume: true), isFalse);
    await savedCheckpoint();
    expect(
      await c.verifyAgain(approved: true, resume: true, sdk: '/different'),
      isFalse,
    );
    final plans = ConversationStore(store.records).load('p');
    await PlanApprovalStore(store.records).save(project, plans, false);
    expect(await c.verifyAgain(approved: true, resume: true), isFalse);
    expect(host.verifications, 0);
    expect(store.load('p')!.steps.single.output, 'saved');
  });

  testWidgets(
    'reopened checkpoint offers explicit resume with retained results',
    (tester) async {
      await savedCheckpoint();
      await tester.pumpWidget(
        MaterialApp(home: SourceGenerationScreen(controller: c)),
      );
      final resume = find.widgetWithText(
        OutlinedButton,
        'Resume remaining checks',
      );
      await tester.scrollUntilVisible(
        resume,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<OutlinedButton>(resume).onPressed, isNull);
      final consent = find.byType(CheckboxListTile);
      await tester.scrollUntilVisible(
        consent,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(consent);
      await tester.pump();
      await tester.scrollUntilVisible(
        resume,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(resume);
      await tester.pumpAndSettle();
      expect(host.lastResume, isTrue);
      expect(host.operations, ['analyze', 'test', 'build']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reopened uncertain dispatch explains retry without host effects',
    (tester) async {
      c.dispose();
      await store.save(
        'p',
        generated.copy(
          phase: SourceGenerationPhase.failed,
          pendingOperation: 'resolve',
          failedOperation: 'resolve',
          error: 'Runner outcome unknown',
        ),
      );
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(c.result!.pendingOperation, 'resolve');
      await tester.pumpWidget(
        MaterialApp(home: SourceGenerationScreen(controller: c)),
      );
      final marker = find.byKey(const ValueKey('pendingOperationCheckpoint'));
      await tester.scrollUntilVisible(
        marker,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(marker, findsOneWidget);
      expect(find.textContaining('Retry restarts all checks'), findsOneWidget);
      expect(host.verifications, 0);
      expect(host.writes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('Stop retains completed evidence, blocks downstream and allows explicit retry', () async {
    final reached = Completer<void>(), release = Completer<void>();
    host.afterResolve = () async {
      reached.complete();
      await release.future;
    };
    final running = generate(true);
    await reached.future;
    c.stopVerification();
    c.stopVerification();
    expect(c.stopRequested, isTrue);
    expect(c.busy, isTrue);
    expect(host.cancellations, 1);
    release.complete();
    expect(await running, isFalse);
    expect(host.operations, ['resolve']);
    expect(store.load('p')!.phase, SourceGenerationPhase.failed);
    expect(store.load('p')!.steps.single.operation, 'resolve');
    expect(store.load('p')!.error, contains('stopped by user'));
    expect(c.busy, isFalse);
    host.afterResolve = null;
    expect(await c.verifyAgain(approved: true), isTrue);
    expect(c.stopRequested, isFalse);
  });

  test(
    'Stop contains cancellation errors and immediately notifies pending state',
    () async {
      c.dispose();
      host = CancellationFailureHost();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      final entered = Completer<void>(), release = Completer<void>();
      host.afterResolve = () async {
        entered.complete();
        await release.future;
      };
      final running = generate(true);
      await entered.future;
      var notified = false;
      c.addListener(() {
        if (c.stopRequested && c.busy) notified = true;
      });
      try {
        expect(c.stopVerification, returnsNormally);
        expect(notified, isTrue);
        expect(c.stopRequested, isTrue);
        expect(c.busy, isTrue);
        expect(c.error, contains('cancellation could not be signalled'));
        expect(c.error, isNot(contains('PRIVATE')));
        c.stopVerification();
        expect(host.cancellations, 1);
      } finally {
        release.complete();
        expect(await running, isFalse);
      }
      expect(c.busy, isFalse);
      expect(host.operations, ['resolve']);
      expect(store.load('p')!.steps.single.operation, 'resolve');
      expect(store.load('p')!.error, contains('stopped by user'));
      expect(c.error, isNot(contains('PRIVATE')));
    },
  );

  test(
    'Stop cancellation closing Build does not publish a late error',
    () async {
      c.dispose();
      final failingHost = CancellationFailureHost();
      host = failingHost;
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      final reached = Completer<void>(), release = Completer<void>();
      host.afterResolve = () async {
        reached.complete();
        await release.future;
      };
      final running = generate(true);
      await reached.future;
      failingHost.onCancel = c.dispose;
      final priorError = c.error;
      expect(c.stopVerification, returnsNormally);
      expect(c.isDisposed, isTrue);
      expect(c.error, priorError);
      expect(host.cancellations, 1);
      c.stopVerification();
      expect(host.cancellations, 1);
      release.complete();
      expect(await running, isFalse);
      expect(host.operations, ['resolve']);
      expect(c.error, priorError);
    },
  );

  test(
    'Stop during final durable Ready write cannot publish success',
    () async {
      c.dispose();
      host = FixtureHost();
      final gated = StopDuringReadyStore(store.records);
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: gated,
        host: host,
      );
      gated.onReady = c.stopVerification;
      c.stopVerification();
      expect(host.cancellations, 0);
      expect(await generate(true), isFalse);
      expect(store.load('p')!.phase, SourceGenerationPhase.failed);
      expect(store.load('p')!.steps.length, 4);
      expect(store.load('p')!.error, contains('stopped by user'));
      expect(
        store.history('p').single.project.phase,
        SourceGenerationPhase.failed,
      );
      expect(c.preview, isNull);
    },
  );

  for (final action in ['stop', 'withdraw']) {
    for (final mode in ['normal', 'lost']) {
      test(
        'final Ready save: $action during $mode delivery preserves only earlier success',
        () async {
          expect(await generate(true), isTrue);
          final earlier = store.history('p').single;
          c.dispose();
          final records = ProgressDeliveryRecords(
            store.records,
            mode,
            targetPhase: 'ready',
            targetSteps: 4,
          );
          store = SourceGenerationStore(records);
          host = FixtureHost();
          c = SourceGenerationController(
            project: project,
            definition: definition,
            store: store,
            host: host,
          );
          records.afterTargetSave = () async {
            if (action == 'stop') {
              c.stopVerification();
            } else {
              final plans = ConversationStore(records).load('p');
              await PlanApprovalStore(records).save(project, plans, false);
            }
          };
          var announcedReady = false;
          c.addListener(() {
            if (records.triggered &&
                c.result?.phase == SourceGenerationPhase.ready) {
              announcedReady = true;
            }
          });
          expect(await c.verifyAgain(approved: true), isFalse);
          expect(records.triggered, isTrue);
          expect(c.progressSaveUnconfirmed, isFalse);
          final reopened = SourceGenerationStore(records.source);
          final history = reopened.history('p');
          expect(history.map((entry) => entry.project.phase), [
            SourceGenerationPhase.ready,
            SourceGenerationPhase.failed,
          ]);
          expect(history.first.toJson(), earlier.toJson());
          final failure = reopened.load('p')!;
          expect(history.last.project.toJson(), failure.toJson());
          expect(failure.steps, hasLength(4));
          expect(
            failure.error,
            contains(
              action == 'stop' ? 'stopped by user' : 'current Plan approval',
            ),
          );
          expect(c.canRollback(history.first), isTrue);
          expect(c.canRollback(history.last), isFalse);
          expect(announcedReady, isFalse);
          expect(records.laterWrites, 1);
        },
      );
    }
  }

  for (final outcome in ['lost', 'refused', 'superseded', 'dispose']) {
    test('final Ready correction respects $outcome', () async {
      c.dispose();
      final records = ConditionalProgressRecords(store.records, outcome);
      host = FixtureHost();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: SourceGenerationStore(records),
        host: host,
      );
      records.afterTargetSave = () async {
        c.stopVerification();
        if (outcome == 'dispose') c.dispose();
        if (outcome == 'superseded') {
          await store.save('p', generated);
        }
      };
      expect(await generate(true), isFalse);
      expect(records.corrections, 1);
      expect(records.expectedReady, records.attempted);
      expect(records.laterWrites, 0);
      if (outcome == 'lost' || outcome == 'dispose') {
        final saved = store.history('p').single.project;
        expect(saved.phase, SourceGenerationPhase.failed);
        expect(saved.steps, hasLength(4));
        expect(saved.error, contains('stopped by user'));
      } else {
        expect(c.progressSaveUnconfirmed, isTrue);
        expect(c.available, isFalse);
        expect(c.result!.phase, isNot(SourceGenerationPhase.ready));
        expect(c.error, isNot(contains('PRIVATE')));
        if (outcome == 'superseded') {
          expect(store.load('p')!.toJson(), generated.toJson());
        } else {
          expect(
            records.source.getString(ProgressDeliveryRecords.key),
            records.attempted,
          );
        }
      }
    });
  }

  test('unconfirmed final save after Stop keeps evidence without announcing Ready or rewriting', () async {
    c.dispose();
    final records = ProgressDeliveryRecords(
      store.records,
      'unreadable',
      targetPhase: 'ready',
      targetSteps: 4,
    );
    host = FixtureHost();
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: SourceGenerationStore(records),
      host: host,
    );
    records.afterTargetSave = () async {
      c.stopVerification();
    };
    expect(await generate(true), isFalse);
    expect(c.progressSaveUnconfirmed, isTrue);
    expect(c.result!.phase, isNot(SourceGenerationPhase.ready));
    expect(c.result!.steps, hasLength(4));
    expect(c.available, isFalse);
    expect(records.laterWrites, 0);
    expect(
      records.source.getString(ProgressDeliveryRecords.key),
      records.attempted,
    );
  });

  for (final signalFailure in [false, true]) {
    testWidgets(
      'Stop button disables while waiting for verification to stop signalFailure=$signalFailure',
      (tester) async {
        if (signalFailure) {
          c.dispose();
          host = CancellationFailureHost();
          c = SourceGenerationController(
            project: project,
            definition: definition,
            store: store,
            host: host,
          );
        }
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
        final reached = Completer<void>(), release = Completer<void>();
        host.afterResolve = () async {
          reached.complete();
          await release.future;
        };
        await tester.pumpWidget(
          MaterialApp(home: SourceGenerationScreen(controller: c)),
        );
        final running = generate(true);
        await tester.pump();
        await tester.runAsync(() => reached.future);
        await tester.pump();
        final stop = find.text('Stop verification');
        await tester.scrollUntilVisible(
          stop,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(stop);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Stopping verification…'), findsOneWidget);
        if (signalFailure) {
          expect(c.error, contains('cancellation could not be signalled'));
          expect(c.error, isNot(contains('PRIVATE')));
        }
        expect(host.cancellations, 1);
        release.complete();
        await tester.pumpAndSettle();
        expect(await running, isFalse);
        expect(find.text('Stopping verification…'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final variant in [0, 1, 2, 3]) {
    final manuallyDone = variant.isOdd;
    final shared = variant >= 2;
    test(
      'board provenance persists and changed board refuses retry before host effects done=$manuallyDone shared=$shared',
      () async {
        final boards = RequirementsStore(store.records);
        await boards.save(
          project.id,
          boards.load(project.id),
          shared
              ? sharedBoard(done: manuallyDone)
              : mappedBoard(done: manuallyDone),
        );
        // This fixture runs canonical order; approve the equivalent graph in that order.
        final contract = shared ? sharedContract() : boardContract();
        final tasks = (contract['tasks'] as List).cast<Map>();
        contract['tasks'] = [tasks[0], tasks[2], tasks[1], tasks[3]];
        final plans = [
          ChatMessage(
            role: 'assistant',
            content: boardContent(contract),
            planContext: PlanApprovalStore(store.records).contextFor(project),
          ),
        ];
        await ConversationStore(store.records).save(project.id, plans);
        await PlanApprovalStore(store.records).save(project, plans, true);
        expect(
          c.planStatus,
          contains('board task: ${shared ? 'Tstarter' : 'Tbuild'}'),
        );
        expect(await generate(true), isTrue);
        expect(store.load(project.id)!.tasks!.map((t) => t.boardTaskId), [
          if (shared)
            ...List.filled(4, 'Tstarter')
          else ...[
            'Tresolve',
            'Tanalyze',
            'Ttest',
            'Tbuild',
          ],
        ]);
        expect(
          boards
              .load(project.id)
              .tasks
              .every((t) => (t.status == TaskStatus.done) == manuallyDone),
          isTrue,
        );
        c.dispose();
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: store,
          host: host,
        );
        expect(
          c.result!.tasks!.last.boardTaskId,
          shared ? 'Tstarter' : 'Tbuild',
        );
        expect(await c.verifyAgain(approved: true), isTrue);
        final verifications = host.verifications;
        host.server = true;
        final original = boards.load(project.id);
        await boards.save(
          project.id,
          original,
          RequirementsBoard(requirements: original.requirements),
        );
        final durable = store.records.getString('studio.generation.v1.p');
        expect(await c.verifyAgain(approved: true), isFalse);
        expect(host.verifications, verifications);
        expect(host.server, isTrue);
        expect(store.records.getString('studio.generation.v1.p'), durable);
        expect(await generate(true), isFalse);
        expect(host.generations, 1);
        final invalidPlans = [
          ChatMessage(
            role: 'assistant',
            content: boardContent(contract),
            planContext: PlanApprovalStore(store.records).contextFor(project),
          ),
        ];
        await ConversationStore(store.records).save(project.id, invalidPlans);
        await PlanApprovalStore(store.records)
            .save(project, invalidPlans, true);
        expect(await generate(true), isFalse);
        expect(host.generations, 1);
        expect(host.server, isTrue);
        expect(store.records.getString('studio.generation.v1.p'), durable);
      },
    );
  }

  test(
    'runner exception saves one private failure and reopens blocked',
    () async {
      host.analyzeError = StateError('PRIVATE_RUNNER_DIAGNOSTIC');
      expect(await generate(true), isFalse);
      expect(store.history('p').single.project.toJson(), c.result!.toJson());
      expect(
        store.records.getString(ProgressDeliveryRecords.key),
        isNot(contains('PRIVATE_RUNNER_DIAGNOSTIC')),
      );
      expect(c.result!.failedOperation, 'analyze');
      expect(c.result!.steps.length, 1);
      c.dispose();
      host = FixtureHost();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(
        c.result!.taskStatus(c.result!.tasks![1], active: false),
        BuildTaskStatus.failed,
      );
      expect(
        c.result!.taskStatus(c.result!.tasks![2], active: false),
        BuildTaskStatus.blocked,
      );
      expect(await c.verifyAgain(approved: true), isTrue);
      expect(store.load(project.id)!.failedOperation, isEmpty);
    },
  );

  test(
    'identical failed retries retain each attempt and the earlier success',
    () async {
      expect(await generate(true), isTrue);
      final success = store.history('p').single;
      host.analyzeError = const VerificationPythonUnavailable();
      for (var attempt = 1; attempt <= 2; attempt++) {
        expect(await c.verifyAgain(approved: true), isFalse);
        final history = store.history('p');
        expect(history, hasLength(attempt + 1));
        expect(history.first.toJson(), success.toJson());
        expect(c.canRollback(history.first), isTrue);
        final failure = history.last.project;
        expect(failure.toJson(), history[1].project.toJson());
        expect(failure.error, contains('Restore it at the saved path'));
        expect(failure.failedOperation, 'analyze');
        expect(failure.steps.single.operation, 'resolve');
      }
    },
  );

  for (final superseded in [false, true]) {
    test(
      'closing after a reported operation preserves the attempt superseded=$superseded',
      () async {
        c.dispose();
        final records = ConditionalProgressRecords(store.records, 'lost');
        host = FixtureHost()
          ..analyzeError = const VerificationPythonUnavailable();
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: SourceGenerationStore(records),
          host: host,
        );
        host.afterFailureReport = () async {
          c.dispose();
          if (superseded) await store.save('p', generated);
        };
        expect(await generate(true), isFalse);
        final saved = store.load('p')!;
        expect(c.error, isNull);
        expect(records.corrections, 1);
        if (superseded) {
          expect(saved.toJson(), generated.toJson());
          expect(store.history('p'), isEmpty);
        } else {
          expect(store.history('p').single.project.toJson(), saved.toJson());
          expect(saved.failedOperation, 'analyze');
          expect(saved.error, contains('Restore it at the saved path'));
        }
      },
    );
  }

  for (final action in ['stop', 'withdraw', 'stale', 'dispose']) {
    test(
      'reported failure delivery preserves one attempt during $action',
      () async {
        c.dispose();
        final records = ProgressDeliveryRecords(
          store.records,
          action == 'stale' ? 'stale' : 'lost',
          targetPhase: 'failed',
        );
        host = FixtureHost()..throwAnalyze = true;
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: SourceGenerationStore(records),
          host: host,
        );
        records.afterTargetSave = () async {
          switch (action) {
            case 'stop':
              c.stopVerification();
            case 'withdraw':
              final messages = ConversationStore(records).load('p');
              await PlanApprovalStore(records).save(project, messages, false);
            case 'dispose':
              c.dispose();
          }
        };
        expect(await generate(true), isFalse);
        expect(records.triggered, isTrue);
        expect(records.laterWrites, 0);
        final saved = store.history('p').single.project;
        expect(saved.phase, SourceGenerationPhase.failed);
        expect(saved.failedOperation, 'analyze');
        expect(saved.steps.single.output, 'fixture');
        expect(host.operations, ['resolve', 'analyze']);
        expect(c.progressSaveUnconfirmed, action == 'stale');
        if (action == 'stale') {
          expect(c.available, isFalse);
          expect(await c.verifyAgain(approved: true), isFalse);
          expect(host.verifications, 1);
        }
      },
    );
  }

  for (final change in ['withdraw', 'prototype', 'dispose']) {
    test('generation write guard rejects $change after preparation', () async {
      expect(await generate(true), isTrue);
      final previous = store.records.getString('studio.generation.v1.p');
      expect(previous, isNotNull);
      final writes = host.writes;
      final verifications = host.verifications;
      host.beforeGenerationWrite = () async {
        if (change == 'withdraw') {
          await PlanApprovalStore(store.records)
              .save(project, ConversationStore(store.records).load('p'), false);
        } else if (change == 'prototype') {
          await ApplicationStore(store.records)
              .save('p', const ApplicationSnapshot(definition, [], 2));
        } else {
          c.dispose();
        }
      };
      expect(await generate(true), isFalse);
      expect(host.writes, writes);
      expect(host.verifications, verifications);
      expect(store.records.getString('studio.generation.v1.p'), previous);
      if (change != 'dispose') expect(c.error, contains('preserved'));
    });
  }

  test(
    'changed prototype and stale Build inputs preserve preview and history',
    () async {
      expect(await generate(true), isTrue);
      await c.startPreview();
      final preview = c.preview;
      final history = store.records.getString('studio.generation.v1.p');
      final before = host.generations;
      final verifications = host.verifications;
      const changed = AppDefinition(
        title: 'Changed',
        theme: 'pink',
        elements: [
          AppElement(
            id: 'heading',
            kind: ElementKind.heading,
            label: 'Changed',
          ),
        ],
      );
      await ApplicationStore(store.records)
          .save(project.id, const ApplicationSnapshot(changed, [], 2));
      expect(await generate(true), isFalse);
      expect(await c.verifyAgain(approved: true), isFalse);
      // Even a fresh approval cannot authorize an old screen's definition.
      final plans = [
        ChatMessage(
          role: 'assistant',
          content: BuildPlan.starterContract,
          planContext: PlanApprovalStore(store.records).contextFor(project),
        ),
      ];
      await ConversationStore(store.records).save(project.id, plans);
      await PlanApprovalStore(store.records).save(project, plans, true);
      expect(await generate(true), isFalse);
      expect(c.error, contains('Reopen Build'));
      expect(c.preview, preview);
      expect(host.server, isTrue);
      expect(host.generations, before);
      expect(host.verifications, verifications);
      expect(store.records.getString('studio.generation.v1.p'), history);
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: changed,
        store: store,
        host: host,
      );
      expect(await generate(true), isTrue);
    },
  );

  test('approved prose or invalid contracts cannot stop preview or overwrite history', () async {
    expect(await generate(true), isTrue);
    await c.startPreview();
    final history = store.records.getString('studio.generation.v1.p');
    for (final text in [
      'Build anything',
      '```asg-build\n{}\n```',
      BuildPlan.starterContract.replaceFirst(
        '"version":1',
        '"version":2,"version":1',
      ),
      '${BuildPlan.starterContract}\n${BuildPlan.starterContract}',
    ]) {
      final plans = [
        ChatMessage(
          role: 'assistant',
          content: text,
          planContext: PlanApprovalStore(store.records).contextFor(project),
        ),
      ];
      await ConversationStore(store.records).save('p', plans);
      await PlanApprovalStore(store.records).save(project, plans, true);
      expect(c.planStatus, contains('Build is locked'));
      expect(await generate(true), isFalse);
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.generations, 1);
      expect(host.verifications, 1);
      expect(host.server, isTrue);
      expect(c.preview, isNotNull);
      expect(store.records.getString('studio.generation.v1.p'), history);
      expect(c.error, contains('structured starter Plan'));
    }
  });

  test('current approved named graph drives generation and retry after reopen', () async {
    final tasks = [
      for (final task in BuildTask.starter)
        {
          'id': 'task-${task.operation.name}',
          'operation': task.operation.name,
          'dependencies': [
            for (final dep in task.dependencies)
              dep.replaceFirst('starter-', 'task-'),
          ],
        },
    ];
    final content =
        '```asg-build\n${jsonEncode({'version': 2, 'adapter': 'flutter-starter', 'tasks': tasks})}\n```';
    final plans = [
      ChatMessage(
        role: 'assistant',
        content: content,
        planContext: PlanApprovalStore(store.records).contextFor(project),
      ),
    ];
    await ConversationStore(store.records).save('p', plans);
    await PlanApprovalStore(store.records).save(project, plans, true);
    expect(
      c.planStatus,
      contains('task-test: Run tests; depends on: task-analyze'),
    );
    expect(await generate(true), isTrue);
    expect(store.load('p')!.tasks!.map((t) => t.id), tasks.map((t) => t['id']));
    c.dispose();
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: host,
    );
    expect(await c.verifyAgain(approved: true), isTrue);
    expect(store.load('p')!.approval!.content, content);
  });

  test(
    'retry refuses a stored task graph changed independently of approval',
    () async {
      expect(await generate(true), isTrue);
      final saved = store.load('p')!;
      final tasks = saved.tasks!.map((t) => t.toJson()).toList();
      tasks[3] = {
        ...tasks[3],
        'dependencies': ['starter-test', 'starter-resolve'],
      };
      await store.save('p', saved.copy(tasks: BuildTask.fromJson(tasks)));
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      final history = store.records.getString('studio.generation.v1.p');
      await c.startPreview();
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.verifications, 1);
      expect(host.server, isTrue);
      expect(store.records.getString('studio.generation.v1.p'), history);
      expect(c.error, contains('changed inputs'));
    },
  );

  test(
    'outcomes retain exact approval across progress failure and reopen',
    () async {
      final approval = PlanApprovalStore(store.records)
          .requireCurrentApproval(project);
      host.failVerification = true;
      expect(await generate(true), isFalse);
      final saved = store.load('p')!;
      expect(saved.approval!.matches(approval), isTrue);
      expect(saved.tasks!.map((t) => t.id), BuildTask.starter.map((t) => t.id));
      expect(
        saved.taskStatus(saved.tasks!.first, active: false),
        BuildTaskStatus.blocked,
      );
      expect(saved.phase, SourceGenerationPhase.failed);
      expect(saved.copy().approval!.matches(approval), isTrue);
      host.failVerification = false;
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(await c.verifyAgain(approved: true), isTrue);
      expect(store.load('p')!.approval!.matches(approval), isTrue);
    },
  );

  test(
    'replacement and reapproval cannot verify an older source snapshot',
    () async {
      expect(await generate(true), isTrue);
      final previous = store.records.getString('studio.generation.v1.p');
      final plans = ConversationStore(store.records).load('p');
      await PlanApprovalStore(store.records).save(project, plans, false);
      await PlanApprovalStore(store.records).save(project, plans, true);
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.verifications, 1);
      expect(c.error, contains('Generate a new folder'));
      expect(store.records.getString('studio.generation.v1.p'), previous);
      final replacement = [
        ChatMessage(
          role: 'assistant',
          content: 'A different plan\n${BuildPlan.starterContract}',
          planContext: PlanApprovalStore(store.records).contextFor(project),
        ),
      ];
      await ConversationStore(store.records).save('p', replacement);
      await PlanApprovalStore(store.records).save(project, replacement, true);
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.verifications, 1);
      expect(store.records.getString('studio.generation.v1.p'), previous);
      expect(await generate(true), isTrue);
      expect(
        store.load('p')!.approval!.content,
        startsWith('A different plan'),
      );
    },
  );

  test(
    'legacy and changed-input outcomes preserve history on denied retry',
    () async {
      await store.save('p', generated);
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(c.result!.approval, isNull);
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.verifications, 0);
      expect(await generate(true), isTrue);
      final previous = store.records.getString('studio.generation.v1.p');
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: const AppDefinition(
          title: 'Changed',
          theme: 'green',
          elements: [
            AppElement(
              id: 'heading',
              kind: ElementKind.heading,
              label: 'Changed',
            ),
          ],
        ),
        store: store,
        host: host,
      );
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.verifications, 1);
      expect(store.records.getString('studio.generation.v1.p'), previous);
    },
  );

  test(
    'malformed or withdrawn provenance fails closed without replacement',
    () async {
      final approval = PlanApprovalStore(store.records)
          .requireCurrentApproval(project);
      for (final value in [
        null,
        {},
        {...approval.toJson(), 'approved': false},
      ]) {
        expect(
          () => GeneratedProject.fromJson({
            ...generated.toJson(),
            'approval': value,
          }),
          throwsA(anything),
        );
      }
      // Corrupt stored provenance must disable generation as well as retry.
      await store.records.setString(
        'studio.generation.v1.p',
        '{"approval":{}}',
      );
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      expect(c.available, isFalse);
      expect(await generate(true), isFalse);
      expect(
        store.records.getString('studio.generation.v1.p'),
        '{"approval":{}}',
      );
    },
  );

  test(
    'missing, withdrawn, stale and corrupt plans reject both Build entries',
    () async {
      expect(await generate(true), isTrue);
      final previous = store.load('p');
      final key = 'studio.planApproval.v1.p';
      final valid = store.records.getString(key)!;
      await (store.records as PreferenceRecords).preferences.remove(key);
      expect(await generate(true), isFalse);
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.generations, 1);
      expect(host.verifications, 1);
      expect(store.load('p')!.toJson(), previous!.toJson());
      for (final raw in [
        'null',
        valid.replaceFirst('"approved":true', '"approved":false'),
        '{}',
      ]) {
        await store.records.setString(key, raw);
        final generations = host.generations,
            verifications = host.verifications;
        expect(await generate(true), isFalse);
        expect(await c.verifyAgain(approved: true), isFalse);
        expect(host.generations, generations);
        expect(host.verifications, verifications);
        expect(store.load('p')!.toJson(), previous.toJson());
      }
      await store.records.setString(key, valid);
      await ConversationStore(store.records).save('p', [
        ChatMessage(
          role: 'assistant',
          content: 'Replacement plan',
          planContext: PlanApprovalStore(store.records).contextFor(project),
        ),
      ]);
      expect(await generate(true), isFalse);
      expect(await c.verifyAgain(approved: true), isFalse);
    },
  );

  test(
    'requirements revision invalidates Build and retry after screen open',
    () async {
      expect(await generate(true), isTrue);
      final previous = store.load('p')!.toJson();
      await store.records.setString(
        'studio.requirements.v1.p',
        '{"version":1,"revision":1,"requirements":[],"tasks":[]}',
      );
      expect(RequirementsStore(store.records).load('p').revision, 1);
      expect(await generate(true), isFalse);
      expect(await c.verifyAgain(approved: true), isFalse);
      expect(host.generations, 1);
      expect(host.verifications, 1);
      expect(store.load('p')!.toJson(), previous);
    },
  );

  test(
    'project changes after screen open reject a previously approved plan',
    () async {
      await StudioStore(store.records).save([]);
      expect(await generate(true), isFalse);
      expect(host.generations, 0);
      expect(c.error, contains('Check project data'));
    },
  );

  test(
    'withdrawal during generation prevents subsequent verification',
    () async {
      host.generationGate = Completer();
      final running = generate(true);
      await Future<void>.delayed(Duration.zero);
      final messages = ConversationStore(store.records).load('p');
      await PlanApprovalStore(store.records).save(project, messages, false);
      host.generationGate!.complete(generated);
      expect(await running, isFalse);
      expect(host.verifications, 0);
      expect(store.load('p')!.phase, SourceGenerationPhase.failed);
      expect(c.error, contains('current Plan approval'));
    },
  );

  for (final retry in [false, true]) {
    for (final change in [
      'withdraw',
      'reapprove',
      'requirements',
      'prototype',
      'corrupt',
    ]) {
      test(
        'verification stops after $change during resolve (retry=$retry)',
        () async {
          if (retry) expect(await generate(true), isTrue);
          host.operations.clear();
          host.afterResolve = () async {
            final approvals = PlanApprovalStore(store.records);
            final messages = ConversationStore(store.records).load('p');
            switch (change) {
              case 'withdraw':
                await approvals.save(project, messages, false);
              case 'reapprove':
                await approvals.save(project, messages, false);
                await approvals.save(project, messages, true);
              case 'requirements':
                await store.records.setString(
                  'studio.requirements.v1.p',
                  '{"version":1,"revision":1,"requirements":[],"tasks":[]}',
                );
              case 'prototype':
                await ApplicationStore(store.records)
                    .save('p', const ApplicationSnapshot(definition, [], 2));
              case 'corrupt':
                await store.records.setString('studio.planApproval.v1.p', '{}');
            }
          };
          expect(
            await (retry ? c.verifyAgain(approved: true) : generate(true)),
            isFalse,
          );
          expect(host.operations, ['resolve']);
          expect(store.history('p'), hasLength(retry ? 2 : 1));
          final saved = store.load('p')!;
          expect(saved.phase, SourceGenerationPhase.failed);
          expect(saved.steps.map((s) => s.operation), ['resolve']);
          expect(
            saved.taskStatus(saved.tasks![1], active: false),
            BuildTaskStatus.blocked,
          );
          final reopened = SourceGenerationController(
            project: project,
            definition: definition,
            store: store,
            host: FixtureHost(),
          );
          expect(reopened.result!.toJson(), saved.toJson());
          reopened.dispose();
        },
      );
    }
  }

  test(
    'post-resolve validation failure retains evidence across reopen',
    () async {
      host.failAfterResolveEvidence = true;
      expect(await generate(true), isFalse);
      expect(host.operations, ['resolve']);
      final saved = store.load('p')!;
      expect(saved.phase, SourceGenerationPhase.failed);
      expect(saved.steps.single.operation, 'resolve');
      expect(saved.steps.single.output, 'fixture');
      expect(
        saved.taskStatus(saved.tasks!.first, active: false),
        BuildTaskStatus.passed,
      );
      expect(
        saved.taskStatus(saved.tasks![1], active: false),
        BuildTaskStatus.blocked,
      );
      c.dispose();
      c = SourceGenerationController(
        project: project,
        definition: definition,
        store: store,
        host: FixtureHost(),
      );
      expect(c.result!.toJson(), saved.toJson());
      expect(c.result!.error, contains('toolchain availability'));
    },
  );

  test('corrupt ready records cannot claim verification and snapshots are immutable', () {
    expect(
      () => GeneratedProject.fromJson(
        generated.copy(phase: SourceGenerationPhase.ready).toJson(),
      ),
      throwsFormatException,
    );
    expect(() => generated.sources.clear(), throwsUnsupportedError);
  });
  test(
    'approval and duplicate submission guards precede any generation',
    () async {
      expect(await generate(false), isFalse);
      expect(host.generations, 0);
      host.generationGate = Completer();
      final running = generate(true);
      await Future<void>.delayed(Duration.zero);
      expect(await generate(true), isFalse);
      host.generationGate!.complete(generated);
      expect(await running, isTrue);
      expect(host.generations, 1);
    },
  );
  test('thrown verification failure persists across reopening', () async {
    host.failVerification = true;
    expect(await generate(true), isFalse);
    final restored = SourceGenerationController(
      project: project,
      definition: definition,
      store: store,
      host: FixtureHost(),
    );
    expect(restored.result!.phase, SourceGenerationPhase.failed);
    expect(restored.result!.error, contains('toolchain availability'));
    restored.dispose();
    host.failVerification = false;
    expect(await c.verifyAgain(approved: true), isTrue);
    expect(store.load('p')!.phase, SourceGenerationPhase.ready);
    expect(
      await c.verifyAgain(
        approved: true,
        python: '/new/python',
        sdk: '/new/sdk',
      ),
      isTrue,
    );
    expect(store.load('p')!.python, '/new/python');
    expect(store.load('p')!.sdk, '/new/sdk');
  });
  test('failed history write prevents all verification commands', () async {
    c.dispose();
    host = FixtureHost();
    c = SourceGenerationController(
      project: project,
      definition: definition,
      store: FailingHistory(store.records),
      host: host,
    );
    expect(await generate(true), isFalse);
    expect(host.verifications, 0);
    expect(store.load('p'), isNull);
    expect(c.error, contains('could not be saved'));
  });
  test('disposal during prepare prevents later saves and commands', () async {
    host.generationGate = Completer();
    final running = generate(true);
    await Future<void>.delayed(Duration.zero);
    c.dispose();
    host.generationGate!.complete(generated);
    expect(await running, isFalse);
    expect(host.verifications, 0);
    expect(store.load('p'), isNull);
    expect(host.disposed, isTrue);
  });
  for (final unsettled in [false, true]) {
    test(
      'browser launch uncertainty stays private and preserves output $unsettled',
      () async {
        c.dispose();
        final previewHost = PreviewDispatchHost();
        host = previewHost;
        c = SourceGenerationController(
          project: project,
          definition: definition,
          store: store,
          host: host,
        );
        expect(await generate(true), isTrue);
        await c.startPreview();
        final saved = store.records.getString('studio.generation.v1.p');
        final working = c.result;
        final failure = GenerationPreviewLaunchFailure(
          Uri.parse('http://127.0.0.1:1234/PRIVATE/'),
          unsettled: unsettled,
        );
        previewHost.openError = failure;
        await c.openPreview();
        expect(c.error, failure.guidance);
        expect(c.error, isNot(contains('PRIVATE')));
        expect(c.error, contains('cannot be recalled'));
        expect(c.result, same(working));
        expect(c.busy, isFalse);
        expect(store.records.getString('studio.generation.v1.p'), saved);
        previewHost.openError = null;
        await c.openPreview();
        expect(previewHost.opens, 2);
        expect(c.error, isNull);
      },
    );
  }

  for (final mode in ['start-dispose', 'start-stop', 'open-dispose']) {
    test('preview revocation prevents host dispatch $mode', () async {
      c.dispose();
      final previewHost = PreviewDispatchHost();
      host = previewHost;
      final controller = PreviewDispatchController(
        project: project,
        definition: definition,
        store: store,
        host: host,
      );
      c = controller;
      expect(await generate(true), isTrue);
      if (mode == 'open-dispose') await c.startPreview();
      final saved = store.records.getString('studio.generation.v1.p');
      final priorPreview = c.preview;
      final working = c.result;
      Future<void>? stopping;
      controller.afterNotification = mode == 'start-stop'
          ? () => stopping = c.stopPreview()
          : c.dispose;
      if (mode == 'open-dispose') {
        await c.openPreview();
        expect(previewHost.opens, 0);
      } else {
        await c.startPreview();
        expect(previewHost.starts, 0);
      }
      await stopping;
      expect(c.busy, isFalse);
      expect(c.previewStarting, isFalse);
      expect(c.preview, priorPreview);
      expect(c.result, same(working));
      expect(store.records.getString('studio.generation.v1.p'), saved);
      if (mode == 'start-stop') {
        expect(c.error, isNull);
        await c.startPreview();
        await c.openPreview();
        expect(previewHost.starts, 1);
        expect(previewHost.opens, 1);
        expect(c.preview, isNotNull);
        expect(store.records.getString('studio.generation.v1.p'), saved);
      }
    });
  }

  test('Stop during preview startup closes a late-bound server', () async {
    expect(await generate(true), isTrue);
    final saved = store.load('p')!.toJson();
    host.previewGate = Completer();
    final starting = c.startPreview();
    await c.stopPreview();
    host.previewGate!.complete(Uri.parse('http://127.0.0.1:1234/token/'));
    await starting;
    expect(c.preview, isNull);
    expect(host.server, isFalse);
    expect(store.load('p')!.toJson(), saved);
  });
  test('pending preview Stop coalesces and keeps other work busy', () async {
    expect(await generate(true), isTrue);
    host.previewGate = Completer();
    host.previewStopGate = Completer();
    final starting = c.startPreview();
    final stopping = c.stopPreview();
    expect(identical(stopping, c.stopPreview()), isTrue);
    expect(c.previewStopping, isTrue);
    expect(c.canStopPreview, isFalse);
    host.previewStopGate!.complete();
    await stopping;
    expect(c.busy, isTrue);
    host.previewGate!.complete(Uri.parse('http://127.0.0.1:1234/token/'));
    await starting;
    expect(c.busy, isFalse);
    expect(c.preview, isNull);
    expect(host.server, isFalse);
  });
  test('cancelled startup rejection does not show a start failure', () async {
    expect(await generate(true), isTrue);
    host.previewGate = Completer();
    final starting = c.startPreview();
    await c.stopPreview();
    host.previewGate!.completeError(StateError('Cancelled'));
    await starting;
    expect(c.error, isNull);
    expect(c.busy, isFalse);
  });
  test(
    'failed Stop preserves retry after late preview cleanup fails',
    () async {
      expect(await generate(true), isTrue);
      host.previewGate = Completer();
      final starting = c.startPreview();
      host.failPreviewStop = true;
      await c.stopPreview();
      host.previewGate!.complete(Uri.parse('http://127.0.0.1:1234/token/'));
      await starting;
      expect(c.preview, isNull);
      expect(c.previewStopUnconfirmed, isTrue);
      expect(c.canStopPreview, isTrue);
      expect(c.error, contains('stop was not confirmed'));
      host.failPreviewStop = false;
      await c.stopPreview();
      expect(host.server, isFalse);
      expect(c.previewStopUnconfirmed, isFalse);
      expect(c.error, isNull);
    },
  );
  testWidgets('pending startup exposes enabled Stop and rejects late preview', (
    tester,
  ) async {
    expect(await generate(true), isTrue);
    host.previewGate = Completer();
    final starting = c.startPreview();
    await tester.pumpWidget(
      MaterialApp(home: SourceGenerationScreen(controller: c)),
    );
    final stop = find.widgetWithText(TextButton, 'Stop preview');
    await tester.scrollUntilVisible(
      stop,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<TextButton>(stop).onPressed, isNotNull);
    await tester.tap(stop);
    await tester.pump();
    host.previewGate!.complete(Uri.parse('http://127.0.0.1:1234/token/'));
    await starting;
    await tester.pump();
    expect(c.preview, isNull);
    expect(host.server, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('disposal during preview closes a late-bound server', () async {
    expect(await generate(true), isTrue);
    host.previewGate = Completer();
    final starting = c.startPreview();
    c.dispose();
    host.previewGate!.complete(Uri.parse('http://127.0.0.1:1234/token/'));
    await starting;
    expect(c.preview, isNull);
    expect(host.server, isFalse);
  });
  testWidgets(
    'unsupported hosts disable local generation and folder controls',
    (tester) async {
      host.supported = false;
      addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        MaterialApp(home: SourceGenerationScreen(controller: c)),
      );
      await tester.scrollUntilVisible(
        find.byTooltip('Choose Existing parent directory'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is IconButton &&
                    widget.tooltip == 'Choose Existing parent directory',
              ),
            )
            .onPressed,
        isNull,
      );
      expect(await generate(true), isFalse);
      expect(host.generations, 0);
    },
  );
  testWidgets(
    'generation UI requires explicit approval and shows real outcome',
    (tester) async {
      addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        MaterialApp(home: SourceGenerationScreen(controller: c)),
      );
      await tester.scrollUntilVisible(
        find.text('Generate, test and build'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      final button = find.ancestor(
        of: find.text('Generate, test and build'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.ensureVisible(find.byType(Checkbox));
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await generate(true);
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Saved outcome: ready'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Saved outcome: ready'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Plan that authorized this build'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Plan that authorized this build')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Plan that authorized this build'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Build the fixed Flutter starter.'),
        findsWidgets,
      );
      await tester.scrollUntilVisible(
        find.text('starter-build (build): passed'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('starter-build (build): passed'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Start actual built preview'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Start actual built preview'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Recorded build history'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Recorded build history')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recorded build history'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Artifact availability is unverified'),
        findsOneWidget,
      );
      await Scrollable.ensureVisible(
        tester.element(find.textContaining(' · ready').last),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(' · ready').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Inspect saved artifacts'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Inspect saved artifacts')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inspect saved artifacts'));
      await tester.pumpAndSettle();
      expect(find.text(ArtifactInspection.matching.label), findsOneWidget);
    },
  );
}

class FailingHistory extends SourceGenerationStore {
  FailingHistory(super.records);
  @override
  Future<GenerationWrite> save(String id, GeneratedProject project) async =>
      throw StateError('History disk unavailable');
}

class StopDuringReadyStore extends SourceGenerationStore {
  StopDuringReadyStore(super.records);
  void Function()? onReady;
  @override
  Future<GenerationWrite> save(String id, GeneratedProject project) async {
    if (project.phase == SourceGenerationPhase.ready) onReady?.call();
    return super.save(id, project);
  }
}

class InitializationHistory extends SourceGenerationStore {
  InitializationHistory(super.records);
  bool fail = false;
  @override
  GeneratedProject? load(String id) {
    if (fail) throw StateError('private-prompt token-secret /private/model');
    return super.load(id);
  }
}
