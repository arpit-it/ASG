// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';

import '../models/local_model_config.dart';
import '../models/runtime_setup.dart';
import '../services/managed_runtime_service.dart';
import '../services/model_inventory.dart';
import '../services/model_settings_store.dart';
import '../services/runtime_connection.dart';
import '../services/runtime_host.dart';
import '../services/runtime_recovery.dart';
import 'base_controller.dart';

typedef _ConnectionIdentity = ({Uri endpoint, String model, Object? worker});

typedef _RefusalContext = ({
  _ConnectionIdentity connection,
  RuntimeSetup target,
});

enum RecoveryPhase {
  checking,
  starting,
  loading,
  connecting,
  ready,
  busy,
  stopped,
  paused,
  error,
}

/// App lifetime only. Never resume a generation, project task or outstanding edit.
class RuntimeRecoveryController extends BaseController {
  RuntimeRecoveryController({
    required this.host,
    required this.settings,
    required this.recovery,
    RuntimeConnection? connection,
    this.inventory = ModelInventory.advertises,
    this.now = DateTime.now,
    this.timeout = const Duration(minutes: 3),
    this.interval = const Duration(seconds: 4),
  }) : connection = connection ?? RuntimeConnection();

  static RuntimeRecoveryController? instance;
  final RuntimeHost host;
  final ModelSettingsStore settings;
  final RuntimeRecovery recovery;
  final RuntimeConnection connection;
  final Future<bool> Function(LocalModelConfig) inventory;
  final Duration timeout, interval;
  final DateTime Function() now;
  RecoveryPhase phase = RecoveryPhase.checking;
  String message = 'Checking local runtime…';
  _ConnectionIdentity? _verified;
  _ConnectionIdentity? _lastHealthy;
  int _generation = 0;
  Future<void>? _pending;
  _RefusalContext? _refusal;
  bool _attempted = false, _stopped = false, _manual = false;
  ManagedRuntimeService get service => host as ManagedRuntimeService;
  bool get launching => phase == RecoveryPhase.starting;
  bool get loading => _manual || launching || phase == RecoveryPhase.loading;

  void manualLaunch(bool active) {
    if (isDisposed || active == _manual) return;
    _manual = active;
    _generation++;
    if (active) {
      _set(RecoveryPhase.starting, 'Starting selected runtime…');
    } else if (_stopped) {
      // A previous Stop still blocks automatic recovery. A failed manual
      // restart can nevertheless leave an unverified process to manage.
      if (host.ownsProcess && phase == RecoveryPhase.starting) {
        _set(
          RecoveryPhase.paused,
          service.serviceIdentity == null
              ? 'Automatic recovery paused. In runtime setup, use Refresh status or Stop runtime.'
              : 'Automatic recovery paused. In runtime setup, use Connect & save when ready or Stop runtime.',
        );
      } else {
        _showStopped();
      }
    } else {
      _set(RecoveryPhase.checking, 'Checking local runtime…');
      unawaited(check());
    }
  }

  Future<void> connected(LocalModelConfig config) async {
    if (isDisposed) return;
    // Connecting elsewhere does not authorize restarting a stopped worker.
    if (_stopped && !_supportedEndpoint(config.endpoint)) return;
    _generation++;
    _stopped = false;
    _deadline = null;
    _set(RecoveryPhase.connecting, 'Verifying saved connection…');
    await _pending;
    await check();
  }

  Timer? _timer;
  StreamSubscription<void>? _stop;
  ({Object? launch, DateTime expires})? _deadline;

  // Hosts without separate launch observations retain per-worker deadlines.
  Object? _launchOf(Object? worker) =>
      worker is ManagedRuntimeObservation ? worker.launch : worker;
  bool _managed(Uri endpoint) =>
      const {'127.0.0.1', 'localhost', '::1'}.contains(endpoint.host) &&
      endpoint.port == 8765;
  bool _supportedEndpoint(Uri endpoint) =>
      _managed(endpoint) && endpoint.path == '/v1/' && endpoint.host != '::1';

  bool get ready => phase == RecoveryPhase.ready;

  // The native monitor may retire a worker without a Stop or settings change.
  // A stable null identity still allows checks against an external runtime.
  bool _sameWorker(Object? worker) =>
      identical(worker, service.serviceIdentity);

