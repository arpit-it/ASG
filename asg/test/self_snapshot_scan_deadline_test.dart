// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:async';
import 'dart:io';

import 'package:asg/services/self_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

class ObservedScanDirectory implements Directory {
  ObservedScanDirectory(this.real, this.resolve, this.listed);
  final Directory real;
  final Future<String> Function(Directory) resolve;
  final Stream<FileSystemEntity> Function(Directory, bool, bool) listed;
  @override
  String get path => real.path;
  @override
  Future<String> resolveSymbolicLinks() => resolve(real);
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => listed(real, recursive, followLinks);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FaultScanSubscription implements StreamSubscription<FileSystemEntity> {
  FaultScanSubscription(this.real, this.synchronous, this.onCancel);
  final StreamSubscription<FileSystemEntity> real;
  final bool synchronous;
  final void Function(Future<void>) onCancel;
  @override
  Future<void> cancel() {
    onCancel(real.cancel());
    if (synchronous) throw StateError('PRIVATE_LIST_CANCEL');
    return Future<void>.error(StateError('PRIVATE_LIST_CANCEL'));
  }

  @override
  void pause([Future<void>? signal]) => real.pause(signal);
  @override
  void resume() => real.resume();
  @override
  bool get isPaused => real.isPaused;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FaultScanStream extends Stream<FileSystemEntity> {
  FaultScanStream(this.real, this.synchronous, this.onCancel);
  final Stream<FileSystemEntity> real;
  final bool synchronous;
  final void Function(Future<void>) onCancel;
  @override
  StreamSubscription<FileSystemEntity> listen(
    void Function(FileSystemEntity)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => FaultScanSubscription(
    real.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
    synchronous,
    onCancel,
  );
}

void main() {
  for (final delayed in [false, true]) {
    test(
      'scan ${delayed ? 'exhausted metadata budget' : 'unchanged control'}',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'asg406-scan-budget-',
        );
        final root = Directory(await temp.resolveSymbolicLinks());
        final run = Directory('${root.path}/asg-self-candidate-a1b2c3d4');
        final pending = await Directory('${run.path}/.asg-preparation-pending')
            .create(recursive: true);
        final staging = Directory('${run.path}/incomplete');
        final marker = File('${pending.path}/retained.txt');
        await marker.writeAsString('preserved');
        final real = {
          root.path: root,
          run.path: run,
          pending.path: pending,
          staging.path: staging,
        };
        final elapsed = Stopwatch()..start();
        final resolutions = <int>[];
        var released = false;
        final releasedObservation = Completer<void>();
        final delayedResults = <Future<void>>[];
        try {
          await IOOverrides.runZoned(
            () async {
              final result = inspectIncompleteSnapshots(root.path);
              if (delayed) {
                await expectLater(
                  result,
                  throwsA(anyOf(isA<StateError>(), isA<TimeoutException>())),
                );
              } else {
                expect((await result).paths, [run.path]);
              }
            },
            createDirectory: (p) => ObservedScanDirectory(
              real[p]!,
              (d) async {
                if (d.path == pending.path) {
                  resolutions.add(elapsed.elapsedMilliseconds);
                }
                return d.resolveSymbolicLinks();
              },
              (d, recursive, follow) {
                late StreamSubscription<FileSystemEntity> subscription;
                late StreamController<FileSystemEntity> stream;
                stream = StreamController<FileSystemEntity>(
                  onListen: () {
                    subscription = d
                        .list(recursive: recursive, followLinks: follow)
                        .listen(
                          stream.add,
                          onError: stream.addError,
                          onDone: stream.close,
                        );
                  },
                  onPause: () => subscription.pause(),
                  onResume: () => subscription.resume(),
                  onCancel: () async {
                    await subscription.cancel();
                    released = true;
                    if (!releasedObservation.isCompleted) {
                      releasedObservation.complete();
                    }
                  },
                );
                return stream.stream;
              },
            ),
            fseGetType: (p, follow) async {
              // The metadata is real. Only completed-result delivery is delayed, spending
              // the existing scan stopwatch budget; kernel IO is never cancelled here.
              final actual = await Zone.root.run(
                () => FileSystemEntity.type(p, followLinks: follow),
              );
              if (delayed && (p == staging.path || p == pending.path)) {
                final delivery = Future<void>.delayed(
                  const Duration(seconds: 3),
                );
                delayedResults.add(delivery);
                await delivery;
              }
              return actual;
            },
          );
          await releasedObservation.future.timeout(const Duration(seconds: 2));
          expect(await marker.readAsString(), 'preserved');
          expect(released, true);
          expect(
            resolutions,
            delayed ? isEmpty : hasLength(1),
            reason:
                'pending resolution dispatch elapsed milliseconds: $resolutions',
          );
        } finally {
          // Drain admitted completion-delivery timers before deleting the fixture;
          // caller timeout does not cancel already-started filesystem IO.
          await Future.wait(delayedResults);
          await root.delete(recursive: true);
        }
      },
      skip: Platform.isMacOS
          ? false
          : 'Native snapshot scan requires macOS; #400 acceptance deferred.',
    );
  }
  test(
    'listing EOF spends remaining scan budget after metadata wait',
    () async {
      final temp = await Directory.systemTemp.createTemp('asg406-scan-eof-');
      final root = Directory(await temp.resolveSymbolicLinks());
      final run = await Directory('${root.path}/asg-self-candidate-a1b2c3d4')
          .create();
      final marker = File('${run.path}/retained.txt');
      await marker.writeAsString('preserved');
      final originals = {root.path: root, run.path: run};
      final eofTimerDone = Completer<void>(), released = Completer<void>();
      final deliveries = <Future<void>>[];
      var eofDelivered = false;
      try {
        await IOOverrides.runZoned(
          () async {
            await expectLater(
              inspectIncompleteSnapshots(root.path),
              throwsA(anyOf(isA<StateError>(), isA<TimeoutException>())),
            );
            // This observes ordering, not an exact wall-clock return guarantee.
            expect(eofDelivered, false);
            await released.future.timeout(const Duration(seconds: 2));
          },
          createDirectory: (p) => ObservedScanDirectory(
            originals[p]!,
            (d) => d.resolveSymbolicLinks(),
            (d, recursive, follow) {
              late StreamController<FileSystemEntity> output;
              late StreamSubscription<FileSystemEntity> input;
              output = StreamController<FileSystemEntity>(
                onListen: () {
                  Timer(const Duration(seconds: 6), () {
                    eofDelivered = true;
                    unawaited(output.close());
                    eofTimerDone.complete();
                  });
                  input = d
                      .list(recursive: recursive, followLinks: follow)
                      .listen(output.add, onError: output.addError);
                },
                onPause: () => input.pause(),
                onResume: () => input.resume(),
                onCancel: () async {
                  await input.cancel();
                  if (!released.isCompleted) released.complete();
                },
              );
              return output.stream;
            },
          ),
          fseGetType: (p, follow) async {
            final actual = await Zone.root.run(
              () => FileSystemEntity.type(p, followLinks: follow),
            );
            if (p == '${run.path}/incomplete') {
              final delay = Future<void>.delayed(const Duration(seconds: 3));
              deliveries.add(delay);
              await delay;
            }
            return actual;
          },
        );
        expect(await marker.readAsString(), 'preserved');
      } finally {
        await Future.wait(deliveries);
        await eofTimerDone.future.timeout(const Duration(seconds: 8));
        await root.delete(recursive: true);
      }
    },
    skip: Platform.isMacOS
        ? false
        : 'Native snapshot scan requires macOS; #400 acceptance deferred.',
  );

  for (final synchronous in [false, true]) {
    test(
      'listing cancellation failure preserves metadata error sync=$synchronous',
      () async {
        final uncaught = <Object>[], failures = <Object>[];
        final settled = Completer<void>();
        Future<void> scenario() async {
          final temp = await Directory.systemTemp.createTemp(
            'asg406-scan-cancel-',
          );
          final root = Directory(await temp.resolveSymbolicLinks());
          final run = await Directory(
            '${root.path}/asg-self-candidate-a1b2c3d4',
          ).create();
          final marker = File('${run.path}/retained.txt');
          await marker.writeAsString('preserved');
          final released = Completer<void>();
          var cancellations = 0;
          final primary = FormatException('fixed-primary-observation');
          try {
            await IOOverrides.runZoned(
              () async {
                await expectLater(
                  inspectIncompleteSnapshots(root.path),
                  throwsA(same(primary)),
                );
                await released.future.timeout(const Duration(seconds: 2));
              },
              createDirectory: (_) => ObservedScanDirectory(
                root,
                (d) => d.resolveSymbolicLinks(),
                (d, recursive, follow) => FaultScanStream(
                  d.list(recursive: recursive, followLinks: follow),
                  synchronous,
                  (release) {
                    cancellations++;
                    unawaited(
                      release.then((_) {
                        if (!released.isCompleted) released.complete();
                      }),
                    );
                  },
                ),
              ),
              fseGetType: (_, _) => Future<FileSystemEntityType>.error(primary),
            );
            expect(cancellations, 1);
            expect(await marker.readAsString(), 'preserved');
          } finally {
            await root.delete(recursive: true);
          }
        }

        runZonedGuarded(() {
          scenario().then(
            (_) => settled.complete(),
            onError: (Object error) {
              failures.add(error);
              settled.complete();
            },
          );
        }, (error, stack) => uncaught.add(error));
        await settled.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        expect(failures, isEmpty);
        expect(uncaught, isEmpty);
      },
      skip: Platform.isMacOS
          ? false
          : 'Native snapshot scan requires macOS; #400 acceptance deferred.',
    );
  }
}
