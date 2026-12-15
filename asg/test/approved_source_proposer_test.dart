// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/models/agent_session_binding.dart';
import 'package:asg/models/session_proposal_request.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/agent_session_store.dart';
import 'package:asg/services/session_proposal_request_store.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/plan_approval.dart';
import 'package:asg/services/approved_source_proposer.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/requirements_store.dart';
import 'package:asg/services/source_edit_proposer.dart';
import 'package:asg/services/model_provider.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/studio_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'board_mapped_build_plan_test.dart' show boardContent, mappedBoard;
import 'planning_conversation_test.dart' show ControlledRecords, project, tick;
import 'source_edit_proposer_test.dart' show FakeProvider;
import 'source_candidate_native_acceptance_test.dart' show AtomicRecords;
import 'agent_session_store_test.dart' show selection;

const originals = {'lib/main.dart': 'void main() {}'};
String response() => jsonEncode({
  'summary': 'Greeting',
  'changes': [
    {
      'path': 'lib/main.dart',
      'before': originals.values.single,
      'after': 'void main() { print("Hi"); }',
    },
  ],
});
Future<void> seed(
  ControlledRecords records, {
  bool approved = true,
  String? content,
}) async {
  await StudioStore(records).save([project]);
  final store = RequirementsStore(records);
  await store.save(project.id, store.load(project.id), mappedBoard());
  final approvals = PlanApprovalStore(records);
  final messages = [
    ChatMessage(
      role: 'assistant',
      content: content ?? boardContent(),
      planContext: approvals.contextFor(project),
    ),
  ];
  await ConversationStore(records).save(project.id, messages);
  await approvals.save(project, messages, approved);
}

ApprovedSourceProposer serviceFor(
  ControlledRecords records,
  FakeProvider provider,
) => ApprovedSourceProposer(
  records,
  proposer: SourceEditProposer(createProvider: (_) => provider),
);

Future<({AgentSessionBinding binding, String working})> initialContext(
  AtomicRecords records,
) async {
  await seed(records);
  final session = await AgentSessionStore(
    records,
    project,
  ).create('initial-request', selection(records));
  final working = jsonEncode(
    GeneratedProject(
      directory: '/working',
      sdk: '/sdk',
      python: 'python3',
      sources: {
        for (final e in originals.entries)
          e.key: SessionProposalRequestStore.fingerprint(e.value),
      },
    ).toJson(),
  );
  await records.setString('studio.generation.v1.${project.id}', working);
  return (
    binding: AgentSessionBinding.select(
      session: session,
      projectId: project.id,
      boardTaskId: 'Tanalyze',
    ),
    working: working,
  );
}

