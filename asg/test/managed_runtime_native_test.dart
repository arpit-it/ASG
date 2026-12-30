// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asg/controllers/runtime_recovery_controller.dart';
import 'package:asg/models/local_model_config.dart';
import 'package:asg/models/runtime_setup.dart';
import 'package:asg/services/managed_runtime_native.dart';
import 'package:asg/services/model_inventory.dart';
import 'package:asg/services/model_settings_store.dart';
import 'package:asg/services/runtime_connection.dart';
import 'package:asg/services/runtime_host_native.dart';
import 'package:asg/services/runtime_recovery_native.dart';
import 'package:asg/services/runtime_recovery.dart' show RuntimeLaunchIdentity;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Exercise the real private control channel without contacting the model API.
// After a peer Stop even an apparently healthy endpoint must remain gated.
class _ObservedHealth extends RuntimeConnection {
  int checks = 0;

  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async {
    checks++;
    return RuntimeHealth(
      ready: true,
      idle: true,
      detail: '',
      model: config.model,
      loadedDevice: LoadedRuntimeDevice.mlxMetal,
    );
  }
}

// The controller recognizes the managed URL. Redirect every probe and
// launch to the fixture, including the preflight port reservation.
class _FixtureRecovery extends NativeRuntimeRecovery {
  _FixtureRecovery(Directory root, this.port) : super(() async => root);
  final int port;

  Future<void> Function()? beforeProbe;
  Future<void> Function()? duringIdentity;

  @override
  Future<RuntimeLaunchIdentity?> identity(String model) async {
    final result = await super.identity(model);
    final action = duringIdentity;
    duringIdentity = null;
    await action?.call();
    return result;
  }

  @override
  Future<bool> portAvailable() async {
    final bind = beforeProbe;
    beforeProbe = null;
    await bind?.call();
    try {
      final socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await socket.close();
      return true;
    } on SocketException {
      return false;
    }
  }
}

class _FixtureConnection extends RuntimeConnection {
  _FixtureConnection(this.endpoint);
  final LocalModelConfig endpoint;

  Future<void> Function()? beforeHealth;
  bool expectLoading = false;

  @override
  Future<RuntimeHealth> check(LocalModelConfig config) async {
    final bind = beforeHealth;
    beforeHealth = null;
    if (bind == null) return super.check(endpoint);
    await bind();
    if (expectLoading) return super.check(endpoint);
    final wait = Stopwatch()..start();
    while (wait.elapsed < const Duration(seconds: 5)) {
      final result = await super.check(endpoint);
      if (result.ready) return result;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('Fixture peer did not become ready during health check.');
  }
}

Future<int> _reservePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  expect(port, isNot(8765));
  return port;
}

Future<void> _checkpoint(Directory folder) async {
  await File('${folder.path}/config.json')
      .writeAsString('{"architectures":["Qwen3_5ForConditionalGeneration"]}');
  await File('${folder.path}/model.safetensors')
      .writeAsBytes(List.filled(1024, 0));
  for (final name in ['tokenizer.json', 'tokenizer_config.json']) {
    await File('${folder.path}/$name').writeAsString('{}');
  }
}

Future<
  ({
    Directory root,
    int port,
    RuntimeSetup setup,
    LocalModelConfig endpoint,
    ModelSettingsStore settings,
    _FixtureRecovery recovery,
  })
>
_savedPeer(LocalModelConfig config) async {
  final temp = await Directory.systemTemp.createTemp('asg-restore-');
  final root = Directory(await temp.resolveSymbolicLinks());
  addTearDown(() => root.delete(recursive: true));
  final folder = await Directory('${root.path}/fixture').create();
  await _checkpoint(folder);
  final port = await _reservePort();
  final endpoint = LocalModelConfig(
    model: config.model,
    baseUrl: 'http://127.0.0.1:$port/v1',
  );
  final setup = RuntimeSetup(
    python: '/usr/bin/python3',
    modelPath: folder.path,
    backend: RuntimeBackend.mlx,
  );
  SharedPreferences.setMockInitialValues({});
  final settings = ModelSettingsStore.fromPreferences(
    await SharedPreferences.getInstance(),
  );
  await settings.save(config);
  final recovery = _FixtureRecovery(root, port);
  await recovery.remember(setup, config.model, LoadedRuntimeDevice.mlxMetal);

  return (
    root: root,
    port: port,
    setup: setup,
    endpoint: endpoint,
    settings: settings,
    recovery: recovery,
  );
}

// Use the real detached bridge with a bounded synthetic loader. Never signal
// a PID. The first worker can retire itself on request after reaching Ready.
NativeRuntimeHost _bridge(
  Directory root,
  int port, {
  bool loading = false,
  bool holdLoading = false,
  bool crash = false,
  bool observeLaunches = false,
  bool missLoadingStatus = false,
}) => NativeRuntimeHost(
  port: port,
  persistent: true,
  supportDirectory: () async => root,
  loadAsset: (name) async {
    final source = await File('tools/$name').readAsString();
    if (name != 'qwen_server.py') return source;
    const entry = "if __name__ == '__main__':";
    expect(source.split(entry), hasLength(2));
    return source.replaceFirst(entry, """
import signal
signal.signal(signal.SIGALRM, signal.default_int_handler)
signal.alarm(${crash ? 2 : 35})
select_backend = lambda *args, **kwargs: 'mlx'
def load_backend(*args, **kwargs):
    if ${holdLoading ? 'True' : 'False'}:
        while not (Path(__file__).parent / 'finish-loading').exists():
            time.sleep(0.05)
    time.sleep(${loading ? 30 : 0})
    return type('Fixture', (), dict(kind='mlx', device='metal'))()

${observeLaunches ? _observeLaunches : ''}
${missLoadingStatus ? _missLoadingStatus : ''}
$entry""");
  },
);

