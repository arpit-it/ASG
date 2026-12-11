// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';

import 'package:asg/controllers/python_syntax_review_controller.dart';
import 'package:asg/models/python/python_syntax_review.dart';
import 'package:asg/services/python/python_syntax_transport.dart';
import 'package:asg/services/python/python_syntax_supervisor_asset.dart';
import 'package:asg/services/python/python_syntax_worker_asset.dart';
import 'package:asg/services/python/python_syntax_worker_input.dart';
import 'package:asg/services/python/python_syntax_worker_session.dart';
import 'package:asg/services/python/python_syntax_worker_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final request = PythonSyntaxRequest({'main.py': 'x=1\n'});
String get reply =>
    '${jsonEncode(PythonSyntaxReport(request: request, status: PythonSyntaxStatus.parsed, parserVersion: '3.12.8').toJson())}\n';

class Input implements PythonSyntaxWorkerInput {
  int writes = 0, closes = 0;
  List<int>? bytes;
  Completer<void>? writing, closing;
  Object? writeError, closeError;
  void Function()? onWrite, onClose;
  @override
  Future<void> write(List<int> value) {
    writes++;
    bytes = value;
    onWrite?.call();
    if (writeError != null) throw writeError!;
    return writing?.future ?? Future.value();
  }

  @override
  Future<void> close() {
    closes++;
    onClose?.call();
    if (closeError != null) throw closeError!;
    return closing?.future ?? Future.value();
  }
}

class Session extends PythonSyntaxWorkerSession {
  Session({Input? input}) : input = input ?? Input();
  @override
  final Input input;
  final out = StreamController<List<int>>(),
      err = StreamController<List<int>>();
  final exit = Completer<int>();
  Completer<void>? starting, stopping, releasing;
  Object? startError, stopError, releaseError;
  void Function()? onStart, onStop, onRelease;
  int starts = 0, stops = 0, releases = 0;
  bool autoEndOnStop = true;
  PythonSyntaxSupervisorAsset? asset;
  @override
  Stream<List<int>> get stdout => out.stream;
  @override
  Stream<List<int>> get stderr => err.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  Future<void> start(PythonSyntaxSupervisorAsset value) {
    starts++;
    asset = value;
    onStart?.call();
    if (startError != null) throw startError!;
    return starting?.future ?? Future.value();
  }

  @override
  Future<void> requestStop() {
    stops++;
    onStop?.call();
    if (stopError != null) throw stopError!;
    return (stopping?.future ?? Future<void>.value()).then((_) async {
      if (autoEndOnStop) await end(code: 130);
    });
  }

  @override
  Future<void> release() {
    releases++;
    onRelease?.call();
    if (releaseError != null) throw releaseError!;
    return releasing?.future ?? Future.value();
  }

  Future<void> end({String? raw, int code = 0}) async {
    if (raw != null && !out.isClosed) out.add(utf8.encode(raw));
    final closing = <Future<void>>[];
    if (!out.isClosed) closing.add(out.close());
    if (!err.isClosed) closing.add(err.close());
    if (!exit.isCompleted) exit.complete(code);
    await Future.wait(closing);
  }

  void unblock() {
    for (final gate in [
      starting,
      stopping,
      releasing,
      input.writing,
      input.closing,
    ]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
    stopError = releaseError = input.closeError = null;
    onStart = onStop = onRelease = input.onWrite = input.onClose = null;
    stopping = releasing = input.closing = null;
  }
}

/// Physical writer fixture only: no pipe, interpreter or worker is started.
class SupervisorMemoryWriter implements PythonSyntaxSupervisorWriter {
  void Function()? onWrite;
  final frames = <List<int>>[];
  int closes = 0;
  Completer<void>? writing, closing;
  Object? writeError, closeError;
  @override
  Future<void> write(List<int> bytes) async {
    frames.add(List<int>.of(bytes));
    onWrite?.call();
    if (writeError != null) throw writeError!;
    await writing?.future;
  }

  @override
  Future<void> close() async {
    closes++;
    if (closeError != null) throw closeError!;
    await closing?.future;
  }

  void unblock() {
    for (final gate in [writing, closing]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
    writeError = closeError = null;
    onWrite = null;
  }
}

/// Synthetic event producer, never evidence that source was syntax-checked.
class SupervisorMemorySession extends PythonSyntaxWorkerSession {
  SupervisorMemorySession(this.events, this.writer)
    : input = PythonSyntaxSupervisorInput(writer);
  final Session events;
  final SupervisorMemoryWriter writer;
  @override
  final PythonSyntaxSupervisorInput input;
  @override
  Stream<List<int>> get stdout => events.stdout;
  @override
  Stream<List<int>> get stderr => events.stderr;
  @override
  Future<int> get exitCode => events.exitCode;
  @override
  Future<void> start(PythonSyntaxSupervisorAsset value) => events.start(value);
  @override
  Future<void> requestStop() async {
    final control = _stopInput();
    // Notify the independent owner now, even when the control writer blocks.
    // Future.sync also captures synchronous owner errors without losing control.
    final owner = Future<void>.sync(events.requestStop);
    await Future.wait([control, owner], eagerError: true);
  }

  Future<void> _stopInput() async {
    try {
      await input.requestStop();
    } on PythonSyntaxCleanupFailure {
      // Positive physical EOF is separate from child exit/cleanup evidence.
      await input.release();
    }
  }

  @override
  Future<void> release() async {
    await input.release();
    await events.release();
  }
}

/// Deliberately untrusted typed input, never an execution capability.
class ClaimedSupervisor implements PythonSyntaxSupervisorAsset {
  ClaimedSupervisor(this.sources, {this.readError});
  final Map<String, List<int>> sources;
  Object? readError;
  int reads = 0, moduleReads = 0, loaderReads = 0;
  @override
  Map<String, List<int>> get bytes {
    reads++;
    if (readError != null) throw readError!;
    return sources;
  }

