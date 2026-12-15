// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';

import 'package:asg/controllers/source_generation_controller.dart';
import 'package:asg/models/app_definition.dart';
import 'package:asg/models/project.dart';
import 'package:asg/models/source_generation.dart';
import 'package:asg/services/generation_host.dart';
import 'package:asg/services/record_storage.dart';
import 'package:asg/services/source_generation_store.dart';
import 'package:asg/models/build_plan.dart';
import 'package:asg/models/chat_message.dart';
import 'package:asg/services/application_store.dart';
import 'package:asg/services/conversation_store.dart';
import 'package:asg/services/plan_approval_store.dart';
import 'package:asg/services/studio_store.dart';
import 'package:asg/services/generation_input.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryRecords implements RecordStorage {
  final values = <String, String>{'unrelated': 'retained'};
  @override
  String? getString(String key) => values[key];
  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }
}

class SuppliedHost implements GenerationHost {
  int starts = 0, stops = 0, opens = 0, disposals = 0, unexpected = 0;
  Completer<Uri>? starting;
  Completer<void>? stopping;
  String? failure;
  void Function()? onDispose;
  @override
  bool get supported => true;
  @override
  Future<Uri> startPreview(GeneratedProject value) async {
    starts++;
    return starting?.future ?? Uri.parse('http://127.0.0.1:123/supplied/');
  }

  @override
  Future<void> stopPreview() async {
    stops++;
    await stopping?.future;
  }

  @override
  Future<void> openPreview(Uri uri) async {
    opens++;
  }

  @override
  Future<void> dispose() {
    disposals++;
    onDispose?.call();
    if (failure == 'sync') throw StateError('supplied cleanup failure');
    if (failure == 'async') {
      return Future.error(StateError('supplied cleanup failure'));
    }
    return Future.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected++;
    throw StateError('Unexpected generation operation');
  }
}

const project = StudioProject(
  id: 'working',
  name: 'Working',
  description: '',
  type: 'Flutter',
  platforms: ['Web'],
  location: '',
);
const definition = AppDefinition(
  title: 'Working',
  theme: 'green',
  elements: [
    AppElement(id: 'heading', kind: ElementKind.heading, label: 'Working'),
  ],
);
void main() {
  for (final verify in [false, true]) {
    for (final admitted in [false, true]) {
      test(
        '${verify ? 'Reverify' : 'Build'} retirement admitted=$admitted',
        () async {
          final records = MemoryRecords(), host = SuppliedHost();
          await StudioStore(records).save([project]);
          await ApplicationStore(records)
              .save(project.id, const ApplicationSnapshot(definition, [], 1));
          final plans = [
            ChatMessage(
              role: 'assistant',
              content: 'Build fixed starter.\n${BuildPlan.starterContract}',
              planContext: PlanApprovalStore(records).contextFor(project),
            ),
          ];
          await ConversationStore(records).save(project.id, plans);
          await PlanApprovalStore(records).save(project, plans, true);
          final store = SourceGenerationStore(records);
          if (verify) {
            await store.save(
              project.id,
              GeneratedProject(
                directory: '/supplied',
                sdk: '/sdk',
                python: '/python',
                sources: {
                  ...GenerationInput(project, definition).fingerprints,
                  'lib/main.dart': 'a' * 64,
                },
                approval: PlanApprovalStore(records)
                    .requireCurrentApproval(project),
                tasks: BuildPlan.parse(plans.single.content).tasks,
              ),
            );
          }
          final controller = SourceGenerationController(
            project: project,
            definition: definition,
            store: store,
            host: host,
            createRollbackHost: () =>
                throw StateError('No replacement host allowed'),
          );
          final before = Map.of(records.values);
          Future<bool> act() => verify
              ? controller.verifyAgain(approved: true)
              : controller.generate(
                  parent: '/supplied',
                  name: 'new_app',
                  sdk: '/sdk',
                  python: '/python',
                  approved: true,
                );
          try {
            expect(controller.available, isTrue);
            if (!admitted) {
              controller.addListener(() {
                if (controller.busy) controller.dispose();
              });
            }
            if (admitted) host.stopping = Completer<void>();
            final pending = act();
            if (admitted) {
              await Future<void>.delayed(Duration.zero);
              expect(host.stops, 1);
              controller.dispose();
              host.stopping!.complete();
            }
            expect(await pending.timeout(const Duration(seconds: 2)), isFalse);
            expect(host.disposals, 1);
            expect(host.stops, admitted ? 1 : 0);
            expect(host.unexpected, 0);
            expect(records.values, before);
          } finally {
            if (host.stopping case final gate? when !gate.isCompleted) {
              gate.complete();
            }
            controller.dispose();
          }
        },
      );
    }
  }
}