// Drop one periodic status after launch, while leaving Stop available.
const _missLoadingStatus = """
root = Path(__file__).parent
contact = _ManagedAppLifetime.contact
def miss_once(self, *, stopping):
    if not stopping and (root / 'miss-loading').exists():
        marker = root / 'miss-loading'
        if marker.read_text() == '2':
            marker.write_text('1')
        else:
            marker.rename(root / 'missed')
        return False
    accepted = contact(self, stopping=stopping)
    if accepted and not stopping and (root / 'missed').exists():
        (root / 'missed').rename(root / 'contact-restored')
    return accepted
_ManagedAppLifetime.contact = miss_once
""";

const _observeLaunches = """
import _thread
root = Path(__file__).parent
with (root / 'launches').open('a') as log:
    log.write('started' + chr(10))

def exit_once():
    while root.is_dir():
        marker = root / 'exit-once'
        if marker.exists():
            marker.unlink()
            _thread.interrupt_main()
            return
        time.sleep(0.05)

Thread(target=exit_once, daemon=True).start()
""";

Future<void> _waitForReady(RuntimeRecoveryController controller) async {
  // The service can lose its identity just before the next status poll.
  bool verified() =>
      controller.host.ownsProcess &&
      controller.canDispatch(const LocalModelConfig(model: 'fixture'));
  if (verified()) return;
  final ready = Completer<void>();
  void changed() {
    if (verified() && !ready.isCompleted) ready.complete();
  }

  controller.addListener(changed);
  try {
    await ready.future.timeout(
      const Duration(seconds: 18),
      onTimeout: () => fail(controller.message),
    );
  } finally {
    controller.removeListener(changed);
  }
}

enum _PeerCase {
  loading('open hosts honor a peer Stop while loading'),
  restarted('a peer Stop cannot mask an unexpected exit after relaunch'),
  linked('a linked Stop acknowledgement cannot suppress recovery'),
  overlap('a second session Stop preserves the first peer Stop'),
  linkedBackup('a linked session reply cannot suppress recovery');

  const _PeerCase(this.description);
  final String description;
}