  @override
  Map<String, List<int>> get moduleBytes {
    moduleReads++;
    return {
      'PRIVATE forged.py': [0],
    };
  }

  @override
  List<int> get loaderBytes {
    loaderReads++;
    throw StateError('PRIVATE forged loader');
  }

  @override
  String get bootstrapSource => throw StateError('PRIVATE forged bootstrap');

  @override
  bool get grantsExecution => true;
}

class Outcome<T> {
  Outcome(Future<T> result) {
    done = result
        .then<void>(
          (value) {
            this.value = value;
          },
          onError: (Object e) {
            error = e;
          },
        )
        .whenComplete(() {
          settled = true;
        });
  }
  late final Future<void> done;
  T? value;
  Object? error;
  bool settled = false;
}

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PythonSyntaxSupervisorAsset supervisor;
  setUpAll(() async {
    supervisor = await PythonSyntaxSupervisorAsset.load(rootBundle.load);
  });
  PythonSyntaxWorkerTransport transport(
    Session session, {
    PythonSyntaxWorkerSession Function()? factory,
    PythonSyntaxSupervisorAsset? source,
    List<Session> additional = const [],
  }) {
    final adapter = PythonSyntaxWorkerTransport(
      supervisor: source ?? supervisor,
      createSession: factory ?? () => session,
    );
    addTearDown(() async {
      for (final owned in [session, ...additional]) {
        owned.unblock();
        unawaited(owned.end(code: 130));
      }
      await adapter.dispose().timeout(const Duration(seconds: 1));
    });
    return adapter;
  }

  Map<String, List<int>> copiedSources() => {
    for (final entry in supervisor.bytes.entries)
      entry.key: List<int>.from(entry.value),
  };

  test(
    'invalid typed complete source sets refuse before any session factory work',
    () {
      for (final key in PythonSyntaxSupervisorAsset.assetPaths) {
        final changed = copiedSources();
        changed[key]![100] ^= 1;
        final oversized = copiedSources();
        oversized[key]!.add(0);
        for (final invalid in [
          copiedSources()..remove(key),
          changed,
          oversized,
          copiedSources()..['tools/extra.py'] = [0],
        ]) {
          var allocations = 0;
          final source = ClaimedSupervisor(invalid);
          expect(
            () => PythonSyntaxWorkerTransport(
              supervisor: source,
              createSession: () {
                allocations++;
                throw StateError('No external allocation is allowed');
              },
            ),
            throwsFormatException,
          );
          expect(allocations, 0);
          expect(source.reads, 1);
          expect(source.moduleReads, 0);
          expect(source.loaderReads, 0);
        }
      }
    },
  );

  test(
    'throwing typed bytes getters refuse with generic errors before allocation',
    () {
      for (final error in [
        StateError('PRIVATE /owner/sources'),
        const FormatException('PRIVATE'),
      ]) {
        var allocations = 0;
        final source = ClaimedSupervisor(copiedSources(), readError: error);
        expect(
          () => PythonSyntaxWorkerTransport(
            supervisor: source,
            createSession: () {
              allocations++;
              throw StateError('No external allocation is allowed');
            },
          ),
          throwsA(
            isA<FormatException>().having(
              (value) => value.message,
              'safe message',
              allOf(isNot(contains('PRIVATE')), isNot(contains('/owner/'))),
            ),
          ),
        );
        expect(allocations, 0);
        expect(source.reads, 1);
        expect(source.moduleReads, 0);
        expect(source.loaderReads, 0);
      }
    },
  );

  test('startup receives a fresh immutable full snapshot despite forged grants and alias changes', () async {
    final mutable = copiedSources();
    final source = ClaimedSupervisor(mutable);
    final session = Session();
    var allocations = 0;
    final adapter = transport(
      session,
      source: source,
      factory: () {
        allocations++;
        mutable.clear();
        return session;
      },
    );
    expect(allocations, 0);
    expect(source.reads, 1);
    for (final bytes in mutable.values) {
      bytes[0] ^= 1;
    }
    source.readError = StateError('PRIVATE later alias');
    session.onStart = () {
      final received = session.asset!;
      expect(received, isNot(same(source)));
      expect(received.bytes, supervisor.bytes);
      expect(
        received.bytes.keys.toList(),
        PythonSyntaxSupervisorAsset.assetPaths,
      );
      expect(received.bytes, hasLength(6));
      expect(received.moduleBytes, supervisor.moduleBytes);
      expect(
        received.moduleBytes.keys.toList(),
        PythonSyntaxSupervisorAsset.modulePaths,
      );
      expect(received.moduleBytes, hasLength(5));
      expect(received.loaderBytes, supervisor.loaderBytes);
      expect(received.grantsExecution, false);
      expect(() => received.moduleBytes.clear(), throwsUnsupportedError);
      expect(() => received.loaderBytes[0] = 0, throwsUnsupportedError);
      for (final bytes in received.moduleBytes.values) {
        expect(() => bytes[0] = 0, throwsUnsupportedError);
      }
      expect(() => received.bytes.clear(), throwsUnsupportedError);
      for (final bytes in received.bytes.values) {
        expect(() => bytes[0] = 0, throwsUnsupportedError);
      }
      expect(
        PythonSyntaxWorkerAsset.verify(
          received.bytes[PythonSyntaxWorkerAsset.assetPath]!,
        ).bytes,
        supervisor.bytes[PythonSyntaxWorkerAsset.assetPath],
      );
    };
    final result = Outcome(adapter.review(request));
    expect(allocations, 1);
    expect(session.starts, 1);
    expect(source.reads, 1);
    expect(source.moduleReads, 0);
    expect(source.loaderReads, 0);
    await session.end(raw: reply);
    await result.done;
    expect(result.error, isNull);
    expect(session.releases, 1);
    expect(session.stops, 0);
  });

