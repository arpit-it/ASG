# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Closed joint edit protocol; owned native materialization needs explicit assignment."""
import hashlib
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import imported_joint_commit_edit as joint
import imported_linked_commit_edit as legacy
import imported_linked_commit_copy_recheck as legacy_reader
import test_imported_linked_commit_edit as legacy_fixture


def pure_data():
    before=b'// before\n';after='// approved replacement\n'
    d=dict(version=1,scope='imported-joint-commit-edit-request',edit_profile=joint.PROFILE,
      root='/source',metadata_root='/common/worktrees/owned',common_root='/common',python='/trusted/python',
      original_destination='/original',original_run='asg-self-candidate-1234abcd',source_copy='/original/asg-self-candidate-1234abcd/source-'+ 'a'*40,
      destination='/proposed',attempt_id='d'*32,commit='a'*40,tree='b'*40,manifest_sha256='c'*64,manifest_files=1,manifest_directories=2,
      original_bytes=len(before),expected_proposed_bytes=len(after.encode()),copy_attempt_id='e'*32,recheck_id='f'*32,
      expected_source_fingerprint='1'*64,path='lib/main.dart',before_mode='100644',before_git_blob=hashlib.sha1(b'blob '+str(len(before)).encode()+b'\0'+before).hexdigest(),
      before_sha256=hashlib.sha256(before).hexdigest(),before_byte_length=len(before),replacement=after,after_sha256=hashlib.sha256(after.encode()).hexdigest(),after_byte_length=len(after.encode()),
      source_verified=False,original_mutation_authorized=False,execution_authorized=False)
    for key in ('copy_history_sha256','copy_request_sha256','copy_receipt_sha256','recheck_observation_sha256','source_request_sha256','source_record_sha256',
                'joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256'):d[key]='2'*64
    d['recheck_request_sha256']=hashlib.sha256(joint.canonical(joint.read_request(d,joint.Reader)).encode()).hexdigest()
    return {k:d[k] for k in joint.KEYS}


class ProtocolTests(unittest.TestCase):
    def test_full_joint_facade_and_reconstructible_read_digest(self):
        d=pure_data();raw=joint.canonical(d);self.assertEqual(joint.request(raw,joint.Reader),d)
        for key in ('recheck_request_sha256','document_context_sha256','joint_plan_sha256','source_record_sha256'):
            with self.subTest(key=key):
                bad={**d,key:'0'*64}
                with self.assertRaises(ValueError):joint.request(joint.canonical(bad),joint.Reader)
        with self.assertRaises(ValueError):joint.request(joint.canonical({**d,'edit_profile':legacy.PROFILE}),joint.Reader)
        with self.assertRaises(ValueError):joint.request(joint.canonical({**d,'authority':True}),joint.Reader)
        with self.assertRaises(ValueError):joint.request(raw[:-1]+',"version":1}',joint.Reader)

    def test_complete_joint_digest_and_direct_joint_response_before_any_IO(self):
        d=pure_data();candidate=SimpleNamespace(_stop_requested=False,check_stop=lambda:None)
        value=joint.attempt_class(joint.Reader)(d,candidate)
        self.assertEqual(value.fds,{})
        self.assertEqual(value.digest,hashlib.sha256(joint.canonical(d).encode()).hexdigest())
        with patch.object(joint.Reader,'timestamp',return_value='fixed'):
            receipt=value.emit_edit_response('stopped','asg-self-candidate-1234abcd')
        self.assertEqual(receipt['edit_profile'],joint.PROFILE);self.assertEqual(receipt['request_sha256'],value.digest)
        self.assertEqual(receipt['document_context_sha256'],d['document_context_sha256'])
        self.assertIsNone(receipt['copy_path'])

    def test_default_facade_and_refused_response_remain_legacy_bytes(self):
        d=pure_data()
        for a,b in [('joint_context_sha256','context_sha256'),('joint_plan_sha256','plan_sha256'),('joint_proposal_sha256','proposal_sha256'),('joint_history_sha256','proposal_history_sha256')]:d[b]=d[a]
        candidate=SimpleNamespace(_stop_requested=False,check_stop=lambda:None)
        value=legacy.attempt_class(legacy_reader)(d,candidate)
        self.assertEqual(legacy.canonical(value.original_read_request(d)),legacy.canonical(legacy.read_request(d,legacy_reader)))
        with patch.object(legacy_reader,'timestamp',return_value='fixed'):
            expected=legacy.response(d,value.digest,legacy_reader,reason='stopped',run='asg-self-candidate-1234abcd')
            actual=value.emit_edit_response(reason='stopped',run='asg-self-candidate-1234abcd')
        self.assertEqual(legacy.canonical(actual).encode(),legacy.canonical(expected).encode())

    def test_isolated_invalid_request_CLI_refuses_without_traceback(self):
        with tempfile.TemporaryDirectory(prefix='asg-joint-edit-protocol-') as temporary:
            p=Path(temporary)/'request.json';p.write_text('{"unknown":true}')
            result=subprocess.run([sys.executable,'-I','-S','-B',str(Path(joint.__file__).resolve()),str(p)],capture_output=True,env={},timeout=10)
            self.assertEqual(result.returncode,2);self.assertEqual(result.stdout,b'');self.assertNotIn(b'Traceback',result.stderr)