  bool _sameConnection(
    _ConnectionIdentity? observed,
    LocalModelConfig config,
  ) =>
      observed != null &&
      observed.endpoint == config.endpoint &&
      observed.model == config.model &&
      _sameWorker(observed.worker);

  bool _verifiedFor(LocalModelConfig config) =>
      _sameConnection(_verified, config);

  void _connectionChanged({bool keepHealth = false}) {
    _verified = null;
    if (!keepHealth) _lastHealthy = null;
    _set(
      RecoveryPhase.checking,
      'Runtime connection changed. Checking local runtime…',
    );
  }

  bool _matches(
    LocalModelConfig config,
    RuntimeHealth result,
    RuntimeSetup? target,
  ) =>
      result.ready &&
      result.model == config.model &&
      result.loadedDevice != null &&
      (config.model != LocalModelConfig.defaultModel ||
          result.loadedDevice == LoadedRuntimeDevice.mlxMetal) &&
      result.matchesManagedBackend(target?.backend ?? RuntimeBackend.auto) &&
      (target == null || target.modelPath == result.modelPath);

  /// Capture before health polling. An identical model on the same endpoint
  /// does not make a replacement worker part of the original observation.
  bool Function() captureConnectionGuard(LocalModelConfig config) {
    if (!_managed(config.endpoint)) return () => true;
    final generation = _generation;
    final worker = service.serviceIdentity;
    return () =>
        !isDisposed && generation == _generation && _sameWorker(worker);
  }

  // A peer may replace the saved launch during inventory or interpreter
  // verification even when the endpoint, model ID and worker are unchanged.
  Future<bool> _sameLaunch(String model, RuntimeLaunchIdentity? before) async {
    final after = await recovery.identity(model);
    return before?.setup.modelPath == after?.setup.modelPath &&
        before?.setup.python == after?.setup.python &&
        before?.setup.backend == after?.setup.backend &&
        before?.hasFingerprint == after?.hasFingerprint;
  }

  Future<bool> canConnect(LocalModelConfig config, RuntimeHealth result) async {
    if (!_managed(config.endpoint)) return true;
    if (!_supportedEndpoint(config.endpoint)) return false;
    try {
      final current = captureConnectionGuard(config);
      final identity = await recovery.identity(config.model);
      return current() &&
          result.idle &&
          _matches(config, result, identity?.setup) &&
          await inventory(config) &&
          current() &&
          await _sameLaunch(config.model, identity) &&
          current();
    } catch (_) {
      return false;
    }
  }

  Future<bool> permits(LocalModelConfig config) async {
    if (isDisposed) return false;
    try {
      if (!_managed(config.endpoint)) return true;
      if (_manual || _stopped) return false;
      // Check again between consecutive requests, even after a busy poll.
      await check();
      return canDispatch(config);
    } catch (_) {
      return false;
    }
  }

  /// Recheck an admitted request synchronously after any progress callbacks.
  /// The saved connection and observed worker must still match Ready.
  bool canDispatch(LocalModelConfig config) {
    if (isDisposed) return false;
    try {
      if (!_managed(config.endpoint)) return true;
      if (_manual || _stopped || !ready) return false;
      if (!_verifiedFor(settings.load())) {
        _connectionChanged();
        return false;
      }
      return _verifiedFor(config);
    } catch (_) {
      return false;
    }
  }

  void initialize() {
    if (_timer != null || isDisposed) return;
    _stop = service.stopRequests.listen((_) {
      _generation++;
      _stopped = true;
      _showStopped();
    });
    _timer = Timer.periodic(interval, (_) => unawaited(check()));
    unawaited(check());
  }

  void _set(RecoveryPhase next, String detail, {_RefusalContext? refusal}) {
    if (isDisposed) return;
    _refusal = refusal;
    if (phase == next && message == detail) return;
    phase = next;
    message = detail;
    update();
  }

  void _showStopped() =>
      _set(RecoveryPhase.stopped, 'Stopped. Use runtime setup to start again.');

  void _error(String reason) => _set(RecoveryPhase.error, reason);