  test('logical supervisor session still waits for physical and independent release', () async {
    final events = Session()..releasing = Completer<void>();
    final writer = SupervisorMemoryWriter()..closing = Completer<void>();
    final session = SupervisorMemorySession(events, writer);
    final adapter = transport(events, factory: () => session);
    addTearDown(writer.unblock);
    final result = Outcome(adapter.review(request));
    await tick();
    expect(
      writer.frames.map((bytes) => jsonDecode(utf8.decode(bytes))['kind']),
      ['request', 'eof'],
    );
    expect(writer.closes, 0);
    expect(result.settled, false);
    await events.end(raw: reply);
    await tick();
    expect(writer.closes, 1);
    expect(session.input.physicalInputReleased, false);
    expect(events.releases, 0);
    expect(result.settled, false);
    writer.closing!.complete();
    await tick();
    expect(session.input.physicalInputReleased, true);
    expect(events.releases, 1);
    expect(result.settled, false);
    events.releasing!.complete();
    await result.done;
    expect(result.error, isNull);
    expect(jsonDecode(result.value!)['status'], 'parsed');
    expect(events.stops, 0);
  });

  test(
    'composed Stop waits for pending request and never sends logical EOF',
    () async {
      final events = Session();
      final writer = SupervisorMemoryWriter()..writing = Completer<void>();
      final session = SupervisorMemorySession(events, writer);
      final adapter = transport(events, factory: () => session);
      addTearDown(writer.unblock);
      final result = Outcome(adapter.review(request));
      await tick();
      var cancelled = false;
      final cancelling = adapter.cancel().whenComplete(() {
        cancelled = true;
      });
      await tick();
      expect(writer.frames.length, 1);
      expect(events.stops, 1); // Owner notification must not join the writer.
      expect(writer.closes, 0);
      expect(cancelled, false);
      writer.writing!.complete();
      await cancelling.timeout(const Duration(seconds: 2));
      await result.done.timeout(const Duration(seconds: 2));
      expect(
        writer.frames.map((bytes) => jsonDecode(utf8.decode(bytes))['kind']),
        ['request', 'stop'],
      );
      expect(writer.closes, 1);
      expect(events.stops, 1);
      expect(events.releases, 1);
      expect(result.error, isFormatException);
    },
  );

  test('uncertain logical EOF needs positive physical fallback and explicit recovery', () async {
    final events = Session();
    final writer = SupervisorMemoryWriter();
    writer.onWrite = () {
      if (jsonDecode(utf8.decode(writer.frames.last))['kind'] == 'eof') {
        writer.writeError = StateError('PRIVATE EOF effect');
      }
    };
    final session = SupervisorMemorySession(events, writer);
    final adapter = transport(events, factory: () => session);
    addTearDown(writer.unblock);
    final result = Outcome(adapter.review(request));
    await result.done.timeout(const Duration(seconds: 2));
    expect(result.error, isA<PythonSyntaxCleanupFailure>());
    expect(writer.closes, 0);
    expect(events.releases, 0);
    expect(session.input.writeUncertain, true);
    await adapter.cancel().timeout(const Duration(seconds: 2));
    expect(
      writer.frames.map((bytes) => jsonDecode(utf8.decode(bytes))['kind']),
      ['request', 'eof'],
    );
    expect(writer.closes, 1);
    expect(events.stops, 1);
    expect(events.releases, 1);
    expect(session.input.physicalInputReleased, true);
    expect(result.error, isA<PythonSyntaxCleanupFailure>());
  });

  test(
    'uncertain Stop frame is not replayed during physical fallback',
    () async {
      final events = Session();
      final writer = SupervisorMemoryWriter();
      final session = SupervisorMemorySession(events, writer);
      final adapter = transport(events, factory: () => session);
      addTearDown(writer.unblock);
      final result = Outcome(adapter.review(request));
      await tick();
      expect(writer.frames.length, 2);
      writer.writeError = StateError('PRIVATE Stop effect');
      await adapter.cancel().timeout(const Duration(seconds: 2));
      await result.done.timeout(const Duration(seconds: 2));
      await adapter.cancel();
      expect(
        writer.frames.map((bytes) => jsonDecode(utf8.decode(bytes))['kind']),
        ['request', 'eof', 'stop'],
      );
      expect(writer.closes, 1);
      expect(events.releases, 1);
      expect(result.error, isFormatException);
    },
  );

  test(
    'failed physical input release retains composed job until explicit retry',
    () async {
      final events = Session();
      final writer = SupervisorMemoryWriter()
        ..closeError = StateError('PRIVATE close');
      final session = SupervisorMemorySession(events, writer);
      final adapter = transport(events, factory: () => session);
      addTearDown(writer.unblock);
      final result = Outcome(adapter.review(request));
      await tick();
      await events.end(raw: reply);
      await result.done.timeout(const Duration(seconds: 2));
      expect(result.error, isA<PythonSyntaxCleanupFailure>());
      expect(session.input.physicalInputReleased, false);
      expect(events.releases, 0);
      writer.closeError = null;
      await adapter.cancel().timeout(const Duration(seconds: 2));
      expect(writer.closes, 2);
      expect(events.releases, 1);
      expect(result.error, isA<PythonSyntaxCleanupFailure>());
    },
  );

