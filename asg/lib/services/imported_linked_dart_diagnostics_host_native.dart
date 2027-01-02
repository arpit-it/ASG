// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'dart:typed_data';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../models/imported_dart_support_manifest.dart';
import '../models/imported_linked_commit_edit_comparison_observation.dart';
import '../models/imported_joint_dart_diagnostics.dart';
import '../models/imported_linked_dart_diagnostics.dart';
import '../models/original_dart_staging_request.dart';
import '../models/structured_proposal_json.dart'
    show rejectDuplicateJsonMembers;
import '../models/imported_linked_dart_bootstrap_launch.dart';
import 'imported_linked_dart_bootstrap_entry.dart';
import 'imported_linked_dart_diagnostics_host.dart';
import 'imported_linked_commit_edit_comparison_host.dart';
import 'imported_linked_commit_edit_comparison_host_native.dart';

part 'imported_linked_dart_native_resources.dart';

// Shared pre-creation scope admission. The returned labels are current native
// continuity only; the diagnostic guard separately binds its owner/request.

extension _ParentCarrier on OriginalDartStagingRequest {
  bool get _isJoint => this is JointDartStagingRequest;
  ImportedLinkedDartDiagnosticsRequest get _linkedOnly => switch (this) {
    LinkedDartStagingRequest(:final request) => request,
    JointDartStagingRequest() => throw StateError('Joint parent-only purpose'),
  };
  ImportedDartSupportManifest? get supportManifest => switch (this) {
    LinkedDartStagingRequest(:final request) => request.supportManifest,
    JointDartStagingRequest() => null,
  };
}

ImportedLinkedDartTransportPayload _parentCapturePayload({
  required ImportedLinkedDartWorkspaceLaunch launch,
  required OriginalDartStagingRequest request,
  required Map<String, String> assets,
}) => switch (request) {
  LinkedDartStagingRequest(:final request) =>
    ImportedLinkedDartTransportPayload.capture(
      launch: launch,
      request: request,
      assets: assets,
    ),
  JointDartStagingRequest(:final request) =>
    ImportedLinkedDartTransportPayload.captureJoint(
      launch: launch,
      request: request,
      assets: assets,
    ),
};

void _requireOriginalParentPreparation(
  OriginalDartStagingRequest request,
  _NativeSealedHandoffInput? sealed,
  String? nonce,
  bool sourceOnly,
) {
  if (request._isJoint) {
    if (!sourceOnly ||
        sealed == null ||
        nonce == null ||
        sealed.nonce != nonce ||
        sealed.budget <= 0 ||
        sealed.budget > 30000) {
      throw const FormatException(
        'Joint original parent preparation unavailable.',
      );
    }
    final names = ImportedLinkedDartBootstrapLaunch.names;
    if (sealed.assets.length != names.length ||
        !names.every(sealed.assets.containsKey)) {
      throw const FormatException('Joint original assets unavailable.');
    }
    var total = 0;
    for (final text in sealed.assets.values) {
      if (text.length > 1048576) {
        throw const FormatException('Joint original asset bound.');
      }
      final bytes = utf8.encode(text);
      if (bytes.isEmpty ||
          bytes.length > 1048576 ||
          utf8.decode(bytes) != text) {
        throw const FormatException('Joint original asset bound.');
      }
      total += bytes.length;
    }
    if (total > 4194304) {
      throw const FormatException('Joint original asset aggregate.');
    }
  }
  if (sourceOnly && nonce == null) throw const FormatException();
  if (nonce != null &&
      ((sourceOnly
              ? request.supportManifest != null
              : request.supportManifest == null) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(nonce) ||
          nonce == '0' * 32)) {
    throw const FormatException('Invalid original staging preparation.');
  }
}

@visibleForTesting
abstract final class ImportedDartOriginalParentPolicy {
  // Data-only wire seams. No endpoint/process/epoch/retirement ACK is created.
  static String markerWireForTesting(String expectedReady, String terminal) {
    final wire = _NativeMarkerExchange._(expectedReady);
    wire.add(utf8.encode(expectedReady));
    wire.beginRelease();
    wire.noteWriteComplete();
    wire.noteEOFClosed();
    wire.add(utf8.encode(terminal));
    wire.finish();
    return wire.terminal!.status;
  }

  static String markerUnreleasedWireForTesting(
    String expectedReady,
    String terminal,
  ) {
    final wire = _NativeMarkerExchange._(expectedReady);
    wire.add(utf8.encode(terminal));
    wire.finish();
    return wire.terminal!.status;
  }

  static String markerWithoutEOFForTesting(
    String expectedReady,
    String terminal,
  ) {
    final wire = _NativeMarkerExchange._(expectedReady);
    wire.add(utf8.encode(expectedReady));
    wire.beginRelease();
    wire.noteWriteComplete();
    wire.add(utf8.encode(terminal));
    wire.finish();
    return wire.terminal!.status;
  }

  static void requireMarkerPurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) => _requireOriginalParentPurpose(
    request,
    _NativeFixedProgram.values.singleWhere((v) => v.name == program),
    jointPurpose: _JointOriginalPrecheckPurpose.markerProbe,
    sourceOnly: sourceOnly,
    preparesWorkspace: preparesWorkspace,
    preparesAnalyzerInputs: preparesAnalyzerInputs,
    reviewsPublishers: reviewsPublishers,
    handshakesAnalyzer: handshakesAnalyzer,
    diagnosesSelectedFile: diagnosesSelectedFile,
  );

  static void attemptUnpreparedMarkerSeal(OriginalDartStagingRequest request) {
    final owner = ImportedLinkedDartWorkspaceDirectories();
    final issuer = Object();
    final pipes = ImportedLinkedDartOwnedPipes._parentOriginal(
      request: request,
      issuer: issuer,
      checkOwner: () {
        throw StateError('No native/effect callback may run.');
      },
    );
    _JointOutputInputSeal._mintMarker(request, issuer, pipes, owner, Object());
  }

  // Pure metadata consistency only. Cannot mint a guard, handle or ACK.
  static void markerFinalStampForTesting(
    List<int> creator,
    List<int> before,
    List<int> after,
    List<int> finalHeld,
  ) {
    _Stamp data(List<int> value) {
      if (value.length != 9) throw const FormatException('Stamp geometry.');
      return _Stamp(
        value[0],
        value[1],
        value[3],
        value[2],
        value[4],
        '${value[5]}:0',
        '${value[6]}:0',
        value[7],
        value[8],
      );
    }

    _requireMarkerFinalStamp(
      data(creator),
      data(before),
      data(after),
      data(finalHeld),
    );
  }

  static bool markerEntryLatchForTesting(
    List<int> creator,
    List<int> current,
    List<String> names,
  ) {
    _Stamp data(List<int> value) {
      if (value.length != 9) throw const FormatException('Stamp geometry.');
      return _Stamp(
        value[0],
        value[1],
        value[3],
        value[2],
        value[4],
        '${value[5]}:0',
        '${value[6]}:0',
        value[7],
        value[8],
      );
    }

    final latch = _NativeMarkerEntryLatch();
    try {
      latch.enter(data(creator), data(current), names);
    } catch (_) {
      if (latch.entered) throw StateError('Invalid entry latched.');
      rethrow;
    }
    return latch.entered; // Pure DATA only; no guard/epoch/ACK is minted.
  }

  static void markerOriginBindingsForTesting(
    int foreignField, {
    bool retiredEpoch = false,
  }) {
    final original = List<Object>.generate(6, (_) => Object());
    final current = [...original];
    if (foreignField >= 0 && foreignField < 6) current[foreignField] = Object();
    final binding = _NativeMarkerOriginBindings(
      original[0],
      original[1],
      original[2],
      original[3],
      original[4],
      original[5],
      'fixed',
    );
    binding.requireExact(
      current[0],
      current[1],
      current[2],
      current[3],
      retiredEpoch ? null : current[4],
      current[5],
      foreignField == 6 ? 'foreign' : 'fixed',
    );
  }

  static String pipeInodeForTesting(int native) =>
      _jointOutputNativePipeInode(native);
  static List<String> get programs =>
      List.unmodifiable(_NativeFixedProgram.values.map((v) => v.name));
  // Pure labels only. Never construct a call, owner or seal for a policy test.
  static (String, String, String)? checkJointReleaseForTesting(
    String program,
    String? release,
  ) {
    final purpose = _JointOriginalPrecheckPurpose.values.singleWhere(
      (value) => value.program.name == program,
    );
    final supplied = release == null
        ? null
        : _JointPrivateReleasePurpose.values.byName(release);
    purpose.requireRelease(supplied);
    return supplied == null
        ? null
        : (supplied.carrierScope, supplied.scope, supplied.action);
  }

  static void requirePurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) {
    final selected = _NativeFixedProgram.values.singleWhere(
      (v) => v.name == program,
    );
    _requireOriginalParentPurpose(
      request,
      selected,
      sourceOnly: sourceOnly,
      preparesWorkspace: preparesWorkspace,
      preparesAnalyzerInputs: preparesAnalyzerInputs,
      reviewsPublishers: reviewsPublishers,
      handshakesAnalyzer: handshakesAnalyzer,
      diagnosesSelectedFile: diagnosesSelectedFile,
    );
  }

  static void requireOutputReleasePurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) => _requireOriginalParentPurpose(
    request,
    _NativeFixedProgram.values.singleWhere((v) => v.name == program),
    jointPurpose: _JointOriginalPrecheckPurpose.outputRelease,
    sourceOnly: sourceOnly,
    preparesWorkspace: preparesWorkspace,
    preparesAnalyzerInputs: preparesAnalyzerInputs,
    reviewsPublishers: reviewsPublishers,
    handshakesAnalyzer: handshakesAnalyzer,
    diagnosesSelectedFile: diagnosesSelectedFile,
  );
  static void attemptUnpreparedOutputSeal(OriginalDartStagingRequest request) {
    final owner = ImportedLinkedDartWorkspaceDirectories();
    final issuer = Object();
    final pipes = ImportedLinkedDartOwnedPipes._parentOriginal(
      request: request,
      issuer: issuer,
      checkOwner: () {
        throw StateError('No native/effect callback may run.');
      },
    );
    _JointOutputInputSeal._mint(request, issuer, pipes, owner, Object());
  }

  static String outputReleaseFrame({
    required OriginalDartStagingRequest request,
    required String context,
    required int child,
    required String nonce,
    required List<int> transport,
    required List<int> workspace,
    required List<int> staging,
    required bool ready,
  }) => _jointOutputReleaseFrame(
    request,
    context,
    child,
    nonce,
    transport,
    workspace,
    staging,
    ready: ready,
  );

  static void requireCapturedPurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) {
    _requireOriginalParentPurpose(
      request,
      _NativeFixedProgram.values.singleWhere((v) => v.name == program),
      jointPurpose: _JointOriginalPrecheckPurpose.capturedSnapshot,
      sourceOnly: sourceOnly,
      preparesWorkspace: preparesWorkspace,
      preparesAnalyzerInputs: preparesAnalyzerInputs,
      reviewsPublishers: reviewsPublishers,
      handshakesAnalyzer: handshakesAnalyzer,
      diagnosesSelectedFile: diagnosesSelectedFile,
    );
  }

  static void requireReadonlyCapsulePurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) {
    _requireOriginalParentPurpose(
      request,
      _NativeFixedProgram.values.singleWhere((v) => v.name == program),
      jointPurpose: _JointOriginalPrecheckPurpose.readonlyCapsule,
      sourceOnly: sourceOnly,
      preparesWorkspace: preparesWorkspace,
      preparesAnalyzerInputs: preparesAnalyzerInputs,
      reviewsPublishers: reviewsPublishers,
      handshakesAnalyzer: handshakesAnalyzer,
      diagnosesSelectedFile: diagnosesSelectedFile,
    );
  }

  static void requireCapturedSdkReadPurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) {
    _requireOriginalParentPurpose(
      request,
      _NativeFixedProgram.values.singleWhere((v) => v.name == program),
      jointPurpose: _JointOriginalPrecheckPurpose.sdkRead,
      sourceOnly: sourceOnly,
      preparesWorkspace: preparesWorkspace,
      preparesAnalyzerInputs: preparesAnalyzerInputs,
      reviewsPublishers: reviewsPublishers,
      handshakesAnalyzer: handshakesAnalyzer,
      diagnosesSelectedFile: diagnosesSelectedFile,
    );
  }

  static void requireInputCustodyPurpose({
    required OriginalDartStagingRequest request,
    required String program,
    required bool sourceOnly,
    bool preparesWorkspace = false,
    bool preparesAnalyzerInputs = false,
    bool reviewsPublishers = false,
    bool handshakesAnalyzer = false,
    bool diagnosesSelectedFile = false,
  }) {
    _requireOriginalParentPurpose(
      request,
      _NativeFixedProgram.values.singleWhere((v) => v.name == program),
      jointPurpose: _JointOriginalPrecheckPurpose.inputCustody,
      sourceOnly: sourceOnly,
      preparesWorkspace: preparesWorkspace,
      preparesAnalyzerInputs: preparesAnalyzerInputs,
      reviewsPublishers: reviewsPublishers,
      handshakesAnalyzer: handshakesAnalyzer,
      diagnosesSelectedFile: diagnosesSelectedFile,
    );
  }

  static String capturedFrame({
    required OriginalDartStagingRequest request,
    required String context,
    required int child,
    required String nonce,
    required List<int> transport,
    required List<int> workspace,
    required List<int> staging,
  }) => _jointCapturedPrecheckFrame(
    request,
    context,
    child,
    nonce,
    transport,
    workspace,
    staging,
  );
  static String readonlyCapsuleFrame({
    required OriginalDartStagingRequest request,
    required String context,
    required int child,
    required String nonce,
    required List<int> transport,
    required List<int> workspace,
    required List<int> staging,
  }) => _jointCapturedPrecheckFrame(
    request,
    context,
    child,
    nonce,
    transport,
    workspace,
    staging,
    _JointOriginalPrecheckPurpose.readonlyCapsule,
  );
  static String capturedSdkReadFrame({
    required OriginalDartStagingRequest request,
    required String context,
    required int child,
    required String nonce,
    required List<int> transport,
    required List<int> workspace,
    required List<int> staging,
  }) => _jointCapturedPrecheckFrame(
    request,
    context,
    child,
    nonce,
    transport,
    workspace,
    staging,
    _JointOriginalPrecheckPurpose.sdkRead,
  );
  static String inputCustodyFrame({
    required OriginalDartStagingRequest request,
    required String context,
    required int child,
    required String nonce,
    required List<int> transport,
    required List<int> workspace,
    required List<int> staging,
  }) => _jointCapturedPrecheckFrame(
    request,
    context,
    child,
    nonce,
    transport,
    workspace,
    staging,
    _JointOriginalPrecheckPurpose.inputCustody,
  );
  static bool acceptCapturedFrame({
    required String expected,
    required String actual,
  }) {
    final frame = ImportedLinkedDartNativeMetadataFrame._(expected, 2048);
    frame.add(Uint8List.fromList(utf8.encode(actual)));
    return frame.complete;
  }

  static void requirePreparation({
    required OriginalDartStagingRequest request,
    required bool hasSealed,
    required String? nonce,
    required bool sourceOnly,
    required Map<String, String> assets,
    int budgetMilliseconds = 1000,
  }) {
    final seal = request._isJoint
        ? _NativeSealedHandoffInput.joint
        : _NativeSealedHandoffInput.new;
    _requireOriginalParentPreparation(
      request,
      hasSealed ? seal(nonce ?? '', assets, budgetMilliseconds) : null,
      nonce,
      sourceOnly,
    );
  }
}

Future<(Directory, _Stamp, void Function())> _admitNativeTempParent(
  ImportedLinkedDartSdkReviewRequest request,
  String python,
  void Function() check,
) => _admitOriginalParentScope(
  OriginalDartStagingScope(
    protectedRoots: request.comparison.protectedRoots,
    originalDestination: request.comparison.originalDestination,
    proposedDestination: request.comparison.proposedDestination,
    sdkRoot: request.sdkRoot,
  ),
  request.python,
  python,
  check,
);
Future<(Directory, _Stamp, void Function())> _admitOriginalParentScope(
  OriginalDartStagingScope scope,
  String configuredPython,
  String python,
  void Function() check,
) async {
  check();
  final protectedLabels = {
    ...scope.protectedRoots,
    scope.originalDestination,
    scope.proposedDestination,
    scope.sdkRoot,
    path.dirname(python),
    path.dirname(configuredPython),
  };
  final protected = <String, (String, _Stamp)>{};
  for (final label in protectedLabels) {
    final canonical = Directory(label).resolveSymbolicLinksSync();
    final stamp = _Stamp.read(canonical);
    if (stamp.mode & 0xf000 != 0x4000) throw const FormatException();
    protected[label] = (canonical, stamp);
  }
  void verifyScope() {
    check();
    for (final entry in protected.entries) {
      final now = _Stamp.read(entry.value.$1);
      if (Directory(entry.key).resolveSymbolicLinksSync() != entry.value.$1 ||
          !entry.value.$2.sameIdentity(now) ||
          entry.value.$2.mode != now.mode) {
        throw const FormatException();
      }
    }
  }

  final canonical = await Directory.systemTemp.resolveSymbolicLinks();
  verifyScope();
  final parent = Directory(canonical);
  if (!path.isAbsolute(canonical) ||
      canonical == path.separator ||
      path.normalize(canonical) != canonical) {
    throw const FormatException();
  }
  final type = await FileSystemEntity.type(canonical, followLinks: false);
  verifyScope();
  final resolved = await parent.resolveSymbolicLinks();
  verifyScope();
  if (type != FileSystemEntityType.directory || resolved != canonical) {
    throw const FormatException();
  }
  final identity = _Stamp.read(canonical);
  for (final protected in protectedLabels) {
    final left = protected.toLowerCase(), right = canonical.toLowerCase();
    if (left == right || path.isWithin(left, right)) {
      throw const FormatException();
    }
    var current = canonical;
    for (var depth = 0; depth < 2049; depth++) {
      verifyScope();
      final same = await FileSystemEntity.identical(current, protected);
      verifyScope();
      if (same) throw const FormatException();
      final ancestor = path.dirname(current);
      if (ancestor == current) break;
      current = ancestor;
      if (depth == 2048) throw const FormatException();
    }
  }
  verifyScope();
  final finalStamp = _Stamp.read(canonical);
  if (!identity.sameIdentity(finalStamp) || identity.mode != finalStamp.mode) {
    throw const FormatException();
  }
  void verify() {
    verifyScope();
    final now = _Stamp.read(canonical);
    if (!identity.sameIdentity(now) ||
        identity.mode != now.mode ||
        !identity.sameOwner(now) ||
        parent.resolveSymbolicLinksSync() != canonical) {
      throw const FormatException();
    }
  }

  verify();
  return (parent, identity, verify);
}

// A failed close may already have freed the number for another owner. Only an
// acknowledged close permits observers and the final EBADF check.
bool _confirmDescriptorClosure(
  int fd,
  int code, [
  void Function(int)? afterClose,
]) {
  if (code != 0) return false;
  afterClose?.call(fd);
  return _Stamp.tryDescriptor(fd) == null;
}

// A native handle is registered before its first metadata read. An ambiguous
// close is terminal: the integer may already belong to another open operation.
final class _NativeWorkspaceParentHandle {
  _NativeWorkspaceParentHandle(this.fd, this.original);
  final int fd;
  final _Stamp original;
  bool closeAttempted = false, closed = false;

  void verify() {
    if (closeAttempted || closed) {
      throw StateError('Workspace parent handle unavailable.');
    }
    final held = _Stamp.tryDescriptor(fd);
    final flags = _TransportNative.flags(fd);
    if (held == null ||
        !original.sameIdentity(held) ||
        original.mode != held.mode ||
        !original.sameOwner(held) ||
        held.mode & 0xf000 != 0x4000 ||
        flags < 0 ||
        flags & 1 == 0) {
      throw const FileSystemException('Workspace parent handle changed.');
    }
  }

  void close(void Function(int)? afterClose) {
    if (closed) return;
    if (closeAttempted) {
      throw const FileSystemException(
        'Workspace parent closure ownership unknown.',
      );
    }
    verify();
    closeAttempted = true;
    final code = _TransportNative.close(fd);
    if (!_confirmDescriptorClosure(fd, code, afterClose)) {
      throw const FileSystemException('Workspace parent closure unconfirmed.');
    }
    closed = true;
  }
}

/// A callback-scoped original-handle borrow for native action fixtures only.
/// There is no constructor/restore path or execution/descriptor-number grant.
@visibleForTesting
final class ImportedLinkedDartOriginalHandoff {
  ImportedLinkedDartOriginalHandoff._(
    this._verify,
    this._install,
    this._installed,
    this._prepareMetadataArguments,
    this._runMetadataProbe,
    this._prepareWorkspaceArguments,
    this._preparePublicationArguments,
    this._catalogFilesystemAdmitted,
    this._verifyCatalogHandle,
    this._createObserverLaunch,
    this._runObserverProbe,
    this._verifyImmutableInputs,
    this._readSession,
    this._verifySessionCurrent,
    this._runProducerProbe,
    this._runFixedWorkspaceLifecycle,
    this._runFixedSnapshotPrecheck,
    this._runFixedOwnershipPrecheck,
    this._runFixedSdkReview,
    this._runStagingPreflight,
    this._runStagingPrepare,
    this._runStagingAnalyzerInputs,
    this._runStagingPublisherReview,
    this._runStagingAnalyzerHandshake,
    this._runStagingSelectedFileDiagnostics,
    this._verifyPublishedOutput,
    this._retainPublishedDirectory,
  );
  final ImportedLinkedDartCatalogObserverLaunch Function()
  _createObserverLaunch;

  /// Current-handle metadata context only, consumed once within this borrow.
  ImportedLinkedDartCatalogObserverLaunch createObserverLaunchForTesting() =>
      _createObserverLaunch();
  final void Function() _verifySessionCurrent;

  /// Revalidate retained metadata without reopening a closed source FD.
  void verifySessionReadbackForTesting() => _verifySessionCurrent();
  final void Function(int) _readSession;

  /// Fixed PID-byte observation only; supplied PID is never adopted as a child.
  void readSessionForTesting(int expectedPid) => _readSession(expectedPid);
  final void Function() _verifyImmutableInputs;

  /// Input metadata only: does not accept output catalogs or publication.
  void verifyImmutableInputsForTesting() => _verifyImmutableInputs();
  final bool Function() _catalogFilesystemAdmitted;

  /// Read-only current-original-handle profile observation, never a scanner grant.
  bool get catalogFilesystemAdmittedForTesting => _catalogFilesystemAdmitted();
  final void Function() _verify, _install, _verifyCatalogHandle;

  /// Acquire/verify/retire a fresh original-relative handle only; no DIR stream.
  void verifyIndependentCatalogHandleForTesting() => _verifyCatalogHandle();
  final bool Function() _installed;
  final void Function() _prepareMetadataArguments,
      _prepareWorkspaceArguments,
      _preparePublicationArguments;

  /// Prepare fixed v2 program arguments only; execution remains denied.
  void verifyFixedWorkspaceArgumentsForTesting() =>
      _prepareWorkspaceArguments();