  Future<void> retry() async {
    if (_manual || _stopped || isDisposed) return;
    // Retry only grants another attempt to the connection that requested it.
    // A pending health check can outlive a save, launch or worker replacement.
    final generation = _generation;
    try {
      final config = settings.load();
      final observed = (
        endpoint: config.endpoint,
        model: config.model,
        worker: service.serviceIdentity,
      );
      await _pending;
      if (_manual ||
          _stopped ||
          isDisposed ||
          generation != _generation ||
          !_sameConnection(observed, settings.load())) {
        return;
      }
    } catch (_) {
      if (generation == _generation) {
        _error('Cannot verify saved runtime settings. Check setup and retry.');
      }
      return;
    }
    _attempted = false;
    _deadline = null;
    _set(RecoveryPhase.checking, 'Checking local runtime…');
    await check();
  }

  Future<void> remember(
    RuntimeSetup setup,
    String model,
    LoadedRuntimeDevice device,
  ) async {
    if (isDisposed || !host.ownsProcess) return;
    _generation++;
    _stopped = false;
    _attempted = false;
    _deadline = null;
    _set(RecoveryPhase.connecting, 'Verifying managed runtime…');
    await recovery.remember(setup, model, device);
    await check();
  }

  static const _startupTimeout =
      'Runtime startup timed out. Check setup, stop or retry.';

  void _loading() {
    _lastHealthy = null;
    // A restored worker can exit during loading. Give its replacement a
    // full interval without extending the deadline on each status poll.
    final launch = _launchOf(service.serviceIdentity);
    final time = now();
    final previous = _deadline;
    final expires = previous != null && identical(previous.launch, launch)
        ? previous.expires
        : time.add(timeout);
    _deadline = (launch: launch, expires: expires);
    if (!time.isBefore(expires)) {
      _error(_startupTimeout);
    } else {
      _set(RecoveryPhase.loading, 'Loading saved model…');
    }
  }

  Future<void> check() {
    if (_manual || isDisposed) return Future.value();
    if (_stopped) {
      if (phase == RecoveryPhase.paused && !host.ownsProcess) _showStopped();
      return Future.value();
    }
    return _pending ??= _check().whenComplete(() => _pending = null);
  }

  Future<RuntimeSetup?> _trustedLaunch(String model) async {
    try {
      return await recovery.trusted(model);
    } on FormatException {
      // A changed interpreter fails fingerprint verification.
      return null;
    }
  }