  test(
    'positive physical close cannot hide failed independent session release',
    () async {
      final events = Session()
        ..releaseError = StateError('PRIVATE session release');
      final writer = SupervisorMemoryWriter();
      final session = SupervisorMemorySession(events, writer);
      final adapter = transport(events, factory: () => session);
      addTearDown(writer.unblock);
      final result = Outcome(adapter.review(request));
      await tick();
      await events.end(raw: reply);
      await result.done.timeout(const Duration(seconds: 2));
      expect(result.error, isA<PythonSyntaxCleanupFailure>());
      expect(session.input.physicalInputReleased, true);
      expect(writer.closes, 1);
      expect(events.releases, 1);
      events.releaseError = null;
      await adapter.cancel().timeout(const Duration(seconds: 2));
      expect(writer.closes, 1);
      expect(events.releases, 2);
      expect(result.error, isA<PythonSyntaxCleanupFailure>());
    },
  );

  test(
    'owner Stop failure hands off promptly while control IO remains owned',
    () async {
      final events = Session()..stopError = StateError('PRIVATE owner Stop');
      final writer = SupervisorMemoryWriter()..writing = Completer<void>();
      final session = SupervisorMemorySession(events, writer);
      final adapter = transport(events, factory: () => session);
      addTearDown(writer.unblock);
      final result = Outcome(adapter.review(request));
      await tick();
      final cancelled = expectLater(
        adapter.cancel(),
        throwsA(isA<PythonSyntaxCleanupFailure>()),
      );
      await result.done.timeout(const Duration(seconds: 2));
      await cancelled.timeout(const Duration(seconds: 2));
      expect(result.error, isA<PythonSyntaxCleanupFailure>());
      expect(events.stops, 1);
      expect(writer.writing!.isCompleted, false);
      expect(writer.closes, 0);
      expect(events.releases, 0);
      events.stopError = null;
      writer.writing!.complete();
      await adapter.cancel().timeout(const Duration(seconds: 2));
      expect(
        writer.frames.map((bytes) => jsonDecode(utf8.decode(bytes))['kind']),
        ['request', 'stop'],
      );
      expect(writer.closes, 1);
      expect(events.releases, 1);
    },
  );

  test('controller deadline retains logical session ownership and rejects late pass', () async {
    final events = Session()
      ..autoEndOnStop = false
      ..releasing = Completer<void>();
    final writer = SupervisorMemoryWriter()..writing = Completer<void>();
    final session = SupervisorMemorySession(events, writer);
    final adapter = transport(events, factory: () => session);
    addTearDown(writer.unblock);
    final controller = PythonSyntaxReviewController(
      files: request.files,
      transport: adapter,
      deadline: const Duration(milliseconds: 50),
    );
    addTearDown(() async {
      writer.unblock();
      events.unblock();
      unawaited(events.end(code: 130));
      controller.dispose();
      await tick();
      await controller.retryCleanup();
      await controller.released.timeout(const Duration(seconds: 2));
    });
    final pending = controller.check();
    await tick();
    expect(writer.frames.length, 1);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(events.stops, 1);
    expect(controller.status, contains('deadline'));
    expect(controller.busy, true);
    expect(controller.report, isNull);
    expect(writer.closes, 0);
    await controller.check();
    expect(events.starts, 1);
    await events.end(raw: reply);
    expect(controller.report, isNull);
    writer.writing!.complete();
    await tick();
    expect(events.releases, 1);
    expect(controller.busy, true);
    events.releasing!.complete();
    await pending.timeout(const Duration(seconds: 2));
    await tick();
    expect(controller.busy, false);
    expect(controller.report, isNull);
    expect(controller.lastCompletedReport, isNull);
    expect(controller.status, contains('deadline'));
    expect(
      writer.frames.map((bytes) => jsonDecode(utf8.decode(bytes))['kind']),
      ['request', 'stop'],
    );
    expect(writer.closes, 1);
  });

  test(
    'logical-session cleanup handoff preserves earlier read-only evidence',
    () async {
      final firstEvents = Session();
      final secondEvents = Session()
        ..releaseError = StateError('PRIVATE second release');
      final firstWriter = SupervisorMemoryWriter();
      final secondWriter = SupervisorMemoryWriter();
      final sessions = [
        SupervisorMemorySession(firstEvents, firstWriter),
        SupervisorMemorySession(secondEvents, secondWriter),
      ];
      var allocations = 0;
      final adapter = transport(
        firstEvents,
        factory: () => sessions[allocations++],
        additional: [secondEvents],
      );
      addTearDown(() {
        firstWriter.unblock();
        secondWriter.unblock();
      });
      final controller = PythonSyntaxReviewController(
        files: request.files,
        transport: adapter,
      );
      addTearDown(() async {
        firstWriter.unblock();
        secondWriter.unblock();
        firstEvents.unblock();
        secondEvents.unblock();
        unawaited(firstEvents.end(code: 130));
        unawaited(secondEvents.end(code: 130));
        controller.dispose();
        await tick();
        await controller.retryCleanup();
        await controller.released.timeout(const Duration(seconds: 2));
      });
      var checking = controller.check();
      await tick();
      await firstEvents.end(raw: reply);
      await checking.timeout(const Duration(seconds: 2));
      final last = controller.lastCompletedReport;
      final lastRequest = controller.lastCompletedRequest;
      expect(last!.status, PythonSyntaxStatus.parsed);
      expect(last.grantsExecution, false);
      checking = controller.check();
      await tick();
      await secondEvents.end(raw: reply);
      await checking.timeout(const Duration(seconds: 2));
      expect(controller.busy, true);
      expect(controller.cleanupRequired, true);
      expect(controller.report, isNull);
      expect(controller.lastCompletedReport, same(last));
      expect(controller.lastCompletedRequest, same(lastRequest));
      await controller.check();
      expect(allocations, 2);
      expect(secondWriter.closes, 1);
      secondEvents.releaseError = null;
      await controller.retryCleanup().timeout(const Duration(seconds: 2));
      expect(controller.busy, false);
      expect(controller.report, isNull);
      expect(controller.lastCompletedReport, same(last));
      expect(controller.lastCompletedRequest, same(lastRequest));
      expect(firstEvents.releases, 1);
      expect(secondEvents.releases, 2);
      expect(secondWriter.closes, 1);
      expect(
        secondWriter.frames.map(
          (bytes) => jsonDecode(utf8.decode(bytes))['kind'],
        ),
        ['request', 'eof'],
      );
      expect(secondEvents.stops, 0);
    },
  );