  /// Allocates fixed publication-probe arguments only; never enters native spawn.
  void verifyFixedPublicationArgumentsForTesting() =>
      _preparePublicationArguments();
  final void Function() _verifyPublishedOutput, _retainPublishedDirectory;

  /// Preserve this original handle for cleanup-only checks; never execution.
  void retainPublishedDirectoryForTesting() => _retainPublishedDirectory();

  /// Current original-owner observation only; no transferable or restored grant.
  void verifyPublishedOutputForTesting() => _verifyPublishedOutput();
  final Future<void> Function() _runMetadataProbe,
      _runObserverProbe,
      _runProducerProbe,
      _runFixedWorkspaceLifecycle,
      _runFixedSnapshotPrecheck,
      _runFixedOwnershipPrecheck;

  final Future<ImportedLinkedDartSdkReviewObservation> Function()
  _runFixedSdkReview;

  /// Read-only SDK facts from this original settled invocation, never execution.
  Future<ImportedLinkedDartSdkReviewObservation>
  runFixedSdkReviewForTesting() => _runFixedSdkReview();

  final Future<void> Function() _runStagingPreflight,
      _runStagingPrepare,
      _runStagingAnalyzerInputs,
      _runStagingPublisherReview,
      _runStagingAnalyzerHandshake,
      _runStagingSelectedFileDiagnostics;

  /// Fixed analyzer input data only; no analyzer invocation or execution grant.
  Future<void> runFixedStagingAnalyzerInputsForTesting() =>
      _runStagingAnalyzerInputs();

  /// Original fixed OS publisher observations; no SDK execution authority.
  Future<void> runFixedStagingPublisherReviewForTesting() =>
      _runStagingPublisherReview();

  /// Original fixed SDK startup/version/shutdown; never project execution.
  Future<void> runFixedStagingAnalyzerHandshakeForTesting() =>
      _runStagingAnalyzerHandshake();

  /// Runs only the original selected-file consumer; its observation stays private
  /// until host settlement and independent staging retirement complete.
  Future<void> runFixedStagingSelectedFileDiagnosticsForTesting() =>
      _runStagingSelectedFileDiagnostics();

  /// Original fixed nonexecuting SDK/source stage and retirement only.
  Future<void> runFixedStagingPrepareForTesting() => _runStagingPrepare();

  /// Original three-parent input capture only; no SDK payload or staging grant.
  Future<void> runFixedStagingPreflightForTesting() => _runStagingPreflight();

  /// Runs only reviewed fixed metadata programs on this original sealed scratch owner.
  /// No SDK/candidate execution, caller source or arbitrary executable is accepted.
  Future<void> runFixedWorkspaceLifecycleForTesting() =>
      _runFixedWorkspaceLifecycle();

  /// Original fixed app-helper parser only; never stages or runs the SDK.
  Future<void> runFixedSnapshotPrecheckForTesting() =>
      _runFixedSnapshotPrecheck();

  /// Original matching-copy/parent ownership only; no SDK payload or execution.
  Future<void> runFixedOwnershipPrecheckForTesting() =>
      _runFixedOwnershipPrecheck();
  Future<void> runFixedPublicationProbeForTesting() => _runProducerProbe();
  Future<void> runFixedCatalogObserverForTesting() => _runObserverProbe();
  Future<void> runFixedMetadataProbeForTesting() => _runMetadataProbe();

  /// Allocates and retires fixed arguments only; never enters posix_spawn.
  void verifyFixedMetadataArgumentsForTesting() => _prepareMetadataArguments();
  bool get authorizesExecution => false;
  void verify() => _verify();
  void installFixedActions() => _install();
  bool get descriptorsInstalled {
    _verify();
    return _installed();
  }
}

final class _NativeWorkspaceParentAdmission {
  _NativeWorkspaceParentAdmission._(
    this.parent,
    this.original,
    this.digest,
    this.owner,
    this.verify,
  );
  final Directory parent;
  final _Stamp original;
  final String digest;
  final Object owner;
  final void Function() verify;
}

final class _NativeSealedHandoffInput {
  _NativeSealedHandoffInput(this.nonce, Map<String, String> assets, this.budget)
    : assets = Map.unmodifiable(Map<String, String>.of(assets));

  // Check the provider's original entries before a map copy can normalize them.
  _NativeSealedHandoffInput.joint(
    this.nonce,
    Map<String, String> assets,
    this.budget,
  ) : assets = ImportedLinkedDartBootstrapLaunch.snapshotAssets(assets);

  final String nonce;
  final Map<String, String> assets;
  final int budget;
}

final class _NativeSealedHandoffWitness {
  _NativeSealedHandoffWitness(
    this.population,
    this.check,
    this.digest,
    this.nonce,
  ) : root = population.expectedRoot!,
      files = Map.unmodifiable(population.files);
  final _NativeFixedTransportPopulation population;
  final _NativeSealedTransportCheck check;
  final String digest, nonce;
  final _Stamp root;
  final Map<String, _Stamp> files;
}

/// Native creation witnesses for a future diagnostic launch's separate parents.
/// Retain this guard before prepare: failed/unknown creation remains recoverable
/// only through its original witnesses. This does not authorize helper dispatch.
/// Request-bound admission and held-parent exclusive creation precede use.
/// This is a physical ownership prerequisite, not live dispatch authority.
final class ImportedLinkedDartWorkspaceDirectories {
  ImportedLinkedDartWorkspaceDirectories({
    void Function(int)? afterTransportCloseForTesting,
    void Function()? beforePopulationWorkerForTesting,
    void Function()? afterSealedVerificationForTesting,
    int? stopAfterPopulationBytesForTesting,
    void Function(int)? afterParentPinForTesting,
    void Function(int)? afterParentCloseForTesting,
    void Function(String, String)? beforeDirectoryCreateForTesting,
    Future<void> Function(String)? afterDirectoryWitnessForTesting,
    void Function(String)? beforeDirectoryWitnessForTesting,
    String Function()? directorySuffixForTesting,
    void Function()? afterMetadataPublicationForTesting,
    void Function()? afterMetadataGroupForTesting,
    void Function()? afterMetadataFrameForTesting,
    void Function()? afterStagingOutputForTesting,
    void Function()? afterStagingResultForTesting,
    void Function()? afterJointReleaseCloseForTesting,
    void Function()? beforeJointMarkerAckForTesting,
    Duration Function()? metadataClockForTesting,
    Duration Function()? observerClockForTesting,
    void Function()? afterCatalogWitnessForTesting,
    void Function()? afterCatalogStreamForTesting,
    void Function()? afterCatalogRecordForTesting,
    void Function()? afterSessionWitnessForTesting,
    void Function()? afterSessionCloseForTesting,
    void Function()? afterPublishedAnchorCloseForTesting,
    void Function(String)? afterPublishedUnlinkForTesting,
    void Function(String)? afterPublishedParentRemovalForTesting,
    void Function()? beforeContainerEnumerationForTesting,
  }) : _beforeContainerEnumeration = beforeContainerEnumerationForTesting,
       _afterPublishedParentRemoval = afterPublishedParentRemovalForTesting,
       _afterPublishedUnlink = afterPublishedUnlinkForTesting,
       _afterPublishedAnchorClose = afterPublishedAnchorCloseForTesting,
       _afterSessionClose = afterSessionCloseForTesting,
       _afterSessionWitness = afterSessionWitnessForTesting,
       _observerClock = observerClockForTesting,
       _afterCatalogRecord = afterCatalogRecordForTesting,
       _afterCatalogStream = afterCatalogStreamForTesting,
       _afterCatalogWitness = afterCatalogWitnessForTesting,
       _afterMetadataPublication = afterMetadataPublicationForTesting,
       _afterMetadataGroup = afterMetadataGroupForTesting,
       _afterMetadataFrame = afterMetadataFrameForTesting,
       _afterStagingOutput = afterStagingOutputForTesting,
       _afterStagingResult = afterStagingResultForTesting,
       _afterJointReleaseClose = afterJointReleaseCloseForTesting,
       _beforeJointMarkerAck = beforeJointMarkerAckForTesting,
       _metadataClock = metadataClockForTesting,
       _afterTransportClose = afterTransportCloseForTesting,
       _beforePopulationWorker = beforePopulationWorkerForTesting,
       _afterSealedVerification = afterSealedVerificationForTesting,
       _stopAfterPopulationBytes = stopAfterPopulationBytesForTesting,
       _afterParentPin = afterParentPinForTesting,
       _afterParentClose = afterParentCloseForTesting,
       _beforeDirectoryCreate = beforeDirectoryCreateForTesting,
       _afterDirectoryWitness = afterDirectoryWitnessForTesting,
       _beforeDirectoryWitness = beforeDirectoryWitnessForTesting,
       _directorySuffix = directorySuffixForTesting;
  // Trusted lifetime fault injection only, never supplied by a request packet.
  final void Function(int)? _afterTransportClose;
  final void Function(int)? _afterParentPin, _afterParentClose;
  _NativeWorkspaceParentHandle? _parentHandle, _containerHandle;
  _NativeWorkspaceParentHandle? _transportCreationHandle,
      _workspaceCreationHandle;
  ImportedLinkedDartOwnedPipes? _ownedPipes;
  ImportedLinkedDartSpawnSetup? _spawnSetup;
  _NativeFixedMetadataProbe? _metadataProbe;
  _NativeStagingPreflightProbe? _stagingPreflightProbe;
  final void Function()? _afterStagingOutput, _afterStagingResult;
  final void Function()? _afterJointReleaseClose;
  final void Function()? _beforeJointMarkerAck;
  bool _stageOutputEntered = false, _stageOutputConfirmed = false;
  _NativeMarkerRetirementGuard? _markerRetirement;
  _Stamp? _stageFinalStamp;
  _NativeFixedObserverProbe? _observerProbe;
  _NativeFixedProducerProbe? _producerProbe;
  ImportedLinkedDartObserverResources? _outputObserverResources;
  _NativePublishedOutputWitness? _publishedOutput;
  final void Function()? _afterPublishedAnchorClose,
      _beforeContainerEnumeration;
  final void Function(String)? _afterPublishedUnlink,
      _afterPublishedParentRemoval;
  _NativePublishedRetirementJournal? _publishedRetirement;
  bool _publishedParentRetirementAttempted = false;
  bool get publishedFilesRetiredForTesting =>
      _publishedRetirement?.retired ?? false;
  void retirePublishedFilesForTesting() {
    if (_publishedRetirement != null) {
      _anchorTransferInvalidated = true;
      throw StateError('Published retirement already attempted.');
    }
    final output = _publishedOutput;
    if (output == null || output._anchor == null) {
      _anchorTransferInvalidated = true;
      throw StateError('Published retirement ownership unavailable.');
    }
    final journal = _NativePublishedRetirementJournal(
      output._anchor!,
      transport.path,
      () {
        _verifyRetainedPublishedOwnership();
        if (!output.workspace.original.sameFile(_Stamp.read(workspace.path)) ||
            workspace.resolveSymbolicLinksSync() != workspace.path) {
          throw StateError('Retirement workspace changed.');
        }
      },
      _afterPublishedUnlink,
    );
    _publishedRetirement = journal; // Before any callback/native mutation.
    try {
      verifyRetainedPublishedDirectoryForTesting();
      journal.run();
      _retiredTransportStamp = journal.finalEmptyRoot;
    } catch (_) {
      _anchorTransferInvalidated = true;
      rethrow;
    }
  }

  bool _anchorTransferRequested = false, _anchorTransferInvalidated = false;
  bool get _retainPublishedAnchor =>
      _anchorTransferRequested &&
      !_anchorTransferInvalidated &&
      !_unknown &&
      !_stopped &&
      _publishedOutput?.observed == true;

  _NativePublishedOutputWitness _verifyRetainedPublishedOwnership() {
    final output = _publishedOutput;
    if (!_retainPublishedAnchor ||
        _settling ||
        !_settled.isCompleted ||
        _closed ||
        _handoffEpoch != null ||
        output == null ||
        output._invalidated ||
        output._anchor == null ||
        output._anchor!.cleanupConfirmed ||
        !output.producer.processSettled ||
        output.producer._publication?._ops?.terminalStatus != 0 ||
        !output.observer.cleanupConfirmed ||
        output.observer._observer?.processSettled != true ||
        output.observer._observer?.succeeded != true ||
        !output.readback.cleanupConfirmed ||
        _spawnSetup?.cleanupConfirmed != true ||
        _ownedPipes?.cleanupConfirmed != true ||
        _creationHandles.any((handle) => !handle.closed)) {
      throw StateError('Closed-scope published ownership unavailable.');
    }
    return output;
  }

  void verifyRetainedPublishedDirectoryForTesting() {
    try {
      final output = _verifyRetainedPublishedOwnership();
      output._anchor!.verify();
      if (!output._root!.sameFile(_Stamp.read(transport.path)) ||
          transport.resolveSymbolicLinksSync() != transport.path ||
          !output.workspace.original.sameFile(_Stamp.read(workspace.path)) ||
          workspace.resolveSymbolicLinksSync() != workspace.path) {
        throw StateError('Retained published path changed.');
      }
      output._anchor!.verify();
    } catch (_) {
      _anchorTransferInvalidated = true;
      rethrow;
    }
  }

  void closePublishedDirectoryAnchorForTesting() {
    final anchor = _publishedOutput?._anchor;
    if (anchor == null) throw StateError('Published anchor unavailable.');
    anchor.close();
  }

  // Fault observation only: no descriptor, permission or retry route escapes.
  bool get jointOutputEOFUncertainForTesting {
    final seal = _spawnSetup?._jointOutputSeal;
    return seal != null && seal._closeAttempted && !seal._eofClosed;
  }

  bool get publishedDirectoryAnchorRetiredForTesting =>
      _publishedOutput?._anchor?.cleanupConfirmed ?? false;
  bool get publishedOutputObservedForTesting =>
      _publishedOutput?.observed ?? false;
  bool get outputObserverStartedForTesting =>
      _outputObserverResources?.observerStartedForTesting ?? false;
  bool get outputObserverNativeEnteredForTesting =>
      _outputObserverResources?.observerNativeEnteredForTesting ?? false;
  bool get outputObserverProcessSettledForTesting =>
      _outputObserverResources?._observer?.processSettled ?? false;
  bool get outputObserverResourcesPreparedForTesting =>
      _outputObserverResources?.prepared ?? false;
  bool get producerProcessSettledForTesting =>
      _producerProbe?.processSettled ?? false;
  bool get producerNativeEnteredForTesting =>
      _producerProbe?.nativeEntered ?? false;
  _NativeSessionReadback? _sessionReadback;
  final void Function()? _afterSessionWitness, _afterSessionClose;
  bool get sessionReadbackVerifiedForTesting =>
      _sessionReadback?.succeeded ?? false;
  bool get sessionReadbackRetiredForTesting =>
      _sessionReadback?.cleanupConfirmed ?? false;
  bool get observerProcessSettledForTesting =>
      _observerProbe?.processSettled ?? false;
  bool get observerNativeEnteredForTesting =>
      _observerProbe?.nativeEntered ?? false;
  _NativeCatalogHandleAcquisition? _catalogHandle;
  final void Function()? _afterCatalogWitness,
      _afterCatalogStream,
      _afterCatalogRecord;
  bool get catalogHandleRetiredForTesting =>
      _catalogHandle?.cleanupConfirmed ?? false;
  Set<String> get catalogNamesForTesting => _catalogHandle!.catalogNames;
  bool get catalogStreamTransferredForTesting =>
      _catalogHandle?.streamTransferred ?? false;
  bool get catalogHandleVerifiedForTesting =>
      _catalogHandle?.succeeded ?? false;
  final void Function()? _afterMetadataPublication,
      _afterMetadataGroup,
      _afterMetadataFrame;
  final Duration Function()? _metadataClock, _observerClock;
  _NativeObserverStartup? _observerStartup;
  Object? _handoffEpoch;
  final _creationHandles = <_NativeWorkspaceParentHandle>[];
  final void Function(String, String)? _beforeDirectoryCreate;
  final Future<void> Function(String)? _afterDirectoryWitness;
  final void Function(String)? _beforeDirectoryWitness;
  final String Function()? _directorySuffix;
  final _directoryRandom = Random.secure();
  final void Function()? _beforePopulationWorker;
  final void Function()? _afterSealedVerification;

  /// Worker readback fact only; never fresh admission after Stop/retirement.
  bool get sealedReadbackVerifiedForTesting => _sealedCheck?.verified ?? false;
  final int? _stopAfterPopulationBytes;
  final _settled = Completer<void>();
  final _admissionOwner = Object();
  _NativeWorkspaceParentAdmission? _admission;
  String? _preparedDigest, _preparedPython;
  _Stamp? _preparedPythonStamp;
  final _retired = <String>{};
  _NativeFixedTransportPopulation? _population;
  _NativeSealedTransportCheck? _sealedCheck;
  bool _sealedCheckAttempted = false, _sealedWorkerEntered = false;
  Completer<void>? _sealedCheckSettled;
  Completer<void>? _populationSettled;
  Pointer<Uint8>? _populationStop;
  bool _populationAttempted = false;
  Future<void>? _populationRetirement;
  _Stamp? _retiredTransportStamp;
  bool _settling = false, _stopped = false, _creationAttempted = false;
  bool _creationInFlight = false, _pendingOutputTransition = false;
  void stop() {
    _stopped = true;
    _handoffEpoch = null;
    _ownedPipes?.stop();
    _spawnSetup?.stop();
    _metadataProbe?.stop();
    _stagingPreflightProbe?.stop();
    _observerProbe?.stop();
    _producerProbe?.stop();
    _outputObserverResources?.stop();
    _populationStop?.value = 1;
  }

  void _checkActive() {
    if (_stopped) throw StateError('Workspace preparation stopped.');
  }

  Directory? _container, _transport, _workspace;
  Directory? _stageParent;
  _Stamp? _stageParentStamp;
  _NativeWorkspaceParentHandle? _stageParentHandle;
  String? _stageNonce;
  bool _stageRetirementAttempted = false, _stageRetired = false;

  @visibleForTesting
  bool get stagingOutputEnteredForTesting => _stageOutputEntered;
  @visibleForTesting
  bool get stagingOutputRetiredForTesting => _stageOutputConfirmed;

  @visibleForTesting
  bool get stagingPreflightEnteredForTesting =>
      _stagingPreflightProbe?.nativeEntered == true;
  @visibleForTesting
  bool get stagingPreflightSettledForTesting =>
      _stagingPreflightProbe?.processSettled == true;
  @visibleForTesting
  Future<void> get stagingPreflightResultForTesting {
    final probe = _stagingPreflightProbe;
    if (probe == null) {
      throw StateError('Original staging probe has not started.');
    }
    return probe.result;
  }

  @visibleForTesting
  bool get stagingPreflightSucceededForTesting =>
      _stagingPreflightProbe?.succeeded == true;

  @visibleForTesting
  Directory get stagingParentForTesting =>
      _stageParent ??
      (throw StateError('Original staging parent unavailable.'));
  _Stamp? _containerStamp, _transportStamp, _workspaceStamp;
  int? _transportDescriptor;
  _Stamp? _transportDescriptorIdentity;
  bool _transportCloseAttempted = false;
  bool _started = false, _ready = false, _closed = false, _unknown = false;
  Directory get transport =>
      _transport ?? (throw StateError('Parents unavailable.'));
  Directory get workspace =>
      _workspace ?? (throw StateError('Parents unavailable.'));
  bool get cleanupConfirmed {
    if (!_closed || _unknown) return false;
    final marker = _markerRetirement;
    if (marker?.entered == true) {
      try {
        marker!.verifyAckIdentity();
        if (!_stageRetired ||
            _stageParent == null ||
            FileSystemEntity.typeSync(_stageParent!.path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          return false;
        }
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  /// Immutable data only, after the original handoff and retirement complete.
  @visibleForTesting
  ImportedLinkedDartDiagnosticsObservation
  get selectedFileDiagnosticsObservationForTesting {
    final probe = _stagingPreflightProbe;
    if (!_settled.isCompleted ||
        _unknown ||
        _stopped ||
        !_stageOutputConfirmed ||
        probe == null ||
        !probe.succeeded ||
        !probe.processSettled ||
        probe.diagnosticsObservation == null) {
      throw StateError('Original selected-file observation is not retired.');
    }
    return probe.diagnosticsObservation!;
  }

  /// Physical worker seal/closure fact only; may remain true after Stop.
  /// This is never current launch consent or a fresh transport admission token.
  bool get transportPopulated =>
      _population?.sealed == true &&
      _population?.failure == null &&
      _population?.retired != true;

  Future<void> _child(
    Directory parent,
    String prefix,
    void Function(Directory, _Stamp?) remember,
  ) async {
    _checkActive();
    final admission =
        _admission ?? (throw StateError('Workspace admission unavailable.'));
    admission.verify();
    _parentHandle!.verify();
    final outer = _container == null;
    final heldParent = outer ? _parentHandle! : _containerHandle!;
    heldParent.verify();
    final parentStamp = heldParent.original;
    final before = _Stamp.read(parent.path);
    if (!parentStamp.sameIdentity(before) ||
        parentStamp.mode != before.mode ||
        outer &&
            (!identical(admission.owner, _admissionOwner) ||
                admission.digest != _preparedDigest)) {
      throw const FormatException();
    }
    Directory? created;
    String? createdName;
    for (var attempt = 0; attempt < 32; attempt++) {
      final suffix =
          _directorySuffix?.call() ??
          List.generate(
            24,
            (_) => _directoryRandom.nextInt(36).toRadixString(36),
          ).join();
      if (!RegExp(r'^[A-Za-z0-9]{6,64}$').hasMatch(suffix) ||
          !const [
            'asg-linked-diagnostics-',
            'transport-',
            'workspace-parent-',
          ].contains(prefix)) {
        throw const FormatException('Invalid native directory name.');
      }
      final name = '$prefix$suffix';
      _checkActive();
      admission.verify();
      heldParent.verify();
      _beforeDirectoryCreate?.call(parent.path, name);
      _checkActive();
      _creationAttempted = _creationInFlight = true;
      final result = _TransportNative.createDirectoryAt(heldParent.fd, name);
      if (result == 0) {
        createdName = name;
        created = Directory(path.join(parent.path, name));
        remember(
          created,
          null,
        ); // Retain exclusive result before first metadata.
        break;
      }
      if (result != 17) {
        // EEXIST alone permits bounded fresh-name retries.
        throw const FileSystemException(
          'Native exclusive directory creation failed.',
        );
      }
      _creationInFlight = false;
      _creationAttempted = _container != null;
    }
    if (created == null || createdName == null) {
      throw const FileSystemException(
        'Native exclusive directory names exhausted.',
      );
    }
    _beforeDirectoryWitness?.call(created.path);
    final stamp = _Stamp.atDescriptor(heldParent.fd, createdName);
    remember(created, stamp);
    final childFd = _TransportNative.openDirectoryAt(
      heldParent.fd,
      createdName,
    );
    if (childFd < 0) {
      throw const FileSystemException('Native created directory open failed.');
    }
    final childHandle = _NativeWorkspaceParentHandle(childFd, stamp);
    _creationHandles.add(
      childHandle,
    ); // Register before first descriptor fstat.
    childHandle.verify();
    if (outer) {
      _containerHandle = childHandle;
    } else if (prefix == 'transport-') {
      _transportCreationHandle = childHandle;
    } else if (prefix == 'workspace-parent-') {
      _workspaceCreationHandle = childHandle;
    }
    _creationInFlight = false;
    if (!outer) _pendingOutputTransition = true;
    await _afterDirectoryWitness?.call(created.path);
    _checkActive();
    admission.verify();
    final canonical = await created.resolveSymbolicLinks();
    _checkActive();
    admission.verify();
    if (!_Stamp.read(parent.path).sameIdentity(parentStamp) ||
        _Stamp.read(parent.path).mode != parentStamp.mode ||
        canonical != created.path ||
        path.dirname(canonical) != parent.path ||
        stamp.mode & 0xf000 != 0x4000 ||
        stamp.mode & 0x3f != 0 ||
        !stamp.sameFile(_Stamp.read(created.path))) {
      throw const FileSystemException('Native parent creation changed.');
    }
  }

  Future<void> prepare({
    required ImportedLinkedDartDiagnosticsRequest request,
  }) => _prepare(OriginalDartStagingRequest.linked(request), null);

  /// Empty-preparation physical handoff test seam. Never supplies a grant from
  /// JSON, and revokes the borrow before closing ORIGINAL creation descriptors.
  @visibleForTesting
  Future<void> prepareWithOriginalHandoffForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required Future<void> Function(ImportedLinkedDartOriginalHandoff) handoff,
  }) => _prepare(OriginalDartStagingRequest.linked(request), handoff);

  /// Sealed output-stage physical handoff only, still no process execution.
  @visibleForTesting
  Future<void> prepareWithSealedHandoffForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
    required Future<void> Function(ImportedLinkedDartOriginalHandoff) handoff,
  }) => _prepare(
    OriginalDartStagingRequest.linked(request),
    handoff,
    _NativeSealedHandoffInput(nonce, assets, budgetMilliseconds),
  );