void main() {
  test(
    'a leftover Stop reply alone never grants or suppresses control',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-no-service-');
      addTearDown(() => root.delete(recursive: true));
      final private = await Directory('${root.path}/managed-12345').create();
      final notice = File('${private.path}/last-stop');
      final leftover = "${'a' * 64} ${'b' * 32} ${'c' * 64}";
      await notice.writeAsString(leftover);
      var events = 0;
      final service = ManagedRuntimeNative(
        12345,
        () async => root,
        (_) {},
        () => events++,
      );
      await service.restoreOwnership();
      expect(service.ownsProcess, isFalse);
      await expectLater(service.stop(), throwsStateError);
      expect(events, 0);
      expect(await notice.readAsString(), leftover);
    },
  );

  test(
    'startup waits for a new private receipt after a truncated record',
    () async {
      final root = await Directory.systemTemp.createTemp('asg-startup-');
      addTearDown(() => root.delete(recursive: true));
      final port = await _reservePort();
      final private = await (await root.createTemp()).rename(
        '${root.path}/managed-$port',
      );
      expect(
        (await Process.run('/bin/chmod', ['700', private.path])).exitCode,
        0,
      );
      final file = await File('${private.path}/service.json')
          .writeAsString('{"session":');
      expect((await Process.run('/bin/chmod', ['600', file.path])).exitCode, 0);
      for (final name in ['qwen_server.py', 'qwen_backends.py']) {
        await File('tools/$name').copy('${root.path}/$name');
      }
      // Publish only after a bad read and a transient filesystem failure.
      // Run the real private control channel without loading any model.
      final script = await File('${root.path}/launch.py').writeAsString("""
import os, signal, sys, time
from pathlib import Path
root = Path(__file__).resolve().parent
stage = root / 'stage'
stage.write_text('import')
sys.path.insert(0, str(root))
from qwen_server import ThreadingHTTPServer, _managed_control

signal.signal(signal.SIGALRM, signal.default_int_handler)
signal.alarm(16)
stage.write_text('wait')
while not (root / 'publish').exists():
    if not root.is_dir():
        raise SystemExit
    time.sleep(0.02)
stage.write_text('bind')
server = ThreadingHTTPServer(('127.0.0.1', $port), None)
stage.write_text('control')
_managed_control(server, os.environ.pop('ASG_MANAGED_RUNTIME_KEY'), $port).set()
stage.write_text('published')
signal.pause()
""");
      var reads = 0;
      var stops = 0;
      final service = ManagedRuntimeNative(
        port,
        () async {
          reads++;
          if (reads == 2) throw const FileSystemException();
          if (reads == 3) await File('${root.path}/publish').create();
          return root;
        },
        (_) {},
        () => stops++,
      );
      addTearDown(() async {
        if (service.ownsProcess) await service.stop();
      });
      // Use the platform interpreter independently of runner PATH and site packages.
      const python = '/usr/bin/python3';
      try {
        await service.start(python, ['-I', '-S', '-B', script.path]);
      } on StateError catch (error) {
        final stage = File('${root.path}/stage');
        final last = await stage.exists()
            ? await stage.readAsString()
            : 'launch';
        fail('$error (fixture stage $last, $reads receipt reads)');
      }
      expect(service.ownsProcess, isTrue);
      expect(stops, 0);
      await service.stop();
      expect(stops, 1);
      await service.restoreOwnership();
      expect(service.ownsProcess, isFalse);
      final released = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await released.close();
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  for (final loading in [true, false]) {
    final phase = loading ? 'loading' : 'ready';
    test(
      'a live $phase peer ends the losing launch without transferring control',
      () async {
        final root = await Directory.systemTemp.createTemp('asg-contender-');
        addTearDown(() => root.delete(recursive: true));
        final port = await _reservePort();
        // Exercise the private control channel on both Linux and macOS.
        // No model, platform-specific runtime setup or inference handler.
        for (final name in ['qwen_server.py', 'qwen_backends.py']) {
          await File('tools/$name').copy('${root.path}/$name');
        }
        final script = await File('${root.path}/peer.py').writeAsString("""
import os, signal, sys
from pathlib import Path
signal.signal(signal.SIGALRM, signal.default_int_handler)
signal.alarm(20)
sys.path.insert(0, str(Path(__file__).resolve().parent))
from qwen_server import ThreadingHTTPServer, _managed_control
server = ThreadingHTTPServer(('127.0.0.1', $port), None)
ready = _managed_control(server, os.environ.pop('ASG_MANAGED_RUNTIME_KEY'), $port)
if sys.argv[1] == 'ready':
    ready.set()
signal.pause()
""");
        final closed = Completer<void>();
        final owner = ManagedRuntimeNative(
          port,
          () async => root,
          (_) {},
          () => closed.complete(),
        );
        addTearDown(() async {
          if (owner.ownsProcess) await owner.stop();
        });
        final unexpected = File('${root.path}/duplicate');
        Future<ManagedRuntimeNative> loseLaunch(void Function() onStop) async {
          final contender = ManagedRuntimeNative(
            port,
            () async => root,
            (_) {},
            onStop,
          );
          // Record even a short-lived duplicate interpreter. It could
          // otherwise bind after Stop frees the port.
          await expectLater(
            contender
                .start('/usr/bin/python3', [
                  '-I',
                  '-S',
                  '-B',
                  '-c',
                  'import sys; open(sys.argv[1], "w").close()',
                  unexpected.path,
                ])
                .timeout(const Duration(seconds: 5)),
            throwsStateError,
          );
          expect(contender.ownsProcess, isFalse);
          expect(contender.identity, isNull);
          await expectLater(contender.stop(), throwsStateError);
          return contender;
        }

        var stops = 0;
        var delayedStops = 0;
        final starting = owner.start('/usr/bin/python3', [
          '-I',
          '-S',
          '-B',
          script.path,
          phase,
        ]);
        final concurrent = loseLaunch(() => delayedStops++);
        await starting;
        final delayed = await concurrent;
        final record = File('${root.path}/managed-$port/service.json');
        final original = await record.readAsString();
        final contender = await loseLaunch(() => stops++);
        var observedStops = 0;
        final observer = ManagedRuntimeNative(
          port,
          () async => root,
          (_) {},
          () => observedStops++,
        );
        expect(await observer.observePeer(), isTrue);
        // A missed restore must not forget a live peer. Keep the control
        // socket in place while its receipt is temporarily unavailable.
        final hidden = await record.rename('${record.path}.hidden');
        try {
          await observer.restoreOwnership();
          expect(observer.ownsProcess, isFalse);
          // A lingering socket should not incur another publication wait.
          await observer.restoreOwnership().timeout(const Duration(seconds: 2));
        } finally {
          await hidden.rename(record.path);
        }
        expect(observer.ownsProcess, isFalse);
        expect(observer.identity, isNull);
        await expectLater(observer.stop(), throwsStateError);
        expect(observedStops, 0);
        expect(await record.readAsString() == original, isTrue);
        expect(await unexpected.exists(), isFalse);
        expect(stops, 0);
        expect(delayedStops, 0);

        // Only the ordinary reconnect can restore this peer's control.
        await contender.restoreOwnership();
        expect(contender.ownsProcess, isTrue);
        expect(contender.loading, loading);
        await contender.stop();
        await closed.future.timeout(const Duration(seconds: 8));
        expect(stops, 1);
        expect(owner.ownsProcess, isFalse);

        // The other window has observed this session but has not yet
        // reconnected. Its first poll must still see the deliberate Stop,
        // even if a fresh window already started a replacement.
        final replacement = ManagedRuntimeNative(
          port,
          () async => root,
          (_) {},
          () {},
        );
        addTearDown(() async {
          if (observer.ownsProcess) await observer.stop();
          if (replacement.ownsProcess) await replacement.stop();
        });
        // The old worker stopped between the missed restore and the
        // follow-up port check. Neither path may forget that Stop.
        final args = ['-I', '-S', '-B', script.path, 'ready'];
        if (loading) {
          await replacement.start('/usr/bin/python3', args);
          expect(await observer.observePeer(), isFalse);
        } else {
          await expectLater(
            observer.start('/usr/bin/python3', args),
            throwsStateError,
          );
        }
        expect(observedStops, 1);
        expect(observer.ownsProcess, isFalse);
        await delayed.restoreOwnership();
        expect(delayedStops, 1);
        expect(delayed.ownsProcess, isFalse);
        expect(delayed.identity, isNull);
        await expectLater(delayed.stop(), throwsStateError);
        expect(replacement.ownsProcess, loading);
        if (loading) await replacement.stop();
        await delayed.restoreOwnership();
        expect(delayedStops, 1);
        expect(delayed.ownsProcess, isFalse);
      },
      skip: !Platform.isMacOS && !Platform.isLinux,
    );
  }

  test(
    'worker loss triggers one replacement and Stop lasts until a fresh launch',
    () async {
      final temp = await Directory.systemTemp.createTemp('asg-recovery-');
      final root = Directory(await temp.resolveSymbolicLinks());
      addTearDown(() => root.delete(recursive: true));
      final folder = await Directory('${root.path}/fixture').create();
      await _checkpoint(folder);
      final port = await _reservePort();
      const config = LocalModelConfig(model: 'fixture');
      final endpoint = LocalModelConfig(
        model: config.model,
        baseUrl: 'http://127.0.0.1:$port/v1',
      );
      SharedPreferences.setMockInitialValues({});
      final settings = ModelSettingsStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      await settings.save(config);
      final setup = RuntimeSetup(
        python: '/usr/bin/python3',
        modelPath: folder.path,
        backend: RuntimeBackend.mlx,
      );
      await _FixtureRecovery(
        root,
        port,
      ).remember(setup, config.model, LoadedRuntimeDevice.mlxMetal);

      RuntimeRecoveryController open() {
        final host = _bridge(root, port, observeLaunches: true);
        final controller = RuntimeRecoveryController(
          host: host,
          settings: settings,
          recovery: _FixtureRecovery(root, port),
          connection: _FixtureConnection(endpoint),
          inventory: (_) => ModelInventory.advertises(endpoint),
          interval: const Duration(milliseconds: 250),
        );
        addTearDown(() async {
          if (!controller.isDisposed) controller.dispose();
          if (host.ownsProcess) await host.stop();
        });
        controller.initialize();
        return controller;
      }

      final launches = File('${root.path}/launches');
      final controller = open();
      await _waitForReady(controller);
      expect(controller.canDispatch(config), isTrue);
      expect(await launches.readAsLines(), hasLength(1));
      final host = controller.host;
      final original = controller.service.serviceIdentity;
      expect(original, isNotNull);
      final lost = host.events.firstWhere(
        (line) => line == 'Managed runtime control closed.',
      );
      await File('${root.path}/exit-once').create(exclusive: true);
      await lost.timeout(const Duration(seconds: 12));
      await _waitForReady(controller);
      expect(controller.service.serviceIdentity, isNot(same(original)));
      expect(host.ownsProcess, isTrue);
      expect(controller.canDispatch(config), isTrue);
      await expectLater(host.start(setup, config.model), throwsStateError);
      expect(await launches.readAsLines(), hasLength(2));

      await host.stop();
      await controller.retry();
      await controller.check();
      expect(controller.phase, RecoveryPhase.stopped);
      expect(await controller.permits(config), isFalse);
      expect(await launches.readAsLines(), hasLength(2));
      controller.dispose();

      final reopened = open();
      await _waitForReady(reopened);
      expect(reopened.host.ownsProcess, isTrue);
      expect(reopened.canDispatch(config), isTrue);
      expect(await launches.readAsLines(), hasLength(3));
    },
    skip: !Platform.isMacOS,
    timeout: const Timeout(Duration(seconds: 75)),
  );

  for (final (loading, missedRestore) in const [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
      'peer Stop between control loss and reconnect, loading=$loading, '
      'missed restore=$missedRestore',
      () async {
        const config = LocalModelConfig(model: 'fixture');
        final (:root, :port, :setup, :endpoint, :settings, :recovery) =
            await _savedPeer(config);
        final host = _bridge(
          root,
          port,
          holdLoading: loading,
          observeLaunches: true,
          missLoadingStatus: true,
        );
        final peer = _bridge(root, port, observeLaunches: true);
        final controller = RuntimeRecoveryController(
          host: host,
          settings: settings,
          recovery: recovery,
          connection: _FixtureConnection(endpoint),
          inventory: (_) => ModelInventory.advertises(endpoint),
          // Advance the next recovery poll explicitly after the peer stops.
          interval: const Duration(minutes: 1),
        );
        addTearDown(() async {
          controller.dispose();
          if (peer.ownsProcess) await peer.stop();
          if (host.ownsProcess) await host.stop();
        });
        await host.start(setup, config.model);
        controller.initialize();
        await controller.check();
        final startup = Stopwatch()..start();
        while (!loading && !controller.ready && startup.elapsed.inSeconds < 8) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await controller.check();
        }
        expect(
          controller.phase,
          loading ? RecoveryPhase.loading : RecoveryPhase.ready,
        );
        final guard = controller.captureConnectionGuard(config);
        final lost = host.events.firstWhere(
          (line) => line == 'Managed runtime control closed.',
        );
        final marker = '${root.path}/miss-loading';
        await (await File('$marker.tmp').writeAsString('2')).rename(marker);
        await lost.timeout(const Duration(seconds: 12));
        expect(host.ownsProcess, isFalse);
        expect(guard(), isFalse);
        await expectLater(host.stop(), throwsStateError);

        if (missedRestore) {
          // Drop both the restore and the subsequent peer observation in
          // one complete recovery poll while the original worker is alive.
          await (await File('$marker.tmp').writeAsString('2')).rename(marker);
          await controller.check();
          expect(await File(marker).exists(), isFalse);
          expect(host.ownsProcess, isFalse);
          expect(guard(), isFalse);
          await expectLater(host.stop(), throwsStateError);
        }

        await peer.restoreOwnership();
        expect(peer.ownsProcess, isTrue);
        await peer.stop();
        final wait = Stopwatch()..start();
        while (!await recovery.portAvailable()) {
          if (wait.elapsed.inSeconds >= 5) {
            fail('Peer did not release its port');
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        if (missedRestore) {
          // Stop closes both listeners before publishing the reply. Make
          // the first read see no notice, then publish it for the next read.
          final notice = File('${root.path}/managed-$port/last-stop');
          final delayed = await notice.rename('${notice.path}.delayed');
          final original = Zone.current;
          var published = false;
          await IOOverrides.runZoned(
            controller.check,
            stat: (path) async {
              final result = await original.run(() => FileStat.stat(path));
              if (!published && path == notice.path) {
                expect(result.type, FileSystemEntityType.notFound);
                await delayed.rename(notice.path);
                published = true;
              }
              return result;
            },
          );
          expect(published, isTrue);
        } else {
          await controller.check();
        }
        expect(await File('${root.path}/launches').readAsLines(), hasLength(1));
        expect(controller.phase, RecoveryPhase.stopped);
        await controller.retry();
        expect(controller.phase, RecoveryPhase.stopped);
        expect(await controller.permits(config), isFalse);
        expect(host.ownsProcess, isFalse);
        expect(await File('${root.path}/launches').readAsLines(), hasLength(1));
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(seconds: 45)),
    );
  }

  for (final misses in [1, 2]) {
    test(
      'startup deadline survives $misses missed loading replies',
      () async {
        const config = LocalModelConfig(model: 'fixture');
        final (:root, :port, :setup, :endpoint, :settings, :recovery) =
            await _savedPeer(config);
        final host = _bridge(
          root,
          port,
          holdLoading: true,
          observeLaunches: true,
          missLoadingStatus: true,
        );
        final started = DateTime.utc(2026);
        var now = started;
        final controller = RuntimeRecoveryController(
          host: host,
          settings: settings,
          recovery: recovery,
          connection: _FixtureConnection(endpoint),
          inventory: (_) => ModelInventory.advertises(endpoint),
          interval: const Duration(milliseconds: 250),
          now: () => now,
        );
        addTearDown(() async {
          controller.dispose();
          if (host.ownsProcess) await host.stop();
        });
        await host.start(setup, config.model);
        controller.initialize();
        await controller.check();
        expect(controller.phase, RecoveryPhase.loading);
        final worker = host.serviceIdentity;
        expect(worker, isNotNull);
        now = started.add(controller.timeout - const Duration(seconds: 1));
        final guard = controller.captureConnectionGuard(config);
        final path = '${root.path}/miss-loading';
        await (await File('$path.tmp').writeAsString('$misses')).rename(path);
        final recovered = File('${root.path}/contact-restored');
        final wait = Stopwatch()..start();
        while ((!await recovered.exists() || !host.ownsProcess) &&
            wait.elapsed.inSeconds < 12) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(await recovered.exists(), isTrue);
        expect(host.ownsProcess, isTrue);
        expect(host.serviceLoading, isTrue);
        final reconnected = host.serviceIdentity;
        expect(reconnected, isNotNull);
        expect(identical(worker, reconnected), misses == 1);
        expect(guard(), misses == 1);
        expect(controller.canDispatch(config), isFalse);
        now = started.add(controller.timeout);
        await controller.check();
        expect(controller.phase, RecoveryPhase.error);
        expect(controller.message, contains('timed out'));
        expect(host.serviceIdentity, same(reconnected));
        expect(controller.canDispatch(config), isFalse);
        await controller.retry();
        expect(controller.phase, RecoveryPhase.loading);
        await File('${root.path}/finish-loading').create(exclusive: true);
        await _waitForReady(controller);
        expect(host.serviceIdentity, same(reconnected));
        expect(await File('${root.path}/launches').readAsLines(), hasLength(1));
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(seconds: 45)),
    );
  }
  for (final stop in [false, true]) {
    test(
      'Retry after restoring a loading worker respects ${stop ? 'peer Stop' : 'readiness'}',
      () async {
        const config = LocalModelConfig(model: 'fixture');
        final (:root, :port, :setup, :endpoint, :settings, :recovery) =
            await _savedPeer(config);
        final saved = settings.loadForUpdate().record;
        final peer = _bridge(
          root,
          port,
          holdLoading: true,
          observeLaunches: true,
        );
        final host = _bridge(root, port, observeLaunches: true);
        var clock = DateTime.utc(2026);
        final controller = RuntimeRecoveryController(
          host: host,
          settings: settings,
          recovery: recovery,
          connection: _FixtureConnection(endpoint),
          inventory: (_) => ModelInventory.advertises(endpoint),
          interval: const Duration(milliseconds: 250),
          now: () => clock,
        );
        addTearDown(() async {
          controller.dispose();
          if (host.ownsProcess) {
            await host.stop();
          } else if (peer.ownsProcess) {
            await peer.stop();
          }
        });

        await peer.start(setup, config.model);
        controller.initialize();
        await controller.check();
        final worker = host.serviceIdentity;
        expect(worker, isNotNull);
        expect(host.ownsProcess, isTrue);
        expect(controller.phase, RecoveryPhase.loading);
        expect(controller.canDispatch(config), isFalse);

        // Advance only the controller clock. The native bridge keeps loading
        // until the test releases it or a second window requests Stop.
        clock = clock.add(controller.timeout);
        await controller.check();
        expect(controller.phase, RecoveryPhase.error);
        expect(controller.message, contains('timed out'));
        expect(controller.canDispatch(config), isFalse);
        await controller.retry();
        expect(controller.phase, RecoveryPhase.loading);
        expect(host.serviceIdentity, same(worker));
        expect(controller.canDispatch(config), isFalse);

        if (stop) {
          final stopped = host.stopRequests.first;
          await peer.stop();
          await stopped.timeout(const Duration(seconds: 8));
          await controller.check();
          await controller.retry();
          expect(controller.phase, RecoveryPhase.stopped);
          expect(controller.canDispatch(config), isFalse);
          expect(host.ownsProcess, isFalse);
        } else {
          await File('${root.path}/finish-loading').create(exclusive: true);
          await _waitForReady(controller);
          expect(host.serviceIdentity, same(worker));
          expect(controller.canDispatch(config), isTrue);
        }
        expect(await File('${root.path}/launches').readAsLines(), hasLength(1));
        expect(settings.loadForUpdate().record, saved);
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(seconds: 45)),
    );
  }

  for (final (arrival, loading, changeLimit) in [
    for (final changed in [false, true]) ...[
      ('identity lookup', true, changed),
      ('port probe', true, changed),
      ('port probe', false, changed),
      ('health check', true, changed),
      ('health check', false, changed),
    ],
  ]) {
    test(
      'initial port collision during $arrival honors Stop, loading=$loading, changeLimit=$changeLimit',
      () async {
        const config = LocalModelConfig(model: 'fixture');
        final (:root, :port, :setup, :endpoint, :settings, :recovery) =
            await _savedPeer(config);
        final peer = _bridge(
          root,
          port,
          loading: loading,
          observeLaunches: true,
        );
        final host = _bridge(root, port, observeLaunches: true);
        final connection = _FixtureConnection(endpoint);
        final controller = RuntimeRecoveryController(
          host: host,
          settings: settings,
          recovery: recovery,
          connection: connection,
          inventory: (_) => ModelInventory.advertises(endpoint),
          interval: const Duration(minutes: 1),
        );
        addTearDown(() async {
          controller.dispose();
          if (host.ownsProcess) await host.stop();
          if (peer.ownsProcess) await peer.stop();
        });

        // The peer binds after ownership restoration and stops before
        // the next poll. Even successful health must not lose its Stop.
        Future<void> bindPeer() async {
          await peer.start(setup, config.model);
          if (changeLimit) {
            await settings.save(
              const LocalModelConfig(model: 'fixture', chatOutputTokens: 512),
            );
          }
        }

        Future<void>? scanning;
        if (arrival == 'identity lookup') {
          recovery.duringIdentity = () async {
            await bindPeer();
            if (!changeLimit) {
              // Keep setup busy when the controller resumes the poll.
              scanning = host.scan(setup.modelPath).then((value) {
                expect(value, isNotEmpty);
              });
              expect(host.working, isTrue);
            }
          };
        } else if (arrival == 'health check') {
          connection.beforeHealth = bindPeer;
          connection.expectLoading = loading;
        } else {
          recovery.beforeProbe = bindPeer;
        }
        controller.initialize();
        await controller.check();
        final afterProbe = controller.phase;
        await scanning;
        expect(peer.ownsProcess, isTrue);
        expect(host.ownsProcess, isFalse);
        expect(host.serviceIdentity, isNull);
        final dispatch = controller.canDispatch(config);
        await peer.stop();
        await controller.check();
        await controller.retry();
        expect(await File('${root.path}/launches').readAsLines(), hasLength(1));
        expect(dispatch, isFalse);
        expect(afterProbe, RecoveryPhase.checking);
        expect(controller.phase, RecoveryPhase.stopped);
        expect(await controller.permits(config), isFalse);
        expect(host.ownsProcess, isFalse);
        expect(
          settings.load().chatOutputTokens,
          changeLimit ? 512 : config.chatOutputTokens,
        );
      },
      skip: !Platform.isMacOS,
    );
  }

  for (final scenario in _PeerCase.values) {
    final loading = scenario == _PeerCase.loading;
    final linked = scenario == _PeerCase.linked;
    final linkedBackup = scenario == _PeerCase.linkedBackup;
    final overlap = scenario == _PeerCase.overlap || linkedBackup;
    test(scenario.description, () async {
      final root = await Directory.systemTemp.createTemp('asg service ');
      addTearDown(() => root.delete(recursive: true));
      final port = await _reservePort();
      await _checkpoint(root);
      NativeRuntimeHost open({bool crash = false}) =>
          _bridge(root, port, loading: loading, crash: crash);
      final first = open();
      final setup = RuntimeSetup(
        python: '/usr/bin/python3',
        modelPath: root.path,
      );
      late void Function() tick;
      if (overlap) {
        // Hold this observer's control poll until both sessions have stopped.
        await runZoned(
          () => first.start(setup, 'fixture'),
          zoneSpecification: ZoneSpecification(
            createPeriodicTimer: (_, parent, zone, period, callback) {
              final timer = parent.createPeriodicTimer(zone, period, (_) {});
              tick = () => callback(timer);
              return timer;
            },
          ),
        );
      } else {
        await first.start(setup, 'fixture');
      }
      expect(first.ownsProcess, isTrue);
      final file = File('${root.path}/managed-$port/service.json');
      final original = await file.readAsString();

      // A second app profile can see the same endpoint but has no receipt.
      // A failed Stop must leave the authenticated peer able to reconnect.
      final separate = await Directory.systemTemp.createTemp('asg peer ');
      addTearDown(() => separate.delete(recursive: true));
      final outsider = NativeRuntimeHost(
        port: port,
        persistent: true,
        supportDirectory: () async => separate,
      );
      await outsider.restoreOwnership();
      expect(outsider.ownsProcess, isFalse);
      expect(outsider.serviceIdentity, isNull);
      await expectLater(outsider.stop(), throwsStateError);
      expect(await file.readAsString() == original, isTrue);
      expect(await separate.list().isEmpty, isTrue);

      final altered = jsonDecode(original) as Map<String, dynamic>;
      altered['key'] = '0' * 64;
      await file.writeAsString(jsonEncode(altered));
      final wrong = open();
      await wrong.restoreOwnership();
      expect(wrong.ownsProcess, isFalse);
      await expectLater(wrong.stop(), throwsStateError);
      await file.writeAsString(original);
      final reopened = open();
      final restored = reopened.events.first;
      await reopened.restoreOwnership();
      expect(
        await restored.timeout(const Duration(seconds: 2)),
        contains('Reconnected'),
      );
      expect(reopened.ownsProcess, isTrue);
      expect(reopened.loading, loading);
      await expectLater(reopened.start(setup, 'fixture'), throwsStateError);
      SharedPreferences.setMockInitialValues({});
      final settings = ModelSettingsStore.fromPreferences(
        await SharedPreferences.getInstance(),
      );
      const config = LocalModelConfig(model: 'fixture');
      await settings.save(config);
      final health = _ObservedHealth();
      final observer = RuntimeRecoveryController(
        host: first,
        settings: settings,
        recovery: NativeRuntimeRecovery(() async => root),
        connection: health,
        inventory: (_) async => true,
      );
      addTearDown(() {
        if (!observer.isDisposed) observer.dispose();
      });
      observer.initialize();
      await observer.check();
      expect(
        observer.phase,
        loading ? RecoveryPhase.loading : RecoveryPhase.ready,
      );

      final originalIdentity = first.serviceIdentity;
      await first.restoreOwnership();
      expect(first.serviceIdentity, same(originalIdentity));
      var peerStops = 0;
      final listener = first.stopRequests.listen((_) => peerStops++);
      addTearDown(listener.cancel);
      final lost = first.events.firstWhere(
        (line) => line == 'Managed runtime control closed.',
      );
      // The worker may bind during another window's model scan. That
      // window hits the host port check before entering managed start.
      final scanning = open();
      var scanStops = 0;
      final scanListener = scanning.stopRequests.listen((_) => scanStops++);
      addTearDown(scanListener.cancel);
      await expectLater(
        scanning.start(setup, 'fixture'),
        throwsA(isA<SocketException>()),
      );
      expect(scanning.ownsProcess, isFalse);
      expect(scanning.serviceIdentity, isNull);
      await expectLater(scanning.stop(), throwsStateError);
      expect(scanStops, 0);
      expect(await file.readAsString() == original, isTrue);

      final stopped = reopened.stopRequests.first;
      await reopened.stop();
      await stopped.timeout(const Duration(seconds: 2));
      expect(reopened.ownsProcess, isFalse);
      await scanning.restoreOwnership();
      await scanning.restoreOwnership();
      expect(scanStops, 1);
      expect(scanning.ownsProcess, isFalse);
      expect(scanning.serviceIdentity, isNull);

      final notice = File('${file.parent.path}/last-stop');
      File retained(String receipt) {
        final id = (jsonDecode(receipt) as Map<String, dynamic>)['session'];
        return File('${file.parent.path}/stop-$id');
      }

      final key =
          (jsonDecode(original) as Map<String, dynamic>)['key'] as String;
      final reply = await notice.readAsString();
      expect(reply.contains(key), isFalse);
      final backup = retained(original);
      if (loading) {
        // An older app publishes the legacy reply alone.
        await backup.delete();
      }
      if (overlap) {
        expect(await backup.readAsString() == reply, isTrue);
        final old = DateTime(2020);
        for (var i = 0; i < 8; i++) {
          final prior = File(
            '${file.parent.path}/stop-${i.toString().padLeft(32, '0')}',
          );
          await prior.writeAsString("${'a' * 64} ${'b' * 32} ${'c' * 64}");
          await prior.setLastModified(old);
        }
        final unrelated = File('${file.parent.path}/stop-${'d' * 32}');
        final contents = 'x' * reply.length;
        await unrelated.writeAsString(contents);
        await unrelated.setLastModified(old);
        final replacement = open();
        await replacement.start(setup, 'fixture');
        await replacement.stop();
        expect(replacement.ownsProcess, isFalse);
        expect(await notice.readAsString() == reply, isFalse);
        expect(await unrelated.readAsString(), contents);
        final notices = await file.parent
            .list()
            .where((entry) => entry.uri.pathSegments.last.startsWith('stop-'))
            .length;
        expect(notices, 9); // Eight receipts and the unrelated file.
        if (linkedBackup) {
          final moved = await backup.rename('${backup.path}.delayed');
          await Link(backup.path).create(moved.path);
        }
        expect(first.ownsProcess, isTrue);
        expect(peerStops, 0);
        tick();
      }
      if (loading || linked) {
        final delayed = await notice.rename('${notice.path}.delayed');
        if (linked) {
          await Link(notice.path).create(delayed.path);
        } else {
          // The bridge closes its socket before acknowledging Stop. Hold the
          // reply back until the peer monitor observes that disconnection.
          final wait = Stopwatch()..start();
          while (identical(first.serviceIdentity, originalIdentity) &&
              wait.elapsed < const Duration(seconds: 6)) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(identical(first.serviceIdentity, originalIdentity), isFalse);
          expect(first.ownsProcess, isTrue);
          expect(peerStops, 0);
          await delayed.rename(notice.path);
        }
      }
      await lost.timeout(const Duration(seconds: 8));
      expect(first.ownsProcess, isFalse);
      expect(peerStops, linked || linkedBackup ? 0 : 1);
      if (!linked && !linkedBackup) {
        final checks = health.checks;
        await observer.check();
        await observer.retry();
        expect(await observer.permits(config), isFalse);
        expect(observer.phase, RecoveryPhase.stopped);
        expect(health.checks, checks);
      }
      observer.dispose();
      await expectLater(first.stop(), throwsStateError);

      if (loading || overlap) return;
      if (linked) {
        // A local Stop still succeeds if its notice cannot be published.
        final next = open();
        await next.start(setup, 'fixture');
        final unpublished = retained(await file.readAsString());
        final stoppedLocally = next.stopRequests.first;
        await next.stop();
        await stoppedLocally.timeout(const Duration(seconds: 2));
        expect(next.ownsProcess, isFalse);
        expect(await FileSystemEntity.isLink(notice.path), isTrue);
        expect(await unpublished.exists(), isFalse);
        return;
      }
      final fresh = open(crash: true);
      var newStops = 0;
      final laterListener = fresh.stopRequests.listen((_) => newStops++);
      addTearDown(laterListener.cancel);
      await fresh.restoreOwnership();
      expect(fresh.ownsProcess, isFalse);
      final exited = fresh.events.firstWhere(
        (line) => line == 'Managed runtime control closed.',
      );
      await fresh.start(setup, 'fixture');
      expect(fresh.ownsProcess, isTrue);

      // Even a once-valid private receipt belongs to the previous session.
      final replacement = await file.readAsString();
      expect(replacement == original, isFalse);
      // A correctly named copy of the prior session’s reply is still stale.
      await retained(replacement).writeAsString(reply);
      final stale = await (await separate.createTemp()).rename(
        '${separate.path}/managed-$port',
      );
      final receipt = await File('${stale.path}/service.json')
          .writeAsString(original);
      expect(
        (await Process.run('/bin/chmod', ['600', receipt.path])).exitCode,
        0,
      );
      await outsider.restoreOwnership();
      expect(outsider.ownsProcess, isFalse);
      await expectLater(outsider.stop(), throwsStateError);
      expect(await file.readAsString() == replacement, isTrue);
      expect(fresh.ownsProcess, isTrue);

      await exited.timeout(const Duration(seconds: 10));
      expect(fresh.ownsProcess, isFalse);
      expect(newStops, 0);
    }, skip: !Platform.isMacOS);
  }
}