  test(
    'report waits for startup, write, EOFs, exit and independent release',
    () async {
      final session = Session()
        ..starting = Completer<void>()
        ..releasing = Completer<void>();
      session.input.writing = Completer<void>();
      session.input.closing = Completer<void>();
      final adapter = transport(session);
      final result = Outcome(adapter.review(request));
      expect(session.starts, 1);
      expect(session.input.writes, 0);
      expect(session.asset!.bytes, supervisor.bytes);
      session.starting!.complete();
      await tick();
      expect(session.input.writes, 1);
      expect(() => session.input.bytes!.add(0), throwsUnsupportedError);
      expect(
        jsonDecode(utf8.decode(session.input.bytes!))['requestDigest'],
        request.digest,
      );
      session.out.add(utf8.encode(reply));
      await Future.wait([session.out.close(), session.err.close()]);
      session.exit.complete(0);
      await tick();
      expect(result.settled, false);
      expect(session.releases, 0);
      session.input.writing!.complete();
      await tick();
      expect(session.input.closes, 1);
      expect(result.settled, false);
      session.input.closing!.complete();
      await tick();
      expect(session.releases, 1);
      expect(result.settled, false);
      session.releasing!.complete();
      await result.done;
      expect(result.error, isNull);
      expect(jsonDecode(result.value!)['status'], 'parsed');
      expect(session.stops, 0);
    },
  );

  test(
    'a reply waits for stderr EOF and independent exit after input closure',
    () async {
      final session = Session();
      final adapter = transport(session);
      final result = Outcome(adapter.review(request));
      await tick();
      expect(session.input.closes, 1);
      session.out.add(utf8.encode(reply));
      await session.out.close();
      await tick();
      expect(result.settled, false);
      expect(session.releases, 0);
      await session.err.close();
      await tick();
      expect(result.settled, false);
      session.exit.complete(0);
      await result.done;
      expect(result.error, isNull);
      expect(session.releases, 1);
    },
  );

  test('asynchronous startup failure closes unused input and releases before refusal', () async {
    final session = Session()..starting = Completer<void>();
    final adapter = transport(session);
    final result = Outcome(adapter.review(request));
    session.starting!.completeError(StateError('PRIVATE asynchronous startup'));
    await result.done;
    expect(result.error, isFormatException);
    expect(session.input.writes, 0);
    expect(session.input.closes, 1);
    expect(session.releases, 1);
    expect(session.stops, 1);
  });

  test('valid channels cannot override a failed write', () async {
    final session = Session();
    session.input.writing = Completer<void>();
    final adapter = transport(session);
    final result = Outcome(adapter.review(request));
    await tick();
    await session.end(raw: reply);
    expect(result.settled, false);
    session.input.writing!.completeError(StateError('PRIVATE write'));
    await result.done;
    expect(result.error, isFormatException);
    expect(result.error.toString(), isNot(contains('PRIVATE')));
    expect(session.input.closes, 1);
    expect(session.releases, 1);
  });

  for (final phase in ['factory', 'start', 'write', 'close']) {
    test(
      'Stop during $phase holds the same session until all work settles',
      () async {
        final session = Session();
        if (phase == 'factory') session.releasing = Completer<void>();
        if (phase == 'start') session.starting = Completer<void>();
        if (phase == 'write') session.input.writing = Completer<void>();
        if (phase == 'close') session.input.closing = Completer<void>();
        late PythonSyntaxWorkerTransport adapter;
        Outcome<void>? stopped;
        var factories = 0;
        adapter = transport(
          session,
          factory: () {
            factories++;
            if (phase == 'factory') stopped = Outcome(adapter.cancel());
            return session;
          },
        );
        final result = Outcome(adapter.review(request));
        await tick();
        stopped ??= Outcome(adapter.cancel());
        await tick();
        expect(factories, 1);
        expect(session.stops, 1);
        if (phase != 'factory') {
          expect(stopped!.settled, false);
          expect(result.settled, false);
        } else {
          expect(session.starts, 0);
        }
        final duplicate = Outcome(adapter.review(request));
        await duplicate.done;
        expect(duplicate.error, isStateError);
        if (phase == 'start') session.starting!.complete();
        if (phase == 'write') session.input.writing!.complete();
        if (phase == 'close') session.input.closing!.complete();
        if (phase == 'factory') session.releasing!.complete();
        await result.done;
        await stopped!.done;
        expect(result.error, isFormatException);
        expect(stopped!.error, isNull);
        expect(session.releases, 1);
        if (phase == 'factory' || phase == 'start') {
          expect(session.input.writes, 0);
        }
      },
    );
  }

  for (final mode in ['stderr', 'overflow', 'stream error', 'exit error']) {
    test(
      '$mode requests Stop without joining its own reader callback',
      () async {
        final session = Session();
        session.input.writing = Completer<void>();
        final adapter = transport(session);
        final result = Outcome(adapter.review(request));
        await tick();
        switch (mode) {
          case 'stderr':
            session.err.add([1]);
          case 'overflow':
            session.out.add(List.filled(16385, 32));
          case 'stream error':
            session.out.addError(StateError('PRIVATE stream'));
          case 'exit error':
            session.exit.completeError(StateError('PRIVATE exit'));
        }
        await tick();
        expect(session.stops, 1);
        expect(result.settled, false);
        session.input.writing!.complete();
        await result.done;
        expect(result.error, isFormatException);
        expect(result.error.toString(), isNot(contains('PRIVATE')));
        expect(session.releases, 1);
      },
    );
  }