  /// Native empty-parent preparation only; this seam never admits a worker.
  @visibleForTesting
  Future<void> prepareStagingParentForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Future<void> Function() prepared,
  }) => _prepare(
    OriginalDartStagingRequest.linked(request),
    (_) => prepared(),
    null,
    nonce,
  );

  /// Distinct original source-only scope; never inferred from a saved request.
  @visibleForTesting
  Future<void> prepareWithSealedSourceOnlyHandoffForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
    required Future<void> Function(ImportedLinkedDartOriginalHandoff) handoff,
  }) => _prepare(
    OriginalDartStagingRequest.linked(request),
    handoff,
    _NativeSealedHandoffInput(nonce, assets, budgetMilliseconds),
    nonce,
    true,
  );

  bool _sourceOnlyStaging = false;

  /// Original sealed staging seam; only its explicitly admitted fixed purposes run.
  @visibleForTesting
  Future<void> prepareWithSealedStagingHandoffForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
    required Future<void> Function(ImportedLinkedDartOriginalHandoff) handoff,
  }) => _prepare(
    OriginalDartStagingRequest.linked(request),
    handoff,
    _NativeSealedHandoffInput(nonce, assets, budgetMilliseconds),
    nonce,
  );

  @visibleForTesting
  Future<void> prepareJointParentOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
  );
  @visibleForTesting
  Future<void> prepareJointCapturedSnapshotOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
    _JointOriginalPrecheckPurpose.capturedSnapshot,
  );
  @visibleForTesting
  Future<void> prepareJointReadonlyCapsuleOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
    _JointOriginalPrecheckPurpose.readonlyCapsule,
  );
  @visibleForTesting
  Future<void> prepareJointCapturedSdkReadOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
    _JointOriginalPrecheckPurpose.sdkRead,
  );
  @visibleForTesting
  Future<void> prepareJointSourceFreeMarkerOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
    _JointOriginalPrecheckPurpose.markerProbe,
  );
  @visibleForTesting
  Future<void> prepareJointOutputReleaseOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
    _JointOriginalPrecheckPurpose.outputRelease,
  );
  @visibleForTesting
  Future<void> prepareJointOriginalInputCustodyOnlyForTesting({
    required ImportedJointDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async => _prepare(
    OriginalDartStagingRequest.joint(request),
    (borrow) async {
      borrow.installFixedActions();
      await borrow.runFixedStagingPreflightForTesting();
    },
    _NativeSealedHandoffInput.joint(nonce, assets, budgetMilliseconds),
    nonce,
    true,
    _JointOriginalPrecheckPurpose.inputCustody,
  );
  Future<void> _prepare(
    OriginalDartStagingRequest request,
    Future<void> Function(ImportedLinkedDartOriginalHandoff)? handoff, [
    _NativeSealedHandoffInput? sealed,
    String? stagingNonce,
    bool sourceOnly = false,
    _JointOriginalPrecheckPurpose jointPurpose =
        _JointOriginalPrecheckPurpose.parentOnly,
  ]) async {
    if (request._isJoint) {
      _requireOriginalParentPreparation(
        request,
        sealed,
        stagingNonce,
        sourceOnly,
      );
    }
    if (_started || _closed || !_Stamp.supported) {
      throw StateError('Parents unavailable.');
    }
    _checkActive();
    if (!request._isJoint) {
      _requireOriginalParentPreparation(
        request,
        sealed,
        stagingNonce,
        sourceOnly,
      );
    }
    _sourceOnlyStaging = sourceOnly;
    _preparedDigest = request.digest;
    _started = _settling = true;
    try {
      final python = await File(request.python).resolveSymbolicLinks();
      _checkActive();
      final pythonStamp = _Stamp.read(python);
      if (pythonStamp.mode & 0xf000 != 0x8000 || pythonStamp.mode & 0x49 == 0) {
        throw const FileSystemException(
          'Configured interpreter is not executable.',
        );
      }
      _preparedPython = python;
      _preparedPythonStamp = pythonStamp;
      final scope = await _admitOriginalParentScope(
        request.scope,
        request.python,
        python,
        _checkActive,
      );
      _checkActive();
      _admission = _NativeWorkspaceParentAdmission._(
        scope.$1,
        scope.$2,
        request.digest,
        _admissionOwner,
        scope.$3,
      );
      final root = scope.$1;
      final parentFd = _TransportNative.openDirectory(root.path);
      if (parentFd < 0) {
        throw const FileSystemException('Workspace parent open failed.');
      }
      final handle = _NativeWorkspaceParentHandle(parentFd, scope.$2);
      _parentHandle = handle; // Retain before the first fstat or callback.
      _creationHandles.add(handle);
      handle.verify();
      _afterParentPin?.call(parentFd);
      _checkActive();
      scope.$3();
      handle.verify();
      await _child(root, 'asg-linked-diagnostics-', (directory, stamp) {
        _container = directory;
        _containerStamp = stamp;
      });
      final container = _container!;
      await _child(container, 'transport-', (directory, stamp) {
        _transport = directory;
        _transportStamp = stamp;
      });
      _checkContainerNames({_transport!.path});
      // This root is our output. Advance its metadata only after the exact
      // observed exclusive child creation, never an input/transport baseline.
      _containerStamp = _Stamp.read(container.path);
      _pendingOutputTransition = false;
      _checkActive();
      await _child(container, 'workspace-parent-', (directory, stamp) {
        _workspace = directory;
        _workspaceStamp = stamp;
      });
      _checkContainerNames({_transport!.path, _workspace!.path});
      _containerStamp = _Stamp.read(container.path);
      _pendingOutputTransition = false;
      _checkActive();
      _ready = true;
      verifyEmpty();
      if (stagingNonce != null) {
        await _createStageParent(stagingNonce);
        verifyEmpty();
      }
      _NativeSealedHandoffWitness? witness;
      if (sealed != null) {
        await _parentPopulateTransport(
          request: request,
          nonce: sealed.nonce,
          assets: sealed.assets,
          budgetMilliseconds: sealed.budget,
        );
        witness = await _verifyPopulatedTransport(
          request: request,
          nonce: sealed.nonce,
          assets: sealed.assets,
        );
      }
      if (handoff != null) {
        await _withOriginalHandoff(request, handoff, witness, jointPurpose);
      }
    } catch (_) {
      _unknown = true;
      rethrow;
    } finally {
      _handoffEpoch =
          null; // Revoke BEFORE any retirement callback/native close.
      try {
        // A trusted handoff may start an owned worker and then throw without
        // awaiting it. Join physical worker settlement before retiring handles.
        if (_populationSettled != null) await _populationSettled!.future;
        if (_sealedCheckSettled != null) await _sealedCheckSettled!.future;
        await _metadataProbe?.settled;
        await _stagingPreflightProbe?.settled;
        if (_stagingPreflightProbe != null &&
            !_stagingPreflightProbe!.processSettled) {
          throw StateError(
            'Staging preflight settlement unknown; preserve resources.',
          );
        }
        await _producerProbe?.settled;
        if (_producerProbe != null && !_producerProbe!.processSettled) {
          throw StateError('Producer settlement unknown; preserve resources.');
        }
        await _outputObserverResources?._joinObserver();
        await _observerProbe?.settled;
        if (_observerProbe != null && !_observerProbe!.processSettled) {
          throw StateError('Observer settlement unknown; preserve resources.');
        }
        if (_metadataProbe != null && !_metadataProbe!.processSettled) {
          throw StateError(
            'Fixed native child settlement unknown; preserve resources.',
          );
        }
        _closePreparationResources();
      } catch (_) {
        _unknown = true;
        rethrow;
      } finally {
        _settling = false;
        _settled.complete();
      }
    }
    // A joint precheck can be stopped while its final parent closes. Check
    // only the success path so a failed cleanup retains its original error.
    if (request._isJoint) {
      _checkActive();
      final marker = _markerRetirement;
      if (marker != null) {
        // Parent close can invalidate a previously successful child. The
        // retirement check uses the saved path once the descriptor is closed.
        try {
          marker.verifyAckCurrent();
        } catch (_) {
          marker.probe.succeeded = false;
          _unknown = true;
          rethrow;
        }
      }
    }
  }

  void _verifyOriginalOwner(OriginalDartStagingRequest request, Object epoch) {
    if (!identical(_handoffEpoch, epoch) ||
        !_ready ||
        _closed ||
        _preparedDigest != request.digest ||
        _admission?.digest != request.digest ||
        !identical(_admission?.owner, _admissionOwner)) {
      throw StateError('Original handoff expired.');
    }
    _checkActive();
    _admission!.verify();
    _transportCreationHandle!.verify();
    _workspaceCreationHandle!.verify();
    if (_stageParentHandle != null && !_stageRetired) {
      _stageParentHandle!.verify();
    }
  }

  void _verifyOriginalHandoff(
    OriginalDartStagingRequest request,
    Object epoch,
    _NativeSealedHandoffWitness? sealed, {
    bool catalog = true,
  }) {
    _verifyOriginalOwner(request, epoch);
    if (sealed == null) {
      verifyEmpty();
    } else {
      _verifySealedHandoff(request, sealed, catalog: catalog);
    }
  }

  Future<void> _withOriginalHandoff(
    OriginalDartStagingRequest request,
    Future<void> Function(ImportedLinkedDartOriginalHandoff) callback,
    _NativeSealedHandoffWitness? sealed,
    _JointOriginalPrecheckPurpose jointPurpose,
  ) async {
    // Start before the first native pipe/setup action. Observer preparation may
    // consume this budget but never starts a new stopwatch at factory invocation.
    final startupWatch = Stopwatch()..start();
    final Duration Function() startupClock =
        _observerClock ?? () => startupWatch.elapsed;
    final startupLimit = sealed == null
        ? 5000
        : min(
            5000,
            (jsonDecode(sealed.population.payload.launch.contextJson)
                    as Map<String, dynamic>)['budget_ms']
                as int,
          );
    _observerStartup = _NativeObserverStartup(
      Duration(milliseconds: startupLimit),
      startupClock,
    );
    // Retain before the first pipe/setup action, sharing the same original
    // clock. Selecting the handshake later cannot restart this operation budget.
    final handshakeBudget = sealed == null
        ? null
        : _NativeObserverStartup.analyzerHandshake(
            Duration(
              milliseconds:
                  (jsonDecode(sealed.population.payload.launch.contextJson)
                          as Map<String, dynamic>)['budget_ms']
                      as int,
            ),
            _observerStartup!,
          );
    final epoch = Object();
    _handoffEpoch = epoch;
    void baseCheck() {
      if (_stageOutputEntered || _markerRetirement?.entered == true) {
        if (sealed == null) {
          throw StateError('Original staging inputs missing.');
        }
        _verifyStagingInputs(request, epoch, sealed);
      } else {
        _verifyOriginalHandoff(request, epoch, sealed);
      }
    }

    final pipes = ImportedLinkedDartOwnedPipes._parentOriginal(
      request: request,
      issuer: _admissionOwner,
      checkOwner: baseCheck,
    );
    _ownedPipes = pipes; // Retain before the first native pipe return.
    pipes._parentPrepare(request: request, issuer: _admissionOwner);
    final outputSeal = switch (jointPurpose.release) {
      _JointPrivateReleasePurpose.marker => _JointOutputInputSeal._mintMarker(
        request,
        _admissionOwner,
        pipes,
        this,
        epoch,
      ),
      _JointPrivateReleasePurpose.noOutput => _JointOutputInputSeal._mint(
        request,
        _admissionOwner,
        pipes,
        this,
        epoch,
      ),
      null => null,
    };
    void lifetimeCheck() {
      baseCheck();
      if (!pipes.prepared) throw StateError('Original pipe borrow inactive.');
      for (final endpoint in pipes._endpoints) {
        if (outputSeal?._permitsClosedWriter(endpoint) != true) {
          endpoint.verify(configured: true);
        }
      }
      outputSeal?.verify();
    }

    lifetimeCheck();
    final sources = <_NativeSpawnSource>[];
    for (final (handle, target) in [
      (_workspaceCreationHandle!, 91),
      (_transportCreationHandle!, 90),
      if (_stageParentHandle != null) (_stageParentHandle!, 92),
    ]) {
      handle.verify();
      sources.add(
        _NativeSpawnSource(handle.fd, target, true, 0)
          ..original = target == 90 && sealed != null
              ? sealed.root
              : target == 91 && _stageParent != null
              ? _workspaceStamp! // Acknowledged native child creation, not resampled input.
              : handle.original,
      );
    }
    for (final (index, target) in [(0, 0), (3, 1), (5, 2)]) {
      final endpoint = pipes._endpoints[index];
      endpoint.verify(configured: true);
      sources.add(
        _NativeSpawnSource(endpoint.fd, target, false, endpoint.access)
          ..original = endpoint.original,
      );
    }
    // ORIGINAL directory/pipe witnesses, never captureForTesting or fd resampling.
    final plan = ImportedLinkedDartSpawnDescriptorPlan._(
      request.digest,
      _admissionOwner,
      lifetimeCheck,
      List.unmodifiable(sources),
      _stageParentHandle != null,
    );
    plan._jointOutputSeal = outputSeal;
    plan._verify();
    final setup = ImportedLinkedDartSpawnSetup._parentOriginal(
      request: request,
      issuer: _admissionOwner,
      checkOwner: lifetimeCheck,
    );
    setup._jointOutputSeal = outputSeal;
    if (outputSeal != null) {
      outputSeal.bind(
        plan,
        setup,
        sealed!.population.payload.launch.contextJson,
      );
    }
    _spawnSetup = setup; // Retain before opaque init/partial failure.
    setup._parentPrepare(request: request, issuer: _admissionOwner);
    var consumed = false;
    var sessionAttempted = false, sessionInvalidated = false;
    void privateVerify() {
      lifetimeCheck();
      plan._verify();
      // No callback after the plan's final source metadata fences.
      if (!identical(_handoffEpoch, epoch) || _stopped || _closed) {
        throw StateError('Original handoff expired.');
      }
    }

    void verify() {
      if (consumed) throw StateError('Original handoff already consumed.');
      privateVerify();
    }

    void checkCall() {
      privateVerify();
      if (File(request.python).resolveSymbolicLinksSync() != _preparedPython ||
          !_preparedPythonStamp!.sameFile(_Stamp.read(_preparedPython!))) {
        throw const FileSystemException('Configured interpreter changed.');
      }
    }

    _NativeFixedCall createCall() {
      checkCall();
      return _NativeFixedCall.metadata(
        _preparedPython!,
        sealed!.population.payload.launch.contextJson,
        setup,
        checkCall,
      );
    }

    _NativeFixedCall createWorkspaceCall() {
      checkCall();
      return _NativeFixedCall.workspacePreflight(
        _preparedPython!,
        sealed!.population.payload.launch.contextJson,
        setup,
        checkCall,
      );
    }

    _NativeFixedCall createPublicationCall() {
      checkCall();
      return _NativeFixedCall.workspacePublicationProbe(
        _preparedPython!,
        sealed!.population.payload.launch.contextJson,
        setup,
        checkCall,
      );
    }

    Future<void> runProbe() {
      if (request._isJoint) throw StateError('Joint parent-only purpose');
      verify();
      if (sealed == null ||
          !setup.descriptorsInstalled ||
          _metadataProbe != null) {
        throw StateError('Fixed metadata probe unavailable.');
      }
      consumed =
          true; // No replay, even if allocation/native publication fails.
      final probe = _NativeFixedMetadataProbe(
        request._linkedOnly,
        _admissionOwner,
        setup,
        pipes,
        createCall,
        lifetimeCheck,
        sealed.population.payload.launch.contextJson,
        _afterMetadataPublication,
        _afterMetadataGroup,
        _afterMetadataFrame,
        _metadataClock,
      );
      _metadataProbe = probe; // Retain BEFORE any callback or native call.
      return probe.run();
    }

    Future<void> runStagingPreflight({
      bool prepareWorkspace = false,
      bool prepareAnalyzerInputs = false,
      bool reviewPublishers = false,
      bool handshakeAnalyzer = false,
      bool diagnoseSelectedFile = false,
    }) {
      if (request._isJoint &&
          (prepareWorkspace ||
              prepareAnalyzerInputs ||
              reviewPublishers ||
              handshakeAnalyzer ||
              diagnoseSelectedFile)) {
        throw StateError('Joint parent-only purpose');
      }
      verify();
      if (_sourceOnlyStaging &&
              (prepareAnalyzerInputs ||
                  reviewPublishers ||
                  handshakeAnalyzer ||
                  prepareWorkspace && !diagnoseSelectedFile) ||
          prepareAnalyzerInputs && !prepareWorkspace ||
          reviewPublishers && (!prepareWorkspace || prepareAnalyzerInputs) ||
          handshakeAnalyzer &&
              (!prepareWorkspace ||
                  prepareAnalyzerInputs ||
                  reviewPublishers) ||
          diagnoseSelectedFile &&
              (!prepareWorkspace ||
                  prepareAnalyzerInputs ||
                  reviewPublishers ||
                  handshakeAnalyzer) ||
          sealed == null ||
          _stageParentHandle == null ||
          sealed.population.payload.launch.contextJson !=
              _population!.payload.launch.contextJson ||
          !setup.descriptorsInstalled ||
          !plan._staging ||
          _stagingPreflightProbe != null ||
          _metadataProbe != null ||
          _producerProbe != null) {
        throw StateError('Original sealed staging preflight unavailable.');
      }
      consumed = true; // Before allocation/current-owner callbacks.
      final launch = sealed.population.payload.launch;
      final stage = _stageParentHandle!;
      final admission = _NativeStagingCallAdmission(
        request,
        _admissionOwner,
        launch,
        setup,
        plan,
        stage,
        checkCall,
        preparesWorkspace: prepareWorkspace,
        preparesAnalyzerInputs: prepareAnalyzerInputs,
        reviewsPublishers: reviewPublishers,
        handshakesAnalyzer: handshakeAnalyzer,
        diagnosesSelectedFile: diagnoseSelectedFile,
        sourceOnly: _sourceOnlyStaging,
        jointPurpose: jointPurpose,
      );
      final probe = _NativeStagingPreflightProbe(
        request,
        _admissionOwner,
        pipes,
        launch,
        sealed.root.publicationObservation,
        _workspaceStamp!.publicationObservation,
        stage.original.publicationObservation,
        (handshakeAnalyzer || diagnoseSelectedFile)
            ? handshakeBudget!
            : _observerStartup!,
        () => request._isJoint
            ? _NativeFixedCall.jointPrecheck(
                jointPurpose,
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              )
            : _sourceOnlyStaging
            ? (diagnoseSelectedFile
                  ? _NativeFixedCall.sourceOnlyDiagnostics(
                      _preparedPython!,
                      launch.contextJson,
                      setup,
                      checkCall,
                    )
                  : _NativeFixedCall.sourceOnlyStagingPreflight(
                      _preparedPython!,
                      launch.contextJson,
                      setup,
                      checkCall,
                    ))
            : diagnoseSelectedFile
            ? _NativeFixedCall.stagingSelectedFileDiagnostics(
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              )
            : handshakeAnalyzer
            ? _NativeFixedCall.stagingAnalyzerHandshake(
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              )
            : reviewPublishers
            ? _NativeFixedCall.stagingPublisherReview(
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              )
            : prepareAnalyzerInputs
            ? _NativeFixedCall.stagingAnalyzerInputs(
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              )
            : prepareWorkspace
            ? _NativeFixedCall.stagingPrepare(
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              )
            : _NativeFixedCall.stagingPreflight(
                _preparedPython!,
                launch.contextJson,
                setup,
                checkCall,
              ),
        admission,
        lifetimeCheck,
        _afterMetadataGroup,
        _afterMetadataFrame,
        beginOutput: prepareWorkspace
            ? () {
                lifetimeCheck();
                if (_stageOutputEntered) {
                  throw StateError('Staging output already consumed.');
                }
                _stageOutputEntered = true;
                _afterStagingOutput?.call();
                lifetimeCheck();
              }
            : null,
        afterResult: prepareWorkspace ? _afterStagingResult : null,
      );
      _stagingPreflightProbe = probe; // Before any native publication.
      if (jointPurpose == _JointOriginalPrecheckPurpose.markerProbe) {
        if (_markerRetirement != null || outputSeal == null) {
          throw StateError('Marker retirement already retained.');
        }
        _markerRetirement = _NativeMarkerRetirementGuard._(
          this,
          request,
          epoch,
          sealed,
          stage,
          outputSeal,
          probe,
        );
      }
      return probe.run();
    }

    var argumentsPrepared = false;
    void prepareArguments() {
      verify();
      if (sealed == null || !setup.descriptorsInstalled || argumentsPrepared) {
        throw StateError('Fixed metadata argument preparation unavailable.');
      }
      argumentsPrepared = true; // One attempt, including allocation failures.
      final call = createCall();
      try {
        call.verifyArguments();
      } finally {
        call.dispose();
      }
    }

    var workspaceArgumentsPrepared = false;
    void prepareWorkspaceArguments() {
      verify();
      if (sealed == null ||
          !setup.descriptorsInstalled ||
          workspaceArgumentsPrepared) {
        throw StateError('Fixed workspace arguments unavailable.');
      }
      workspaceArgumentsPrepared = true;
      final call = createWorkspaceCall();
      try {
        call.verifyArguments();
      } finally {
        call.dispose();
      }
    }

    var publicationArgumentsPrepared = false;
    void preparePublicationArguments() {
      verify();
      if (sealed == null ||
          !setup.descriptorsInstalled ||
          publicationArgumentsPrepared) {
        throw StateError('Fixed publication arguments unavailable.');
      }
      publicationArgumentsPrepared = true;
      final call = createPublicationCall();
      try {
        call.verifyArguments();
      } finally {
        call.dispose();
      }
    }

    bool catalogFilesystemAdmitted() {
      verify();
      if (sealed == null) {
        throw StateError('Sealed catalog profile unavailable.');
      }
      final observed = _NativeCatalogFilesystem.read(
        _transportCreationHandle!.fd,
      );
      verify();
      return observed.admitted;
    }

    void verifyCatalogHandle() {
      if (consumed || sealed == null || _catalogHandle != null) {
        _catalogHandle?.invalidate();
        throw StateError('Catalog handle preparation unavailable.');
      }
      void originalWithoutCatalog() {
        _verifyOriginalHandoff(request, epoch, sealed, catalog: false);
        if (!pipes.prepared) throw StateError('Original pipe borrow inactive.');
        for (final endpoint in pipes._endpoints) {
          endpoint.verify(configured: true);
        }
      }

      originalWithoutCatalog(); // Expired borrows cannot publish even an empty resource owner.
      final handle = _NativeCatalogHandleAcquisition(
        _transportCreationHandle!,
        sealed.root,
        originalWithoutCatalog,
        _afterCatalogWitness,
        _afterCatalogStream,
        _afterCatalogRecord,
      );
      _catalogHandle =
          handle; // Before any native open or fallible first witness.
      handle.run();
      verify();
    }

    ImportedLinkedDartCatalogObserverLaunch createObserverLaunch() {
      final startup = _observerStartup!;
      void fence() {
        verify();
        if (consumed || sealed == null) {
          throw StateError('Observer launch owner unavailable.');
        }
      }

      return startup.prepare(fence, () {
        final transport = _Stamp.tryDescriptor(_transportCreationHandle!.fd);
        final workspace = _Stamp.tryDescriptor(_workspaceCreationHandle!.fd);
        fence();
        if (transport == null || workspace == null) {
          throw StateError('Original observer parent unavailable.');
        }
        return ImportedLinkedDartCatalogObserverLaunch._create(
          sealed!.population.payload.launch,
          transport.publicationObservation,
          workspace.publicationObservation,
          startup.remaining(),
        );
      });
    }

    Future<void> runObserverProbe() {
      if (request._isJoint) throw StateError('Joint parent-only purpose');
      verify();
      if (sealed == null ||
          !setup.descriptorsInstalled ||
          _observerProbe != null ||
          _metadataProbe != null) {
        throw StateError('Fixed observer owner unavailable.');
      }
      final launch = createObserverLaunch();
      consumed = true;
      final probe = _NativeFixedObserverProbe(
        request._linkedOnly,
        _admissionOwner,
        pipes,
        launch,
        _observerStartup!,
        () => _NativeFixedCall.catalogObserver(
          _preparedPython!,
          launch,
          setup,
          checkCall,
        ),
        lifetimeCheck,
      );
      _observerProbe = probe; // Before allocation/callback/kernel work.
      return probe.run();
    }

    void sessionInputFence() {
      if (sessionInvalidated) {
        throw StateError('Session readback invalidated.');
      }
      _verifyImmutableInputs(request, epoch, sealed!);
      _observerStartup!.remaining();
      if (sessionInvalidated) {
        throw StateError('Session readback invalidated.');
      }
      _verifyImmutableInputs(
        request,
        epoch,
        sealed,
      ); // Clock callback may Stop the owner.
    }

    void readSession(int expectedPid) {
      if (consumed ||
          sealed == null ||
          sessionAttempted ||
          _sessionReadback != null) {
        sessionInvalidated = true;
        _sessionReadback?.invalidate();
        throw StateError('Session readback unavailable.');
      }
      sessionAttempted =
          true; // Before clock/owner callbacks or ledger publication.

      try {
        sessionInputFence(); // Expired borrows cannot publish even an empty resource owner.
        final readback = _NativeSessionReadback(
          _transportCreationHandle!,
          expectedPid,
          sessionInputFence,
          _afterSessionWitness,
          _afterSessionClose,
        );
        _sessionReadback = readback; // Before native open/first witness.
        readback.run();
      } catch (_) {
        sessionInvalidated = true;
        _sessionReadback?.invalidate();
        rethrow;
      }
    }

    Future<void> runProducerProbe([_NativeFixedInvocationSession? continuity]) {
      if (request._isJoint) throw StateError('Joint parent-only purpose');
      if (consumed) {
        _producerProbe?.stop();
        throw StateError('Producer handoff already consumed.');
      }
      verify();
      if (sealed == null ||
          request.supportManifest == null ||
          request.diagnosticsProfile !=
              ImportedLinkedDartDiagnosticsRequest.supportProfile ||
          !setup.descriptorsInstalled ||
          _producerProbe != null ||
          _metadataProbe != null ||
          _observerProbe != null ||
          sessionAttempted ||
          sessionInvalidated ||
          _sessionReadback != null) {
        throw StateError('Fixed producer owner unavailable.');
      }
      consumed = true;
      final probe = _NativeFixedProducerProbe(
        request._linkedOnly,
        _admissionOwner,
        pipes,
        sealed.population.payload.launch,
        sealed.root.publicationObservation,
        _workspaceCreationHandle!.original.publicationObservation,
        _observerStartup!,
        () => switch (continuity?.producerPurpose) {
          _NativeFixedProgram.workspaceSdkReview =>
            _NativeFixedCall.workspaceSdkReview(
              _preparedPython!,
              sealed.population.payload.launch.contextJson,
              setup,
              checkCall,
            ),
          _NativeFixedProgram.workspaceOwnershipPrecheck =>
            _NativeFixedCall.workspaceOwnershipPrecheck(
              _preparedPython!,
              sealed.population.payload.launch.contextJson,
              setup,
              checkCall,
            ),
          _NativeFixedProgram.workspaceSnapshotPrecheck =>
            _NativeFixedCall.workspaceSnapshotPrecheck(
              _preparedPython!,
              sealed.population.payload.launch.contextJson,
              setup,
              checkCall,
            ),
          _ => _NativeFixedCall.workspacePublicationProbe(
            _preparedPython!,
            sealed.population.payload.launch.contextJson,
            setup,
            checkCall,
          ),
        },
        lifetimeCheck,
        () => _verifyImmutableInputs(request, epoch, sealed),
        (producer) async {
          if (sessionAttempted ||
              sessionInvalidated ||
              _sessionReadback != null) {
            throw StateError('Producer session transition already consumed.');
          }
          sessionAttempted = true; // Before any owner/clock/native callback.
          try {
            sessionInputFence();
            final readback = _NativeSessionReadback(
              _transportCreationHandle!,
              producer.requireCurrentChild(),
              sessionInputFence,
              _afterSessionWitness,
              _afterSessionClose,
            );
            _sessionReadback =
                readback; // Original parent ledger owns retirement.
            readback.run();
            producer.verifySession(
              readback,
              _transportCreationHandle!,
              _workspaceCreationHandle!,
            );
            if (_outputObserverResources != null) {
              throw StateError('Output observer resources already retained.');
            }
            final resources = ImportedLinkedDartObserverResources._(
              request._linkedOnly,
              _admissionOwner,
              () => producer.verifySession(
                readback,
                _transportCreationHandle!,
                _workspaceCreationHandle!,
              ),
              null,
              null,
            );
            _outputObserverResources = resources; // Before resource callbacks.
            resources.prepare();
            resources._installOriginalDescriptors(
              _workspaceCreationHandle!,
              _transportCreationHandle!,
              readback,
            );
            resources.verify();
            resources._prepareObserverContext(
              sealed.population.payload.launch,
              _observerStartup!,
            );
            await resources._runObserver(
              _preparedPython!,
              () {
                if (File(request.python).resolveSymbolicLinksSync() !=
                        _preparedPython ||
                    !_preparedPythonStamp!.sameFile(
                      _Stamp.read(_preparedPython!),
                    )) {
                  throw const FileSystemException(
                    'Configured interpreter changed.',
                  );
                }
              },
              _observerStartup!,
              continuity,
            );
            if (_publishedOutput != null) {
              throw StateError('Published output already retained.');
            }
            final output = _NativePublishedOutputWitness(
              producer,
              readback,
              resources,
              _transportCreationHandle!,
              _workspaceCreationHandle!,
              sessionInputFence,
              sealed.files,
              _afterPublishedAnchorClose,
            );
            _publishedOutput = output; // Before capture/clock/owner callbacks.
            output.capture();
          } catch (_) {
            sessionInvalidated = true;
            _sessionReadback?.invalidate();
            rethrow;
          }
        },
        continuity,
      );
      _producerProbe = probe; // Before allocation/callback/native publication.
      return probe.run();
    }

    Future<void> runFixedWorkspaceLifecycle([
      _NativeFixedProgram purpose =
          _NativeFixedProgram.workspacePublicationProbe,
    ]) {
      if (request._isJoint) throw StateError('Joint parent-only purpose');
      verify();
      if (sealed == null) {
        throw StateError('Original sealed lifecycle unavailable.');
      }
      return runProducerProbe(
        _NativeFixedInvocationSession(
          sealed.population.payload.launch,
          setup,
          _observerStartup!,
          _admissionOwner,
          checkCall,
          purpose,
        ),
      );
    }

    final borrow = ImportedLinkedDartOriginalHandoff._(
      verify,
      () {
        verify();
        setup._parentInstallDescriptors(
          request: request,
          issuer: _admissionOwner,
          plan: plan,
        );
      },
      () => setup.descriptorsInstalled,
      prepareArguments,
      runProbe,
      prepareWorkspaceArguments,
      preparePublicationArguments,
      catalogFilesystemAdmitted,
      verifyCatalogHandle,
      createObserverLaunch,
      runObserverProbe,
      () {
        if (consumed || sealed == null) {
          throw StateError('Original input-phase borrow unavailable.');
        }
        _verifyImmutableInputs(request, epoch, sealed);
      },
      readSession,
      () {
        if (consumed || sealed == null || _sessionReadback == null) {
          throw StateError('Current session borrow unavailable.');
        }
        _sessionReadback!.current();
      },
      runProducerProbe,
      runFixedWorkspaceLifecycle,
      () => runFixedWorkspaceLifecycle(
        _NativeFixedProgram.workspaceSnapshotPrecheck,
      ),
      () => runFixedWorkspaceLifecycle(
        _NativeFixedProgram.workspaceOwnershipPrecheck,
      ),
      () async {
        await runFixedWorkspaceLifecycle(
          _NativeFixedProgram.workspaceSdkReview,
        );
        _verifyOriginalOwner(request, epoch);
        final output = _publishedOutput;
        if (output == null) {
          throw StateError('Original SDK output unavailable.');
        }
        output.verify();
        return _producerProbe!.sdkObservation;
      },
      runStagingPreflight,
      () => runStagingPreflight(prepareWorkspace: true),
      () => runStagingPreflight(
        prepareWorkspace: true,
        prepareAnalyzerInputs: true,
      ),
      () => runStagingPreflight(prepareWorkspace: true, reviewPublishers: true),
      () =>
          runStagingPreflight(prepareWorkspace: true, handshakeAnalyzer: true),
      () => runStagingPreflight(
        prepareWorkspace: true,
        diagnoseSelectedFile: true,
      ),
      () {
        final output = _publishedOutput;
        if (output == null) {
          throw StateError('Original published output unavailable.');
        }
        output.verify();
      },
      () {
        // Expired borrows fail before touching a retained cleanup handle.
        _verifyOriginalOwner(request, epoch);
        if (_anchorTransferRequested || _anchorTransferInvalidated) {
          _anchorTransferInvalidated = true;
          throw StateError('Published directory transfer already attempted.');
        }
        _anchorTransferRequested = true;
        try {
          final output = _publishedOutput;
          if (output == null) throw StateError('Published output unavailable.');
          output.verify();
        } catch (_) {
          _anchorTransferInvalidated = true;
          rethrow;
        }
      },
    );
    await callback(borrow);
    if (consumed) {
      if (_producerProbe != null) {
        await _producerProbe!.result;
        _verifyImmutableInputs(request, epoch, sealed!);
        if (_sessionReadback == null) {
          throw StateError('Original producer readback unavailable.');
        }
        _producerProbe!.verifySession(
          _sessionReadback!,
          _transportCreationHandle!,
          _workspaceCreationHandle!,
        );
        final resources = _outputObserverResources;
        if (resources == null) {
          throw StateError('Output observer resources unavailable.');
        }
        resources._verifyObserved();
        final output = _publishedOutput;
        if (output == null) {
          throw StateError('Published output capture missing.');
        }
        output.verify();
        if (_anchorTransferRequested && !_retainPublishedAnchor) {
          throw StateError('Published directory transfer invalidated.');
        }
      } else if (_stagingPreflightProbe != null) {
        await _stagingPreflightProbe!.result;
        lifetimeCheck();
        if (!_stagingPreflightProbe!.succeeded ||
            !_stagingPreflightProbe!.processSettled) {
          throw StateError('Original staging preflight failed.');
        }
        if (_stageOutputEntered) {
          _confirmStagingRetirement(request, epoch, sealed!);
        }
      } else if (_observerProbe != null) {
        await _observerProbe!.result;
        lifetimeCheck();
        if (!_observerProbe!.succeeded) {
          throw StateError('Fixed observer failed.');
        }
      } else {
        await _metadataProbe!.result;
        lifetimeCheck();
        if (!_metadataProbe!.succeeded) {
          throw StateError('Fixed metadata probe failed.');
        }
      }
    } else {
      verify(); // A callback cannot catch a revoked borrow and return success.
    }
  }

  void _verifySealedWitnessActive(
    OriginalDartStagingRequest request,
    _NativeSealedHandoffWitness witness,
  ) {
    if (!identical(_population, witness.population) ||
        !identical(_sealedCheck, witness.check) ||
        !witness.check.verified ||
        !witness.check.closureConfirmed ||
        _populationRetirement != null ||
        !transportPopulated ||
        witness.digest != request.digest ||
        witness.nonce != witness.population.payload.launch.nonce ||
        !_transportCreationHandle!.original.sameIdentity(witness.root) ||
        _transportCreationHandle!.original.mode != witness.root.mode) {
      throw StateError('Sealed handoff witness inactive.');
    }
  }

  // A prerequisite for controlled output phases, NOT a publication admission.
  // Observe only the five immutable entries through their original parent FD.
  void _verifyImmutableInputs(
    OriginalDartStagingRequest request,
    Object epoch,
    _NativeSealedHandoffWitness witness,
  ) {
    void fence() {
      _verifyOriginalOwner(request, epoch);
      _verifySealedWitnessActive(request, witness);
      final root = _Stamp.tryDescriptor(_transportCreationHandle!.fd);
      final workspace = _Stamp.tryDescriptor(_workspaceCreationHandle!.fd);
      if (root == null ||
          workspace == null ||
          !witness.root.sameIdentity(root) ||
          !witness.root.sameOwner(root) ||
          witness.root.mode != root.mode) {
        throw StateError(
          'Original input-phase parent identity or owner changed.',
        );
      }
      // Native directory link count changes with regular output entries on
      // this host (five inputs:7, plus one marker:8). Links/size/timestamps must
      // be bound by the later acknowledged output witness, not this input-only
      // fence. Each immutable file still requires its FULL original stamp.
      if (!_workspaceStamp!.sameFile(workspace)) {
        throw StateError('Original input-phase workspace changed.');
      }
      final pipes = _ownedPipes;
      if (pipes == null || !pipes.prepared) {
        throw StateError('Original input-phase pipes inactive.');
      }
      for (final endpoint in pipes._endpoints) {
        endpoint.verify(configured: true);
      }
    }

    fence();
    final expected = {
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    };
    if (witness.files.length != 5 ||
        !witness.files.keys.toSet().containsAll(expected)) {
      throw StateError('Original fixed input witnesses unavailable.');
    }
    for (final file in witness.files.entries) {
      fence();
      if (!file.value.sameFile(
        _Stamp.atDescriptor(_transportCreationHandle!.fd, file.key),
      )) {
        throw StateError('Original immutable input changed.');
      }
    }
    fence();
  }

  // Only this original admitted staging purpose may change the retained stage
  // parent's output metadata. Both input parents and all five files stay frozen.
  void _verifyStagingInputs(
    OriginalDartStagingRequest request,
    Object epoch,
    _NativeSealedHandoffWitness witness,
  ) {
    _verifyStageMetadata(
      request,
      witness,
      _NativeActiveStageMetadataRole(this, request, epoch),
    );
  }

  void _verifyStageMetadata(
    OriginalDartStagingRequest request,
    _NativeSealedHandoffWitness witness,
    _NativeStageMetadataRole role,
  ) {
    role.verify();
    _verifySealedWitnessActive(request, witness);
    final stage = _stageParent!, handle = _stageParentHandle!;
    void fence() {
      role.verify();
      _checkContainerNames({transport.path, workspace.path});
      final held = _Stamp.tryDescriptor(handle.fd);
      final entry = _Stamp.atDescriptor(
        _workspaceCreationHandle!.fd,
        path.basename(stage.path),
      );
      bool sameStage(_Stamp value) =>
          handle.original.sameIdentity(value) &&
          handle.original.sameOwner(value) &&
          handle.original.mode == value.mode;
      if (held == null ||
          !handle.original.sameIdentity(held) ||
          !handle.original.sameOwner(held) ||
          handle.original.mode != held.mode ||
          !sameStage(entry) ||
          !sameStage(_Stamp.read(stage.path)) ||
          stage.resolveSymbolicLinksSync() != stage.path ||
          !_containerStamp!.sameFile(_Stamp.read(_container!.path)) ||
          !_workspaceStamp!.sameFile(
            _Stamp.tryDescriptor(_workspaceCreationHandle!.fd)!,
          ) ||
          !_workspaceStamp!.sameFile(_Stamp.read(workspace.path)) ||
          !witness.root.sameFile(
            _Stamp.tryDescriptor(_transportCreationHandle!.fd)!,
          ) ||
          !witness.root.sameFile(_Stamp.read(transport.path))) {
        throw StateError('Original staging input or output identity changed.');
      }
    }

    fence();
    final workspaceEntries = workspace.listSync(followLinks: false);
    final inputNames = transport
        .listSync(followLinks: false)
        .map((entry) => path.basename(entry.path))
        .toSet();
    if (workspaceEntries.length != 1 ||
        workspaceEntries.single.path != stage.path ||
        inputNames.length != 5 ||
        witness.files.length != 5 ||
        !inputNames.containsAll(witness.files.keys)) {
      throw StateError('Original staging parent catalog changed.');
    }
    for (final file in witness.files.entries) {
      fence();
      if (!file.value.sameFile(
        _Stamp.atDescriptor(_transportCreationHandle!.fd, file.key),
      )) {
        throw StateError('Original staging source changed.');
      }
    }
    fence();
    // No fault-injection callback follows these final immutable file stamps.
    for (final file in witness.files.entries) {
      if (!file.value.sameFile(
        _Stamp.atDescriptor(_transportCreationHandle!.fd, file.key),
      )) {
        throw StateError('Original final staging source changed.');
      }
    }
    role.verify();
  }

  void _confirmMarkerRetirement(_NativeMarkerRetirementGuard guard) {
    if (!identical(_markerRetirement, guard)) {
      throw StateError('Marker retirement guard differs.');
    }
    final role = _NativeMarkerRetirementMetadataRole(guard);
    _verifyStageMetadata(guard.request, guard.witness, role);
    final before = _Stamp.tryDescriptor(guard.handle.fd)!;
    if (_stageParent!.listSync(followLinks: false).isNotEmpty) {
      throw StateError('Marker output is not empty.');
    }
    _verifyStageMetadata(guard.request, guard.witness, role);
    final after = _Stamp.tryDescriptor(guard.handle.fd)!;
    if (!before.sameFile(after) ||
        !after.sameFile(_Stamp.read(_stageParent!.path)) ||
        _stageParent!.listSync(followLinks: false).isNotEmpty) {
      throw StateError('Marker absence observation changed.');
    }
    _verifyStageMetadata(guard.request, guard.witness, role);
    _requireMarkerFinalStamp(
      guard.handle.original,
      before,
      after,
      _Stamp.tryDescriptor(guard.handle.fd)!,
    );
    guard.verifyRetirement();
    // Never overwrite the creator handle or the legacy staging final stamp.
    guard.ack = _NativeMarkerRetirementAck._(guard, guard.handle, after);
  }

  void _confirmStagingRetirement(
    OriginalDartStagingRequest request,
    Object epoch,
    _NativeSealedHandoffWitness witness,
  ) {
    final probe = _stagingPreflightProbe;
    if (!_stageOutputEntered ||
        _stageOutputConfirmed ||
        probe == null ||
        !probe.succeeded ||
        !probe.processSettled ||
        !probe._done.isCompleted) {
      throw StateError('Original settled staging proof unavailable.');
    }
    _verifyStagingInputs(request, epoch, witness);
    final before = _Stamp.tryDescriptor(_stageParentHandle!.fd)!;
    if (_stageParent!.listSync(followLinks: false).isNotEmpty) {
      throw StateError('Original staging output not empty.');
    }
    _verifyStagingInputs(request, epoch, witness);
    final after = _Stamp.tryDescriptor(_stageParentHandle!.fd)!;
    if (!before.sameFile(after) ||
        !after.sameFile(_Stamp.read(_stageParent!.path)) ||
        _stageParent!.listSync(followLinks: false).isNotEmpty) {
      throw StateError('Original staging absence observation changed.');
    }
    _verifyStagingInputs(request, epoch, witness);
    if (!after.sameFile(_Stamp.tryDescriptor(_stageParentHandle!.fd)!)) {
      throw StateError('Original final staging stamp changed.');
    }
    _checkActive();
    if (!identical(_handoffEpoch, epoch)) {
      throw StateError('Original staging confirmation epoch expired.');
    }
    _stageFinalStamp =
        after; // Specific settled transition, never creator replacement.
    _stageOutputConfirmed = true;
  }

  void _verifySealedHandoff(
    OriginalDartStagingRequest request,
    _NativeSealedHandoffWitness witness, {
    bool catalog = true,
  }) {
    _verifySealedWitnessActive(request, witness);
    void fence() {
      _checkContainerNames({transport.path, workspace.path});
      if (!_containerStamp!.sameFile(_Stamp.read(_container!.path)) ||
          transport.resolveSymbolicLinksSync() != transport.path ||
          workspace.resolveSymbolicLinksSync() != workspace.path ||
          !_workspaceStamp!.sameFile(_Stamp.read(workspace.path)) ||
          !_workspaceCatalogPrepared() ||
          !witness.root.sameFile(
            _Stamp.tryDescriptor(_transportCreationHandle!.fd)!,
          ) ||
          !witness.root.sameFile(_Stamp.read(transport.path))) {
        throw StateError('Sealed original handoff changed.');
      }
    }

    fence();
    if (catalog) {
      final names = transport
          .listSync(followLinks: false)
          .map((e) => path.basename(e.path))
          .toSet();
      if (names.length != 5 || !names.containsAll(witness.files.keys)) {
        throw StateError('Sealed handoff catalog changed.');
      }
    }
    for (final file in witness.files.entries) {
      if (!file.value.sameFile(
        _Stamp.atDescriptor(_transportCreationHandle!.fd, file.key),
      )) {
        throw StateError('Sealed handoff file changed.');
      }
    }
    fence();
    _checkActive();
  }

  void _closePreparationResources() {
    Object? failure;
    for (final close in <void Function()>[
      if (_publishedOutput?._anchor != null && !_retainPublishedAnchor)
        _publishedOutput!._anchor!.close,
      if (_outputObserverResources != null) _outputObserverResources!.close,
      if (_sessionReadback != null) _sessionReadback!.retire,
      if (_catalogHandle != null) _catalogHandle!.retire,
      if (_spawnSetup != null) _spawnSetup!.close,
      if (_ownedPipes != null) _ownedPipes!.close,
      _closeCreationHandles,
    ]) {
      try {
        close();
      } catch (error) {
        failure ??= error;
      }
    }
    // A later resource close callback can Stop/revoke transfer or fail after
    // the anchor was skipped. Drain independently known ownership in that case.
    if (failure != null || !_retainPublishedAnchor) {
      try {
        _publishedOutput?._anchor?.close();
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }

  void _checkContainerNames(Set<String> expected) {
    final container = _container, stamp = _containerStamp;
    if (container == null ||
        stamp == null ||
        !stamp.sameIdentity(_Stamp.read(container.path)) ||
        _Stamp.read(container.path).mode != stamp.mode ||
        container.resolveSymbolicLinksSync() != container.path) {
      throw const FileSystemException('Native container identity changed.');
    }
    _beforeContainerEnumeration?.call();
    final names = container
        .listSync(followLinks: false)
        .map((entry) => entry.path)
        .toSet();
    if (names.length != expected.length || !names.containsAll(expected)) {
      throw const FileSystemException('Unknown native container contents.');
    }
  }

  void _closeTransportDescriptor() {
    final fd = _transportDescriptor;
    if (fd == null) return;
    if (_transportCloseAttempted) {
      _unknown = true;
      throw const FileSystemException(
        'Transport descriptor closure ownership unknown.',
      );
    }
    final expected = _transportDescriptorIdentity ?? _transportStamp;
    final current = _Stamp.tryDescriptor(fd);
    if (expected == null ||
        current == null ||
        !expected.sameIdentity(current)) {
      _unknown = true;
      throw const FileSystemException(
        'Transport descriptor ownership unknown.',
      );
    }
    _transportCloseAttempted = true;
    final code = _TransportNative.close(fd);
    if (!_confirmDescriptorClosure(fd, code, _afterTransportClose)) {
      _unknown = true;
      throw const FileSystemException(
        'Transport descriptor closure unconfirmed.',
      );
    }
    _transportDescriptor = null;
    _transportDescriptorIdentity = null;
    _transportCloseAttempted = false;
  }

  void _verifyHeldEmptyTransport() {
    if (_transportDescriptor != null) {
      throw StateError('Transport descriptor unsettled.');
    }
    final fd = _TransportNative.openDirectory(transport.path);
    if (fd < 0) {
      throw const FileSystemException('Transport directory open failed.');
    }
    _transportDescriptor = fd; // Register before its first fallible fstat.
    try {
      final stamp = _Stamp.tryDescriptor(fd);
      _transportDescriptorIdentity = stamp;
      final descriptorFlags = _TransportNative.flags(fd);
      if (stamp == null ||
          !(_retiredTransportStamp ?? _transportStamp)!.sameFile(stamp) ||
          descriptorFlags < 0 ||
          descriptorFlags & 1 != 1 ||
          !(_retiredTransportStamp ?? _transportStamp)!.sameFile(
            _Stamp.read(transport.path),
          ) ||
          transport.resolveSymbolicLinksSync() != transport.path) {
        throw const FileSystemException(
          'Transport descriptor identity changed.',
        );
      }
    } finally {
      _closeTransportDescriptor();
    }
  }

  bool _workspaceCatalogPrepared() {
    final stage = _stageParent;
    final entries = workspace.listSync(followLinks: false);
    if (stage == null || _stageRetired) {
      return entries.isEmpty &&
          (stage == null ||
              FileSystemEntity.typeSync(stage.path, followLinks: false) ==
                  FileSystemEntityType.notFound);
    }
    if (_stageOutputEntered && !_stageOutputConfirmed) return false;
    final marker = _markerRetirement;
    if (marker?.entered == true) {
      try {
        marker!.verifyAckCurrent();
      } catch (_) {
        return false;
      }
    }
    final stamp =
        marker?.ack?.finalStamp ?? _stageFinalStamp ?? _stageParentStamp;
    return stamp != null &&
        entries.length == 1 &&
        entries.single.path == stage.path &&
        stage.resolveSymbolicLinksSync() == stage.path &&
        stamp.sameFile(_Stamp.read(stage.path)) &&
        stage.listSync(followLinks: false).isEmpty;
  }

  Future<void> _createStageParent(String nonce) async {
    verifyEmpty();
    if (_stageParent != null || _stageNonce != null) {
      throw StateError('Original stage parent already attempted.');
    }
    _stageNonce = nonce; // A failed attempt cannot be retried under a new name.
    final parent = _workspaceCreationHandle!;
    parent.verify();
    final before = _workspaceStamp!;
    final name = 'stage-parent-$nonce';
    _beforeDirectoryCreate?.call(workspace.path, name);
    _checkActive();
    verifyEmpty();
    _creationInFlight = true;
    final result = _TransportNative.createDirectoryAt(parent.fd, name);
    if (result != 0) {
      throw const FileSystemException(
        'Original stage parent creation refused.',
      );
    }
    final created = Directory(path.join(workspace.path, name));
    _stageParent =
        created; // Exclusive return retained before any metadata/callback.
    _beforeDirectoryWitness?.call(created.path);
    final stamp = _Stamp.atDescriptor(parent.fd, name);
    _stageParentStamp = stamp;
    final fd = _TransportNative.openDirectoryAt(parent.fd, name);
    if (fd < 0) {
      throw const FileSystemException('Original stage parent open refused.');
    }
    final handle = _NativeWorkspaceParentHandle(fd, stamp);
    _stageParentHandle = handle;
    _creationHandles.add(handle); // Before first descriptor metadata.
    handle.verify();
    parent.verify();
    final after = _Stamp.read(workspace.path);
    if (!before.sameIdentity(after) ||
        !before.sameOwner(after) ||
        before.mode != after.mode ||
        after.links != before.links + 1 ||
        !_workspaceCatalogPrepared()) {
      throw const FileSystemException(
        'Original stage creation transition changed.',
      );
    }
    _workspaceStamp = after; // Only the witnessed native exclusive child explains this output transition.
    _creationInFlight = false;
    await _afterDirectoryWitness?.call(created.path);
    _checkActive();
    verifyEmpty();
  }

  void _retireStageParent() {
    final stage = _stageParent;
    if (stage == null || _stageRetired) return;
    if (_stageRetirementAttempted ||
        _stageParentStamp == null ||
        _creationHandles.any((handle) => !handle.closed)) {
      throw StateError('Original stage retirement unavailable.');
    }
    _checkContainerNames({transport.path, workspace.path});
    final before = _workspaceStamp!;
    if (!_containerStamp!.sameFile(_Stamp.read(_container!.path)) ||
        !before.sameFile(_Stamp.read(workspace.path)) ||
        !(_retiredTransportStamp ?? _transportStamp)!.sameFile(
          _Stamp.read(transport.path),
        ) ||
        transport.listSync(followLinks: false).isNotEmpty ||
        !_workspaceCatalogPrepared()) {
      throw const FileSystemException(
        'Original stage retirement witnesses changed.',
      );
    }
    _stageRetirementAttempted =
        true; // Unknown rmdir effects never retry by name.
    stage.deleteSync(); // Nonrecursive; never removes a foreign descendant.
    if (FileSystemEntity.typeSync(stage.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FileSystemException('Original stage removal unconfirmed.');
    }
    final after = _Stamp.read(workspace.path);
    if (!before.sameIdentity(after) ||
        !before.sameOwner(after) ||
        before.mode != after.mode ||
        after.links != before.links - 1 ||
        workspace.listSync(followLinks: false).isNotEmpty) {
      throw const FileSystemException(
        'Original stage retirement transition changed.',
      );
    }
    _workspaceStamp = after;
    _stageRetired = true;
  }

  void verifyEmpty() {
    _checkActive();
    if (_populationAttempted && _population?.retired != true) {
      throw StateError('Populated transport needs controlled retirement.');
    }
    if (!_ready || _closed || _unknown) {
      throw StateError('Parents unavailable.');
    }
    _checkContainerNames({_transport!.path, _workspace!.path});
    if (!_containerStamp!.sameFile(_Stamp.read(_container!.path))) {
      throw const FileSystemException('Native container metadata changed.');
    }
    for (final (directory, stamp) in [
      (_transport!, (_retiredTransportStamp ?? _transportStamp)!),
      (_workspace!, _workspaceStamp!),
    ]) {
      if (!stamp.sameFile(_Stamp.read(directory.path)) ||
          directory.resolveSymbolicLinksSync() != directory.path ||
          (identical(directory, _workspace)
              ? !_workspaceCatalogPrepared()
              : directory.listSync(followLinks: false).isNotEmpty)) {
        throw const FileSystemException(
          'Native parent identity or contents changed.',
        );
      }
    }
    _verifyHeldEmptyTransport();
  }

  ImportedLinkedDartWorkspaceLaunch launch({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) => _parentLaunch(
    request: OriginalDartStagingRequest.linked(request),
    nonce: nonce,
    assets: assets,
    budgetMilliseconds: budgetMilliseconds,
  );
  ImportedLinkedDartWorkspaceLaunch _parentLaunch({
    required OriginalDartStagingRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) {
    _checkActive();
    if (_preparedDigest != request.digest ||
        _admission?.digest != request.digest ||
        !identical(_admission?.owner, _admissionOwner)) {
      throw StateError('Workspace request admission changed.');
    }
    _admission!.verify();
    verifyEmpty();
    if (_stageParent != null) {
      if (_stageRetired || _stageNonce != nonce) {
        throw StateError('Original stage context no longer available.');
      }
      if (request case JointDartStagingRequest(:final request)
          when _sourceOnlyStaging) {
        return ImportedLinkedDartWorkspaceLaunch.createJointSourceOnlyStaging(
          transportRoot: transport.path,
          transportDevice: _transportStamp!.device,
          transportInode: _transportStamp!.inode,
          workspaceRoot: workspace.path,
          workspaceDevice: _workspaceStamp!.device,
          workspaceInode: _workspaceStamp!.inode,
          stagingDevice: _stageParentStamp!.device,
          stagingInode: _stageParentStamp!.inode,
          nonce: nonce,
          request: request,
          assets: assets,
          budgetMilliseconds: budgetMilliseconds,
        );
      }
      if (_sourceOnlyStaging) {
        return ImportedLinkedDartWorkspaceLaunch.createSourceOnlyStaging(
          transportRoot: transport.path,
          transportDevice: _transportStamp!.device,
          transportInode: _transportStamp!.inode,
          workspaceRoot: workspace.path,
          workspaceDevice: _workspaceStamp!.device,
          workspaceInode: _workspaceStamp!.inode,
          stagingDevice: _stageParentStamp!.device,
          stagingInode: _stageParentStamp!.inode,
          nonce: nonce,
          request: request._linkedOnly,
          assets: assets,
          budgetMilliseconds: budgetMilliseconds,
        );
      }
      return ImportedLinkedDartWorkspaceLaunch.createStaging(
        transportRoot: transport.path,
        transportDevice: _transportStamp!.device,
        transportInode: _transportStamp!.inode,
        workspaceRoot: workspace.path,
        workspaceDevice: _workspaceStamp!.device,
        workspaceInode: _workspaceStamp!.inode,
        stagingDevice: _stageParentStamp!.device,
        stagingInode: _stageParentStamp!.inode,
        nonce: nonce,
        request: request._linkedOnly,
        assets: assets,
        budgetMilliseconds: budgetMilliseconds,
      );
    }
    return ImportedLinkedDartWorkspaceLaunch.create(
      transportRoot: transport.path,
      transportDevice: _transportStamp!.device,
      transportInode: _transportStamp!.inode,
      workspaceRoot: workspace.path,
      workspaceDevice: _workspaceStamp!.device,
      workspaceInode: _workspaceStamp!.inode,
      nonce: nonce,
      request: request._linkedOnly,
      assets: assets,
      budgetMilliseconds: budgetMilliseconds,
    );
  }

  ImportedLinkedDartTransportPayload transportPayload({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) => _parentTransportPayload(
    request: OriginalDartStagingRequest.linked(request),
    nonce: nonce,
    assets: assets,
    budgetMilliseconds: budgetMilliseconds,
  );
  ImportedLinkedDartTransportPayload _parentTransportPayload({
    required OriginalDartStagingRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) {
    // Snapshot the provider before any future writer/async handoff. Launch and
    // payload hashes must refer to these same current native-memory strings.
    final snapshot = Map<String, String>.of(assets);
    final context = _parentLaunch(
      request: request,
      nonce: nonce,
      assets: snapshot,
      budgetMilliseconds: budgetMilliseconds,
    );
    if (request case JointDartStagingRequest(:final request)) {
      return ImportedLinkedDartTransportPayload.captureJoint(
        launch: context,
        request: request,
        assets: snapshot,
      );
    }
    return ImportedLinkedDartTransportPayload.capture(
      launch: context,
      request: request._linkedOnly,
      assets: snapshot,
    );
  }

  Future<ImportedLinkedDartWorkspaceLaunch> populateTransport({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) => _parentPopulateTransport(
    request: OriginalDartStagingRequest.linked(request),
    nonce: nonce,
    assets: assets,
    budgetMilliseconds: budgetMilliseconds,
  );
  Future<ImportedLinkedDartWorkspaceLaunch> _parentPopulateTransport({
    required OriginalDartStagingRequest request,
    required String nonce,
    required Map<String, String> assets,
    required int budgetMilliseconds,
  }) async {
    if (_populationAttempted) {
      throw StateError('Transport population already attempted.');
    }
    if (_stopAfterPopulationBytes != null &&
        (_stopAfterPopulationBytes < 0 ||
            _stopAfterPopulationBytes > 4 * 1024 * 1024 + 65536)) {
      throw ArgumentError('Invalid trusted population test boundary.');
    }
    final payload = _parentTransportPayload(
      request: request,
      nonce: nonce,
      assets: assets,
      budgetMilliseconds: budgetMilliseconds,
    );
    _populationAttempted = true;
    _populationSettled = Completer<void>();
    final stop = _Stamp._allocate(1).cast<Uint8>();
    if (stop.address == 0) {
      _populationSettled!.complete();
      throw StateError('Transport stop flag unavailable.');
    }
    stop.value = _stopped ? 1 : 0;
    _populationStop = stop;
    try {
      _beforePopulationWorker?.call();
      final result = await compute(_populateFixedTransport, (
        transport.path,
        _transportStamp!,
        payload,
        stop.address,
        _stopAfterPopulationBytes,
      ));
      _population =
          result; // Retain every returned FD/partial witness BEFORE Stop.
      if (!result.sealed || result.failure != null) {
        throw StateError(result.failure ?? 'Transport population failed.');
      }
      _checkActive();
      return payload.launch;
    } catch (_) {
      _unknown = true;
      rethrow;
    } finally {
      _populationStop = null;
      _Stamp._free(stop.cast());
      _populationSettled!.complete();
    }
  }

  /// Verify current owned sealed outputs only. This does not mint a handoff,
  /// creator, read-consent or execution grant and is never restored from history.
  @visibleForTesting
  Future<void> verifyPopulatedTransportForTesting({
    required ImportedLinkedDartDiagnosticsRequest request,
    required String nonce,
    required Map<String, String> assets,
  }) => _verifyPopulatedTransport(
    request: OriginalDartStagingRequest.linked(request),
    nonce: nonce,
    assets: assets,
  ).then<void>((_) {});

  Future<_NativeSealedHandoffWitness> _verifyPopulatedTransport({
    required OriginalDartStagingRequest request,
    required String nonce,
    required Map<String, String> assets,
  }) async {
    _checkActive();
    final population = _population;
    if (_closed ||
        _sealedCheckAttempted ||
        population == null ||
        _populationRetirement != null ||
        !transportPopulated ||
        _preparedDigest != request.digest ||
        population.payload.launch.requestDigest != request.digest ||
        population.payload.launch.nonce != nonce) {
      throw StateError('Current sealed transport unavailable.');
    }
    // Pure current-memory bindings precede any new output read.
    _parentCapturePayload(
      launch: population.payload.launch,
      request: request,
      assets: Map<String, String>.of(assets),
    );
    _admission!.verify();
    _sealedCheckAttempted = true;
    _sealedCheckSettled = Completer<void>();
    final stop = _Stamp._allocate(1).cast<Uint8>();
    if (stop.address == 0) {
      _sealedCheckSettled!.complete();
      throw StateError('Sealed verification flag unavailable.');
    }
    stop.value = _stopped ? 1 : 0;
    _populationStop = stop;
    try {
      _sealedWorkerEntered = true;
      final result = await compute(_checkSealedTransport, (
        population,
        stop.address,
      ));
      _sealedCheck =
          result; // Retain unknown FD outcomes before later Stop checks.
      if (!result.verified ||
          !result.closureConfirmed ||
          result.failure != null) {
        throw StateError('Current sealed readback refused.');
      }
      _afterSealedVerification?.call();
      _checkActive();
      _admission!.verify();
      if (_populationRetirement != null ||
          !identical(_population, population)) {
        throw StateError('Sealed population lifetime changed.');
      }
      void containerFence() {
        _checkContainerNames({transport.path, workspace.path});
        if (!_containerStamp!.sameFile(_Stamp.read(_container!.path)) ||
            transport.resolveSymbolicLinksSync() != transport.path ||
            workspace.resolveSymbolicLinksSync() != workspace.path ||
            !_workspaceStamp!.sameFile(_Stamp.read(workspace.path)) ||
            !_workspaceCatalogPrepared()) {
          throw StateError('Sealed container changed.');
        }
      }

      containerFence();
      final expected = population.expectedRoot!;
      if (!expected.sameFile(_Stamp.read(transport.path))) {
        throw StateError('Sealed root changed.');
      }
      for (final file in population.files.entries) {
        if (!file.value.sameFile(
          _Stamp.read(path.join(transport.path, file.key)),
        )) {
          throw StateError('Sealed entry changed.');
        }
      }
      if (!expected.sameFile(_Stamp.read(transport.path))) {
        throw StateError('Sealed root changed.');
      }
      containerFence();
      _checkActive();
      return _NativeSealedHandoffWitness(
        population,
        result,
        request.digest,
        nonce,
      );
    } catch (_) {
      _unknown = true;
      rethrow;
    } finally {
      _populationStop = null;
      _Stamp._free(stop.cast());
      _sealedCheckSettled!.complete();
    }
  }

  Future<void> retireTransport() {
    if (_stageOutputEntered && !_stageOutputConfirmed ||
        _markerRetirement?.entered == true && _markerRetirement?.ack == null) {
      // A successful child packet or empty pathname never substitutes for the
      // original settled parent-side proof. Preserve all sealed inputs too.
      return Future.error(
        StateError('Original staging retirement unconfirmed.'),
      );
    }
    if (_stagingPreflightProbe != null &&
        !_stagingPreflightProbe!._done.isCompleted) {
      // Denial precedes any retirement attempt/cache: a running reader still owns inputs.
      return Future.error(
        StateError('Staging preflight still owns sealed inputs.'),
      );
    }
    if (_markerRetirement?.entered == true && _populationRetirement == null) {
      try {
        _markerRetirement!.verifyAckCurrent();
      } catch (error) {
        return Future.error(error);
      }
    }
    return _populationRetirement ??= _retireTransport();
  }

  Future<void> _retireTransport() async {
    if (_stagingPreflightProbe != null &&
        !_stagingPreflightProbe!.processSettled) {
      _unknown = true;
      throw StateError(
        'Staging preflight settlement unknown; preserve inputs.',
      );
    }
    if (_sessionReadback != null && !_sessionReadback!.cleanupConfirmed) {
      _unknown = true;
      throw StateError(
        'Session readback retirement unknown; preserve outputs.',
      );
    }
    if (_catalogHandle != null && !_catalogHandle!.cleanupConfirmed) {
      _unknown = true;
      throw StateError('Catalog handle retirement unknown; preserve outputs.');
    }
    await _producerProbe?.settled;
    if (_producerProbe != null && !_producerProbe!.processSettled) {
      _unknown = true;
      throw StateError('Producer settlement unknown; preserve outputs.');
    }
    try {
      await _outputObserverResources?._joinObserver();
    } catch (_) {
      _unknown = true;
      rethrow;
    }
    await _observerProbe?.settled;
    if (_observerProbe != null && !_observerProbe!.processSettled) {
      _unknown = true;
      throw StateError('Observer settlement unknown; preserve outputs.');
    }
    await _metadataProbe?.settled;
    if (_metadataProbe != null && !_metadataProbe!.processSettled) {
      _unknown = true;
      throw StateError(
        'Fixed native child settlement unknown; preserve outputs.',
      );
    }
    if (_populationSettled != null) await _populationSettled!.future;
    if (_sealedCheckSettled != null) await _sealedCheckSettled!.future;
    if (_sealedWorkerEntered &&
        (_sealedCheck == null || !_sealedCheck!.closureConfirmed)) {
      _unknown = true;
      throw StateError('Sealed verification ownership unknown.');
    }
    // The sealed population owns five inputs. Publication adds a sixth file
    // and changes the directory stamp; that older witness cannot retire it.
    if (_publishedOutput != null || _producerProbe?._publishing == true) {
      throw StateError(
        'Published output requires scoped retirement; preserve outputs.',
      );
    }
    final value = _population;
    if (!_populationAttempted || value == null) {
      throw StateError('Transport ownership unavailable.');
    }
    final result = await compute(_retireFixedTransport, value);
    _population = result;
    if (!result.retired ||
        result.retirementFailure != null ||
        result.descriptors.any((entry) => !entry.closed)) {
      _unknown = true;
      throw StateError(
        result.retirementFailure ?? 'Transport retirement unconfirmed.',
      );
    }
    _retiredTransportStamp = result.expectedRoot;
    _unknown = false;
  }

  List<(Directory, _Stamp)> _remainingParents() {
    final result = <(Directory, _Stamp)>[];
    for (final (directory, stamp) in [
      (_workspace, _workspaceStamp),
      (_transport, _retiredTransportStamp ?? _transportStamp),
    ]) {
      if (directory == null) continue;
      if (stamp == null) {
        throw const FileSystemException('Native creation witness unavailable.');
      }
      if (!_retired.contains(directory.path)) result.add((directory, stamp));
    }
    return result;
  }

  void _closeCreationHandles() {
    Object? failure;
    for (final handle in _creationHandles.reversed) {
      try {
        handle.close(
          identical(handle, _parentHandle) ? _afterParentClose : null,
        );
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }

  void _retirePublishedEmptyParents(_NativePublishedRetirementJournal journal) {
    _closePreparationResources();
    _closeTransportDescriptor();
    final container = _container;
    final workspace = _workspace;
    final transport = _transport;
    final workspaceStamp = _workspaceStamp;
    final originalContainer = _containerStamp;
    if (container == null ||
        workspace == null ||
        transport == null ||
        workspaceStamp == null ||
        originalContainer == null ||
        _pendingOutputTransition ||
        _retired.isNotEmpty) {
      throw StateError('Original published parent witnesses unavailable.');
    }
    final parents = <(Directory, _Stamp)>[
      (workspace, workspaceStamp),
      (transport, journal.finalEmptyRoot),
    ];
    var workingContainer = originalContainer;
    void fence() {
      if (_unknown ||
          _stopped ||
          _anchorTransferInvalidated ||
          !journal.retired ||
          !journal.anchor.cleanupConfirmed ||
          !_settled.isCompleted ||
          _settling ||
          _handoffEpoch != null ||
          _creationHandles.any((handle) => !handle.closed) ||
          !workingContainer.sameFile(_Stamp.read(container.path)) ||
          container.resolveSymbolicLinksSync() != container.path) {
        throw StateError('Published empty-parent scope changed.');
      }
      for (final (directory, stamp) in parents) {
        final current = _Stamp.tryRead(directory.path);
        if (_retired.contains(directory.path)) {
          if (current != null) throw StateError('Retired parent reappeared.');
        } else if (current == null ||
            !stamp.sameFile(current) ||
            directory.resolveSymbolicLinksSync() != directory.path) {
          throw StateError('Published empty parent changed.');
        }
      }
      if (!workingContainer.sameFile(_Stamp.read(container.path))) {
        throw StateError('Published container changed during fixed checks.');
      }
    }

    fence();
    for (final (directory, _) in parents) {
      fence();
      final before = workingContainer;
      directory.deleteSync(); // Nonrecursive rmdir; no catalog traversal.
      _afterPublishedParentRemoval?.call(directory.path);
      if (_stopped ||
          _unknown ||
          _anchorTransferInvalidated ||
          _Stamp.tryRead(directory.path) != null) {
        throw StateError('Published parent removal unconfirmed.');
      }
      final after = _Stamp.read(container.path);
      if (!before.sameIdentity(after) ||
          !before.sameOwner(after) ||
          before.mode != after.mode ||
          after.links != before.links - 1) {
        throw StateError('Published container transition unconfirmed.');
      }
      _retired.add(directory.path);
      workingContainer = after;
      _containerStamp = after; // Acknowledged transition, not a fresh baseline.
      fence();
    }
    fence();
    container.deleteSync(); // Kernel emptiness check; never recursive removal.
    _afterPublishedParentRemoval?.call(container.path);
    if (_stopped ||
        _unknown ||
        _anchorTransferInvalidated ||
        _Stamp.tryRead(container.path) != null) {
      throw StateError('Published container removal unconfirmed.');
    }
    _closed = true;
    _unknown = false;
  }

  void _retireKnownEmpty() {
    if (_closed || _settling || _creationInFlight) {
      throw StateError('Parents unsettled or unknown.');
    }
    final published = _publishedRetirement;
    if (published != null) {
      if (_publishedParentRetirementAttempted) {
        throw StateError('Published parent retirement already attempted.');
      }
      _publishedParentRetirementAttempted =
          true; // Before close/removal callbacks.
      if (!published.retired ||
          _unknown ||
          _stopped ||
          _anchorTransferInvalidated ||
          _retiredTransportStamp == null ||
          !published.finalEmptyRoot.sameFile(_retiredTransportStamp!)) {
        throw StateError('Published empty-parent ownership unavailable.');
      }
      _retirePublishedEmptyParents(published);
      return;
    } else if (_populationAttempted && _population?.retired != true) {
      throw StateError('Populated transport needs controlled retirement.');
    }
    _closePreparationResources();
    _closeTransportDescriptor();
    final container = _container, original = _containerStamp;
    if (container == null) {
      if (_creationAttempted) {
        throw StateError('Native creation ownership unknown.');
      }
      _closed = true;
      _unknown = false;
      return;
    }
    if (original == null) {
      throw StateError('Native creation witness unavailable.');
    }
    _retireStageParent();
    final parents = _remainingParents();
    final names = parents.map((value) => value.$1.path).toSet();
    _checkContainerNames(names);
    for (final (directory, stamp) in parents) {
      if (!stamp.sameFile(_Stamp.read(directory.path)) ||
          directory.resolveSymbolicLinksSync() != directory.path ||
          directory.listSync(followLinks: false).isNotEmpty) {
        throw const FileSystemException('Native partial parent changed.');
      }
    }
    // Only a retained, exclusively returned child creation may explain this
    // output-root transition. No arbitrary verify/empty-directory resampling.
    if (_pendingOutputTransition) {
      _containerStamp = _Stamp.read(container.path);
      _pendingOutputTransition = false;
    }
    if (!_containerStamp!.sameFile(_Stamp.read(container.path))) {
      throw const FileSystemException(
        'Native partial container metadata changed.',
      );
    }
    for (final (directory, stamp) in parents) {
      _checkContainerNames(names);
      if (!_containerStamp!.sameFile(_Stamp.read(container.path)) ||
          !stamp.sameFile(_Stamp.read(directory.path)) ||
          directory.listSync(followLinks: false).isNotEmpty) {
        throw const FileSystemException(
          'Native parent changed before removal.',
        );
      }
      directory.deleteSync();
      if (published != null) _afterPublishedParentRemoval?.call(directory.path);
      if (FileSystemEntity.typeSync(directory.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const FileSystemException('Native parent removal unconfirmed.');
      }
      _retired.add(directory.path);
      names.remove(directory.path);
      _checkContainerNames(names);
      _containerStamp = _Stamp.read(container.path);
    }
    _checkContainerNames({});
    container.deleteSync();
    if (published != null) _afterPublishedParentRemoval?.call(container.path);
    if (FileSystemEntity.typeSync(container.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FileSystemException('Native container removal unconfirmed.');
    }
    _closed = true;
    _unknown = false;
  }

  void closeEmpty() {
    if (_closed) throw StateError('Parents already closed.');
    try {
      verifyEmpty();
      _retireKnownEmpty();
    } catch (_) {
      _unknown = true;
      rethrow;
    }
  }

  Future<void> recoverEmpty() async {
    // Refuse at invocation, before an await can observe a later journal state.
    if (_publishedRetirement != null && !_publishedRetirement!.retired) {
      throw StateError('Published retirement unsettled or unknown.');
    }
    if (_settling) await _settled.future;
    if (_populationSettled != null) await _populationSettled!.future;
    if (_populationAttempted && _publishedRetirement?.retired != true) {
      await retireTransport();
    }
    if (_closed && !_unknown) return;
    try {
      _retireKnownEmpty();
    } catch (_) {
      _unknown = true;
      rethrow;
    }
  }
}

/// Injectable only for deterministic lifecycle tests; production uses Process.start.
typedef ImportedLinkedDartDiagnosticsProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required bool runInShell,
  required bool includeParentEnvironment,
  required Map<String, String> environment,
});

Future<Process> _start(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required bool runInShell,
  required bool includeParentEnvironment,
  required Map<String, String> environment,
}) => Process.start(
  executable,
  arguments,
  workingDirectory: workingDirectory,
  runInShell: runInShell,
  includeParentEnvironment: includeParentEnvironment,
  environment: environment,
);

ImportedLinkedDartDiagnosticsHost createImportedLinkedDartDiagnosticsHost() =>
    NativeImportedLinkedDartDiagnosticsHost(
      createCopyCheck: () => NativeImportedLinkedCommitEditComparisonHost(),
    );

const _failed =
    'Linked SDK review could not be confirmed. Reopen current copy history before retrying.';
const _stopped = 'Linked SDK review stopped or exceeded its deadline.';
const _cleanupFailed =
    'SDK review worker cleanup could not be confirmed. New work remains blocked.';
const _assets = [
  'imported_linked_dart_diagnostics.py',
  'imported_linked_commit_edit_comparison.py',
  'imported_linked_commit_copy_recheck.py',
  'prepare_self_candidate.py',
];

class _ReviewJob {
  _ReviewJob() {
    // Keep the original futures observable while also draining disposal races.
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(
      done.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final result = Completer<ImportedLinkedDartSdkReviewObservation>();
  final done = Completer<void>(), stop = Completer<void>();
  Timer? timer;
  Process? process;
  Future<int>? exit;
  bool exited = false, cleanupUncertain = false, sessionConfirmed = false;
  bool tempAttempted = false, startAttempted = false, groupAbsent = false;
  final subscriptions = <StreamSubscription<List<int>>>{};
  Directory? temp;
  _Stamp? tempStamp;
  final files = <String, _Stamp>{};
  _Stamp? sessionStamp;
  Future<void>? reaping;
  bool get stopped => stop.isCompleted;
  void check() {
    if (stopped) throw StateError(_stopped);
  }

  void interrupt() {
    if (!stop.isCompleted) stop.complete();
  }
}

// Retains the original diagnostics owner through settlement and explicit recovery.
final class _DiagnosticsJob {
  _DiagnosticsJob() {
    unawaited(
      result.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }
  final result = Completer<ImportedLinkedDartDiagnosticsObservation>();
  final done = Completer<void>();
  ImportedLinkedDartWorkspaceDirectories? owner;
  Timer? timer;
  ImportedLinkedCommitEditComparisonHost? checking;
  Future<void>? cancellation;
  bool checkSettled = true;
  Future<void> checkCopies(
    ImportedLinkedDartDiagnosticsRequest request,
    ImportedLinkedCommitEditComparisonHost Function() createCheck,
  ) async {
    final reader = createCheck();
    checking = reader;
    try {
      check();
      final observed = await reader.compare(request.comparison);
      if (observed.requestDigest != request.comparison.digest ||
          observed.status !=
              ImportedLinkedCommitEditComparisonStatus.matching) {
        throw StateError(_failed);
      }
    } finally {
      checking = null;
      await cancellation;
      try {
        await reader.dispose();
      } catch (_) {
        checkSettled = false;
        rethrow;
      }
      if (!reader.cleanupConfirmed) checkSettled = false;
    }
    if (!checkSettled) throw StateError(_cleanupFailed);
    check();
  }

  bool stopped = false, ownerAttempted = false;
  void interrupt() {
    if (stopped) return;
    stopped = true;
    final reader = checking;
    if (reader != null) {
      cancellation = Future<void>.sync(reader.cancel).catchError((Object _) {
        checkSettled = false;
      });
    }
    owner?.stop();
  }

  void check() {
    if (stopped) throw StateError(_stopped);
  }
}

/// Metadata SDK review and original confined selected-only diagnostics.
/// Project code is never executed; this is not a general execution sandbox.
class NativeImportedLinkedDartDiagnosticsHost
    implements ImportedLinkedDartDiagnosticsHost {
  NativeImportedLinkedDartDiagnosticsHost({
    this._createCopyCheck,
    Future<Map<String, String>> Function()? loadAssets,
    ImportedLinkedDartWorkspaceDirectories Function()?
    createDiagnosticsWorkspace,
    this._createTemp,
    ImportedLinkedDartDiagnosticsProcessStarter? startProcess,
    bool? platformSupported,
    Timer Function(Duration, void Function())? createTimer,
    this.deadline = const Duration(seconds: 90),
    this.cleanupGrace = const Duration(seconds: 2),
    bool Function(int)? groupExists,
    void Function(int)? killGroup,
  }) : _loadAssets =
           loadAssets ??
           (() async => {
             for (final name in _assets)
               name: await rootBundle.loadString('tools/$name'),
           }),
       _createDiagnosticsWorkspace =
           createDiagnosticsWorkspace ??
           ImportedLinkedDartWorkspaceDirectories.new,
       _startProcess = startProcess ?? _start,
       _supported = (platformSupported ?? Platform.isMacOS) && _Stamp.supported,
       _createTimer = createTimer ?? Timer.new,
       _groupExists =
           groupExists ?? ((pid) => _ProcessGroups.instance.exists(pid));

  final Future<Map<String, String>> Function() _loadAssets;
  final Future<Directory> Function()? _createTemp;
  final ImportedLinkedDartDiagnosticsProcessStarter _startProcess;
  final bool _supported;
  final Timer Function(Duration, void Function()) _createTimer;
  final Duration deadline, cleanupGrace;
  final bool Function(int) _groupExists;
  final ImportedLinkedDartWorkspaceDirectories Function()
  _createDiagnosticsWorkspace;
  final ImportedLinkedCommitEditComparisonHost Function()? _createCopyCheck;
  _DiagnosticsJob? _diagnosticJob;
  _ReviewJob? _job;
  Future<void>? _recovery;
  bool _disposed = false;
  ImportedLinkedDartSdkReviewObservation? _lastObservation;
  ImportedLinkedDartSdkReviewObservation? get lastObservation =>
      _lastObservation;
  @override
  bool get cleanupConfirmed =>
      _job == null && _diagnosticJob == null && _recovery == null;
  @override
  bool get supported => _supported;
  @override
  bool get analysisSupported => _supported;
  @override
  Future<ImportedLinkedDartDiagnosticsObservation> diagnose(
    ImportedLinkedDartDiagnosticsRequest request,
  ) {
    if (!_supported ||
        _disposed ||
        _job != null ||
        _diagnosticJob != null ||
        _recovery != null ||
        deadline <= Duration.zero ||
        cleanupGrace <= Duration.zero) {
      return Future.error(
        StateError('Linked isolated diagnostics are unavailable.'),
      );
    }
    final job = _DiagnosticsJob();
    _diagnosticJob = job;
    try {
      job.timer = _createTimer(
        deadline < const Duration(seconds: 30)
            ? deadline
            : const Duration(seconds: 30),
        job.interrupt,
      );
    } catch (_) {
      _diagnosticJob = null;
      job.done.complete();
      job.result.completeError(StateError(_failed));
      return job.result.future;
    }
    unawaited(_executeDiagnostics(job, request));
    return job.result.future;
  }

  Future<void> _executeDiagnostics(
    _DiagnosticsJob job,
    ImportedLinkedDartDiagnosticsRequest request,
  ) async {
    ImportedLinkedDartDiagnosticsObservation? observation;
    var failed = false, cleaned = false;
    try {
      job.check();
      final assets = Map<String, String>.unmodifiable(await _loadAssets());
      job.check();
      if (assets.length != _assets.length ||
          _assets.any(
            (name) =>
                !assets.containsKey(name) ||
                utf8.encode(assets[name]!).length > 1048576,
          )) {
        throw const FormatException();
      }
      // Reject an already changed copy before the native staging boundary.
      // Staging still verifies both copies independently against later changes.
      final createCheck = _createCopyCheck;
      if (createCheck != null) {
        await job.checkCopies(request, createCheck);
      }
      job.ownerAttempted = true;
      final owner = _createDiagnosticsWorkspace();
      job.owner = owner;
      job.check();
      final random = Random.secure();
      final nonce = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await owner._prepare(
        OriginalDartStagingRequest.linked(request),
        (borrow) async {
          job.check();
          borrow.installFixedActions();
          await borrow.runFixedStagingSelectedFileDiagnosticsForTesting();
          job.check();
        },
        _NativeSealedHandoffInput(
          nonce,
          assets,
          deadline.inMilliseconds.clamp(1, 30000),
        ),
        nonce,
        request.supportManifest == null,
      );
      job.check();
      await owner.retireTransport();
      await owner.recoverEmpty();
      job.check();
      if (!owner.cleanupConfirmed) throw StateError(_cleanupFailed);
      observation = owner.selectedFileDiagnosticsObservationForTesting;
    } catch (_) {
      failed = true;
    } finally {
      job.timer?.cancel();
      final owner = job.owner;
      if (owner != null) {
        try {
          await owner.retireTransport();
          await owner.recoverEmpty();
          cleaned = owner.cleanupConfirmed;
        } catch (_) {
          cleaned = false;
        }
      } else {
        cleaned = !job.ownerAttempted && job.checkSettled;
      }
      if (cleaned && identical(_diagnosticJob, job)) _diagnosticJob = null;
      job.done.complete();
    }
    if (failed || !cleaned || job.stopped || _disposed || observation == null) {
      job.result.completeError(StateError(cleaned ? _failed : _cleanupFailed));
    } else {
      job.result.complete(observation);
    }
  }

  bool _inside(String root, String value) =>
      path.equals(root.toLowerCase(), value.toLowerCase()) ||
      path.isWithin(root.toLowerCase(), value.toLowerCase());

  Future<_Inputs> _inputs(ImportedLinkedDartSdkReviewRequest request) async {
    await compute(_validateRequest, request);
    final c = request.comparison;
    final directoryPaths = <String>{
      ...c.protectedRoots,
      c.originalDestination,
      c.proposedDestination,
      path.join(c.originalDestination, c.originalRun),
      path.join(c.proposedDestination, c.proposedRun),
      c.originalCopy,
      c.proposedCopy,
    };
    final stamps = <String, _Stamp>{};
    for (final value in directoryPaths) {
      stamps[value] = await _directory(value);
    }
    final python = await File(c.python).resolveSymbolicLinks();
    final info = await File(python).stat();
    if (!path.isAbsolute(python) ||
        info.type != FileSystemEntityType.file ||
        info.mode & 0x49 == 0) {
      throw const FormatException();
    }
    final storage = path.dirname(python);
    stamps[storage] = await _directory(storage);
    for (final root in [
      ...c.protectedRoots,
      c.originalDestination,
      c.proposedDestination,
    ]) {
      if (_overlaps(root, python) || _overlaps(root, storage)) {
        throw const FormatException();
      }
      await _disjoint(root, storage);
    }
    final sdk = request.sdkRoot;
    stamps[sdk] = await _directory(sdk);
    for (final root in {...directoryPaths, storage, path.dirname(c.python)}) {
      if (_overlaps(sdk, root)) throw const FormatException();
      await _disjoint(sdk, root);
    }
    for (final relative in ['bin', 'bin/snapshots', 'lib']) {
      final directory = path.join(sdk, relative);
      stamps[directory] = await _directory(directory);
    }
    for (final (relative, limit, executable) in [
      ('version', 256, false),
      ('bin/dartaotruntime', 33554432, true),
      ('bin/snapshots/analysis_server_aot.dart.snapshot', 33554432, false),
    ]) {
      final file = File(path.join(sdk, relative));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.resolveSymbolicLinks() != file.path) {
        throw const FormatException();
      }
      final stat = await file.stat();
      final stamp = _Stamp.read(file.path);
      if (stamp.links != 1 ||
          stat.size < 0 ||
          stat.size > limit ||
          (executable && (stat.size == 0 || stat.mode & 0x49 == 0))) {
        throw const FormatException();
      }
      stamps[file.path] = stamp;
    }
    stamps[python] = _Stamp.read(python);
    return _Inputs(python, stamps);
  }

  bool _overlaps(String a, String b) => _inside(a, b) || _inside(b, a);
  Future<_Stamp> _directory(String value) async {
    if (!path.isAbsolute(value) ||
        value == path.separator ||
        path.normalize(value) != value ||
        await FileSystemEntity.type(value, followLinks: false) !=
            FileSystemEntityType.directory ||
        await Directory(value).resolveSymbolicLinks() != value) {
      throw const FormatException();
    }
    return _Stamp.read(value);
  }

  Future<(Directory, _Stamp)> _defaultTempParent(
    ImportedLinkedDartSdkReviewRequest request,
    String python,
    _ReviewJob job,
  ) async {
    final value = await _admitNativeTempParent(request, python, job.check);
    return (value.$1, value.$2);
  }

  Future<(Directory, _Stamp)> _createDefaultTemp(
    Directory parent,
    _Stamp parentIdentity,
  ) async {
    if (!_Stamp.read(parent.path).sameIdentity(parentIdentity)) {
      throw const FormatException();
    }
    final created = await parent.createTemp('asg-linked-sdk-review-');
    if (!_Stamp.read(parent.path).sameIdentity(parentIdentity)) {
      throw const FormatException();
    }
    final before = _Stamp.read(created.path);
    final canonical = await created.resolveSymbolicLinks();
    if (!_Stamp.read(parent.path).sameIdentity(parentIdentity) ||
        before.mode & 0xf000 != 0x4000 ||
        before.mode & 0x3f != 0 ||
        !before.sameFile(_Stamp.read(canonical)) ||
        !before.sameFile(_Stamp.read(created.path))) {
      throw const FormatException();
    }
    return (Directory(canonical), before);
  }

  Future<void> _disjoint(String a, String b) async {
    for (final (start, other) in [(a, b), (b, a)]) {
      var current = start;
      for (var depth = 0; depth < 2049; depth++) {
        if (await FileSystemEntity.identical(current, other)) {
          throw const FormatException();
        }
        final parent = path.dirname(current);
        if (parent == current) break;
        current = parent;
        if (depth == 2048) throw const FormatException();
      }
    }
  }

  @override
  Future<ImportedLinkedDartSdkReviewObservation> reviewSdk(
    ImportedLinkedDartSdkReviewRequest request,
  ) {
    if (!_supported ||
        _disposed ||
        _job != null ||
        _diagnosticJob != null ||
        _recovery != null ||
        deadline <= Duration.zero ||
        cleanupGrace <= Duration.zero) {
      return Future.error(StateError(_failed));
    }
    _lastObservation = null;
    final job = _ReviewJob();
    _job = job;
    try {
      job.timer = _createTimer(deadline, job.interrupt);
    } catch (_) {
      // No input or temp acquisition has begun; settle both observable futures.
      if (identical(_job, job)) _job = null;
      job.result.completeError(StateError(_failed));
      job.done.complete();
      return job.result.future;
    }
    unawaited(_execute(job, request));
    return job.result.future;
  }

  Future<ImportedLinkedDartSdkReviewObservation> _capture(
    _ReviewJob job,
    Process process,
    ImportedLinkedDartSdkReviewRequest request,
  ) async {
    final output = BytesBuilder(copy: false),
        errors = BytesBuilder(copy: false);
    final failure = Completer<Never>();
    final subscriptions = job.subscriptions;
    final ends = <Completer<void>>[];
    void fail(Object _, [StackTrace? _]) {
      job.cleanupUncertain = true;
      if (!failure.isCompleted) failure.completeError(StateError(_failed));
    }

    final failed = failure.future;
    unawaited(failed.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    try {
      for (final (stream, buffer, limit) in [
        (
          process.stdout,
          output,
          ImportedLinkedDartSdkReviewObservation.responseLimit,
        ),
        (process.stderr, errors, 4096),
      ]) {
        final end = Completer<void>();
        ends.add(end);
        subscriptions.add(
          stream.listen(
            (chunk) {
              // Any stderr byte may be a partial/late uncertainty report. Do not
              // rely on whole-token equality or ignore it after another failure.
              if (identical(buffer, errors) && chunk.isNotEmpty) {
                job.cleanupUncertain = true;
              }
              if (failure.isCompleted) return;
              if (chunk.length > limit - buffer.length) {
                fail(StateError(_failed));
                return;
              }
              buffer.add(chunk);
            },
            onError: fail,
            onDone: end.complete,
          ),
        );
      }
      Future<ImportedLinkedDartSdkReviewObservation> decode() async {
        final code = await job.exit!;
        if ((code != 0 && code != 2) || errors.length != 0) {
          throw StateError(_failed);
        }
        final observation = await compute(_decodeObservation, (
          utf8.decode(output.toBytes()),
          request,
        ));
        if ((code == 0) ==
            (observation.status == ImportedLinkedDartSdkReviewStatus.refused)) {
          throw StateError(_failed);
        }
        return observation;
      }

      final complete = () async {
        await job.exit!;
        await Future.wait(ends.map((end) => end.future));
        return decode();
      }();
      final stopped = () async {
        await job.stop.future;
        await _reap(job, process);
        // Drain already queued EOF once, never wait indefinitely on borrowed
        // streams. Without BOTH EOFs, hidden/split worker uncertainty cannot be
        // excluded: preserve scratch for explicit proven recovery instead.
        await Future.any<void>([
          Future.wait(ends.map((end) => end.future)).then((_) {}),
          Future<void>.delayed(Duration.zero),
        ]);
        if (ends.any((end) => !end.isCompleted)) job.cleanupUncertain = true;
        try {
          return await decode();
        } catch (_) {
          throw StateError(_stopped);
        }
      }();
      return await Future.any([complete, failed, stopped]);
    } finally {
      await _closeStreams(job);
    }
  }

  Future<void> _execute(
    _ReviewJob job,
    ImportedLinkedDartSdkReviewRequest request,
  ) async {
    ImportedLinkedDartSdkReviewObservation? value;
    Object? failure;
    var cleaned = false;
    try {
      job.check();
      final inputs = await _inputs(request);
      final python = inputs.python;
      job.check();
      final assets = Map<String, String>.unmodifiable(await _loadAssets());
      if (assets.length != _assets.length ||
          _assets.any(
            (name) =>
                !assets.containsKey(name) ||
                utf8.encode(assets[name]!).length > 1024 * 1024,
          )) {
        throw const FormatException();
      }
      job.check();
      final defaultParent = _createTemp == null
          ? await _defaultTempParent(request, python, job)
          : null;
      job.check();
      job.tempAttempted = true;
      final Directory created;
      _Stamp? defaultIdentity;
      if (defaultParent == null) {
        created = await _createTemp!();
      } else {
        final owned = await _createDefaultTemp(
          defaultParent.$1,
          defaultParent.$2,
        );
        created = owned.$1;
        defaultIdentity = owned.$2;
      }
      // A rejected injected/foreign directory is never adopted for deletion.
      if (await FileSystemEntity.type(created.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException();
      }
      final canonical = await created.resolveSymbolicLinks();
      if (canonical != created.path) throw const FormatException();
      final temp = Directory(canonical);
      for (final protected in [
        ...request.comparison.protectedRoots,
        request.comparison.originalDestination,
        request.comparison.proposedDestination,
        request.sdkRoot,
        path.dirname(python),
        path.dirname(request.python),
      ]) {
        await _disjoint(temp.path, protected);
      }
      if ([
            ...request.comparison.protectedRoots,
            request.comparison.proposedDestination,
            request.comparison.originalDestination,
            request.sdkRoot,
            path.dirname(request.python),
            path.dirname(python),
          ].any(
            (root) => _inside(root, temp.path) || _inside(temp.path, root),
          ) ||
          (await temp.stat()).mode & 0x3f != 0 ||
          !await temp.list(followLinks: false).isEmpty) {
        throw const FormatException();
      }
      final admittedIdentity = _Stamp.read(temp.path);
      if (defaultIdentity != null &&
          !admittedIdentity.sameFile(defaultIdentity)) {
        throw const FormatException();
      }
      job.temp = temp;
      // Retain the original default-created child, never a replacement sampled
      // after asynchronous path/scope admission.
      job.tempStamp = defaultIdentity ?? admittedIdentity;
      job.check();
      for (final name in _assets) {
        final helper = File(path.join(temp.path, name));
        await helper.create(exclusive: true);
        await helper.writeAsString(assets[name]!, flush: true);
        job.files[name] = _Stamp.read(helper.path);
      }
      final payload = File(path.join(temp.path, 'request.json'));
      await payload.create(exclusive: true);
      await payload.writeAsString(request.requestJson, flush: true);
      job.files['request.json'] = _Stamp.read(payload.path);
      // Retain the ORIGINAL default-creation witness. Injected creators remain
      // explicit trusted-test assumptions; this packet grants only continuity,
      // never transferable creator authority or a workspace capability.
      final random = Random.secure();
      final launch = ImportedLinkedDartBootstrapLaunch.create(
        root: temp.path,
        device: job.tempStamp!.device,
        inode: job.tempStamp!.inode,
        nonce: List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        request: request.requestJson,
        assets: assets,
        budgetMilliseconds: min(30000, deadline.inMilliseconds),
      );
      job.check();
      await inputs.verify();
      if ((await _inputs(request)).python != python) {
        throw const FormatException();
      }
      job.check();
      job.startAttempted = true;
      final process = await _startProcess(
        python,
        [
          '-I',
          '-S',
          '-B',
          '-c',
          importedLinkedDartBootstrapEntry,
          launch.contextJson,
          launch.nonce,
          launch.requestDigest,
        ],
        workingDirectory: temp.path,
        runInShell: false,
        includeParentEnvironment: false,
        environment: const {},
      );
      job.process = process;
      job.exit = process.exitCode.then((code) {
        job.exited = true;
        return code;
      });
      // Even a late startup is captured and then killed/reaped by this job.
      value = await _capture(job, process, request);
      if (!await _session(job, process.pid)) throw const FormatException();
      // A request-bound receipt from the owned session remains useful when
      // subsequent physical validation fails; it is never current success then.
      _lastObservation = value;
      if (value.cleanupUncertain) job.cleanupUncertain = true;
      await inputs.verify();
      await _validateObservation(value, request);
      job.check();
    } catch (_) {
      if ((job.tempAttempted && job.temp == null) ||
          (job.startAttempted && job.process == null)) {
        job.cleanupUncertain = true;
      }
      failure = StateError(job.stopped ? _stopped : _failed);
    } finally {
      try {
        final process = job.process;
        if (process != null) await _reap(job, process);
        if (job.cleanupUncertain) throw StateError(_cleanupFailed);
        await _cleanFiles(job);
        cleaned = true;
      } catch (_) {
        failure = StateError(_cleanupFailed);
      }
      job.timer?.cancel();
      // Stop can arrive while final process-group or file cleanup is awaiting.
      // The retained receipt is then recovery evidence, never current success.
      if (job.stopped && cleaned) failure = StateError(_stopped);
      if (!job.result.isCompleted) {
        if (failure != null || value == null) {
          job.result.completeError(failure ?? StateError(_failed));
        } else {
          job.result.complete(value);
        }
      }
      if (cleaned) {
        if (identical(_job, job)) _job = null;
        job.done.complete();
      } else {
        // Failed cleanup is sticky: a later operation cannot overlap unknown work.
        job.done.completeError(StateError(_cleanupFailed));
      }
    }
  }

  Future<void> _closeStreams(_ReviewJob job) async {
    var uncertain = false;
    for (final subscription in job.subscriptions.toList()) {
      try {
        await subscription.cancel();
        job.subscriptions.remove(subscription);
      } catch (_) {
        uncertain = true;
        job.cleanupUncertain = true;
      }
    }
    if (uncertain || job.subscriptions.isNotEmpty) {
      throw StateError(_cleanupFailed);
    }
  }

  Future<void> _cleanFiles(_ReviewJob job) async {
    final temp = job.temp;
    if (temp == null) return;
    if (await FileSystemEntity.type(temp.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await temp.resolveSymbolicLinks() != temp.path ||
        (!_Stamp.read(temp.path).sameIdentity(job.tempStamp!) ||
            _Stamp.read(temp.path).mode & 0x3f != 0)) {
      throw StateError(_cleanupFailed);
    }
    final allowed = {...job.files.keys, 'sdk-session', 'sdk-session.pending'};
    final present = <String>[];
    await for (final entry in temp.list(followLinks: false)) {
      final name = path.basename(entry.path);
      if (!allowed.contains(name) ||
          present.length >= allowed.length ||
          await FileSystemEntity.type(entry.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw StateError(_cleanupFailed);
      }
      final stamp = _Stamp.read(entry.path);
      final expected = job.files[name];
      if (expected != null) {
        if (!stamp.sameFile(expected) || stamp.links != 1) {
          throw StateError(_cleanupFailed);
        }
      } else {
        if (job.process == null ||
            stamp.links < 1 ||
            stamp.links > 2 ||
            await File(entry.path).length() > 32 ||
            await File(entry.path).readAsString() !=
                job.process!.pid.toString()) {
          throw StateError(_cleanupFailed);
        }
        if (name == 'sdk-session' &&
            job.sessionStamp != null &&
            !stamp.sameIdentity(job.sessionStamp!)) {
          throw StateError(_cleanupFailed);
        }
      }
      present.add(name);
    }
    for (final name in present) {
      if (!_Stamp.read(temp.path).sameIdentity(job.tempStamp!)) {
        throw StateError(_cleanupFailed);
      }
      final file = File(path.join(temp.path, name));
      final expected = job.files[name];
      if (expected != null && !_Stamp.read(file.path).sameFile(expected)) {
        throw StateError(_cleanupFailed);
      }
      await file.delete();
    }
    if (!_Stamp.read(temp.path).sameIdentity(job.tempStamp!)) {
      throw StateError(_cleanupFailed);
    }
    await temp.delete();
    job.temp = null;
  }

  Future<bool> _session(_ReviewJob job, int pid) async {
    if (pid <= 1) throw StateError(_cleanupFailed);
    final temp = job.temp;
    if (temp == null ||
        job.tempStamp == null ||
        !_Stamp.read(temp.path).sameIdentity(job.tempStamp!) ||
        await temp.resolveSymbolicLinks() != temp.path ||
        await FileSystemEntity.type(temp.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw StateError(_cleanupFailed);
    }
    final marker = File(path.join(temp.path, 'sdk-session'));
    final type = await FileSystemEntity.type(marker.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (job.sessionConfirmed) throw StateError(_cleanupFailed);
      return false;
    }
    if (type != FileSystemEntityType.file) throw StateError(_cleanupFailed);
    final file = await marker.open();
    try {
      final bytes = await file.read(32);
      if (utf8.decode(bytes) != pid.toString() ||
          await file.length() != bytes.length) {
        throw StateError(_cleanupFailed);
      }
      final stamp = _Stamp.read(marker.path);
      if (job.sessionStamp != null && !stamp.sameIdentity(job.sessionStamp!)) {
        throw StateError(_cleanupFailed);
      }
      job.sessionStamp ??= stamp;
      job.sessionConfirmed = true;
      return true;
    } finally {
      await file.close();
    }
  }

  Future<void> _validateObservation(
    ImportedLinkedDartSdkReviewObservation value,
    ImportedLinkedDartSdkReviewRequest request,
  ) async {
    if (value.status == ImportedLinkedDartSdkReviewStatus.refused) {
      return;
    }
    for (final copy in [
      request.comparison.originalCopy,
      request.comparison.proposedCopy,
    ]) {
      final run = path.dirname(copy);
      if (await FileSystemEntity.type(copy, followLinks: false) !=
              FileSystemEntityType.directory ||
          await Directory(copy).resolveSymbolicLinks() != copy ||
          await Directory(run).resolveSymbolicLinks() != run ||
          (await Directory(run).stat()).mode & 0x3f != 0) {
        throw const FormatException();
      }
      for (final name in [
        '.asg-linked-edit-pending',
        '.asg-linked-copy-pending',
        '.asg-preparation-pending',
        '.asg-imported-copy-pending',
      ]) {
        if (await FileSystemEntity.type(
              path.join(run, name),
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound) {
          throw const FormatException();
        }
      }
    }
  }

  Future<void> _reap(_ReviewJob job, Process process) =>
      job.reaping ??= _reapOwned(job, process);

  Future<void> _reapOwned(_ReviewJob job, Process process) async {
    if (!job.exited) {
      process.kill(ProcessSignal.sigterm);
      try {
        await job.exit!.timeout(cleanupGrace);
      } on TimeoutException {
        // This fixed read-only helper has no children. Only its owned Process
        // handle may be terminated; a delayed same-number group is not authority.
        if (!job.exited) process.kill(ProcessSignal.sigkill);
        await job.exit!.timeout(cleanupGrace);
      }
    }
    await _session(job, process.pid);
    final present = _groupExists(process.pid);
    if (job.groupAbsent && present) throw StateError(_cleanupFailed);
    if (present) {
      // Includes PID/PGID reuse after prior confirmed absence. Never signal it.
      throw StateError(_cleanupFailed);
    }
    job.groupAbsent = true;
  }

  @override
  Future<void> cancel() async {
    final diagnostic = _diagnosticJob;
    if (diagnostic != null) {
      diagnostic.interrupt();
      await diagnostic.done.future;
      if (identical(_diagnosticJob, diagnostic)) {
        throw StateError(_cleanupFailed);
      }
      return;
    }
    final job = _job;
    if (job == null) return;
    job.interrupt();
    try {
      await job.done.future;
    } catch (_) {
      throw StateError(_cleanupFailed);
    }
  }

  @override
  Future<void> recover() {
    final pending = _recovery;
    if (pending != null) return pending;
    final future = _recoverOwned();
    _recovery = future;
    return future.whenComplete(() {
      if (identical(_recovery, future)) _recovery = null;
    });
  }

  Future<void> _recoverOwned() async {
    final diagnostic = _diagnosticJob;
    if (diagnostic != null) {
      await diagnostic.done.future;
      if (!identical(_diagnosticJob, diagnostic)) return;
      final owner = diagnostic.owner;
      if (owner == null) throw StateError(_cleanupFailed);
      await owner.recoverEmpty();
      if (!owner.cleanupConfirmed) throw StateError(_cleanupFailed);
      if (identical(_diagnosticJob, diagnostic)) _diagnosticJob = null;
      return;
    }
    final job = _job;
    if (job == null) return;
    // Settlement is distinct from cleanup confirmation. Never race a late frame.
    try {
      await job.done.future;
    } catch (_) {}
    if (!identical(_job, job)) return;
    if ((job.tempAttempted && job.temp == null) ||
        (job.startAttempted && job.process == null)) {
      throw StateError(_cleanupFailed);
    }
    final process = job.process;
    job.reaping = null;
    try {
      if (process != null) await _reap(job, process);
      await _closeStreams(job);
      await _cleanFiles(job);
      job.cleanupUncertain = false;
      if (identical(_job, job)) _job = null;
    } catch (_) {
      throw StateError(_cleanupFailed);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await cancel();
  }
}

// Loaded only by a supported native host, never by the browser/stub path.
class _ProcessGroups {
  _ProcessGroups()
    : _kill = DynamicLibrary.process()
          .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
            'kill',
            isLeaf: true,
          ),
      _errno = DynamicLibrary.process()
          .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
            Platform.isMacOS ? '__error' : '__errno_location',
            isLeaf: true,
          );
  static final instance = _ProcessGroups();
  final int Function(int, int) _kill;
  final Pointer<Int32> Function() _errno;
  bool exists(int pid) {
    if (pid <= 1) throw StateError(_cleanupFailed);
    if (_kill(-pid, 0) == 0) return true;
    if (_errno().value == 3) return false; // ESRCH: no owned process group.
    throw StateError(_cleanupFailed);
  }
}

String _validateRequest(ImportedLinkedDartSdkReviewRequest request) {
  final c = request.comparison;
  final rebuilt = ImportedLinkedDartSdkReviewRequest.restore(
    request.requestJson,
    copyHistory: c.copyHistory,
    editHistory: c.editHistory,
    compared: c,
    observation: request.comparisonObservation,
    python: c.python,
  );
  if (!rebuilt.matches(request)) throw const FormatException();
  return rebuilt.requestJson;
}

ImportedLinkedDartSdkReviewObservation _decodeObservation(
  (String, ImportedLinkedDartSdkReviewRequest) input,
) => ImportedLinkedDartSdkReviewObservation.fromJson(
  input.$1,
  request: input.$2,
);

class _Inputs {
  _Inputs(this.python, this.stamps);
  final String python;
  final Map<String, _Stamp> stamps;
  Future<void> verify() async {
    for (final entry in stamps.entries) {
      if (!_Stamp.read(entry.key).sameIdentity(entry.value)) {
        throw const FormatException();
      }
      if (await FileSystemEntity.type(entry.key, followLinks: false) ==
          FileSystemEntityType.directory) {
        if (await Directory(entry.key).resolveSymbolicLinks() != entry.key) {
          throw const FormatException();
        }
      } else if (!_Stamp.read(entry.key).sameFile(entry.value)) {
        throw const FormatException();
      }
    }
  }
}

/// Fixed native metadata only: device/inode and link count are absent from Dart's
/// FileStat. A bounded lstat buffer lets cleanup refuse replaced owned entries.
final class _NativeTransportFD {
  _NativeTransportFD(this.fd, {this.name, this.created = false});
  final int fd;
  final String? name;
  final bool created;
  _Stamp? identity, lastObserved;
  int writtenLength = 0;
  bool closeAttempted = false, closed = false;
  void closeKnown() {
    if (closed) return;
    if (closeAttempted || identity == null) {
      throw StateError('Descriptor ownership unknown.');
    }
    final current = _Stamp.tryDescriptor(fd);
    if (current == null || !identity!.sameIdentity(current)) {
      throw StateError('Descriptor identity changed.');
    }
    closeAttempted = true;
    final code = _TransportNative.close(fd);
    if (!_confirmDescriptorClosure(fd, code)) {
      throw StateError('Descriptor closure unconfirmed.');
    }
    closed = true;
  }
}

// Private fixed-payload writer. Returned descriptors are current-process owned
// capabilities from this trusted worker, never labels accepted from request JSON.
/// Bounded off-isolate readback of this owner's five sealed transport outputs.
/// Original creation and controlled-population witnesses are never resampled.
final class _NativeSealedTransportCheck {
  _NativeSealedTransportCheck(this.population, this.stopAddress);
  final _NativeFixedTransportPopulation population;
  int? stopAddress;
  final descriptors = <_NativeTransportFD>[];
  bool verified = false, closureConfirmed = false;
  String? failure;
  void active() {
    if (stopAddress != null &&
        Pointer<Uint8>.fromAddress(stopAddress!).value != 0) {
      throw StateError('Sealed verification stopped.');
    }
  }

  void run() {
    Pointer<Uint8>? buffer;
    try {
      active();
      final expected = population.expectedRoot;
      if (!population.sealed ||
          population.failure != null ||
          population.retired ||
          population.retirementAttempted ||
          expected == null ||
          population.descriptors.any((e) => !e.closed) ||
          population.files.length != 5 ||
          population.payload.files.length != 5) {
        throw StateError('Sealed output witness unavailable.');
      }
      final fd = _TransportNative.openDirectory(population.root);
      if (fd < 0) throw StateError('Sealed root unavailable.');
      final root = _NativeTransportFD(fd);
      descriptors.add(root); // Register before first fstat.
      root.identity = _Stamp.tryDescriptor(fd);
      void fence() {
        active();
        final held = _Stamp.tryDescriptor(fd);
        if (held == null ||
            !population.original.sameIdentity(held) ||
            !expected.sameFile(held) ||
            !held.sameFile(_Stamp.read(population.root)) ||
            Directory(population.root).resolveSymbolicLinksSync() !=
                population.root ||
            _TransportNative.flags(fd) < 0 ||
            _TransportNative.flags(fd) & 1 == 0) {
          throw StateError('Sealed root changed.');
        }
        final names = Directory(population.root)
            .listSync(followLinks: false)
            .map((e) => path.basename(e.path))
            .toSet();
        if (names.length != 5 || !names.containsAll(population.files.keys)) {
          throw StateError('Sealed catalog changed.');
        }
        for (final item in population.files.entries) {
          if (!item.value.sameFile(_Stamp.atDescriptor(fd, item.key))) {
            throw StateError('Sealed entry changed.');
          }
        }
        if (!expected.sameFile(_Stamp.tryDescriptor(fd)!)) {
          throw StateError('Sealed fence changed.');
        }
      }

      fence();
      buffer = _Stamp._allocate(65536).cast<Uint8>();
      if (buffer.address == 0) throw StateError('Sealed buffer unavailable.');
      for (final file in population.payload.files) {
        fence();
        final witness = population.files[file.name];
        if (witness == null ||
            witness.links != 1 ||
            witness.mode & 0x1ff != 0x100 ||
            witness.mode & 0xf000 != 0x8000 ||
            witness.size != file.bytes.length) {
          throw StateError('Sealed file witness invalid.');
        }
        final input = _TransportNative.readFileAt(fd, file.name);
        if (input < 0) throw StateError('Sealed file unavailable.');
        final owned = _NativeTransportFD(input, name: file.name);
        descriptors.add(owned); // Retain before first metadata/read/Stop.
        owned.identity = _Stamp.tryDescriptor(input);
        if (owned.identity == null ||
            !witness.sameFile(owned.identity!) ||
            _TransportNative.flags(input) < 0 ||
            _TransportNative.flags(input) & 1 == 0) {
          throw StateError('Sealed file identity changed.');
        }
        var offset = 0;
        while (offset < file.bytes.length) {
          active();
          final limit = min(65536, file.bytes.length - offset);
          final count = _TransportNative.read(input, buffer, limit);
          if (count <= 0 || count > limit) {
            throw StateError('Sealed read truncated.');
          }
          for (var index = 0; index < count; index++) {
            if (buffer[index] != file.bytes[offset + index]) {
              throw StateError('Sealed bytes changed.');
            }
          }
          offset += count;
        }
        active();
        if (_TransportNative.read(input, buffer, 1) != 0 ||
            !witness.sameFile(_Stamp.tryDescriptor(input)!) ||
            !witness.sameFile(_Stamp.atDescriptor(fd, file.name))) {
          throw StateError('Sealed readback changed.');
        }
        owned.closeKnown();
        fence();
      }
      verified = true;
    } catch (_) {
      failure = 'Sealed transport verification unavailable.';
    } finally {
      var closed = true;
      for (final descriptor in descriptors.reversed) {
        try {
          descriptor.closeKnown();
        } catch (_) {
          closed = false;
        }
      }
      closureConfirmed = closed && descriptors.every((e) => e.closed);
      if (!closureConfirmed) {
        verified = false;
        failure = 'Sealed verification closure unknown.';
      }
      if (buffer != null && buffer.address != 0) _Stamp._free(buffer.cast());
      stopAddress = null;
    }
  }
}

_NativeSealedTransportCheck _checkSealedTransport(
  (_NativeFixedTransportPopulation, int) input,
) {
  final result = _NativeSealedTransportCheck(input.$1, input.$2);
  result.run();
  return result;
}

final class _NativeFixedTransportPopulation {
  _NativeFixedTransportPopulation(
    this.root,
    this.original,
    this.payload,
    this.stopAddress,
    this.stopAfterBytes,
  );
  final String root;
  final _Stamp original;
  final ImportedLinkedDartTransportPayload payload;
  int? stopAddress;
  final int? stopAfterBytes;
  int writtenTotal = 0;
  _NativeTransportFD? rootFD;
  final descriptors = <_NativeTransportFD>[];
  final files = <String, _Stamp>{};
  _Stamp? expectedRoot;
  String? failure;
  bool sealed = false, retired = false, retirementAttempted = false;
  String? retirementFailure;
  final retiredNames = <String>{};

  void check() {
    if (stopAddress != null &&
        Pointer<Uint8>.fromAddress(stopAddress!).value != 0) {
      throw StateError('Stopped fixed transport population.');
    }
  }

  void rootFence(Set<String> names, {bool transition = false}) {
    final held = _Stamp.tryDescriptor(rootFD!.fd);
    if (held == null ||
        !original.sameIdentity(held) ||
        held.mode != original.mode ||
        !held.sameFile(_Stamp.read(root)) ||
        Directory(root).resolveSymbolicLinksSync() != root) {
      throw StateError('Transport root changed.');
    }
    final actual = Directory(root)
        .listSync(followLinks: false)
        .map((entry) => path.basename(entry.path))
        .toSet();
    if (actual.length != names.length ||
        !actual.containsAll(names) ||
        !held.sameFile(_Stamp.tryDescriptor(rootFD!.fd)!)) {
      throw StateError('Transport catalog changed.');
    }
    if (!transition && !expectedRoot!.sameFile(held)) {
      throw StateError('Transport metadata changed.');
    }
    if (transition) expectedRoot = held;
  }

  void verifyPrefix(
    int parent,
    _NativeTransportFD source,
    ImportedLinkedDartTransportFile payloadFile,
  ) {
    final witness = source.lastObserved!;
    final fd = _TransportNative.readFileAt(parent, source.name!);
    if (fd < 0) throw StateError('Owned partial unavailable.');
    final held = _NativeTransportFD(fd, name: source.name);
    descriptors.add(held); // Read-verification role, never exclusive creation.
    held.identity = _Stamp.tryDescriptor(fd);
    if (held.identity == null ||
        !witness.sameFile(held.identity!) ||
        _TransportNative.flags(fd) < 0 ||
        _TransportNative.flags(fd) & 1 != 1) {
      throw StateError('Owned partial identity changed.');
    }
    final buffer = _Stamp._allocate(65536).cast<Uint8>();
    if (buffer.address == 0) {
      throw StateError('Partial verification buffer unavailable.');
    }
    try {
      var offset = 0;
      while (offset <= source.writtenLength) {
        final limit = min(65536, source.writtenLength + 1 - offset);
        final count = _TransportNative.read(fd, buffer, limit);
        if (count < 0 ||
            count > limit ||
            offset + count > source.writtenLength) {
          throw StateError('Partial output size changed.');
        }
        if (count == 0) break;
        final actual = buffer.asTypedList(count);
        for (var index = 0; index < count; index++) {
          if (actual[index] != payloadFile.bytes[offset + index]) {
            throw StateError('Partial output bytes changed.');
          }
        }
        offset += count;
      }
      if (offset != source.writtenLength ||
          !witness.sameFile(_Stamp.tryDescriptor(fd)!) ||
          !witness.sameFile(_Stamp.atDescriptor(parent, source.name!))) {
        throw StateError('Partial output changed during verification.');
      }
    } finally {
      _Stamp._free(buffer.cast());
    }
    held.closeKnown();
  }

  void retireWitnessed() {
    if (retired) return;
    if (retirementAttempted) {
      retirementFailure = 'Retirement already attempted.';
      return;
    }
    retirementAttempted = true;
    try {
      if (descriptors.any((entry) => !entry.closed)) {
        throw StateError('Unsettled transport descriptors.');
      }
      final created = descriptors.where((entry) => entry.created).toList();
      final expected = <String, _Stamp>{};
      for (final entry in created) {
        final source = payload.files
            .where((file) => file.name == entry.name)
            .toList();
        final witness = entry.lastObserved;
        if (entry.name == null ||
            source.length != 1 ||
            entry.identity == null ||
            witness == null ||
            !entry.identity!.sameIdentity(witness) ||
            witness.links != 1 ||
            witness.mode & 0xf000 != 0x8000 ||
            ![0x180, 0x100].contains(witness.mode & 0x1ff) ||
            entry.writtenLength < 0 ||
            entry.writtenLength > source.single.bytes.length ||
            witness.size != entry.writtenLength ||
            expected.containsKey(entry.name)) {
          throw StateError('Partial output witness unavailable.');
        }
        expected[entry.name!] = witness;
      }
      if (sealed &&
          (expected.length != payload.files.length ||
              files.length != expected.length)) {
        throw StateError('Sealed output ownership incomplete.');
      }
      final fd = _TransportNative.openDirectory(root);
      if (fd < 0) throw StateError('Retirement root unavailable.');
      final held = _NativeTransportFD(fd);
      rootFD = held;
      descriptors.add(held);
      held.identity = _Stamp.tryDescriptor(fd);
      if (held.identity == null ||
          !original.sameIdentity(held.identity!) ||
          held.identity!.mode != original.mode ||
          _TransportNative.flags(fd) < 0 ||
          _TransportNative.flags(fd) & 1 != 1) {
        throw StateError('Retirement root changed.');
      }
      expectedRoot ??= original;
      final remaining = expected.keys.toSet();
      rootFence(remaining);
      // Full metadata and bounded prefix proof for ALL originals before unlink.
      for (final entry in created) {
        if (!expected[entry.name]!.sameFile(
          _Stamp.atDescriptor(fd, entry.name!),
        )) {
          throw StateError('Retirement output changed.');
        }
        verifyPrefix(
          fd,
          entry,
          payload.files.singleWhere((file) => file.name == entry.name),
        );
      }
      rootFence(remaining);
      for (final entry in expected.entries) {
        if (!entry.value.sameFile(_Stamp.atDescriptor(fd, entry.key))) {
          throw StateError('Retirement output replaced.');
        }
        if (_TransportNative.unlinkFileAt(fd, entry.key) != 0 ||
            _Stamp.tryAtDescriptor(fd, entry.key) != null) {
          throw StateError('Fixed output absence unconfirmed.');
        }
        retiredNames.add(entry.key);
        remaining.remove(entry.key);
        rootFence(remaining, transition: true);
      }
      rootFence({});
      if (retiredNames.length != expected.length) {
        throw StateError('Retirement incomplete.');
      }
      retired = true;
    } catch (_) {
      retirementFailure = 'Fixed transport retirement unavailable.';
      retired = false;
    } finally {
      for (final descriptor in descriptors.reversed) {
        try {
          descriptor.closeKnown();
        } catch (_) {
          retirementFailure = 'Retirement descriptor closure unknown.';
          retired = false;
        }
      }
    }
  }

  void run() {
    try {
      check();
      final fd = _TransportNative.openDirectory(root);
      if (fd < 0) throw StateError('Transport root unavailable.');
      final held = _NativeTransportFD(fd);
      rootFD = held;
      descriptors.add(held); // Before first fallible fstat.
      held.identity = _Stamp.tryDescriptor(fd);
      if (held.identity == null ||
          !original.sameFile(held.identity!) ||
          _TransportNative.flags(fd) < 0 ||
          _TransportNative.flags(fd) & 1 != 1) {
        throw StateError('Transport root admission failed.');
      }
      expectedRoot = held.identity;
      rootFence({});
      final names = <String>{};
      for (final file in payload.files) {
        check();
        rootFence(names);
        final created = _TransportNative.createFileAt(fd, file.name);
        if (created < 0) {
          throw StateError(
            'Fixed transport file already exists or cannot be created.',
          );
        }
        final entry = _NativeTransportFD(
          created,
          name: file.name,
          created: true,
        );
        descriptors.add(entry); // Register before first fstat of new output.
        entry.identity = _Stamp.tryDescriptor(created);
        final initial = entry.identity;
        if (initial == null ||
            initial.mode & 0xf000 != 0x8000 ||
            initial.links != 1 ||
            initial.size != 0 ||
            _TransportNative.flags(created) < 0 ||
            _TransportNative.flags(created) & 1 != 1) {
          throw StateError('Fixed transport file identity unknown.');
        }
        entry.lastObserved = initial;
        names.add(file.name);
        rootFence(
          names,
          transition: true,
        ); // Only this observed exclusive creation.
        final buffer = _Stamp._allocate(65536).cast<Uint8>();
        if (buffer.address == 0) {
          throw StateError('Fixed transport buffer unavailable.');
        }
        try {
          var offset = 0;
          while (offset < file.bytes.length) {
            check();
            final available = stopAfterBytes == null
                ? 65536
                : min(65536, stopAfterBytes! - writtenTotal);
            if (available <= 0) {
              throw StateError('Stopped after witnessed output.');
            }
            final count = min(available, file.bytes.length - offset);
            buffer.asTypedList(count).setRange(0, count, file.bytes, offset);
            final written = _TransportNative.write(created, buffer, count);
            if (written <= 0 || written > count) {
              throw StateError('Fixed transport write failed.');
            }
            offset += written;
            final observed = _Stamp.tryDescriptor(created);
            if (observed == null ||
                !initial.sameIdentity(observed) ||
                observed.links != 1 ||
                observed.mode & 0x1ff != 0x180 ||
                observed.size != offset) {
              throw StateError('Written output metadata unavailable.');
            }
            entry.lastObserved = observed;
            entry.writtenLength = offset;
            writtenTotal += written;
            if (stopAfterBytes != null && writtenTotal >= stopAfterBytes!) {
              throw StateError('Stopped after witnessed output.');
            }
          }
          check();
          if (_TransportNative.sync(created) != 0 ||
              _TransportNative.seek(created, 0, 0) != 0) {
            throw StateError('Fixed transport sync failed.');
          }
          var read = 0;
          while (read <= file.bytes.length) {
            check();
            final limit = min(65536, file.bytes.length + 1 - read);
            final count = _TransportNative.read(created, buffer, limit);
            if (count < 0 ||
                count > limit ||
                read + count > file.bytes.length) {
              throw StateError('Fixed transport readback overflow.');
            }
            if (count == 0) break;
            final actual = buffer.asTypedList(count);
            for (var index = 0; index < count; index++) {
              if (actual[index] != file.bytes[read + index]) {
                throw StateError('Fixed transport bytes changed.');
              }
            }
            read += count;
          }
          if (read != file.bytes.length ||
              _TransportNative.chmod(created, 0x100) != 0 ||
              _TransportNative.sync(created) != 0) {
            throw StateError('Fixed transport seal failed.');
          }
          final stamp = _Stamp.tryDescriptor(created);
          if (stamp == null ||
              !initial.sameIdentity(stamp) ||
              stamp.links != 1 ||
              stamp.mode & 0x1ff != 0x100 ||
              stamp.size != file.bytes.length ||
              !stamp.sameFile(_Stamp.atDescriptor(fd, file.name))) {
            throw StateError('Fixed transport final identity changed.');
          }
          entry.lastObserved = stamp;
          files[file.name] = stamp;
        } finally {
          _Stamp._free(buffer.cast());
        }
        entry.closeKnown();
        check();
        rootFence(names);
      }
      for (final entry in files.entries) {
        if (!entry.value.sameFile(_Stamp.atDescriptor(fd, entry.key))) {
          throw StateError('Fixed transport entry changed.');
        }
      }
      rootFence(files.keys.toSet());
      check();
      sealed = true;
    } catch (_) {
      failure = 'Fixed transport population unavailable.';
    } finally {
      for (final descriptor in descriptors.reversed) {
        try {
          descriptor.closeKnown();
        } catch (_) {
          failure = 'Fixed transport descriptor closure unknown.';
          sealed = false;
        }
      }
      stopAddress = null;
    }
  }
}

_NativeFixedTransportPopulation _retireFixedTransport(
  _NativeFixedTransportPopulation value,
) {
  value.retireWitnessed();
  return value;
}

_NativeFixedTransportPopulation _populateFixedTransport(
  (String, _Stamp, ImportedLinkedDartTransportPayload, int, int?) input,
) {
  final value = _NativeFixedTransportPopulation(
    input.$1,
    input.$2,
    input.$3,
    input.$4,
    input.$5,
  );
  value.run();
  return value;
}

// Darwin constants verified against the installed sys/fcntl.h. C variadic
// signatures MUST use VarArgs on arm64; fixed trailing arguments are not ABI-safe.
abstract final class _TransportNative {
  static final _lib = DynamicLibrary.process();
  static final _open = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Int32, VarArgs<()>),
        int Function(Pointer<Uint8>, int)
      >('open');
  static final close = _lib
      .lookupFunction<Int32 Function(Int32), int Function(int)>('close');
  static final _flags = _lib
      .lookupFunction<
        Int32 Function(Int32, Int32, VarArgs<()>),
        int Function(int, int)
      >('fcntl');
  static final _openat = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Int32, VarArgs<(Uint32,)>),
        int Function(int, Pointer<Uint8>, int, int)
      >('openat');
  static final write = _lib
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
        int Function(int, Pointer<Uint8>, int)
      >('write');
  static final read = _lib
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
        int Function(int, Pointer<Uint8>, int)
      >('read');
  static final seek = _lib
      .lookupFunction<
        Int64 Function(Int32, Int64, Int32),
        int Function(int, int, int)
      >('lseek');
  static final sync = _lib
      .lookupFunction<Int32 Function(Int32), int Function(int)>('fsync');
  static final chmod = _lib
      .lookupFunction<Int32 Function(Int32, Uint16), int Function(int, int)>(
        'fchmod',
      );
  static final _readAt = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Int32, VarArgs<()>),
        int Function(int, Pointer<Uint8>, int)
      >('openat');
  static void openCurrentDirectoryAt(
    int parent,
    void Function() beforeNative,
    void Function(int) recordReturn,
  ) {
    final pointer = _Stamp._allocate(2).cast<Uint8>();
    if (pointer.address == 0) {
      throw StateError('Catalog name buffer unavailable.');
    }
    try {
      pointer.asTypedList(2).setAll(0, [
        46,
        0,
      ]); // Literal ".", never a request/path label.
      beforeNative();
      final fd = _readAt(
        parent,
        pointer,
        0x00100000 | 0x100 | 0x01000000 | 0x4,
      );
      recordReturn(fd); // Before name retirement or any caller observation.
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  static void openSessionAt(
    int parent,
    void Function() beforeNative,
    void Function(int) recordReturn,
  ) {
    final bytes = utf8.encode('sdk-session');
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) throw StateError('Session name unavailable.');
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      beforeNative();
      final fd = _readAt(parent, pointer, 0x100 | 0x01000000 | 0x4);
      recordReturn(fd); // Before name retirement or first fstat.
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  static int readFileAt(int parent, String name) {
    if (![
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    ].contains(name)) {
      throw StateError('Invalid fixed read name.');
    }
    final bytes = utf8.encode(name);
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) throw StateError('Read name unavailable.');
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      return _readAt(parent, pointer, 0x100 | 0x01000000 | 0x4);
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  static final _mkdirat = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Uint16),
        int Function(int, Pointer<Uint8>, int)
      >('mkdirat');

  static T _directoryName<T>(String name, T Function(Pointer<Uint8>) action) {
    if (!RegExp(
      r'^(?:(asg-linked-diagnostics-|transport-|workspace-parent-)[A-Za-z0-9]{6,64}|stage-parent-[a-f0-9]{32})$',
    ).hasMatch(name)) {
      throw const FormatException('Invalid native directory name.');
    }
    final bytes = utf8.encode(name);
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) throw const FileSystemException();
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      return action(pointer);
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  // Capture errno before any other native call. Zero means exclusive creation.
  static int createDirectoryAt(int parent, String name) =>
      _directoryName(name, (pointer) {
        final code = _mkdirat(parent, pointer, 0x1c0); // 0700, never recursive.
        return code == 0 ? 0 : _Stamp._errno().value;
      });

  static int openDirectoryAt(int parent, String name) => _directoryName(
    name,
    (pointer) => _readAt(parent, pointer, 0x00100000 | 0x100 | 0x01000000),
  );

  static final _unlinkat = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Int32),
        int Function(int, Pointer<Uint8>, int)
      >('unlinkat');
  static int unlinkFileAt(int parent, String name) {
    if (![
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    ].contains(name)) {
      throw StateError('Invalid fixed retirement name.');
    }
    final bytes = utf8.encode(name);
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) throw StateError('Retirement name unavailable.');
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      return _unlinkat(parent, pointer, 0);
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  static int unlinkPublishedFileAt(int parent, String name) {
    if (!{
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
      'sdk-session',
    }.contains(name)) {
      throw StateError('Invalid published retirement name.');
    }
    final bytes = utf8.encode(name);
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) {
      throw StateError('Published retirement name unavailable.');
    }
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      return _unlinkat(parent, pointer, 0);
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  static int createFileAt(int parent, String name) {
    if (![
      ...ImportedLinkedDartBootstrapLaunch.names,
      'request.json',
    ].contains(name)) {
      throw StateError('Invalid fixed name.');
    }
    final bytes = utf8.encode(name);
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) {
      throw StateError('Native fixed name unavailable.');
    }
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      return _openat(
        parent,
        pointer,
        0x0002 | 0x100 | 0x200 | 0x800 | 0x01000000,
        0x180,
      );
    } finally {
      _Stamp._free(pointer.cast());
    }
  }

  static int flags(int fd) => _flags(fd, 1);
  static int openDirectory(String name) {
    final bytes = utf8.encode(name);
    if (bytes.length > 1023 || bytes.contains(0)) {
      throw const FileSystemException();
    }
    final pointer = _Stamp._allocate(bytes.length + 1).cast<Uint8>();
    if (pointer.address == 0) throw const FileSystemException();
    try {
      pointer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      return _open(pointer, 0x00100000 | 0x00000100 | 0x01000000);
    } finally {
      _Stamp._free(pointer.cast());
    }
  }
}

class _Stamp {
  _Stamp(
    this.device,
    this.inode,
    this.links,
    this.mode,
    this.size,
    this.modified,
    this.changed,
    this.uid,
    this.gid,
  );
  final int device, inode, links, mode, size, uid, gid;
  final String modified, changed;
  static bool get supported =>
      Platform.isMacOS &&
      (Abi.current() == Abi.macosArm64 || Abi.current() == Abi.macosX64);
  bool sameIdentity(_Stamp other) =>
      device == other.device && inode == other.inode;
  bool sameOwner(_Stamp other) => uid == other.uid && gid == other.gid;
  bool sameFile(_Stamp other) =>
      sameIdentity(other) &&
      sameOwner(other) &&
      links == other.links &&
      mode == other.mode &&
      size == other.size &&
      modified == other.modified &&
      changed == other.changed;
  List<int> get publicationObservation {
    int nanos(String value) {
      final parts = value.split(':');
      final seconds = int.parse(parts[0]), fraction = int.parse(parts[1]);
      if (seconds < 0 ||
          seconds > (0x7fffffffffffffff - fraction) ~/ 1000000000) {
        throw const FileSystemException('Publication timestamp out of range.');
      }
      return seconds * 1000000000 + fraction;
    }

    return List<int>.unmodifiable([
      device,
      inode,
      mode,
      links,
      size,
      nanos(modified),
      nanos(changed),
      uid,
      gid,
    ]);
  }

  static final _lib = DynamicLibrary.process();
  static final _allocate = _lib
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');
  static final _free = _lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  // Apple SDK sys/stat.h __DARWIN_STRUCT_STAT64 is 144 bytes on these ABIs.
  // sys/cdefs.h gives arm64 a plain symbol; x64 needs the INODE64 suffix.
  static final _stat = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Void>),
        int Function(Pointer<Uint8>, Pointer<Void>)
      >(Abi.current() == Abi.macosArm64 ? 'lstat' : r'lstat$INODE64');
  static _Stamp read(String name) =>
      tryRead(name) ?? (throw const FileSystemException('Native path absent.'));

  static _Stamp? tryRead(String name) {
    if (!supported) {
      throw const FileSystemException('Unsupported native metadata ABI.');
    }
    final bytes = utf8.encode(name);
    if (bytes.length > 4096 || bytes.contains(0)) {
      throw const FileSystemException();
    }
    final string = _allocate(bytes.length + 1).cast<Uint8>(),
        buffer = _allocate(144);
    if (string.address == 0 || buffer.address == 0) {
      if (string.address != 0) _free(string.cast());
      if (buffer.address != 0) _free(buffer);
      throw const FileSystemException();
    }
    try {
      string.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      if (_stat(string, buffer) != 0) {
        if (_errno().value == 2) return null;
        throw const FileSystemException();
      }
      return _decode(buffer);
    } finally {
      _free(string.cast());
      _free(buffer);
    }
  }

  static final _fstat = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Void>),
        int Function(int, Pointer<Void>)
      >(Abi.current() == Abi.macosArm64 ? 'fstat' : r'fstat$INODE64');
  static final _errno = _lib
      .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
        '__error',
      );
  static final _fstatat = _lib
      .lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Pointer<Void>, Int32),
        int Function(int, Pointer<Uint8>, Pointer<Void>, int)
      >(Abi.current() == Abi.macosArm64 ? 'fstatat' : r'fstatat$INODE64');
  static _Stamp atDescriptor(int parent, String name) =>
      tryAtDescriptor(parent, name) ??
      (throw const FileSystemException('Native entry absent.'));
  static _Stamp? tryAtDescriptor(int parent, String name) {
    final bytes = utf8.encode(name);
    if (bytes.isEmpty ||
        bytes.length > 128 ||
        name.contains('/') ||
        bytes.contains(0)) {
      throw const FileSystemException();
    }
    final string = _allocate(bytes.length + 1).cast<Uint8>(),
        buffer = _allocate(144);
    if (string.address == 0 || buffer.address == 0) {
      if (string.address != 0) _free(string.cast());
      if (buffer.address != 0) _free(buffer);
      throw const FileSystemException();
    }
    try {
      string.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
      if (_fstatat(parent, string, buffer, 0x20) != 0) {
        if (_errno().value == 2) return null;
        throw const FileSystemException();
      }
      return _decode(buffer);
    } finally {
      _free(string.cast());
      _free(buffer);
    }
  }

  static _Stamp? tryDescriptor(int fd) {
    if (!supported) {
      throw const FileSystemException('Unsupported native metadata ABI.');
    }
    final buffer = _allocate(144);
    if (buffer.address == 0) throw const FileSystemException();
    try {
      if (_fstat(fd, buffer) != 0) {
        if (_errno().value == 9) {
          return null; // EBADF, not an arbitrary fstat failure.
        }
        throw const FileSystemException(
          'Native descriptor metadata unavailable.',
        );
      }
      return _decode(buffer);
    } finally {
      _free(buffer);
    }
  }

  static _Stamp _decode(Pointer<Void> buffer) =>
      _decodeBytes(ByteData.sublistView(buffer.cast<Uint8>().asTypedList(144)));

  static _Stamp _decodeBytes(ByteData data) {
    if (data.lengthInBytes != 144) throw const FileSystemException();
    final msec = data.getInt64(48, Endian.host),
        mnano = data.getInt64(56, Endian.host),
        csec = data.getInt64(64, Endian.host),
        cnano = data.getInt64(72, Endian.host);
    if (mnano < 0 || mnano >= 1000000000 || cnano < 0 || cnano >= 1000000000) {
      throw const FileSystemException();
    }
    return _Stamp(
      data.getUint32(0, Endian.host),
      data.getUint64(8, Endian.host),
      data.getUint16(6, Endian.host),
      data.getUint16(4, Endian.host),
      data.getInt64(96, Endian.host),
      '$msec:$mnano',
      '$csec:$cnano',
      data.getUint32(16, Endian.host),
      data.getUint32(20, Endian.host),
    );
  }
}