  Future<void> _check() async {
    final generation = _generation;
    bool current() => !isDisposed && !_stopped && generation == _generation;
    try {
      // A quit during loading may precede the very first connection save.
      if (!host.ownsProcess) {
        await service.restoreOwnership();
        if (!current()) return;
      }
      if (service.serviceLoading) {
        _loading();
        return;
      }
      final worker = service.serviceIdentity;
      // Bound the poll completing startup, not fresh checks after a timeout
      // or the next worker's readiness on the same endpoint.
      final deadline = phase == RecoveryPhase.loading ? _deadline : null;
      bool startupExpired() {
        if (deadline == null ||
            !identical(deadline.launch, _launchOf(worker)) ||
            now().isBefore(deadline.expires)) {
          return false;
        }
        _error(_startupTimeout);
        return true;
      }

      final saved = settings.loadForUpdate();
      final config = saved.config;
      final observed = (
        endpoint: config.endpoint,
        model: config.model,
        worker: worker,
      );
      final attemptedBeforeCheck = _attempted;
      bool valid() {
        if (!current()) return false;
        final latest = _sameWorker(worker) ? settings.loadForUpdate() : null;
        if (latest != null && latest.record == saved.record) return true;
        // These checks precede host.start. A superseded scan must not
        // consume this launch or clear a failure from an earlier attempt.
        _attempted = attemptedBeforeCheck;
        // A preference save retires this poll. Keep the remedy from a prior
        // offline refusal on the same connection until a fresh check.
        final refused = _refusal?.connection;
        if (latest != null &&
            !host.ownsProcess &&
            _sameConnection(refused, config) &&
            _sameConnection(refused, latest.config)) {
          return false;
        }
        // A chat-only edit invalidates this poll, but the same worker still
        // owes its first verification within the original startup deadline.
        if (latest != null &&
            host.ownsProcess &&
            deadline != null &&
            identical(deadline.launch, _launchOf(worker)) &&
            _sameConnection(observed, latest.config)) {
          _verified = null;
          _set(RecoveryPhase.loading, 'Rechecking saved model…');
          return false;
        }
        // A chat preference save retires this poll, but the same managed
        // model has already loaded. Keep that fact for Retry, never dispatch.
        _connectionChanged(
          keepHealth:
              latest != null &&
              host.ownsProcess &&
              _sameConnection(_lastHealthy, config) &&
              _sameConnection(_lastHealthy, latest.config),
        );
        return false;
      }

      if (ready && !_verifiedFor(config)) {
        _connectionChanged();
        if (!valid()) return;
      }
      if (!_supportedEndpoint(config.endpoint)) {
        _error('Choose a local model in runtime setup.');
        return;
      }

      // A loading peer can time out health. A chat preference save would
      // retire this poll before the port probe, so check for its Stop now.
      // Readiness and startup still require the full snapshot in valid().
      bool shouldObservePeer({required bool checkIfUnchanged}) {
        if (!current() || !_sameWorker(worker) || host.ownsProcess) {
          return false;
        }
        final latest = settings.loadForUpdate();
        if (latest.record == saved.record) return checkIfUnchanged;
        return latest.config.endpoint == config.endpoint &&
            latest.config.model == config.model;
      }

      const waitingForSetup = 'Waiting for runtime setup…';
      void waitForPeer() {
        _verified = null;
        _set(
          RecoveryPhase.checking,
          host.working ? waitingForSetup : 'Checking the local service…',
        );
      }

      final result = await connection.check(config);
      // A previously admitted request may finish preparing during the next
      // await. Retire Ready immediately when health no longer allows dispatch.
      if (current() &&
          ready &&
          (!result.ready || !result.idle || result.requestActive)) {
        _verified = null;
        _set(RecoveryPhase.checking, 'Checking the local service…');
      }
      // A managed peer can appear after restore and answer health as if
      // it were an external service. Preserve its Stop before dispatch.
      final peerObserved =
          shouldObservePeer(checkIfUnchanged: result.ready) &&
          await service.observePeer();
      if (!valid()) return;
      if (peerObserved) {
        waitForPeer();
        return;
      }
      final identity = saved.record == null
          ? null
          : await recovery.identity(config.model);
      // Setup, a previous launch attempt or a preference save can skip the
      // port probe. Remember a loading peer before retiring this poll.
      if (!result.ready &&
          shouldObservePeer(checkIfUnchanged: host.working || _attempted) &&
          await service.observePeer()) {
        if (valid()) waitForPeer();
        return;
      }
      final target = identity?.setup;
      const reconnectOnly =
          'Automatic startup is off. Start with an absolute Python path in Runtime setup when the port is free.';
      if (!valid()) return;
      if (result.ready) {
        if (!_matches(config, result, target)) {
          _error('Different model, checkpoint or device. Check runtime setup.');
          return;
        }
        // Even before the first idle inventory check, matching health means
        // this worker has loaded. Only full verification admits dispatch.
        if (host.ownsProcess && worker != null) _lastHealthy = observed;
        if (result.requestActive) {
          _set(RecoveryPhase.busy, 'Local model busy.');
          return;
        }
        if (startupExpired()) return;
        if (!ready) {
          _set(RecoveryPhase.connecting, 'Verifying model inventory…');
          if (!valid()) return;
        }
        final advertised = result.idle && await inventory(config);
        if (!valid()) return;
        if (!advertised) {
          _error('Cannot verify an idle model and matching inventory. Retry.');
          return;
        }
        if (saved.record != null) {
          final unchanged = await _sameLaunch(config.model, identity);
          if (!valid()) return;
          if (!unchanged) {
            _connectionChanged();
            return;
          }
        }
        if (startupExpired()) return;
        _verified = observed;
        _attempted = false;
        _deadline = null;
        final status =
            'Ready · ${config.model} · ${result.loadedDevice!.label}';
        // A saved connection can reach a worker owned by a different
        // profile. Only this profile's launch record enables cold startup.
        final needsSetup = saved.record != null && target == null;
        _set(
          RecoveryPhase.ready,
          needsSetup
              ? '$status. Automatic startup is off. Start once in Runtime setup when the port is free.'
              : identity?.hasFingerprint == false
              ? '$status. $reconnectOnly'
              : status,
        );
        return;
      }
      _verified = null;
      if (host.ownsProcess) {
        if (_sameConnection(_lastHealthy, config)) {
          _error(
            'Runtime health check failed. Check the connection and retry.',
          );
        } else {
          _loading();
        }
        return;
      }
      if (target == null) {
        _error(
          'Start the saved model once in setup to enable automatic startup.',
        );
        return;
      }
      if (identity?.hasFingerprint == false) {
        _error(reconnectOnly);
        return;
      }
      if (_attempted) {
        // Polling an offline endpoint adds no new information about a
        // rejected launch. Keep the remedy until its context changes.
        final refusal = _refusal;
        if (refusal != null &&
            _sameConnection(refusal.connection, config) &&
            refusal.target.modelPath == target.modelPath &&
            refusal.target.python == target.python &&
            refusal.target.backend == target.backend) {
          return;
        }
        _error('Runtime disconnected. Check setup and retry.');
        return;
      }
      // Setup can take the host from a listener or during a launch check.
      // Leave the attempt available only if setup prevented the operation.
      bool canProceed() {
        if (!valid() || host.ownsProcess) return false;
        if (!host.working) return true;
        _attempted = attemptedBeforeCheck;
        _set(RecoveryPhase.checking, waitingForSetup);
        return false;
      }

      if (!canProceed()) return;
      if (!await recovery.portAvailable()) {
        // A peer that bound after the health check can Stop before the next
        // poll. Remember it now, leaving ownership and readiness to that poll.
        final observed =
            shouldObservePeer(checkIfUnchanged: true) &&
            await service.observePeer();
        if (!canProceed()) return;
        if (observed) {
          waitForPeer();
        } else {
          _error('Local port occupied. Check the service before retrying.');
        }
        return;
      }
      if (!canProceed()) return;
      _set(RecoveryPhase.starting, 'Starting saved runtime…');
      if (!canProceed()) return;
      _attempted = true;
      void refuse(String detail) => _set(
        RecoveryPhase.error,
        detail,
        refusal: (connection: observed, target: target),
      );
      const checkpointChanged =
          'Saved checkpoint changed. Scan and select it again.';
      final List<ModelCandidate> candidates;
      final RuntimeSetup? verifiedLaunch;
      final bool launchUnchanged;
      try {
        try {
          candidates = await host.scan(target.modelPath);
        } on FormatException {
          // A moved folder or missing config.json fails the native scan
          // before it can return candidates. Never expose the host error.
          if (valid()) refuse(checkpointChanged);
          return;
        }
        if (!valid()) return;
        verifiedLaunch = await _trustedLaunch(config.model);
        if (!valid()) return;
        launchUnchanged =
            verifiedLaunch != null && await _sameLaunch(config.model, identity);
      } catch (_) {
        // A superseded preflight must not consume the next connection's
        // attempt. Never refund an attempt once host.start has been called.
        if (!valid()) return;
        rethrow;
      }
      if (!valid()) return;
      final trusted = verifiedLaunch;
      if (trusted == null ||
          !launchUnchanged ||
          trusted.modelPath != target.modelPath ||
          trusted.python != target.python ||
          trusted.backend != target.backend ||
          (config.model == LocalModelConfig.defaultModel &&
              trusted.backend != RuntimeBackend.mlx)) {
        refuse('Saved runtime changed. Check setup and retry.');
        return;
      }
      final exact = candidates.where(
        (c) => c.path == trusted.modelPath && c.name == config.model,
      );
      if (exact.length != 1 ||
          !exact.single.supported ||
          exact.single.formatIssue(trusted.backend) != null) {
        refuse(checkpointChanged);
        return;
      }
      if (!canProceed()) return;
      try {
        await host.start(trusted, config.model);
      } catch (_) {
        // A second app can win the port after preflight. Keep the attempt
        // spent and let the next normal poll verify ownership and readiness.
        // An occupied port alone grants neither control nor dispatch.
        if (!current()) return;
        final available = await recovery.portAvailable();
        if (!current()) return;
        if (!available) {
          _set(RecoveryPhase.checking, 'Checking the local service…');
        } else if (!_sameConnection(
          observed,
          settings.loadForUpdate().config,
        )) {
          // The attempt was spent. Never apply valid()'s pre-launch refund here.
          _connectionChanged();
        } else {
          refuse(
            'Could not start runtime. Check Python and the checkpoint, then retry.',
          );
        }
        return;
      }
      if (!current()) {
        if (_stopped && host.ownsProcess) await host.stop();
        return;
      }
      _loading();
    } catch (_) {
      if (current()) {
        _error(
          'Could not restore runtime. Check Python, checkpoint and port, then retry.',
        );
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_stop?.cancel());
    connection.close();
    super.dispose();
  }
}