  test('release failure after valid reply latches controller ownership until explicit retry', () async {
    final session = Session()..releaseError = StateError('PRIVATE release');
    final adapter = transport(session);
    final controller = PythonSyntaxReviewController(
      files: request.files,
      transport: adapter,
    );
    addTearDown(() async {
      session.unblock();
      unawaited(session.end(code: 130));
      controller.dispose();
      await tick();
      await controller.retryCleanup();
      await controller.released.timeout(const Duration(seconds: 1));
    });
    final pending = controller.check();
    await tick();
    await session.end(raw: reply);
    await pending;
    expect(controller.busy, true);
    expect(controller.cleanupRequired, true);
    expect(controller.report, isNull);
    await controller.check();
    expect(session.starts, 1);
    expect(session.releases, 1);
    expect(session.stops, 0);
    session.releaseError = null;
    await controller.retryCleanup();
    expect(controller.busy, false);
    expect(session.releases, 2);
    expect(session.stops, 0);
    expect(controller.lastCompletedReport, isNull);
  });

  test('failed input closure surfaces typed uncertainty without awaiting blocked reply', () async {
    final session = Session();
    session.input.closeError = StateError('PRIVATE EOF');
    final adapter = transport(session);
    final controller = PythonSyntaxReviewController(
      files: request.files,
      transport: adapter,
    );
    addTearDown(() async {
      session.unblock();
      unawaited(session.end(code: 130));
      controller.dispose();
      await tick();
      await controller.retryCleanup();
      await controller.released.timeout(const Duration(seconds: 1));
    });
    await controller.check();
    expect(controller.busy, true);
    expect(controller.cleanupRequired, true);
    expect(session.releases, 0);
    session.input.closeError = null;
    await controller.retryCleanup();
    expect(controller.busy, false);
    expect(session.input.closes, 2);
    expect(session.releases, 1);
    expect(controller.report, isNull);
  });

  test('failed Stop is observed and explicit retry coalesces while input remains pending', () async {
    final session = Session()..stopError = StateError('PRIVATE Stop');
    session.input.writing = Completer<void>();
    final adapter = transport(session);
    final result = Outcome(adapter.review(request));
    await tick();
    final first = Outcome(adapter.cancel());
    await first.done;
    await result.done;
    expect(first.error, isA<PythonSyntaxCleanupFailure>());
    expect(result.error, isA<PythonSyntaxCleanupFailure>());
    expect(session.stops, 1);
    session.stopError = null;
    session.stopping = Completer<void>();
    final retry = Outcome(adapter.cancel());
    final shared = Outcome(adapter.cancel());
    await tick();
    expect(session.stops, 2);
    expect(retry.settled, false);
    session.stopping!.complete();
    await tick();
    expect(retry.settled, false);
    expect(shared.settled, false);
    expect(session.releases, 0);
    session.input.writing!.complete();
    await Future.wait([retry.done, shared.done]);
    expect(retry.error, isNull);
    expect(session.releases, 1);
    expect(session.stops, 2);
  });

  test('asynchronous release failure is observed by review and concurrent disposal', () async {
    final session = Session()..releasing = Completer<void>();
    final adapter = transport(session);
    final result = Outcome(adapter.review(request));
    await tick();
    await session.end(raw: reply);
    await tick();
    final disposed = Outcome(adapter.dispose());
    session.releasing!.completeError(
      StateError('PRIVATE asynchronous release'),
    );
    await Future.wait([result.done, disposed.done]);
    expect(result.error, isA<PythonSyntaxCleanupFailure>());
    expect(disposed.error, isA<PythonSyntaxCleanupFailure>());
    expect(session.releases, 1);
    expect(session.stops, 0);
    session.releasing = null;
    await adapter.dispose();
    expect(session.releases, 2);
    expect(adapter.supported, false);
  });

  test(
    'asynchronous Stop failure keeps pending input owned until retry succeeds',
    () async {
      final session = Session()..stopping = Completer<void>();
      session.input.writing = Completer<void>();
      final adapter = transport(session);
      final result = Outcome(adapter.review(request));
      await tick();
      final stopped = Outcome(adapter.cancel());
      await tick();
      session.stopping!.completeError(StateError('PRIVATE asynchronous Stop'));
      await Future.wait([stopped.done, result.done]);
      expect(stopped.error, isA<PythonSyntaxCleanupFailure>());
      expect(result.error, isA<PythonSyntaxCleanupFailure>());
      expect(session.releases, 0);
      session.stopping = null;
      final retry = Outcome(adapter.cancel());
      session.input.writing!.complete();
      await retry.done;
      expect(retry.error, isNull);
      expect(session.stops, 2);
      expect(session.releases, 1);
    },
  );

  test('asynchronous input EOF failure uses typed ownership handoff', () async {
    final session = Session();
    session.input.closing = Completer<void>();
    final adapter = transport(session);
    final controller = PythonSyntaxReviewController(
      files: request.files,
      transport: adapter,
    );
    addTearDown(() async {
      session.unblock();
      unawaited(session.end(code: 130));
      controller.dispose();
      await tick();
      await controller.retryCleanup();
      await controller.released.timeout(const Duration(seconds: 1));
    });
    final pending = controller.check();
    await tick();
    session.input.closing!.completeError(
      StateError('PRIVATE asynchronous EOF'),
    );
    await pending;
    expect(controller.busy, true);
    expect(controller.cleanupRequired, true);
    expect(session.releases, 0);
    session.input.closing = null;
    await controller.retryCleanup();
    expect(controller.busy, false);
    expect(controller.report, isNull);
    expect(session.input.closes, 2);
    expect(session.releases, 1);
  });

