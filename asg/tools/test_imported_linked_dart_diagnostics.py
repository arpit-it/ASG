# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded supplied-data, SDK acquisition and fixed transport fixtures.

Mac-only identity observations are separate from analyzer execution admission.
"""
import hashlib
import io
import time
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import unittest
from unittest.mock import patch

from imported_linked_dart_diagnostics import fence_readsets
import imported_linked_dart_diagnostics as diagnostics
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
import test_imported_linked_commit_edit_comparison as owned_comparison_fixture


def retain_fixture_fd(case, fd, identity):
    # Only the harness witnessed this return before fault injection. Never
    # register cleanup for a failed close, which may have consumed the number.
    def release():
        case.assertEqual(reader.signature(os.fstat(fd))[:2], identity)
        os.close(fd)
    case.addCleanup(release)


def assert_quarantined(case, owner, expected):
    case.assertTrue(owner.uncertain)
    case.assertFalse(owner.scans)
    case.assertEqual(owner.fds, expected)
    case.assertEqual(owner._sdk_close_attempted, set(expected))
    with patch.object(os, 'fstat') as probe, patch.object(os, 'close') as close:
        with case.assertRaises(owner.sdk_reader.Refusal) as failure:
            owner.finish_cleanup()
        case.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        probe.assert_not_called()
        close.assert_not_called()
    case.assertEqual(owner.fds, expected)


def bootstrap_entry_source(name):
    import re
    text = (Path(__file__).parents[1] / 'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
    # Only these literal app compositions are accepted; no Dart/Python evaluation.
    factored = {
        '_importedLinkedDartStagingCapture': (
            '_originalParentCapturePrefix', '_legacyParentPurpose',
            '_originalParentCaptureBody', '_legacyParentReply',
            '_originalParentCaptureTail'),
        'importedJointDartOriginalParentPreflight': (
            '_originalParentCapturePrefix', '_jointParentPurpose',
            '_originalParentCaptureBody', '_jointParentReply',
            '_originalParentCaptureTail', '_importedLinkedDartStagingPreflightFinish',
            '_importedLinkedDartStagingDrain'),
    }
    if name in factored:
        parts = factored[name]
        literal = ''.join('$' + part for part in parts)
        composition = re.search(r"\bconst\s+" + re.escape(name) +
            r"\s*=\s*'" + re.escape(literal) + r"';", text)
        if composition is None:
            raise AssertionError('Fixed capture composition differs: ' + name)
        return ''.join(bootstrap_entry_source(part) for part in parts)
    if name == 'importedLinkedDartStagingAnalyzerInputs':
        variant = re.search(r"\bconst\s+" + re.escape(name) +
            r"\s*=\s*'_staging_analyzer_inputs=True\\n\$importedLinkedDartStagingWorkspacePrepare';", text)
        if variant is None: raise AssertionError('Fixed analyzer-input purpose not found')
        return '_staging_analyzer_inputs=True\n' + bootstrap_entry_source('importedLinkedDartStagingWorkspacePrepare')
    if name == 'importedLinkedDartSourceOnlyStagingPreflight':
        variant = re.search(r"\bconst\s+" + re.escape(name) +
            r"\s*=\s*'_staging_source_only_diagnostics=True\\n\$importedLinkedDartStagingBootstrapPreflight';", text)
        if variant is None: raise AssertionError('Fixed source-only preflight not found')
        return '_staging_source_only_diagnostics=True\n' + bootstrap_entry_source('importedLinkedDartStagingBootstrapPreflight')
    if name == 'importedLinkedDartSourceOnlyDiagnostics':
        expected = "'_staging_source_only_diagnostics=True\\n_staging_selected_file_diagnostics=True\\n$importedLinkedDartStagingWorkspacePrepare';"
        if expected not in text: raise AssertionError('Fixed source-only diagnostics not found')
        return '_staging_source_only_diagnostics=True\n_staging_selected_file_diagnostics=True\n' + bootstrap_entry_source('importedLinkedDartStagingWorkspacePrepare')
    staging_tails = {
        'importedLinkedDartStagingBootstrapPreflight': '_importedLinkedDartStagingPreflightFinish',
        'importedLinkedDartStagingWorkspacePrepare': '_importedLinkedDartStagingPrepareFinish',
    }
    if name in staging_tails:
        tail = staging_tails[name]
        composition = re.search(r"\bconst\s+" + re.escape(name) +
            r"\s*=\s*'\$_importedLinkedDartStagingCapture\$" + re.escape(tail) +
            r"\$_importedLinkedDartStagingDrain';", text)
        if composition is not None:
            return ''.join(bootstrap_entry_source(part) for part in (
                '_importedLinkedDartStagingCapture', tail, '_importedLinkedDartStagingDrain'))
    marker = re.search(r'\bconst\s+' + re.escape(name) + r'\s*=\s*r' + "'" * 3, text)
    if marker is None:
        if name == 'importedLinkedDartWorkspaceSdkReview':
            variant = re.search(r"\bconst\s+" + re.escape(name) +
                r"\s*=\s*'_sdk_review=True\\n\$importedLinkedDartWorkspaceSnapshotPrecheck';", text)
            if variant is None:
                raise AssertionError('Named fixed SDK review entry not found')
            return '_sdk_review=True\n' + bootstrap_entry_source('importedLinkedDartWorkspaceSnapshotPrecheck')
        if name == 'importedLinkedDartWorkspaceOwnershipPrecheck':
            variant = re.search(r"\bconst\s+" + re.escape(name) +
                r"\s*=\s*'_ownership_precheck=(True|False)\\n\$importedLinkedDartWorkspaceSnapshotPrecheck';", text)
            if variant is None:
                raise AssertionError('Named fixed ownership entry not found')
            return '_ownership_precheck=' + variant.group(1) + '\n' + bootstrap_entry_source('importedLinkedDartWorkspaceSnapshotPrecheck')
        if name in ('importedLinkedDartWorkspaceBootstrapPreflight', 'importedLinkedDartWorkspacePublicationProbe', 'importedLinkedDartWorkspaceSnapshotPrecheck'):
            pattern = (r"\bconst\s+" + re.escape(name) + r"\s*=\s*'_publication_probe=(True|False)\\n_snapshot_precheck=(True|False)\\n\$_importedLinkedDartWorkspaceProgram';")
            variant = re.search(pattern, text)
            if variant is not None:
                return '_publication_probe=' + variant.group(1) + '\n_snapshot_precheck=' + variant.group(2) + '\n' + bootstrap_entry_source('_importedLinkedDartWorkspaceProgram')
        raise AssertionError('Named fixed entry not found: ' + name)
    return text[marker.end():].split("'" * 3 + ';', 1)[0]


class FixedWorkspaceProgramBoundsTests(unittest.TestCase):
    def test_factored_legacy_capture_preserves_original_bytes(self):
        # Golden from the original unfactored app constants; static data only.
        for name, digest in (
                ('_importedLinkedDartStagingCapture',
                 'e6ea68f5f0f8276ded333e33b1af6a96d518c108d356a982da8bed90c7837e83'),
                ('importedLinkedDartStagingBootstrapPreflight',
                 '9d566db6da984d7df1483cf85e21b8fe15c5d95622ac611787ebdaafcdf3d155')):
            with self.subTest(name=name):
                self.assertEqual(hashlib.sha256(
                    bootstrap_entry_source(name).encode('utf-8')).hexdigest(), digest)

    def test_joint_parent_program_is_bounded_compilable_fixed_data(self):
        source = bootstrap_entry_source('importedJointDartOriginalParentPreflight')
        self.assertLessEqual(len(source.encode('utf-8')), 8192)
        self.assertNotIn('\x00', source)
        compile(source, '<joint-parent-compile-only>', 'exec', dont_inherit=True)

    def test_all_fixed_workspace_purposes_fit_native_utf8_argument_bound(self):
        # These are actual interpolated app constants, not request source or a
        # byte count of only the common body. Native admission remains separate.
        for name in ('importedLinkedDartWorkspaceBootstrapPreflight',
                     'importedLinkedDartWorkspacePublicationProbe',
                     'importedLinkedDartWorkspaceSnapshotPrecheck',
                     'importedLinkedDartWorkspaceOwnershipPrecheck',
                     'importedLinkedDartWorkspaceSdkReview',
                     'importedLinkedDartStagingBootstrapPreflight',
                     'importedLinkedDartStagingWorkspacePrepare',
                     'importedLinkedDartStagingAnalyzerInputs'):
            with self.subTest(purpose=name):
                source = bootstrap_entry_source(name)
                self.assertLessEqual(len(source.encode('utf-8')), 32768,
                                     'Fixed program exceeds the existing native argument limit')
                self.assertNotIn('\x00', source)
                compile(source, '<fixed-workspace-bound-check>', 'exec', dont_inherit=True)


@unittest.skipUnless(sys.platform == 'darwin', 'Actual original directory fixture requires macOS')
class RealOriginalOwnerFixtureTests(unittest.TestCase):
    def test_actual_captured_owner_adopts_and_finalizes_live_original_parents(self):
        self.run_actual('positive')

    def test_actual_original_sdk_review_returns_bounded_data_after_cleanup(self):
        self.run_actual('sdk review')

    def test_actual_original_sdk_review_stop_exposes_no_identity_or_result(self):
        self.run_actual('sdk review Stop')

    def test_actual_original_sdk_partial_parent_adoption_exposes_no_identity(self):
        self.run_actual('sdk review partial')

    def test_actual_original_sdk_changed_copy_returns_only_refusal_after_cleanup(self):
        self.run_actual('sdk review changed')

    def test_actual_original_sdk_unknown_close_preserves_replacement_and_denies_result(self):
        self.run_actual('sdk review unknown')

    def test_actual_original_sdk_envelope_binds_session_and_request_after_cleanup(self):
        self.run_actual('sdk review envelope')

    def test_fixed_sdk_review_purpose_emits_bound_result_after_metadata_receipt(self):
        self.run_actual('sdk review purpose')

    def test_fixed_sdk_result_before_late_stop_never_implies_successful_child(self):
        self.run_actual('sdk review purpose late Stop')

    def test_original_sdk_post_adoption_signature_failure_never_acknowledges_result(self):
        self.run_actual('sdk review adoption signature')

    def test_original_sdk_post_adoption_reservation_failure_never_acknowledges_result(self):
        self.run_actual('sdk review adoption reservation')

    def test_original_sdk_transport_swallowed_cleanup_check_reentry_never_restores_success(self):
        self.run_actual('sdk review transport reentry')

    def test_original_sdk_source_change_after_cleanup_never_exposes_result(self):
        self.run_actual('sdk review serialized input')

    def test_original_snapshot_replay_after_adoption_drains_known_sdk_parents(self):
        self.run_actual('sdk review capture replay')

    def test_actual_original_adapter_defers_pair_until_whole_owner_cleanup(self):
        self.run_actual('adapter')

    def test_actual_original_adapter_stop_drains_pair_without_publication(self):
        self.run_actual('adapter Stop')

    def test_original_stop_after_actual_adoption_finalizes_without_publication(self):
        self.run_actual('Stop')

    def test_partial_actual_parent_adoption_drains_first_without_publication(self):
        self.run_actual('partial')

    def test_swallowed_finalizer_reentry_on_actual_owner_denies_publication(self):
        self.run_actual('finalizer reentry')

    def test_ambiguous_actual_close_preserves_same_inode_replacement_without_retry(self):
        self.run_actual('unknown close')

    def test_swallowed_actual_bind_reentry_never_restores_owner_or_acquires_parent(self):
        self.run_actual('bind reentry')

    def test_swallowed_actual_adopt_reentry_refuses_before_native_acquisition(self):
        self.run_actual('adopt reentry')

    def test_fixed_ownership_purpose_uses_actual_original_owner_without_fixture_ready_hook(self):
        self.run_actual('ownership purpose')

    def run_actual(self, mode):
        wire = SdkWirePureTests()
        wire.setUp()
        self.addCleanup(wire.doCleanups)
        container = (wire.fixture.f.base / 'original-owner-native').resolve()
        container.mkdir(mode=0o700)
        root, workspace = container / 'transport', container / 'workspace'
        root.mkdir(mode=0o700)
        workspace.mkdir(mode=0o700)
        if mode.startswith('sdk review'):
            sdk = Path(wire.data['sdk_root'])
            (sdk / 'bin/snapshots').mkdir(parents=True)
            (sdk / 'lib').mkdir()
            (sdk / 'bin/dartaotruntime').write_bytes(b'owned synthetic runtime')
            (sdk / 'bin/dartaotruntime').chmod(0o700)
            (sdk / 'bin/snapshots/analysis_server_aot.dart.snapshot').write_bytes(b'owned snapshot')
            (sdk / 'version').write_bytes(b'3.10.0\n')
            (sdk / 'lib/core.dart').write_bytes(b'library core;\n')
        raw = reader.canonical(wire.support_wire())
        (root / 'request.json').write_text(raw)
        (root / 'request.json').chmod(0o400)
        assets = []
        for name in BootstrapSnapshotTests.names:
            body = Path(__file__).with_name(name).read_bytes()
            (root / name).write_bytes(body)
            (root / name).chmod(0o400)
            assets.append(dict(name=name, byte_length=len(body), sha256=hashlib.sha256(body).hexdigest()))
        info, work = root.stat(), workspace.stat()
        context = dict(version=2, scope='imported-linked-dart-workspace-launch',
            root=str(root), device=info.st_dev, inode=info.st_ino, nonce='a' * 32,
            request_sha256=hashlib.sha256(raw.encode()).hexdigest(), request_byte_length=len(raw.encode()),
            assets=assets, budget_ms=30000, workspace_root=str(workspace),
            workspace_device=work.st_dev, workspace_inode=work.st_ino)
        context_raw = json.dumps(context, ensure_ascii=False, separators=(',', ':'))
        source = bootstrap_entry_source('importedLinkedDartWorkspaceSdkReview' if mode.startswith('sdk review purpose') else 'importedLinkedDartWorkspaceOwnershipPrecheck' if mode == 'ownership purpose' else 'importedLinkedDartWorkspaceSnapshotPrecheck')
        # Instrument only the fixture: actual app constants/byte capture and
        # original producer checks still execute, with no mocked native parents.
        source = source.replace('exec(compiled,module.__dict__)',
            'exec(compiled,module.__dict__);_fixture_modules.append(module)')
        needle = 'if _snapshot_precheck:_session_producer.capture_snapshot();_session_producer.verify_snapshot()'
        self.assertIn(needle, source)
        if mode.startswith('sdk review purpose'):
            review = "if globals().get('_sdk_review',False):sdk_result=_session_producer.sdk_review_result()"
            self.assertIn(review, source)
            source = source.replace(review, review + ';_fixture_done=True')
            if mode.endswith('late Stop'):
                emitted = '_check();sys.stdout.write(sdk_result);sys.stdout.flush();_session_producer.verify_inputs()'
                self.assertIn(emitted, source)
                source = source.replace(emitted, emitted + ';_stop(None,None);_check()')
        elif mode == 'ownership purpose':
            ownership = "if globals().get('_ownership_precheck',False):_session_producer.preflight_sdk_owner()"
            self.assertIn(ownership, source)
            source = source.replace(ownership, ownership + ';_fixture_done=True')
        else:
            source = source.replace(needle, needle + ';_fixture_ready(_session_producer,globals())')
        source = source.replace('except BaseException:\n code=2\nfinally:', 'except BaseException:\n import traceback;traceback.print_exc()\n code=2\nfinally:')
        entry = r"""
import os,sys
_fixture_modules=[]
_fixture_done=False
def _fixture_ready(producer, state):
 global _fixture_done
 diagnostic,comparison,reader,candidate=_fixture_modules
 raw=state['_sources']['request.json']
 data,_,compared,_=diagnostic.diagnostics_request(raw,comparison,reader)
 if mode.startswith('sdk review'):
  def forbidden(*args,**kwargs):raise AssertionError('SDK/candidate must not execute')
  import subprocess
  subprocess.Popen=forbidden
  cleaned=[];attempted=[];owner_class=diagnostic.acquisition_owner_class
  native_close=os.close;native_fstat=os.fstat;replacement=[];native_attempts=[]
  def tracked_class(*args):
   cls=owner_class(*args);finish=cls.finish_cleanup
   if mode=='sdk review partial':
    open_parent=cls._open_parent_directory;opened=[]
    def partial(owner,parent,fence):
     if opened:raise reader.Refusal('unavailable')
     fd=open_parent(owner,parent,fence);opened.append(fd);return fd
    cls._open_parent_directory=partial
   def cleanup(owner):
    try:result=finish(owner)
    finally:attempted.append(owner)
    assert not owner.fds and not owner.scans and not owner.uncertain
    cleaned.append(owner)
    return result
   cls.finish_cleanup=cleanup
   return cls
  diagnostic.acquisition_owner_class=tracked_class
  identity=diagnostic._sdk_identity_json;identities=[]
  def checked_identity(*args):
   assert len(cleaned)==1 and not cleaned[0].fds and not cleaned[0].uncertain
   identities.append(True)
   return identity(*args)
  diagnostic._sdk_identity_json=checked_identity
  if mode=='sdk review serialized input':
   def changed_identity(*args):
    value=checked_identity(*args)
    info=os.stat('request.json',dir_fd=90,follow_symlinks=False)
    os.utime('request.json',ns=(info.st_atime_ns,info.st_mtime_ns+1000000),dir_fd=90,follow_symlinks=False)
    return value
   diagnostic._sdk_identity_json=changed_identity
   try:producer.sdk_review_result()
   except (ValueError,reader.Refusal):pass
   else:raise AssertionError('Changed sealed source exposed an SDK result')
   assert identities==[True] and len(cleaned)==1 and len(attempted)==1
   assert not cleaned[0].fds and not cleaned[0].scans and not cleaned[0].uncertain
   try:producer.create_pending()
   except ValueError:pass
   else:raise AssertionError('Changed sealed source published metadata')
   os.fstat(90);os.fstat(91)
   _fixture_done=True
   raise ValueError('Changed source after confirmed cleanup fixture complete')
  if mode.startswith('sdk review adoption'):
   diagnostic.SdkAcquisition.acquire_readonly=forbidden
   adopt_pair=diagnostic._adopt_captured_sdk_parents
   original_fstat=os.fstat;pairs=[];faulted=[]
   def retained(*args):
    pair=adopt_pair(*args);pairs.append(pair);owner=args[1]
    if mode.endswith('signature'):
     def observe(fd):
      if fd==pair[0] and not faulted:
       faulted.append('signature');raise OSError('Known retained-signature observation failed')
      return original_fstat(fd)
     os.fstat=observe
    else:
     metadata=owner.sdk_budget.metadata
     def reserve(count):
      if count==512 and not faulted:
       faulted.append('reservation');raise reader.Refusal('output_limit')
      return metadata(count)
     owner.sdk_budget.metadata=reserve
    return pair
   diagnostic._adopt_captured_sdk_parents=retained
   payload=None
   try:
    try:payload=producer.review_sdk_snapshot()
    except (ValueError,KeyboardInterrupt,reader.Refusal):pass
   finally:os.fstat=original_fstat
   assert len(pairs)==1 and len(faulted)==1 and len(attempted)==1
   owner=attempted[0]
   assert not owner.fds and not owner.scans and not identities
   assert owner._sdk_parent_retirement is None
   assert owner._sdk_parent_retirement_registered is mode.endswith('reservation')
   for fd in pairs[0]:
    try:os.fstat(fd)
    except OSError as error:assert error.errno==9
    else:raise AssertionError('Known adopted parent did not drain')
   if payload is not None:
    refusal=reader.json.loads(payload)
    assert refusal['status']=='refused' and refusal['sdk_identity'] is None
    assert all(refusal[key] is None for key in ('descriptor_peak','read_bytes','metadata_bytes'))
   try:producer.create_pending()
   except ValueError:pass
   else:raise AssertionError('Unfinished original SDK ownership published metadata')
   os.close=forbidden
   try:
    try:producer.finish_sdk_owner(owner)
    except (ValueError,reader.Refusal):pass
    else:raise AssertionError('Already retired acquisition epochs acknowledged again')
   finally:os.close=native_close
   assert owner.uncertain and not owner.fds and not owner.scans
   os.fstat(90);os.fstat(91)
   _fixture_done=True
   raise ValueError('Post-adoption failure fixture complete')
  if mode=='sdk review capture replay':
   capture=diagnostic._captured_sdk_transport;replayed=[];replayed_pairs=[]
   diagnostic.SdkAcquisition.acquire_readonly=forbidden
   def captured(*args):
    transport=capture(*args);adopt=transport.adopt
    def adopted(owner):
     retained=adopt(owner);replayed_pairs.append(retained.parents)
     def close(fd):
      if fd in retained.parents:native_attempts.append(fd)
      return native_close(fd)
     os.close=close
     try:producer.capture_snapshot()
     except (ValueError,reader.Refusal):replayed.append(True)
     else:raise AssertionError('Repeated original capture succeeded')
     raise reader.Refusal('input_changed')
    transport.adopt=adopted
    return transport
   diagnostic._captured_sdk_transport=captured
  if mode=='sdk review transport reentry':
   capture=diagnostic._captured_sdk_transport;reentered=[];retained_pairs=[]
   def captured(*args):
    transport=capture(*args);adopt=transport.adopt
    def adopted(owner):
     retained=adopt(owner);retained_pairs.append(retained.parents)
     def observe(fd):
      if fd==retained.parents[0] and not reentered:
       reentered.append(True)
       try:retained.cleanup_check()
       except reader.Refusal:pass
       else:raise AssertionError('Recursive transport metadata check succeeded')
      return native_fstat(fd)
     def close(fd):
      if fd in retained.parents:native_attempts.append(fd)
      return native_close(fd)
     os.fstat=observe;os.close=close
     return retained
    transport.adopt=adopted
    return transport
   diagnostic._captured_sdk_transport=captured
  if mode=='sdk review unknown':
   open_parent=diagnostic._captured_sdk_transport
   def captured(*args):
    transport=open_parent(*args);adopt=transport.adopt
    def adopted(owner):
     result=adopt(owner);target=result.parents[0]
     def close(fd):
      if fd in result.parents:native_attempts.append(fd)
      if fd==target:
       assert not replacement
       native_close(fd)
       fresh=os.open('.',os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC,dir_fd=90)
       if fresh!=fd:
        os.dup2(fresh,fd,inheritable=False);native_close(fresh)
       assert os.fstat(fd).st_ino==os.fstat(90).st_ino
       replacement.append(fd)
       raise OSError('Native close acknowledgement lost')
      return native_close(fd)
     os.close=close
     return result
    transport.adopt=adopted
    return transport
   diagnostic._captured_sdk_transport=captured
  if mode=='sdk review changed':
   acquire=diagnostic.SdkAcquisition.acquire_readonly
   def changed(sdk):
    value=acquire(sdk)
    path=compared['proposed_copy']+'/'+compared['path']
    with open(path,'ab') as stream:stream.write(b'changed')
    return value
   diagnostic.SdkAcquisition.acquire_readonly=changed
  if mode=='sdk review Stop':
   acquire=diagnostic.SdkAcquisition.acquire_readonly
   def stopped(sdk):
    state['_stop'](None,None)
    return acquire(sdk)
   diagnostic.SdkAcquisition.acquire_readonly=stopped
  if mode in ('sdk review Stop','sdk review partial','sdk review unknown','sdk review transport reentry','sdk review capture replay'):
   try:producer.review_sdk_snapshot()
   except (ValueError,KeyboardInterrupt,reader.Refusal):pass
   else:raise AssertionError('Failed original review must expose no result')
   finally:os.close=native_close;os.fstat=native_fstat
   assert len(attempted)==1 and not attempted[0].scans
   if mode=='sdk review unknown':
    assert len(replacement)==1 and set(attempted[0].fds)==set(replacement),(replacement,list(attempted[0].fds),native_attempts)
    assert attempted[0].uncertain and len(native_attempts)==2 and len(set(native_attempts))==2,(attempted[0].uncertain,native_attempts,replacement)
    os.fstat(replacement[0]);native_close(replacement[0])
    assert set(attempted[0].fds)==set(replacement)
   else:assert not attempted[0].fds
   if mode=='sdk review transport reentry':
    assert reentered==[True] and len(retained_pairs)==1
    assert attempted[0].uncertain and native_attempts==list(retained_pairs[0])
    for fd in retained_pairs[0]:
     try:os.fstat(fd)
     except OSError as error:assert error.errno==9
     else:raise AssertionError('Retained transport parent remains live')
    os.fstat(90);os.fstat(91)
   if mode=='sdk review capture replay':
    assert replayed==[True] and len(replayed_pairs)==1
    assert attempted[0].uncertain and native_attempts==list(replayed_pairs[0])
    os.fstat(90);os.fstat(91)
   assert not identities
   _fixture_done=True
   raise ValueError('Stopped review fixture complete')
  payload=producer.sdk_review_result() if mode=='sdk review envelope' else producer.review_sdk_snapshot()
  assert len(cleaned)==1
  result=reader.json.loads(payload)
  if mode=='sdk review envelope':
   assert tuple(result)==('version','scope','child_pid','nonce','context_sha256','request_sha256','sdk_review_request_sha256','result')
   assert result['version']==1 and result['scope']=='asg-linked-workspace-sdk-review-result'
   assert result['child_pid']==os.getpid() and result['nonce']==state['c']['nonce']
   assert result['context_sha256']==state['hashlib'].sha256(state['raw'].encode()).hexdigest()
   assert result['request_sha256']==state['c']['request_sha256']
   assert result['sdk_review_request_sha256']==state['hashlib'].sha256(data['sdk_review_request'].encode()).hexdigest()
   assert reader.canonical(result)+'\n'==payload
   result=result['result']

  if mode=='sdk review changed':
   assert not identities and result['status']=='refused' and result['reason']=='input_changed',result
   assert all(result[key] is None for key in ('sdk_identity','descriptor_peak','read_bytes','metadata_bytes'))
   _fixture_done=True
   return
  assert len(identities)==1
  assert result['status']=='reviewed' and result['reason'] is None,result
  assert result['sdk_identity'] is not None and result['execution_authorized'] is False
  assert result['source_verified'] is False and result['project_verified'] is False
  assert 0<len(payload.encode('utf-8'))<=diagnostic.RECEIPT_LIMIT
  os.fstat(90);os.fstat(91)
  _fixture_done=True
  return
 owner=diagnostic.acquisition_owner_class(comparison,reader)(compared,candidate)
 owner.deadline=min(owner.deadline,state['_deadline'])
 unknown_fd=None
 try:
  owner.acquire_copies_readonly()
  if mode in ('bind reentry','adopt reentry'):
   native_attempts=[]
   def forbidden(*args):
    native_attempts.append(True)
    raise AssertionError('No native acquisition after reentry')
   owner._open_parent_directory=forbidden
  if mode=='bind reentry':
   validated=[];original_validate=owner._validate_sdk_request
   def validate(*args):
    validated.append(True)
    try:producer.bind_sdk_owner(owner,data['sdk_review_request'],candidate,comparison,reader)
    except ValueError:pass
    else:raise AssertionError('Recursive original bind must refuse')
    return original_validate(*args)
   owner._validate_sdk_request=validate
   try:producer.bind_sdk_owner(owner,data['sdk_review_request'],candidate,comparison,reader)
   except ValueError:pass
   else:raise AssertionError('Outer original bind restored after revocation')
   assert validated==[True] and not native_attempts
  elif mode.startswith('adapter'):
   transport=diagnostic._captured_sdk_transport(producer,(diagnostic,comparison,reader,candidate,data['sdk_review_request']))
   transport.bind(owner,data['sdk_review_request'],candidate,comparison,reader)
  else:producer.bind_sdk_owner(owner,data['sdk_review_request'],candidate,comparison,reader)
  if mode=='bind reentry':
   try:producer.adopt_sdk_owner(owner)
   except ValueError:pass
   else:raise AssertionError('Revoked original bind must not adopt')
   assert not native_attempts
  elif mode=='adopt reentry':
   original_pair=owner._open_parent_directories;entered=[]
   def acquire_pair(parents,fence):
    entered.append(True)
    try:producer.adopt_sdk_owner(owner)
    except (ValueError,reader.Refusal):pass
    else:raise AssertionError('Recursive original adoption must refuse')
    return original_pair(parents,fence)
   owner._open_parent_directories=acquire_pair
   try:producer.adopt_sdk_owner(owner)
   except reader.Refusal:pass
   else:raise AssertionError('Outer original adoption must stay revoked')
   assert entered==[True] and not native_attempts
  elif mode=='partial':
   opened=[];original=owner._open_parent_directory
   def acquire(parent,fence):
    if opened:raise reader.Refusal('unavailable')
    fd=original(parent,fence);opened.append(fd);return fd
   owner._open_parent_directory=acquire
   try:producer.adopt_sdk_owner(owner)
   except reader.Refusal:pass
   else:raise AssertionError('Partial acquisition must refuse')
   assert len(opened)==1 and opened[0] not in owner.fds
   try:os.fstat(opened[0])
   except OSError as error:assert error.errno==9
   else:raise AssertionError('First actual borrow remains live')
  else:
   if mode.startswith('adapter'):
    retained=transport.adopt(owner);owner._bootstrap_transport=retained;pair=retained.parents
    retained.verify_catalogs();retained.verify_entries();retained.verify_root_metadata()
   else:pair=producer.adopt_sdk_owner(owner)
   assert len(pair)==2 and all(fd not in (90,91) and fd in owner.fds for fd in pair)
   assert all(os.fstat(a).st_ino==os.fstat(b).st_ino for a,b in zip((90,91),pair))
   if mode in ('Stop','adapter Stop'):state['_stop'](None,None)
   if mode=='finalizer reentry':
    closed=[];original_close=owner.close
    def close(fd):
     closed.append(fd)
     if fd==pair[0]:
      try:producer.finish_sdk_owner(owner)
      except ValueError:pass
      else:raise AssertionError('Recursive original finalizer must refuse')
     return original_close(fd)
    owner.close=close
    try:producer.finish_sdk_owner(owner)
    except reader.Refusal:pass
    else:raise AssertionError('Swallowed reentry must stay revoked')
    assert closed==list(pair)
    owner.close=original_close
   elif mode=='unknown close':
    original_native_close=os.close;closed=[]
    def close(fd):
     nonlocal unknown_fd
     closed.append(fd)
     if fd==pair[0] and unknown_fd is None:
      original_native_close(fd)
      unknown_fd=os.open('.',os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC,dir_fd=90)
      assert unknown_fd==fd and os.fstat(fd).st_ino==os.fstat(90).st_ino
      raise OSError('Native close acknowledgement lost')
     return original_native_close(fd)
    os.close=close
    try:
     try:producer.finish_sdk_owner(owner)
     except reader.Refusal:pass
     else:raise AssertionError('Unknown close must refuse')
    finally:os.close=original_native_close
    assert closed==list(pair)
    assert unknown_fd in owner.fds and pair[1] not in owner.fds
    os.fstat(unknown_fd)
   elif mode.startswith('adapter'):
    transport.finish(owner)
    assert all(fd in owner.fds for fd in pair)
   else:producer.finish_sdk_owner(owner)
   if mode!='unknown close' and not mode.startswith('adapter'):assert all(fd not in owner.fds for fd in pair)
  os.fstat(90);os.fstat(91)
 finally:
  try:owner.finish_cleanup()
  except reader.Refusal:
   assert mode in ('partial','finalizer reentry','unknown close','adopt reentry','adapter Stop') and owner.uncertain and not owner.scans
   assert set(owner.fds)==({unknown_fd} if mode=='unknown close' else set())
 if mode=='unknown close':
  assert owner.uncertain and set(owner.fds)=={unknown_fd}
  os.fstat(unknown_fd)
  os.close(unknown_fd) # Independent fixture cleanup of its known NEW lifetime.
  assert set(owner.fds)=={unknown_fd} # Never manufacture SDK cleanup acknowledgement.
 else:assert not owner.fds and not owner.scans
 assert producer.authorizes_execution is False
 _fixture_done=True
"""
        if mode.startswith('sdk review purpose'):
            entry += "\nimport subprocess\ndef _forbidden(*args,**kwargs):raise AssertionError('No SDK/candidate execution')\nsubprocess.Popen=_forbidden\n"
        entry = 'mode=' + repr(mode) + '\n' + entry
        descriptors = []
        try:
            for path in (root, workspace):
                descriptors.append(os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC))
            self.assertTrue(all(fd not in (90, 91) for fd in descriptors))
            setup = ''.join('os.dup2(%d,%d);os.close(%d)\n' % (fd, target, fd)
                            for fd, target in zip(descriptors, (90, 91)))
            wrapper = entry + setup + '\ntry:\n exec(compile(' + repr(source) + ",'<actual-original-owner>','exec'),globals())\nexcept SystemExit as error:\n if not _fixture_done:raise SystemExit(97)\n raise SystemExit(error.code)\n"
            process = subprocess.Popen([sys.executable, '-I', '-S', '-B', '-c', wrapper, context_raw],
                pass_fds=descriptors, start_new_session=True, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                release = dict(version=1, scope='asg-linked-workspace-source-release', pid=process.pid,
                    nonce=context['nonce'], context_sha256=hashlib.sha256(context_raw.encode()).hexdigest())
                control = process.stdin
                control.write((json.dumps(release, separators=(',', ':'))+'\n').encode())
                control.flush()
                process.stdin = None # Keep the actual control writer live: EOF is refused.
                try:
                    out, err = process.communicate(timeout=10)
                finally:
                    control.close()
            except BaseException:
                process.kill()
                process.communicate()
                raise
            positive = mode in ('positive', 'ownership purpose', 'adapter', 'sdk review',
                                'sdk review changed', 'sdk review envelope', 'sdk review purpose')
            self.assertEqual(process.returncode, 0 if positive else 2, err.decode())
            frames = [json.loads(line) for line in out.splitlines()]
            self.assertEqual(len(frames), 3 if mode.startswith('sdk review purpose') else 2 if positive else 1)
            expected = {'request.json', *BootstrapSnapshotTests.names}
            if positive or mode.endswith('late Stop'):
                self.assertEqual(frames[1]['scope'], 'asg-linked-workspace-publication-probe')
                self.assertEqual(frames[1]['child_pid'], process.pid)
                expected.add('sdk-session')
            if mode.startswith('sdk review purpose'):
                result = frames[2]
                self.assertEqual(result['scope'], 'asg-linked-workspace-sdk-review-result')
                self.assertEqual(result['child_pid'], process.pid)
                self.assertEqual(result['nonce'], context['nonce'])
                self.assertEqual(result['context_sha256'], hashlib.sha256(context_raw.encode()).hexdigest())
                self.assertEqual(result['request_sha256'], context['request_sha256'])
                self.assertEqual(result['result']['status'], 'reviewed')
                self.assertFalse(result['result']['execution_authorized'])
                self.assertLessEqual(len(out), 1024 + 1024 + 32768)
            if mode == 'sdk review serialized input':
                self.assertEqual((root / 'request.json').read_text(), raw)
            self.assertEqual(set(p.name for p in root.iterdir()), expected)
            self.assertEqual(list(workspace.iterdir()), [])
        finally:
            for fd in descriptors:
                os.close(fd)


class CompositeFenceTests(unittest.TestCase):
    def fixture(self):
        class Readset:
            def __init__(self):
                self.current = {'catalog': 0, 'entries': 0, 'root': 0}
                self.original = dict(self.current)
                self.hooks = {}

            def verify(self, phase):
                if phase in self.hooks:
                    self.hooks[phase]()
                if self.current[phase] != self.original[phase]:
                    raise ValueError('input_changed')

            def verify_catalogs(self):
                self.verify('catalog')

            def verify_entries(self):
                self.verify('entries')

            def verify_root_metadata(self):
                self.verify('root')

        return tuple(Readset() for _ in range(3))

    def run_fence(self, readsets, **kwargs):
        with patch.object(os, 'open', side_effect=AssertionError('No file acquisition')), \
             patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            fence_readsets(readsets, check=kwargs.get('check', lambda: None),
                           verify_endpoints=kwargs.get('verify_endpoints', lambda: None))

    def test_unchanged_three_or_four_readsets_pass_without_io(self):
        readsets = self.fixture()
        self.run_fence(readsets)
        self.run_fence(readsets + self.fixture()[:1])

    def test_sdk_catalog_mutation_of_already_cataloged_copy_entry_refuses(self):
        original, proposed, sdk = self.fixture()
        sdk.hooks['catalog'] = lambda: original.current.update(entries=1)
        with self.assertRaisesRegex(ValueError, 'input_changed'):
            self.run_fence((original, proposed, sdk))

    def test_sdk_entry_mutation_of_empty_copy_root_refuses(self):
        original, proposed, sdk = self.fixture()
        sdk.hooks['entries'] = lambda: original.current.update(root=1)
        with self.assertRaisesRegex(ValueError, 'input_changed'):
            self.run_fence((original, proposed, sdk))

    def test_late_endpoint_change_is_checked_after_all_roots(self):
        readsets = self.fixture()
        runtime = {'generation': 0}
        readsets[-1].hooks['root'] = lambda: runtime.update(generation=1)
        def endpoints():
            if runtime['generation'] != 0:
                raise ValueError('input_changed')
        with self.assertRaisesRegex(ValueError, 'input_changed'):
            self.run_fence(readsets, verify_endpoints=endpoints)

    def test_cancellation_before_any_readset_does_not_validate_endpoints(self):
        def stopped():
            raise ValueError('stopped')
        with self.assertRaisesRegex(ValueError, 'stopped'):
            self.run_fence(self.fixture(), check=stopped,
                           verify_endpoints=lambda: self.fail('No endpoint work after Stop'))

    def test_internal_participant_bounds_refuse_before_callbacks(self):
        for readsets in ((), self.fixture()[:2], self.fixture() + self.fixture(), list(self.fixture())):
            with self.subTest(count=len(readsets)):
                with self.assertRaisesRegex(ValueError, 'Invalid internal'):
                    self.run_fence(readsets, check=lambda: self.fail('No work on invalid participants'))


class LinkedAnalyzerProtocolTests(unittest.TestCase):
    def state(self):
        return diagnostics.LinkedAnalyzerProtocol(reader, check=lambda:None)

    def test_four_ordered_responses_and_notifications_are_bounded_supplied_data(self):
        state = self.state()
        with patch.object(os, 'open', side_effect=AssertionError('No protocol IO')), \
             patch.object(subprocess, 'Popen', side_effect=AssertionError('No protocol child')):
            for identifier, result in (('1', {'version':'1.40.1'}), ('2', {}),
                                       ('3', {'errors':[]}), ('4', {})):
                state.begin(identifier)
                self.assertIsNone(state.frame(b'{"event":"server.status","params":{}}'))
                self.assertEqual(state.frame(reader.canonical(dict(id=identifier, result=result)).encode()), result)
            self.assertTrue(state.complete)
            with self.assertRaises(reader.Refusal): state.begin('5')

    def test_duplicate_future_unsolicited_error_and_malformed_packets_refuse(self):
        for packet in (b'{"id":"2","result":{}}', b'{"id":"1","error":{}}',
                       b'{"id":"1","result":{},"id":"1"}', b'[]', b'\xff',
                       b'{"event":"server.error"}', b'{"event":"server.status","params":[]}'):
            state = self.state(); state.begin('1')
            with self.subTest(packet=packet):
                with self.assertRaises(reader.Refusal): state.frame(packet)
        unsolicited = self.state()
        with self.assertRaises(reader.Refusal): unsolicited.frame(b'{"id":"1","result":{}}')
        state = self.state()
        state.begin('1'); state.frame(b'{"id":"1","result":{"version":"1.40.1"}}')
        with self.assertRaises(reader.Refusal): state.frame(b'{"id":"1","result":{}}')

    def test_version_overflow_and_stop_cannot_complete_protocol(self):
        state = self.state(); state.begin('1')
        with self.assertRaises(reader.Refusal) as failure:
            state.frame(b'{"id":"1","result":{"version":"other"}}')
        self.assertEqual(failure.exception.reason, 'unsupported_sdk')
        with self.assertRaises(reader.Refusal):
            state.frame(b'{"id":"1","result":{"version":"1.40.1"}}')
        self.assertFalse(state.complete)
        state = self.state()
        for _ in range(128): state.frame(b'{"event":"server.status"}')
        with self.assertRaises(reader.Refusal): state.frame(b'{"event":"server.status"}')
        with self.assertRaises(reader.Refusal): self.state().frame(b'x' * 32769)
        stopped = diagnostics.LinkedAnalyzerProtocol(reader,
            check=lambda:(_ for _ in ()).throw(reader.Refusal('stopped')))
        with self.assertRaises(reader.Refusal): stopped.begin('1')
        self.assertFalse(stopped.complete)

    def finding(self):
        return dict(severity='WARNING', type='STATIC_WARNING', code='unused_local_variable',
                    message='unused', location=dict(file='/private/selected.dart', offset=1,
                    length=2, startLine=1, startColumn=2))

    def test_selected_only_utf16_geometry_and_message_bounds(self):
        row = self.finding()
        rows = diagnostics.linked_analyzer_findings([row], '/private/selected.dart', 'a😀', reader)
        self.assertEqual((rows[0]['offset'], rows[0]['length']), (1, 2))
        changes = (dict(file='/private/peer.dart'), dict(offset=True), dict(length=3),
                   dict(startLine=0), dict(startColumn=5))
        for change in changes:
            altered = {**row, 'location':{**row['location'], **change}}
            with self.assertRaises(reader.Refusal):
                diagnostics.linked_analyzer_findings([altered], '/private/selected.dart', 'a😀', reader)
        for message in ('', '😀' * 1025, '\ud800', 'bad\0message'):
            with self.assertRaises(reader.Refusal):
                diagnostics.linked_analyzer_findings([{**row, 'message':message}], '/private/selected.dart', 'a😀', reader)

    def test_findings_count_and_serialized_aggregate_refuse(self):
        row = self.finding()
        for rows in ([row] * 101, [{**row, 'message':'x' * 2048}] * 8):
            with self.assertRaises(reader.Refusal) as failure:
                diagnostics.linked_analyzer_findings(rows, '/private/selected.dart', 'a😀', reader)
            self.assertEqual(failure.exception.reason, 'output_limit')


class BudgetTests(unittest.TestCase):
    def test_exact_shared_budgets_refuse_overflow_without_reset(self):
        budget = diagnostics.AcquisitionBudget(reader.Refusal)
        for method, constant in ((budget.metadata, 'METADATA_BYTES'), (budget.read, 'SDK_READ_BYTES')):
            with patch.object(diagnostics, constant, 4):
                method(3); method(1)
                with self.assertRaises(reader.Refusal) as failure: method(1)
                self.assertEqual(failure.exception.reason, 'output_limit')
        self.assertEqual((budget.metadata_bytes, budget.read_bytes), (4, 4))

    def test_unsupported_host_does_not_inventory_or_acquire(self):
        cls = diagnostics.acquisition_owner_class(comparison, reader)
        with patch.object(diagnostics.sys, 'platform', 'linux'), patch.object(diagnostics, '_runtime_descriptors', side_effect=AssertionError('No host IO')):
            with self.assertRaises(reader.Refusal) as failure: cls({}, object())
        self.assertEqual(failure.exception.reason, 'unsupported_host')


@unittest.skipUnless(sys.platform == 'darwin', 'Owned Mac descriptor/path identity fixtures')
class SdkAcquisitionTests(unittest.TestCase):
    def setUp(self):
        self.fixture = owned_comparison_fixture.ComparisonTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        self.sdk = self.make_sdk('sdk')
        self.expected_uncertain = set()
        trap = patch.object(subprocess, 'Popen', side_effect=AssertionError('No child execution'))
        trap.start(); self.addCleanup(trap.stop)

    def make_sdk(self, name):
        sdk = self.fixture.f.base / name
        (sdk / 'bin/snapshots').mkdir(parents=True)
        (sdk / 'lib').mkdir()
        (sdk / 'bin/dartaotruntime').write_bytes(b'owned synthetic runtime')
        (sdk / 'bin/dartaotruntime').chmod(0o700)
        (sdk / 'bin/snapshots/analysis_server_aot.dart.snapshot').write_bytes(b'owned snapshot')
        (sdk / 'version').write_bytes(b'3.10.0\n')
        (sdk / 'lib/core.dart').write_bytes(b'library core;\n')
        return sdk

    def owner(self):
        data = self.fixture.data()
        data = comparison.request(comparison.canonical(data), reader)
        owner = diagnostics.acquisition_owner_class(comparison, reader)(data, self.fixture.c)
        def cleanup():
            try:
                owner.finish_cleanup()
            except reader.Refusal as error:
                if id(owner) not in self.expected_uncertain:
                    raise
                self.assertEqual(error.reason, 'cleanup_uncertain')
                self.assertTrue(owner.uncertain)
                # Retain unknown ledger slots; an injected close may have completed.
                self.assertTrue(set(owner.fds) <= owner._sdk_close_attempted)
                self.assertFalse(owner.scans)
        self.addCleanup(cleanup)
        owner.acquire_copies_readonly()
        return owner

    def test_sdk_owner_request_validation_matches_actual_modules_and_readset_without_io(self):
        owner = self.owner()
        data = dict(version=1, scope='imported-linked-dart-sdk-review-request',
                    diagnostics_profile=diagnostics.PROFILE,
                    comparison_request=comparison.canonical(owner.intent),
                    comparison_receipt_sha256='c' * 64, sdk_root=str(self.sdk), review_id='e' * 32,
                    source_verified=False, mutation_authorized=False, execution_authorized=False)
        raw = reader.canonical(data)
        with patch.object(os, 'open', side_effect=AssertionError('No validation IO')):
            self.assertEqual(owner._validate_sdk_request(raw, self.fixture.c, comparison, reader), data)
            with patch.object(diagnostics, 'sdk_review_request', side_effect=AssertionError('No foreign module parser')):
                for args in ((object(), comparison, reader), (self.fixture.c, object(), reader),
                             (self.fixture.c, comparison, object())):
                    with self.assertRaises(reader.Refusal):
                        owner._validate_sdk_request(raw, *args)
            original = owner.intent
            owner.intent = dict(original, after_sha256='f' * 64)
            try:
                with self.assertRaises(reader.Refusal) as failure:
                    owner._validate_sdk_request(raw, self.fixture.c, comparison, reader)
                self.assertEqual(failure.exception.reason, 'input_changed')
            finally:
                owner.intent = original
        snapshot = (diagnostics, comparison, reader, self.fixture.c, raw)
        calls = []
        self.assertIs(diagnostics._validate_captured_sdk_owner(snapshot, owner, raw,
                      self.fixture.c, comparison, reader, lambda: calls.append(True)), owner)
        self.assertEqual(calls, [True, True])
        for reentry in (False, True):
            binding, revoked = {}, []
            def revoke():
                revoked.append(True)
            def fence():
                if reentry and not revoked:
                    with self.assertRaises(ValueError):
                        diagnostics._bind_captured_sdk_owner(snapshot, binding, owner, raw,
                            self.fixture.c, comparison, reader, lambda: None, revoke)
            if reentry:
                with self.assertRaisesRegex(ValueError, 'snapshot_sdk_revoked'):
                    diagnostics._bind_captured_sdk_owner(snapshot, binding, owner, raw,
                        self.fixture.c, comparison, reader, fence, revoke)
            else:
                self.assertIs(diagnostics._bind_captured_sdk_owner(snapshot, binding, owner, raw,
                    self.fixture.c, comparison, reader, fence, revoke), owner)
                self.assertIs(binding['sdk_owner'], owner)
            with self.assertRaisesRegex(ValueError, 'snapshot_sdk_repeated'):
                diagnostics._bind_captured_sdk_owner(snapshot, binding, owner, raw,
                    self.fixture.c, comparison, reader, lambda: None, revoke)
            self.assertTrue(revoked)
            self.assertTrue(binding['sdk_invalidated'])
            self.assertNotIn('sdk_owner', binding)
        with patch.object(owner, '_validate_sdk_request', side_effect=AssertionError('No mismatched owner admission')):
            for changed in ((object(), *snapshot[1:]), (snapshot[0], object(), *snapshot[2:]),
                            (*snapshot[:2], object(), *snapshot[3:]),
                            (*snapshot[:3], object(), snapshot[4]), (*snapshot[:4], raw + ' ')):
                with self.assertRaisesRegex(ValueError, 'snapshot_sdk_binding'):
                    diagnostics._validate_captured_sdk_owner(changed, owner, raw,
                        self.fixture.c, comparison, reader, lambda: None)
        self.assertIsNone(owner._bootstrap_grant)
        self.assertIsNone(owner._workspace_manager)

    def test_bound_parent_adoption_is_one_use_and_preserves_originals(self):
        owner = self.owner()
        parents = tuple(self.original_parent('adopt-ok-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        revoked = []
        borrowed = diagnostics._adopt_captured_sdk_parents(state, owner, parents,
                        lambda: None, lambda: revoked.append(True))
        self.assertEqual(state['sdk_parents'], borrowed)
        for parent, fd in zip(parents, borrowed):
            self.assertIn(fd, owner.fds)
            self.assertNotEqual(parent, fd)
            self.assertEqual(reader.signature(os.fstat(parent)), reader.signature(os.fstat(fd)))
        with patch.object(os, 'open', side_effect=AssertionError('No replay acquisition')):
            with self.assertRaisesRegex(ValueError, 'snapshot_sdk_adoption'):
                diagnostics._adopt_captured_sdk_parents(state, owner, parents,
                    lambda: None, lambda: revoked.append(True))
        self.assertTrue(state['sdk_invalidated'])
        self.assertTrue(revoked)
        owner.finish_cleanup()
        for parent in parents:
            os.fstat(parent)

    def test_deferred_parent_retirement_keeps_pair_live_until_all_other_owned_closes(self):
        owner = self.owner()
        parents = tuple(self.original_parent('deferred-ok-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: None)
        self.acquire(owner)
        closed, checks, retired = [], [], []
        close = owner.close
        def current():
            checks.append(True)
            self.assertTrue(all(fd in owner.fds for fd in pair))
            for fd in parents + pair:
                os.fstat(fd)
        def retire():
            retired.append(True)
            self.assertEqual(set(owner.fds), set(pair))
            diagnostics._finish_captured_sdk_parents(state, owner, lambda: None)
        def observed(fd):
            closed.append(fd)
            return close(fd)
        owner._retain_parent_retirement(pair, current, retire)
        with patch.object(owner, 'close', observed):
            owner.finish_cleanup()
        self.assertEqual(closed[-2:], list(pair))
        self.assertEqual(retired, [True])
        self.assertGreater(len(checks), 1)
        owner.finish_cleanup()
        self.assertEqual(retired, [True])

    def test_deferred_parent_retirement_final_fence_failure_still_drains_pair(self):
        owner = self.owner()
        parents = tuple(self.original_parent('deferred-final-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: None)
        self.acquire(owner)
        checks, retired = [], []
        def current():
            checks.append(True)
            if owner._closed and set(owner.fds) == set(pair):
                raise reader.Refusal('input_changed')
        def retire():
            retired.append(True)
            diagnostics._finish_captured_sdk_parents(state, owner, lambda: None)
        owner._retain_parent_retirement(pair, current, retire)
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal):
            owner.finish_cleanup()
        self.assertFalse(owner.fds)
        self.assertEqual(retired, [True])
        self.assertGreater(len(checks), 1)

    def test_deferred_parent_retirement_lost_return_never_retries_known_closes(self):
        owner = self.owner()
        parents = tuple(self.original_parent('deferred-unknown-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: None)
        retired = []
        def retire():
            retired.append(True)
            diagnostics._finish_captured_sdk_parents(state, owner, lambda: None)
            raise OSError('retirement return lost')
        owner._retain_parent_retirement(pair, lambda: None, retire)
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal):
            owner.finish_cleanup()
        self.assertFalse(owner.fds)
        with patch.object(os, 'close', side_effect=AssertionError('No native retry')):
            with self.assertRaises(reader.Refusal):
                owner.finish_cleanup()
        self.assertEqual(retired, [True])

    def test_deferred_parent_retirement_swallowed_cleanup_reentry_stays_uncertain(self):
        owner = self.owner()
        parents = tuple(self.original_parent('deferred-reentry-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: None)
        retired = []
        def retire():
            retired.append(True)
            with self.assertRaises(reader.Refusal):
                owner.finish_cleanup()
            diagnostics._finish_captured_sdk_parents(state, owner, lambda: None)
        owner._retain_parent_retirement(pair, lambda: None, retire)
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal):
            owner.finish_cleanup()
        self.assertFalse(owner.fds)
        self.assertEqual(retired, [True])

    def test_parent_borrow_failure_preserves_fresh_same_number_lifetime(self):
        self._parent_borrow_replacement(fail=True)

    def test_parent_borrow_metadata_cannot_acknowledge_replaced_epoch(self):
        self._parent_borrow_replacement(fail=False)

    def _parent_borrow_replacement(self, *, fail):
        for paired in (False, True):
            with self.subTest(paired=paired):
                owner = self.owner()
                parents = tuple(self.original_parent('borrow-reuse-' + str(paired) + '-' + str(i))
                                for i in range(2 if paired else 1))
                replacement, originals, closed = [], [], []
                close = owner.close
                def current():
                    live = list(owner._sdk_parent_epochs)
                    final = (not owner._sdk_parent_borrowing) if paired else owner._sdk_parent_borrowing
                    if final and len(live) == len(parents) and not replacement:
                        originals.extend(live)
                        owner.close(live[0])
                        fresh = owner.open('.', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
                                           | os.O_NONBLOCK | os.O_CLOEXEC, parents[0])
                        replacement.append(fresh)
                        self.assertEqual(fresh, live[0])
                        self.assertNotIn(fresh, owner._sdk_parent_epochs)
                        if fail: raise reader.Refusal('input_changed')
                def observed(fd):
                    closed.append(fd)
                    return close(fd)
                self.expected_uncertain.add(id(owner))
                with patch.object(owner, 'close', observed):
                    with self.assertRaises(reader.Refusal):
                        if paired: owner._open_parent_directories(parents, current)
                        else: owner._open_parent_directory(parents[0], current)
                self.assertEqual(len(replacement), 1)
                self.assertEqual(closed, originals)
                self.assertIn(replacement[0], owner.fds)
                os.fstat(replacement[0])
                self.assertTrue(owner.uncertain)
                for fd in originals[1:]: self.assertNotIn(fd, owner.fds)
                owner.close(replacement[0]) # Explicit known NEW-lifetime cleanup.
                with self.assertRaises(reader.Refusal): owner.finish_cleanup()
                self.assertFalse(owner.fds)

    def test_parent_borrow_final_native_observation_cannot_acknowledge_replaced_epoch(self):
        for paired in (False, True):
            with self.subTest(paired=paired):
                owner = self.owner()
                parents = tuple(self.original_parent('late-borrow-reuse-' + str(paired) + '-' + str(i))
                                for i in range(2 if paired else 1))
                replacement, originals, fences = [], [], []
                inherited = os.get_inheritable
                def observe(fd):
                    live = list(owner._sdk_parent_epochs)
                    late_single = (not paired and owner._sdk_parent_borrowing
                                   and len(fences) >= 2 and fd == parents[0])
                    late_pair = (paired and not owner._sdk_parent_borrowing
                                 and live and fd == live[-1])
                    if not replacement and len(live) == len(parents) and (late_single or late_pair):
                        originals.extend(live)
                        owner.close(live[0])
                        fresh = owner.open('.', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
                                           | os.O_NONBLOCK | os.O_CLOEXEC, parents[0])
                        replacement.append(fresh)
                        self.assertEqual(fresh, live[0])
                    return inherited(fd)
                self.expected_uncertain.add(id(owner))
                with patch.object(os, 'get_inheritable', observe):
                    with self.assertRaises(reader.Refusal):
                        if paired: owner._open_parent_directories(parents, lambda: fences.append(True))
                        else: owner._open_parent_directory(parents[0], lambda: fences.append(True))
                self.assertEqual(len(replacement), 1)
                self.assertIn(replacement[0], owner.fds)
                os.fstat(replacement[0])
                self.assertTrue(owner.uncertain)
                for fd in originals[1:]: self.assertNotIn(fd, owner.fds)
                owner.close(replacement[0])
                with self.assertRaises(reader.Refusal): owner.finish_cleanup()
                self.assertFalse(owner.fds)

    def test_transport_final_original_fence_cannot_acknowledge_replaced_epoch(self):
        owner = self.owner()
        parents = tuple(self.original_parent('transport-final-' + str(i)) for i in range(2))
        data = dict(version=1, scope='imported-linked-dart-sdk-review-request',
                    diagnostics_profile=diagnostics.PROFILE,
                    comparison_request=comparison.canonical(owner.intent),
                    comparison_receipt_sha256='c' * 64, sdk_root=str(self.sdk), review_id='e' * 32,
                    source_verified=False, mutation_authorized=False, execution_authorized=False)
        raw = reader.canonical(data)
        snapshot = (diagnostics, comparison, reader, self.fixture.c, raw)
        state, replacement = {}, []
        class Producer:
            armed = False
            calls = 0
            def bind_sdk_owner(self, value, *args):
                return diagnostics._bind_captured_sdk_owner(snapshot, state, value, *args, lambda: None, lambda: None)
            def adopt_sdk_owner(self, value):
                return diagnostics._adopt_captured_sdk_parents(state, value, parents, lambda: None, lambda: None)
            def finish_sdk_owner(self, value):
                return diagnostics._finish_captured_sdk_parents(state, value, lambda: None)
            def verify_input_entries(self):
                for fd in parents: os.fstat(fd)
                if self.armed:
                    self.calls += 1
                    if self.calls == 2:
                        old = state['sdk_parents'][0]
                        owner.close(old)
                        fresh = owner.open('.', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
                                           | os.O_NONBLOCK | os.O_CLOEXEC, parents[0])
                        replacement.append(fresh)
                        if fresh != old: raise AssertionError('Expected same native slot')
            def verify_inputs(self): self.verify_input_entries()
        producer = Producer()
        transport = diagnostics._captured_sdk_transport(producer, snapshot)
        transport.bind(owner, raw, self.fixture.c, comparison, reader)
        retained = transport.adopt(owner)
        old_pair = retained.parents
        producer.armed = True
        self.expected_uncertain.add(id(owner))
        try:
            with self.assertRaises(reader.Refusal): retained.cleanup_check()
            self.assertTrue(owner.uncertain)
            self.assertEqual(replacement, [old_pair[0]])
            self.assertIn(replacement[0], owner.fds)
            with self.assertRaises(reader.Refusal): owner.finish_cleanup()
            self.assertIn(replacement[0], owner.fds)
            self.assertNotIn(old_pair[1], owner.fds)
            os.fstat(replacement[0])
            for fd in parents: os.fstat(fd)
        finally:
            if replacement and replacement[0] in owner.fds:
                owner.close(replacement[0]) # Independent known NEW-lifetime cleanup.

    def test_adoption_failure_preserves_fresh_same_number_acquisition_epoch(self):
        owner = self.owner()
        parents = tuple(self.original_parent('adopt-error-reuse-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        replacement, original_pair, closed = [], [], []
        close = owner.close
        def current():
            pair = state.get('sdk_parents')
            if pair and not replacement:
                original_pair.extend(pair)
                old_epoch = owner._sdk_parent_epochs[pair[0]]
                owner.close(pair[0])
                fresh = owner._open_parent_directory(parents[0], lambda: None)
                replacement.append(fresh)
                self.assertEqual(fresh, pair[0])
                self.assertIsNot(owner._sdk_parent_epochs[fresh], old_epoch)
                raise reader.Refusal('input_changed')
        def observed(fd):
            closed.append(fd)
            return close(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(owner, 'close', observed):
            with self.assertRaises(reader.Refusal):
                diagnostics._adopt_captured_sdk_parents(state, owner, parents, current, lambda: None)
        self.assertEqual(len(replacement), 1)
        self.assertEqual(closed, original_pair)
        self.assertIn(replacement[0], owner.fds)
        os.fstat(replacement[0])
        self.assertNotIn(original_pair[1], owner.fds)
        self.assertTrue(owner.uncertain)
        owner.close(replacement[0]) # Independently close the known NEW acquisition.

    def test_adopted_parent_finalizer_swallowed_reentry_cannot_acknowledge_success(self):
        owner = self.owner()
        parents = tuple(self.original_parent('finish-reentry-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: None)
        original_close = os.close
        calls, revoked = [], []
        def revoke(): revoked.append(True)
        def close(fd):
            calls.append(fd)
            if fd == pair[0]:
                with self.assertRaises(ValueError):
                    diagnostics._finish_captured_sdk_parents(state, owner, revoke)
            return original_close(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'close', close):
            with self.assertRaises(reader.Refusal):
                diagnostics._finish_captured_sdk_parents(state, owner, revoke)
        self.assertEqual(calls, list(pair))
        self.assertTrue(state['sdk_invalidated'])
        self.assertFalse(state.get('sdk_finished', False))
        self.assertTrue(revoked)
        for parent in parents:
            os.fstat(parent)

    def test_adopted_parent_finalizer_preserves_reused_native_lifetime(self):
        owner = self.owner()
        parents = tuple(self.original_parent('finish-reuse-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        revoked = []
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: revoked.append(True))
        owner.close(pair[0])
        replacement = owner._open_parent_directory(parents[0], lambda: None)
        self.assertEqual(replacement, pair[0])
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal):
            diagnostics._finish_captured_sdk_parents(state, owner, lambda: revoked.append(True))
        self.assertIn(replacement, owner.fds)
        os.fstat(replacement)
        self.assertNotIn(pair[1], owner.fds)
        self.assertTrue(revoked)
        with patch.object(os, 'close', side_effect=AssertionError('No finalizer retry')):
            with self.assertRaises(ValueError):
                diagnostics._finish_captured_sdk_parents(state, owner, lambda: None)

    def test_adopted_parent_finalizer_acknowledges_both_without_closing_originals(self):
        owner = self.owner()
        parents = tuple(self.original_parent('finish-ok-' + str(i)) for i in range(2))
        state = dict(sdk_owner=owner, sdk_attempted=True)
        pair = diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, lambda: None)
        diagnostics._finish_captured_sdk_parents(state, owner, lambda: self.fail('No successful revocation'))
        self.assertTrue(state['sdk_finished'])
        self.assertNotIn('sdk_owner', state)
        for parent in parents:
            os.fstat(parent)
        for fd in pair:
            self.assertNotIn(fd, owner.fds)

    def test_bound_parent_adoption_final_stop_drains_known_pair(self):
        owner = self.owner()
        parents = tuple(self.original_parent('adopt-stop-' + str(i)) for i in range(2))
        before = dict(owner.fds)
        state = dict(sdk_owner=owner, sdk_attempted=True)
        calls, revoked = [], []
        def fence():
            calls.append(True)
            if len(calls) == 7:
                self.assertEqual(len(state['sdk_parents']), 2)
                raise KeyboardInterrupt('final original Stop')
        with self.assertRaises(KeyboardInterrupt):
            diagnostics._adopt_captured_sdk_parents(state, owner, parents,
                fence, lambda: revoked.append(True))
        self.assertEqual(len(calls), 7)
        self.assertEqual(owner.fds, before)
        self.assertNotIn('sdk_parents', state)
        self.assertTrue(state['sdk_invalidated'])
        self.assertTrue(revoked)
        for parent in parents:
            os.fstat(parent)

    def test_bound_parent_adoption_foreign_owner_and_swallowed_reentry_refuse(self):
        owner = self.owner()
        parents = tuple(self.original_parent('adopt-bad-' + str(i)) for i in range(2))
        before = dict(owner.fds)
        for foreign in (True, False):
            state = dict(sdk_owner=object() if foreign else owner, sdk_attempted=True)
            revoked = []
            def revoke(): revoked.append(True)
            def fence():
                with self.assertRaises(ValueError):
                    diagnostics._adopt_captured_sdk_parents(state, owner, parents, lambda: None, revoke)
            with patch.object(os, 'open', side_effect=AssertionError('No invalid acquisition')):
                with self.assertRaises((ValueError, reader.Refusal)):
                    diagnostics._adopt_captured_sdk_parents(state, owner, parents, fence, revoke)
            self.assertEqual(owner.fds, before)
            self.assertTrue(state['sdk_invalidated'])
            self.assertTrue(revoked)

    def original_parent(self, name):
        path = self.fixture.f.base / name
        path.mkdir(mode=0o700)
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        self.addCleanup(os.close, fd)
        return fd

    def test_original_parent_borrows_have_independent_status_and_preserve_originals(self):
        import fcntl
        owner = self.owner()
        for name in ('transport-parent', 'workspace-parent'):
            parent = self.original_parent(name)
            before = fcntl.fcntl(parent, fcntl.F_GETFL)
            calls = []
            borrowed = owner._open_parent_directory(parent, lambda: calls.append(True))
            self.assertEqual(len(calls), 2)
            self.assertIn(borrowed, owner.fds)
            self.assertNotEqual(parent, borrowed)
            self.assertEqual(reader.signature(os.fstat(parent)), reader.signature(os.fstat(borrowed)))
            flags = fcntl.fcntl(borrowed, fcntl.F_GETFL)
            self.assertTrue(flags & os.O_NONBLOCK)
            self.assertFalse(os.get_inheritable(borrowed))
            fcntl.fcntl(borrowed, fcntl.F_SETFL, flags & ~os.O_NONBLOCK)
            self.assertEqual(fcntl.fcntl(parent, fcntl.F_GETFL), before)
            owner.close(borrowed)
            os.fstat(parent)
        owner.finish_cleanup()

    def test_original_parent_budget_and_sdk_owned_input_refuse_before_open(self):
        owner = self.owner()
        parent = self.original_parent('budget-parent')
        with patch.object(os, 'open', side_effect=AssertionError('No native acquisition')):
            with self.assertRaises(reader.Refusal):
                owner._open_parent_directory(next(iter(owner.fds)), lambda: None)
            owner.sdk_budget.metadata_bytes = diagnostics.METADATA_BYTES
            with self.assertRaises(reader.Refusal) as failure:
                owner._open_parent_directory(parent, lambda: None)
            self.assertEqual(failure.exception.reason, 'output_limit')
        os.fstat(parent)

    def test_original_parent_unknown_acquisition_or_collision_never_closes_existing_fd(self):
        for collision in (False, True):
            owner = self.owner()
            parent = self.original_parent('unknown-parent-' + str(collision))
            before = dict(owner.fds)
            self.expected_uncertain.add(id(owner))
            kwargs = {'return_value': next(iter(before))} if collision else {'side_effect': OSError('unknown return')}
            with patch.object(os, 'open', **kwargs), patch.object(os, 'close', side_effect=AssertionError('No guessed close')):
                with self.assertRaises(reader.Refusal) as failure:
                    owner._open_parent_directory(parent, lambda: None)
                self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
            self.assertEqual(owner.fds, before)
            os.fstat(parent)
            with self.assertRaises(reader.Refusal):
                owner.finish_cleanup()
            self.assertFalse(owner.fds)

    def test_original_parent_pair_headroom_refuses_before_either_acquisition(self):
        for metadata in (False, True):
            owner = self.owner()
            parents = tuple(self.original_parent('pair-budget-' + str(metadata) + str(i)) for i in range(2))
            before = dict(owner.fds)
            limit = diagnostics.DESCRIPTORS if metadata else diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans) + 1
            if metadata:
                owner.sdk_budget.metadata_bytes = diagnostics.METADATA_BYTES - 1024
            with patch.object(diagnostics, 'DESCRIPTORS', limit), patch.object(os, 'open', side_effect=AssertionError('No partial acquisition')):
                with self.assertRaises(reader.Refusal) as failure:
                    owner._open_parent_directories(parents, lambda: None)
            self.assertEqual(failure.exception.reason, 'output_limit' if metadata else 'descriptor_limit')
            self.assertEqual(owner.fds, before)
            owner.finish_cleanup()

    def test_original_parent_pair_final_stop_drains_both_known_acquisitions(self):
        owner = self.owner()
        parents = tuple(self.original_parent('pair-stop-' + str(i)) for i in range(2))
        before = dict(owner.fds)
        calls = []
        def fence():
            calls.append(True)
            if len(calls) == 5:
                raise KeyboardInterrupt('pair final Stop')
        with self.assertRaises(KeyboardInterrupt):
            owner._open_parent_directories(parents, fence)
        self.assertEqual(len(calls), 5)
        self.assertEqual(owner.fds, before)
        self.assertFalse(owner._sdk_parent_pair_borrowing)
        for parent in parents:
            os.fstat(parent)

    def test_original_parent_pair_second_acquisition_failure_drains_first_only(self):
        owner = self.owner()
        parents = tuple(self.original_parent('pair-fail-' + str(i)) for i in range(2))
        before = dict(owner.fds)
        original_open, original_close = os.open, os.close
        opened, closed = [], []
        self.expected_uncertain.add(id(owner))
        def acquire(*args, **kwargs):
            if opened:
                raise OSError('second acquisition unknown')
            fd = original_open(*args, **kwargs)
            opened.append(fd)
            return fd
        def close(fd):
            closed.append(fd)
            return original_close(fd)
        with patch.object(os, 'open', acquire), patch.object(os, 'close', close):
            with self.assertRaises(reader.Refusal):
                owner._open_parent_directories(parents, lambda: None)
        self.assertEqual(len(opened), 1)
        self.assertEqual(closed, opened)
        self.assertEqual(owner.fds, before)
        for parent in parents:
            os.fstat(parent)

    def test_original_parent_pair_returns_both_live_independent_acquisitions(self):
        owner = self.owner()
        parents = tuple(self.original_parent('pair-ok-' + str(i)) for i in range(2))
        borrowed = owner._open_parent_directories(parents, lambda: None)
        self.assertEqual(len(set(borrowed)), 2)
        for parent, fd in zip(parents, borrowed):
            self.assertIn(fd, owner.fds)
            self.assertNotIn(fd, parents)
            self.assertEqual(reader.signature(os.fstat(parent)), reader.signature(os.fstat(fd)))
        owner.finish_cleanup()
        for parent in parents:
            os.fstat(parent)

    def test_original_parent_first_witness_stop_quarantines_unwitnessed_return(self):
        owner = self.owner()
        parent = self.original_parent('witness-stop-parent')
        before = dict(owner.fds)
        original_open, original_fstat, original_close = os.open, os.fstat, os.close
        acquired, closed = [], []
        failed = False
        self.expected_uncertain.add(id(owner))
        def opened(*args, **kwargs):
            fd = original_open(*args, **kwargs)
            acquired.append(fd)
            return fd
        def witness(fd):
            nonlocal failed
            if acquired and fd == acquired[0] and not failed:
                failed = True
                self.assertIn(fd, owner.fds)
                self.assertIsNone(owner.fds[fd])
                raise KeyboardInterrupt('first witness Stop')
            return original_fstat(fd)
        def close(fd):
            closed.append(fd)
            return original_close(fd)
        with patch.object(os, 'open', opened), patch.object(os, 'fstat', witness), patch.object(os, 'close', close):
            with self.assertRaises(KeyboardInterrupt):
                owner._open_parent_directory(parent, lambda: None)
        self.assertEqual(len(acquired), 1)
        self.assertEqual(closed, [])
        self.assertEqual(owner.fds, before | {acquired[0]: None})
        self.assertIn(acquired[0], owner._sdk_close_attempted)
        self.assertTrue(owner.uncertain)
        # Independent harness ownership of the exact native open, not module cleanup.
        self.addCleanup(original_close, acquired[0])
        os.fstat(parent)

    def test_original_parent_native_stop_preserves_stop_and_never_guesses_close(self):
        owner = self.owner()
        parent = self.original_parent('native-stop-parent')
        before = dict(owner.fds)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', side_effect=KeyboardInterrupt('native Stop')), patch.object(os, 'close', side_effect=AssertionError('No guessed close')):
            with self.assertRaises(KeyboardInterrupt):
                owner._open_parent_directory(parent, lambda: None)
        self.assertTrue(owner.uncertain)
        self.assertEqual(owner.fds, before)
        os.fstat(parent)

    def test_original_parent_post_acquisition_mutation_or_stop_drains_only_borrow(self):
        for stopped in (False, True):
            owner = self.owner()
            parent = self.original_parent('late-parent-' + str(stopped))
            before = dict(owner.fds)
            calls = []
            def fence():
                calls.append(True)
                if len(calls) == 2:
                    if stopped:
                        raise KeyboardInterrupt('original Stop')
                    info = os.fstat(parent)
                    os.utime(parent, ns=(info.st_atime_ns, info.st_mtime_ns + 1000000000))
            with self.assertRaises(KeyboardInterrupt if stopped else reader.Refusal):
                owner._open_parent_directory(parent, fence)
            self.assertEqual(len(calls), 2)
            self.assertEqual(owner.fds, before)
            self.assertFalse(owner._sdk_parent_borrowing)
            os.fstat(parent)
            owner.finish_cleanup()

    def test_original_parent_swallowed_reentry_revokes_before_native_acquisition(self):
        owner = self.owner()
        parent = self.original_parent('reentry-parent')
        self.expected_uncertain.add(id(owner))
        def reenter():
            with self.assertRaises(reader.Refusal):
                owner._open_parent_directory(parent, lambda: None)
        with patch.object(os, 'open', side_effect=AssertionError('No native acquisition')):
            with self.assertRaises(reader.Refusal):
                owner._open_parent_directory(parent, reenter)
        self.assertTrue(owner.uncertain)
        os.fstat(parent)

    def acquire(self, owner, root=None):
        with patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            sdk = diagnostics.SdkAcquisition(owner, str(root or self.sdk))
            sample = sdk.acquire_readonly()
            owner.fence(sdk)
            return sdk, sample

    def test_matching_pair_and_sdk_share_live_ownership_without_writes(self):
        original_open = os.open
        def readonly(name, flags, *args, **kwargs):
            self.assertFalse(flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC | os.O_APPEND))
            return original_open(name, flags, *args, **kwargs)
        before = {p: p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        with patch.object(os, 'open', readonly), patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            owner = self.owner(); sdk, sample = self.acquire(owner)
            self.assertEqual(sample['runtime_sha256'], hashlib.sha256((self.sdk / 'bin/dartaotruntime').read_bytes()).hexdigest())
            self.assertEqual((sample['library_files'], sample['library_bytes']), (1, 14))
            self.assertTrue(owner.fds); self.assertGreater(owner.peak, diagnostics.BASELINE_FDS)
            self.assertLessEqual(owner.peak, 128)
            sample['runtime_sha256'] = 'f' * 64
            self.assertNotEqual(sdk._sample['runtime_sha256'], sample['runtime_sha256'])
            owner.finish_cleanup(); self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        self.assertEqual(before, {p: p.read_bytes() for p in before})

    def test_changed_copy_refuses_before_sdk_root_acquisition(self):
        owner = self.owner()
        (self.fixture.copy / 'data.bin').write_bytes(b'changed')
        with patch.object(owner, 'pin', side_effect=AssertionError('No SDK root IO')):
            with self.assertRaises(reader.Refusal) as failure: diagnostics.SdkAcquisition(owner, str(self.sdk))
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_late_early_sdk_file_change_is_not_a_recaptured_baseline(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        original_read = os.read; changed = False
        def read(fd, count):
            nonlocal changed
            value = original_read(fd, count)
            if value == b'3.10.0\n' and not changed:
                (self.sdk / 'bin/dartaotruntime').write_bytes(b'changed runtime'); changed = True
            return value
        with patch.object(os, 'read', read): sample = sdk.acquire_readonly()
        self.assertTrue(changed)
        self.assertNotEqual(sample['runtime_sha256'], hashlib.sha256((self.sdk / 'bin/dartaotruntime').read_bytes()).hexdigest())
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_sdk_catalog_can_never_hide_later_copy_entry_mutation(self):
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = sdk.verify_catalogs
        def changed():
            original()
            (self.fixture.f.copy / 'data.bin').write_bytes(b'changed')
        with patch.object(sdk, 'verify_catalogs', changed):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_sdk_entry_can_never_hide_empty_copy_root_metadata_change(self):
        (self.fixture.f.copy / 'empty').mkdir(exist_ok=True); (self.fixture.copy / 'empty').mkdir(exist_ok=True)
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = sdk.verify_entries
        def changed():
            original(); (self.fixture.f.copy / 'empty/late').mkdir()
        with patch.object(sdk, 'verify_entries', changed):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_headroom_excess_refuses_before_copy_io(self):
        data = self.fixture.data(); cls = diagnostics.acquisition_owner_class(comparison, reader)
        with patch.object(diagnostics, '_runtime_descriptors', return_value=17), patch.object(os, 'open', side_effect=AssertionError('No root IO')):
            with self.assertRaises(reader.Refusal) as failure: cls(data, self.fixture.c)
        self.assertEqual(failure.exception.reason, 'descriptor_limit')

    def test_sdk_alias_hardlink_and_protected_root_separation_refuse(self):
        owner = self.owner(); alias = self.fixture.f.base / 'alias'; alias.symlink_to(self.sdk, target_is_directory=True)
        with self.assertRaises((reader.Refusal, OSError)): diagnostics.SdkAcquisition(owner, str(alias))
        for path in (owner.intent['root'], owner.intent['metadata_root'], owner.intent['common_root'], owner.intent['original_copy'], owner.intent['proposed_copy'], owner.intent['python']):
            with self.subTest(path=path):
                with self.assertRaises(reader.Refusal): diagnostics.SdkAcquisition(owner, path)
        alias.unlink(); peer = self.fixture.f.base / 'runtime-peer'; os.link(self.sdk / 'bin/dartaotruntime', peer)
        sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'invalid_output')

    def test_sdk_and_copies_use_one_exact_descriptor_limit(self):
        owner = self.owner(); sdk, _ = self.acquire(owner); held = []
        try:
            while diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans) < 128:
                held.append(owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW))
            self.assertEqual(owner.peak, 128)
            original = os.open; count = 0
            def opening(*args, **kwargs):
                nonlocal count
                count += 1; return original(*args, **kwargs)
            with patch.object(os, 'open', opening):
                with self.assertRaises(reader.Refusal) as failure: owner.open(self.sdk / 'version', os.O_RDONLY)
            self.assertEqual(failure.exception.reason, 'descriptor_limit'); self.assertEqual(count, 0)
        finally:
            for fd in held: owner.close(fd)
        owner.fence(sdk)


    def test_natural_2048_library_files_and_first_excess_refuse(self):
        (self.sdk / 'lib/core.dart').unlink()
        for index in range(2048): (self.sdk / f'lib/f{index:04}.dart').write_bytes(b'')
        with patch.object(reader.time, 'monotonic', return_value=0):
            owner = self.owner(); _, sample = self.acquire(owner)
            self.assertEqual((sample['library_files'], sample['library_bytes']), (2048, 0))
            owner.finish_cleanup()
            (self.sdk / 'lib/overflow.dart').write_bytes(b'')
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'output_limit')

    def test_natural_4096_aggregate_catalog_entries_and_first_excess(self):
        # Six entries belong to root/bin/snapshot catalogs, not lib traversal.
        for index in range(4089): (self.sdk / f'lib/d{index:04}').mkdir()
        with patch.object(reader.time, 'monotonic', return_value=0):
            owner = self.owner(); sdk, _ = self.acquire(owner)
            self.assertEqual(sdk._catalog_entries, 4096); owner.finish_cleanup()
            (self.sdk / 'lib/overflow').mkdir()
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'output_limit')

    def test_independent_scanner_stops_at_first_aggregate_overflow_and_closes(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        original = os.scandir; identity = (self.sdk / 'lib').stat(); state = {'yielded': 0, 'closed': False}
        class Scan:
            def __iter__(self): return self
            def __next__(self):
                state['yielded'] += 1
                if state['yielded'] > 4091: raise AssertionError('Consumed beyond first aggregate overflow')
                return type('Entry', (), {'name': f'entry-{state["yielded"]:05}'})()
            def close(self): state['closed'] = True
        scan = Scan()
        def scanning(fd):
            if isinstance(fd, int):
                info = os.fstat(fd)
                if (info.st_dev, info.st_ino) == (identity.st_dev, identity.st_ino): return scan
            return original(fd)
        with patch.object(os, 'scandir', scanning), patch.object(reader.time, 'monotonic', return_value=0):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'output_limit')
        self.assertEqual(state, {'yielded': 4091, 'closed': True}); self.assertFalse(owner.scans)

    def test_natural_file_and_library_bytes_are_streamed_and_bounded(self):
        (self.sdk / 'lib/core.dart').unlink()
        files = [self.sdk / f'lib/f{index}.dart' for index in range(4)]
        for file in files:
            with file.open('wb') as stream: stream.truncate(32 * 1024 * 1024)
        with patch.object(reader.time, 'monotonic', return_value=0):
            owner = self.owner(); _, sample = self.acquire(owner)
            self.assertEqual(sample['library_bytes'], 128 * 1024 * 1024)
            self.assertGreater(owner.sdk_budget.read_bytes, sample['library_bytes'])
            owner.finish_cleanup()
            with files[0].open('r+b') as stream: stream.truncate(32 * 1024 * 1024 + 1)
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'invalid_output'); owner.finish_cleanup()
            with files[0].open('r+b') as stream: stream.truncate(32 * 1024 * 1024)
            (self.sdk / 'lib/overflow.dart').write_bytes(b'x')
            owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
            self.assertEqual(failure.exception.reason, 'output_limit')

    def test_sdk_empty_root_inclusive_levels16_and17(self):
        directory = self.sdk / 'lib'
        for index in range(15): directory = directory / f'd{index}'; directory.mkdir()
        owner = self.owner(); self.acquire(owner); owner.finish_cleanup()
        (directory / 'overflow').mkdir()
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'invalid_output')

    def test_second_sdk_does_not_reset_shared_read_or_metadata_counters(self):
        second = self.make_sdk('sdk-two'); owner = self.owner(); sdk, _ = self.acquire(owner)
        spent = owner.sdk_budget.read_bytes; metadata = owner.sdk_budget.metadata_bytes
        other = diagnostics.SdkAcquisition(owner, str(second)); self.assertIs(other.budget, sdk.budget)
        self.assertGreater(other.budget.metadata_bytes, metadata)
        with patch.object(diagnostics, 'SDK_READ_BYTES', spent), patch.object(os, 'read', side_effect=AssertionError('No read beyond shared budget')):
            with self.assertRaises(reader.Refusal) as failure: other.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'output_limit'); self.assertEqual(other.budget.read_bytes, spent)

    def test_original_sdk_literal_root_and_empty_directory_metadata_are_retained(self):
        (self.sdk / 'lib/empty').mkdir(); owner = self.owner(); sdk, _ = self.acquire(owner)
        (self.sdk / 'lib/empty/late').mkdir()
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed'); owner.finish_cleanup()
        owner = self.owner(); sdk, _ = self.acquire(owner); moved = self.sdk.with_name('sdk-moved')
        self.sdk.rename(moved); self.sdk.mkdir()
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')

    def test_deadline_and_stop_refuse_before_further_sdk_io(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk))
        owner.deadline = -1
        with patch.object(os, 'open', side_effect=AssertionError('No expired IO')):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'deadline'); owner.finish_cleanup()
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk)); self.fixture.c._stop_requested = True
        self.addCleanup(setattr, self.fixture.c, '_stop_requested', False)
        with patch.object(os, 'open', side_effect=AssertionError('No stopped IO')):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertEqual(failure.exception.reason, 'stopped')

    def test_post_open_identity_failure_quarantines_unknown_and_dominates_stop(self):
        owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk)); original_open, original_stat = os.open, os.fstat
        fault_fd = None; failed = False
        def opening(name, *args, **kwargs):
            nonlocal fault_fd
            fd = original_open(name, *args, **kwargs)
            if name == b'dartaotruntime': fault_fd = fd
            return fd
        def fstat(fd):
            nonlocal failed
            if fd == fault_fd and not failed:
                failed = True; raise OSError('Owned post-open fault')
            return original_stat(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', opening), patch.object(os, 'fstat', fstat):
            with self.assertRaises(reader.Refusal) as failure: sdk.acquire_readonly()
        self.assertTrue(failed); self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.fixture.c._stop_requested = True; self.addCleanup(setattr, self.fixture.c, '_stop_requested', False)
        for action in (owner.check, sdk.acquire_readonly, lambda: owner.fence(object()), owner.acquire_copies_readonly):
            with self.assertRaises(reader.Refusal) as failure: action()
            self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        with self.assertRaises(reader.Refusal): owner.finish_cleanup()
        self.assertEqual(owner.fds, {fault_fd: None})
        self.assertIn(fault_fd, owner._sdk_close_attempted)
        self.assertFalse(owner.scans)
        # Independently owned native open: do not clear the module's quarantine.
        self.addCleanup(os.close, fault_fd)

    def test_scanner_iteration_and_close_faults_preserve_ownership(self):
        for reason in ('iteration', 'close'):
            with self.subTest(reason=reason):
                owner = self.owner(); sdk = diagnostics.SdkAcquisition(owner, str(self.sdk)); original = os.scandir
                state = {'fault': True}; identity = (self.sdk / 'lib').stat()
                class Scan:
                    def __init__(self, fd): self.scan = original(fd)
                    def __iter__(self): return self
                    def __next__(self):
                        if reason == 'iteration' and state['fault']: raise OSError('Owned iteration fault')
                        return next(self.scan)
                    def close(self):
                        if reason == 'close' and state['fault']: raise OSError('Owned close fault')
                        self.scan.close()
                def scanning(fd):
                    if isinstance(fd, int):
                        info = os.fstat(fd)
                        if (info.st_dev, info.st_ino) == (identity.st_dev, identity.st_ino): return Scan(fd)
                    return original(fd)
                with patch.object(os, 'scandir', scanning):
                    with self.assertRaises((OSError, reader.Refusal)): sdk.acquire_readonly()
                self.assertIsNone(sdk._sample)
                if reason == 'close':
                    self.assertTrue(owner.scans); self.assertTrue(owner.uncertain); self.expected_uncertain.add(id(owner))
                state['fault'] = False
                if reason == 'close':
                    with self.assertRaises(reader.Refusal): owner.finish_cleanup()
                else: owner.finish_cleanup()
                self.assertFalse(owner.fds); self.assertFalse(owner.scans)


    def test_independent_actual_fd_peak_and_scanners_fit_shared_charged_peak(self):
        original_open, original_dup, original_scan = os.open, os.dup, os.scandir
        count = lambda: len(os.listdir('/dev/fd')) - 1
        state = {'peak': count(), 'scans': 0, 'closed': 0}
        def sample(): state['peak'] = max(state['peak'], count())
        def opening(*args, **kwargs):
            fd = original_open(*args, **kwargs); sample(); return fd
        def dup(fd):
            result = original_dup(fd); sample(); return result
        class Scan:
            def __init__(self, value):
                self.scan = original_scan(value); self.closed = False
                state['scans'] += 1; sample()
            def __enter__(self): return self
            def __exit__(self, *_): self.close()
            def __iter__(self): return self
            def __next__(self): return next(self.scan)
            def close(self):
                self.scan.close()
                if not self.closed: self.closed = True; state['closed'] += 1
        before = count()
        with patch.object(os, 'open', opening), patch.object(os, 'dup', dup), patch.object(os, 'scandir', Scan):
            owner = self.owner(); sdk, _ = self.acquire(owner)
            held = []; library = sdk._open(b'lib', True)
            try:
                while diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans) < 127:
                    held.append(owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW))
                sdk._catalog(library, b'lib', False)  # Scanner consumes the final charged slot.
                held.append(owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW))
                with patch.object(os, 'scandir', side_effect=AssertionError('No over-cap scanner')):
                    with self.assertRaises(reader.Refusal) as failure: sdk._catalog(library, b'lib', False)
                self.assertEqual(failure.exception.reason, 'descriptor_limit')
                self.assertEqual(owner.peak, 128)
            finally:
                for fd in held: owner.close(fd)
                owner.close(library)
            self.assertLessEqual(state['peak'], owner.peak)
            self.assertLessEqual(owner.peak, 128)
            charged = owner.peak; owner.finish_cleanup()
        self.assertEqual(count(), before); self.assertEqual(state['scans'], state['closed'])
        self.fd_evidence = {'actual_peak': state['peak'], 'charged_peak': charged,
                            'scanners_opened': state['scans'], 'scanners_closed': state['closed'],
                            'descriptors_before': before, 'descriptors_after': count()}

    def test_copy_catalog_phase_mutating_sdk_and_late_sdk_directory_metadata_refuse(self):
        (self.sdk / 'lib/empty').mkdir()
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = owner._copy_fences[-1].verify_catalogs
        def changed():
            original(); (self.sdk / 'bin/dartaotruntime').write_bytes(b'late change')
        with patch.object(owner._copy_fences[-1], 'verify_catalogs', changed):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed'); owner.finish_cleanup()
        owner = self.owner(); sdk, _ = self.acquire(owner)
        original = owner._copy_fences[-1].verify_root_metadata
        def late():
            original(); (self.sdk / 'bin/snapshots/new-empty').mkdir()
        with patch.object(owner._copy_fences[-1], 'verify_root_metadata', late):
            with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')


    def test_owner_revalidates_comparison_and_rejects_foreign_sdk_context(self):
        data = self.fixture.data(); cls = diagnostics.acquisition_owner_class(comparison, reader)
        for invalid in ({**data, 'version': True}, {**data, 'extra': 1}):
            with patch.object(diagnostics, '_runtime_descriptors', side_effect=AssertionError('No invalid-input IO')):
                with self.assertRaises(reader.Refusal) as failure: cls(invalid, self.fixture.c)
            self.assertEqual(failure.exception.reason, 'invalid_output')
        owner = self.owner(); sdk, _ = self.acquire(owner); owner.finish_cleanup()
        other = self.owner()
        with patch.object(other, 'verify_endpoints', side_effect=AssertionError('No foreign endpoint IO')):
            with self.assertRaises(reader.Refusal) as failure: other.fence(sdk)
        self.assertEqual(failure.exception.reason, 'invalid_output')
        with self.assertRaises(reader.Refusal) as failure: other.fence(object())
        self.assertEqual(failure.exception.reason, 'invalid_output')


    def test_library_manifest_preserves_sorted_empty_directory_and_zero_file(self):
        (self.sdk / 'lib/empty').mkdir(); (self.sdk / 'lib/zero.dart').write_bytes(b'')
        body = (self.sdk / 'lib/core.dart').read_bytes()
        expected = hashlib.sha256(b'ASG Dart SDK libraries v1\0'
                                  + b'Fcore.dart\0' + hashlib.sha256(body).digest()
                                  + b'Dempty\0'
                                  + b'Fzero.dart\0' + hashlib.sha256(b'').digest()).hexdigest()
        owner = self.owner(); _, sample = self.acquire(owner)
        self.assertEqual(sample['library_manifest_sha256'], expected)
        self.assertEqual((sample['library_files'], sample['library_bytes']), (2, len(body)))


    def test_copy_baselines_are_frozen_even_if_source_record_is_accidentally_recaptured(self):
        owner = self.owner(); sdk, _ = self.acquire(owner)
        file = self.fixture.f.copy / 'data.bin'; file.write_bytes(b'changed')
        # Simulate the forbidden replacement of a live observer's current record.
        owner.groups[0]['sets'][0][0][b'data.bin'] = reader.signature(file.stat())
        original_sdk_entries = dict(sdk._entries)
        with self.assertRaises(reader.Refusal) as failure: owner.fence(sdk)
        self.assertEqual(failure.exception.reason, 'input_changed')
        self.assertEqual(sdk._entries, original_sdk_entries)


    def test_confirmed_cleanup_closes_scope_before_any_future_sdk_io(self):
        owner = self.owner(); sdk, _ = self.acquire(owner); owner.finish_cleanup()
        with patch.object(os, 'open', side_effect=AssertionError('No closed-scope IO')):
            for action in (lambda: owner.fence(sdk), sdk.acquire_readonly,
                           lambda: owner.open(self.sdk / 'version', os.O_RDONLY),
                           lambda: diagnostics.SdkAcquisition(owner, str(self.sdk))):
                with self.assertRaises(reader.Refusal) as failure: action()
                self.assertEqual(failure.exception.reason, 'invalid_output')


    def sdk_wire(self):
        return dict(version=1, scope='imported-linked-dart-sdk-review-request',
                    diagnostics_profile=diagnostics.PROFILE,
                    comparison_request=comparison.canonical(self.fixture.data()),
                    comparison_receipt_sha256='c' * 64, sdk_root=str(self.sdk),
                    review_id='e' * 32, source_verified=False,
                    mutation_authorized=False, execution_authorized=False)

    def test_sdk_review_receipt_is_bound_bounded_and_emitted_after_cleanup(self):
        data = self.sdk_wire(); raw = reader.canonical(data); closed = []
        cls = diagnostics.acquisition_owner_class(comparison, reader)
        base_cleanup = cls.finish_cleanup
        def cleanup(owner):
            base_cleanup(owner); closed.append((not owner.fds, not owner.scans, owner._closed))
        with patch.object(cls, 'finish_cleanup', cleanup), patch.object(diagnostics, 'acquisition_owner_class', return_value=cls):
            value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual(closed, [(True, True, True)])
        self.assertEqual(value['status'], 'reviewed'); self.assertIsNone(value['reason'])
        self.assertEqual(value['request_sha256'], hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(value['review_id'], data['review_id'])
        self.assertEqual(value['comparison_receipt_sha256'], data['comparison_receipt_sha256'])
        self.assertEqual(json.loads(value['sdk_identity'])['root'], str(self.sdk))
        self.assertLessEqual(value['descriptor_peak'], 128)
        self.assertLessEqual(len(reader.canonical(value).encode()), 32768)
        self.assertFalse(value['source_verified']); self.assertFalse(value['project_verified'])
        self.assertFalse(value['mutation_authorized']); self.assertFalse(value['execution_authorized'])

    def test_sdk_review_protocol_refusal_clears_facts_and_late_stop_cannot_hide_cleanup(self):
        data = self.sdk_wire(); raw = reader.canonical(data)
        for cleanup_uncertain in (False, True):
            with self.subTest(cleanup_uncertain=cleanup_uncertain):
                cls = diagnostics.acquisition_owner_class(comparison, reader); base_cleanup = cls.finish_cleanup
                def cleanup(owner):
                    base_cleanup(owner); self.fixture.c._stop_requested = True
                    if cleanup_uncertain: raise reader.Refusal('cleanup_uncertain')
                try:
                    with patch.object(cls, 'finish_cleanup', cleanup), patch.object(diagnostics, 'acquisition_owner_class', return_value=cls):
                        value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
                finally: self.fixture.c._stop_requested = False
                self.assertEqual(value['status'], 'refused')
                self.assertEqual(value['reason'], 'cleanup_uncertain' if cleanup_uncertain else 'stopped')
                for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[key])

    def test_final_sdk_serialization_revokes_late_stop_and_deadline(self):
        raw = reader.canonical(self.sdk_wire())
        for late in ('stopped', 'deadline'):
            with self.subTest(late=late):
                cls = diagnostics.acquisition_owner_class(comparison, reader)
                original_cleanup = cls.finish_cleanup
                original_canonical = reader.canonical
                owners = []; calls = [0]; expired = [False]; now = time.monotonic()
                def cleanup(owner):
                    original_cleanup(owner); owners.append(owner)
                def encode(value):
                    result = original_canonical(value)
                    if isinstance(value, dict) and value.get('scope') == 'imported-linked-dart-sdk-review' and value.get('status') == 'reviewed':
                        calls[0] += 1
                        self.assertTrue(owners and owners[-1]._closed)
                        if calls[0] == 1:
                            if late == 'stopped': self.fixture.c._stop_requested = True
                            else: expired[0] = True
                    return result
                try:
                    with patch.object(cls, 'finish_cleanup', cleanup), patch.object(diagnostics, 'acquisition_owner_class', return_value=cls), patch.object(reader, 'canonical', encode), patch.object(time, 'monotonic', side_effect=lambda: now + (1000 if expired[0] else 0)):
                        value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
                finally: self.fixture.c._stop_requested = False
                self.assertGreaterEqual(calls[0], 1)
                self.assertEqual((value['status'], value['reason']), ('refused', late))
                for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[key])

    def test_final_utf8_size_work_is_inside_the_signal_fence(self):
        raw = reader.canonical(self.sdk_wire())
        value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        data, compared = diagnostics.sdk_review_request(raw, comparison, reader)
        canonical = reader.canonical
        candidate = self.fixture.c
        class LatePayload(str):
            def encode(self, *args, **kwargs):
                result = super().encode(*args, **kwargs)
                candidate._stop_requested = True
                return result
        def encode(item):
            result = canonical(item)
            return LatePayload(result) if item.get('status') == 'reviewed' else result
        try:
            with patch.object(reader, 'canonical', encode):
                result, payload = diagnostics._final_sdk_review(value, data, compared, value['request_sha256'], reader, candidate, time.monotonic() + 30)
        finally: candidate._stop_requested = False
        self.assertEqual((result['status'], result['reason']), ('refused', 'stopped'))
        self.assertEqual(json.loads(payload), result)
        self.assertIsNone(result['sdk_identity'])

    def test_cli_final_serialization_revokes_late_signals_and_preserves_cleanup(self):
        raw = reader.canonical(self.sdk_wire())
        baseline = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual(baseline['status'], 'reviewed')
        payload = self.fixture.f.base / 'serialization-request.json'; payload.write_text(raw)
        for late in ('stopped', 'deadline', 'cleanup_uncertain'):
            with self.subTest(late=late):
                value = dict(baseline); clock = [10.0]
                if late == 'cleanup_uncertain':
                    data, compared = diagnostics.sdk_review_request(raw, comparison, reader)
                    value = diagnostics.sdk_review_response(data, compared, baseline['request_sha256'], reader, reason=late)
                canonical = reader.canonical
                def encode(item):
                    result = canonical(item)
                    if isinstance(item, dict) and item.get('scope') == 'imported-linked-dart-sdk-review':
                        if late == 'deadline': clock[0] = 1000.0
                        else: self.fixture.c._stop_requested = True
                    return result
                output, errors = io.StringIO(), io.StringIO()
                modules = {'imported_linked_commit_edit_comparison': comparison, 'imported_linked_commit_copy_recheck': reader, 'prepare_self_candidate': self.fixture.c}
                try:
                    with patch.object(diagnostics, '_bundled', side_effect=lambda name: modules[name]), patch.object(diagnostics, 'review_sdk', return_value=value), patch.object(reader, 'canonical', encode), patch.object(time, 'monotonic', side_effect=lambda: clock[0]), patch('signal.signal'), patch.object(sys, 'stdout', output), patch.object(sys, 'stderr', errors):
                        code = diagnostics.main([str(payload)])
                finally: self.fixture.c._stop_requested = False
                observed = json.loads(output.getvalue())
                self.assertEqual(code, 2); self.assertEqual(errors.getvalue(), '')
                self.assertEqual((observed['status'], observed['reason']), ('refused', late))
                for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(observed[key])

    def test_sdk_review_revalidates_sdk_identity_before_returning_labels(self):
        raw = reader.canonical(self.sdk_wire()); original = diagnostics.SdkAcquisition.acquire_readonly
        def changed(sdk):
            value = original(sdk); value['root'] = str(self.sdk) + '-foreign'; return value
        with patch.object(diagnostics.SdkAcquisition, 'acquire_readonly', changed):
            value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual(value['status'], 'refused'); self.assertEqual(value['reason'], 'invalid_output')
        self.assertIsNone(value['sdk_identity']); self.assertIsNone(value['descriptor_peak'])

    def test_sdk_review_requests_reject_framing_unknown_types_and_overlap_before_io(self):
        data = self.sdk_wire(); raw = reader.canonical(data)
        self.assertEqual(diagnostics.sdk_review_request(raw, comparison, reader)[0], data)
        variants = [reader.canonical({**data, **change}) for change in
                    ({'version': True}, {'extra': 1}, {'execution_authorized': True},
                     {'review_id': '0' * 32}, {'comparison_receipt_sha256': 'bad'},
                     {'diagnostics_profile': 'legacy'}, {'sdk_root': self.fixture.data()['metadata_root']})]
        variants += [raw + '\n', raw.replace('{', '{"version":1,', 1),
                     reader.canonical(dict(reversed(list(data.items())))), ' ' * 65537]
        with patch.object(os, 'open', side_effect=AssertionError('No malformed-request IO')):
            for invalid in variants:
                with self.subTest(length=len(invalid)):
                    with self.assertRaises((ValueError, TypeError)): diagnostics.sdk_review_request(invalid, comparison, reader)

    def test_invalid_sdk_transport_interface_finishes_once_before_owner_or_payload_acquisition(self):
        import types
        raw = reader.canonical(self.sdk_wire())
        for missing in ('bind', 'adopt', 'finish'):
            for noncallable in (False, True):
                with self.subTest(method=missing, noncallable=noncallable):
                    finished = []
                    fields = dict(bind=lambda *a: None, adopt=lambda *a: None,
                                  finish=lambda owner: finished.append(owner))
                    if noncallable: fields[missing] = object()
                    else: del fields[missing]
                    transport = types.SimpleNamespace(**fields)
                    with patch.object(diagnostics, 'acquisition_owner_class',
                            side_effect=AssertionError('No acquisition before transport interface')) as acquire:
                        with self.assertRaises(ValueError):
                            diagnostics.review_sdk(raw, self.fixture.c, comparison, reader, _transport=transport)
                        acquire.assert_not_called()
                    self.assertEqual(finished, [] if missing == 'finish' else [None])

    def test_sdk_transport_fallible_interface_drains_known_finalizer_and_preserves_stop(self):
        raw = reader.canonical(self.sdk_wire())
        for failure in (RuntimeError('interface unavailable'), KeyboardInterrupt()):
            with self.subTest(failure=type(failure).__name__):
                finished = []
                class Transport:
                    def finish(self, owner): finished.append(owner)
                    @property
                    def bind(self): raise failure
                    def adopt(self, owner): raise AssertionError('No adoption')
                with patch.object(diagnostics, 'acquisition_owner_class',
                        side_effect=AssertionError('No acquisition after interface failure')) as acquire:
                    with self.assertRaises(KeyboardInterrupt if isinstance(failure, KeyboardInterrupt) else ValueError):
                        diagnostics.review_sdk(raw, self.fixture.c, comparison, reader, _transport=Transport())
                    acquire.assert_not_called()
                self.assertEqual(finished, [None])

    def test_sdk_transport_unknown_unused_finish_never_retries_or_returns_sdk_facts(self):
        finished = []
        class Transport:
            bind = None
            def adopt(self, owner): raise AssertionError('No adoption')
            def finish(self, owner):
                finished.append(owner)
                raise OSError('Deliberately lost unused finish acknowledgement')
        with patch.object(diagnostics, 'acquisition_owner_class',
                side_effect=AssertionError('No acquisition after unknown retirement')) as acquire:
            with self.assertRaisesRegex(OSError, 'lost unused finish acknowledgement'):
                diagnostics.review_sdk(reader.canonical(self.sdk_wire()), self.fixture.c,
                                       comparison, reader, _transport=Transport())
            acquire.assert_not_called()
        self.assertEqual(finished, [None])

    def test_sdk_close_unknown_return_preserves_same_inode_replacement_and_never_retries(self):
        for replace in (False, True):
            with self.subTest(replace=replace):
                owner = self.owner()
                target = self.sdk / 'version'
                fd = owner.open(target, os.O_RDONLY | os.O_NOFOLLOW)
                close_, open_, fstat_ = os.close, os.open, os.fstat
                identity = reader.signature(fstat_(fd))[:2]
                calls, replacement = [], []
                self.expected_uncertain.add(id(owner))
                def close_once(value):
                    calls.append(value)
                    if value == fd and len(calls) == 1:
                        if replace:
                            close_(value)
                            reopened = open_(target, os.O_RDONLY | os.O_NOFOLLOW)
                            replacement.append(reopened)
                            self.assertEqual(reopened, fd)
                            self.assertEqual(reader.signature(fstat_(reopened))[:2], identity)
                            return
                        raise OSError('Close acknowledgement unavailable before effect')
                    return close_(value)
                try:
                    error = None
                    with patch.object(os, 'close', close_once):
                        try: owner.close(fd)
                        except reader.Refusal as refused: error = refused
                    self.assertEqual(calls, [fd], 'Never retry an ambiguous original lifetime')
                    self.assertIsInstance(error, reader.Refusal)
                    self.assertEqual(error.reason, 'cleanup_uncertain')
                    self.assertEqual(reader.signature(fstat_(fd))[:2], identity)
                    self.assertTrue(owner.uncertain)
                    with patch.object(os, 'fstat', side_effect=AssertionError('No retry identity resampling')),                          patch.object(os, 'close', side_effect=AssertionError('No second native close')):
                        with self.assertRaises(reader.Refusal): owner.close(fd)
                    with self.assertRaises(reader.Refusal): owner.finish_cleanup()
                    self.assertEqual(set(owner.fds), {fd}, 'Drain independently known acquisitions')
                finally:
                    # Explicit fixture cleanup of the original/replacement that
                    # this test itself opened; module uncertainty is not cleared.
                    try: fstat_(fd)
                    except OSError: pass
                    else: close_(fd)
                    owner.fds.pop(fd, None)

    def test_sdk_close_swallowed_identity_reentry_revokes_before_native_close(self):
        owner = self.owner()
        fd = owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW)
        fstat_, close_ = os.fstat, os.close
        fired = []
        self.expected_uncertain.add(id(owner))
        def observing(value):
            if value == fd and not fired:
                fired.append(True)
                with self.assertRaises(reader.Refusal): owner.close(fd)
            return fstat_(value)
        try:
            with patch.object(os, 'fstat', observing), patch.object(os, 'close', wraps=close_) as closed:
                with self.assertRaises(reader.Refusal): owner.close(fd)
                closed.assert_not_called()
            self.assertEqual(fired, [True])
            self.assertTrue(owner.uncertain)
            with self.assertRaises(reader.Refusal): owner.finish_cleanup()
            self.assertEqual(set(owner.fds), {fd})
            fstat_(fd) # Still the fixture's live descriptor, never reclosed.
        finally:
            close_(fd)
            owner.fds.pop(fd, None)

    def test_sdk_acknowledged_close_allows_fresh_positive_descriptor_reuse(self):
        owner = self.owner()
        first = owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW)
        owner.close(first)
        self.assertNotIn(first, owner.fds)
        second = owner.open(self.sdk / 'version', os.O_RDONLY | os.O_NOFOLLOW)
        self.assertEqual(second, first) # New native return, not restored history.
        owner.close(second)
        self.assertFalse(owner.uncertain)
        owner.finish_cleanup()
        self.assertFalse(owner.fds)

    def test_sdk_review_unsupported_host_retains_bounded_full_refusal_without_io(self):
        raw = reader.canonical(self.sdk_wire())
        with patch.object(diagnostics.sys, 'platform', 'linux'), patch.object(os, 'open', side_effect=AssertionError('No unsupported-host IO')):
            value = diagnostics.review_sdk(raw, self.fixture.c, comparison, reader)
        self.assertEqual((value['status'], value['reason']), ('refused', 'unsupported_host'))
        self.assertIsNone(value['sdk_identity']); self.assertIsNone(value['read_bytes'])
        self.assertEqual(value['sdk_root'], str(self.sdk))


class SdkWirePureTests(unittest.TestCase):
    def setUp(self):
        self.fixture = owned_comparison_fixture.ComparisonTests(); self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        self.compared = self.fixture.data()
        self.data = dict(version=1, scope='imported-linked-dart-sdk-review-request',
                         diagnostics_profile=diagnostics.PROFILE,
                         comparison_request=comparison.canonical(self.compared),
                         comparison_receipt_sha256='c' * 64,
                         sdk_root=str(self.fixture.f.base / 'unopened-sdk'), review_id='e' * 32,
                         source_verified=False, mutation_authorized=False, execution_authorized=False)

    def test_sdk_result_envelope_limit_includes_binding_and_newline(self):
        data = {**self.data, 'sdk_root':'/private/tmp/sdk-é-😀'}
        raw = reader.canonical(data)
        self.assertGreater(len(raw.encode('utf-8')), len(raw))
        diagnostics.sdk_review_request(raw, comparison, reader)
        digest = hashlib.sha256(raw.encode()).hexdigest()
        value = diagnostics.sdk_review_response(data, self.compared, digest, reader, reason='unavailable')
        payload = reader.canonical(value)
        snapshot = (diagnostics, comparison, reader, self.fixture.c, raw)
        class Producer:
            def verify_input_entries(self): pass
        producer = Producer()
        arguments = (producer, snapshot, payload, 'a' * 32, 'b' * 64, 'c' * 64)
        with patch.object(os, 'open', side_effect=AssertionError('No frame acquisition')), \
             patch.object(os, 'read', side_effect=AssertionError('No frame body read')):
            frame = diagnostics._captured_sdk_result_frame(*arguments)
            size = len(frame.encode('utf-8'))
            self.assertGreater(size, len(payload.encode('utf-8')) + 1)
            self.assertTrue(frame.endswith('\n'))
            with patch.object(diagnostics, 'RECEIPT_LIMIT', size):
                self.assertEqual(diagnostics._captured_sdk_result_frame(*arguments), frame)
            with patch.object(diagnostics, 'RECEIPT_LIMIT', size - 1):
                with self.assertRaises(reader.Refusal) as failure:
                    diagnostics._captured_sdk_result_frame(*arguments)
            self.assertEqual(failure.exception.reason, 'output_limit')
            changed = reader.canonical({**value, 'request_sha256':'d' * 64})
            with self.assertRaises(ValueError):
                diagnostics._captured_sdk_result_frame(producer, snapshot, changed, *arguments[-3:])

    def test_canonical_request_is_supplied_data_only_on_every_platform(self):
        raw = reader.canonical(self.data)
        with patch.object(os, 'open', side_effect=AssertionError('No request IO')), patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            data, compared = diagnostics.sdk_review_request(raw, comparison, reader)
        self.assertEqual(data, self.data); self.assertEqual(compared, self.compared)
        digest = hashlib.sha256(raw.encode()).hexdigest()
        refusal = diagnostics.sdk_review_response(data, compared, digest, reader, reason='cleanup_uncertain')
        self.assertEqual(refusal['request_sha256'], digest)
        self.assertEqual(refusal['comparison_request_sha256'], hashlib.sha256(data['comparison_request'].encode()).hexdigest())
        self.assertEqual((refusal['metadata_root'], refusal['common_root']), (compared['metadata_root'], compared['common_root']))
        self.assertTrue(all(refusal[key] is None for key in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes')))
        self.assertFalse(refusal['execution_authorized']); self.assertLessEqual(len(reader.canonical(refusal).encode()), 32768)

    def test_malformed_and_relabelled_wire_refuse_without_acquisition(self):
        raw = reader.canonical(self.data)
        variants = [raw + '\n', raw.replace('{', '{"review_id":"' + 'f' * 32 + '",', 1),
                    reader.canonical(dict(reversed(list(self.data.items())))), 'x' * 65537]
        variants += [reader.canonical({**self.data, **change}) for change in
                     ({'version': True}, {'extra': 1}, {'review_id': '0' * 32},
                      {'execution_authorized': True}, {'scope': 'imported-dart-sdk-review-request'},
                      {'diagnostics_profile': 'legacy'}, {'comparison_receipt_sha256': 'bad'},
                      {'sdk_root': str(self.fixture.f.base / 'service.xpc/sdk')})]
        with patch.object(os, 'open', side_effect=AssertionError('No invalid request IO')):
            for raw in variants:
                with self.subTest(length=len(raw)):
                    with self.assertRaises((ValueError, TypeError)): diagnostics.sdk_review_request(raw, comparison, reader)

    def test_every_sdk_overlap_direction_refuses_before_any_effect(self):
        protected = [self.compared[key] for key in ('root', 'metadata_root', 'common_root',
                     'original_destination', 'original_copy', 'proposed_destination', 'proposed_copy', 'python')]
        protected.append(os.path.dirname(self.compared['python']))
        with patch.object(os, 'open', side_effect=AssertionError('No overlap IO')):
            for root in protected:
                for value in (root, root + '/nested'):
                    with self.subTest(root=value):
                        with self.assertRaises(ValueError): diagnostics.sdk_review_request(reader.canonical({**self.data, 'sdk_root': value}), comparison, reader)


    def diagnostic_wire(self, empty=False):
        compared = dict(self.compared)
        text = (self.fixture.copy / compared['path']).read_bytes().decode('utf-8')
        if empty:
            text = ''; compared['after_byte_length'] = 0
            compared['after_sha256'] = hashlib.sha256(b'').hexdigest()
            compared['after_git_blob'] = hashlib.sha1(b'blob 0\0').hexdigest()
            compared['proposed_bytes'] = compared['original_bytes'] - compared['before_byte_length']
        reviewed = {**self.data, 'comparison_request': comparison.canonical(compared)}
        sdk = dict(root=reviewed['sdk_root'], version='3.10.0', runtime_sha256='a' * 64,
                   analyzer_sha256='b' * 64, library_manifest_sha256='c' * 64,
                   library_files=1, library_bytes=0)
        data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
                    diagnostics_profile=diagnostics.PROFILE,
                    sdk_review_request=reader.canonical(reviewed), sdk_review_receipt_sha256='d' * 64,
                    sdk_identity=reader.canonical(sdk), replacement=text, run_id='f' * 32,
                    source_verified=False, project_verified=False, mutation_authorized=False, execution_authorized=False)
        return data

    def test_captured_precheck_refuses_legacy_request_without_io_or_sdk_grant(self):
        raw = reader.canonical(self.diagnostic_wire())
        with patch.object(os, 'open', side_effect=AssertionError('No precheck IO')), patch.object(subprocess, 'Popen', side_effect=AssertionError('No precheck child')):
            with self.assertRaisesRegex(ValueError, 'snapshot_diagnostic_scope'):
                diagnostics._precheck_captured_request(raw, hashlib.sha256(raw.encode()).hexdigest(),
                    self.fixture.c, comparison, reader, lambda: None)

    def test_diagnostic_wire_preserves_zero_and_bom_bytes_but_never_dispatches(self):
        for empty in (False, True):
            with self.subTest(empty=empty):
                data = self.diagnostic_wire(empty); raw = reader.canonical(data)
                with patch.object(os, 'open', side_effect=AssertionError('No diagnostic IO')), patch.object(subprocess, 'Popen', side_effect=AssertionError('No analyzer')):
                    parsed, reviewed, compared, _ = diagnostics.diagnostics_request(raw, comparison, reader)
                    value = diagnostics.refuse_unadmitted_diagnostics(raw, comparison, reader)
                self.assertEqual(parsed['replacement'].encode(), data['replacement'].encode())
                self.assertEqual(compared['after_sha256'], hashlib.sha256(data['replacement'].encode()).hexdigest())
                self.assertEqual((value['status'], value['reason']), ('unavailable', 'unavailable'))
                self.assertEqual(value['diagnostics'], []); self.assertIsNone(value['protocol_version'])
                self.assertFalse(value['execution_authorized']); self.assertLessEqual(len(reader.canonical(value).encode()), 32768)
                if not empty: self.assertTrue(data['replacement'].startswith('\ufeff'))

    def test_diagnostic_wire_rejects_tampered_nested_sdk_text_flags_and_frames(self):
        data = self.diagnostic_wire(); raw = reader.canonical(data)
        sdk = json.loads(data['sdk_identity'])
        variants = [reader.canonical({**data, **change}) for change in
                    ({'extra': 1}, {'version': True}, {'replacement': 'changed'},
                     {'project_verified': True}, {'run_id': '0' * 32},
                     {'sdk_review_receipt_sha256': 'bad'}, {'sdk_review_request': data['sdk_review_request'] + '\n'},
                     {'sdk_identity': reader.canonical({**sdk, 'root': sdk['root'] + '-foreign'})},
                     {'sdk_identity': reader.canonical({**sdk, 'runtime_sha256': 'bad'})},
                     {'sdk_identity': json.dumps(sdk, indent=2)})]
        variants += [raw + '\n', raw.replace('{', '{"version":1,', 1),
                     reader.canonical(dict(reversed(list(data.items())))), ' ' * 65537]
        with patch.object(os, 'open', side_effect=AssertionError('No malformed diagnostic IO')):
            for invalid in variants:
                with self.subTest(length=len(invalid)):
                    with self.assertRaises((ValueError, TypeError)): diagnostics.diagnostics_request(invalid, comparison, reader)


    def support_wire(self):
        data = self.diagnostic_wire()
        manifest = dict(version=1, selected_path=self.compared['path'],
                        selected_byte_length=len(data['replacement'].encode()),
                        files=[dict(path='lib/helper.dart', byte_length=12, sha256='a' * 64)])
        data['version'] = 2
        data['diagnostics_profile'] = diagnostics.SUPPORT_PROFILE
        return {**{key: data[key] for key in list(data)[:8]},
                'support_manifest': reader.canonical(manifest),
                **{key: data[key] for key in list(data)[8:]}}

    def test_support_wire_unsupported_owner_refuses_before_acquisition_on_other_platforms(self):
        raw = reader.canonical(self.support_wire())
        _, _, compared, _ = diagnostics.diagnostics_request(raw, comparison, reader)
        for platform in ('linux', 'win32'):
            with self.subTest(platform=platform), \
                 patch.object(diagnostics.sys, 'platform', platform), \
                 patch.object(os, 'open', side_effect=AssertionError('No unsupported owner acquisition')), \
                 patch.object(subprocess, 'Popen', side_effect=AssertionError('No unsupported owner launch')):
                with self.assertRaises(reader.Refusal) as refused:
                    diagnostics.acquisition_owner_class(comparison, reader)(compared, self.fixture.c)
                self.assertEqual(refused.exception.reason, 'unsupported_host')

    @unittest.skipUnless(sys.platform == 'darwin', 'Actual linked owner acquisition requires macOS')
    def test_support_wire_has_actual_matching_readonly_owner_before_original_launch(self):
        raw = reader.canonical(self.support_wire())
        data, _, compared, _ = diagnostics.diagnostics_request(raw, comparison, reader)
        owner = diagnostics.acquisition_owner_class(comparison, reader)(compared, self.fixture.c)
        try:
            owner.acquire_copies_readonly()
            self.assertTrue(owner._copies_matching)
            owner._validate_sdk_request(data['sdk_review_request'], self.fixture.c, comparison, reader)
            self.assertIsNone(owner._bootstrap_grant)
            self.assertIsNone(owner._workspace_manager)
        finally:
            owner.finish_cleanup()
        self.assertFalse(owner.fds)

    def test_support_wire_refuses_execution_without_io_and_binds_its_profile(self):
        data = self.support_wire()
        raw = reader.canonical(data)
        with patch.object(os, 'open', side_effect=AssertionError('No support request IO')), \
             patch.object(subprocess, 'Popen', side_effect=AssertionError('No child')):
            parsed, _, _, _ = diagnostics.diagnostics_request(raw, comparison, reader)
            refusal = diagnostics.refuse_unadmitted_diagnostics(raw, comparison, reader)
        self.assertEqual(parsed, data)
        self.assertEqual(refusal['diagnostics_profile'], diagnostics.SUPPORT_PROFILE)
        self.assertEqual(refusal['request_sha256'], hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual((refusal['status'], refusal['reason']), ('unavailable', 'unavailable'))
        self.assertFalse(refusal['execution_authorized'])
        self.assertEqual(refusal['diagnostics'], [])

    def test_support_wire_rejects_path_aliases_limits_and_profile_downgrades(self):
        data = self.support_wire()
        manifest = json.loads(data['support_manifest'])
        row = manifest['files'][0]
        changes = [dict(files=[]), dict(selected_path='lib/other.dart'),
                   dict(selected_byte_length=True),
                   *[dict(files=[{**row, **change}]) for change in
                     (dict(path='../outside.dart'), dict(path=manifest['selected_path']),
                      dict(byte_length=32769), dict(sha256='A' * 64))],
                   dict(files=[row, {**row, 'path':'lib/HELPER.dart'}])]
        variants = [{**data, 'support_manifest':reader.canonical({**manifest, **change})}
                    for change in changes]
        variants += [{**data, 'diagnostics_profile':diagnostics.PROFILE},
                     {**data, 'version':1},
                     {**data, 'support_manifest':data['support_manifest'] + '\n'}]
        with patch.object(os, 'open', side_effect=AssertionError('No malformed support IO')):
            for value in variants:
                with self.subTest(value=value):
                    with self.assertRaises((ValueError, TypeError)):
                        diagnostics.diagnostics_request(reader.canonical(value), comparison, reader)


class FixedTransportTests(unittest.TestCase):
    def setUp(self):
        self.fixture = owned_comparison_fixture.ComparisonTests(); self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        tools = self.fixture.f.base / 'fixed-tools'; tools.mkdir(mode=0o700)
        source = Path(diagnostics.__file__).parent
        for name in ('imported_linked_dart_diagnostics', 'imported_linked_commit_edit_comparison',
                     'imported_linked_commit_copy_recheck', 'prepare_self_candidate'):
            shutil.copyfile(source / (name + '.py'), tools / (name + '.py'))
        self.tool = tools / 'imported_linked_dart_diagnostics.py'
        proxy = type('Owned', (), {'fixture': self.fixture})()
        self.sdk = SdkAcquisitionTests.make_sdk(proxy, 'sdk')
        self.payload = self.fixture.f.base / 'fixed-request.json'

    def run_helper(self, data):
        self.payload.write_text(reader.canonical(data)); self.payload.chmod(0o600)
        return subprocess.run([sys.executable, '-I', '-S', '-B', str(self.tool), str(self.payload)],
                              capture_output=True, text=True, timeout=30)

    def test_fixed_readonly_sdk_transport_does_not_execute_synthetic_sdk(self):
        data = dict(version=1, scope='imported-linked-dart-sdk-review-request', diagnostics_profile=diagnostics.PROFILE,
                    comparison_request=comparison.canonical(self.fixture.data()), comparison_receipt_sha256='c' * 64,
                    sdk_root=str(self.sdk), review_id='e' * 32, source_verified=False,
                    mutation_authorized=False, execution_authorized=False)
        before = {p: p.read_bytes() for root in (self.sdk, self.fixture.f.copy, self.fixture.copy)
                  for p in root.rglob('*') if p.is_file()}
        result = self.run_helper(data); value = json.loads(result.stdout)
        if sys.platform == 'darwin':
            self.assertEqual(result.returncode, 0, result.stderr); self.assertEqual(value['status'], 'reviewed')
            self.assertEqual(json.loads(value['sdk_identity'])['runtime_sha256'], hashlib.sha256(b'owned synthetic runtime').hexdigest())
        else:
            self.assertEqual(result.returncode, 2); self.assertEqual(value['reason'], 'unsupported_host')
            self.assertIsNone(value['sdk_identity'])
        self.assertFalse(value['execution_authorized'])
        self.assertEqual(before, {p: p.read_bytes() for p in before})

    def test_fixed_diagnostic_transport_refuses_without_sdk_reads(self):
        proxy = SdkWirePureTests(); proxy.fixture = self.fixture
        proxy.compared = self.fixture.data()
        proxy.data = dict(version=1, scope='imported-linked-dart-sdk-review-request', diagnostics_profile=diagnostics.PROFILE,
                          comparison_request=comparison.canonical(proxy.compared), comparison_receipt_sha256='c' * 64,
                          sdk_root=str(self.fixture.f.base / 'does-not-exist'), review_id='e' * 32,
                          source_verified=False, mutation_authorized=False, execution_authorized=False)
        result = self.run_helper(proxy.diagnostic_wire())
        self.assertEqual(result.returncode, 2, result.stderr); value = json.loads(result.stdout)
        self.assertEqual((value['status'], value['reason']), ('unavailable', 'unavailable'))
        self.assertIsNone(value['protocol_version']); self.assertEqual(value['diagnostics'], [])
        self.assertFalse(value['execution_authorized'])

    def test_request_link_and_malformed_frame_have_no_partial_receipt(self):
        self.payload.write_text('{}'); alias = self.payload.with_name('request-alias'); alias.symlink_to(self.payload)
        for path in (self.payload, alias):
            result = subprocess.run([sys.executable, '-I', '-S', '-B', str(self.tool), str(path)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 2); self.assertEqual(result.stdout, '')
            self.assertEqual(result.stderr, 'Linked SDK review unavailable.\n')


@unittest.skipUnless(sys.platform == 'darwin', 'Mac held-path identity')
class SdkStagingTests(unittest.TestCase):
    setUp = SdkAcquisitionTests.setUp
    make_sdk = SdkAcquisitionTests.make_sdk
    owner = SdkAcquisitionTests.owner
    acquire = SdkAcquisitionTests.acquire

    def preparation(self):
        owner = self.owner()
        sdk, sample = self.acquire(owner)
        parent = self.fixture.f.base / 'owned-job-scratch'
        parent.mkdir(mode=0o700)
        held = owner.directory(str(parent))
        grant = diagnostics.OwnedJobScratchGrant(owner, held_fd=held, path=str(parent),
                    expected_identity=reader.signature(os.fstat(held))[:2])
        expected = diagnostics._sdk_identity_json(sample, str(self.sdk), reader)
        return owner, sdk, grant, expected, parent

    def tearDown(self):
        # Fixture harness owns its entire private tree, unlike the production
        # cleanup API. Restore test-created sealed directories for harness removal.
        for path in self.fixture.f.base.rglob('*'):
            if path.is_dir() and not path.is_symlink(): path.chmod(0o700)

    def test_exact_subset_empty_directories_seal_and_terminal_cleanup(self):
        (self.sdk / 'lib/empty').mkdir()
        (self.sdk / 'lib/zero.dart').write_bytes(b'')
        (self.sdk / 'bin/ignored').write_bytes(b'not copied')
        owner, sdk, grant, expected, parent = self.preparation()
        original_roots = tuple(owner.roots)
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual(tuple(owner.roots), original_roots)
        path = Path(clone.root)
        self.assertEqual((path / 'lib/core.dart').read_bytes(), b'library core;\n')
        self.assertTrue((path / 'lib/empty').is_dir())
        self.assertEqual((path / 'lib/zero.dart').read_bytes(), b'')
        self.assertFalse((path / 'bin/ignored').exists())
        for item in (path, *path.rglob('*')):
            self.assertEqual(item.stat().st_mode & 0o777,
                0o500 if item.is_dir() or item.name == 'dartaotruntime' else 0o400)
        owner.fence(sdk, clone)
        self.assertEqual(owner.sdk_budget.write_bytes, sum(p.stat().st_size for p in path.rglob('*') if p.is_file()))
        grant.cleanup()
        self.assertEqual(list(parent.iterdir()), [])
        after = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        self.assertEqual(after, before)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        with self.assertRaisesRegex(reader.Refusal, 'invalid_output'): owner.check()

    def test_expected_identity_and_foreign_child_refuse_before_mkdir(self):
        owner, sdk, grant, expected, parent = self.preparation()
        with patch.object(os, 'mkdir', side_effect=AssertionError('No mkdir before reviewed identity')):
            with self.assertRaises(reader.Refusal): diagnostics.stage_sdk(grant, sdk, expected + ' ')
        (parent / 'asg-private-sdk').mkdir()
        with self.assertRaises(reader.Refusal): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertTrue((parent / 'asg-private-sdk').is_dir())

    def test_parent_role_rejects_protected_private_root_and_bad_fd(self):
        owner, sdk, grant, expected, parent = self.preparation()
        with self.assertRaises(reader.Refusal):
            diagnostics.OwnedJobScratchGrant(owner, held_fd=grant.fd, path=str(parent), expected_identity=(0, 0))
        held = owner.directory(str(self.sdk))
        with self.assertRaises(reader.Refusal):
            diagnostics.OwnedJobScratchGrant(owner, held_fd=held, path=str(self.sdk),
                expected_identity=reader.signature(os.fstat(held))[:2])
        with self.assertRaises(ValueError): diagnostics.stage_sdk(str(parent), sdk, expected)

    def test_whole_write_capacity_before_mkdir_and_cumulative_counter(self):
        owner, sdk, grant, expected, parent = self.preparation()
        total = sum(sig[4] for sig in sdk._entries.values() if stat.S_ISREG(sig[2]))
        with patch.object(diagnostics, 'SDK_WRITE_BYTES', total - 1), \
             patch.object(os, 'mkdir', side_effect=AssertionError('No over-budget mkdir')):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'output_limit')
        owner.sdk_budget.write_bytes = 1
        with patch.object(diagnostics, 'SDK_WRITE_BYTES', total):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'output_limit')
        self.assertEqual(owner.sdk_budget.write_bytes, 1)
        self.assertEqual(list(parent.iterdir()), [])

    def test_partial_writes_are_counted_once(self):
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        with patch.object(os, 'write', side_effect=lambda fd, body: write(fd, body[:3])):
            clone = diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual((Path(clone.root) / 'lib/core.dart').read_bytes(), b'library core;\n')
        grant.cleanup()

    def test_zero_write_and_write_failure_preserve_inputs_allow_owned_cleanup(self):
        for failure in (0, OSError('write failed')):
            with self.subTest(failure=failure):
                # Independent owned fixture per preparation; rename job parent.
                owner, sdk, grant, expected, parent = self.preparation()
                kwargs = {'return_value': failure} if failure == 0 else {'side_effect': failure}
                with patch.object(os, 'write', **kwargs):
                    with self.assertRaises((reader.Refusal, OSError)):
                        diagnostics.stage_sdk(grant, sdk, expected)
                self.assertEqual((self.sdk / 'lib/core.dart').read_bytes(), b'library core;\n')
                grant.cleanup()
                parent.rmdir()

    def test_stop_cleanup_never_reopens_source_and_closes_entire_owner(self):
        owner, sdk, grant, expected, parent = self.preparation()
        diagnostics.stage_sdk(grant, sdk, expected)
        self.fixture.c._stop_requested = True
        try:
            with patch.object(owner, 'open', side_effect=AssertionError('No normal/input open after Stop')), \
                 patch.object(owner, 'dup', side_effect=AssertionError('No normal/input dup after Stop')):
                grant.cleanup()
        finally: self.fixture.c._stop_requested = False
        self.assertEqual(list(parent.iterdir()), [])
        self.assertFalse(owner.fds)

    def test_foreign_output_is_preserved_and_uncertainty_beats_stop(self):
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        path = Path(clone.root)
        path.chmod(0o700)
        (path / 'foreign').write_bytes(b'keep')
        self.fixture.c._stop_requested = True
        self.expected_uncertain.add(id(owner))
        try:
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual((path / 'foreign').read_bytes(), b'keep')
        self.assertTrue((path / 'version').exists())

    def test_cross_copy_and_original_mutations_during_clone_fences_refuse(self):
        owner, sdk, grant, expected, parent = self.preparation()
        acquire = diagnostics._StagedSdkAcquisition.acquire_readonly
        def changed(clone):
            value = acquire(clone)
            (self.sdk / 'lib/core.dart').write_bytes(b'changed')
            return value
        with patch.object(diagnostics._StagedSdkAcquisition, 'acquire_readonly', changed):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'input_changed')
        grant.cleanup()

    def test_unknown_mkdir_and_post_open_identity_failure_latch_preserve(self):
        owner, sdk, grant, expected, parent = self.preparation()
        mkdir = os.mkdir
        def unknown(name, *args, **kwargs):
            mkdir(name, *args, **kwargs)
            raise OSError('unknown completion')
        with patch.object(os, 'mkdir', side_effect=unknown):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal): grant.cleanup()
        self.assertTrue((parent / 'asg-private-sdk').is_dir())


    def test_source_descriptor_closed_when_output_parent_acquisition_fails(self):
        owner, sdk, grant, expected, parent = self.preparation()
        source_open, output_open = sdk._open, grant._output_open
        acquired = []
        def source(path, *args, **kwargs):
            fd = source_open(path, *args, **kwargs)
            acquired.append(fd)
            return fd
        def output(*args, **kwargs):
            if acquired: raise OSError('owned parent acquisition failed')
            return output_open(*args, **kwargs)
        with patch.object(sdk, '_open', source), patch.object(grant, '_output_open', output):
            with self.assertRaises(OSError): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertTrue(acquired)
        self.assertTrue(all(fd not in owner.fds for fd in acquired))
        grant.cleanup()

    def test_parent_retarget_or_new_foreign_entry_preserves_everything(self):
        for change in ('entry', 'rename'):
            with self.subTest(change=change):
                owner, sdk, grant, expected, parent = self.preparation()
                clone = diagnostics.stage_sdk(grant, sdk, expected)
                if change == 'entry':
                    (parent / 'foreign').write_bytes(b'keep')
                    retained = parent
                else:
                    retained = parent.with_name('moved-owned-job')
                    parent.rename(retained)
                    parent.mkdir(mode=0o700)
                    (parent / 'foreign').write_bytes(b'keep')
                self.expected_uncertain.add(id(owner))
                with self.assertRaises(reader.Refusal) as error: grant.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue((retained / 'asg-private-sdk/version').exists())
                self.assertTrue((parent / 'foreign').exists())
                # Independent fixture names for next iteration; harness owns both.
                for container in {parent, retained}:
                    for item in container.rglob('*'):
                        if item.is_dir(): item.chmod(0o700)
                    shutil.rmtree(container)

    def test_late_foreign_directory_never_chmodded_or_removed(self):
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        root = Path(clone.root)
        chmod = os.fchmod
        fired = []
        def replace(fd, mode):
            chmod(fd, mode)
            if not fired:
                fired.append(True)
                (root / 'lib').rename(root / 'held-original-lib')
                (root / 'lib').mkdir(mode=0o755)
                (root / 'lib').chmod(0o755)
                (root / 'lib/foreign').write_bytes(b'keep')
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'fchmod', replace):
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual((root / 'lib').stat().st_mode & 0o777, 0o755)
        self.assertEqual((root / 'lib/foreign').read_bytes(), b'keep')
        self.assertTrue((root / 'held-original-lib/core.dart').exists())

    def test_stop_and_deadline_during_partial_write_cleanup_without_input_io(self):
        for signal in ('stop', 'deadline'):
            with self.subTest(signal=signal):
                owner, sdk, grant, expected, parent = self.preparation()
                write = os.write
                def interrupted(fd, body):
                    count = write(fd, body[:1])
                    if signal == 'stop': self.fixture.c._stop_requested = True
                    else: owner.deadline = 0
                    return count
                try:
                    with patch.object(os, 'write', interrupted):
                        with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
                    self.assertEqual(error.exception.reason, 'stopped' if signal == 'stop' else 'deadline')
                    self.assertEqual(owner.sdk_budget.write_bytes, 1)
                    with patch.object(owner, 'open', side_effect=AssertionError('No input open')):
                        grant.cleanup()
                finally: self.fixture.c._stop_requested = False
                self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])
                parent.rmdir()

    def test_unknown_acquired_fd_identity_is_quarantined_and_preserves_partial(self):
        owner, sdk, grant, expected, parent = self.preparation()
        open_, fstat = os.open, os.fstat
        target = []
        def opened(name, flags, *args, **kwargs):
            fd = open_(name, flags, *args, **kwargs)
            if flags & os.O_CREAT: target.append(fd)
            return fd
        def failed(fd):
            if target and fd == target[-1] and owner.fds.get(fd, 'absent') is None:
                raise OSError('identity unavailable after acquisition')
            return fstat(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', opened), patch.object(os, 'fstat', failed):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertTrue(target)
        self.fixture.c._stop_requested = True
        try:
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual(len(target), 1)
        self.assertEqual(owner.fds, {target[0]: None})
        self.assertIn(target[0], owner._sdk_close_attempted)
        self.assertTrue((parent / 'asg-private-sdk').exists())
        # Harness teardown only; the unresolved component ledger stays retained.
        self.addCleanup(os.close, target[0])

    def test_uncertain_close_attempts_all_and_dominates_stop(self):
        owner, sdk, grant, expected, parent = self.preparation()
        diagnostics.stage_sdk(grant, sdk, expected)
        close = os.close
        chosen = next(iter(owner.fds))
        failed = []
        def uncertain(fd):
            if fd == chosen and not failed:
                failed.append(fd)
                close(fd)
                raise OSError('uncertain close, eventually EBADF')
            return close(fd)
        self.expected_uncertain.add(id(owner))
        self.fixture.c._stop_requested = True
        try:
            with patch.object(os, 'close', uncertain):
                with self.assertRaises(reader.Refusal) as error: grant.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertTrue(failed)
        self.assertEqual(set(owner.fds), {chosen})
        self.assertIn(chosen, owner._sdk_close_attempted)
        self.assertFalse(owner.scans)
        with patch.object(os, 'fstat', side_effect=AssertionError('No unknown-slot probe')), patch.object(os, 'close', side_effect=AssertionError('No unknown-slot retry')):
            with self.assertRaises(reader.Refusal): owner.finish_cleanup()

    def test_exact_write_capacity_and_known_partial_error_cleanup(self):
        owner, sdk, grant, expected, parent = self.preparation()
        total = sum(sig[4] for sig in sdk._entries.values() if stat.S_ISREG(sig[2]))
        with patch.object(diagnostics, 'SDK_WRITE_BYTES', total):
            diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(owner.sdk_budget.write_bytes, total)
            with self.assertRaises(reader.Refusal) as error: owner.sdk_budget.write(1)
            self.assertEqual(error.exception.reason, 'output_limit')
            self.assertEqual(owner.sdk_budget.write_bytes, total)
        grant.cleanup()
        parent.rmdir()
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        calls = []
        def partial(fd, body):
            calls.append(True)
            if len(calls) == 1: return write(fd, body[:1])
            raise OSError('failed after known partial write')
        with patch.object(os, 'write', partial):
            with self.assertRaises(OSError): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertGreater(owner.sdk_budget.write_bytes, 1)  # Unknown attempt conservatively charged.
        grant.cleanup()
        self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])

    def test_sdk_or_copy_mutation_in_last_clone_catalog_has_no_success(self):
        for changed in ('sdk', 'copy'):
            with self.subTest(changed=changed):
                owner, sdk, grant, expected, parent = self.preparation()
                catalog = diagnostics._StagedSdkAcquisition.verify_catalogs
                def mutate(clone):
                    catalog(clone)
                    path = self.sdk / 'lib/core.dart' if changed == 'sdk' else self.fixture.f.copy / 'data.bin'
                    path.write_bytes(b'late mutation')
                with patch.object(diagnostics._StagedSdkAcquisition, 'verify_catalogs', mutate):
                    with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
                    self.assertEqual(error.exception.reason, 'input_changed')
                grant.cleanup()
                parent.rmdir()
                # Restore a fresh comparison fixture for the independent case.
                if changed == 'sdk': (self.sdk / 'lib/core.dart').write_bytes(b'library core;\n')

    def test_job_parent_baseline_entries_untouched_and_not_adopted(self):
        owner = self.owner(); sdk, sample = self.acquire(owner)
        parent = self.fixture.f.base / 'known-nonempty-job'
        parent.mkdir(mode=0o700)
        (parent / 'transport-asset').write_bytes(b'caller owned transport')
        held = owner.directory(str(parent))
        grant = diagnostics.OwnedJobScratchGrant(owner, held_fd=held, path=str(parent),
            expected_identity=reader.signature(os.fstat(held))[:2])
        diagnostics.stage_sdk(grant, sdk, diagnostics._sdk_identity_json(sample, str(self.sdk), reader))
        grant.cleanup()
        self.assertEqual((parent / 'transport-asset').read_bytes(), b'caller owned transport')
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport-asset'])



    def test_changed_file_after_cleanup_catalogs_is_preserved_before_unlink(self):
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        target = Path(clone.root) / 'version'
        chmod = os.fchmod
        fired = []
        def changed(fd, mode):
            chmod(fd, mode)
            if not fired:
                fired.append(True)
                target.chmod(0o600)
                target.write_bytes(b'foreign in-place change')
                target.chmod(0o400)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'fchmod', changed):
            with self.assertRaises(reader.Refusal) as error: grant.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual(target.read_bytes(), b'foreign in-place change')

    def test_write_side_effect_then_error_conservatively_charges_and_cleans_known_inode(self):
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        attempted = []
        def unknown(fd, body):
            attempted.append(len(body))
            write(fd, body[:1])
            raise OSError('unknown successful prefix')
        with patch.object(os, 'write', unknown):
            with self.assertRaises(OSError): diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual(owner.sdk_budget.write_bytes, attempted[0])
        with self.assertRaises(reader.Refusal):
            diagnostics.OwnedJobScratchGrant(owner, held_fd=grant.fd, path=str(parent),
                expected_identity=grant.identity)
        grant.cleanup()
        self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])

    def test_actual_descriptors_noninheritable_shared_peak_and_complete_close(self):
        def census():
            with os.scandir('/dev/fd') as scan: return len(tuple(scan)) - 1
        before = census()
        owner, sdk, grant, expected, parent = self.preparation()
        acquired = owner.acquired
        peak = []
        def checked(fd):
            self.assertFalse(os.get_inheritable(fd))
            result = acquired(fd)
            actual = census()
            charged = diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans)
            self.assertLessEqual(actual, charged)
            self.assertLessEqual(charged, 128)
            peak.append((actual, charged))
            return result
        with patch.object(owner, 'acquired', checked):
            clone = diagnostics.stage_sdk(grant, sdk, expected)
            owner.fence(sdk, clone)
            grant.cleanup()
        self.assertTrue(peak)
        self.assertEqual(census(), before)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)


    def test_natural_192mib_plus_256_payload_boundary(self):
        # Sparse owned source files, streamed bounded chunks. No executable SDK
        # is used: the synthetic runtime/snapshot are only inert zero bytes.
        large = 32 * 1024 * 1024
        for path in (self.sdk / 'bin/dartaotruntime',
                     self.sdk / 'bin/snapshots/analysis_server_aot.dart.snapshot',
                     self.sdk / 'lib/core.dart', self.sdk / 'lib/second.dart',
                     self.sdk / 'lib/third.dart', self.sdk / 'lib/fourth.dart'):
            with path.open('wb') as stream: stream.truncate(large)
        (self.sdk / 'version').write_bytes(b'3.10.0' + b' ' * 250)
        owner, sdk, grant, expected, parent = self.preparation()
        clone = diagnostics.stage_sdk(grant, sdk, expected)
        self.assertEqual(owner.sdk_budget.write_bytes, 192 * 1024 * 1024 + 256)
        self.assertEqual(clone._sample['library_bytes'], 128 * 1024 * 1024)
        with self.assertRaises(reader.Refusal) as error: owner.sdk_budget.write(1)
        self.assertEqual(error.exception.reason, 'output_limit')
        grant.cleanup()
        self.assertFalse(owner.fds); self.assertEqual(list(parent.iterdir()), [])


    def test_exact_raw_version_bytes_not_just_trimmed_identity_label(self):
        owner, sdk, grant, expected, parent = self.preparation()
        write = os.write
        def altered(fd, body):
            if body == b'3.10.0\n': body = b'3.10.0 '
            return write(fd, body)
        with patch.object(os, 'write', altered):
            with self.assertRaises(reader.Refusal) as error: diagnostics.stage_sdk(grant, sdk, expected)
            self.assertEqual(error.exception.reason, 'input_changed')
        grant.cleanup()

@unittest.skipUnless(sys.platform == 'darwin', 'Mac held-path identity')
class JobWorkspaceTests(unittest.TestCase):
    setUp = SdkAcquisitionTests.setUp
    tearDown = SdkStagingTests.tearDown
    make_sdk = SdkAcquisitionTests.make_sdk
    owner = SdkAcquisitionTests.owner
    acquire = SdkAcquisitionTests.acquire

    def preparation(self, text=None, *, construct=True, selected_path='lib/main.dart'):
        if text is not None: (self.fixture.copy / selected_path).write_bytes(text.encode('utf-8'))
        original_data = self.fixture.data
        with patch.object(self.fixture, 'data', lambda:original_data(selected_path)):
            owner = self.owner()
        sdk, sample = self.acquire(owner)
        self._case = getattr(self, '_case', 0) + 1
        parent = self.fixture.f.base / ('bootstrap-' + str(self._case))
        parent.mkdir(mode=0o700)
        (parent / 'transport').write_bytes(b'caller-owned transport')
        held = owner.directory(str(parent))
        grant = diagnostics.OwnedJobBootstrapGrant(owner, held_fd=held, path=str(parent),
                    expected_identity=reader.signature(os.fstat(held))[:2])
        reviewed = dict(version=1, scope='imported-linked-dart-sdk-review-request',
            diagnostics_profile=diagnostics.PROFILE, comparison_request=comparison.canonical(owner.intent),
            comparison_receipt_sha256='c' * 64, sdk_root=str(self.sdk), review_id='e' * 32,
            source_verified=False, mutation_authorized=False, execution_authorized=False)
        data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
            diagnostics_profile=diagnostics.PROFILE, sdk_review_request=reader.canonical(reviewed),
            sdk_review_receipt_sha256='d' * 64,
            sdk_identity=diagnostics._sdk_identity_json(sample, str(self.sdk), reader),
            replacement=(self.fixture.copy / selected_path).read_bytes().decode('utf-8'),
            run_id='f' * 32, source_verified=False, project_verified=False,
            mutation_authorized=False, execution_authorized=False)
        raw = reader.canonical(data)
        job = (diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
               if construct else None)
        return owner, sdk, grant, job, parent, data

    def test_publisher_review_fixed_two_calls_are_one_use_and_leave_no_pipes(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare()
        calls = []
        class Process:
            pid = os.getpid() + 1
            def poll(self): return 0
            def wait(self, timeout): return 0
            def terminate(self): raise AssertionError('Already settled')
            def kill(self): raise AssertionError('Already settled')
        def launch(argv, **kwargs):
            calls.append((argv, kwargs))
            return Process()
        with patch.object(subprocess, 'Popen', launch):
            self.assertEqual(dict(job.review_publishers()),
                             dict(publisher_checked=True, components=2))
            with self.assertRaises(reader.Refusal): job.review_publishers()
        self.assertEqual(len(calls), 2)
        for (argv, kwargs), identifier in zip(calls, ['dartaotruntime', 'analysis_server_aot.dart']):
            self.assertEqual(argv[:4], ['/usr/bin/codesign', '--verify', '--strict', '-R'])
            self.assertIn('identifier "' + identifier + '"', argv[4])
            self.assertEqual(kwargs['env'], {'PATH': '/usr/bin:/bin', 'LANG': 'C'})
            self.assertTrue(kwargs['close_fds'])
        job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_publisher_unknown_constructor_preserves_uncertain_outputs(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare()
        self.expected_uncertain.add(id(owner))
        with patch.object(subprocess, 'Popen', side_effect=OSError('unknown launch')):
            with self.assertRaises(reader.Refusal) as failure: job.review_publishers()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')

    def test_publisher_failure_overflow_and_late_stop_do_not_start_second_check(self):
        for mode, expected in [('nonzero', 'unavailable'), ('overflow', 'output_limit'),
                               ('late-stop', 'stopped')]:
            with self.subTest(mode=mode):
                owner, sdk, grant, job, parent, _ = self.preparation()
                job.prepare()
                calls = []
                class Process:
                    pid = os.getpid() + 1
                    def poll(self): return 0
                    def wait(self, timeout):
                        if mode == 'late-stop': owner.candidate._stop_requested = True
                        return 3 if mode == 'nonzero' else 0
                    def terminate(self): pass
                    def kill(self): pass
                def launch(argv, **kwargs):
                    calls.append(argv)
                    if mode == 'overflow': os.write(kwargs['stdout'], b'x' * 4097)
                    return Process()
                with patch.object(subprocess, 'Popen', launch):
                    with self.assertRaises(reader.Refusal) as failure: job.review_publishers()
                self.assertEqual(failure.exception.reason, expected)
                self.assertEqual(len(calls), 1)
                try: job.cleanup()
                except reader.Refusal as error: self.assertEqual(error.reason, 'stopped')
                self.assertFalse(owner.fds or owner.scans)

    def test_publisher_unknown_process_settlement_preserves_outputs(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        self.expected_uncertain.add(id(owner))
        calls = []
        class Process:
            pid = os.getpid() + 1
            def poll(self):
                owner.candidate._stop_requested = True
                return None
            def wait(self, timeout): raise OSError('unknown settlement')
            def terminate(self): calls.append('terminate')
            def kill(self): calls.append('kill')
        with patch.object(subprocess, 'Popen', return_value=Process()):
            with self.assertRaises(reader.Refusal) as failure: job.review_publishers()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertEqual(calls, ['terminate', 'kill'])
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')

    def test_publisher_deadline_during_child_stops_without_second_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        calls = []
        class Process:
            pid = os.getpid() + 1
            def poll(self):
                owner.deadline = time.monotonic() - 1
                return None
            def wait(self, timeout): return -15
            def terminate(self): calls.append('terminate')
            def kill(self): calls.append('kill')
        with patch.object(subprocess, 'Popen', return_value=Process()) as launch:
            with self.assertRaises(reader.Refusal) as failure: job.review_publishers()
        self.assertEqual(failure.exception.reason, 'deadline')
        self.assertEqual(launch.call_count, 1)
        self.assertEqual(calls, ['terminate'])
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_publisher_first_pipe_adoption_failure_quarantines_both_ends(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        before = set(owner.fds)
        created = []
        pipe = os.pipe
        def capture():
            pair = pipe()
            for fd in pair:
                retain_fixture_fd(self, fd, reader.signature(os.fstat(fd))[:2])
            created.extend(pair)
            return pair
        self.expected_uncertain.add(id(owner))
        acquired = owner.acquired
        def adopt(fd):
            if fd in created: raise OSError('first pipe adoption unknown')
            return acquired(fd)
        # Fail before original acquisition touches the first pipe end, after
        # earlier legitimate source fences have completed.
        with patch.object(os, 'pipe', capture), patch.object(owner, 'acquired', adopt):
            with self.assertRaises(reader.Refusal) as failure: job.review_publishers()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertEqual(len(created), 2)
        self.assertEqual(set(owner.fds), before | set(created))
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal): job.cleanup()
        assert_quarantined(self, owner, dict.fromkeys(created))

    def test_publisher_reserves_popen_temporary_error_pipe_before_any_pipe(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        # Bypass earlier filesystem fences only to isolate spawn reservation.
        used = diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans)
        with patch.object(job, 'fence'), patch.object(diagnostics, 'DESCRIPTORS', used + 4), \
                patch.object(os, 'pipe', side_effect=AssertionError('No capacity')):
            with self.assertRaises(reader.Refusal) as failure: job.review_publishers()
        self.assertEqual(failure.exception.reason, 'descriptor_limit')
        subprocess.Popen.assert_not_called()
        job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_analyzer_handshake_exact_shutdown_ack_and_invalid_frames(self):
        version = b'{"id":"1","result":{"version":"1.40.1"}}\n'
        cases = [
            ('id-only', version + b'{"id":"2"}\n', None),
            ('typed-empty', version + b'{"id":"2","result":{}}\n', None),
            ('wrong-id', version + b'{"id":"3"}\n', 'protocol'),
            ('duplicate-id', version + b'{"id":"2","id":"2"}\n', 'protocol'),
            ('extra-field', version + b'{"id":"2","extra":true}\n', 'protocol'),
            ('missing-shutdown', version, 'protocol'),
            ('oversized-ack', version + b' ' * 32769 + b'{"id":"2"}\n', 'output_limit'),
        ]
        read = os.read
        for mode, payload, expected in cases:
            with self.subTest(mode=mode):
                owner, sdk, grant, job, parent, _ = self.preparation()
                job.prepare(analyzer_inputs=True)
                remaining = bytearray(payload)
                requests = []
                streams = {}
                class Process:
                    pid = os.getpid() + 1
                    input = None
                    def poll(self): return 0
                    def wait(self, timeout):
                        if self.input is not None:
                            requests.append(read(self.input, 4096))
                            os.close(self.input)
                            self.input = None
                        return 0
                    def terminate(self): pass
                    def kill(self): pass
                process = Process()
                def launch(argv, **kwargs):
                    self.assertEqual(argv, list(job.analyzer_argv()))
                    self.assertEqual(kwargs['env'], {'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8'})
                    streams['stdout'], streams['stderr'] = job._analyzer_pipes.parent[1:]
                    process.input = os.dup(kwargs['stdin'])
                    return process
                def receive(fd, count):
                    if fd == streams.get('stdout'):
                        block = bytes(remaining[:count])
                        del remaining[:count]
                        return block
                    if fd == streams.get('stderr'): return b''
                    return read(fd, count)
                with patch.object(job, 'review_publishers', return_value=dict(
                        publisher_checked=True, components=2)) as publishers, \
                        patch.object(subprocess, 'Popen', launch), patch.object(os, 'read', receive):
                    if expected is None:
                        facts = job.analyzer_handshake()
                        self.assertEqual(facts['protocol_version'], '1.40.1')
                        self.assertTrue(facts['shutdown_completed'])
                    else:
                        with self.assertRaises(reader.Refusal) as failure: job.analyzer_handshake()
                        self.assertEqual(failure.exception.reason, expected)
                self.assertEqual(publishers.call_count, 1)
                self.assertIsNone(process.input)
                if expected is None:
                    self.assertEqual([json.loads(row) for row in requests[0].splitlines()], [
                        dict(id='1', method='server.getVersion'),
                        dict(id='2', method='server.shutdown')])
                    with self.assertRaises(reader.Refusal): job.analyzer_handshake()
                job.cleanup()
                self.assertFalse(owner.fds or owner.scans)

    def test_handshake_cycle_returns_only_after_whole_original_retirement(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        def supplied():
            self.assertTrue(job._analyzer_inputs)
            self.assertFalse(job._terminal)
            return dict(publisher_checked=True, components=2,
                        protocol_version='1.40.1', shutdown_completed=True)
        with patch.object(job, 'analyzer_handshake', supplied):
            result = job.handshake_and_retire()
        self.assertTrue(result['staged'] and result['retired'])
        self.assertEqual(result['protocol_version'], '1.40.1')
        self.assertTrue(job._terminal and job._removed)
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal): job.handshake_and_retire()

    def test_selected_file_diagnostics_fixed_phases_paths_and_bounded_findings(self):
        read = os.read
        for mode, expected in [('clean', None), ('finding', None),
                ('roots-typed-empty', None), ('roots-duplicate', 'protocol'),
                ('roots-extra', 'protocol'), ('wrong-root-id', 'protocol'),
                ('wrong-file', 'protocol'), ('missing-errors', 'protocol'),
                ('aggregate-overflow', 'output_limit'), ('missing-shutdown', 'protocol')]:
            with self.subTest(mode=mode):
                owner, sdk, grant, job, parent, _ = self.preparation()
                job.prepare(analyzer_inputs=True)
                finding = LinkedAnalyzerProtocolTests().finding()
                finding['location'].update(file=job.source_path, offset=0, length=1,
                                           startLine=1, startColumn=1)
                rows = [] if mode == 'clean' else [finding]
                roots = {'id':'2'}
                if mode == 'roots-typed-empty': roots['result'] = {}
                if mode == 'roots-extra': roots['extra'] = True
                if mode == 'wrong-root-id': roots['id'] = '4'
                if mode == 'wrong-file': finding['location']['file'] = job.root + '/foreign.dart'
                if mode == 'aggregate-overflow':
                    finding['message'] = 'x' * 2048
                    rows = [finding] * 9
                messages = [dict(id='1', result=dict(version='1.40.1')), roots,
                            dict(id='3', result={} if mode == 'missing-errors' else dict(errors=rows)),
                            dict(id='4')]
                payload = b''.join(json.dumps(x).encode() + b'\n' for x in messages)
                if mode == 'roots-duplicate':
                    payload = payload.replace(b'{"id": "2"}', b'{"id":"2","id":"2"}')
                if mode == 'missing-shutdown': payload = payload[:payload.rfind(b'{"id": "4"}')]
                remaining, requests, streams = bytearray(payload), [], {}
                class Process:
                    pid = os.getpid() + 1
                    input = None
                    def poll(self): return 0
                    def wait(self, timeout):
                        if self.input is not None:
                            requests.extend(json.loads(x) for x in read(self.input, 4096).splitlines())
                            os.close(self.input); self.input = None
                        return 0
                    def terminate(self): pass
                    def kill(self): pass
                process = Process()
                def launch(argv, **kwargs):
                    self.assertEqual(argv, list(job.analyzer_argv()))
                    self.assertEqual(kwargs['env'], {'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8'})
                    streams['stdout'], streams['stderr'] = job._analyzer_pipes.parent[1:]
                    process.input = os.dup(kwargs['stdin'])
                    return process
                def receive(fd, count):
                    if fd == streams.get('stdout'):
                        block = bytes(remaining[:count]); del remaining[:count]; return block
                    if fd == streams.get('stderr'): return b''
                    return read(fd, count)
                with patch.object(job, 'review_publishers', return_value=dict(
                        publisher_checked=True, components=2)) as publishers, \
                        patch.object(subprocess, 'Popen', launch), patch.object(os, 'read', receive):
                    if expected is None:
                        facts = job.selected_file_diagnostics()
                        self.assertTrue(facts['selected_file_only'] and facts['shutdown_completed'])
                        self.assertEqual(len(facts['findings']), len(rows))
                    else:
                        with self.assertRaises(reader.Refusal) as failure: job.selected_file_diagnostics()
                        self.assertEqual(failure.exception.reason, expected)
                self.assertEqual(publishers.call_count, 1)
                self.assertIsNone(process.input)
                if expected is None:
                    self.assertEqual(requests, [dict(id='1', method='server.getVersion'),
                        dict(id='2', method='analysis.setAnalysisRoots',
                             params=dict(included=[job.root + '/source'], excluded=[])),
                        dict(id='3', method='analysis.getErrors', params=dict(file=job.source_path)),
                        dict(id='4', method='server.shutdown')])
                    with self.assertRaises(reader.Refusal): job.selected_file_diagnostics()
                    with self.assertRaises(reader.Refusal): job.analyzer_handshake()
                job.cleanup()
                self.assertFalse(owner.fds or owner.scans)

    def test_selected_file_diagnostics_cycle_releases_only_after_whole_retirement(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        def supplied():
            self.assertTrue(job._analyzer_inputs)
            self.assertFalse(job._terminal)
            return dict(publisher_checked=True, components=2, protocol_version='1.40.1',
                        shutdown_completed=True, selected_file_only=True, findings=[])
        with patch.object(job, 'selected_file_diagnostics', supplied):
            facts = job.selected_file_diagnostics_and_retire()
        self.assertEqual(facts['findings'], [])
        self.assertTrue(facts['staged'] and facts['retired'])
        self.assertTrue(job._terminal and job._removed)
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        subprocess.Popen.assert_not_called()

    def test_selected_file_diagnostics_rejects_legacy_empty_work_before_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        try:
            with self.assertRaises(reader.Refusal) as failure: job.selected_file_diagnostics()
            self.assertEqual(failure.exception.reason, 'invalid_output')
            subprocess.Popen.assert_not_called()
        finally: job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_selected_file_diagnostics_stop_prevents_publisher_and_sdk_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare(analyzer_inputs=True)
        owner.candidate._stop_requested = True
        try:
            with self.assertRaises(reader.Refusal) as failure: job.selected_file_diagnostics()
            self.assertEqual(failure.exception.reason, 'stopped')
            subprocess.Popen.assert_not_called()
        finally:
            with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_selected_file_diagnostics_original_deadline_prevents_all_launches(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare(analyzer_inputs=True)
        owner.deadline = time.monotonic() - 1
        try:
            with self.assertRaises(reader.Refusal) as failure: job.selected_file_diagnostics()
            self.assertEqual(failure.exception.reason, 'deadline')
            subprocess.Popen.assert_not_called()
        finally:
            with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_analyzer_handshake_unknown_constructor_preserves_original_outputs(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare(analyzer_inputs=True)
        self.expected_uncertain.add(id(owner))
        with patch.object(job, 'review_publishers', return_value=dict(
                publisher_checked=True, components=2)), \
                patch.object(subprocess, 'Popen', side_effect=OSError('unknown launch')) as launch:
            with self.assertRaises(reader.Refusal) as failure: job.analyzer_handshake()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertEqual(launch.call_count, 1)
        self.assertTrue(job._analyzer_pipes._closed)
        self.assertFalse(job._analyzer_process._settled)
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertTrue(Path(job.source_path).exists())
        self.assertFalse(owner.fds or owner.scans)

    def test_analyzer_handshake_publisher_refusal_prevents_sdk_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare(analyzer_inputs=True)
        with patch.object(job, 'review_publishers', side_effect=reader.Refusal('unavailable')):
            with self.assertRaises(reader.Refusal) as failure: job.analyzer_handshake()
        self.assertEqual(failure.exception.reason, 'unavailable')
        subprocess.Popen.assert_not_called()
        self.assertIsNone(job._analyzer_pipes)
        self.assertIsNone(job._analyzer_process)
        job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_analyzer_handshake_rejects_legacy_empty_work_before_any_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        with self.assertRaises(reader.Refusal) as failure: job.analyzer_handshake()
        self.assertEqual(failure.exception.reason, 'invalid_output')
        subprocess.Popen.assert_not_called()
        job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_analyzer_handshake_stop_prevents_publisher_and_sdk_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare(analyzer_inputs=True)
        owner.candidate._stop_requested = True
        with self.assertRaises(reader.Refusal) as failure: job.analyzer_handshake()
        self.assertEqual(failure.exception.reason, 'stopped')
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_analyzer_handshake_deadline_is_original_and_prevents_all_launches(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare(analyzer_inputs=True)
        owner.deadline = time.monotonic() - 1
        with self.assertRaises(reader.Refusal) as failure: job.analyzer_handshake()
        self.assertEqual(failure.exception.reason, 'deadline')
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_publisher_review_requires_prepared_original_workspace_without_launch(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        with self.assertRaises(reader.Refusal) as failure:
            job.review_publishers()
        self.assertEqual(failure.exception.reason, 'invalid_output')
        subprocess.Popen.assert_not_called()
        job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_publisher_review_stop_before_launch_retains_original_cleanup(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare()
        owner.candidate._stop_requested = True
        with self.assertRaises(reader.Refusal) as failure:
            job.review_publishers()
        self.assertEqual(failure.exception.reason, 'stopped')
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal):
            job.cleanup()
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')

    def test_publisher_review_original_deadline_refuses_before_launch(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare()
        owner.deadline = time.monotonic() - 1
        with self.assertRaises(reader.Refusal) as failure:
            job.review_publishers()
        self.assertEqual(failure.exception.reason, 'deadline')
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal):
            job.cleanup()
        self.assertFalse(owner.fds or owner.scans)

    def test_whole_layout_exact_bytes_preservation_and_one_terminal_close(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        roots = tuple(owner.roots)
        self.assertIs(job.prepare(), job)
        self.assertEqual(Path(job.source_path).read_bytes(), data['replacement'].encode())
        self.assertEqual(list(Path(job.work_path).iterdir()), [])
        self.assertEqual(owner.sdk_budget.source_bytes, len(data['replacement'].encode()))
        job.fence()
        self.assertEqual(tuple(owner.roots), roots)
        closed = owner.finish_cleanup
        calls = []
        def close(): calls.append(True); return closed()
        with patch.object(owner, 'finish_cleanup', close): job.cleanup()
        self.assertEqual(len(calls), 1)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertEqual({str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}, before)
        self.assertEqual({p for p, _ in job._retirements}, set(grant._records))
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)
        with self.assertRaises(reader.Refusal): job.prepare()

    def test_zero_bom_astral_and_exact_16k_source(self):
        for text in ('', '\ufeff//\r\n😀', 'x' * 16384):
            with self.subTest(bytes=len(text.encode())):
                owner, sdk, grant, job, parent, _ = self.preparation(text)
                job.prepare()
                self.assertEqual(Path(job.source_path).read_bytes(), text.encode())
                self.assertEqual(owner.sdk_budget.source_bytes, len(text.encode()))
                job.cleanup(); (parent / 'transport').unlink(); parent.rmdir()

    def test_premkdir_request_sdk_owner_and_capacity_mismatches(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        with patch.object(os, 'mkdir', side_effect=AssertionError('No mismatched mkdir')):
            for changed in ({'replacement': 'altered'}, {'run_id': '0' * 32},
                            {'sdk_identity': data['sdk_identity'] + ' '}, {'extra': True}):
                with self.assertRaises((ValueError, reader.Refusal)):
                    diagnostics.NonexecutingJobWorkspace(grant, sdk, reader.canonical({**data, **changed}), comparison, reader)
            owner.sdk_budget.source_bytes = 16384
            with self.assertRaises(reader.Refusal) as error: job.prepare()
            self.assertEqual(error.exception.reason, 'output_limit')
        job.cleanup()
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])

    def test_fresh_first_construction_rejects_valid_foreign_comparison_before_mkdir(self):
        owner, sdk, grant, _, parent, data = self.preparation(construct=False)
        before = {p: p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        reviewed = json.loads(data['sdk_review_request'])
        compared = json.loads(reviewed['comparison_request'])
        compared['comparison_id'] = '1' * 32
        self.assertNotEqual(compared['comparison_id'], owner.intent['comparison_id'])
        reviewed['comparison_request'] = comparison.canonical(compared)
        data['sdk_review_request'] = reader.canonical(reviewed)
        raw = reader.canonical(data)
        _, _, parsed, _ = diagnostics.diagnostics_request(raw, comparison, reader)
        self.assertNotEqual(comparison.canonical(parsed), comparison.canonical(owner.intent))
        self.assertIsNone(owner._workspace_manager)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No first-construction mkdir')):
            with self.assertRaises(reader.Refusal) as error:
                diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
        self.assertEqual(error.exception.reason, 'invalid_output')
        self.assertIsNone(owner._workspace_manager)
        self.assertIsNone(grant._child)
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport'])
        self.assertEqual({p: p.read_bytes() for p in before}, before)
        owner.finish_cleanup()

    def test_fresh_first_construction_rejects_valid_foreign_sdk_before_mkdir(self):
        owner, sdk, grant, _, parent, data = self.preparation(construct=False)
        before = {p: p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        supplied = json.loads(data['sdk_identity'])
        supplied['version'] = '3.10.1'
        self.assertNotEqual(supplied['version'], sdk._sample['version'])
        data['sdk_identity'] = diagnostics._sdk_identity_json(supplied, str(self.sdk), reader)
        raw = reader.canonical(data)
        diagnostics.diagnostics_request(raw, comparison, reader)  # Valid wire, wrong acquired SDK.
        self.assertIsNone(owner._workspace_manager)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No first-construction mkdir')):
            with self.assertRaises(reader.Refusal) as error:
                diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
        self.assertEqual(error.exception.reason, 'invalid_output')
        self.assertIsNone(owner._workspace_manager)
        self.assertIsNone(grant._child)
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport'])
        self.assertEqual({p: p.read_bytes() for p in before}, before)
        owner.finish_cleanup()

    def test_fresh_diagnostic_run_label_is_not_comparison_identity_or_creation_authority(self):
        owner, sdk, grant, _, parent, data = self.preparation(construct=False)
        data['run_id'] = '7' * 32
        with patch.object(os, 'mkdir', side_effect=AssertionError('Construction must not create output')):
            job = diagnostics.NonexecutingJobWorkspace(grant, sdk, reader.canonical(data), comparison, reader)
        self.assertFalse(job._started)
        self.assertEqual(sorted(p.name for p in parent.iterdir()), ['transport'])
        job.cleanup()

    def test_foreign_work_and_sdk_slot_changes_preserved_on_stop(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        (Path(job.work_path) / 'foreign').write_bytes(b'keep')
        self.expected_uncertain.add(id(owner))
        self.fixture.c._stop_requested = True
        try:
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual((Path(job.work_path) / 'foreign').read_bytes(), b'keep')
        self.assertTrue(Path(job.source_path).exists())

    def test_stop_drains_outputs_but_does_not_reopen_inputs_or_report_success(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        self.fixture.c._stop_requested = True
        try:
            with patch.object(owner, 'open', side_effect=AssertionError('No input open on Stop')):
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'stopped')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_original_change_during_cleanup_suppresses_success_after_output_absence(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        remove = grant._remove_owned_child
        def changed():
            remove()
            (self.sdk / 'lib/core.dart').write_bytes(b'changed during cleanup')
        with patch.object(grant, '_remove_owned_child', changed):
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'input_changed')
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_last_work_catalog_mutation_of_copy_is_globally_fenced(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        catalog = job.verify_catalogs
        def changed():
            catalog()
            (self.fixture.f.copy / 'data.bin').write_bytes(b'late original copy change')
        with patch.object(job, 'verify_catalogs', changed):
            with self.assertRaises(reader.Refusal) as error: job.fence()
            self.assertEqual(error.exception.reason, 'input_changed')
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds)


    def test_current_owner_or_sdk_changes_after_construct_refuse_before_mkdir(self):
        for change in ('owner', 'sdk'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            if change == 'owner': owner.intent['comparison_id'] = '9' * 32
            else: sdk._sample['version'] = '0.0.0'
            with patch.object(os, 'mkdir', side_effect=AssertionError('No stale mkdir')):
                with self.assertRaises(reader.Refusal): job.prepare()
            # No output exists; cleanup may refuse stale input labels, but closes.
            try: job.cleanup()
            except reader.Refusal: pass
            self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
            self.assertFalse(owner.fds)

    def test_every_directory_creation_unknown_completion_preserves_partials(self):
        for target in range(1, 10):
            with self.subTest(mkdir=target):
                owner, sdk, grant, job, parent, _ = self.preparation()
                mkdir = os.mkdir
                count = []
                def unknown(*args, **kwargs):
                    mkdir(*args, **kwargs)
                    count.append(True)
                    if len(count) == target: raise OSError('unknown mkdir completion')
                self.expected_uncertain.add(id(owner))
                with patch.object(os, 'mkdir', unknown):
                    with self.assertRaises(reader.Refusal) as error: job.prepare()
                    self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue((parent / 'asg-linked-workspace').exists())
                self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
                self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def support_preparation(self, *, nested=False, body=b'const value = 1;', text=None, extra=None):
        selected_path = 'lib/src/main.dart' if nested else 'lib/main.dart'
        peer_path = 'lib/src/helper.dart' if nested else 'lib/helper.dart'
        for root in (self.fixture.f.copy, self.fixture.copy):
            (root / 'data.bin').unlink()
            (root / 'zero').unlink()
            if nested:
                (root / 'lib/src').mkdir()
                (root / 'lib/main.dart').rename(root / selected_path)
            (root / peer_path).write_bytes(body)
            if extra is not None: (root / 'lib/second.dart').write_bytes(extra)
        owner, sdk, grant, job, parent, data = self.preparation(text, selected_path=selected_path)
        files = [dict(path=peer_path, byte_length=len(body), sha256=hashlib.sha256(body).hexdigest())]
        if extra is not None:
            files.append(dict(path='lib/second.dart', byte_length=len(extra), sha256=hashlib.sha256(extra).hexdigest()))
        manifest = reader.canonical(dict(version=1, selected_path=owner.intent['path'],
            selected_byte_length=len(data['replacement'].encode()),
            files=sorted(files, key=lambda row:row['path'])))
        return owner, sdk, job, parent, manifest, body

    def test_support_bytes_acquired_from_both_held_copies_without_staging(self):
        owner, sdk, job, parent, manifest, body = self.support_preparation()
        before = owner.sdk_budget.read_bytes
        peers = owner.acquire_captured_support(manifest, sdk)
        self.assertEqual(dict(peers), {'lib/helper.dart':body})
        with self.assertRaises(TypeError): peers['other.dart'] = b'changed'
        self.assertGreaterEqual(owner.sdk_budget.read_bytes - before, 2 * len(body))
        self.assertEqual(owner.sdk_budget.source_bytes, 0)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        job.cleanup()
        self.assertFalse(owner.fds)

    def test_support_metadata_cannot_omit_catalog_peers_or_relabel_bytes(self):
        owner, sdk, job, parent, manifest, body = self.support_preparation()
        parsed = json.loads(manifest)
        for change in (dict(path='lib/absent.dart'), dict(sha256='0' * 64),
                       dict(byte_length=len(body) - 1)):
            altered = {**parsed, 'files':[{**parsed['files'][0], **change}]}
            with self.subTest(change=change):
                with self.assertRaises(reader.Refusal):
                    owner.acquire_captured_support(reader.canonical(altered), sdk)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        job.cleanup()
        self.assertFalse(owner.fds)

    def test_support_copy_mutation_after_read_is_globally_fenced(self):
        owner, sdk, job, parent, manifest, body = self.support_preparation()
        read = os.read
        changed = []
        def mutate(fd, count):
            block = read(fd, count)
            if block == body and not changed:
                changed.append(True)
                (self.fixture.copy / 'lib/helper.dart').write_bytes(b'x' * len(body))
            return block
        with patch.object(os, 'read', mutate):
            with self.assertRaises(reader.Refusal):
                owner.acquire_captured_support(manifest, sdk)
        self.assertTrue(changed)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertFalse(owner.fds)

    def support_workspace(self, **kwargs):
        owner, sdk, previous, parent, manifest, body = self.support_preparation(**kwargs)
        data = json.loads(previous.raw)
        data.update(version=2, diagnostics_profile=diagnostics.SUPPORT_PROFILE,
                    support_manifest=manifest)
        keys = list(diagnostics.DIAGNOSTICS_KEYS)
        keys.insert(keys.index('source_verified'), 'support_manifest')
        owner._workspace_manager = None
        job = diagnostics.NonexecutingJobWorkspace(previous.grant, sdk,
            reader.canonical({key:data[key] for key in keys}), comparison, reader)
        return owner, job, parent, body

    def test_nonexecuting_cycle_returns_facts_after_whole_cleanup(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        facts = job.prepare_and_retire()
        self.assertEqual(dict(facts), dict(staged=True, retired=True,
            source_files=len(job._sources), source_bytes=sum(map(len, job._sources.values()))))
        with self.assertRaises(TypeError): facts['staged'] = False
        self.assertTrue(job._terminal and job._removed)
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertEqual({str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}, before)
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal): job.prepare_and_retire()

    def test_nonexecuting_cycle_stop_drains_without_returning_facts(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        fence = job.fence
        def stop():
            owner.candidate._stop_requested = True
            return fence()
        with patch.object(job, 'fence', stop):
            with self.assertRaises(reader.Refusal): job.prepare_and_retire()
        self.assertTrue(job._terminal)
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        subprocess.Popen.assert_not_called()

    def test_nonexecuting_cycle_foreign_output_dominates_stop_and_preserves_tree(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        self.expected_uncertain.add(id(owner))
        prepare = job.prepare
        foreign = None
        def insert_foreign():
            nonlocal foreign
            result = prepare()
            foreign = Path(job.work_path) / 'foreign-output'
            foreign.write_bytes(b'caller-owned; preserve')
            owner.candidate._stop_requested = True
            return result
        self.addCleanup(setattr, owner.candidate, '_stop_requested', False)
        with patch.object(job, 'prepare', insert_foreign):
            with self.assertRaises(reader.Refusal) as failure: job.prepare_and_retire()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertTrue(job._terminal and owner.uncertain)
        self.assertFalse(job._removed)
        self.assertEqual(foreign.read_bytes(), b'caller-owned; preserve')
        self.assertTrue(Path(job.source_path).is_file())
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds or owner.scans)
        subprocess.Popen.assert_not_called()

    def test_nonexecuting_cycle_changed_sdk_refuses_without_new_output(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        (self.sdk / 'version').write_bytes(b'3.10.1\n')
        with patch.object(os, 'mkdir', side_effect=AssertionError('No changed-SDK staging')):
            with self.assertRaises(reader.Refusal) as failure: job.prepare_and_retire()
        self.assertEqual(failure.exception.reason, 'input_changed')
        self.assertTrue(job._terminal)
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertEqual((self.sdk / 'version').read_bytes(), b'3.10.1\n')
        subprocess.Popen.assert_not_called()

    def test_source_only_router_admits_only_v1_before_transport_acquisition(self):
        owner, sdk, grant, job, _, _ = self.preparation(text='')
        snapshot = (diagnostics, comparison, reader, self.fixture.c, job.raw)
        producer = unittest.mock.Mock()
        try:
            with patch.object(diagnostics, '_captured_staging_transport',
                              side_effect=RuntimeError('original transport boundary')) as acquire:
                with self.assertRaisesRegex(RuntimeError, 'original transport boundary'):
                    diagnostics._stage_source_only_workspace(producer, snapshot, time.monotonic() + 5)
                acquire.assert_called_once_with(producer, snapshot)
            with patch.object(diagnostics, '_captured_staging_transport') as acquire:
                with self.assertRaises(reader.Refusal) as failure:
                    diagnostics._stage_captured_workspace(producer, snapshot, time.monotonic() + 5,
                                                         selected_file=True)
                self.assertEqual(failure.exception.reason, 'invalid_output')
                acquire.assert_not_called()
            producer.assert_not_called()
            self.assertEqual(producer.mock_calls, [])
        finally:
            job.cleanup()
        subprocess.Popen.assert_not_called()

    def test_source_only_router_rejects_captured_peer_scope_before_transport(self):
        owner, job, _, _ = self.support_workspace(nested=True)
        snapshot = (diagnostics, comparison, reader, self.fixture.c, job.raw)
        producer = unittest.mock.Mock()
        try:
            with patch.object(diagnostics, '_captured_staging_transport') as acquire:
                with self.assertRaises(reader.Refusal) as failure:
                    diagnostics._stage_source_only_workspace(producer, snapshot, time.monotonic() + 5)
                self.assertEqual(failure.exception.reason, 'invalid_output')
                acquire.assert_not_called()
            self.assertEqual(producer.mock_calls, [])
        finally:
            job.cleanup()
        subprocess.Popen.assert_not_called()

    def captured_staging_case(self):
        # Helper-level fixture only: actual native provenance/release acceptance
        # remains a separate Mac host test. These owned directories exercise the
        # consumer's real acquisition, staging and retirement, without execution.
        previous, job, _, _ = self.support_workspace(nested=True)
        raw = job.raw
        previous.finish_cleanup()
        base = self.fixture.f.base
        transport, stage = base / 'captured-input', base / 'captured-stage'
        transport.mkdir(mode=0o700); stage.mkdir(mode=0o700)
        (transport / 'input').write_bytes(b'original captured fixture')
        originals = tuple(os.open(p, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
                          for p in (transport, stage))
        for fd in originals: self.addCleanup(os.close, fd)
        original_stamps = tuple(reader.signature(os.fstat(fd)) for fd in originals)
        source_stamp = reader.signature(os.stat(transport / 'input'))
        candidate = self.fixture.c

        class Producer:
            owner = None
            parents = epochs = ()
            bound = adopted = finished = granted = False

            def verify_staging_entries(producer):
                if reader.signature(os.fstat(originals[0])) != original_stamps[0]:
                    raise reader.Refusal('input_changed')
                if reader.signature(os.stat(transport / 'input')) != source_stamp:
                    raise reader.Refusal('input_changed')
                current = reader.signature(os.fstat(originals[1]))
                if current[:3] != original_stamps[1][:3]:
                    raise reader.Refusal('input_changed')

            def verify_staging_inputs(producer):
                producer.verify_staging_entries()
                if sorted(os.listdir(transport)) != ['input']:
                    raise reader.Refusal('input_changed')

            def bind_staging_owner(producer, owner, supplied, c, comparison_module, reader_module):
                if (producer.bound or supplied != raw or c is not candidate
                        or comparison_module is not comparison or reader_module is not reader):
                    raise reader.Refusal('invalid_output')
                producer.bound = True; producer.owner = owner
                producer.verify_staging_inputs()

            def adopt_staging_owner(producer, owner):
                if producer.adopted or owner is not producer.owner:
                    raise reader.Refusal('invalid_output')
                producer.adopted = True
                producer.parents = owner._open_parent_directories(originals, producer.verify_staging_entries)
                producer.epochs = tuple(owner._sdk_parent_epochs[fd] for fd in producer.parents)
                return producer.parents

            def create_staging_bootstrap(producer, owner, sdk):
                if producer.granted or owner is not producer.owner or sdk.owner is not owner:
                    raise reader.Refusal('invalid_output')
                producer.granted = True
                return diagnostics.OwnedJobBootstrapGrant(owner, held_fd=producer.parents[1],
                    path=str(stage), expected_identity=original_stamps[1][:2])

            def finish_staging_owner(producer, owner):
                if producer.finished or owner is not producer.owner:
                    raise reader.Refusal('cleanup_uncertain')
                producer.finished = True
                for fd, epoch in zip(producer.parents, producer.epochs):
                    if owner._sdk_parent_epochs.get(fd) is not epoch:
                        owner.uncertain = True
                    else: owner.close(fd)

        producer = Producer()
        snapshot = (diagnostics, comparison, reader, candidate, raw)
        return producer, snapshot, transport, stage

    @unittest.skipUnless(sys.platform == 'darwin', 'Original parent adoption uses the Mac native descriptor path')
    def test_captured_staging_consumer_fresh_acquisition_then_whole_retirement(self):
        producer, snapshot, transport, stage = self.captured_staging_case()
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        facts = diagnostics._stage_captured_workspace(producer, snapshot, time.monotonic() + 5)
        self.assertTrue(facts['staged'] and facts['retired'])
        self.assertTrue(producer.bound and producer.adopted and producer.granted and producer.finished)
        self.assertFalse(producer.owner.fds or producer.owner.scans)
        self.assertEqual(list(stage.iterdir()), [])
        self.assertEqual({str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}, before)
        subprocess.Popen.assert_not_called()

    @unittest.skipUnless(sys.platform == 'darwin', 'Original parent adoption uses the Mac native descriptor path')
    def test_captured_staging_consumer_changed_sdk_never_mints_bootstrap(self):
        producer, snapshot, _, stage = self.captured_staging_case()
        (self.sdk / 'version').write_bytes(b'3.10.1\n')
        with self.assertRaises(reader.Refusal) as failure:
            diagnostics._stage_captured_workspace(producer, snapshot, time.monotonic() + 5)
        self.assertEqual(failure.exception.reason, 'input_changed')
        self.assertTrue(producer.finished)
        self.assertFalse(producer.granted)
        self.assertFalse(producer.owner.fds or producer.owner.scans)
        self.assertEqual(list(stage.iterdir()), [])
        subprocess.Popen.assert_not_called()

    def test_fixed_analyzer_input_cycle_retires_exact_data_without_execution(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        before = {str(p):p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        prepare = job.prepare
        captured = {}
        def capture(**kwargs):
            self.assertEqual(kwargs, {'analyzer_inputs':True})
            value = prepare(**kwargs)
            work = Path(job.work_path)
            self.assertEqual(sorted(p.name for p in work.iterdir()),
                             ['cache','package_config.json','policy.sb'])
            self.assertEqual(sorted(p.name for p in (work/'cache').iterdir()),
                             ['.analysis-driver','.plugin_manager','.prompts'])
            for name in ('package_config.json','policy.sb'):
                captured[name] = (work/name).read_bytes()
            self.assertIsNone(job._analyzer_process)
            return value
        with patch.object(job, 'prepare', capture):
            facts = job.prepare_analyzer_inputs_and_retire()
        self.assertTrue(facts['staged'] and facts['retired'] and facts['analyzer_inputs'])
        self.assertEqual(facts['work_files'],2)
        self.assertEqual(facts['work_bytes'],sum(map(len,captured.values())))
        self.assertLessEqual(facts['work_bytes'],16384)
        config = json.loads(captured['package_config.json'])
        self.assertEqual(config, dict(configVersion=2,packages=[dict(name='isolated_fixture',
            rootUri=Path(job.root+'/source').as_uri()+'/',packageUri='lib/',languageVersion='3.0')]))
        policy = captured['policy.sb'].decode()
        self.assertIn('(deny default)',policy)
        self.assertIn('(deny syscall-unix (syscall-number SYS_setsid SYS_setpgid SYS_posix_spawn))',policy)
        self.assertIn('(allow file-write* (literal "/dev/null"))',policy)
        self.assertEqual([p.name for p in parent.iterdir()],['transport'])
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual({str(p):p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()},before)
        subprocess.Popen.assert_not_called()
        with self.assertRaises(reader.Refusal): job.prepare_analyzer_inputs_and_retire()
        with self.assertRaises(reader.Refusal): job.analyzer_argv()

    def test_fixed_analyzer_input_cycle_stop_drains_without_success(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        fence = job.fence
        def stop():
            owner.candidate._stop_requested = True
            return fence()
        self.addCleanup(setattr,owner.candidate,'_stop_requested',False)
        with patch.object(job,'fence',stop):
            with self.assertRaises(reader.Refusal): job.prepare_analyzer_inputs_and_retire()
        self.assertTrue(job._terminal)
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()],['transport'])
        subprocess.Popen.assert_not_called()

    def test_memory_only_analyzer_argv_requires_live_fixed_input_admission(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        with self.assertRaises(reader.Refusal): job.analyzer_argv()
        job.prepare(analyzer_inputs=True)
        argv = job.analyzer_argv()
        self.assertIsInstance(argv, tuple)
        self.assertEqual(argv[:3], ('/usr/bin/sandbox-exec', '-f', job.work_path + '/policy.sb'))
        self.assertEqual(argv[-1], '--disable-file-byte-store')
        self.assertIn('--cache=' + job.work_path + '/cache', argv)
        self.assertNotIn(owner.intent['root'], argv)
        self.assertNotIn(owner.intent['original_copy'], argv)
        job.cleanup()
        with self.assertRaises(reader.Refusal): job.analyzer_argv()
        subprocess.Popen.assert_not_called()
        self.assertFalse(owner.fds)

    def test_legacy_empty_work_cannot_obtain_analyzer_argv(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        with self.assertRaises(reader.Refusal): job.analyzer_argv()
        job.cleanup()
        self.assertFalse(owner.fds)

    class FakeAnalyzerChild:
        pid = 123456789
        def __init__(self, mode):
            self.mode, self.calls, self.code = mode, [], None
        def poll(self): return self.code
        def terminate(self): self.calls.append('terminate')
        def kill(self): self.calls.append('kill')
        def wait(self, *, timeout):
            self.calls.append(('wait', timeout))
            if self.mode == 'unknown' or self.mode == 'kill' and timeout == 0.5:
                raise subprocess.TimeoutExpired('owned fake analyzer', timeout)
            self.code = -9 if 'kill' in self.calls else 0
            return self.code

    def test_owned_child_drains_before_pipes_or_workspace_retirement_even_on_stop(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        pipes = diagnostics.OwnedAnalyzerPipes(job).acquire()
        child = self.FakeAnalyzerChild('kill')
        manager = diagnostics.OwnedAnalyzerProcess(job)
        manager.adopt(child)
        close = pipes.close
        def after_exit():
            self.assertTrue(manager._settled)
            self.assertIsNotNone(child.poll())
            close()
        self.fixture.c._stop_requested = True
        try:
            with patch.object(pipes, 'close', after_exit):
                with self.assertRaises(reader.Refusal) as failure: job.cleanup()
            self.assertEqual(failure.exception.reason, 'stopped')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual(child.calls, ['terminate', ('wait', 0.5), 'kill', ('wait', 2)])
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)
        subprocess.Popen.assert_not_called()

    def test_invalid_process_handle_never_signals_owner_or_allows_second_adoption(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        diagnostics.OwnedAnalyzerPipes(job).acquire()
        child = self.FakeAnalyzerChild('kill'); child.pid = os.getpid()
        manager = diagnostics.OwnedAnalyzerProcess(job)
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal): manager.adopt(child)
        with self.assertRaises(reader.Refusal): manager.adopt(self.FakeAnalyzerChild('kill'))
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertEqual(child.calls, [])
        self.assertTrue(Path(job.source_path).exists())
        self.assertFalse(owner.fds)

    def test_unknown_spawn_preserves_workspace_and_suppresses_cleanup_success(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        diagnostics.OwnedAnalyzerPipes(job).acquire()
        diagnostics.OwnedAnalyzerProcess(job)
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal) as failure: job.cleanup()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertTrue(Path(job.source_path).exists())
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

    def test_unconfirmed_child_exit_preserves_workspace_and_drains_known_descriptors(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        diagnostics.OwnedAnalyzerPipes(job).acquire()
        child = self.FakeAnalyzerChild('unknown')
        manager = diagnostics.OwnedAnalyzerProcess(job); manager.adopt(child)
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal) as failure: job.cleanup()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertFalse(manager._settled)
        self.assertEqual(child.calls, ['terminate', ('wait', 0.5), 'kill', ('wait', 2)])
        self.assertTrue(Path(job.source_path).exists())
        self.assertFalse(owner.fds)

    def test_raw_analyzer_pipes_share_owner_ledger_and_have_one_closer(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        before = set(owner.fds)
        pipes = diagnostics.OwnedAnalyzerPipes(job).acquire()
        self.assertEqual(len(set(owner.fds) - before), 6)
        for fd in (*pipes.parent, *pipes.child):
            self.assertIn(fd, owner.fds)
            self.assertFalse(os.get_inheritable(fd))
        self.assertTrue(all(not os.get_blocking(fd) for fd in pipes.parent))
        self.assertTrue(all(os.get_blocking(fd) for fd in pipes.child))
        os.write(pipes.parent[0], b'input')
        self.assertEqual(os.read(pipes.child[0], 5), b'input')
        os.write(pipes.child[1], b'output')
        self.assertEqual(os.read(pipes.parent[1], 6), b'output')
        with self.assertRaises(reader.Refusal): diagnostics.OwnedAnalyzerPipes(job)
        with self.assertRaises(reader.Refusal): pipes.acquire()
        pipes.close()
        self.assertEqual(set(owner.fds), before)
        with self.assertRaises(reader.Refusal): pipes.close()
        job.cleanup()
        self.assertFalse(owner.fds)
        subprocess.Popen.assert_not_called()

    def test_first_pipe_identity_failure_retains_both_descriptors_for_drain(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        pipes = diagnostics.OwnedAnalyzerPipes(job)
        pipe, fstat = os.pipe, os.fstat
        created, failed = [], []
        def capture():
            pair = pipe()
            for fd in pair:
                retain_fixture_fd(self, fd, reader.signature(fstat(fd))[:2])
            created.extend(pair)
            return pair
        def missing(fd):
            if created and fd == created[0] and not failed:
                failed.append(True)
                self.assertTrue(set(created) <= set(owner.fds))
                raise OSError('first pipe identity unavailable')
            return fstat(fd)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'pipe', capture), patch.object(os, 'fstat', missing):
            with self.assertRaises(reader.Refusal) as failure: pipes.acquire()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertIsNone(pipes.child)
        self.assertIsNone(pipes.parent)
        with self.assertRaises(reader.Refusal): pipes.close()
        self.assertTrue(failed)
        self.assertEqual(len(created), 2)
        self.assertTrue(set(created) <= set(owner.fds))
        with self.assertRaises(reader.Refusal): job.cleanup()
        assert_quarantined(self, owner, dict.fromkeys(created))

    def test_raw_pipe_pair_headroom_refuses_before_any_allocation(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        pipes = diagnostics.OwnedAnalyzerPipes(job)
        before = set(owner.fds)
        limit = diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans) + 1
        with patch.object(diagnostics, 'DESCRIPTORS', limit), \
             patch.object(os, 'pipe', side_effect=AssertionError('No unbudgeted pipe')):
            with self.assertRaises(reader.Refusal) as failure: pipes.acquire()
        self.assertEqual(failure.exception.reason, 'descriptor_limit')
        self.assertEqual(set(owner.fds), before)
        pipes.close(); job.cleanup()
        self.assertFalse(owner.fds)

    def test_workspace_protocol_and_findings_use_live_owner_and_exact_selected_path(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare(analyzer_inputs=True)
        state = job.analyzer_protocol()
        state.begin('1')
        self.assertEqual(state.frame(b'{"id":"1","result":{"version":"1.40.1"}}'),
                         {'version':'1.40.1'})
        finding = LinkedAnalyzerProtocolTests().finding()
        finding['location']['file'] = job.source_path
        before = owner.sdk_budget.metadata_bytes
        self.assertEqual(job.analyzer_findings([finding])[0]['message'], 'unused')
        self.assertGreater(owner.sdk_budget.metadata_bytes, before)
        finding['location']['file'] = str(Path(job.root) / 'source/lib/src/helper.dart')
        with self.assertRaises(reader.Refusal): job.analyzer_findings([finding])
        self.fixture.c._stop_requested = True
        try:
            with self.assertRaises(reader.Refusal) as failure: state.begin('2')
            self.assertEqual(failure.exception.reason, 'stopped')
        finally: self.fixture.c._stop_requested = False
        with self.assertRaises(reader.Refusal): state.begin('2')
        job.cleanup()
        with self.assertRaises(reader.Refusal): job.analyzer_protocol()
        subprocess.Popen.assert_not_called()
        self.assertFalse(owner.fds)

    def test_fixed_analyzer_inputs_are_sealed_cataloged_and_retired_without_execution(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare(analyzer_inputs=True)
        work = Path(job.work_path)
        self.assertEqual({p.name for p in work.iterdir()}, {'policy.sb', 'package_config.json', 'cache'})
        package = json.loads((work / 'package_config.json').read_text())
        self.assertEqual(package['packages'][0]['rootUri'], (Path(job.root) / 'source').as_uri() + '/')
        policy = (work / 'policy.sb').read_text()
        self.assertIn('(deny default)', policy)
        self.assertIn('(subpath ' + json.dumps(job.work_path) + ')', policy)
        self.assertIn('(allow file-write* (literal "/dev/null"))', policy)
        self.assertNotIn('(allow file-write* (subpath', policy)
        self.assertEqual({p.name for p in (work / 'cache').iterdir()},
                         {'.analysis-driver', '.plugin_manager', '.prompts'})
        for directory in (work / 'cache').iterdir():
            self.assertFalse(list(directory.iterdir()))
            self.assertEqual(directory.stat().st_mode & 0o777, 0o500)
            self.assertIn(('work/cache/' + directory.name).encode(), job.grant._records)
        self.assertNotIn(self.fixture.f.source.as_posix(), policy)
        for name in ('policy.sb', 'package_config.json'):
            self.assertIn(('work/' + name).encode(), job.grant._records)
            self.assertEqual((work / name).stat().st_mode & 0o777, 0o400)
        self.assertEqual(owner.sdk_budget.work_bytes, sum(p.stat().st_size for p in work.iterdir() if p.is_file()))
        self.assertLessEqual(owner.sdk_budget.work_bytes, 16384)
        job.fence()
        job.cleanup()
        self.assertEqual({path for path, _ in job._retirements}, set(job.grant._records))
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)
        subprocess.Popen.assert_not_called()

    def test_foreign_cache_entry_preserves_workspace_and_refuses_cleanup_success(self):
        owner, job, parent, _ = self.support_workspace()
        job.prepare(analyzer_inputs=True)
        cache = Path(job.work_path) / 'cache/.analysis-driver'
        cache.chmod(0o700)
        foreign = cache / 'foreign'
        foreign.write_bytes(b'preserve unknown cache output')
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal) as failure: job.cleanup()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertEqual(foreign.read_bytes(), b'preserve unknown cache output')
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

    def test_unknown_cache_mkdir_completion_does_not_adopt_or_delete_directory(self):
        owner, job, parent, _ = self.support_workspace()
        mkdir = os.mkdir
        def unknown(name, *args, **kwargs):
            mkdir(name, *args, **kwargs)
            if name == b'.plugin_manager': raise OSError('unknown cache mkdir completion')
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'mkdir', unknown):
            with self.assertRaises(reader.Refusal) as failure: job.prepare(analyzer_inputs=True)
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertTrue((Path(job.root) / 'work/cache/.plugin_manager').is_dir())
        self.assertNotIn(b'work/cache/.plugin_manager', job.grant._records)
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

    def test_fixed_work_partial_write_is_accounted_and_retired(self):
        owner, job, parent, _ = self.support_workspace()
        write = os.write
        attempted = []
        def fail(fd, value):
            if value.startswith(b'(version 1)'):
                attempted.append(len(value))
                write(fd, value[:1])
                raise OSError('unknown fixed work write completion')
            return write(fd, value)
        with patch.object(os, 'write', fail):
            with self.assertRaises(OSError): job.prepare(analyzer_inputs=True)
        self.assertEqual(owner.sdk_budget.work_bytes, attempted[0])
        self.assertIn(b'work/policy.sb', job.grant._records)
        job.cleanup()
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_fixed_work_input_budget_refusal_still_retires_owned_workspace(self):
        owner, job, parent, _ = self.support_workspace()
        owner.sdk_budget.work(16384)
        with self.assertRaises(reader.Refusal) as failure: job.prepare(analyzer_inputs=True)
        self.assertEqual(failure.exception.reason, 'output_limit')
        self.assertNotIn(b'work/policy.sb', job.grant._records)
        job.cleanup()
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_support_exact_64k_aggregate_is_charged_and_completely_retired(self):
        owner, job, parent, body = self.support_workspace(nested=True, body=b'h' * 32768,
                                                         extra=b's' * 16384, text='m' * 16384)
        job.prepare()
        self.assertEqual(owner.sdk_budget.source_bytes, 65536)
        self.assertEqual((Path(job.root) / 'source/lib/second.dart').read_bytes(), b's' * 16384)
        with self.assertRaises(reader.Refusal):
            owner.sdk_budget.source(1, captured_support=True)
        job.cleanup()
        self.assertEqual({path for path, _ in job._retirements}, set(job.grant._records))
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_support_precharged_aggregate_refuses_before_first_output(self):
        owner, job, parent, _ = self.support_workspace(body=b'h' * 32768,
                                                      extra=b's' * 16384, text='m' * 16384)
        owner.sdk_budget.source(1)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No over-budget output')):
            with self.assertRaises(reader.Refusal) as failure: job.prepare()
        self.assertEqual(failure.exception.reason, 'output_limit')
        self.assertIsNone(job.grant._child)
        job.cleanup()
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_support_over_64k_manifest_refuses_before_acquiring_peer_bytes(self):
        owner, sdk, previous, parent, manifest, _ = self.support_preparation(
            body=b'h' * 32768, extra=b's' * 16385, text='m' * 16384)
        with patch.object(owner, 'group_entry', side_effect=AssertionError('No peer acquisition')):
            with self.assertRaises(ValueError): owner.acquire_captured_support(manifest, sdk)
        self.assertIsNone(previous.grant._child)
        previous.cleanup()
        self.assertFalse(owner.fds)

    def test_changed_staged_peer_preserves_uncertain_outputs_instead_of_deleting(self):
        owner, job, parent, _ = self.support_workspace(nested=True)
        job.prepare()
        peer = Path(job.root) / 'source/lib/src/helper.dart'
        peer.chmod(0o600)
        peer.write_bytes(b'foreign changed peer must survive')
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal) as failure: job.cleanup()
        self.assertEqual(failure.exception.reason, 'cleanup_uncertain')
        self.assertEqual(peer.read_bytes(), b'foreign changed peer must survive')
        self.assertEqual((parent / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

    def test_nested_support_workspace_preserves_literal_selected_path_and_budget(self):
        owner, job, parent, body = self.support_workspace(nested=True, body=b'x' * 32768,
                                                         text='x' * 16384)
        job.prepare()
        self.assertTrue(job.source_path.endswith('/source/lib/src/main.dart'))
        self.assertEqual(Path(job.source_path).read_bytes(), b'x' * 16384)
        self.assertEqual((Path(job.root) / 'source/lib/src/helper.dart').read_bytes(), body)
        self.assertEqual(owner.sdk_budget.source_bytes, 49152)
        self.assertIn(b'source/lib/src', job.grant._records)
        job.cleanup()
        self.assertEqual({path for path, _ in job._retirements}, set(job.grant._records))
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_support_write_unknown_prefix_is_charged_and_all_outputs_retired(self):
        owner, job, parent, body = self.support_workspace(nested=True)
        write = os.write
        def fail(fd, value):
            if value == body:
                write(fd, value[:1])
                raise OSError('unknown peer write completion')
            return write(fd, value)
        with patch.object(os, 'write', fail):
            with self.assertRaises(OSError): job.prepare()
        self.assertEqual(owner.sdk_budget.source_bytes, len(body))
        job.cleanup()
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_support_stop_after_peer_seal_drains_owned_outputs_without_input_reopen(self):
        owner, job, parent, body = self.support_workspace(nested=True)
        stage = job._source_file
        def stop(relative, source):
            stage(relative, source)
            self.fixture.c._stop_requested = True
        with patch.object(job, '_source_file', stop):
            with self.assertRaises(reader.Refusal): job.prepare()
        with self.assertRaises(reader.Refusal) as failure: job.cleanup()
        self.assertEqual(failure.exception.reason, 'stopped')
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_support_workspace_catalogs_seals_and_retires_every_source(self):
        owner, sdk, previous, parent, manifest, body = self.support_preparation()
        data = json.loads(previous.raw)
        data.update(version=2, diagnostics_profile=diagnostics.SUPPORT_PROFILE,
                    support_manifest=manifest)
        keys = list(diagnostics.DIAGNOSTICS_KEYS)
        keys.insert(keys.index('source_verified'), 'support_manifest')
        raw = reader.canonical({key:data[key] for key in keys})
        owner._workspace_manager = None
        job = diagnostics.NonexecutingJobWorkspace(previous.grant, sdk, raw, comparison, reader)
        job.prepare()
        self.assertEqual(Path(job.source_path).read_bytes(), data['replacement'].encode())
        peer = Path(job.root) / 'source/lib/helper.dart'
        self.assertEqual(peer.read_bytes(), body)
        self.assertEqual(peer.stat().st_mode & 0o777, 0o400)
        self.assertIn(b'source/lib/helper.dart', job.grant._records)
        self.assertEqual(owner.sdk_budget.source_bytes, len(body) + len(data['replacement'].encode()))
        self.assertEqual(list(Path(job.work_path).iterdir()), [])
        job.fence()
        job.cleanup()
        self.assertEqual({path for path, _ in job._retirements}, set(job.grant._records))
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds)

    def test_unknown_support_peer_refuses_before_any_workspace_staging(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        manifest = dict(version=1, selected_path=owner.intent['path'],
                        selected_byte_length=len(data['replacement'].encode()),
                        files=[dict(path='lib/helper.dart', byte_length=12, sha256='a' * 64)])
        data['version'] = 2
        data['diagnostics_profile'] = diagnostics.SUPPORT_PROFILE
        keys = list(diagnostics.DIAGNOSTICS_KEYS)
        keys.insert(keys.index('source_verified'), 'support_manifest')
        data['support_manifest'] = reader.canonical(manifest)
        raw = reader.canonical({key:data[key] for key in keys})
        owner._workspace_manager = None
        try:
            with patch.object(os, 'mkdir', side_effect=AssertionError('No partial staging')):
                with self.assertRaises(reader.Refusal) as failure:
                    diagnostics.NonexecutingJobWorkspace(grant, sdk, raw, comparison, reader)
            self.assertEqual(failure.exception.reason, 'input_changed')
            self.assertIsNone(owner._workspace_manager)
            self.assertEqual(owner.sdk_budget.source_bytes, 0)
            self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        finally:
            owner._workspace_manager = job
            job.cleanup()
        self.assertFalse(owner.fds)

    def test_source_short_zero_and_unknown_prefix_writes(self):
        for outcome in ('short', 'zero', 'unknown'):
            with self.subTest(outcome=outcome):
                owner, sdk, grant, job, parent, data = self.preparation()
                body = data['replacement'].encode()
                write = os.write
                def changed(fd, value):
                    if value != body: return write(fd, value)
                    if outcome == 'zero': return 0
                    if outcome == 'short': return write(fd, value[:1])
                    write(fd, value[:1])
                    raise OSError('prefix was written')
                with patch.object(os, 'write', changed):
                    if outcome == 'short':
                        job.prepare()
                        self.assertEqual(Path(job.source_path).read_bytes(), body)
                    else:
                        with self.assertRaises((OSError, reader.Refusal)): job.prepare()
                self.assertEqual(owner.sdk_budget.source_bytes, 0 if outcome == 'zero' else len(body))
                job.cleanup()
                self.assertFalse(owner.fds)
                self.assertEqual([p.name for p in parent.iterdir()], ['transport'])

    def test_stop_and_deadline_at_each_creation_drains_known_outputs(self):
        for signal in ('stop', 'deadline'):
            for target in (1, 3, 5, 6, 9):
                with self.subTest(signal=signal, phase=target):
                    owner, sdk, grant, job, parent, _ = self.preparation()
                    mkdir = os.mkdir
                    count = []
                    def interrupted(*args, **kwargs):
                        mkdir(*args, **kwargs)
                        count.append(True)
                        if len(count) == target:
                            if signal == 'stop': self.fixture.c._stop_requested = True
                            else: owner.deadline = 0
                    # A signal after mkdir but before identity registration is
                    # deliberately uncertain, not a falsely claimed known tree.
                    self.expected_uncertain.add(id(owner))
                    try:
                        with patch.object(os, 'mkdir', interrupted):
                            with self.assertRaises(reader.Refusal) as error: job.prepare()
                        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                        with self.assertRaises(reader.Refusal) as error: job.cleanup()
                        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                    finally: self.fixture.c._stop_requested = False
                    self.assertFalse(owner.fds)
                    self.assertTrue((parent / 'asg-linked-workspace').exists())

    def test_removed_role_reappearance_refuses_and_preserves_foreign_replacement(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        rmdir = os.rmdir
        def reappeared(name, *args, **kwargs):
            rmdir(name, *args, **kwargs)
            if name == b'work': os.mkdir(name, 0o700, *args, **kwargs)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'rmdir', reappeared):
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertTrue(Path(job.work_path).is_dir())
        self.assertFalse(owner.fds)

    def test_bootstrap_retarget_at_last_removal_is_uncertain_even_on_stop(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        rmdir = os.rmdir
        retained = parent.with_name(parent.name + '-held')
        def retarget(name, *args, **kwargs):
            rmdir(name, *args, **kwargs)
            if name == grant._child:
                parent.rename(retained)
                parent.mkdir(mode=0o700)
                (parent / 'foreign').write_bytes(b'keep')
                self.fixture.c._stop_requested = True
        self.expected_uncertain.add(id(owner))
        try:
            with patch.object(os, 'rmdir', retarget):
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
            self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        finally: self.fixture.c._stop_requested = False
        self.assertEqual((parent / 'foreign').read_bytes(), b'keep')
        self.assertEqual((retained / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

    def test_source_work_slot_and_workspace_replacements_never_adopted(self):
        for relative in ('source/lib/main.dart', 'work', 'sdk-slot', ''):
            with self.subTest(role=relative):
                owner, sdk, grant, job, parent, _ = self.preparation()
                job.prepare()
                original = Path(job.root) / relative
                retained = original.with_name(original.name + '-retained')
                original.parent.chmod(0o700)
                original.rename(retained)
                if relative.endswith('.dart'):
                    original.write_bytes(b'foreign body')
                else:
                    original.mkdir(mode=0o700)
                    (original / 'foreign').write_bytes(b'foreign body')
                self.expected_uncertain.add(id(owner))
                with self.assertRaises(reader.Refusal) as error: job.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue(retained.exists()); self.assertTrue(original.exists())
                self.assertFalse(owner.fds)

    def test_sdk_source_and_work_catalogs_share_global_entry_fences(self):
        for mutation in ('sdk', 'source'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            job.prepare()
            catalog = job.verify_catalogs
            def changed():
                catalog()
                path = self.sdk / 'lib/core.dart' if mutation == 'sdk' else Path(job.source_path)
                path.chmod(0o600)
                path.write_bytes(b'late change')
            with patch.object(job, 'verify_catalogs', changed):
                with self.assertRaises(reader.Refusal): job.fence()
            if mutation == 'source': self.expected_uncertain.add(id(owner))
            with self.assertRaises(reader.Refusal): job.cleanup()
            self.assertFalse(owner.fds)

    def test_source_known_hardlink_refuses_before_any_payload_write(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        peer = parent / 'source-peer'
        opened, writes = [], []
        original_open, original_write = os.open, os.write
        def linked(name, flags, *args, **kwargs):
            fd = original_open(name, flags, *args, **kwargs)
            if name == b'main.dart' and flags & os.O_CREAT:
                os.link(name, peer, src_dir_fd=kwargs['dir_fd'], follow_symlinks=False)
                opened.append(fd)
            return fd
        def written(fd, body):
            writes.append(len(body))
            return original_write(fd, body)
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'open', linked), patch.object(os, 'write', written):
            with self.assertRaises(reader.Refusal) as error: job.prepare()
        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertTrue(opened)
        self.assertEqual(writes, [])
        self.assertEqual(peer.read_bytes(), b'')
        with self.assertRaises(reader.Refusal): job.cleanup()
        self.assertEqual(peer.read_bytes(), b'')
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_source_hardlink_and_symlink_refuse_without_touching_target(self):
        for linked in ('hard', 'symbolic'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            job.prepare()
            path = Path(job.source_path)
            target = parent / 'keep-target'
            target.write_bytes(b'keep')
            path.chmod(0o600)
            if linked == 'hard': os.link(path, parent / 'keep-link')
            else:
                path.parent.chmod(0o700)
                path.unlink()
                path.symlink_to(target)
            self.expected_uncertain.add(id(owner))
            with self.assertRaises(reader.Refusal): job.cleanup()
            self.assertEqual(target.read_bytes(), b'keep')
            self.assertFalse(owner.fds)

    def test_acquired_identity_failure_and_uncertain_close_attempt_all(self):
        for phase in ('source-fstat', 'close'):
            owner, sdk, grant, job, parent, _ = self.preparation()
            self.expected_uncertain.add(id(owner))
            if phase == 'source-fstat':
                open_, fstat = os.open, os.fstat
                target = []
                def opened(name, flags, *args, **kwargs):
                    fd = open_(name, flags, *args, **kwargs)
                    if name == b'main.dart' and flags & os.O_CREAT:
                        retain_fixture_fd(self, fd, reader.signature(fstat(fd))[:2])
                        target.append(fd)
                    return fd
                def failed(fd):
                    if target and fd == target[0] and owner.fds.get(fd, 'absent') is None:
                        raise OSError('post-acquisition identity failed')
                    return fstat(fd)
                with patch.object(os, 'open', opened), patch.object(os, 'fstat', failed):
                    with self.assertRaises(reader.Refusal) as error: job.prepare()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                with self.assertRaises(reader.Refusal): job.cleanup()
                self.assertEqual(len(target), 1)
                assert_quarantined(self, owner, {target[0]: None})
            else:
                job.prepare()
                close = os.close
                chosen, fired = next(iter(owner.fds)), []
                identity = owner.fds[chosen]
                self.assertIsNotNone(identity)
                def uncertain(fd):
                    close(fd)
                    if fd == chosen and not fired:
                        fired.append(True); raise OSError('uncertain close')
                with patch.object(os, 'close', uncertain):
                    with self.assertRaises(reader.Refusal) as error: job.cleanup()
                self.assertEqual(error.exception.reason, 'cleanup_uncertain')
                self.assertTrue(fired)
                assert_quarantined(self, owner, {chosen: identity})

    def test_descriptor_census_noninheritance_and_global_128_limit(self):
        def census():
            with os.scandir('/dev/fd') as scan: return len(tuple(scan)) - 1
        baseline = census()
        owner, sdk, grant, job, parent, _ = self.preparation()
        acquired = owner.acquired
        peaks = []
        def checked(fd):
            self.assertFalse(os.get_inheritable(fd))
            result = acquired(fd)
            charge = diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans)
            self.assertLessEqual(census(), charge); self.assertLessEqual(charge, 128)
            peaks.append(charge)
            return result
        with patch.object(owner, 'acquired', checked):
            job.prepare(); job.cleanup()
        self.assertTrue(peaks); self.assertEqual(census(), baseline)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)



    def test_cleanup_signals_every_removal_phase_and_final_clock_clear_success(self):
        for phase in ('chmod', 'unlink', 'rmdir', 'close', 'final-clock'):
            for signal in ('stop', 'deadline'):
                with self.subTest(phase=phase, signal=signal):
                    owner, sdk, grant, job, parent, _ = self.preparation()
                    job.prepare()
                    fired = []
                    def latch():
                        if fired: return
                        fired.append(True)
                        if signal == 'stop': self.fixture.c._stop_requested = True
                        else: owner.deadline = 0
                    if phase == 'final-clock':
                        clock = time.monotonic
                        def late():
                            if owner._closed: latch()
                            return clock()
                        patcher = patch.object(time, 'monotonic', late)
                    elif phase == 'close':
                        close = owner.finish_cleanup
                        def ended(): close(); latch()
                        patcher = patch.object(owner, 'finish_cleanup', ended)
                    else:
                        attribute = {'chmod': 'fchmod', 'unlink': 'unlink', 'rmdir': 'rmdir'}[phase]
                        action = getattr(os, attribute)
                        def action_then_signal(*args, **kwargs):
                            result = action(*args, **kwargs); latch(); return result
                        patcher = patch.object(os, attribute, action_then_signal)
                    try:
                        with patcher:
                            with self.assertRaises(reader.Refusal) as error: job.cleanup()
                        self.assertEqual(error.exception.reason, 'stopped' if signal == 'stop' else 'deadline')
                    finally: self.fixture.c._stop_requested = False
                    self.assertTrue(fired)
                    self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
                    self.assertFalse(owner.fds); self.assertFalse(owner.scans)

    def test_role_cleanup_cannot_close_manager_early(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        with patch.object(owner, 'finish_cleanup', side_effect=AssertionError('No role close')):
            for role in (grant, job._sdk_grant):
                with self.assertRaises(reader.Refusal) as error: role.cleanup()
                self.assertEqual(error.exception.reason, 'invalid_output')
        job.fence(); job.cleanup()
        self.assertFalse(owner.fds)

    def test_source_first_overflow_and_lone_surrogate_are_premkdir(self):
        owner, sdk, grant, job, parent, data = self.preparation()
        with patch.object(os, 'mkdir', side_effect=AssertionError('No invalid-text mkdir')):
            for replacement in ('x' * 16385, '\ud800'):
                with self.assertRaises((ValueError, UnicodeError, reader.Refusal)):
                    diagnostics.NonexecutingJobWorkspace(grant, sdk,
                        reader.canonical({**data, 'replacement': replacement}), comparison, reader)
            owner.sdk_budget.source(16384)
            with self.assertRaises(reader.Refusal) as error: owner.sdk_budget.source(1)
            self.assertEqual(error.exception.reason, 'output_limit')
            self.assertEqual(owner.sdk_budget.source_bytes, 16384)
        job.cleanup()


    def test_actual_128_descriptor_cap_refuses_before_workspace_creation(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        while True:
            try: owner.open('/dev/null', os.O_RDONLY | os.O_NOFOLLOW)
            except reader.Refusal as error:
                self.assertEqual(error.reason, 'descriptor_limit'); break
        self.assertEqual(diagnostics.BASELINE_FDS + len(owner.fds) + len(owner.scans), 128)
        with os.scandir('/dev/fd') as scan: actual = len(tuple(scan)) - 1
        self.assertLessEqual(actual, 128)
        with patch.object(os, 'mkdir', side_effect=AssertionError('No over-budget mkdir')):
            with self.assertRaises(reader.Refusal) as error: job.prepare()
            self.assertEqual(error.exception.reason, 'descriptor_limit')
        self.expected_uncertain.add(id(owner))
        with self.assertRaises(reader.Refusal) as error: job.cleanup()
        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual([p.name for p in parent.iterdir()], ['transport'])
        self.assertFalse(owner.fds); self.assertFalse(owner.scans)


    def test_last_retired_endpoint_stat_retarget_refuses_cleanup_confirmation(self):
        owner, sdk, grant, job, parent, _ = self.preparation()
        job.prepare()
        stat_ = os.stat
        calls = []
        retained = parent.with_name(parent.name + '-last-held')
        def retarget(name, *args, **kwargs):
            try: return stat_(name, *args, **kwargs)
            except FileNotFoundError:
                if name == grant._child and kwargs.get('dir_fd') == grant.fd and job._removed:
                    calls.append(True)
                    if len(calls) == 6:
                        parent.rename(retained)
                        parent.mkdir(mode=0o700)
                        (parent / 'foreign').write_bytes(b'keep')
                raise
        self.expected_uncertain.add(id(owner))
        with patch.object(os, 'stat', retarget):
            with self.assertRaises(reader.Refusal) as error: job.cleanup()
        self.assertEqual(error.exception.reason, 'cleanup_uncertain')
        self.assertEqual(len(calls), 6)
        self.assertEqual((parent / 'foreign').read_bytes(), b'keep')
        self.assertEqual((retained / 'transport').read_bytes(), b'caller-owned transport')
        self.assertFalse(owner.fds)

@unittest.skipUnless(sys.platform == 'darwin', 'Mac retained bootstrap identity')
class BootstrapSnapshotTests(unittest.TestCase):
    setUp = SdkAcquisitionTests.setUp
    make_sdk = SdkAcquisitionTests.make_sdk
    sdk_wire = SdkAcquisitionTests.sdk_wire
    names = ('imported_linked_dart_diagnostics.py', 'imported_linked_commit_edit_comparison.py',
             'imported_linked_commit_copy_recheck.py', 'prepare_self_candidate.py')

    def fixture_launch(self):
        self.case = getattr(self, 'case', 0) + 1
        root = self.fixture.f.base / ('bootstrap-' + str(self.case))
        root.mkdir(mode=0o700)
        sources = {}
        for name in self.names:
            body = Path(__file__).with_name(name).read_bytes()
            (root / name).write_bytes(body)
            sources[name] = body
        raw = reader.canonical(self.sdk_wire()).encode('utf-8')
        (root / 'request.json').write_bytes(raw)
        info = root.stat()
        context = dict(version=1, scope='asg-linked-sdk-bootstrap-launch', root=str(root),
            device=info.st_dev, inode=info.st_ino, nonce='a' * 32,
            request_sha256=hashlib.sha256(raw).hexdigest(), request_byte_length=len(raw),
            assets=[dict(name=name, byte_length=len(body), sha256=hashlib.sha256(body).hexdigest())
                    for name, body in sources.items()], budget_ms=30000)
        return root, context

    def run_launch(self, root, context, *, stage=None, mutate=None, raw_context=None, nonce=None, digest=None, dispatch_raw=None):
        import builtins
        import signal
        code = bootstrap_entry_source('importedLinkedDartBootstrapEntry')
        namespace = {'__name__': 'asg_inline_test'}
        handler, dispatched, loaded, opened = [], [], [], []
        output, errors = io.StringIO(), io.StringIO()
        exec_, compile_, open_, read_ = builtins.exec, builtins.compile, os.open, os.read
        close_, fstat_, link_, unlink_, dup_ = os.close, os.fstat, os.link, os.unlink, os.dup
        previous = {name: module for name, module in sys.modules.items() if name.startswith('asg_snapshot_')}
        def event(name):
            if mutate is not None: mutate(name, namespace)
            if name == stage: handler[0](signal.SIGTERM, None)
        def install(sig, callback):
            handler.append(callback)
            event('handler')
        def opening(name, flags, *args, **kwargs):
            if namespace.get('_candidate', [None])[0] is not None:
                if name in (*self.names, 'request.json', 'sdk-session') or str(name).startswith(str(root)):
                    producer = namespace.get('_producer')
                    owner = getattr(producer, 'owner', None)
                    parent = kwargs.get('dir_fd')
                    allowed = (name in (*self.names, 'request.json', 'sdk-session')
                        and owner is not None and parent in owner.fds
                        and not flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC)
                        and reader.signature(os.fstat(parent))[:2] ==
                            (context['device'], context['inode']))
                    if not allowed: raise AssertionError('No bootstrap code/request path fallback')
            result = open_(name, flags, *args, **kwargs)
            opened.append((name, result))
            event('open:' + str(name))
            return result
        def reading(fd, count):
            value = read_(fd, count)
            name = next((str(name) for name, held in reversed(opened) if held == fd), '')
            event('read:' + name)
            if namespace.get('_candidate', [None])[0] is not None and name in (*self.names, 'request.json', 'sdk-session'):
                event('transport-read:' + name)
            return value
        def duplicating(fd):
            producer = namespace.get('_producer')
            if producer is not None and fd == namespace.get('_root') and producer.owner is not None:
                event('transport-dup-before')
                value = dup_(fd)
                namespace['_test_owned_duplicate'] = value
                event('transport-dup-after')
                return value
            return dup_(fd)
        def closing(fd):
            name = next((str(name) for name, held in reversed(opened) if held == fd), '')
            event('close-before:' + name)
            producer = namespace.get('_producer')
            owner = getattr(producer, 'owner', None)
            transport = getattr(owner, '_bootstrap_transport', None)
            owned_transport = transport is not None and fd == transport.fd
            if owned_transport: event('transport-owned-close-before')
            if name == str(root): event('root-close-before')
            result = close_(fd)
            event('close-after:' + name)
            if owned_transport: event('transport-owned-close-after')
            if name == str(root): event('root-close-after')
            return result
        def identity(fd):
            if namespace.get('_fds', {}).get(fd, 'missing') is None:
                name = next((str(name) for name, held in reversed(opened) if held == fd), '')
                event('acquired-fstat:' + name)
            producer = namespace.get('_producer')
            owner = getattr(producer, 'owner', None)
            if (owner is not None and fd == namespace.get('_test_owned_duplicate')
                    and owner.fds.get(fd, 'missing') is None):
                event('transport-acquired-fstat')
            return fstat_(fd)
        def linking(*args, **kwargs):
            event('link-before')
            value = link_(*args, **kwargs)
            event('link-after')
            return value
        def unlinking(*args, **kwargs):
            event('unlink-before')
            value = unlink_(*args, **kwargs)
            event('unlink-after')
            return value
        def compiling(source, filename, *args, **kwargs):
            if str(filename).startswith('<asg-snapshot:'):
                event('compile:' + str(filename))
            return compile_(source, filename, *args, **kwargs)
        def executing(source, globals_=None, locals_=None):
            filename = getattr(source, 'co_filename', '')
            snapshot = str(filename).startswith('<asg-snapshot:')
            if snapshot: event('exec-before:' + filename)
            result = exec_(source, globals_, locals_)
            if snapshot:
                loaded.append(filename)
                module = sys.modules[globals_['__name__']]
                if hasattr(module, '_bundled'):
                    module._bundled = lambda *a, **k: (_ for _ in ()).throw(AssertionError('No path fallback'))
                if globals_['__name__'] == 'asg_snapshot_imported_linked_dart_diagnostics':
                    runner = module.run_sdk_review_snapshot
                    def dispatch(*args, **kwargs):
                        event('dispatch')
                        dispatched.append(True)
                        if dispatch_raw is not None:
                            args = (dispatch_raw, *args[1:])
                        return runner(*args, **kwargs)
                    module.run_sdk_review_snapshot = dispatch
                event('exec-after:' + filename)
            return result
        try:
            with patch.object(sys, 'argv', ['-c', raw_context if raw_context is not None else reader.canonical(context),
                         nonce if nonce is not None else context['nonce'],
                         digest if digest is not None else context['request_sha256']]), \
                 patch.object(signal, 'signal', install), patch.object(os, 'setsid'), \
                 patch.object(sys, 'stdout', output), patch.object(sys, 'stderr', errors), \
                 patch.object(os, 'open', opening), patch.object(os, 'read', reading), \
                 patch.object(os, 'close', closing), patch.object(os, 'fstat', identity), patch.object(os, 'dup', duplicating), \
                 patch.object(os, 'link', linking), patch.object(os, 'unlink', unlinking), \
                 patch.object(builtins, 'compile', compiling), patch.object(builtins, 'exec', executing):
                with self.assertRaises(SystemExit) as exit_: exec_(code, namespace)
            self.assertEqual(len(handler), 1, 'Sticky bridge must never be replaced by a module/runner')
            return exit_.exception.code, output.getvalue(), errors.getvalue(), namespace, dispatched, loaded
        finally:
            for name in tuple(sys.modules):
                if name.startswith('asg_snapshot_'): del sys.modules[name]
            sys.modules.update(previous)

    def test_workspace_launch_labels_and_replays_never_mint_creator_authority(self):
        for mode in ('current-labels', 'restored-json', 'stale-inode', 'symlink',
                     'foreign-entry', 'same-root', 'boolean-device'):
            with self.subTest(mode=mode):
                root, context = self.fixture_launch()
                root = root.rename(root.parent / ('transport-fresh' + str(self.case)))
                context['root'] = str(root)
                workspace = root.parent / ('workspace-parent-fresh' + str(self.case))
                workspace.mkdir(mode=0o700)
                info = workspace.stat()
                reviewed = self.sdk_wire()
                data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
                    diagnostics_profile=diagnostics.PROFILE, sdk_review_request=reader.canonical(reviewed),
                    sdk_review_receipt_sha256='d' * 64,
                    sdk_identity=reader.canonical(dict(root=str(self.sdk), version='3.10.0',
                        runtime_sha256='a' * 64, analyzer_sha256='b' * 64,
                        library_manifest_sha256='c' * 64, library_files=1, library_bytes=0)),
                    replacement=(self.fixture.copy / 'lib/main.dart').read_bytes().decode(), run_id='f' * 32,
                    source_verified=False, project_verified=False,
                    mutation_authorized=False, execution_authorized=False)
                body = reader.canonical(data)
                diagnostics.diagnostics_request(body, comparison, reader)  # Valid supplied-data request.
                (root / 'request.json').write_text(body)
                context.update(version=2, scope='imported-linked-dart-workspace-launch',
                    request_byte_length=len(body.encode()), request_sha256=hashlib.sha256(body.encode()).hexdigest(),
                    workspace_root=str(workspace), workspace_device=info.st_dev, workspace_inode=info.st_ino)
                if mode == 'stale-inode': context['workspace_inode'] += 1
                elif mode == 'symlink':
                    alias = workspace.with_name(workspace.name + 'alias')
                    alias.symlink_to(workspace, target_is_directory=True)
                    context['workspace_root'] = str(alias)
                elif mode == 'foreign-entry': (workspace / 'foreign').write_bytes(b'keep')
                elif mode == 'same-root':
                    context.update(workspace_root=str(root), workspace_device=context['device'], workspace_inode=context['inode'])
                elif mode == 'boolean-device': context['workspace_device'] = True
                if mode == 'restored-json': context = json.loads(reader.canonical(context))
                def snapshot():
                    return {str(path): (reader.signature(path.lstat()),
                        path.read_bytes() if path.is_file() and not path.is_symlink() else
                        os.readlink(path) if path.is_symlink() else None)
                        for path in root.parent.iterdir() if path in (root, workspace) or path.is_symlink()} | {
                        str(path): (reader.signature(path.lstat()), path.read_bytes())
                        for parent in (root, workspace) for path in parent.iterdir() if path.is_file()}
                before = snapshot()
                opens = []
                def observe(event, state):
                    if event.startswith('open:'): opens.append(event)
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=observe)
                self.assertEqual((code, output, errors), (2, '', 'Linked SDK bootstrap unavailable.\n'))
                self.assertFalse(opens); self.assertFalse(dispatched); self.assertFalse(loaded)
                self.assertFalse(state['_fds']); self.assertIsNone(state['_root'])
                self.assertNotIn('_producer', state)
                self.assertEqual(snapshot(), before)
                self.assertFalse((root / 'sdk-session').exists())
                self.assertFalse((workspace / 'asg-linked-workspace').exists())

    def test_original_sdk_snapshots_cannot_relabel_diagnostic_data_into_execution(self):
        # Valid snapshot/module provenance remains SDK-review-only. A supplied
        # diagnostic wire must not acquire the original producer or start work.
        wire = SdkWirePureTests()
        wire.setUp()
        self.addCleanup(wire.doCleanups)
        for data in (wire.diagnostic_wire(), wire.support_wire()):
            with self.subTest(version=data['version']):
                root, context = self.fixture_launch()
                before = {name: (root / name).read_bytes()
                          for name in ('request.json', *self.names)}
                raw = reader.canonical(data)
                code, output, errors, state, dispatched, loaded = self.run_launch(
                    root, context, dispatch_raw=raw)
                self.assertEqual(code, 2)
                self.assertEqual(errors, '')
                self.assertEqual(dispatched, [True])
                self.assertEqual(len(loaded), 4)
                result = json.loads(output)
                self.assertEqual((result['status'], result['reason']),
                                 ('unavailable', 'unavailable'))
                self.assertEqual(result['request_sha256'], hashlib.sha256(raw.encode()).hexdigest())
                self.assertEqual(result['diagnostics_profile'], data['diagnostics_profile'])
                self.assertFalse(result['execution_authorized'])
                self.assertEqual(result['diagnostics'], [])
                self.assertIsNone(state['_producer'].owner)
                self.assertFalse(state['_fds'])
                self.assertFalse(state['_uncertain'])
                self.assertEqual({name: (root / name).read_bytes()
                                  for name in before}, before)
                self.assertFalse((root / 'asg-linked-workspace').exists())

    def test_actual_four_modules_review_from_snapshots_with_every_path_fallback_forbidden(self):
        root, context = self.fixture_launch()
        before = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
        self.assertEqual((code, errors), (0, ''))
        self.assertEqual(json.loads(output)['status'], 'reviewed')
        self.assertEqual(len(loaded), 4); self.assertEqual(dispatched, [True])
        self.assertFalse(state['_fds']); self.assertFalse(state['_uncertain'])
        after = {str(p): p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        after.pop(str(root / 'sdk-session'))
        self.assertEqual(after, before)

    def test_each_captured_file_link_size_truncate_and_change_refuses_before_marker_or_exec(self):
        for name in ('request.json', *self.names):
            for fault in ('symlink', 'hardlink', 'directory', 'oversize', 'truncate', 'changed-read'):
                with self.subTest(name=name, fault=fault):
                    root, context = self.fixture_launch()
                    file = root / name
                    external = self.fixture.f.base / ('target-' + str(self.case))
                    retained_body = file.read_bytes()
                    external.write_bytes(retained_body)
                    if fault == 'symlink': file.unlink(); file.symlink_to(external)
                    elif fault == 'hardlink': file.unlink(); os.link(external, file)
                    elif fault == 'directory': file.unlink(); file.mkdir()
                    elif fault == 'oversize': file.write_bytes(file.read_bytes() + b'x')
                    elif fault == 'truncate': file.write_bytes(file.read_bytes()[:-1])
                    fired = []
                    def mutate(event, state):
                        if fault == 'changed-read' and event == 'read:' + name and not fired:
                            fired.append(True)
                            body = file.read_bytes()
                            file.write_bytes(body[:-1] + bytes([body[-1] ^ 1]))
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertEqual(code, 2); self.assertEqual(output, '')
                    self.assertFalse(dispatched); self.assertFalse(loaded)
                    self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
                    self.assertEqual(external.read_bytes(), retained_body)

    def test_stop_every_capture_compile_exec_and_candidate_handoff(self):
        stages = ['handler', 'root-close-before', 'root-close-after', 'dispatch']
        stages += ['read:' + name for name in ('request.json', *self.names)]
        stages += [prefix + '<asg-snapshot:' + name[:-3] + '>'
                   for name in self.names for prefix in ('compile:', 'exec-before:', 'exec-after:')]
        for stage in stages:
            with self.subTest(stage=stage):
                root, context = self.fixture_launch()
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, stage=stage)
                self.assertEqual(code, 2)
                if output: self.assertEqual(json.loads(output)['reason'], 'stopped')
                self.assertTrue(state['_stopped'][0]); self.assertFalse(state['_fds'])
                if state['_candidate'][0] is not None:
                    self.assertTrue(state['_candidate'][0]._stop_requested)
                if stage not in ('dispatch', 'root-close-before', 'root-close-after'): self.assertFalse(dispatched)

    def test_original_root_retarget_and_wrong_context_never_creates_marker(self):
        for fault in ('identity', 'nonce', 'hash', 'budget', 'unknown', 'retarget'):
            root, context = self.fixture_launch()
            if fault == 'identity': context['inode'] += 1
            elif fault == 'nonce': context['nonce'] = '0' * 32
            elif fault == 'hash': context['request_sha256'] = '0' * 64
            elif fault == 'budget': context['budget_ms'] = True
            elif fault == 'unknown': context['extra'] = True
            moved = root.with_name(root.name + '-held')
            fired = []
            def mutate(event, state):
                if fault == 'retarget' and event == 'read:request.json' and not fired:
                    fired.append(True); root.rename(moved); root.mkdir(mode=0o700)
                    (root / 'foreign').write_bytes(b'keep')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual((code, output), (2, '')); self.assertFalse(dispatched); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
            if fault == 'retarget': self.assertEqual((root / 'foreign').read_bytes(), b'keep')



    def test_each_capture_acquired_identity_read_and_unknown_close_failure(self):
        for name in ('request.json', *self.names):
            for phase in ('acquired-fstat:', 'read:', 'close-after:'):
                with self.subTest(name=name, phase=phase):
                    root, context = self.fixture_launch()
                    fired = []
                    def mutate(event, state):
                        if event == phase + name and not fired:
                            fired.append(True)
                            raise OSError('injected capture phase fault')
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertTrue(fired); self.assertEqual(code, 2); self.assertEqual(output, '')
                    self.assertFalse(dispatched); self.assertFalse(loaded); self.assertFalse(state['_fds'])
                    self.assertFalse((root / 'sdk-session').exists())
                    if phase != 'read:':
                        self.assertTrue(state['_uncertain'])
                        self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')

    def test_marker_short_writes_retain_verified_prefix_and_positive_close(self):
        root, context = self.fixture_launch()
        captured, writes = [], []
        original_write = os.write
        def observe(name, state):
            if name == 'handler': captured.append(state)
        def short_write(fd, data):
            record = captured[0].get('_marker_output')
            if record is not None and fd == record['fd'] and not record['closed']:
                self.assertEqual(record['written'], len(writes))
                self.assertIsNone(record['stamp'], 'In-flight writes cannot reuse the old baseline')
                count = original_write(fd, data[:1]); writes.append(count)
                return count
            return original_write(fd, data)
        with patch.object(os, 'write', side_effect=short_write):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=observe)
        self.assertEqual((code, errors), (0, ''))
        record = state['_marker_output']
        self.assertGreater(len(writes), 1)
        self.assertEqual((record['written'], record['verified']), (len(state['marker']), len(state['marker'])))
        self.assertEqual(record['identity'], state['_marker_stamp'][:2])
        self.assertEqual(record['stamp'], state['_marker_stamp'])
        self.assertTrue(record['closed']); self.assertFalse(record['unknown']); self.assertTrue(record['synced'])
        self.assertEqual((root / 'sdk-session').read_bytes(), state['marker'])
        for key in ('link_attempted', 'linked', 'unlink_attempted', 'unlinked', 'published'):
            self.assertTrue(record[key])
        self.assertEqual(record['published_stamp'], state['_capture_records']['sdk-session'][0])

    def test_marker_stop_after_write_ack_retains_progress_before_validation(self):
        root, context = self.fixture_launch()
        captured = []
        original_write = os.write
        def observe(name, state):
            if name == 'handler': captured.append(state)
        def write_then_stop(fd, data):
            count = original_write(fd, data[:1])
            captured[0]['_stop']()
            return count
        with patch.object(os, 'write', side_effect=write_then_stop):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=observe)
        record = state['_marker_output']
        self.assertEqual((code, output), (2, ''))
        self.assertEqual((record['written'], record['verified']), (1, 0))
        self.assertIsNone(record['stamp']); self.assertTrue(record['unknown']); self.assertTrue(record['closed'])
        self.assertFalse(loaded); self.assertFalse(dispatched)
        self.assertEqual((root / 'sdk-session.pending').read_bytes(), state['marker'][:1])
        self.assertFalse((root / 'sdk-session').exists())

    def test_marker_ambiguous_write_never_adopts_unacknowledged_bytes(self):
        for mode in ('lost-return', 'oversized-return'):
            with self.subTest(mode=mode):
                root, context = self.fixture_launch()
                original_write = os.write
                def unknown_write(fd, data):
                    original_write(fd, data[:1])
                    if mode == 'lost-return': raise OSError('Native write acknowledgement lost')
                    return len(data) + 1
                with patch.object(os, 'write', side_effect=unknown_write):
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
                record = state['_marker_output']
                self.assertEqual((code, output), (2, ''))
                self.assertEqual((record['written'], record['verified']), (0, 0))
                self.assertIsNone(record['stamp']); self.assertTrue(record['unknown']); self.assertTrue(record['closed'])
                self.assertEqual((root / 'sdk-session.pending').stat().st_size, 1)
                self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(loaded); self.assertFalse(dispatched)

    def test_marker_publication_preserves_original_uid_gid_witness(self):
        import types
        for field in ('st_uid', 'st_gid'):
            with self.subTest(field=field):
                root, context = self.fixture_launch()
                captured, fired = [], []
                original_stat = os.stat
                def observe(name, state):
                    if name == 'handler': captured.append(state)
                def changed_owner(name, *args, **kwargs):
                    info = original_stat(name, *args, **kwargs)
                    if (captured and '_marker_stamp' in captured[0] and not fired
                            and name == 'sdk-session.pending' and kwargs.get('dir_fd') is not None):
                        fired.append(True)
                        fields = {key: getattr(info, key) for key in ('st_dev', 'st_ino', 'st_mode',
                            'st_nlink', 'st_size', 'st_mtime_ns', 'st_ctime_ns', 'st_uid', 'st_gid')}
                        fields[field] += 1
                        return types.SimpleNamespace(**fields)
                    return info
                with patch.object(os, 'stat', side_effect=changed_owner):
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=observe)
                self.assertTrue(fired); self.assertEqual((code, output), (2, ''))
                record = state['_marker_output']
                self.assertTrue(record['closed']); self.assertTrue(record['unknown'])
                self.assertFalse(record['link_attempted']); self.assertFalse(record['published'])
                self.assertFalse(loaded); self.assertFalse(dispatched)
                self.assertTrue((root / 'sdk-session.pending').exists()); self.assertFalse((root / 'sdk-session').exists())

    def test_marker_publication_lost_returns_never_adopt_visible_labels(self):
        for phase in ('link', 'unlink'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                original_link, original_unlink = os.link, os.unlink
                calls = []
                def unknown_link(*args, **kwargs):
                    original_link(*args, **kwargs)
                    calls.append(True)
                    raise OSError('Native link acknowledgement lost')
                def unknown_unlink(*args, **kwargs):
                    original_unlink(*args, **kwargs)
                    calls.append(True)
                    raise OSError('Native unlink acknowledgement lost')
                with patch.object(os, phase, side_effect=unknown_link if phase == 'link' else unknown_unlink):
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
                record = state['_marker_output']
                self.assertEqual((code, output), (2, ''))
                self.assertEqual(len(calls), 1, 'Unknown publication is never retried')
                self.assertTrue(record['closed']); self.assertTrue(record['unknown'])
                self.assertTrue(record['link_attempted']); self.assertEqual(record['linked'], phase == 'unlink')
                self.assertEqual(record['unlink_attempted'], phase == 'unlink'); self.assertFalse(record['unlinked'])
                self.assertFalse(record['published']); self.assertIsNone(record['published_stamp'])
                self.assertFalse(loaded); self.assertFalse(dispatched)
                self.assertTrue((root / 'sdk-session').exists(), 'Visible session does not replace native acknowledgement')
                self.assertEqual((root / 'sdk-session.pending').exists(), phase == 'link')

    def test_marker_nonempty_public_or_linked_initial_output_refuses_before_writes(self):
        for mode in ('nonempty', 'public', 'hardlink'):
            with self.subTest(mode=mode):
                root, context = self.fixture_launch()
                fired, writes = [], []
                original_write = os.write
                def mutate(name, state):
                    if name == 'open:sdk-session.pending' and not fired:
                        fired.append(True)
                        pending = root / 'sdk-session.pending'
                        if mode == 'nonempty': pending.write_bytes(b'foreign prefix')
                        if mode == 'public': pending.chmod(0o644)
                        if mode == 'hardlink': os.link(pending, root / 'foreign-link')
                def writing(fd, data):
                    writes.append(True)
                    return original_write(fd, data)
                with patch.object(os, 'write', side_effect=writing):
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(fired); self.assertFalse(writes)
                record = state['_marker_output']
                self.assertEqual((code, output), (2, ''))
                self.assertEqual((record['written'], record['verified']), (0, 0))
                self.assertTrue(record['unknown']); self.assertTrue(record['closed'])
                self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(loaded); self.assertFalse(dispatched)
                if mode == 'nonempty': self.assertEqual((root / 'sdk-session.pending').read_bytes(), b'foreign prefix')
                if mode == 'hardlink': self.assertTrue((root / 'foreign-link').exists())

    def test_stop_at_final_marker_identity_fence_precedes_publication_mutations(self):
        for phase in ('link', 'unlink'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                captured, fired, sessions = [], [], []
                original_stat = os.stat
                def observe(name, namespace):
                    if name == 'handler': captured.append(namespace)
                def stat_then_stop(name, *args, **kwargs):
                    info = original_stat(name, *args, **kwargs)
                    if not captured or '_marker_stamp' not in captured[0] or fired:
                        return info
                    if kwargs.get('dir_fd') is None: return info
                    if name == 'sdk-session' and info.st_nlink == 2:
                        sessions.append(True)
                    if ((phase == 'link' and name == 'sdk-session.pending' and info.st_nlink == 1)
                            or (phase == 'unlink' and name == 'sdk-session' and len(sessions) == 2)):
                        fired.append(True)
                        captured[0]['_stop']()
                    return info
                with patch.object(os, 'stat', side_effect=stat_then_stop):
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=observe)
                self.assertTrue(fired)
                self.assertEqual((code, output), (2, ''))
                self.assertFalse(loaded); self.assertFalse(dispatched)
                self.assertFalse(state['_fds']); self.assertIsNone(state['_root'])
                pending = root / 'sdk-session.pending'
                session = root / 'sdk-session'
                self.assertTrue(pending.exists(), 'Stop must preserve the not-yet-retired owned marker')
                record = state['_marker_output']
                self.assertFalse(record['published']); self.assertIsNone(record['published_stamp'])
                self.assertEqual(record['link_attempted'], phase == 'unlink')
                self.assertEqual(record['linked'], phase == 'unlink')
                self.assertFalse(record['unlink_attempted']); self.assertFalse(record['unlinked'])
                if phase == 'link':
                    self.assertFalse(session.exists(), 'Stop must precede publishing the session name')
                    self.assertEqual(pending.stat().st_nlink, 1)
                else:
                    self.assertTrue(session.exists())
                    self.assertEqual((pending.stat().st_ino, pending.stat().st_nlink),
                                     (session.stat().st_ino, 2))

    def test_marker_original_inode_checks_preserve_replacements_each_transition(self):
        for phase in ('close-after:sdk-session.pending', 'link-after', 'unlink-after'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                fired = []
                victim = root / ('sdk-session' if phase == 'unlink-after' else 'sdk-session.pending')
                def mutate(event, state):
                    if event == phase and not fired:
                        fired.append(True)
                        victim.unlink()
                        victim.write_bytes(b'foreign marker preserved')
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(fired); self.assertEqual((code, output), (2, ''))
                self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')
                self.assertEqual(victim.read_bytes(), b'foreign marker preserved')
                self.assertFalse(dispatched); self.assertFalse(loaded); self.assertFalse(state['_fds'])

    def test_deadline_and_postcapture_transport_change_use_original_snapshots_only(self):
        root, context = self.fixture_launch()
        fired = []
        def changed(event, state):
            if event == 'compile:<asg-snapshot:imported_linked_dart_diagnostics>' and not fired:
                fired.append(True)
                (root / 'request.json').write_bytes(b'changed after capture')
                (root / self.names[1]).write_bytes(b'raise AssertionError("NEVER EXECUTE")')
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=changed)
        self.assertEqual((code, errors), (2, ''))
        self.assertEqual(json.loads(output)['reason'], 'input_changed')
        self.assertTrue(fired); self.assertEqual(len(loaded), 4)
        # This is snapshot continuity only. Native postchecks MUST reject these
        # changed transport files, despite this worker using trusted originals.
        root, context = self.fixture_launch()
        def expired(event, state):
            if event == 'read:request.json': state['_deadline'] = 0
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=expired)
        self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
        self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])


    def test_context_exact_schema_and_independent_launch_bindings_before_any_open(self):
        root, context = self.fixture_launch()
        raw = reader.canonical(context)
        variants = [raw + '\n', raw.replace('{', '{"version":1,', 1),
                    json.dumps(context, indent=2), reader.canonical(dict(reversed(list(context.items())))),
                    'x' * 8193]
        for key, value in (('version', True), ('device', True), ('inode', 0), ('root', '/a/../b'),
                           ('request_byte_length', 65537), ('budget_ms', 0)):
            variants.append(reader.canonical({**context, key: value}))
        for key, value in (('name', 'foreign.py'), ('byte_length', True), ('byte_length', 1048577),
                           ('sha256', 'BAD'), ('extra', 'unexpected')):
            rows = [dict(row) for row in context['assets']]
            rows[0][key] = value
            variants.append(reader.canonical({**context, 'assets': rows}))
        for supplied in variants:
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, raw_context=supplied)
            self.assertEqual((code, output), (2, '')); self.assertFalse(dispatched); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
        for override in ({'nonce': 'b' * 32}, {'digest': 'c' * 64}):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, **override)
            self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists())


    def test_sdk_launch_rejects_cross_mode_and_malformed_labels_before_open(self):
        root, context = self.fixture_launch()
        variants = [
            {**context, 'scope': 'asg-linked-analysis-bootstrap-launch'},
            {**context, 'scope': context['scope'] + '\n'},
            {**context, 'mode': 'analysis'},
        ]
        for suffix in ('\n', '\r', '\r\n', '\u2028', '\u2029', ' ', '\x00'):
            for key in ('nonce', 'request_sha256'):
                variants.append({**context, key: context[key] + suffix})
                midpoint = len(context[key]) // 2
                variants.append({**context, key: context[key][:midpoint] + suffix + context[key][midpoint:]})
        for variant in variants:
            with self.subTest(scope=variant['scope'], nonce=variant['nonce'],
                              digest=variant['request_sha256'], mode=variant.get('mode')):
                opened = []
                def observed(event, state):
                    if event.startswith('open:'):
                        opened.append(event)
                # Pass matching argv labels: lexical refusal cannot rely only on
                # disagreement between the context and separate launch arguments.
                code, output, errors, state, dispatched, loaded = self.run_launch(
                    root, variant, mutate=observed)
                self.assertEqual((code, output), (2, ''))
                self.assertFalse(opened)
                self.assertFalse(dispatched)
                self.assertFalse(loaded)
                self.assertFalse(state['_fds'])
                self.assertFalse((root / 'sdk-session').exists())


    def test_utf8_privacy_and_literal_root_guards_before_markers_or_modules(self):
        for name in ('request.json', *self.names):
            with self.subTest(utf8=name):
                root, context = self.fixture_launch()
                body = (root / name).read_bytes()
                changed = b'\xff' + body[1:]
                (root / name).write_bytes(changed)
                digest = hashlib.sha256(changed).hexdigest()
                if name == 'request.json': context['request_sha256'] = digest
                else:
                    for row in context['assets']:
                        if row['name'] == name: row['sha256'] = digest
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
                self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
                self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
        for fault in ('privacy', 'case-alias'):
            root, context = self.fixture_launch()
            if fault == 'privacy': root.chmod(0o755)
            else: context['root'] = str(root.with_name(root.name.upper()))
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])


    def test_actual_startup_headroom_boundary_and_unknown_inventory_close(self):
        def census():
            with os.scandir('/dev/fd') as scan: return len(tuple(scan)) - 1
        baseline = census()
        held = []
        try:
            for _ in range(15 - baseline): held.append(os.open('/dev/null', os.O_RDONLY))
            root, context = self.fixture_launch()
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, errors), (0, ''))
            self.assertEqual(json.loads(output)['status'], 'reviewed')
            held.append(os.open('/dev/null', os.O_RDONLY))
            root, context = self.fixture_launch()
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, errors), (2, ''))
            self.assertEqual(json.loads(output)['reason'], 'descriptor_limit')
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
            held.append(os.open('/dev/null', os.O_RDONLY))
            root, context = self.fixture_launch()
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
            self.assertEqual((code, output), (2, '')); self.assertFalse(loaded)
            self.assertFalse((root / 'sdk-session').exists()); self.assertFalse(state['_fds'])
        finally:
            for fd in held: os.close(fd)
        self.assertEqual(census(), baseline)
        root, context = self.fixture_launch()
        scandir = os.scandir
        calls = []
        class UnknownClose:
            def __init__(self, scan): self.scan = scan
            def __iter__(self): return iter(self.scan)
            def close(self):
                self.scan.close()
                calls.append(True)
                if len(calls) == 1: raise OSError('closed with unknown acknowledgement')
        with patch.object(os, 'scandir', side_effect=lambda path: UnknownClose(scandir(path))):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
        self.assertEqual((code, output), (2, ''))
        self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')
        self.assertFalse(loaded); self.assertFalse((root / 'sdk-session').exists())
        self.assertEqual(len(calls), 1, 'Unknown scanner close must never be retried')
        self.assertFalse(dispatched); self.assertTrue(state['_uncertain'])
        self.assertEqual(census(), baseline)


    def test_stop_during_inventory_retirement_precedes_session_or_file_mutation(self):
        root, context = self.fixture_launch()
        scandir = os.scandir
        captured, session, closes = [], [], []
        def observe(name, namespace):
            if name == 'handler': captured.append(namespace)
        class StopOnClose:
            def __init__(self, scan): self.scan = scan
            def __iter__(self): return iter(self.scan)
            def close(self):
                self.scan.close()
                closes.append(True)
                session.append(os.setsid)
                captured[0]['_stop']()
        with patch.object(os, 'scandir', side_effect=lambda path: StopOnClose(scandir(path))):
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=observe)
        self.assertEqual((code, output), (2, ''))
        self.assertEqual(len(closes), 1)
        self.assertFalse(session[0].called, 'Stop must precede setsid, not merely file reads')
        self.assertFalse(loaded); self.assertFalse(dispatched)
        self.assertFalse(state['_fds']); self.assertIsNone(state['_root'])
        self.assertFalse((root / 'sdk-session').exists())
        self.assertEqual(set(p.name for p in root.iterdir()), {*self.names, 'request.json'})


class ReplyCapacityTests(unittest.TestCase):
    def test_exact_canonical_capacity_without_reply_packet_serialization(self):
        for value in (None, True, False, 0, -12345, '', 'é😀\n\t"\\', [], [None, 'x'],
                      {'first': '😀', 'second': None, 'flags': [False, 123]}):
            expected = len(reader.canonical(value).encode('utf-8'))
            with patch.object(reader, 'canonical', side_effect=AssertionError('No reply serialization')):
                self.assertEqual(diagnostics._canonical_capacity(value), expected)

@unittest.skipUnless(sys.platform == 'darwin', 'Mac retained transport')
class OwnedTransportTests(unittest.TestCase):
    def assert_unwitnessed_duplicate(self, state, context):
        fd = state['_test_owned_duplicate']
        retain_fixture_fd(self, fd, (context['device'], context['inode']))
        assert_quarantined(self, state['_producer'].owner, {fd: None})

    setUp = BootstrapSnapshotTests.setUp
    make_sdk = BootstrapSnapshotTests.make_sdk
    sdk_wire = BootstrapSnapshotTests.sdk_wire
    fixture_launch = BootstrapSnapshotTests.fixture_launch
    run_launch = BootstrapSnapshotTests.run_launch
    names = BootstrapSnapshotTests.names

    def test_actual_producer_is_same_owner_readset_not_workspace_grant(self):
        root, context = self.fixture_launch()
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context)
        self.assertEqual((code, errors), (0, ''))
        value = json.loads(output)
        self.assertEqual(value['status'], 'reviewed')
        producer = state['_producer']; owner = producer.owner
        self.assertTrue(producer.retired); self.assertTrue(owner._closed)
        self.assertFalse(owner.fds); self.assertFalse(owner.scans); self.assertFalse(state['_fds'])
        self.assertIsNone(state['_root'])
        self.assertIs(owner._bootstrap_transport.owner, owner)
        self.assertIsNone(owner._bootstrap_grant); self.assertIsNone(owner._workspace_manager)
        self.assertGreater(value['read_bytes'], 111)
        self.assertLessEqual(value['descriptor_peak'], 128)
        self.assertEqual(set(p.name for p in root.iterdir()), {*self.names, 'request.json', 'sdk-session'})
        self.assertFalse((root / 'asg-linked-workspace').exists())

    def test_reply_serialization_waits_for_both_cleanup_domains_even_on_early_failures(self):
        for mode in ('success', 'constructor', 'diagnostic', 'invalid'):
            with self.subTest(mode=mode):
                root, context = self.fixture_launch()
                if mode == 'diagnostic':
                    reviewed = self.sdk_wire()
                    data = dict(version=1, scope='imported-linked-dart-diagnostics-request',
                        diagnostics_profile=diagnostics.PROFILE, sdk_review_request=reader.canonical(reviewed),
                        sdk_review_receipt_sha256='d' * 64,
                        sdk_identity=reader.canonical(dict(root=str(self.sdk), version='3.10.0',
                            runtime_sha256='a'*64, analyzer_sha256='b'*64,
                            library_manifest_sha256='c'*64, library_files=1, library_bytes=0)),
                        replacement=(self.fixture.copy / 'lib/main.dart').read_bytes().decode(), run_id='f'*32,
                        source_verified=False, project_verified=False, mutation_authorized=False, execution_authorized=False)
                    body = reader.canonical(data).encode()
                elif mode == 'invalid': body = b'{'
                else: body = (root / 'request.json').read_bytes()
                (root / 'request.json').write_bytes(body)
                context['request_byte_length'] = len(body); context['request_sha256'] = hashlib.sha256(body).hexdigest()
                serializations = []
                def mutate(event, state):
                    if event == 'exec-after:<asg-snapshot:imported_linked_dart_diagnostics>' and mode == 'constructor':
                        module = sys.modules['asg_snapshot_imported_linked_dart_diagnostics']
                        def factory(*args):
                            class Refused:
                                def __init__(self, *args):
                                    raise sys.modules['asg_snapshot_imported_linked_commit_copy_recheck'].Refusal('unsupported_host')
                            return Refused
                        module.acquisition_owner_class = factory
                    if event == 'exec-after:<asg-snapshot:imported_linked_commit_copy_recheck>':
                        module = sys.modules['asg_snapshot_imported_linked_commit_copy_recheck']
                        canonical = module.canonical
                        def checked(value):
                            if isinstance(value, dict) and value.get('scope') in (
                                    'imported-linked-dart-sdk-review', 'imported-linked-dart-diagnostics'):
                                producer = state['_producer']
                                self.assertTrue(producer.retired)
                                if producer.owner is not None:
                                    self.assertTrue(producer.owner._closed)
                                    self.assertFalse(producer.owner.fds); self.assertFalse(producer.owner.scans)
                                serializations.append(True)
                            return canonical(value)
                        module.canonical = checked
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
                if mode == 'invalid': self.assertEqual(output, '')
                else:
                    self.assertTrue(serializations)
                    self.assertEqual(json.loads(output)['status'], 'reviewed' if mode == 'success' else 'refused' if mode == 'constructor' else 'unavailable')

    def test_foreign_original_reuse_before_and_between_validation_duplicate_preserved(self):
        for phase in ('dispatch', 'transport-dup-before'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                foreign = self.fixture.f.base / ('foreign-' + str(self.case))
                foreign.write_bytes(b'foreign descriptor remains owned by harness')
                held, fired = [], []
                def mutate(event, state):
                    if event == phase and not fired:
                        fired.append(True)
                        original = state['_root']
                        os.close(original)
                        value = os.open(foreign, os.O_RDONLY)
                        self.assertEqual(value, original); held.append(value)
                try:
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertEqual(code, 2); self.assertTrue(fired)
                    self.assertTrue(os.fstat(held[0])); self.assertFalse(state['_fds'])
                    self.assertIsNone(state['_root']); self.assertTrue(state['_quarantined'])
                    self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
                    self.assertTrue(state['_producer'].owner._closed)
                    self.assertNotIn(held[0], state['_producer'].owner.fds)
                finally:
                    for fd in held: os.close(fd)

    def test_same_inode_reopen_after_capture_or_producer_close_is_never_reclosed(self):
        original_open, original_close, original_fstat = os.open, os.close, os.fstat
        for phase in ('capture', 'producer'):
            with self.subTest(phase=phase):
                root, context = self.fixture_launch()
                held, fired = [], []
                target = root / 'request.json' if phase == 'capture' else root
                event_name = 'close-after:request.json' if phase == 'capture' else 'root-close-after'
                def mutate(event, state):
                    if event == event_name and not fired:
                        fired.append(True)
                        fd = original_open(target, os.O_RDONLY | os.O_NOFOLLOW)
                        held.append(fd)
                        self.assertEqual(reader.signature(original_fstat(fd))[:2],
                            reader.signature(target.stat())[:2])
                        self.assertIn(fd, set(state['_fds']) | set(state['_quarantined']))
                try:
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertTrue(fired); self.assertEqual(code, 2)
                    self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')
                    self.assertFalse(state['_fds'])
                    fd = held[0]
                    self.assertTrue(original_fstat(fd))
                    self.assertTrue(state['_quarantined'])
                    if phase == 'capture':
                        self.assertFalse(dispatched)
                        with self.assertRaises(ValueError): state['_close'](fd)
                    else:
                        producer = state['_producer']
                        self.assertTrue(producer.retired)
                        producer.finish(producer.owner)
                        self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
                    self.assertTrue(original_fstat(fd))
                finally:
                    for fd in held: original_close(fd)

    def test_duplicate_registration_and_original_retirement_unknown_close_dominates(self):
        for phase in ('transport-acquired-fstat', 'root-close-before', 'root-close-after'):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                if event == phase and not fired:
                    fired.append(True); raise OSError('unknown transfer operation')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertTrue(fired); self.assertEqual(code, 2)
            self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
            self.assertFalse(state['_fds']); self.assertTrue(state['_producer'].retired)
            self.assertTrue(state['_producer'].owner.uncertain)
            if phase == 'transport-acquired-fstat':
                self.assert_unwitnessed_duplicate(state, context)
            else:
                self.assertFalse(state['_producer'].owner.fds)
            if phase == 'root-close-before':
                for fd, identity in state['_quarantined'].items():
                    self.assertEqual(reader.signature(os.fstat(fd))[:2], identity)
                    os.close(fd)  # Explicit fixture ownership, never production retry.

    def test_stop_and_deadline_during_duplicate_retirement_and_final_checks(self):
        for phase in ('transport-dup-before', 'transport-dup-after', 'transport-acquired-fstat',
                      'root-close-before', 'root-close-after'):
            for signal in ('stop', 'deadline'):
                root, context = self.fixture_launch()
                fired = []
                def mutate(event, state):
                    if event == phase and not fired:
                        fired.append(True)
                        if signal == 'stop': state['_stop'](None, None)
                        else:
                            state['_deadline'] = 0
                            state['_producer'].owner.deadline = 0
                code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                self.assertTrue(fired); self.assertEqual(code, 2)
                if output: self.assertEqual(json.loads(output)['reason'], 'stopped' if signal == 'stop' else 'deadline')
                self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
                self.assertTrue(state['_producer'].retired)

    def test_oneuse_copied_callback_wrong_owner_and_launch_binding(self):
        for mode in ('copied', 'wrong-owner', 'raw', 'nonce'):
            root, context = self.fixture_launch()
            outcomes = []
            def mutate(event, state):
                if event != 'dispatch': return
                producer = state['_producer']
                bind, adopt = producer.bind, producer.adopt
                if mode == 'nonce': state['_context']['nonce'] = 'b' * 32
                elif mode == 'raw':
                    producer.bind = lambda owner, raw, *args: bind(owner, raw + ' ', *args)
                else:
                    def bound(owner, *args):
                        result = bind(owner, *args)
                        if mode == 'wrong-owner':
                            try: producer.adopt(object())
                            except Exception as error: outcomes.append(str(error))
                            else: self.fail('Wrong owner accepted')
                        return result
                    producer.bind = bound
                    if mode == 'copied':
                        def adopted(owner):
                            result = adopt(owner)
                            import copy
                            try: copy.copy(adopt)(owner)
                            except Exception as error: outcomes.append(str(error))
                            else: self.fail('Copied callback reused')
                            return result
                        producer.adopt = adopted
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual(code, 0 if mode in ('copied', 'wrong-owner') else 2)
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
            if mode in ('copied', 'wrong-owner'): self.assertEqual(outcomes, ['invalid_output'])
            else: self.assertEqual(json.loads(output)['reason'], 'invalid_output')

    def test_exact_original_catalog_data_session_and_global_ordering(self):
        for mode in ('add', 'remove', 'hardlink', 'request', 'session', 'late-copy'):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                if mode != 'late-copy' and event == 'transport-dup-before' and not fired:
                    fired.append(True)
                    if mode == 'add': (root / 'foreign').write_bytes(b'preserve')
                    elif mode == 'remove': (root / 'request.json').unlink()
                    elif mode == 'hardlink': os.link(root / self.names[1], root / 'linked')
                    elif mode == 'request': (root / 'request.json').write_bytes(b'changed')
                    else: (root / 'sdk-session').write_bytes(b'changed')
                if mode == 'late-copy' and event == 'transport-read:sdk-session' and not fired:
                    fired.append(True)
                    (self.fixture.f.copy / 'data.bin').write_bytes(b'changed during transport body phase')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertTrue(fired); self.assertEqual(code, 2)
            self.assertEqual(json.loads(output)['reason'], 'input_changed')
            self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
            if mode == 'add': self.assertEqual((root / 'foreign').read_bytes(), b'preserve')



    def test_rejected_transport_precedes_sdk_payload_acquisition(self):
        for fault in ('catalog', 'raw', 'duplicate'):
            root, context = self.fixture_launch()
            reads, fired, duplicate_fault = [], [], []
            def mutate(event, state):
                if event == 'exec-after:<asg-snapshot:imported_linked_dart_diagnostics>':
                    module = sys.modules['asg_snapshot_imported_linked_dart_diagnostics']
                    acquire = module.SdkAcquisition.acquire_readonly
                    def payload(value): reads.append(True); return acquire(value)
                    module.SdkAcquisition.acquire_readonly = payload
                if event == 'dispatch' and not fired:
                    fired.append(True)
                    if fault == 'catalog': (root / 'foreign').write_bytes(b'keep')
                    elif fault == 'raw':
                        producer = state['_producer']; bind = producer.bind
                        producer.bind = lambda owner, raw, *args: bind(owner, raw + ' ', *args)
                if fault == 'duplicate' and event == 'transport-acquired-fstat' and not duplicate_fault:
                    duplicate_fault.append(True)
                    raise OSError('owned duplicate unknown before SDK payload')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual(code, 2); self.assertFalse(reads)
            self.assertTrue(state['_producer'].retired)
            self.assertFalse(state['_fds'])
            if fault == 'duplicate':
                self.assertTrue(duplicate_fault)
                self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
                self.assert_unwitnessed_duplicate(state, context)
            else:
                self.assertFalse(state['_producer'].owner.fds if state['_producer'].owner else {})


    def test_mutation_during_owned_cleanup_and_duplicate_close_unknown_clear_facts(self):
        for mode in ('transport-mutation', 'duplicate-close'):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                producer = state.get('_producer')
                owner = getattr(producer, 'owner', None)
                if owner is None or not owner._closed or fired: return
                if mode == 'transport-mutation' and event.startswith('close-before:'):
                    fired.append(True)
                    (root / 'request.json').write_bytes(b'changed DURING descriptor cleanup')
                if mode == 'duplicate-close' and event == 'transport-owned-close-after':
                    fired.append(True); raise OSError('owned duplicate close acknowledgement unknown')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertTrue(fired); self.assertEqual(code, 2)
            value = json.loads(output)
            self.assertEqual(value['reason'], 'cleanup_uncertain')
            for field in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[field])
            self.assertFalse(state['_fds'])
            if mode == 'duplicate-close':
                # The harness completed close before dropping the acknowledgement.
                fd = state['_test_owned_duplicate']
                assert_quarantined(self, state['_producer'].owner,
                                   {fd: (context['device'], context['inode'])})
            else:
                self.assertFalse(state['_producer'].owner.fds)
                self.assertEqual((root / 'request.json').read_bytes(), b'changed DURING descriptor cleanup')

    def test_both_same_owner_capacity_points_refuse_without_sdk_payload(self):
        for target in (112, 111):
            root, context = self.fixture_launch()
            peaks, reads = [], []
            def mutate(event, state):
                if event == 'exec-after:<asg-snapshot:imported_linked_dart_diagnostics>':
                    module = sys.modules['asg_snapshot_imported_linked_dart_diagnostics']
                    acquire = module.SdkAcquisition.acquire_readonly
                    def payload(value): reads.append(True); return acquire(value)
                    module.SdkAcquisition.acquire_readonly = payload
                if event == 'dispatch':
                    producer = state['_producer']; bind = producer.bind
                    def filled(owner, *args):
                        bind(owner, *args)
                        while len(owner.fds) < target: owner.dup(state['_root'])
                        peaks.append(16 + len(owner.fds))
                    producer.bind = filled
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual((code, errors), (2, ''))
            self.assertEqual(json.loads(output)['reason'], 'descriptor_limit')
            self.assertEqual(peaks, [16 + target]); self.assertFalse(reads)
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds'])
            self.assertEqual(state['_producer'].owner.peak, 128)
            self.assertFalse(state['_producer'].owner.fds)


    def test_final_transport_body_phase_rejects_every_original_entry_change(self):
        for name in (*self.names, 'request.json', 'sdk-session'):
            for fault in ('rewrite', 'replace', 'hardlink'):
                with self.subTest(name=name, fault=fault):
                    root, context = self.fixture_launch()
                    final_phase, fired = [], []
                    def mutate(event, state):
                        if event == 'dispatch':
                            producer = state['_producer']; adopt = producer.adopt
                            def adopted(owner):
                                value = adopt(owner); catalogs = value.verify_catalogs; phases = []
                                def checked():
                                    phases.append(True)
                                    if len(phases) == 2: final_phase.append(True)
                                    return catalogs()
                                value.verify_catalogs = checked
                                return value
                            producer.adopt = adopted
                        if final_phase and event == 'transport-read:' + name and not fired:
                            fired.append(True); target = root / name
                            if fault == 'rewrite': target.write_bytes(b'changed during FINAL body work')
                            elif fault == 'replace':
                                target.rename(root / (name + '.held'))
                                target.write_bytes(b'foreign replacement preserved')
                            else: os.link(target, self.fixture.f.base / ('final-link-' + str(self.case)))
                    code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
                    self.assertTrue(fired); self.assertEqual(code, 2)
                    self.assertEqual(json.loads(output)['reason'], 'cleanup_uncertain')
                    for field in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'):
                        self.assertIsNone(json.loads(output)[field])
                    self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
                    if fault == 'replace': self.assertEqual((root / name).read_bytes(), b'foreign replacement preserved')

    def test_module_frame_failure_and_unused_original_unknown_close_are_drained(self):
        for close_fault in (False, True):
            root, context = self.fixture_launch()
            fired = []
            def mutate(event, state):
                if event == 'dispatch': state['modules'].pop('imported_linked_commit_copy_recheck')
                if close_fault and event == 'root-close-after' and not fired:
                    fired.append(True); raise OSError('unused original close acknowledgement unknown')
            code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
            self.assertEqual((code, output), (2, ''))
            self.assertTrue(state['_producer'].retired); self.assertFalse(state['_fds']); self.assertIsNone(state['_root'])
            if close_fault: self.assertEqual(errors, 'Linked SDK bootstrap cleanup uncertain.\n')


    def test_retained_transport_drains_last_after_later_owned_acquisition(self):
        root, context = self.fixture_launch()
        extra, changed = [], []
        def mutate(event, state):
            producer = state.get('_producer'); owner = getattr(producer, 'owner', None)
            if owner is None: return
            if (event == 'transport-read:sdk-session' and owner._bootstrap_transport is not None
                    and not extra):
                extra.append(owner.open('/dev/null', os.O_RDONLY | os.O_NOFOLLOW))
                self.assertGreater(list(owner.fds).index(extra[0]),
                                   list(owner.fds).index(owner._bootstrap_transport.fd))
            if event == 'close-before:/dev/null' and owner._closed and not changed:
                changed.append(True)
                (root / 'request.json').write_bytes(b'changed while later owned FD drains')
        code, output, errors, state, dispatched, loaded = self.run_launch(root, context, mutate=mutate)
        self.assertTrue(extra); self.assertTrue(changed)
        self.assertEqual(code, 2)
        value = json.loads(output)
        self.assertEqual(value['reason'], 'cleanup_uncertain')
        for name in ('sdk_identity', 'descriptor_peak', 'read_bytes', 'metadata_bytes'): self.assertIsNone(value[name])
        self.assertFalse(state['_fds']); self.assertFalse(state['_producer'].owner.fds)
        self.assertIsNone(state['_root'])
        self.assertEqual((root / 'request.json').read_bytes(), b'changed while later owned FD drains')



class NativeMetadataReleaseTests(unittest.TestCase):
    """Execute only the fixed metadata source with entirely mocked OS inputs.

    Release labels prove continuity, never restored creator/execution authority.
    """
    def run_fixed(self, packet=None, chunk=1024, fault=None):
        import errno
        import select
        import types
        source = (Path(__file__).parents[1] / 'lib/services/imported_linked_dart_native_resources.dart').read_text()
        source = source.split("const _fixedNativeMetadataChild = r'''", 1)[1].split("''';", 1)[0]
        raw = b'{"fixed":"request"}'
        context = dict(device=1, inode=21, workspace_device=1, workspace_inode=22,
            request_sha256=hashlib.sha256(raw).hexdigest(), request_byte_length=len(raw),
            nonce='a' * 32, assets=[dict(name=name) for name in BootstrapSnapshotTests.names])
        release = dict(version=1, scope='asg-linked-native-metadata-release', child_pid=12345,
            request_sha256=context['request_sha256'], nonce=context['nonce'],
            workspace_device=1, workspace_inode=22, device=1, inode=21)
        expected = (json.dumps(release, separators=(',', ':')) + '\n').encode()
        payload = expected if packet is None else packet(expected, release)
        input_ = io.BytesIO(payload)
        request = io.BytesIO(raw)
        closed, opened = [], [False]
        def fstat(fd):
            if fd in (90, 91):
                fields = dict(st_mode=stat.S_IFDIR | 0o700, st_dev=1,
                    st_ino=21 if fd == 90 else 22, st_nlink=2, st_size=128,
                    st_mtime_ns=100, st_ctime_ns=100, st_uid=os.geteuid(), st_gid=os.getegid())
                if input_.tell() > 0 and fault is not None:
                    target, field = fault.split(':')
                    if target == str(fd) and field in fields:
                        fields[field] += 1
                return types.SimpleNamespace(**fields)
            if fd == 11 and opened[0]:
                return types.SimpleNamespace(st_mode=stat.S_IFREG | 0o400,
                    st_nlink=1, st_size=len(raw))
            raise OSError(errno.EBADF, 'mock descriptor absent')
        def opening(name, flags, *, dir_fd):
            self.assertEqual((name, dir_fd), ('request.json', 90))
            self.assertEqual(flags, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            opened[0] = True
            return 11
        def close(fd):
            closed.append(fd)
            if fd == 11: opened[0] = False
        def reading(fd, count):
            self.assertIn(fd, (0, 11))
            self.assertLessEqual(count, 65536 if fd == 11 else 1024)
            return (request if fd == 11 else input_).read(min(count, chunk))
        def ready(read, write, error, timeout):
            self.assertEqual((read, write, error, timeout), ([0], [], [], 0))
            return ([0] if input_.tell() < len(payload) else [], [], [])
        def listing(fd):
            self.assertIn(fd, (90, 91))
            names = [] if fd == 91 else [*BootstrapSnapshotTests.names, 'request.json']
            if input_.tell() > 0 and fault == f'{fd}:catalog': names.append('foreign')
            return names
        output = io.StringIO()
        with patch.object(sys, 'argv', ['-c', json.dumps(context)]), \
             patch.object(sys, 'stdout', output), patch.object(os, 'fstat', fstat), \
             patch.object(os, 'open', opening), patch.object(os, 'close', close), \
             patch.object(os, 'read', reading), patch.object(os, 'listdir', listing), \
             patch.object(os, 'getpid', return_value=12345), patch.object(os, 'getpgrp', return_value=12345), \
             patch.object(select, 'select', ready):
            if packet is None and fault is None:
                exec(compile(source, '<fixed-native-metadata-fixture>', 'exec'), {})
            else:
                with self.assertRaises(AssertionError):
                    exec(compile(source, '<fixed-native-metadata-fixture>', 'exec'), {})
        self.assertLessEqual(input_.tell(), 1024)
        observed = json.loads(output.getvalue())
        self.assertEqual(observed['fds'], [90, 91])
        self.assertEqual(observed['request_sha256'], context['request_sha256'])
        if packet is None and fault is None:
            self.assertEqual(closed, [11, 90, 91])
            self.assertEqual(input_.tell(), len(expected))
        else:
            self.assertEqual(closed, [11])

    def test_exact_release_accepts_fragmented_input(self):
        for size in (1, 2, 7, 1024):
            with self.subTest(chunk=size): self.run_fixed(chunk=size)

    def test_stale_binding_fields_refuse(self):
        for key, value in [('child_pid', 12346), ('request_sha256', 'b' * 64),
                           ('nonce', 'b' * 32), ('workspace_inode', 23), ('inode', 23),
                           ('workspace_device', 2), ('device', 2)]:
            with self.subTest(field=key):
                def stale(expected, data):
                    return (json.dumps({**data, key: value}, separators=(',', ':')) + '\n').encode()
                self.run_fixed(stale, chunk=3)

    def test_replay_extra_duplicate_noncanonical_and_truncated_packets_refuse(self):
        cases = [lambda e, d: e + e, lambda e, d: e + b'x', lambda e, d: e[:-1],
                 lambda e, d: e.replace(b'"version":1,', b'"version":1,"version":1,'),
                 lambda e, d: (json.dumps(d) + '\n').encode(),
                 lambda e, d: b'G', lambda e, d: b'', lambda e, d: b'x' * 1025]
        for index, packet in enumerate(cases):
            with self.subTest(case=index): self.run_fixed(packet, chunk=5)


    def test_original_parent_changes_after_release_refuse_without_baseline_refresh(self):
        for fd in (90, 91):
            for field in ('st_ino', 'st_dev', 'st_mode', 'st_nlink', 'st_size',
                          'st_mtime_ns', 'st_ctime_ns', 'st_uid', 'st_gid', 'catalog'):
                with self.subTest(parent=fd, field=field):
                    self.run_fixed(fault=f'{fd}:{field}')


class WorkspaceBootstrapPreflightTests(unittest.TestCase):
    """Mocked-OS capture and fixed app-helper prechecks; no SDK/candidate execution."""
    def run_prefix(self, mode='normal', chunk=65536, origin_hook=None, producer_hook=None, before_origin_hook=None, program='importedLinkedDartWorkspaceBootstrapPreflight', snapshot_hook=None, snapshot_ready_hook=None):
        import errno
        import fcntl
        import signal
        import types
        import select
        source = bootstrap_entry_source(program)
        if snapshot_ready_hook is not None:
            needle = 'if _snapshot_precheck:_session_producer.capture_snapshot();_session_producer.verify_snapshot()'
            assert needle in source
            source = source.replace(needle, needle + ';_test_snapshot_ready(_session_producer,globals())')
        if origin_hook is not None:
            needle = '_origin=_make_origin();_origin.verify()'
            self.assertEqual(source.count(needle), 1)
            source = source.replace(needle, '_origin=_make_origin();_test_origin(_origin,globals());_origin.verify()')
        if before_origin_hook is not None:
            needle = '_origin=_make_origin();_origin.verify()'
            self.assertEqual(source.count(needle), 1)
            source = source.replace(needle, '_test_before_origin(globals());' + needle)
        if producer_hook is not None:
            needle = '_session_producer=_origin.prepare_session();_session_producer.verify_inputs()'
            self.assertEqual(source.count(needle), 1)
            source = source.replace(needle, '_session_producer=_origin.prepare_session();_test_producer(_session_producer,globals());_session_producer.verify_inputs()')
        wire = SdkWirePureTests(); wire.setUp()
        self.addCleanup(wire.doCleanups)
        request = wire.support_wire()
        manifest = json.loads(request['support_manifest'])
        if mode == 'request-version': request['version'] = True
        if mode == 'request-profile': request['diagnostics_profile'] = diagnostics.PROFILE
        if mode == 'request-authorized': request['execution_authorized'] = True
        if mode == 'request-selected': request['replacement'] += 'changed'
        if mode == 'request-sdk-noncanonical': request['sdk_identity'] += '\n'
        if mode == 'support-boolean': manifest['selected_byte_length'] = True
        if mode == 'support-selected': manifest['selected_path'] = 'lib/foreign.dart'
        if mode == 'support-empty': manifest['files'] = []
        if mode == 'support-traversal': manifest['files'][0]['path'] = 'lib/../outside.dart'
        if mode == 'support-alias': manifest['files'][0]['path'] = manifest['selected_path'].rsplit('/',1)[0] + '/' + manifest['selected_path'].rsplit('/',1)[1].upper().replace('.DART','.dart')
        if mode == 'support-overflow': manifest['files'][0]['byte_length'] = 32769
        if mode == 'support-digest': manifest['files'][0]['sha256'] = 'A' * 64
        if mode == 'support-prefix': manifest['files'][0]['path'] = manifest['selected_path'] + '/child.dart'
        if mode in ('support-total', 'support-three'):
            manifest['files'] = [dict(path='lib/' + name + '.dart', byte_length=32768 if mode == 'support-total' else 0, sha256='a' * 64) for name in ('a','b','c')]
        if mode == 'support-unsorted': manifest['files'] = [dict(path='lib/z.dart',byte_length=0,sha256='a'*64),dict(path='lib/a.dart',byte_length=0,sha256='b'*64)]
        request['support_manifest'] = reader.canonical(manifest)
        if mode == 'support-noncanonical': request['support_manifest'] += '\n'
        raw_request = reader.canonical(request)
        if mode == 'request-duplicate': raw_request = raw_request.replace('"version":2,', '"version":2,"version":2,', 1)
        payloads = {'request.json': raw_request.encode(), **{name: 'raise RuntimeError("NEVER EXECUTE 😀")\n'.encode() for name in BootstrapSnapshotTests.names}}
        if program == 'importedLinkedDartWorkspaceSnapshotPrecheck':
            for name in BootstrapSnapshotTests.names: payloads[name] = Path(__file__).with_name(name).read_bytes()
            if mode == 'snapshot-syntax': payloads[BootstrapSnapshotTests.names[0]] = b'not valid Python @'
        if mode == 'file-utf8': payloads['request.json'] = b'\xff' * len(payloads['request.json'])
        c = dict(version=2, scope='imported-linked-dart-workspace-launch',
            root='/private/tmp/asg-v2/transport', device=1, inode=21,
            nonce='a' * 32, request_sha256=hashlib.sha256(payloads['request.json']).hexdigest(), request_byte_length=len(payloads['request.json']),
            assets=[dict(name=name, byte_length=len(payloads[name]), sha256=hashlib.sha256(payloads[name]).hexdigest()) for name in BootstrapSnapshotTests.names],
            budget_ms=30000, workspace_root='/private/tmp/asg-v2/workspace', workspace_device=1, workspace_inode=22)
        if mode == 'short-budget': c['budget_ms'] = 1
        if mode == 'boolean-device': c['device'] = True
        if mode == 'same-parent': c['workspace_inode'] = 21
        if mode == 'wrong-scope': c['scope'] = 'asg-linked-sdk-bootstrap-launch'
        raw = json.dumps(c, ensure_ascii=False, separators=(',', ':'))
        if mode == 'duplicate': raw = raw.replace('"version":2,', '"version":2,"version":2,', 1)
        if mode == 'noncanonical': raw = json.dumps(c)
        packet = dict(version=1, scope='asg-linked-workspace-source-release', pid=12345,
            nonce=c['nonce'], context_sha256=hashlib.sha256(raw.encode()).hexdigest())
        if mode == 'release-pid': packet['pid'] += 1
        if mode == 'release-nonce': packet['nonce'] = 'b' * 32
        if mode == 'release-context': packet['context_sha256'] = 'b' * 64
        if mode == 'release-scope': packet['scope'] = 'asg-linked-native-metadata-release'
        release_bytes = (json.dumps(packet, separators=(',', ':')) + '\n').encode()
        if mode == 'release-duplicate': release_bytes = release_bytes.replace(b'"version":1,', b'"version":1,"version":1,', 1)
        if mode == 'release-space': release_bytes = (json.dumps(packet) + '\n').encode()
        if mode == 'release-replay': release_bytes *= 2
        if mode == 'release-extra': release_bytes += b'x'
        if mode == 'release-truncated': release_bytes = release_bytes[:-1]
        if mode == 'release-empty': release_bytes = b''
        control = io.BytesIO(release_bytes)
        control_reads = []; release_polls=[]
        closed, closes, flags, handlers = set(), [], {90: True, 91: True}, []
        generations={90:0,91:0};retirements=[]
        phase = dict(reply=False, pending=False, linked=False, unlinked=False)
        pending_body=bytearray();pending_writes=[];pending_syncs=[]
        scans, clock = [], [0.0]
        snapshot_loads = []
        snapshot_refs = []
        snapshot_retained = []
        opened, streams, read_counts = {}, {}, {}
        class Output(io.StringIO):
            def flush(self): phase['reply'] = True
        hook_errors = []
        def checked_origin_hook(origin, state):
            try: origin_hook(origin, state)
            except BaseException as error:
                hook_errors.append(error)
                raise
        def checked_snapshot_ready_hook(producer, state):
            try: snapshot_ready_hook(producer, state)
            except BaseException as error:
                hook_errors.append(error)
                raise
        def checked_producer_hook(producer, state):
            try: producer_hook(producer, state)
            except BaseException as error:
                hook_errors.append(error)
                raise
        def checked_before_origin(state):
            try: before_origin_hook(state)
            except BaseException as error:
                hook_errors.append(error)
                raise
        output, errors, namespace = Output(), io.StringIO(), {'_test_origin': checked_origin_hook, '_test_producer': checked_producer_hook, '_test_before_origin': checked_before_origin, '_test_snapshot_ready': checked_snapshot_ready_hook}
        def file_info(name):
            if name in ('sdk-session.pending','sdk-session'):
                return types.SimpleNamespace(st_mode=stat.S_IFREG | (0o604 if mode=='pending-public' else 0o600), st_dev=1, st_ino=5000,
                    st_nlink=2 if phase['linked'] and not phase['unlinked'] else 1,st_size=len(pending_body),st_mtime_ns=101+len(pending_body),st_ctime_ns=101+len(pending_body)+phase['linked']+phase['unlinked'],st_uid=os.geteuid(),st_gid=os.getegid())
            index = list(payloads).index(name)
            fields = dict(st_mode=stat.S_IFREG | 0o400, st_dev=1, st_ino=1000 + index,
                st_nlink=1, st_size=len(payloads[name]), st_mtime_ns=100, st_ctime_ns=100,
                st_uid=os.geteuid(), st_gid=os.getegid())
            if name == 'request.json':
                if mode == 'file-nonregular': fields['st_mode'] = stat.S_IFIFO | 0o400
                if mode == 'file-public': fields['st_mode'] |= 4
                if mode == 'file-linked': fields['st_nlink'] = 2
                if mode == 'file-size': fields['st_size'] += 1
                if mode == 'file-late' and read_counts.get(name, 0): fields['st_mtime_ns'] += 1
                if mode == 'previous-source' and len(opened) > 1: fields['st_ctime_ns'] += 1
            return types.SimpleNamespace(**fields)
        def native_return(fd):
            self.assertNotIn(fd,namespace['_fds'])
            generations[fd]=generations.get(fd,0)+1
            closed.discard(fd) # A positively returned new acquisition, not revival by saved label.
            return fd
        def opening(name, flags_, *args, dir_fd):
            if name=='sdk-session' and flags_==os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC:
                self.assertEqual((args,dir_fd),((),90));self.assertTrue(phase['linked']);self.assertEqual(len(namespace['_fds']),2)
                fd=105 if mode.startswith('publish-reader-reuse') else 100+len(opened);opened[fd]=name;flags[fd]=mode=='publish-reader-reuse-inheritable'
                data=bytes(pending_body)
                if mode=='publish-read-corrupt':data=b'x'*len(data)
                streams[fd]=io.BytesIO(data)
                return native_return(fd)
            if name == 'sdk-session.pending':
                self.assertEqual((args,dir_fd),((0o600,),90));self.assertEqual(len(namespace['_fds']),2)
                self.assertEqual(flags_,os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC)
                phase['pending']=True
                if mode=='pending-open-unknown':raise OSError('Native open acknowledgement lost')
                fd=105;opened[fd]=name;flags[fd]=False
                if mode=='pending-stop':handlers[0](None,None)
                if mode=='pending-deadline':clock[0]=5.0
                if mode=='pending-reentry':
                    try:namespace['_session_producer'].verify_inputs()
                    except ValueError:pass
                return native_return(fd)
            self.assertIn(name, payloads); self.assertEqual(dir_fd, 90)
            self.assertEqual(flags_, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
            self.assertEqual(len(namespace['_fds']), 2)
            fd = 100 + len(opened); opened[fd] = name; flags[fd] = False
            data = payloads[name]
            if name == 'request.json':
                if mode == 'file-digest': data = b'x' * len(data)
                if mode == 'file-truncated': data = data[:-1]
                if mode == 'file-extra': data += b'x'
            streams[fd] = io.BytesIO(data)
            return native_return(fd)
        def named(name, *, dir_fd, follow_symlinks):
            self.assertEqual(dir_fd, 90); self.assertFalse(follow_symlinks)
            self.assertTrue(name in payloads or name=='sdk-session.pending' and phase['pending'] and not phase['unlinked'] or name=='sdk-session' and phase['linked'])
            info = file_info(name)
            if name=='sdk-session.pending' and (mode=='pending-foreign' or mode=='publish-pending-foreign' and phase['linked']) or name=='sdk-session' and mode=='publish-foreign':info.st_ino+=1
            if mode == 'file-name' and name == 'request.json': info.st_ino += 99
            return info
        def reading(fd, count):
            if fd == 0:
                self.assertTrue(phase['reply']); self.assertEqual(len(namespace['_sources']), 5)
                self.assertEqual(len(namespace['_fds']), 2); self.assertLessEqual(count, 1024)
                self.assertTrue(all(held in closed for held in opened))
                control_reads.append(count)
                value = control.read(min(count, chunk))
                if mode == 'release-stop': handlers[0](None, None)
                if mode == 'release-deadline': clock[0] = 5.0
                return value
            self.assertIn(fd, opened); self.assertLessEqual(count, 65536)
            name = opened[fd]; read_counts[name] = read_counts.get(name, 0) + 1
            value = streams[fd].read(min(count, chunk))
            if mode == 'file-stop': handlers[0](None, None)
            if mode == 'file-deadline': clock[0] = 5.0
            return value
        def fstat(fd):
            if mode == 'origin-reentry' and namespace.get('_origin') is not None and not phase.get('reentry'):
                phase['reentry'] = True
                try: namespace['_origin'].claim()
                except ValueError: pass
            self.assertIn(fd, (90, 91, *opened))
            self.assertLessEqual(len(namespace.get('_fds', {})), 3)
            if fd in closed: raise OSError(errno.EBADF, 'mock closed')
            if fd in opened:
                if mode=='publish-reader-reuse-first-witness' and fd==105 and generations[fd]==2:raise OSError(errno.EIO,'New reader witness unavailable')
                if mode=='pending-first-witness' and fd==105:raise OSError(errno.EIO,'Pending identity unavailable')
                if mode == 'file-first-witness' and fd == 100: raise OSError(errno.EIO, 'mock file identity unavailable')
                return file_info(opened[fd])
            if mode == 'first-witness' and fd == 90: raise OSError(errno.EIO, 'mock identity unavailable')
            fields = dict(st_mode=stat.S_IFDIR | 0o700, st_dev=1, st_ino=21 if fd == 90 else 22,
                st_nlink=2, st_size=128, st_mtime_ns=100, st_ctime_ns=100,
                st_uid=os.geteuid(), st_gid=os.getegid())
            if phase['pending'] and fd==90:
                changed=mode=='pending-root-close' and 105 in closed
                fields['st_mtime_ns']=101+changed+phase['linked']+phase['unlinked'];fields['st_ctime_ns']=101+changed+phase['linked']+phase['unlinked']
                if mode=='pending-root':fields['st_mode']|=4
                if mode in ('apfs-entry-links','pending-root-excess-links','publish-root-link-drift'):
                    fields['st_nlink']=2+1+int(phase['linked'])-int(phase['unlinked'])
                    if mode=='pending-root-excess-links':fields['st_nlink']+=1
                    if mode=='publish-root-link-drift' and phase['linked']:fields['st_nlink']+=1
            if mode == 'same-parent': fields['st_ino'] = 21
            if mode == 'stale-inode' and fd == 90: fields['st_ino'] = 23
            if mode == 'snapshot-parent-change' and snapshot_loads and fd == 90: fields['st_ctime_ns'] += 1
            if mode == 'public-mode' and fd == 90: fields['st_mode'] |= 1
            if mode == 'wrong-owner' and fd == 90: fields['st_uid'] += 1
            if mode == 'late-metadata' and phase['reply'] and fd == 90: fields['st_mtime_ns'] += 1
            return types.SimpleNamespace(**fields)
        def close(fd):
            closes.append(fd);retirements.append((fd,generations.get(fd,0)));closed.add(fd)
            if mode == 'stop-during-retire' and fd == 91 or mode=='pending-stop-close' and fd==105 or mode=='publish-close-stop' and fd==106: handlers[0](None, None)
            if mode=='publish-reader-reuse-stop-close' and fd==105 and generations[fd]==2:handlers[0](None,None)
            if mode=='publish-reader-reuse-close-unknown' and fd==105 and generations[fd]==2:raise OSError('New reader close acknowledgement lost')
            if mode == 'deadline-during-retire' and fd == 91: clock[0] = 5.0
            if mode == 'unknown-close' and fd == 91 or mode == 'file-unknown-close' and fd == 100 or mode=='pending-close-unknown' and fd==105 or mode=='publish-close-unknown' and fd==106: raise OSError('mock close acknowledgement lost')
        def held(fd, command, buffer):
            self.assertIn(fd, (90, 91)); self.assertEqual(len(buffer), 1024)
            value = c['root'] if fd == 90 else c['workspace_root']
            if mode == 'renamed-held-path' and fd == 90: value += '-renamed'
            return value.encode() + b'\0'
        def set_inheritable(fd, value):
            self.assertFalse(value)
            if mode != 'flag-stuck': flags[fd] = value
        class Scan:
            def __init__(self, values): self.values, self.steps, self.closes = values, 0, 0
            def __iter__(self):
                for name in self.values:
                    self.steps += 1
                    yield types.SimpleNamespace(name=name)
            def close(self):
                self.closes += 1
                if mode == 'stop-after-catalog': handlers[0](None, None)
                if mode == 'deadline-after-catalog': clock[0] = 5.0
                if mode == 'short-budget': clock[0] = 0.002
                if mode == 'scanner-close': raise OSError('Scanner close acknowledgement lost')
        def scanning(fd):
            self.assertIn(fd, (90, 91)); self.assertEqual(len(namespace['_fds']), 2)
            values = [*BootstrapSnapshotTests.names, 'request.json'] if fd == 90 else []
            if fd==90 and phase['pending'] and not phase['unlinked']:values.append('sdk-session.pending')
            if fd==90 and phase['linked']:values.append('sdk-session')
            if mode == 'foreign-catalog' and fd == 90: values.append('foreign')
            if mode == 'workspace-nonempty' and fd == 91: values.append('foreign')
            if mode == 'catalog-flood' and fd == 90:
                import itertools
                values = itertools.chain(values, (f'foreign-{i}' for i in range(1000000)))
            scan = Scan(values); scans.append(scan)
            return scan
        def ready(read, write, error, timeout):
            self.assertEqual((read, write, error), ([0], [], []))
            self.assertGreaterEqual(timeout,0);self.assertLessEqual(timeout,.02)
            release_polls.append(timeout)
            if len(release_polls)>512: raise AssertionError('Frozen-clock fixture readiness bound exceeded')
            if timeout>0:
                if mode=='release-wait-stop':handlers[0](None,None);return ([],[],[])
                if mode=='release-wait-deadline':clock[0]=5.0;return ([],[],[])
                if mode=='release-delayed' and len(release_polls)<=2:
                    clock[0]+=timeout;return ([],[],[])
            eof=mode in ('release-closed-peer','release-empty','release-truncated')
            return ([0] if control.tell() < len(release_bytes) or eof else [], [], [])
        def pread_pending(fd,count,offset):
            self.assertEqual((fd,offset),(105,0));self.assertLessEqual(count,33);self.assertNotIn(fd,closed)
            return b'x' if mode=='pending-prefix' else bytes(pending_body[:count])
        def write_pending(fd,data):
            self.assertEqual(fd,105);self.assertNotIn(fd,closed);self.assertLessEqual(len(data),32)
            pending_writes.append(bytes(data))
            if mode=='pending-write-zero':return 0
            if mode=='pending-write-overcount':return len(data)+1
            count=1 if mode in ('pending-short-write','pending-write-unknown','pending-write-stop','pending-write-deadline') else len(data)
            pending_body.extend(b'x'*count if mode=='pending-write-corrupt' else data[:count])
            if mode=='pending-write-unknown':raise OSError('Write acknowledgement lost')
            if mode=='pending-write-stop':handlers[0](None,None)
            if mode=='pending-write-deadline':clock[0]=5.0
            return count
        def sync_pending(fd):
            self.assertEqual(fd,105);self.assertNotIn(fd,closed);pending_syncs.append(fd)
            if mode=='pending-fsync-unknown':raise OSError('Sync acknowledgement lost')
            if mode=='pending-fsync-stop':handlers[0](None,None)
        def link_session(source,target,**kwargs):
            self.assertEqual((source,target),('sdk-session.pending','sdk-session'))
            self.assertEqual(kwargs,dict(src_dir_fd=90,dst_dir_fd=90,follow_symlinks=False));self.assertFalse(phase['linked'])
            if snapshot_refs:
                snapshot_retained.append(all(ref() is not None for ref in snapshot_refs))
            phase['linked']=True
            if mode=='publish-link-unknown':raise OSError('Link acknowledgement lost')
            if mode=='publish-link-stop':handlers[0](None,None)
            if mode=='publish-link-reentry':
                try:namespace['_session_producer'].verify_inputs()
                except ValueError:pass
        def unlink_pending(name,**kwargs):
            self.assertEqual((name,kwargs),('sdk-session.pending',dict(dir_fd=90)));self.assertTrue(phase['linked']);self.assertFalse(phase['unlinked'])
            phase['unlinked']=True
            if mode=='publish-unlink-unknown':raise OSError('Unlink acknowledgement lost')
            if mode=='publish-unlink-stop':handlers[0](None,None)
        import builtins
        original_exec = builtins.exec
        def snapshot_exec(code_, globals_, *args):
            result = original_exec(code_, globals_, *args)
            filename = getattr(code_, 'co_filename', '')
            if filename.startswith('<asg-snapshot:'):
                snapshot_loads.append(filename)
                import weakref
                snapshot_refs.append(weakref.ref(sys.modules[globals_['__name__']]))
                if '_bundled' in globals_:
                    globals_['_bundled'] = lambda *a, **k: (_ for _ in ()).throw(AssertionError('No snapshot path fallback'))
                if snapshot_hook is not None:
                    try: snapshot_hook(filename, namespace, globals_)
                    except BaseException as error:
                        hook_errors.append(error);raise
                if mode == 'snapshot-stop' or mode == 'snapshot-candidate-stop' and filename.endswith(':prepare_self_candidate>'):
                    handlers[0](None, None)
                if mode == 'snapshot-deadline': clock[0] = 5.0
                if mode == 'snapshot-reentry':
                    try: namespace['_precheck_snapshot_inputs']()
                    except ValueError: pass
            return result
        previous = {k for k in sys.modules if k.startswith('asg_snapshot_')}
        with (patch.object(builtins, 'exec', snapshot_exec),
             patch.object(subprocess, 'Popen', side_effect=AssertionError('No snapshot child execution')),
             patch.object(sys, 'platform', 'darwin'), patch.object(sys, 'argv', ['-c', raw]),
             patch.object(sys, 'stdout', output), patch.object(sys, 'stderr', errors),
             patch.object(signal, 'signal', side_effect=lambda sig, cb: handlers.append(cb)),
             patch.object(os, 'getpid', return_value=12345), patch.object(os, 'getpgrp', return_value=999 if mode == 'wrong-group' else 12345),
             patch.object(os, 'fstat', fstat), patch.object(os, 'close', close),
             patch.object(os, 'get_inheritable', side_effect=lambda fd: flags[fd]),
             patch.object(os, 'set_inheritable', set_inheritable), patch.object(os, 'scandir', scanning),
             patch.object(os, 'listdir', side_effect=AssertionError('No unbounded catalogs')),
             patch.object(time, 'monotonic', side_effect=lambda: clock[0]),
             patch.object(fcntl, 'fcntl', held),
             patch.multiple(os, open=opening, stat=named, read=reading, pread=pread_pending, write=write_pending, fsync=sync_pending, link=link_session, unlink=unlink_pending),
             patch.object(select, 'select', ready),
             patch.object(os, 'setsid', side_effect=AssertionError('Native group must not be replaced'))):
            with self.assertRaises(SystemExit) as exit_:
                exec(compile(source, '<fixed-v2-parent-preflight>', 'exec'), namespace)
        if hook_errors: raise hook_errors[0]  # Entry refusal must not swallow fixture assertions.
        self.assertEqual(previous, {k for k in sys.modules if k.startswith('asg_snapshot_')})
        self.assertEqual(len(retirements), len(set(retirements)), 'Never retry retirement of the same native acquisition')
        self.assertFalse(namespace['_fds'])
        if mode in ('file-stop', 'file-deadline'): self.assertEqual(read_counts.get('request.json'), 1, 'No EOF/read after Stop or deadline')
        if mode in ('release-stop', 'release-deadline'): self.assertEqual(len(control_reads), 1)
        self.assertLessEqual(control.tell(), 1024)
        self.assertLessEqual(len(pending_syncs),1)
        self.assertLessEqual(len(pending_writes),5)
        if mode in ('pending-write-stop','pending-write-deadline','pending-write-unknown'):self.assertEqual(len(pending_writes),1)
        if mode=='pending-short-write':self.assertEqual(len(pending_writes),5)
        for scan in scans:
            self.assertEqual(scan.closes, 1); self.assertLessEqual(scan.steps, 7 if phase['linked'] else 6)
        self.assertLessEqual(len(release_polls),512,'Fixture readiness failure must not be swallowed by entry refusal')
        self.last_release_reads=tuple(control_reads);self.last_release_polls=tuple(release_polls)
        self.last_snapshot_loads = tuple(snapshot_loads)
        self.last_snapshot_retained = tuple(snapshot_retained)
        self.last_snapshot_released = all(ref() is None for ref in snapshot_refs)
        self.last_snapshot_handler_count = len(handlers)
        return exit_.exception.code, output.getvalue(), errors.getvalue(), namespace, closes

    def test_fixed_snapshot_precheck_parses_actual_captured_helpers_without_sdk_adoption(self):
        code, out, err, state, closes = self.run_prefix(program='importedLinkedDartWorkspaceSnapshotPrecheck')
        self.assertEqual((code, err), (0, ''))
        self.assertTrue(state['_snapshot_prechecked'])
        self.assertEqual(len(self.last_snapshot_loads), 4)
        self.assertEqual(self.last_snapshot_retained, (True,))
        self.assertTrue(self.last_snapshot_released)
        with self.assertRaises(ValueError):
            state['_session_producer'].verify_snapshot()
        self.assertEqual(self.last_snapshot_handler_count, 1)
        self.assertFalse(state['_snapshot_invalidated'])
        self.assertIsNone(state['_snapshot_candidate'])
        self.assertFalse(state['_session_producer'].authorizes_execution)
        self.assertEqual(len(out.splitlines()), 2) # Existing bounded preflight/publication frames only.
        self.assertTrue(state['_session_publication']['published'])
        with patch.object(os, 'fstat', side_effect=AssertionError('No precheck replay IO')):
            with self.assertRaisesRegex(ValueError, 'snapshot_precheck_repeated'):
                state['_precheck_snapshot_inputs']()
        self.assertTrue(state['_snapshot_invalidated'])
        self.assertEqual(closes[-2:], [90, 91])

    def test_original_snapshot_retains_exact_canonical_nested_request_fact(self):
        observed = []
        def observe(filename, state, globals_):
            if filename.endswith(':imported_linked_dart_diagnostics>'):
                original = globals_['_precheck_captured_request']
                def precheck(raw, digest, *args):
                    nested = original(raw, digest, *args)
                    self.assertEqual(nested, json.loads(state['_sources']['request.json'])['sdk_review_request'])
                    self.assertEqual(nested, json.loads(raw)['sdk_review_request'])
                    observed.append(nested)
                    return nested
                globals_['_precheck_captured_request'] = precheck
        code, _, err, state, _ = self.run_prefix(
            program='importedLinkedDartWorkspaceSnapshotPrecheck', snapshot_hook=observe)
        self.assertEqual((code, err), (0, ''))
        self.assertEqual(len(observed), 1)
        self.assertEqual(self.last_snapshot_retained, (True,))
        self.assertTrue(self.last_snapshot_released)
        self.assertFalse(state['_session_producer'].authorizes_execution)

    def test_original_publication_requires_settled_bound_sdk_state(self):
        import types
        for settled in (False, True):
            captured = []
            def loaded(filename, state, globals_):
                captured.append(sys.modules[globals_['__name__']])
            def ready(producer, state):
                # Controlled nonexecuting owner stub tests the ORIGINAL phase
                # gate only; actual acquisition owners are tested separately.
                owner = types.SimpleNamespace(uncertain=False, _validate_sdk_request=lambda *a: None)
                nested = json.loads(state['_sources']['request.json'])['sdk_review_request']
                producer.bind_sdk_owner(owner, nested, captured[3], captured[1], captured[2])
                if settled:
                    producer.finish_sdk_owner(owner)
                captured.clear()
            code, out, err, state, _ = self.run_prefix(
                program='importedLinkedDartWorkspaceSnapshotPrecheck',
                snapshot_hook=loaded, snapshot_ready_hook=ready)
            self.assertEqual(code, 0 if settled else 2)
            self.assertEqual(len(out.splitlines()), 2 if settled else 1)
            if not settled:
                self.assertIsNone(state['_session_output'])
            self.assertFalse(state['_session_producer'].authorizes_execution)

    def test_original_ready_fixture_assertions_cannot_be_swallowed_as_safe_refusal(self):
        def fail(producer, state):
            raise AssertionError('original lifecycle fixture failure')
        with self.assertRaisesRegex(AssertionError, 'original lifecycle fixture failure'):
            self.run_prefix(program='importedLinkedDartWorkspaceSnapshotPrecheck',
                            snapshot_ready_hook=fail)

    def test_original_adoption_bridge_uses_literal_parents_and_drains_on_retirement(self):
        import types
        for explicit_finish, unknown in ((True, False), (False, False), (False, True)):
            captured, adopted, closed = [], [], []
            def loaded(filename, state, globals_):
                captured.append(sys.modules[globals_['__name__']])
            def ready(producer, state):
                # Controlled owner tests original bridge ordering only. These
                # synthetic descriptors are never passed to native functions.
                owner = types.SimpleNamespace(uncertain=False, sdk_reader=captured[2],
                    _validate_sdk_request=lambda *a: None, check=lambda: None,
                    _sdk_parent_epochs={}, fds={})
                def acquire(parents, fence):
                    adopted.append(parents)
                    fence()
                    for fd in (42, 43):
                        owner.fds[fd] = None
                        owner._sdk_parent_epochs[fd] = object()
                    return (42, 43)
                def close(fd):
                    closed.append(fd)
                    if unknown and fd == 42:
                        owner.uncertain = True
                        raise OSError('unknown synthetic close')
                    del owner.fds[fd]
                    del owner._sdk_parent_epochs[fd]
                owner._open_parent_directories = acquire
                owner.close = close
                nested = json.loads(state['_sources']['request.json'])['sdk_review_request']
                producer.bind_sdk_owner(owner, nested, captured[3], captured[1], captured[2])
                self.assertEqual(producer.adopt_sdk_owner(owner), (42, 43))
                captured.clear()
                if explicit_finish:
                    producer.finish_sdk_owner(owner)
                elif unknown:
                    with self.assertRaises(owner.sdk_reader.Refusal):
                        producer.retire()
                else:
                    producer.retire()
            code, out, err, state, _ = self.run_prefix(
                program='importedLinkedDartWorkspaceSnapshotPrecheck',
                snapshot_hook=loaded, snapshot_ready_hook=ready)
            self.assertEqual(adopted, [(90, 91)])
            self.assertEqual(closed, [42, 43])
            self.assertEqual(code, 0 if explicit_finish else 2)
            self.assertEqual(len(out.splitlines()), 2 if explicit_finish else 1)
            if not explicit_finish:
                self.assertIsNone(state['_session_output'])
            self.assertFalse(state['_session_producer'].authorizes_execution)

    def test_original_ready_request_keeps_actual_copy_fixture_live(self):
        native_stat = os.stat
        seen = []
        def ready(producer, state):
            request = json.loads(state['_sources']['request.json'])
            reviewed = json.loads(request['sdk_review_request'])
            compared = json.loads(reviewed['comparison_request'])
            for key in ('original_copy', 'proposed_copy'):
                self.assertTrue(stat.S_ISDIR(native_stat(compared[key]).st_mode))
                seen.append(compared[key])
        code, _, err, _, _ = self.run_prefix(
            program='importedLinkedDartWorkspaceSnapshotPrecheck', snapshot_ready_hook=ready)
        self.assertEqual((code, err), (0, ''))
        self.assertEqual(len(seen), 2)

    def test_original_snapshot_capture_swallowed_reentry_revokes_before_publication(self):
        attempted = []
        def reenter(filename, state, globals_):
            if not attempted:
                attempted.append(True)
                with self.assertRaisesRegex(ValueError, 'snapshot_capture_repeated'):
                    state['_session_producer'].capture_snapshot()
        code, out, err, state, closes = self.run_prefix(
            program='importedLinkedDartWorkspaceSnapshotPrecheck', snapshot_hook=reenter)
        self.assertEqual(code, 2)
        self.assertTrue(attempted)
        self.assertIsNone(state['_session_output'])
        self.assertEqual(len(out.splitlines()), 1)
        self.assertTrue(self.last_snapshot_released)
        self.assertEqual(closes[-2:], [90, 91])

    def test_fixed_snapshot_precheck_stop_deadline_reentry_and_parent_change_refuse_before_marker(self):
        for mode in ('snapshot-syntax','snapshot-stop','snapshot-candidate-stop','snapshot-deadline','snapshot-reentry','snapshot-parent-change'):
            with self.subTest(mode=mode):
                code, out, err, state, closes = self.run_prefix(mode, program='importedLinkedDartWorkspaceSnapshotPrecheck')
                self.assertEqual(code, 2)
                self.assertTrue(state['_snapshot_attempted'])
                self.assertFalse(state['_snapshot_prechecked'])
                self.assertTrue(state['_snapshot_invalidated'])
                self.assertIsNone(state['_snapshot_candidate'])
                self.assertIsNone(state['_session_output'])
                self.assertEqual(len(out.splitlines()), 1)
                self.assertEqual(closes[-2:], [90, 91])

    def test_fixed_snapshot_precheck_restores_existing_module_bindings_including_none(self):
        import types
        first = 'asg_snapshot_imported_linked_dart_diagnostics'
        second = 'asg_snapshot_prepare_self_candidate'
        retained = types.ModuleType('prior_owner_module')
        with patch.dict(sys.modules, {first: retained, second: None}):
            code, _, err, state, _ = self.run_prefix(program='importedLinkedDartWorkspaceSnapshotPrecheck')
            self.assertEqual((code, err), (0, ''))
            self.assertTrue(state['_snapshot_prechecked'])
            self.assertIs(sys.modules[first], retained)
            self.assertIn(second, sys.modules)
            self.assertIsNone(sys.modules[second])

    def test_fixed_snapshot_precheck_propagates_prior_stop_into_candidate_without_handler_reset(self):
        retained = []
        def observe(name, state, module):
            if name.endswith(':prepare_self_candidate>'): retained.append(module)
        code, _, _, state, _ = self.run_prefix('snapshot-candidate-stop',
            program='importedLinkedDartWorkspaceSnapshotPrecheck', snapshot_hook=observe)
        self.assertEqual(code, 2)
        self.assertEqual(len(retained), 1)
        self.assertTrue(retained[0]['_stop_requested'])
        self.assertEqual(self.last_snapshot_handler_count, 1)
        self.assertTrue(state['_stopped'])
        self.assertFalse(state['_snapshot_prechecked'])
        self.assertIsNone(state['_session_output'])

    def test_fixed_snapshot_precheck_cannot_skip_original_support_and_approval_guards(self):
        for mode in ('support-overflow', 'request-authorized'):
            with self.subTest(mode=mode):
                code, _, _, state, _ = self.run_prefix(mode, program='importedLinkedDartWorkspaceSnapshotPrecheck')
                self.assertEqual(code, 2)
                self.assertFalse(state['_snapshot_attempted'])
                self.assertEqual(self.last_snapshot_loads, ())
                self.assertFalse(state['_snapshot_prechecked'])
                self.assertIsNone(state['_session_output'])

    def test_metadata_session_producer_is_not_an_sdk_transport_before_read_acquisition(self):
        def inspect(producer, state):
            nested = json.loads(state['_sources']['request.json'])['sdk_review_request']
            with patch.object(diagnostics, 'acquisition_owner_class',
                    side_effect=AssertionError('Wrong phase must not construct an SDK owner')) as acquire:
                with self.assertRaises(ValueError):
                    diagnostics.review_sdk(nested, object(), comparison, reader, _transport=producer)
                acquire.assert_not_called()
            producer.verify_inputs() # Wrong-interface refusal cannot invent retirement authority.
            self.assertFalse(producer.authorizes_execution)
        code, _, err, state, _ = self.run_prefix(producer_hook=inspect)
        self.assertEqual((code, err), (0, ''))
        self.assertIsNone(state['_session_output'])

    def test_original_entry_fence_observes_metadata_without_late_catalog_or_body_work(self):
        def inspect(producer, state):
            with (patch.object(os, 'scandir', side_effect=AssertionError('No late catalog')),
                  patch.object(os, 'open', side_effect=AssertionError('No late acquisition')),
                  patch.object(os, 'read', side_effect=AssertionError('No late body read'))):
                producer.verify_input_entries()
            producer.verify_inputs()
            self.assertFalse(producer.authorizes_execution)
        code, _, err, state, closes = self.run_prefix(producer_hook=inspect)
        self.assertEqual((code, err), (0, ''))
        self.assertIsNone(state['_session_output'])
        self.assertEqual(closes[-2:], [90, 91])

    def test_original_entry_fence_reentry_or_changed_parent_permanently_revokes(self):
        import types
        for reentry in (False, True):
            def inspect(producer, state):
                original = os.fstat
                entered = []
                def fstat(fd):
                    info = original(fd)
                    if fd == 90 and not entered:
                        entered.append(True)
                        if reentry:
                            with self.assertRaises(ValueError):
                                producer.verify_input_entries()
                        else:
                            info = types.SimpleNamespace(**vars(info))
                            info.st_mtime_ns += 1
                    return info
                with patch.object(os, 'fstat', fstat), patch.object(os, 'scandir', side_effect=AssertionError('No entry-phase catalogs')):
                    with self.assertRaises(ValueError):
                        producer.verify_input_entries()
                self.assertTrue(entered)
                with patch.object(os, 'fstat', side_effect=AssertionError('No revoked observation')):
                    with self.assertRaises(ValueError):
                        producer.verify_input_entries()
            code, _, _, state, closes = self.run_prefix(producer_hook=inspect)
            self.assertEqual(code, 2)
            self.assertIsNone(state['_session_output'])
            self.assertEqual(closes[-2:], [90, 91])

    def test_current_parent_prefix_captures_sources_without_executing_them(self):
        code, output, errors, state, closes = self.run_prefix()
        self.assertEqual((code, errors), (0, ''))
        self.assertEqual(closes, [100, 101, 102, 103, 104, 90, 91])
        self.assertEqual(set(state['_sources']), {'request.json', *BootstrapSnapshotTests.names})
        self.assertEqual(json.loads(state['_sources']['request.json'])['version'], 2)
        self.assertFalse(state['_session_producer'].authorizes_execution)
        self.assertEqual(json.loads(output)['captured_files'], 5)
        self.assertTrue(state['_release_used']); self.assertTrue(state['_release_accepted'])
        with patch.object(os, 'fstat', side_effect=AssertionError('No replay IO')):
            with self.assertRaisesRegex(ValueError, 'release_repeated'): state['_release']()
        with self.assertRaises(TypeError): state['_sources']['request.json'] = 'changed'
        value = json.loads(output)
        self.assertEqual(value['scope'], 'asg-linked-workspace-parent-preflight')
        self.assertEqual(value['nonce'], 'a' * 32)
        self.assertEqual(value['transport'][:2], [1, 21]); self.assertEqual(value['workspace'][:2], [1, 22])
        self.assertFalse(state['_uncertain']); self.assertFalse(state['_quarantined'])

    def test_context_and_group_failures_never_borrow_original_slots(self):
        for mode in ('boolean-device', 'duplicate', 'noncanonical', 'wrong-scope', 'wrong-group'):
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual((code, output, closes), (2, '', []))

    def test_parent_stop_and_closure_faults_never_become_successful_preflight(self):
        for mode in ('same-parent', 'stale-inode', 'public-mode', 'wrong-owner', 'foreign-catalog',
                     'workspace-nonempty', 'renamed-held-path', 'flag-stuck', 'stop-after-catalog',
                     'late-metadata', 'unknown-close', 'first-witness', 'scanner-close',
                     'catalog-flood', 'deadline-after-catalog', 'short-budget'):
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual(code, 2)
                self.assertEqual(errors, 'Linked workspace parent preflight unavailable.\n')
                if mode in ('unknown-close', 'first-witness', 'scanner-close'): self.assertTrue(state['_uncertain'])
                if mode == 'first-witness':
                    self.assertFalse(closes); self.assertEqual(state['_quarantined'], {90: None})
                if mode == 'unknown-close': self.assertEqual(state['_quarantined'], {91: (1, 22)})


    def test_fragmented_utf8_sources_are_captured_only_after_all_file_closures(self):
        code, output, errors, state, closes = self.run_prefix(chunk=1)
        self.assertEqual((code, errors), (0, ''))
        self.assertEqual(len(state['_captured']), 5); self.assertEqual(len(closes), 7)
        for name in BootstrapSnapshotTests.names: self.assertIn('NEVER EXECUTE 😀', state['_sources'][name])

    def test_source_body_and_original_readset_faults_never_import_helpers(self):
        for mode in ('file-nonregular', 'file-public', 'file-linked', 'file-size', 'file-name',
                     'file-digest', 'file-truncated', 'file-extra', 'file-utf8', 'file-late',
                     'file-stop', 'file-deadline', 'previous-source'):
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual((code, output), (2, ''))
                self.assertEqual(closes[-2:], [90, 91])
                if mode == 'previous-source': self.assertEqual(len(state['_sources']), 1)
                else: self.assertFalse(state['_sources'])

    def test_source_first_witness_and_close_uncertainty_keep_historical_labels(self):
        for mode in ('file-first-witness', 'file-unknown-close'):
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual((code, output), (2, ''))
                self.assertTrue(state['_uncertain']); self.assertFalse(state['_sources'])
                self.assertIn(100, state['_quarantined'])
                self.assertEqual(closes.count(100), 0 if mode == 'file-first-witness' else 1)
                self.assertEqual(closes[-2:], [90, 91])


    def test_parent_release_stale_replay_truncated_and_cancelled_packets_refuse(self):
        for mode in ('release-pid', 'release-nonce', 'release-context', 'release-scope',
                     'release-duplicate', 'release-space', 'release-replay', 'release-extra',
                     'release-truncated', 'release-empty', 'release-closed-peer', 'release-stop', 'release-deadline'):
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual(code, 2); self.assertTrue(state['_release_used'])
                self.assertFalse(state['_release_accepted']); self.assertEqual(closes[-2:], [90, 91])
                self.assertEqual(len(state['_sources']), 5)

    def test_release_readiness_wait_stop_and_deadline_do_not_read_input(self):
        for mode in ('release-wait-stop','release-wait-deadline'):
            with self.subTest(mode=mode):
                code,out,err,state,closes=self.run_prefix(mode)
                self.assertEqual(code,2);self.assertFalse(state['_release_accepted'])
                self.assertEqual(self.last_release_reads,())
                self.assertEqual(len(self.last_release_polls),1)
                self.assertEqual(closes[-2:],[90,91]);self.assertEqual(len(state['_sources']),5)

    def test_release_readiness_delays_then_bounds_each_control_read(self):
        code,out,err,state,closes=self.run_prefix('release-delayed')
        self.assertEqual((code,err),(0,''));self.assertTrue(state['_release_accepted'])
        self.assertGreaterEqual(len(self.last_release_polls),4)
        self.assertTrue(all(0<n<=128 for n in self.last_release_reads))
        self.assertEqual(closes[-2:],[90,91])

    def test_late_retirement_stop_or_deadline_invalidates_success_despite_historical_release(self):
        for mode in ('stop-during-retire', 'deadline-during-retire'):
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual(code, 2); self.assertTrue(state['_release_accepted'])
                self.assertFalse(state['_quarantined']); self.assertEqual(len(closes), 7)


    def test_private_origin_claim_cannot_be_restored_forged_or_replayed(self):
        claimed = []
        def exercise(origin, state):
            self.assertFalse(origin.authorizes_execution)
            with patch.object(os, 'fstat', side_effect=AssertionError('No invalid-origin IO')):
                with self.assertRaises(ValueError): type(origin)({'nonce': 'a' * 32})
                forged = object.__new__(type(origin))
                with self.assertRaises(ValueError): forged.verify()
                with self.assertRaises(ValueError): forged.claim()
                with self.assertRaises(ValueError): forged.prepare_session()
                with self.assertRaises(ValueError): origin.validate_claim({'workspace': 91})
                with self.assertRaises(ValueError): state['_make_origin']()
            key = origin.claim(); origin.validate_claim(key)
            copied = origin.claim
            with patch.object(os, 'fstat', side_effect=AssertionError('No claim replay IO')):
                with self.assertRaises(ValueError): copied()
                with self.assertRaises(ValueError): origin.validate_claim(object())
            claimed.append((origin, key))
        code, output, errors, state, closes = self.run_prefix(origin_hook=exercise)
        self.assertEqual(code, 2); self.assertEqual(len(closes), 7)
        self.assertIsNone(state['_session_producer'])
        origin, key = claimed[0]
        self.assertIsNone(state['_origin_epoch'])
        with patch.object(os, 'fstat', side_effect=AssertionError('No expired-origin IO')):
            with self.assertRaises(ValueError): origin.verify()
            with self.assertRaises(ValueError): origin.validate_claim(key)

    def test_private_origin_observed_context_loss_is_sticky_after_equal_restore(self):
        import types
        for field in ('_sources', '_captured', '_original'):
            with self.subTest(field=field):
                def changed(origin, state):
                    original = state[field]
                    state[field] = types.MappingProxyType(dict(original))
                    with patch.object(os, 'fstat', side_effect=AssertionError('No restored-label IO')):
                        with self.assertRaises(ValueError): origin.verify()
                        state[field] = original
                        with self.assertRaises(ValueError): origin.verify()
                        with self.assertRaises(ValueError): origin.claim()
                code, output, errors, state, closes = self.run_prefix(origin_hook=changed)
                self.assertEqual(code, 2); self.assertEqual(len(closes), 7)

    def test_private_origin_budget_and_release_binding_cannot_be_repaired_after_observed_change(self):
        for field in ('_deadline', '_started', '_release_used', '_release_accepted'):
            with self.subTest(field=field):
                def changed(origin, state):
                    original = state[field]
                    state[field] = False if type(original) is bool else original + 1
                    with patch.object(os, 'fstat', side_effect=AssertionError('No changed-budget origin IO')):
                        with self.assertRaises(ValueError): origin.verify()
                        state[field] = original
                        with self.assertRaises(ValueError): origin.claim()
                code, output, errors, state, closes = self.run_prefix(origin_hook=changed)
                self.assertEqual(code, 2); self.assertEqual(len(closes), 7)

    def test_origin_factory_cannot_adopt_mismatched_active_ownership_as_its_baseline(self):
        for fd in (90, 91):
            with self.subTest(fd=fd):
                def exercise(state):
                    original = state['_fds'][fd]
                    state['_fds'][fd] = (original[0], original[1] + 999)
                    with patch.object(os, 'fstat', side_effect=AssertionError('No descriptor IO after initial ownership mismatch')):
                        with self.assertRaises(ValueError): state['_make_origin']()
                        state['_fds'][fd] = original
                        with self.assertRaisesRegex(ValueError, 'origin_repeated'): state['_make_origin']()
                code, output, errors, state, closes = self.run_prefix(before_origin_hook=exercise)
                self.assertEqual(code, 2); self.assertIsNone(state['_origin'])
                self.assertIsNone(state['_session_producer']); self.assertEqual(len(closes), 7)

    def test_private_origin_rejects_lost_descriptor_ownership_before_metadata(self):
        for mode in ('removed', 'replaced', 'changed', 'quarantined', 'quarantine-replaced'):
            with self.subTest(mode=mode):
                def lose(origin, state):
                    active = state['_fds']; original = dict(active); quarantine = state['_quarantined']
                    if mode == 'removed': active.pop(90)
                    elif mode == 'replaced': state['_fds'] = dict(active)
                    elif mode == 'changed': active[90] = (1, 999)
                    elif mode == 'quarantined': quarantine[90] = active[90]
                    else: state['_quarantined'] = {}
                    with patch.object(os, 'fstat', side_effect=AssertionError('Lost ownership must refuse before descriptor IO')):
                        with self.assertRaises(ValueError): origin.verify()
                        state['_fds'] = active
                        active.clear(); active.update(original)
                        state['_quarantined'] = quarantine; quarantine.clear()
                        with self.assertRaises(ValueError): origin.claim()
                code, output, errors, state, closes = self.run_prefix(origin_hook=lose)
                self.assertEqual(code, 2); self.assertEqual(len(closes), 7)

    def test_private_pending_creation_keeps_original_inputs_and_separate_output_transition(self):
        def exercise(producer,state):
            original=state['_original'][90]
            producer.create_pending();producer.verify_inputs()
            self.assertEqual(state['_original'][90],original)
            output=state['_session_output']
            self.assertTrue(output['verified']);self.assertTrue(output['closed']);self.assertFalse(output['unknown'])
            self.assertNotEqual(output['root'],original);self.assertEqual(output['stamp'][4],5)
            self.assertEqual((output['written'],output['verified_prefix'],output['synced']),(5,5,True))
            with patch.object(os,'open',side_effect=AssertionError('No repeated pending creation')):
                with self.assertRaises(ValueError):producer.create_pending()
            producer.verify_inputs();self.assertFalse(producer.authorizes_execution)
        code,output,errors,state,closes=self.run_prefix(producer_hook=exercise)
        self.assertEqual((code,errors),(0,''));self.assertEqual(closes,[100,101,102,103,104,105,90,91])

    def test_fixed_publication_program_uses_private_producer_and_emits_exact_second_frame(self):
        program='importedLinkedDartWorkspacePublicationProbe'
        code,output,errors,state,closes=self.run_prefix(program=program)
        self.assertEqual((code,errors),(0,''));self.assertEqual(len(closes),10)
        lines=output.splitlines(keepends=True);self.assertEqual(len(lines),2)
        self.assertTrue(all(len(line.encode())<=1024 for line in lines))
        first,receipt=map(json.loads,lines)
        self.assertEqual(first['scope'],'asg-linked-workspace-parent-preflight')
        self.assertEqual(receipt['scope'],'asg-linked-workspace-publication-probe')
        self.assertEqual(receipt['context_sha256'],hashlib.sha256(state['raw'].encode()).hexdigest())
        self.assertEqual(receipt['session'],list(state['_session_publication']['stamp']))
        self.assertEqual(receipt['workspace'],list(state['_original'][91]))
        self.assertTrue(state['_session_publication']['published'])
        self.assertFalse(state['_session_producer'].authorizes_execution)
        code,output,errors,state,closes=self.run_prefix()
        self.assertEqual((code,errors),(0,''));self.assertEqual(len(output.splitlines()),1)
        self.assertIsNone(state['_session_output']);self.assertIsNone(state['_session_publication'])

    def test_fixed_publication_program_failure_never_emits_final_receipt(self):
        for mode in ('pending-write-stop','publish-link-unknown','publish-unlink-unknown','publish-read-corrupt'):
            with self.subTest(mode=mode):
                code,output,errors,state,closes=self.run_prefix(mode,program='importedLinkedDartWorkspacePublicationProbe')
                self.assertEqual(code,2);self.assertEqual(len(output.splitlines()),1)
                self.assertFalse(state['_session_producer'].authorizes_execution)

    def test_private_publication_receipt_is_current_one_use_and_ignores_historical_labels(self):
        def exercise(producer,state):
            with patch.object(os,'fstat',side_effect=AssertionError('No premature/forged receipt IO')):
                with self.assertRaises(ValueError):producer.publication_receipt()
                forged=object.__new__(type(producer))
                with self.assertRaises(ValueError):forged.publication_receipt()
            producer.create_pending();producer.publish_session()
            physical=state['_session_publication']['stamp']
            state['_session_publication']['stamp']=(9,999,*physical[2:])
            state['_session_publication']['published']=False
            reply=producer.publication_receipt();packet=json.loads(reply)
            self.assertTrue(reply.endswith('\n'));self.assertLessEqual(len(reply.encode()),1024)
            self.assertEqual(tuple(packet),('version','scope','child_pid','nonce','context_sha256','transport','workspace','session','captured_files'))
            self.assertEqual((packet['version'],packet['scope'],packet['child_pid']),(1,'asg-linked-workspace-publication-probe',12345))
            self.assertEqual(packet['context_sha256'],hashlib.sha256(state['raw'].encode()).hexdigest())
            self.assertEqual(packet['nonce'],'a'*32);self.assertEqual(packet['captured_files'],5)
            self.assertEqual(packet['session'],list(physical));self.assertEqual(packet['workspace'],list(state['_original'][91]))
            self.assertFalse(producer.authorizes_execution)
            with patch.object(os,'fstat',side_effect=AssertionError('No repeated receipt IO')):
                with self.assertRaises(ValueError):producer.publication_receipt()
        code,output,errors,state,closes=self.run_prefix(producer_hook=exercise)
        self.assertEqual((code,errors),(0,''));self.assertEqual(len(closes),10)

    def test_private_publication_receipt_stop_during_serialization_returns_no_packet(self):
        def exercise(producer,state):
            producer.create_pending();producer.publish_session()
            original=json.dumps
            def stop(value,*args,**kwargs):
                result=original(value,*args,**kwargs)
                if isinstance(value,dict) and value.get('scope')=='asg-linked-workspace-publication-probe':state['_stopped']=True
                return result
            with patch.object(json,'dumps',stop):
                with self.assertRaises(ValueError):producer.publication_receipt()
            self.assertTrue(state['_session_publication']['published']) # Historical fact remains distinct.
            with patch.object(os,'fstat',side_effect=AssertionError('No cancelled receipt retry IO')):
                with self.assertRaises(ValueError):producer.publication_receipt()
        code,output,errors,state,closes=self.run_prefix(producer_hook=exercise)
        self.assertEqual(code,2);self.assertEqual(len(closes),10)

    def test_publication_accepts_fresh_native_reader_acquisitions_reusing_retired_integer(self):
        def exercise(producer,state):
            producer.create_pending();producer.publish_session();producer.verify_inputs()
            self.assertTrue(state['_session_publication']['published'])
            self.assertFalse(producer.authorizes_execution)
        code,output,errors,state,closes=self.run_prefix('publish-reader-reuse',producer_hook=exercise)
        self.assertEqual((code,errors),(0,''));self.assertEqual(closes,[100,101,102,103,104,105,105,105,90,91])

    def test_reused_reader_unknown_witness_close_stop_and_flags_never_revive_old_owner(self):
        modes=('publish-reader-reuse-first-witness','publish-reader-reuse-close-unknown',
               'publish-reader-reuse-stop-close','publish-reader-reuse-inheritable')
        for mode in modes:
            with self.subTest(mode=mode):
                def exercise(producer,state):
                    producer.create_pending()
                    with self.assertRaises((ValueError,OSError)):producer.publish_session()
                    row=state['_session_publication']
                    self.assertTrue(row['linked']);self.assertFalse(row['unlink_attempted']);self.assertFalse(row['published'])
                    with patch.object(os,'fstat',side_effect=AssertionError('No retired reader-label IO')):
                        with self.assertRaises(ValueError):producer.verify_inputs()
                code,output,errors,state,closes=self.run_prefix(mode,producer_hook=exercise)
                self.assertEqual(code,2)
                self.assertEqual(closes.count(105),1 if mode.endswith('first-witness') else 2)
                self.assertEqual(105 in state['_quarantined'],mode.endswith(('first-witness','close-unknown')))

    def test_publication_probe_accepts_original_apfs_regular_entry_link_profile(self):
        code,output,errors,state,closes=self.run_prefix(mode='apfs-entry-links',program='importedLinkedDartWorkspacePublicationProbe')
        self.assertEqual((code,errors),(0,''))
        frames=[json.loads(line) for line in output.splitlines()]
        self.assertEqual(len(frames),2)
        self.assertEqual(frames[0]['transport'][3],2)
        self.assertEqual(frames[1]['transport'][3],3)
        self.assertEqual(frames[1]['session'][3],1)
        self.assertTrue(state['_session_publication']['published'])
        self.assertFalse(state['_uncertain'])
        self.assertFalse(state['_session_producer'].authorizes_execution)

    def test_publication_probe_rejects_excess_or_changed_root_link_profiles(self):
        for mode in ('pending-root-excess-links','publish-root-link-drift'):
            with self.subTest(mode=mode):
                code,output,errors,state,closes=self.run_prefix(mode=mode,program='importedLinkedDartWorkspacePublicationProbe')
                self.assertEqual(code,2)
                self.assertEqual(len(output.splitlines()),1)
                self.assertFalse(state['_session_publication'] and state['_session_publication']['published'])
                self.assertEqual(closes.count(105),1)

    def test_private_session_publication_requires_acknowledged_transitions_and_read_source_closure(self):
        def exercise(producer,state):
            producer.create_pending();producer.publish_session();producer.verify_inputs()
            row=state['_session_publication']
            self.assertTrue(all(row[k] for k in ('link_attempted','linked','unlink_attempted','unlinked','published')))
            self.assertFalse(row['unknown']);self.assertEqual(row['stamp'][3],1)
            self.assertEqual(set(state['_captured']),{'request.json',*BootstrapSnapshotTests.names})
            with patch.object(os,'link',side_effect=AssertionError('No publication retry')):
                with self.assertRaises(ValueError):producer.publish_session()
            producer.verify_inputs();self.assertFalse(producer.authorizes_execution)
        code,output,errors,state,closes=self.run_prefix(producer_hook=exercise)
        self.assertEqual((code,errors),(0,''));self.assertEqual(closes,[100,101,102,103,104,105,106,107,90,91])

    def test_session_publication_lost_ack_stop_foreign_and_readback_failures_preserve_outputs(self):
        cases={'publish-link-unknown':(False,False),'publish-unlink-unknown':(True,False),
               'publish-link-stop':(True,False),'publish-unlink-stop':(True,True),
               'publish-foreign':(True,False),'publish-read-corrupt':(True,False),'publish-close-unknown':(True,False),
               'publish-close-stop':(True,False),'publish-link-reentry':(True,False),'publish-pending-foreign':(True,False)}
        for mode,acks in cases.items():
            with self.subTest(mode=mode):
                def exercise(producer,state):
                    producer.create_pending()
                    with self.assertRaises((ValueError,OSError)):producer.publish_session()
                    row=state['_session_publication']
                    self.assertEqual((row['linked'],row['unlinked']),acks)
                    self.assertTrue(row['unknown']);self.assertFalse(row['published'])
                    with patch.object(os,'link',side_effect=AssertionError('No publication retry')):
                        with self.assertRaises(ValueError):producer.publish_session()
                code,output,errors,state,closes=self.run_prefix(mode,producer_hook=exercise)
                self.assertEqual(code,2);self.assertFalse(state['_session_producer'].authorizes_execution)

    def test_pending_short_writes_verify_each_acknowledged_prefix_on_original_fd(self):
        def exercise(producer,state):
            producer.create_pending();producer.verify_inputs()
            row=state['_session_output']
            self.assertEqual((row['written'],row['verified_prefix'],row['synced']),(5,5,True))
            self.assertTrue(row['closed']);self.assertTrue(row['verified'])
        code,output,errors,state,closes=self.run_prefix('pending-short-write',producer_hook=exercise)
        self.assertEqual((code,errors),(0,''));self.assertEqual(len(closes),8)

    def test_pending_write_and_sync_failures_retain_ack_facts_without_retry(self):
        expected={
            'pending-write-zero':(0,0,False), 'pending-write-overcount':(0,0,False),
            'pending-write-unknown':(0,0,False), 'pending-write-stop':(1,0,False),
            'pending-write-deadline':(1,0,False), 'pending-write-corrupt':(5,0,False),
            'pending-fsync-unknown':(5,5,False), 'pending-fsync-stop':(5,5,True)}
        for mode,facts in expected.items():
            with self.subTest(mode=mode):
                def exercise(producer,state):
                    with self.assertRaises((ValueError,OSError)):producer.create_pending()
                    row=state['_session_output']
                    self.assertEqual((row['written'],row['verified_prefix'],row['synced']),facts)
                    self.assertTrue(row['unknown']);self.assertTrue(row['closed']);self.assertFalse(row['verified'])
                    with patch.object(os,'write',side_effect=AssertionError('No write retry')):
                        with self.assertRaises(ValueError):producer.create_pending()
                code,output,errors,state,closes=self.run_prefix(mode,producer_hook=exercise)
                self.assertEqual(code,2);self.assertEqual(len(closes),8)

    def test_pending_historical_labels_cannot_adopt_replacement_or_restore_revoked_proof(self):
        def exercise(producer,state):
            producer.create_pending()
            output=state['_session_output'];original=output['stamp']
            output['stamp']=(original[0],original[1]+1,*original[2:])
            named=os.stat
            def foreign(name,**kwargs):
                info=named(name,**kwargs)
                if name=='sdk-session.pending':info.st_ino+=1
                return info
            with patch.object(os,'stat',foreign):
                with self.assertRaises(ValueError):producer.verify_inputs()
            output['stamp']=original
            with patch.object(os,'fstat',side_effect=AssertionError('No restored pending proof IO')):
                with self.assertRaises(ValueError):producer.verify_inputs()
        code,output,errors,state,closes=self.run_prefix(producer_hook=exercise)
        self.assertEqual(code,2);self.assertEqual(len(closes),8)

    def test_private_pending_failure_preserves_unknown_outputs_without_retry_or_grant(self):
        modes=('pending-open-unknown','pending-first-witness','pending-close-unknown','pending-stop',
               'pending-public','pending-foreign','pending-root','pending-prefix','pending-reentry','pending-deadline','pending-stop-close','pending-root-close')
        for mode in modes:
            with self.subTest(mode=mode):
                def fail_creation(producer,state):
                    with self.assertRaises((ValueError,OSError)):producer.create_pending()
                    with patch.object(os,'fstat',side_effect=AssertionError('No revoked pending IO')):
                        with self.assertRaises(ValueError):producer.verify_inputs()
                code,output,errors,state,closes=self.run_prefix(mode,producer_hook=fail_creation)
                self.assertEqual(code,2);record=state['_session_output']
                self.assertTrue(record['attempted']);self.assertTrue(record['unknown']);self.assertFalse(record['verified'])
                self.assertFalse(state['_session_producer'].authorizes_execution)
                if mode=='pending-open-unknown':self.assertIsNone(record['fd']);self.assertEqual(len(closes),7)
                elif mode=='pending-first-witness':self.assertEqual(record['fd'],105);self.assertIsNone(record['identity']);self.assertEqual(len(closes),7)
                else:self.assertEqual(len(closes),8)

    def test_support_scope_accepts_three_sorted_zero_length_captures_without_authority(self):
        def inspect(producer, state):
            self.assertEqual(producer.support_file_count, 3)
            self.assertFalse(producer.authorizes_execution)
        code, output, errors, state, closes = self.run_prefix('support-three', producer_hook=inspect)
        self.assertEqual((code, errors), (0, '')); self.assertEqual(len(closes), 7)

    def test_support_scope_refuses_invalid_captured_envelopes_before_producer(self):
        modes = ('request-version', 'request-profile', 'request-authorized', 'request-selected',
                 'request-sdk-noncanonical', 'request-duplicate', 'support-boolean',
                 'support-selected', 'support-empty', 'support-traversal', 'support-alias',
                 'support-overflow', 'support-digest', 'support-noncanonical', 'support-prefix', 'support-total', 'support-unsorted')
        for mode in modes:
            with self.subTest(mode=mode):
                code, output, errors, state, closes = self.run_prefix(mode)
                self.assertEqual(code, 2); self.assertIsNone(state['_session_producer'])
                self.assertEqual(len(closes), 7)
                self.assertTrue(state['_release_accepted'])

    def test_session_producer_transfer_revokes_public_origin_and_forged_consumers(self):
        retained = []
        def exercise(producer, state):
            self.assertFalse(producer.authorizes_execution)
            self.assertEqual(producer.support_file_count, 1)
            producer.verify_inputs()
            with patch.object(os, 'fstat', side_effect=AssertionError('No transferred or forged consumer IO')):
                with self.assertRaises(ValueError): state['_origin'].verify()
                with self.assertRaises(ValueError): state['_origin'].prepare_session()
                with self.assertRaises(ValueError): type(producer)({'root': 90})
                forged = object.__new__(type(producer))
                with self.assertRaises(ValueError): forged.verify_inputs()
                with self.assertRaises(ValueError): forged.retire()
            producer.verify_inputs()  # Invalid outsider calls cannot revoke the owner.
            retained.append(producer.verify_inputs)
        code, output, errors, state, closes = self.run_prefix(producer_hook=exercise)
        self.assertEqual((code, errors), (0, '')); self.assertEqual(len(closes), 7)
        with patch.object(os, 'fstat', side_effect=AssertionError('No expired producer IO')):
            with self.assertRaises(ValueError): retained[0]()

    def test_session_producer_observed_ownership_loss_stays_revoked_after_restore(self):
        def exercise(producer, state):
            active = state['_fds']; original = dict(active)
            active.pop(91)
            with patch.object(os, 'fstat', side_effect=AssertionError('No lost producer ownership IO')):
                with self.assertRaises(ValueError): producer.verify_inputs()
                active.update(original)
                with self.assertRaises(ValueError): producer.verify_inputs()
        code, output, errors, state, closes = self.run_prefix(producer_hook=exercise)
        self.assertEqual(code, 2); self.assertEqual(len(closes), 7)

    def test_session_producer_and_origin_retirement_revoke_transferred_lifetime(self):
        for retire_origin in (False, True):
            with self.subTest(retire_origin=retire_origin):
                def exercise(producer, state):
                    copied = producer.verify_inputs
                    if retire_origin: state['_origin'].retire()
                    else: producer.retire()
                    with patch.object(os, 'fstat', side_effect=AssertionError('No retired producer IO')):
                        with self.assertRaises(ValueError): copied()
                code, output, errors, state, closes = self.run_prefix(producer_hook=exercise)
                self.assertEqual(code, 2); self.assertEqual(len(closes), 7)

    def test_private_origin_explicit_retirement_revokes_copied_methods(self):
        def retire(origin, state):
            copied = origin.verify
            origin.retire()
            with patch.object(os, 'fstat', side_effect=AssertionError('No retired-origin IO')):
                with self.assertRaises(ValueError): copied()
                with self.assertRaises(ValueError): origin.claim()
        code, output, errors, state, closes = self.run_prefix(origin_hook=retire)
        self.assertEqual(code, 2); self.assertEqual(len(closes), 7)

    def test_private_origin_reentry_cannot_be_hidden_by_nominal_metadata_return(self):
        code, output, errors, state, closes = self.run_prefix('origin-reentry')
        self.assertEqual(code, 2); self.assertEqual(len(closes), 7)
        self.assertIsNone(state['_origin_epoch'])




class FixedCatalogObserverTests(unittest.TestCase):
    def run_observer(self, *, entries=None, stage=None, change=None, raw=None, close_error=False, release=None, chunk_size=128, reuse_scan_fd=False):
        import signal
        from types import SimpleNamespace
        source = bootstrap_entry_source('importedLinkedDartCatalogObserver')
        rows = {90: [1, 100, stat.S_IFDIR | 0o700, 2, 192, 1, 2, 501, 20],
                91: [1, 101, stat.S_IFDIR | 0o700, 2, 64, 1, 2, 501, 20],
                0: [1, 102, stat.S_IFIFO | 0o600, 1, 0, 0, 0, 501, 20]}
        context = dict(version=1, scope='asg-linked-catalog-observer', nonce='a'*32,
                       context_sha256='b'*64, budget_ms=5000,
                       transport=rows[90][:], workspace=rows[91][:])
        if change: change(context)
        raw = json.dumps(context, separators=(',', ':')) if raw is None else raw
        namespace = {}; closed = []; active_closed=set(); scans = []; handlers = []; observed = []; parents = {}
        names = ['request.json', 'imported_linked_dart_diagnostics.py',
                 'imported_linked_commit_edit_comparison.py', 'imported_linked_commit_copy_recheck.py',
                 'prepare_self_candidate.py', 'sdk-session']
        def fstat(fd):
            if fd in active_closed: raise OSError(9, 'closed')
            r = rows[fd]
            return SimpleNamespace(**dict(zip(('st_dev','st_ino','st_mode','st_nlink','st_size','st_mtime_ns','st_ctime_ns','st_uid','st_gid'),r)))
        class Scan:
            def __init__(self, fd): self.fd=fd; self.retired=0
            def __iter__(self):
                for name in (entries if entries is not None else names) if parents[self.fd] == 90 else []:
                    observed.append(name)
                    if stage == 'entry': handlers[0](signal.SIGTERM, None)
                    yield SimpleNamespace(name=name)
            def close(self):
                self.retired += 1
                if stage == 'scan_close': raise OSError('lost scan acknowledgement')
        def scan(fd):
            value=Scan(fd);scans.append(value);return value
        def opening(name, flags, *, dir_fd):
            self.assertEqual(name,'.')
            self.assertTrue(flags & os.O_DIRECTORY and flags & os.O_CLOEXEC)
            fd=100 if reuse_scan_fd else 100+len(parents);parents[fd]=dir_fd;rows[fd]=rows[dir_fd][:];active_closed.discard(fd)
            return fd
        def close(fd):
            if close_error: raise OSError('lost close acknowledgement')
            if stage == 'close_reentry':
                with self.assertRaisesRegex(ValueError, 'close_replay'):
                    namespace['_retire'](fd)
            closed.append(fd);active_closed.add(fd)
        default_release=(json.dumps(dict(version=1,scope='asg-linked-catalog-observer-release',observer_pid=1234,nonce=context.get('nonce','a'*32),observer_context_sha256=hashlib.sha256(raw.encode()).hexdigest()),separators=(',',':'))+'\n').encode()
        packet=default_release if release is None else release(default_release) if callable(release) else release
        input_stream=io.BytesIO(packet)
        def reading(fd,limit):
            self.assertEqual(fd,0);self.assertLessEqual(limit,128)
            return input_stream.read(min(limit,chunk_size))
        def selecting(*args):
            if stage=='release_wait': handlers[0](signal.SIGTERM,None)
            return ([0],[],[])
        output, errors = io.StringIO(), io.StringIO()
        with patch('signal.signal', side_effect=lambda sig,cb: handlers.append(cb)), \
             patch.object(sys,'argv',['fixed',raw]), patch.object(sys,'stdout',output), patch.object(sys,'stderr',errors), \
             patch('os.fstat',side_effect=fstat), patch('os.scandir',side_effect=scan), patch('os.open',side_effect=opening), \
             patch('os.close',side_effect=close), patch('os.read',side_effect=reading), patch('select.select',side_effect=selecting), patch('fcntl.fcntl',return_value=os.O_RDONLY), patch('os.set_inheritable'), patch('os.get_inheritable',return_value=False), \
             patch('os.geteuid',return_value=501), patch('os.getpid',return_value=1234):
            with self.assertRaises(SystemExit) as result: exec(compile(source,'fixed-catalog-observer','exec'),namespace)
        return result.exception.code, output.getvalue(), errors.getvalue(), scans, closed, observed

    def test_original_observer_accepts_new_acquisition_reusing_confirmed_closed_scan_fd(self):
        code,output,errors,scans,closed,observed=self.run_observer(reuse_scan_fd=True)
        self.assertEqual((code,errors),(0,''))
        self.assertEqual(len(scans),2)
        self.assertTrue(all(scan.retired==1 for scan in scans))
        self.assertEqual(closed.count(100),2) # Two acknowledged native acquisitions.
        self.assertEqual(len(json.loads(output)['names']),6)

    def test_swallowed_observer_close_reentry_denies_frame_and_drains_known_handles(self):
        code, output, errors, scans, closed, observed = self.run_observer(stage='close_reentry')
        self.assertEqual(code, 2)
        self.assertEqual(output, '')
        self.assertTrue(errors)
        self.assertEqual(closed, [100, 90, 91, 0])
        self.assertEqual([scan.retired for scan in scans], [1])

    def test_original_observer_unknown_close_never_reopens_same_scan_number(self):
        code,output,errors,scans,closed,observed=self.run_observer(reuse_scan_fd=True,close_error=True)
        self.assertEqual(code,2)
        self.assertEqual(output,'')
        self.assertEqual(len(scans),1)
        self.assertEqual(closed,[])

    def test_fixed_published_catalog_frame_only_after_source_retirement(self):
        self.assertLessEqual(len(bootstrap_entry_source('importedLinkedDartCatalogObserver').encode('utf-8')),8192)
        code, output, errors, scans, closed, observed = self.run_observer()
        self.assertEqual(code,0);self.assertEqual(errors,'')
        packet=json.loads(output);self.assertEqual(packet['observer_pid'],1234)
        self.assertEqual(packet['scope'],'asg-linked-catalog-observation')
        self.assertEqual(packet['workspace_names'],[]);self.assertEqual(len(packet['names']),6)
        self.assertEqual([s.retired for s in scans],[1,1]);self.assertEqual(closed,[100,101,90,91,0])
        self.assertLessEqual(len(output.encode()),1024)

    def test_foreign_duplicate_missing_and_overflow_names_refuse(self):
        overflow=['request.json','imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py','sdk-session','foreign']
        for entries in (['foreign'], ['request.json']*10000, [], ['sdk-session'],overflow):
            with self.subTest(entries=entries[:2]):
                code,out,err,scans,closed,seen=self.run_observer(entries=entries)
                self.assertEqual(code,2);self.assertEqual(out,'');self.assertTrue(err)
                self.assertEqual(scans[0].retired,1);self.assertLessEqual(len(seen),7)

    def test_stop_scan_close_and_parent_close_uncertainty_emit_no_frame(self):
        for kwargs in (dict(stage='entry'),dict(stage='scan_close'),dict(close_error=True)):
            with self.subTest(kwargs=kwargs):
                code,out,err,scans,closed,seen=self.run_observer(**kwargs)
                self.assertEqual(code,2);self.assertEqual(out,'');self.assertTrue(err)
                self.assertTrue(all(s.retired==1 for s in scans))

    def test_malformed_context_refuses_before_any_descriptor_or_scan(self):
        for change in (lambda c:c.update(budget_ms=True),lambda c:c.update(budget_ms=0),
                       lambda c:c.update(nonce='0'*32),lambda c:c.update(transport=[1]),
                       lambda c:c.update(workspace=c['transport']),lambda c:c.update(scope='other')):
            code,out,err,scans,closed,seen=self.run_observer(change=change)
            self.assertEqual(code,2);self.assertEqual(out,'');self.assertEqual(scans,[]);self.assertEqual(closed,[])

    def test_duplicate_oversized_and_noncanonical_raw_contexts_have_zero_io(self):
        for raw in ('x'*2049, '{"version":1,"version":1}', '{}', ' [] '):
            code,out,err,scans,closed,seen=self.run_observer(raw=raw)
            self.assertEqual(code,2);self.assertEqual(out,'')
            self.assertEqual(scans,[]);self.assertEqual(closed,[]);self.assertEqual(seen,[])

    def test_release_is_exact_pid_and_complete_observer_context_before_any_scan(self):
        for release in (b'', b'x'*1025, lambda p:p+p, lambda p:p.replace(b'1234',b'1235'),
                        lambda p:p.replace(b'aaaaaaaa',b'bbbbbbbb'), lambda p:p.replace(b'observer_context_sha256',b'request_sha256')):
            code,out,err,scans,closed,seen=self.run_observer(release=release)
            self.assertEqual(code,2);self.assertEqual(out,'');self.assertEqual(scans,[])
            self.assertEqual(closed,[90,91,0]);self.assertTrue(err)

    def test_release_fragmentation_and_stop_preserve_one_use_source_closure(self):
        code,out,err,scans,closed,seen=self.run_observer(chunk_size=1)
        self.assertEqual(code,0);self.assertEqual(len(scans),2);self.assertEqual(closed,[100,101,90,91,0])
        code,out,err,scans,closed,seen=self.run_observer(stage='release_wait')
        self.assertEqual(code,2);self.assertEqual(out,'');self.assertEqual(scans,[])
        self.assertEqual(closed,[90,91,0])


class StagingBootstrapPreflightTests(unittest.TestCase):
    """Static admission only: descriptor access is trapped, no worker grant."""
    def context(self):
        names = ('imported_linked_dart_diagnostics.py',
                 'imported_linked_commit_edit_comparison.py',
                 'imported_linked_commit_copy_recheck.py', 'prepare_self_candidate.py')
        root = '/private/tmp/asg-owned'
        return dict(version=3, scope='imported-linked-dart-staging-launch',
            root=root + '/transport-abc123', device=1, inode=2, nonce='a' * 32,
            request_sha256='b' * 64, request_byte_length=1,
            assets=[dict(name=name, byte_length=1, sha256='c' * 64) for name in names],
            budget_ms=30000, workspace_root=root + '/workspace-parent-def456',
            workspace_device=1, workspace_inode=3,
            staging_root=root + '/workspace-parent-def456/stage-parent-' + 'a' * 32,
            staging_device=1, staging_inode=4)

    def run_entry(self, raw, *, platform='darwin', legacy=False, source_only=False):
        import contextlib
        import io
        import signal
        import fcntl
        import select
        source = bootstrap_entry_source('importedLinkedDartSourceOnlyStagingPreflight' if source_only else
                                       'importedLinkedDartWorkspaceBootstrapPreflight'
                                       if legacy else 'importedLinkedDartStagingBootstrapPreflight')
        calls, output, errors = [], io.StringIO(), io.StringIO()
        def forbidden(name):
            def call(*args, **kwargs):
                calls.append(name)
                raise AssertionError('No native admission in supplied-data test')
            return call
        with contextlib.ExitStack() as stack:
            stack.enter_context(patch.object(sys, 'platform', platform))
            stack.enter_context(patch.object(sys, 'argv', ['<fixed-app-preflight>', raw]))
            stack.enter_context(patch.object(sys, 'stdout', output))
            stack.enter_context(patch.object(sys, 'stderr', errors))
            stack.enter_context(patch.object(signal, 'signal'))
            for name in ('fstat', 'stat', 'open', 'scandir', 'getpid', 'getpgrp', 'umask'):
                stack.enter_context(patch.object(os, name, side_effect=forbidden(name)))
            with self.assertRaises(SystemExit) as exited:
                exec(compile(source, '<fixed-app-preflight>', 'exec'), {'__name__':'__fixture__'})
        self.assertEqual(exited.exception.code, 2)
        self.assertEqual(output.getvalue(), '')
        self.assertTrue(errors.getvalue())
        return calls

    def test_source_only_context_requires_its_exact_fixed_preflight(self):
        source = self.context()
        source.update(version=4, scope='imported-linked-dart-source-only-staging-launch')
        self.assertEqual(self.run_entry(reader.canonical(source), source_only=True), ['getpid'])
        self.assertEqual(self.run_entry(reader.canonical(source)), [])
        self.assertEqual(self.run_entry(reader.canonical(self.context()), source_only=True), [])
        for change in (dict(version=3), dict(scope='imported-linked-dart-staging-launch'),
                       dict(staging_inode=3), dict(staging_device=2)):
            changed = dict(source); changed.update(change)
            self.assertEqual(self.run_entry(reader.canonical(changed), source_only=True), [])

    def test_valid_staging_context_reaches_only_guarded_process_check(self):
        source = bootstrap_entry_source('importedLinkedDartStagingBootstrapPreflight')
        self.assertLessEqual(len(source.encode('utf-8')), 8192)
        self.assertEqual(self.run_entry(reader.canonical(self.context())), ['getpid'])

    def test_staging_context_rejects_malformed_labels_before_any_native_observation(self):
        data = self.context()
        variants = [dict(version=True), dict(version=3.0), dict(version=2),
            dict(scope='imported-linked-dart-workspace-launch'), dict(staging_inode=True),
            dict(staging_inode=0), dict(staging_inode=2), dict(staging_inode=3),
            dict(staging_device=2), dict(nonce='0' * 32), dict(budget_ms=True),
            dict(budget_ms=30001), dict(request_byte_length=65537),
            dict(staging_root=data['workspace_root'] + '/stage-parent-' + 'd' * 32),
            dict(staging_root='/private/tmp/foreign/stage-parent-' + 'a' * 32),
            dict(root='/private/tmp/asg-owned/other-abc123'),
            dict(workspace_root='/private/tmp/asg-owned/other-def456'),
            dict(staging_root=data['staging_root'] + '/..'),
            dict(assets=data['assets'][::-1]),
            dict(assets=[{**data['assets'][0], 'byte_length':True}, *data['assets'][1:]])]
        raw = reader.canonical(data)
        for changed in variants:
            with self.subTest(changed=changed):
                self.assertEqual(self.run_entry(reader.canonical({**data, **changed})), [])
        for malformed in (raw + '\n', raw.replace('"version":3', '"version":3,"version":3', 1),
                          reader.canonical({**data, 'extra':False}), '[]', 'null'):
            with self.subTest(raw=malformed):
                self.assertEqual(self.run_entry(malformed), [])

    def test_staging_and_legacy_contexts_cannot_cross_purposes_or_platforms(self):
        data = self.context()
        legacy = {key:value for key,value in data.items() if not key.startswith('staging_')}
        legacy.update(version=2, scope='imported-linked-dart-workspace-launch')
        raw, previous = reader.canonical(data), reader.canonical(legacy)
        self.assertEqual(self.run_entry(raw, legacy=True), [])
        self.assertEqual(self.run_entry(previous), [])
        self.assertEqual(self.run_entry(previous, legacy=True), ['getpid'])
        for platform in ('linux', 'win32'):
            with self.subTest(platform=platform):
                self.assertEqual(self.run_entry(raw, platform=platform), [])


@unittest.skipUnless(sys.platform == 'darwin', 'Actual owned three-parent Mac preflight')
class NativeStagingBootstrapPreflightTests(unittest.TestCase):
    """Fixed app program with owned fixture FDs, not production grant evidence."""
    def run_owned(self, *, foreign=False, alias=False, invalid_utf8=False, wrong_hash=False,
                  prepare=False, request_body=None, real_helpers=False, release_mode="valid",
                  analyzer_inputs=False, source_only=False):
        import select
        import signal
        import time
        import tempfile
        if analyzer_inputs or source_only: prepare=True
        source = bootstrap_entry_source('importedLinkedDartSourceOnlyDiagnostics' if source_only else
                                        'importedLinkedDartStagingAnalyzerInputs' if analyzer_inputs
                                        else 'importedLinkedDartStagingWorkspacePrepare' if prepare
                                        else 'importedLinkedDartStagingBootstrapPreflight')
        with tempfile.TemporaryDirectory(prefix='asg404-native-stage-preflight-') as temporary:
            base = Path(temporary).resolve()
            transport, workspace = base/'transport-abc123', base/'workspace-parent-def456'
            transport.mkdir(mode=0o700); workspace.mkdir(mode=0o700)
            stage = workspace/('stage-parent-' + 'a'*32); stage.mkdir(mode=0o700)
            data = StagingBootstrapPreflightTests().context()
            if source_only: data.update(version=4, scope='imported-linked-dart-source-only-staging-launch')
            data.update(root=str(transport), workspace_root=str(workspace), staging_root=str(stage))
            request = request_body if request_body is not None else b'{"fixture":"captured data only"}'
            (transport/'request.json').write_bytes(request); (transport/'request.json').chmod(0o400)
            data.update(request_sha256=hashlib.sha256(request).hexdigest(), request_byte_length=len(request))
            for row in data['assets']:
                body = ((Path(__file__).parent / row['name']).read_bytes() if real_helpers
                        else b'raise RuntimeError("captured data must never execute")\n')
                if invalid_utf8 and row is data['assets'][0]: body = b'\xff'
                (transport/row['name']).write_bytes(body); (transport/row['name']).chmod(0o400)
                row.update(byte_length=len(body), sha256=hashlib.sha256(body).hexdigest())
            if wrong_hash: data['assets'][0]['sha256'] = '0' * 64
            if foreign: (stage/'foreign').write_bytes(b'preserve owned canary')
            before = {str(p):p.read_bytes() for p in base.rglob('*') if p.is_file()}
            descriptors=set(); child=None; waited=False
            def own(fd): descriptors.add(fd); return fd
            def close(fd):
                if fd in descriptors: os.close(fd); descriptors.remove(fd)
            try:
                roots=[own(os.open(path,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)) for path in (transport,workspace,stage)]
                self.assertTrue(all(fd not in (0,1,2,90,91,92) for fd in roots))
                full=lambda info:reader.signature(info)+(info.st_uid,info.st_gid)
                stamps=[full(os.fstat(fd)) for fd in roots]
                for prefix,fd in zip(('', 'workspace_', 'staging_'),roots):
                    info=os.fstat(fd); data[prefix+'device']=info.st_dev; data[prefix+'inode']=info.st_ino
                raw=reader.canonical(data)
                stdout=tuple(own(fd) for fd in os.pipe()); stderr=tuple(own(fd) for fd in os.pipe())
                stdin=tuple(own(fd) for fd in os.pipe()) if prepare else None
                null=stdin[0] if stdin is not None else own(os.open('/dev/null',os.O_RDONLY))
                released=False
                pairs=[(null,0),(stdout[1],1),(stderr[1],2),(roots[0],90),(roots[1],91),(roots[1] if alias else roots[2],92)]
                self.assertTrue(all(fd not in (0,1,2,90,91,92) for fd,_ in pairs))
                actions=[(os.POSIX_SPAWN_DUP2,fd,target) for fd,target in pairs]
                actions += [(os.POSIX_SPAWN_CLOSE,fd) for fd in sorted({fd for fd,_ in pairs})]
                child=os.posix_spawn(sys.executable,[sys.executable,'-I','-S','-B','-c',source,raw],
                    {'PATH':'/usr/bin:/bin','PYTHONDONTWRITEBYTECODE':'1'},file_actions=actions,setpgroup=0)
                close(stdout[1]);close(stderr[1]);close(null)
                output={stdout[0]:bytearray(),stderr[0]:bytearray()}; reading=set(output); status=None
                deadline=time.monotonic()+7
                while reading or not waited:
                    self.assertLess(time.monotonic(),deadline,'Owned fixed preflight exceeded deadline')
                    for fd in select.select(list(reading),[],[],0.02)[0]:
                        block=os.read(fd,4097)
                        if block:
                            output[fd].extend(block);self.assertLessEqual(len(output[fd]),4096)
                            if prepare and fd==stdout[0] and b'\n' in output[fd] and not released:
                                initial=json.loads(output[fd].split(b'\n',1)[0])
                                self.assertEqual(initial['pid'],child)
                                packet=dict(version=1,scope='asg-linked-staging-parent-release',pid=child,
                                    nonce=data['nonce'],context_sha256=hashlib.sha256(raw.encode()).hexdigest(),
                                    action='source-only-diagnostics-and-retire' if source_only else 'stage-analyzer-inputs-and-retire' if analyzer_inputs else 'stage-and-retire')
                                if release_mode=='wrong_nonce':packet['nonce']='b'*32
                                if release_mode=='wrong_action':packet['action']='stage-and-retire' if analyzer_inputs else 'stage-analyzer-inputs-and-retire'
                                if release_mode!='eof':
                                    encoded=(reader.canonical(packet)+'\n').encode()
                                    self.assertEqual(os.write(stdin[1],encoded),len(encoded))
                                close(stdin[1]);released=True
                        else:reading.remove(fd);close(fd)
                    if not waited:
                        found,status=os.waitpid(child,os.WNOHANG)
                        if found: waited=True
                after=[full(os.fstat(fd)) for fd in roots]
                self.assertEqual(after[:2],stamps[:2])
                if prepare:
                    self.assertEqual(tuple(after[2][i] for i in (0,1,2,7,8)),
                                     tuple(stamps[2][i] for i in (0,1,2,7,8)))
                    self.assertEqual(list(stage.iterdir()),[] if not foreign else [stage/'foreign'])
                else:self.assertEqual(after,stamps)
                self.assertEqual({str(p):p.read_bytes() for p in base.rglob('*') if p.is_file()},before)
                return os.waitstatus_to_exitcode(status),bytes(output[stdout[0]]),bytes(output[stderr[0]]),data,child,stamps
            finally:
                if child is not None and not waited:
                    try:os.kill(child,signal.SIGKILL)
                    except ProcessLookupError:pass
                    os.waitpid(child,0)
                for fd in tuple(descriptors):close(fd)

    def test_source_only_release_refuses_wrong_action_nonce_and_eof_before_helpers(self):
        for release in ('wrong_action', 'wrong_nonce', 'eof'):
            with self.subTest(release=release):
                code, output, errors, _, _, _ = self.run_owned(source_only=True, release_mode=release)
                self.assertEqual(code, 2)
                self.assertTrue(errors)
                self.assertEqual(len(output.splitlines()), 1)
                self.assertEqual(json.loads(output)['scope'], 'asg-linked-staging-parent-preflight')

    def test_actual_native_three_parent_capture_is_data_only_and_preserves_parent_handles(self):
        code,output,errors,data,child,stamps=self.run_owned()
        self.assertEqual((code,errors),(0,b''))
        frame=json.loads(output,object_pairs_hook=reader.unique)
        self.assertEqual(frame,dict(version=1,scope='asg-linked-staging-parent-preflight',pid=child,
            nonce=data['nonce'],context_sha256=hashlib.sha256(reader.canonical(data).encode()).hexdigest(),
            request_sha256=data['request_sha256'],transport=list(stamps[0]),workspace=list(stamps[1]),
            staging=list(stamps[2]),captured_files=5))

    def test_actual_native_alias_and_foreign_stage_refuse_without_mutation(self):
        for change in (dict(alias=True),dict(foreign=True),dict(invalid_utf8=True),dict(wrong_hash=True)):
            with self.subTest(change=change):
                code,output,errors,_,_,_=self.run_owned(**change)
                self.assertEqual((code,output),(2,b''));self.assertTrue(errors)
    def test_actual_fixed_staging_release_refusal_never_executes_captured_helpers(self):
        for release in ('wrong_nonce','eof'):
            with self.subTest(release=release):
                code,output,errors,_,_,_=self.run_owned(prepare=True,release_mode=release)
                self.assertEqual(code,2);self.assertTrue(errors)
                self.assertEqual(len(output.splitlines()),1)
                self.assertEqual(json.loads(output)['scope'],'asg-linked-staging-parent-preflight')

    def test_actual_fixed_staging_child_prepares_and_retires_owned_support_layout(self):
        fixture=JobWorkspaceTests();fixture.setUp()
        try:
            owner,job,_,_=fixture.support_workspace(nested=True)
            raw=job.raw;owner.finish_cleanup()
            before={str(p):p.read_bytes() for p in fixture.fixture.f.base.rglob('*') if p.is_file()}
            code,output,errors,data,child,_=self.run_owned(prepare=True,request_body=raw.encode(),real_helpers=True)
            self.assertEqual((code,errors),(0,b''))
            frames=output.splitlines();self.assertEqual(len(frames),2)
            result=json.loads(frames[1])
            self.assertEqual(result,dict(version=1,scope='asg-linked-staging-parent-result',pid=child,
                nonce=data['nonce'],context_sha256=hashlib.sha256(reader.canonical(data).encode()).hexdigest(),
                request_sha256=data['request_sha256'],staged=True,retired=True,
                source_files=2,source_bytes=sum(map(len,job._sources.values()))))
            self.assertEqual({str(p):p.read_bytes() for p in fixture.fixture.f.base.rglob('*') if p.is_file()},before)
        finally:fixture.doCleanups()

    def test_actual_fixed_analyzer_input_purpose_refuses_empty_work_release(self):
        code,output,errors,_,_,_=self.run_owned(analyzer_inputs=True,release_mode='wrong_action')
        self.assertEqual(code,2);self.assertTrue(errors)
        self.assertEqual(len(output.splitlines()),1)
        self.assertEqual(json.loads(output)['scope'],'asg-linked-staging-parent-preflight')

    def test_actual_fixed_analyzer_input_child_prepares_and_retires_without_execution(self):
        fixture=JobWorkspaceTests();fixture.setUp()
        try:
            owner,job,_,_=fixture.support_workspace(nested=True)
            raw=job.raw;owner.finish_cleanup()
            before={str(p):p.read_bytes() for p in fixture.fixture.f.base.rglob('*') if p.is_file()}
            code,output,errors,data,child,_=self.run_owned(analyzer_inputs=True,request_body=raw.encode(),real_helpers=True)
            self.assertEqual((code,errors),(0,b''))
            frames=output.splitlines();self.assertEqual(len(frames),2)
            self.assertEqual(json.loads(frames[1]),dict(version=1,
                scope='asg-linked-staging-analyzer-input-result',pid=child,nonce=data['nonce'],
                context_sha256=hashlib.sha256(reader.canonical(data).encode()).hexdigest(),
                request_sha256=data['request_sha256'],staged=True,retired=True,
                source_files=2,source_bytes=sum(map(len,job._sources.values())),
                analyzer_inputs=True,work_files=2))
            self.assertEqual({str(p):p.read_bytes() for p in fixture.fixture.f.base.rglob('*') if p.is_file()},before)
        finally:fixture.doCleanups()


@unittest.skipUnless(sys.platform == 'darwin' and sys.version_info[:2] == (3,12)
                     and Path('/usr/bin/sandbox-exec').is_file()
                     and Path('/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python').is_file(),
                     'Exact generated policy kernel control requires existing Mac tools/Python3.12')
class GeneratedPolicyKernelTests(unittest.TestCase):
    """Fixed inert canaries only; neither SDK nor project code is executed."""
    native_popen = subprocess.Popen
    setUp = JobWorkspaceTests.setUp
    make_sdk = JobWorkspaceTests.make_sdk
    owner = JobWorkspaceTests.owner
    acquire = JobWorkspaceTests.acquire
    preparation = JobWorkspaceTests.preparation
    support_preparation = JobWorkspaceTests.support_preparation
    support_workspace = JobWorkspaceTests.support_workspace
    tools = ('/usr/bin/sandbox-exec',
             '/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python')
    programs = {
        'startup': "print('asg-policy-startup')",
        'read': "import os,sys,json,hashlib\nfor path in json.loads(sys.argv[1]):\n fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)\n try:body=os.read(fd,4097)\n finally:os.close(fd)\n if len(body)>4096:raise ValueError('control read limit')\n print(hashlib.sha256(body).hexdigest())",
        'write': "import os,sys,json\npath=json.loads(sys.argv[1])[0]\ntry:\n fd=os.open(path,os.O_WRONLY|os.O_TRUNC|os.O_NOFOLLOW)\n try:os.write(fd,b'owned-control-write')\n finally:os.close(fd)\nexcept OSError as error:print(json.dumps(dict(result='denied',errno=error.errno,uid=os.geteuid())))\nelse:print(json.dumps(dict(result='allowed',uid=os.geteuid())))",
        'exec_read': 'import os,sys\nimage=\'/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python\'\nos.execv(image,[image,\'-I\',\'-S\',\'-B\',\'-c\',"import os,sys,json,hashlib\\nif os.getpid()!=int(sys.argv[2]):raise ValueError(\'original process identity changed\')\\npath=json.loads(sys.argv[1])[0]\\ntry:\\n fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)\\n try:body=os.read(fd,4097)\\n finally:os.close(fd)\\nexcept OSError as error:print(json.dumps(dict(result=\'denied\',errno=error.errno,pid_retained=True)))\\nelse:\\n if len(body)>4096:raise ValueError(\'owned read limit\')\\n print(json.dumps(dict(result=\'allowed\',sha256=hashlib.sha256(body).hexdigest(),pid_retained=True)))",sys.argv[1],str(os.getpid())])',
        'connect': "import socket,sys,json\nport=json.loads(sys.argv[1])['port']\nconnection=None\ntry:\n connection=socket.socket(socket.AF_INET,socket.SOCK_STREAM)\n connection.settimeout(.5)\n connection.connect(('127.0.0.1',port))\n connection.sendall(b'asg-owned-policy-control')\nexcept OSError as error:print(json.dumps(dict(result='denied',errno=error.errno)))\nelse:print(json.dumps(dict(result='allowed')))\nfinally:\n if connection is not None:connection.close()",
        'fork': "import os,json\ntry:child=os.fork()\nexcept OSError as error:print(json.dumps(dict(result='denied',errno=error.errno)))\nelse:\n if child==0:os._exit(0)\n waited,status=os.waitpid(child,0)\n if waited!=child or status!=0:raise ValueError('owned child did not join')\n print(json.dumps(dict(result='allowed',joined=True)))",
    }

    # Only these existing fixed inert programs can cross the same-image exec.
    for _kind in ('write','fork','connect'):
        _probe=("import os,sys\nif os.getpid()!=int(sys.argv[2]):"
                "raise ValueError('original process identity changed')\n"+programs[_kind])
        programs['exec_'+_kind]=("import os,sys\nimage="+repr(tools[1])+
            "\nos.execv(image,[image,'-I','-S','-B','-c',"+repr(_probe)+
            ",sys.argv[1],str(os.getpid())])")
    del _kind,_probe

    def tearDown(self):
        if not getattr(self,'_kernel_uncertain',False):
            JobWorkspaceTests.tearDown(self)

    def preserve_unknown(self, owner):
        # This fixture owns one TemporaryDirectory. Unknown process/pipe
        # settlement must not let its normal unittest finalizer remove inputs.
        self._kernel_uncertain = owner.uncertain = True
        self.expected_uncertain.add(id(owner))
        temporary = self.fixture.f.temp
        temporary._finalizer.detach()
        self.fixture.f._cleanups = [item for item in self.fixture.f._cleanups
            if getattr(item[0],'__self__',None) is not temporary]

    def run_fixed(self, owner, policy, kind, paths=(), *, confined=True, port=None):
        import select
        self.assertIn(kind,self.programs)
        self.assertTrue(all(Path(path).resolve().is_relative_to(self.fixture.f.base) for path in paths))
        if kind in ('connect','exec_connect'):
            self.assertFalse(paths)
            self.assertTrue(type(port) is int and 1024<=port<=65535)
            data=json.dumps(dict(port=port),separators=(',',':'))
        else:
            self.assertIsNone(port)
            data=json.dumps(list(map(str,paths)),separators=(',',':'))
        self.assertLessEqual(len(data.encode()),2048)
        deadline=min(owner.deadline,time.monotonic()+3)
        if time.monotonic()>=deadline:raise reader.Refusal('deadline')
        argv=([self.tools[0],'-f',str(policy)] if confined else [])+[
            self.tools[1],'-I','-S','-B','-c',self.programs[kind],data]
        process=None;streams=[];buffers={};uncertain=False;entered=False;completed=False
        try:
            owner.check()
            # The fixture's no-child trap remains active everywhere except
            # this closed set of fixed inert programs and owned path data.
            with patch.object(subprocess,'Popen',self.native_popen):
                entered=True
                process=subprocess.Popen(argv,stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                    env={'PATH':'/usr/bin:/bin','PYTHONDONTWRITEBYTECODE':'1'},
                    start_new_session=True)
                streams=[process.stdout,process.stderr]
            for stream in streams:
                os.set_blocking(stream.fileno(),False)
                buffers[stream.fileno()]=bytearray()
            reading={stream.fileno() for stream in streams}
            while reading or process.poll() is None:
                owner.check()
                if time.monotonic()>=deadline:
                    uncertain=bool(reading)
                    raise AssertionError('Fixed inert control deadline exceeded')
                for fd in select.select(list(reading),[],[],max(0,min(.02,deadline-time.monotonic())))[0]:
                    total=sum(map(len,buffers.values()))
                    block=os.read(fd,min(1024,4097-total))
                    if not block:reading.remove(fd)
                    else:
                        buffers[fd].extend(block)
                        if sum(map(len,buffers.values()))>4096:
                            uncertain=True
                            raise AssertionError('Fixed inert control output limit exceeded')
            status=process.wait(timeout=max(.01,deadline-time.monotonic()))
            owner.check()
            completed=True
            return status,bytes(buffers[streams[0].fileno()]),bytes(buffers[streams[1].fileno()])
        finally:
            if entered and not completed:uncertain=True
            if process is not None:
                try:running=process.poll() is None
                except BaseException:running=False;uncertain=True
                if running:
                    try:process.kill() # Only this unreaped original Popen child.
                    except BaseException:uncertain=True
                try:process.wait(timeout=1)
                except BaseException:uncertain=True
            for stream in streams:
                try:stream.close()
                except BaseException:uncertain=True
            if uncertain:
                self.preserve_unknown(owner)
                raise AssertionError('Uncertain inert control preserved fixture: '+str(self.fixture.f.base))

    def run_workspace_control(self, action):
        owner,job,parent,_=self.support_workspace(nested=True)
        before={str(p):p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()}
        stamps=tuple(reader.signature(os.stat(path)) for path in self.tools)
        job.prepare(analyzer_inputs=True)
        policy=Path(job.work_path)/'policy.sb';policy_bytes=policy.read_bytes()
        try:
            action(owner,job,policy)
            self.assertEqual(policy.read_bytes(),policy_bytes)
            self.assertEqual(tuple(reader.signature(os.stat(path)) for path in self.tools),stamps)
            job.fence()
        finally:
            job.cleanup()
        self.assertFalse(owner.fds or owner.scans)
        self.assertEqual([p.name for p in parent.iterdir()],['transport'])
        self.assertEqual({str(p):p.read_bytes() for p in self.fixture.f.base.rglob('*') if p.is_file()},before)

    def assert_control(self, result):
        code,output,error=result
        self.assertEqual(code,0,error.decode('utf-8','replace'))
        self.assertEqual(error,b'')
        return output

    def test_exact_generated_policy_starts_fixed_inert_python(self):
        self.run_workspace_control(lambda owner,job,policy:self.assertEqual(
            self.assert_control(self.run_fixed(owner,policy,'startup')),b'asg-policy-startup\n'))

    def test_exact_generated_policy_reads_owned_source_and_sdk_data(self):
        def control(owner,job,policy):
            paths=[Path(job.source_path),Path(job.clone.root)/'version']
            expected=''.join(hashlib.sha256(path.read_bytes()).hexdigest()+'\n' for path in paths).encode()
            self.assertEqual(self.assert_control(self.run_fixed(owner,policy,'read',paths)),expected)
        self.run_workspace_control(control)

    def test_exact_generated_policy_denies_readable_owned_external_canary(self):
        canary=self.fixture.f.base/'owned-readable-control'
        canary.write_bytes(b'owned external read control');canary.chmod(0o600)
        def control(owner,job,policy):
            expected=hashlib.sha256(canary.read_bytes()).hexdigest().encode()+b'\n'
            self.assertEqual(self.assert_control(self.run_fixed(owner,policy,'read',[canary],confined=False)),expected)
            code,output,error=self.run_fixed(owner,policy,'read',[canary])
            self.assertEqual(code,1)
            self.assertEqual(output,b'')
            self.assertIn(b'PermissionError',error)
            self.assertEqual(canary.read_bytes(),b'owned external read control')
        self.run_workspace_control(control)

    def test_exact_generated_policy_denies_writable_owned_external_canary(self):
        canary=self.fixture.f.base/'owned-writable-control'
        canary.write_bytes(b'initial owned canary');canary.chmod(0o600)
        def control(owner,job,policy):
            baseline=json.loads(self.assert_control(self.run_fixed(owner,policy,'write',[canary],confined=False)))
            self.assertEqual(baseline,dict(result='allowed',uid=os.geteuid()))
            self.assertEqual(canary.read_bytes(),b'owned-control-write')
            canary.write_bytes(b'initial owned canary')
            denied=json.loads(self.assert_control(self.run_fixed(owner,policy,'write',[canary])))
            self.assertEqual(denied['result'],'denied')
            self.assertEqual(denied['uid'],os.geteuid())
            self.assertIn(denied['errno'],(1,13))
            self.assertEqual(canary.read_bytes(),b'initial owned canary')
        self.run_workspace_control(control)

    def test_exact_generated_policy_denies_fork_after_joined_inert_baseline(self):
        def control(owner,job,policy):
            baseline=json.loads(self.assert_control(self.run_fixed(owner,policy,'fork',confined=False)))
            self.assertEqual(baseline,dict(result='allowed',joined=True))
            denied=json.loads(self.assert_control(self.run_fixed(owner,policy,'fork')))
            self.assertEqual(denied['result'],'denied')
            self.assertIn(denied['errno'],(1,13))
        self.run_workspace_control(control)

    def test_exact_generated_policy_write_denial_survives_same_image_exec(self):
        canary=self.fixture.f.base/'owned-exec-writable-control'
        body=b'initial owned exec canary'
        canary.write_bytes(body);canary.chmod(0o600)
        def control(owner,job,policy):
            baseline=json.loads(self.assert_control(self.run_fixed(
                owner,policy,'exec_write',[canary],confined=False)))
            self.assertEqual(baseline,dict(result='allowed',uid=os.geteuid()))
            self.assertEqual(canary.read_bytes(),b'owned-control-write')
            canary.write_bytes(body)
            denied=json.loads(self.assert_control(self.run_fixed(
                owner,policy,'exec_write',[canary])))
            self.assertEqual(denied['result'],'denied')
            self.assertIn(denied['errno'],(1,13))
            self.assertEqual(denied['uid'],os.geteuid())
            self.assertEqual(canary.read_bytes(),body)
        self.run_workspace_control(control)

    def test_exact_generated_policy_fork_denial_survives_same_image_exec(self):
        def control(owner,job,policy):
            baseline=json.loads(self.assert_control(self.run_fixed(
                owner,policy,'exec_fork',confined=False)))
            self.assertEqual(baseline,dict(result='allowed',joined=True))
            denied=json.loads(self.assert_control(self.run_fixed(owner,policy,'exec_fork')))
            self.assertEqual(denied['result'],'denied')
            self.assertIn(denied['errno'],(1,13))
        self.run_workspace_control(control)

    def test_exact_generated_policy_read_denial_survives_same_image_exec(self):
        canary=self.fixture.f.base/'owned-exec-readable-control'
        body=b'owned same-image exec read control'
        canary.write_bytes(body);canary.chmod(0o600)
        def control(owner,job,policy):
            baseline=json.loads(self.assert_control(self.run_fixed(
                owner,policy,'exec_read',[canary],confined=False)))
            self.assertEqual(baseline,dict(result='allowed',
                sha256=hashlib.sha256(body).hexdigest(),pid_retained=True))
            denied=json.loads(self.assert_control(self.run_fixed(
                owner,policy,'exec_read',[canary])))
            self.assertEqual(denied['result'],'denied')
            self.assertIs(denied['pid_retained'],True)
            self.assertIn(denied['errno'],(1,13))
            self.assertEqual(canary.read_bytes(),body)
        self.run_workspace_control(control)

    def test_exact_generated_policy_denies_owned_loopback_after_positive_control(self):
        self.loopback_control('connect')

    def test_exact_generated_policy_loopback_denial_survives_same_image_exec(self):
        self.loopback_control('exec_connect')

    def loopback_control(self, kind):
        import socket
        def control(owner,job,policy):
            def remaining(limit=.5):
                owner.check()
                budget=min(limit,owner.deadline-time.monotonic())
                if budget<=0:raise reader.Refusal('deadline')
                return budget
            with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as listener:
                listener.bind(('127.0.0.1',0));listener.listen(2);listener.settimeout(remaining())
                port=listener.getsockname()[1]
                baseline=json.loads(self.assert_control(self.run_fixed(
                    owner,policy,kind,port=port,confined=False)))
                self.assertEqual(baseline,dict(result='allowed'))
                listener.settimeout(remaining())
                connection,peer=listener.accept()
                with connection:
                    self.assertEqual(peer[0],'127.0.0.1')
                    body=bytearray()
                    while True:
                        connection.settimeout(remaining())
                        chunk=connection.recv(32-len(body))
                        if not chunk:break
                        body.extend(chunk)
                        self.assertLessEqual(len(body),24)
                    self.assertEqual(bytes(body),b'asg-owned-policy-control')
                denied=json.loads(self.assert_control(self.run_fixed(
                    owner,policy,kind,port=port)))
                self.assertEqual(denied['result'],'denied')
                self.assertIn(denied['errno'],(1,13))
                listener.settimeout(remaining(.05))
                with self.assertRaises(socket.timeout):
                    connection,_=listener.accept()
                    connection.close()
                owner.check()
        self.run_workspace_control(control)


class PolicyKernelHarnessTests(unittest.TestCase):
    """Portable injected failures; these never launch a process or verify policy."""
    def driver(self):
        return GeneratedPolicyKernelTests()

    def owner(self, *, expired=False, stopped=False):
        from types import SimpleNamespace
        def check():
            if stopped:raise reader.Refusal('stopped')
        return SimpleNamespace(deadline=-1 if expired else time.monotonic()+3,
                               check=check,uncertain=False)

    def test_expired_and_stopped_original_owner_never_launches(self):
        for reason in ('deadline','stopped'):
            driver=self.driver();owner=self.owner(expired=reason=='deadline',stopped=reason=='stopped')
            with self.subTest(reason=reason), patch.object(driver,'native_popen') as launch:
                with self.assertRaises(reader.Refusal) as error:
                    driver.run_fixed(owner,Path('/not-opened'),'startup')
                self.assertEqual(error.exception.reason,reason)
                launch.assert_not_called()
                self.assertFalse(owner.uncertain)

    def test_fixed_loopback_control_refuses_invalid_port_before_launch(self):
        from types import SimpleNamespace
        driver=self.driver();owner=self.owner()
        driver.fixture=SimpleNamespace(f=SimpleNamespace(base=Path('/owned-fixture-not-opened')))
        for kind in ('connect','exec_connect'):
            for port in (None,True,0,1023,65536,'8765'):
                with self.subTest(kind=kind,port=port), patch.object(driver,'native_popen') as launch:
                    with self.assertRaises(AssertionError):
                        driver.run_fixed(owner,Path('/not-opened'),kind,port=port)
                    launch.assert_not_called()
                    self.assertFalse(owner.uncertain)

    def test_constructor_outcome_unknown_requests_preservation(self):
        from types import SimpleNamespace
        driver=self.driver();owner=self.owner()
        driver.fixture=SimpleNamespace(f=SimpleNamespace(base=Path('/owned-fixture-not-opened')))
        def preserve(value):value.uncertain=True
        with patch.object(driver,'native_popen',side_effect=OSError('injected constructor outcome')) as launch, \
             patch.object(driver,'preserve_unknown',side_effect=preserve) as preserved:
            with self.assertRaisesRegex(AssertionError,'preserved fixture'):
                driver.run_fixed(owner,Path('/not-opened'),'startup')
            launch.assert_called_once();preserved.assert_called_once_with(owner)
            self.assertTrue(owner.uncertain)

    def test_overflow_is_bounded_reaps_original_and_preserves(self):
        from types import SimpleNamespace
        from unittest.mock import Mock
        driver=self.driver();owner=self.owner()
        driver.fixture=SimpleNamespace(f=SimpleNamespace(base=Path('/owned-fixture-not-opened')))
        streams=[]
        for count in (2049,2048):
            read,write=os.pipe()
            try:self.assertEqual(os.write(write,b'x'*count),count)
            finally:os.close(write)
            streams.append(os.fdopen(read,'rb',buffering=0))
        process=SimpleNamespace(stdout=streams[0],stderr=streams[1],poll=Mock(return_value=0),
                                wait=Mock(return_value=0),kill=Mock())
        def preserve(value):value.uncertain=True
        try:
            with patch.object(driver,'native_popen',return_value=process) as launch, \
                 patch.object(driver,'preserve_unknown',side_effect=preserve) as preserved:
                with self.assertRaisesRegex(AssertionError,'preserved fixture'):
                    driver.run_fixed(owner,Path('/not-opened'),'startup')
                launch.assert_called_once();preserved.assert_called_once_with(owner)
                process.kill.assert_not_called();process.wait.assert_called_once()
                self.assertTrue(all(stream.closed for stream in streams))
                self.assertTrue(owner.uncertain)
        finally:
            for stream in streams:
                if not stream.closed:stream.close() # Original mock-only pipe lifetimes.

    def test_unknown_fixture_detaches_only_its_owned_temporary_cleanup(self):
        from types import SimpleNamespace
        import tempfile
        temporary=tempfile.TemporaryDirectory(prefix='asg-policy-preserve-unit-')
        self.addCleanup(temporary.cleanup) # No process exists in this injected control.
        marker=Path(temporary.name)/'preserve';marker.write_bytes(b'owned marker')
        driver=self.driver();owner=self.owner();driver.expected_uncertain=set()
        other=lambda:None
        fixture=SimpleNamespace(temp=temporary,base=Path(temporary.name),
                                _cleanups=[(temporary.cleanup,(),{}),(other,(),{})])
        driver.fixture=SimpleNamespace(f=fixture)
        driver.preserve_unknown(owner)
        self.assertTrue(owner.uncertain and driver._kernel_uncertain)
        self.assertIn(id(owner),driver.expected_uncertain)
        self.assertFalse(temporary._finalizer.alive)
        self.assertEqual(fixture._cleanups,[(other,(),{})])
        self.assertEqual(marker.read_bytes(),b'owned marker')


@unittest.skipUnless(sys.platform == 'darwin' and os.environ.get('ASG_PUBLISHER_SDK'),
                     'Explicit existing Mac SDK required; no publisher acceptance from skip.')
class ActualSdkPublisherControls(unittest.TestCase):
    """Publisher observations only; never SDK execution or an admission grant."""

    def test_both_aot_components_require_exact_publisher_and_untampered_bytes(self):
        import tempfile
        root = Path(os.environ['ASG_PUBLISHER_SDK'])
        self.assertTrue(root.is_absolute())
        for relative, identifier in (
                ('bin/dartaotruntime', 'dartaotruntime'),
                ('bin/snapshots/analysis_server_aot.dart.snapshot',
                 'analysis_server_aot.dart')):
            with self.subTest(component=relative):
                source = root / relative
                current = Path(source.anchor)
                for part in source.parts[1:]:
                    current = current / part
                    self.assertFalse(current.is_symlink())
                before = source.stat()
                self.assertTrue(stat.S_ISREG(before.st_mode))
                self.assertEqual(before.st_nlink, 1)
                self.assertLessEqual(before.st_size, 64 * 1024 * 1024)
                def read_original():
                    fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                    try:
                        self.assertEqual(reader.signature(os.fstat(fd)),
                                         reader.signature(before))
                        chunks, remaining = [], before.st_size
                        while remaining:
                            block = os.read(fd, min(65536, remaining))
                            self.assertTrue(block)
                            chunks.append(block)
                            remaining -= len(block)
                        self.assertEqual(reader.signature(os.fstat(fd)),
                                         reader.signature(before))
                        return b''.join(chunks)
                    finally:
                        os.close(fd)

                original = read_original()
                requirement = ('=anchor apple generic and certificate leaf[subject.OU] '
                               '= "S8QB4VV633" and identifier "' + identifier + '"')
                with tempfile.TemporaryDirectory(prefix='asg-publisher-control-') as tmp:
                    copied = Path(tmp) / source.name
                    copied.write_bytes(original)

                    def verify(expected, rule=requirement):
                        # A fresh fixed verifier every time: no cached static-code
                        # object, inherited-FD fallback or signature text parsing.
                        result = subprocess.run(
                            ['/usr/bin/codesign', '--verify', '--strict', '-R',
                             rule, str(copied)], capture_output=True, timeout=15,
                            check=False, env={'PATH': '/usr/bin:/bin', 'LANG': 'C'})
                        self.assertEqual(result.returncode == 0, expected)

                    verify(True)
                    verify(False, requirement.replace('S8QB4VV633', 'INVALIDTEAM'))
                    verify(False, requirement.replace(identifier, 'invalid.identifier'))
                    with copied.open('r+b') as stream:
                        stream.seek(4096)
                        byte = stream.read(1)
                        self.assertEqual(len(byte), 1)
                        stream.seek(4096)
                        stream.write(bytes([byte[0] ^ 1]))
                    verify(False)
                self.assertFalse(Path(tmp).exists())
                self.assertEqual(reader.signature(source.stat()), reader.signature(before))
                self.assertEqual(read_original(), original)


if __name__ == '__main__':
    unittest.main()