@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_REAL_JOINT_EDIT')=='1', 'Actual owned Mac joint edit requires assignment')
class ActualJointEditTests(unittest.TestCase):
    def setUp(self):
        self.fixture=legacy_fixture.owned_fixture.Tests()
        self.addCleanup(self.fixture.doCleanups)
        self.fixture.setUp()
        self.f=self.fixture;self.c=self.f.c
        for name in ('prepare','write_blob','read_git','git_storage_directories','selected_baseline','compare_candidate'):
            setattr(self.c,name,lambda *a,**k:(_ for _ in ()).throw(AssertionError('Forbidden legacy entry')))
        self.destination=self.f.base/'proposed';self.destination.mkdir();(self.destination/'prior').write_bytes(b'keep earlier output')
    def tearDown(self):
        self.f.tearDown()
    def data(self):
        d=legacy_fixture.EditTests.data(self)
        d['scope']='imported-joint-commit-edit-request';d['edit_profile']=joint.PROFILE
        for a,b in [('context_sha256','joint_context_sha256'),('plan_sha256','joint_plan_sha256'),('proposal_sha256','joint_proposal_sha256'),('proposal_history_sha256','joint_history_sha256')]:d[b]=d.pop(a)
        d['document_context_sha256']='c'*64
        d['recheck_request_sha256']=hashlib.sha256(joint.canonical(joint.read_request(d,joint.Reader)).encode()).hexdigest()
        return {k:d[k] for k in joint.KEYS}
    def test_joint_complete_proposed_output_and_full_request_marker(self):
        d=self.data();raw=joint.canonical(d)
        before={str(p.relative_to(self.f.base)):(p.read_bytes(),p.stat().st_mode) for base in (self.f.source,self.f.copy) for p in base.rglob('*') if p.is_file()}
        result=joint.prepare(raw,self.c,joint.Reader)
        self.assertEqual(result['status'],'prepared',result['reason']);self.assertEqual(result['request_sha256'],hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(result['document_context_sha256'],d['document_context_sha256'])
        ready=Path(result['copy_path']);self.assertEqual((ready/d['path']).read_bytes(),d['replacement'].encode())
        for p in self.f.copy.rglob('*'):
            target=ready/p.relative_to(self.f.copy)
            if p.is_dir():self.assertTrue(target.is_dir())
            else:
                # Isolated outputs intentionally keep only owner read/write and
                # the captured executable bit; original permission bytes stay
                # protected by the full before/after snapshot below.
                self.assertEqual(target.stat().st_mode&0o777,0o700 if p.stat().st_mode&0o100 else 0o600)
                if p.relative_to(self.f.copy).as_posix()!=d['path']:
                    self.assertEqual(target.read_bytes(),p.read_bytes())
        after={str(p.relative_to(self.f.base)):(p.read_bytes(),p.stat().st_mode) for base in (self.f.source,self.f.copy) for p in base.rglob('*') if p.is_file()}
        self.assertEqual(before,after);self.assertEqual((self.destination/'prior').read_bytes(),b'keep earlier output')

    def test_packaged_five_asset_CLI_with_actual_fresh_joint_read(self):
        d=self.data();worker=self.f.base/'joint-worker';worker.mkdir()
        assets=['imported_joint_commit_edit.py','imported_linked_commit_edit.py','imported_joint_commit_copy_recheck.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py']
        for name in assets:shutil.copyfile(Path(__file__).with_name(name),worker/name)
        def snapshot():
            return {str(p):(p.read_bytes(),p.stat().st_mode) if p.is_file() else ('directory',p.stat().st_mode)
                    for root in (self.f.source,self.f.common,self.f.copy) for p in [root,*root.rglob('*')]}
        before=snapshot();readfile=worker/'read.json';readfile.write_text(joint.canonical(joint.read_request(d,joint.Reader)))
        observed=subprocess.run([sys.executable,'-I','-S','-B',str(worker/assets[2]),str(readfile)],capture_output=True,env={},timeout=90)
        self.assertEqual(observed.returncode,0,observed.stderr);self.assertEqual(observed.stderr,b'');self.assertFalse(observed.stdout.endswith(b'\n'))
        self.assertEqual(json.loads(observed.stdout)['status'],'matching');self.assertEqual(snapshot(),before)
        d['recheck_observation_sha256']=hashlib.sha256(observed.stdout).hexdigest()
        raw=joint.canonical(d);request=worker/'request.json';request.write_text(raw)
        result=subprocess.run([sys.executable,'-I','-S','-B',str(worker/assets[0]),str(request)],capture_output=True,env={},timeout=90)
        self.assertEqual(result.returncode,0,result.stdout);self.assertEqual(result.stderr,b'');self.assertFalse(result.stdout.endswith(b'\n'))
        value=json.loads(result.stdout);self.assertEqual(joint.canonical(value).encode(),result.stdout);self.assertEqual(value['status'],'prepared',value['reason'])
        self.assertEqual(value['request_sha256'],hashlib.sha256(raw.encode()).hexdigest())
        for key in ('source_request_sha256','source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256','copy_history_sha256','copy_request_sha256','copy_receipt_sha256','copy_attempt_id','recheck_request_sha256','recheck_observation_sha256'):self.assertEqual(value[key],d[key])
        ready=Path(value['copy_path']);original={p.relative_to(self.f.copy).as_posix():p for p in self.f.copy.rglob('*') if p.is_file()}
        self.assertEqual({p.relative_to(ready).as_posix() for p in ready.rglob('*') if p.is_file()},set(original))
        self.assertEqual({p.relative_to(ready).as_posix() for p in ready.rglob('*') if p.is_dir()},{p.relative_to(self.f.copy).as_posix() for p in self.f.copy.rglob('*') if p.is_dir()})
        for name,source in original.items():
            target=ready/name;self.assertEqual(target.read_bytes(),d['replacement'].encode() if name==d['path'] else source.read_bytes())
            self.assertEqual(bool(target.stat().st_mode&0o100),bool(source.stat().st_mode&0o100))
        self.assertEqual(snapshot(),before);self.assertEqual((self.destination/'prior').read_bytes(),b'keep earlier output')
        self.assertFalse((worker/'__pycache__').exists());self.assertFalse((self.destination/value['run_name']/legacy.PENDING).exists())

    def test_joint_Stop_and_collision_keep_pending_marker_and_prior_output(self):
        d=self.data();cls=joint.attempt_class(joint.Reader);original=cls.publish
        def publish(observer):original(observer);self.c._stop_requested=True
        with patch.object(cls,'publish',publish),patch.object(joint,'attempt_class',return_value=cls):value=joint.prepare(joint.canonical(d),self.c,joint.Reader)
        self.assertEqual(value['reason'],'stopped');self.assertIsNone(value['copy_path'])
        self.assertEqual((self.destination/value['run_name']/legacy.PENDING).read_text(),hashlib.sha256(joint.canonical(d).encode()).hexdigest())
        self.c._stop_requested=False;collision=self.destination/'asg-self-candidate-1234abcd';collision.mkdir();(collision/'keep').write_bytes(b'keep collision')
        with patch.object(joint.base.secrets,'token_hex',return_value='1234abcd'):refused=joint.prepare(joint.canonical(d),self.c,joint.Reader)
        self.assertNotEqual(refused['status'],'prepared');self.assertEqual((collision/'keep').read_bytes(),b'keep collision');self.assertEqual((self.destination/'prior').read_bytes(),b'keep earlier output')

if __name__=='__main__':unittest.main()