  test(
    'buffered failed reply holds ownership through late EOF and shared release',
    () async {
      final session = Session()
        ..autoEndOnStop = false
        ..releasing = Completer<void>();
      final fresh = Session();
      var factories = 0;
      final adapter = transport(
        session,
        additional: [fresh],
        factory: () {
          factories++;
          return factories == 1 ? session : fresh;
        },
      );
      final result = Outcome(adapter.review(request));
      await tick();
      session.out.add(utf8.encode(reply.substring(0, 2)));
      session.exit.complete(3);
      await tick();
      expect(result.settled, false);
      expect(session.releases, 0);
      session.out.add(utf8.encode(reply));
      await session.out.close();
      await tick();
      expect(result.settled, false);
      expect(session.releases, 0);
      session.err.add(utf8.encode('Python syntax worker failed.\n'));
      await session.err.close();
      await tick();
      expect(session.releases, 1);
      expect(result.settled, false);
      final stopped = Outcome(adapter.cancel());
      await tick();
      expect(stopped.settled, false);
      expect(session.releases, 1);
      expect(session.stops, 0);
      await expectLater(adapter.review(request), throwsStateError);
      expect(factories, 1);
      session.releasing!.complete();
      await Future.wait([result.done, stopped.done]);
      expect(result.error, isFormatException);
      expect(result.value, isNull);
      expect(stopped.error, isNull);
      expect(session.input.writes, 1);
      expect(session.input.closes, 1);
      expect(session.releases, 1);
      expect(session.stops, 0);
      expect(factories, 1);
      final earlierFailure = result.error;
      final recovered = Outcome(adapter.review(request));
      await tick();
      expect(factories, 2);
      await fresh.end(raw: reply);
      await recovered.done;
      expect(recovered.error, isNull);
      expect(jsonDecode(recovered.value!)['status'], 'parsed');
      expect(jsonDecode(recovered.value!)['requestDigest'], request.digest);
      expect(result.error, same(earlierFailure));
      expect(result.value, isNull);
      expect(session.releases, 1);
      expect(session.stops, 0);
      expect(session.input.writes, 1);
      expect(session.input.closes, 1);
      expect(fresh.starts, 1);
      expect(fresh.input.writes, 1);
      expect(fresh.input.closes, 1);
      expect(fresh.releases, 1);
      expect(fresh.stops, 0);
    },
  );

  test(
    'malformed completed reply releases without signalling known terminal exit',
    () async {
      final session = Session();
      final adapter = transport(session);
      final result = Outcome(adapter.review(request));
      await tick();
      await session.end(raw: '{}\n');
      await result.done;
      expect(result.error, isFormatException);
      expect(session.releases, 1);
      expect(session.stops, 0);
    },
  );

  test(
    'pending normal release is shared with Stop and permanent disposal',
    () async {
      final session = Session()..releasing = Completer<void>();
      final adapter = transport(session);
      final result = Outcome(adapter.review(request));
      await tick();
      await session.end(raw: reply);
      await tick();
      final stopped = Outcome(adapter.cancel());
      final disposed = Outcome(adapter.dispose());
      expect(session.releases, 1);
      expect(session.stops, 0);
      session.releasing!.complete();
      await Future.wait([result.done, stopped.done, disposed.done]);
      expect(result.error, isFormatException);
      expect(stopped.error, isNull);
      expect(disposed.error, isNull);
      expect(adapter.supported, false);
      await expectLater(adapter.review(request), throwsStateError);
    },
  );

  test(
    'disposal during asynchronous start prevents later writes and is retryable',
    () async {
      final session = Session()
        ..starting = Completer<void>()
        ..releaseError = StateError('owned');
      final adapter = transport(session);
      final result = Outcome(adapter.review(request));
      final disposed = Outcome(adapter.dispose());
      await tick();
      expect(session.stops, 1);
      expect(session.input.writes, 0);
      session.starting!.complete();
      await disposed.done;
      await result.done;
      expect(disposed.error, isA<PythonSyntaxCleanupFailure>());
      expect(session.releases, 1);
      session.releaseError = null;
      await adapter.dispose();
      expect(session.releases, 2);
      expect(session.input.writes, 0);
    },
  );

  for (final phase in [
    'factory',
    'start',
    'write',
    'close',
    'stop',
    'release',
  ]) {
    test(
      '$phase callback cannot duplicate ownership or start another session',
      () async {
        final session = Session();
        late PythonSyntaxWorkerTransport adapter;
        var allocations = 0;
        final nested = <Outcome<dynamic>>[];
        void reenter() {
          nested.add(Outcome(adapter.review(request)));
          nested.add(Outcome(adapter.cancel()));
        }

        adapter = transport(
          session,
          factory: () {
            allocations++;
            if (phase == 'factory') reenter();
            return session;
          },
        );
        if (phase == 'start') session.onStart = reenter;
        if (phase == 'write') session.input.onWrite = reenter;
        if (phase == 'close') session.input.onClose = reenter;
        if (phase == 'stop') session.onStop = reenter;
        if (phase == 'release') session.onRelease = reenter;
        final result = Outcome(adapter.review(request));
        await tick();
        if (phase == 'stop') {
          final stopping = Outcome(adapter.cancel());
          nested.add(stopping);
        }
        if (phase == 'release') await session.end(raw: reply);
        await result.done;
        await Future.wait(nested.map((value) => value.done));
        expect(allocations, 1);
        expect(session.releases, 1);
        expect(session.stops, lessThanOrEqualTo(1));
        expect(result.error, isFormatException);
      },
    );
  }