class NoChangeIdentityProvider extends FakeProvider
    implements ModelResponseIdentityProvider {
  NoChangeIdentityProvider(this.completedResponseModel);
  @override
  final String completedResponseModel;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final scenario in [
    'completed',
    'mismatched',
    'cancelled',
    'withdrawn',
    'writeFailure',
  ]) {
    test('no-change request history: $scenario', () async {
      final records = AtomicRecords();
      final context = await initialContext(records);
      final history = SessionProposalRequestStore(
        records,
        project.id,
        'initial-request',
      );
      final provider = NoChangeIdentityProvider(
        scenario == 'mismatched' ? 'other' : 'Qwen3.8-27B-4bit',
      );
      final service = serviceFor(records, provider);
      if (scenario == 'cancelled') provider.cleanup = Completer<void>();
      var commits = 0;
      records.beforeCommit = () async {
        if (++commits == 2) {
          if (scenario == 'withdrawn') {
            records.values[context.binding.session.storageKey] = jsonEncode(
              context.binding.session.requestCancellation().toJson(),
            );
          }
          if (scenario == 'writeFailure') records.failCommit = true;
        }
      };
      final rejected = expectLater(
        service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(model: 'Qwen3.8-27B-4bit'),
          originals: originals,
          sessionBinding: context.binding,
          requestWorkingRecord: context.working,
          authorizeSession: () {},
        ),
        throwsA(anything),
      );
      await tick();
      provider.stream.add(
        jsonEncode({'summary': 'private text', 'changes': []}),
      );
      await provider.stream.close();
      if (scenario == 'cancelled') {
        await tick();
        final cancellation = service.cancel();
        provider.cleanup!.complete();
        await cancellation;
      }
      await rejected;
      final saved = history.load().requests.single;
      expect(saved.status, switch (scenario) {
        'completed' => SessionProposalRequestStatus.returnedNoChanges,
        'mismatched' => SessionProposalRequestStatus.failedLocally,
        'cancelled' => SessionProposalRequestStatus.cancelledLocally,
        _ => SessionProposalRequestStatus.reserved,
      });
      expect(saved.returnedSha256, isEmpty);
      expect(
        saved.modelRequest.responseModel,
        scenario == 'completed' ? 'Qwen3.8-27B-4bit' : null,
      );
      expect(
        records.getString('studio.generation.v1.${project.id}'),
        context.working,
      );
      expect(history.returnedOrigin, isNull);
    });
  }
  for (final exactModel in [true, false]) {
    test(
      'native no-change provenance reopens with exact model $exactModel',
      () async {
        final seedRecords = AtomicRecords();
        final context = await initialContext(seedRecords);
        final root = await Directory.systemTemp.createTemp('asg-no-change-');
        final dbPath = '${root.path}/records.db';
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        var db = await databaseFactoryIo.openDatabase(dbPath);
        final provider = NoChangeIdentityProvider(
          exactModel ? 'Qwen3.8-27B-4bit' : 'PRIVATE_WRONG_MODEL',
        );
        ApprovedSourceProposer? service;
        try {
          final native = await StudioDatabase.migrate(db, preferences);
          for (final entry in seedRecords.values.entries) {
            await native.setString(entry.key, entry.value);
          }
          Future<Map<String, String>> physical() async => {
            for (final row in await StoreRef<String, String>(
              'records',
            ).find(db))
              row.key: row.value,
          };
          final before = await physical();
          var providers = 0;
          service = ApprovedSourceProposer(
            native,
            proposer: SourceEditProposer(
              createProvider: (_) {
                providers++;
                return provider;
              },
            ),
          );
          final rejected = expectLater(
            service.propose(
              project: project,
              boardTaskId: 'Tanalyze',
              config: const LocalModelConfig(model: 'Qwen3.8-27B-4bit'),
              originals: originals,
              sessionBinding: context.binding,
              requestWorkingRecord: context.working,
              authorizeSession: () {},
            ),
            throwsA(
              allOf(
                exactModel
                    ? isA<SourceProposalNoChangesFailure>()
                    : isA<FormatException>(),
                predicate<Object>(
                  (error) =>
                      !error.toString().contains('PRIVATE_NO_CHANGE_SUMMARY') &&
                      !error.toString().contains('PRIVATE_WRONG_MODEL'),
                ),
              ),
            ),
          );
          await tick();
          provider.stream.add(
            jsonEncode({'summary': 'PRIVATE_NO_CHANGE_SUMMARY', 'changes': []}),
          );
          await provider.stream.close();
          await rejected;
          expect(providers, 1);
          expect(provider.prompt, isNotNull);
          final history = SessionProposalRequestStore(
            native,
            project.id,
            'initial-request',
          );
          final saved = history.load().requests.single;
          final status = exactModel
              ? SessionProposalRequestStatus.returnedNoChanges
              : SessionProposalRequestStatus.failedLocally;
          expect(saved.status, status);
          expect(saved.modelRequest.model, 'Qwen3.8-27B-4bit');
          expect(
            saved.modelRequest.outputTokens,
            SourceEditProposer.outputTokens,
          );
          expect(saved.returnedSha256, isEmpty);
          expect(
            saved.modelRequest.responseModel,
            exactModel ? 'Qwen3.8-27B-4bit' : null,
          );
          expect(history.returnedOrigin, isNull);
          final raw = native.getString(history.key)!;
          expect(raw, isNot(contains('PRIVATE_NO_CHANGE_SUMMARY')));
          expect(raw, isNot(contains('PRIVATE_WRONG_MODEL')));
          final expected = {...before, history.key: raw};
          expect(await physical(), expected);
          await db.close();
          db = await databaseFactoryIo.openDatabase(dbPath);
          final reopened = await StudioDatabase.migrate(db, preferences);
          final historical = SessionProposalRequestStore(
            reopened,
            project.id,
            'initial-request',
          );
          expect(historical.load().requests.single.toJson(), saved.toJson());
          expect(historical.returnedOrigin, isNull);
          await historical.finish(SessionProposalRequestStatus.failedLocally);
          expect(await physical(), expected);
          expect(providers, 1);
        } finally {
          await service?.cancel();
          await db.close();
          await root.delete(recursive: true);
        }
      },
    );
  }

  test(
    'saved task and acceptance bind review evidence without writes',
    () async {
      final records = ControlledRecords();
      await seed(records);
      final provider = FakeProvider();
      final service = serviceFor(records, provider);
      final writes = records.writes;
      final pending = service.propose(
        project: project,
        boardTaskId: 'Tanalyze',
        config: const LocalModelConfig(),
        originals: originals,
      );
      expect(provider.prompt, contains('Verify output'));
      expect(provider.prompt, contains('Tanalyze'));
      provider.stream.add(response());
      await provider.stream.close();
      final evidence = await pending;
      expect(evidence.modelRequest!.model, 'Qwen3.8-27B-4bit');
      expect(evidence.modelRequest!.outputTokens, 4096);
      expect(evidence.boardTaskId, 'Tanalyze');
      expect(evidence.projectId, project.id);
      expect(
        evidence.approval.matches(PlanApprovalStore(records).load(project.id)!),
        isTrue,
      );
      expect(evidence.proposal.changes.single.before, originals.values.single);
      service.requireCurrent(project, evidence);
      expect(records.writes, writes);
      expect(evidence.initialRequestOrigin, isNull);
      await PlanApprovalStore(records)
          .save(project, ConversationStore(records).load(project.id), false);
      expect(() => service.requireCurrent(project, evidence), throwsStateError);
    },
  );
  test('invalid approval or unmapped task fails before transport', () async {
    for (final kind in [
      'missing',
      'withdrawn',
      'stale',
      'unknown',
      'unmapped',
      'invalid',
    ]) {
      final records = ControlledRecords();
      if (kind != 'missing') {
        await seed(
          records,
          approved: kind != 'withdrawn',
          content: kind == 'unmapped'
              ? BuildPlan.starterContract
              : kind == 'invalid'
              ? 'advisory'
              : null,
        );
      }
      if (kind == 'stale') {
        final store = RequirementsStore(records);
        await store.save(project.id, store.load(project.id), mappedBoard());
      }
      var calls = 0;
      final service = ApprovedSourceProposer(
        records,
        proposer: SourceEditProposer(
          createProvider: (_) {
            calls++;
            return FakeProvider();
          },
        ),
      );
      await expectLater(
        service.propose(
          project: project,
          boardTaskId: kind == 'unknown' ? 'absent' : 'Tanalyze',
          config: const LocalModelConfig(),
          originals: originals,
        ),
        throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
      );
      expect(calls, 0, reason: kind);
    }
  });
  test(
    'changes during inference or cleanup reject late evidence and permit retry',
    () async {
      for (final kind in ['withdraw', 'reapprove', 'requirements', 'cleanup']) {
        final records = ControlledRecords();
        await seed(records);
        final first = FakeProvider(), second = FakeProvider();
        var calls = 0;
        final service = ApprovedSourceProposer(
          records,
          proposer: SourceEditProposer(
            createProvider: (_) => calls++ == 0 ? first : second,
          ),
        );
        final pending = service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(),
          originals: originals,
        );
        final rejected = expectLater(pending, throwsStateError);
        if (kind == 'cleanup') {
          first.cleanup = Completer<void>();
          first.stream.add(response());
          await first.stream.close();
          await tick();
        }
        final approvals = PlanApprovalStore(records);
        if (kind == 'requirements') {
          final store = RequirementsStore(records);
          await store.save(project.id, store.load(project.id), mappedBoard());
        } else if (kind == 'reapprove') {
          final old = approvals.load(project.id)!;
          await records.setString(
            'studio.planApproval.v1.${project.id}',
            jsonEncode(
              PlanApproval(
                messageIndex: old.messageIndex,
                content: old.content,
                context: old.context,
                approved: true,
                recordedAt: old.recordedAt.add(const Duration(seconds: 1)),
              ).toJson(),
            ),
          );
        } else {
          await approvals.save(
            project,
            ConversationStore(records).load(project.id),
            false,
          );
        }
        if (kind == 'cleanup') {
          first.cleanup!.complete();
        } else {
          first.stream.add(response());
          await first.stream.close();
        }
        await rejected;
        await seed(records);
        final retry = service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(),
          originals: originals,
        );
        second.stream.add(response());
        await second.stream.close();
        expect((await retry).proposal.summary, 'Greeting');
      }
    },
  );
  test(
    'concurrent request rejects; cancel during cleanup prevents publication',
    () async {
      final records = ControlledRecords();
      await seed(records);
      final provider = FakeProvider()..cleanup = Completer<void>();
      var calls = 0;
      final service = ApprovedSourceProposer(
        records,
        proposer: SourceEditProposer(
          createProvider: (_) {
            calls++;
            return provider;
          },
        ),
      );
      final pending = service.propose(
        project: project,
        boardTaskId: 'Tanalyze',
        config: const LocalModelConfig(),
        originals: originals,
      );
      final rejected = expectLater(pending, throwsStateError);
      await expectLater(
        service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(),
          originals: originals,
        ),
        throwsStateError,
      );
      provider.stream.add(response());
      await provider.stream.close();
      await tick();
      final cancelled = service.cancel();
      provider.cleanup!.complete();
      await cancelled;
      await rejected;
      expect(calls, 1);
    },
  );
  test('selected initial request reserves before provider creation and persists only returned fingerprints', () async {
    final records = AtomicRecords();
    final context = await initialContext(records);
    final history = SessionProposalRequestStore(
      records,
      project.id,
      'initial-request',
    );
    final before = Map.of(records.values);
    final provider = FakeProvider();
    var calls = 0;
    final service = ApprovedSourceProposer(
      records,
      proposer: SourceEditProposer(
        createProvider: (_) {
          calls++;
          expect(
            history.load().requests.single.status,
            SessionProposalRequestStatus.reserved,
          );
          return provider;
        },
      ),
    );
    final pending = service.propose(
      project: project,
      boardTaskId: 'Tanalyze',
      config: const LocalModelConfig(),
      originals: originals,
      sessionBinding: context.binding,
      requestWorkingRecord: context.working,
      authorizeSession: () {},
    );
    await tick();
    expect(calls, 1);
    provider.stream.add(response());
    await provider.stream.close();
    final value = await pending;
    expect(value.proposal.changes, hasLength(1));
    final origin = value.initialRequestOrigin!;
    expect(origin.reference.number, 1);
    expect(
      origin.requestSessionRecord,
      before[context.binding.session.storageKey],
    );
    final observation = history.load().requests.single;
    origin.requireRequest(observation);
    expect(history.referenced(origin.reference).toJson(), observation.toJson());
    expect(observation.status, SessionProposalRequestStatus.returnedValidated);
    expect(
      observation.returnedSha256.values.single,
      SessionProposalRequestStore.fingerprint(
        value.proposal.changes.single.after,
      ),
    );
    expect(Map.of(records.values)..remove(history.key), before);
    expect(records.values[history.key], isNot(contains('print(')));
    expect(
      records.values.keys.any(
        (key) => key.startsWith('studio.repairAttempts.'),
      ),
      isFalse,
    );
  });
  test('initial invalid input and failed/stale/cancelled reservation enter no provider', () async {
    for (final kind in [
      'bounds',
      'source',
      'commit',
      'session',
      'working',
      'cancel',
    ]) {
      final records = AtomicRecords();
      final context = await initialContext(records);
      final history = SessionProposalRequestStore(
        records,
        project.id,
        'initial-request',
      );
      var calls = 0;
      final service = ApprovedSourceProposer(
        records,
        proposer: SourceEditProposer(
          createProvider: (_) {
            calls++;
            return FakeProvider();
          },
        ),
      );
      records.failCommit = kind == 'commit';
      if (kind == 'session' || kind == 'working') {
        records.beforeCommit = () async {
          if (kind == 'session') {
            records.values[context.binding.session.storageKey] = jsonEncode(
              context.binding.session.requestCancellation().toJson(),
            );
          }
          if (kind == 'working') {
            records.values['studio.generation.v1.${project.id}'] =
                '${context.working} ';
          }
        };
      }
      await expectLater(
        service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(),
          originals: kind == 'bounds'
              ? {'../main.dart': 'source'}
              : kind == 'source'
              ? {'lib/main.dart': 'changed'}
              : originals,
          sessionBinding: context.binding,
          requestWorkingRecord: context.working,
          authorizeSession: kind == 'cancel'
              ? () {
                  throw StateError('cancelled');
                }
              : () {},
        ),
        throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
      );
      expect(calls, 0, reason: kind);
      expect(records.values.containsKey(history.key), isFalse, reason: kind);
    }
  });
  test('withdrawal, cleanup failure, Stop and failed outcome write preserve truthful request history', () async {
    for (final kind in ['withdraw', 'cleanup', 'cancel', 'outcome']) {
      final records = AtomicRecords();
      final context = await initialContext(records);
      final history = SessionProposalRequestStore(
        records,
        project.id,
        'initial-request',
      );
      final provider = FakeProvider()..cleanup = Completer<void>();
      final service = serviceFor(records, provider);
      final rejected = expectLater(
        service.propose(
          project: project,
          boardTaskId: 'Tanalyze',
          config: const LocalModelConfig(),
          originals: originals,
          sessionBinding: context.binding,
          requestWorkingRecord: context.working,
          authorizeSession: () {},
        ),
        throwsStateError,
      );
      await tick();
      provider.stream.add(response());
      await provider.stream.close();
      await tick();
      Future<void>? cancelled;
      if (kind == 'withdraw') {
        await AgentSessionStore(
          records,
          project,
        ).requestCancellation(context.binding.session);
      }
      if (kind == 'outcome') records.failCommit = true;
      if (kind == 'cancel') cancelled = service.cancel();
      if (kind == 'cleanup') {
        provider.cleanup!.completeError(
          StateError('private cleanup failure token=secret'),
        );
      } else {
        provider.cleanup!.complete();
      }
      await cancelled;
      await rejected;
      final observed = history.load().requests.single;
      expect(
        observed.status,
        kind == 'outcome'
            ? SessionProposalRequestStatus.reserved
            : kind == 'cancel'
            ? SessionProposalRequestStatus.cancelledLocally
            : SessionProposalRequestStatus.failedLocally,
        reason: kind,
      );
      expect(observed.returnedSha256, isEmpty);
      expect(records.values[history.key], isNot(contains('secret')));
      expect(
        records.values['studio.generation.v1.${project.id}'],
        context.working,
      );
    }
  });
  test('current session changing inside returned-outcome commit retains unresolved intent and suppresses result', () async {
    final records = AtomicRecords();
    final context = await initialContext(records);
    final history = SessionProposalRequestStore(
      records,
      project.id,
      'initial-request',
    );
    var commits = 0;
    records.beforeCommit = () async {
      if (++commits == 2) {
        records.values[context.binding.session.storageKey] = jsonEncode(
          context.binding.session.requestCancellation().toJson(),
        );
      }
    };
    final provider = FakeProvider();
    final service = serviceFor(records, provider);
    final rejected = expectLater(
      service.propose(
        project: project,
        boardTaskId: 'Tanalyze',
        config: const LocalModelConfig(),
        originals: originals,
        sessionBinding: context.binding,
        requestWorkingRecord: context.working,
        authorizeSession: () {},
      ),
      throwsStateError,
    );
    await tick();
    provider.stream.add(response());
    await provider.stream.close();
    await rejected;
    expect(
      history.load().requests.single.status,
      SessionProposalRequestStatus.reserved,
    );
    expect(commits, 2);
  });
}