  test('an inert session with borrowed input is refused without touching its owner', () async {
    final first = Session();
    final owner = transport(first);
    final passed = Outcome(owner.review(request));
    await tick();
    await first.end(raw: reply);
    await passed.done;
    final borrowed = Session(input: first.input);
    final adapter = transport(borrowed);
    final refused = Outcome(adapter.review(request));
    await refused.done;
    expect(refused.error, isFormatException);
    expect(borrowed.starts, 0);
    expect(borrowed.stops, 0);
    expect(borrowed.releases, 0);
    expect(first.input.writes, 1);
    expect(first.input.closes, 1);
  });

  test(
    'factory reentrant disposal never starts the late allocated handle',
    () async {
      final session = Session();
      late PythonSyntaxWorkerTransport adapter;
      Outcome<void>? disposed;
      adapter = transport(
        session,
        factory: () {
          disposed = Outcome(adapter.dispose());
          return session;
        },
      );
      final result = Outcome(adapter.review(request));
      await result.done;
      await disposed!.done;
      expect(result.error, isFormatException);
      expect(disposed!.error, isNull);
      expect(session.starts, 0);
      expect(session.input.writes, 0);
      expect(session.input.closes, 1);
      expect(session.releases, 1);
      expect(adapter.supported, false);
    },
  );

  test('fresh sessions preserve completed evidence through a later cleanup handoff', () async {
    final first = Session();
    final second = Session()
      ..releaseError = StateError('PRIVATE retained cleanup');
    var allocations = 0;
    final adapter = transport(
      first,
      additional: [second],
      factory: () => allocations++ == 0 ? first : second,
    );
    final controller = PythonSyntaxReviewController(
      files: request.files,
      transport: adapter,
    );
    addTearDown(() async {
      for (final session in [first, second]) {
        session.unblock();
        unawaited(session.end(code: 130));
      }
      controller.dispose();
      await tick();
      await controller.retryCleanup();
      await controller.released.timeout(const Duration(seconds: 1));
    });
    var pending = controller.check();
    await tick();
    await first.end(raw: reply);
    await pending;
    final last = controller.lastCompletedReport;
    expect(last!.status, PythonSyntaxStatus.parsed);
    pending = controller.check();
    await tick();
    await second.end(raw: reply);
    await pending;
    expect(controller.busy, true);
    expect(controller.report, isNull);
    expect(controller.lastCompletedReport, same(last));
    expect(allocations, 2);
    second.releaseError = null;
    await controller.retryCleanup();
    expect(controller.busy, false);
    expect(controller.lastCompletedReport, same(last));
    expect(first.releases, 1);
    expect(second.releases, 2);
    expect(second.stops, 0);
  });

  test('typed Stop failure retry joins late startup, both EOFs, exit and release before reuse', () async {
    final first = Session()
      ..starting = Completer<void>()
      ..releasing = Completer<void>()
      ..stopError = StateError('PRIVATE Stop')
      ..autoEndOnStop = false;
    final second = Session();
    var allocations = 0;
    final adapter = transport(
      first,
      additional: [second],
      factory: () => allocations++ == 0 ? first : second,
    );
    final controller = PythonSyntaxReviewController(
      files: request.files,
      transport: adapter,
    );
    addTearDown(() async {
      for (final session in [first, second]) {
        session.unblock();
        unawaited(session.end(code: 130));
      }
      controller.dispose();
      await tick();
      await controller.retryCleanup();
      await controller.released.timeout(const Duration(seconds: 1));
    });
    final pending = controller.check();
    controller.stop();
    await pending;
    expect(controller.busy, true);
    expect(controller.cleanupRequired, true);
    first.stopError = null;
    var retrySettled = false;
    final retry = controller.retryCleanup().whenComplete(
      () => retrySettled = true,
    );
    await tick();
    expect(retrySettled, false);
    expect(first.stops, 2);
    first.starting!.complete();
    await tick();
    expect(first.input.writes, 0);
    expect(first.input.closes, 1);
    expect(retrySettled, false);
    await first.out.close();
    await tick();
    expect(retrySettled, false);
    await first.err.close();
    await tick();
    expect(retrySettled, false);
    first.exit.complete(130);
    await tick();
    expect(first.releases, 1);
    expect(retrySettled, false);
    await controller.check();
    expect(allocations, 1);
    first.releasing!.complete();
    await retry;
    expect(controller.busy, false);
    expect(controller.cleanupRequired, false);
    expect(controller.report, isNull);
    final fresh = controller.check();
    await tick();
    await second.end(raw: reply);
    await fresh;
    expect(allocations, 2);
    expect(controller.report!.status, PythonSyntaxStatus.parsed);
  });

  test(
    'a previously released session is never borrowed or cleaned again',
    () async {
      final session = Session();
      final adapter = transport(session);
      final first = Outcome(adapter.review(request));
      await tick();
      await session.end(raw: reply);
      await first.done;
      expect(first.error, isNull);
      final second = Outcome(adapter.review(request));
      await second.done;
      expect(second.error, isFormatException);
      expect(session.starts, 1);
      expect(session.releases, 1);
      expect(session.stops, 0);
    },
  );

  test('startup and factory failures never expose private errors or skip owned release', () async {
    for (final factoryFails in [false, true]) {
      final session = Session()..startError = StateError('PRIVATE start');
      final adapter = transport(
        session,
        factory: factoryFails
            ? () => throw StateError('PRIVATE factory')
            : null,
      );
      final result = Outcome(adapter.review(request));
      await result.done;
      expect(result.error, isFormatException);
      expect(result.error.toString(), isNot(contains('PRIVATE')));
      expect(session.input.writes, 0);
      expect(session.releases, factoryFails ? 0 : 1);
    }
  });
}
