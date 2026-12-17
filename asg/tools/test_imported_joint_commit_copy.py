# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Closed protocol fixtures; actual Mac materialization requires explicit assignment."""
import hashlib
import json
import os
import shutil
import stat
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import imported_head_index as head
import imported_joint_commit_copy as joint
import imported_linked_commit_copy as legacy
import test_imported_linked_commit_copy as legacy_fixture


def pure_data():
    source = dict(version=1, scope='imported-linked-commit-source-read-request', source_profile=joint.source.PROFILE,
        root='/project', metadata_root='/common/worktrees/owned', common_root='/common', python='/trusted/python',
        read_id='a'*32, head_request_sha256='b'*64, head_observation_sha256='c'*64,
        index_sha256='d'*64, index_byte_length=32,
        layout_acquisition={k+s:v for k in ('gitfile','backlink','commondir') for s,v in (('_sha256','e'*64),('_byte_length',12))},
        commit='f'*40, selected_paths=['lib/main.dart'])
    source['layout_acquisition']={k+suffix:value for k,literal in [('gitfile','gitdir: '+source['metadata_root']),('backlink',source['root']+'/.git'),('commondir','../..')] for suffix,value in [('_sha256',hashlib.sha256(literal.encode()).hexdigest()),('_byte_length',len(literal.encode()))]}
    raw = joint.source.canonical(joint.source.request(json.dumps(source),head))
    data = dict(version=1,scope='imported-joint-commit-copy-request',copy_profile=joint.PROFILE,
        source_request=raw,source_request_sha256=hashlib.sha256(raw.encode()).hexdigest(),root=source['root'],
        metadata_root=source['metadata_root'],common_root=source['common_root'],python=source['python'],destination='/output',attempt_id='1'*32,
        commit=source['commit'],tree='a'*40,manifest_sha256='a'*64,manifest_files=1,manifest_directories=2,
        source_record_sha256='b'*64,joint_context_sha256='c'*64,document_context_sha256='d'*64,
        joint_plan_sha256='e'*64,joint_proposal_sha256='f'*64,joint_history_sha256='1'*64,
        selected_files=[dict(path='lib/main.dart',mode='100644',git_blob='b'*40,sha256='c'*64,byte_length=1)],source_verified=False,applies_replacement=False)
    return {k:data[k] for k in joint.KEYS}



def joint_data(data):
    data=dict(data)
    data['scope']='imported-joint-commit-copy-request';data['copy_profile']=joint.PROFILE
    for old,new in [('context_sha256','joint_context_sha256'),('plan_sha256','joint_plan_sha256'),('proposal_sha256','joint_proposal_sha256'),('history_sha256','joint_history_sha256')]:data[new]=data.pop(old)
    data['document_context_sha256']='6'*64
    return {k:data[k] for k in joint.KEYS}

class ProtocolTests(unittest.TestCase):
    def test_strict_joint_parser_rejects_cross_profile_duplicate_and_unknown(self):
        data=pure_data(); raw=joint.canonical(data)
        self.assertEqual(joint.request(raw,head),data)
        for key,value in [('copy_profile',legacy.PROFILE),('scope','imported-linked-commit-copy-request'),('document_context_sha256','bad'),('applies_replacement',True)]:
            changed={**data,key:value}
            with self.assertRaises(ValueError):joint.request(joint.canonical(changed),head)
        with self.assertRaises(ValueError):joint.request(raw[:-1]+',"copy_profile":"x"}',head)
        with self.assertRaises(ValueError):joint.request(joint.canonical({**data,'authority':True}),head)
        with self.assertRaises(ValueError):legacy.request(raw,head)

    def test_joint_receipt_is_generated_inside_complete_request_attempt(self):
        data=pure_data(); candidate=SimpleNamespace(os=None,check_stop=None,MAX_FILE_BYTES=1,MAX_TOTAL_BYTES=1,MAX_FILES=1)
        attempt=joint.JointAttempt(data,head,candidate)
        with patch.object(head.index,'timestamp',return_value='fixed'):
            value=attempt.emit_response('stopped','asg-self-candidate-1234abcd')
        self.assertEqual(attempt.digest,hashlib.sha256(joint.canonical(data).encode()).hexdigest())
        self.assertEqual(value['request_sha256'],attempt.digest)
        self.assertEqual(value['document_context_sha256'],data['document_context_sha256'])
        self.assertEqual(value['copy_profile'],joint.PROFILE)
        self.assertEqual(value['scope'],'imported-joint-commit-copy')
        self.assertIsNone(value['copy_path'])

    def test_default_kernel_response_is_legacy_byte_compatible(self):
        data=pure_data(); candidate=SimpleNamespace(os=None,check_stop=None,MAX_FILE_BYTES=1,MAX_TOTAL_BYTES=1,MAX_FILES=1)
        old={**data,'context_sha256':'2'*64,'plan_sha256':'3'*64,'proposal_sha256':'4'*64,'history_sha256':'5'*64}
        attempt=legacy.Attempt(old,head,candidate)
        for reason in (None,'stopped','cleanup_uncertain'):
            with patch.object(head.index,'timestamp',return_value='fixed'):
                expected=legacy.response(old,attempt.digest,head,reason,'asg-self-candidate-1234abcd')
                actual=attempt.emit_response(reason,'asg-self-candidate-1234abcd')
            self.assertEqual(legacy.canonical(actual).encode(),legacy.canonical(expected).encode())
            self.assertEqual(actual['copy_profile'],legacy.PROFILE)

    def test_cli_refusal_is_bounded_framed_and_no_traceback(self):
        with tempfile.TemporaryDirectory(prefix='asg-joint-copy-protocol-') as temporary:
            request=Path(temporary)/'request.json'; request.write_text('{"unknown":true}')
            value=subprocess.run([sys.executable,str(Path(joint.__file__).resolve()),str(request)],capture_output=True,timeout=10)
            self.assertEqual(value.returncode,2)
            self.assertEqual(value.stdout,b'')
            self.assertNotIn(b'Traceback',value.stderr)
            self.assertLessEqual(len(value.stderr),4096)


@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_REAL_JOINT_COPY')=='1',
                     'Actual owned Mac copy requires explicit worker assignment')
class ActualJointCopyTests(unittest.TestCase):
    setUp = legacy_fixture.CopyTests.setUp
    tearDown = legacy_fixture.CopyTests.tearDown
    owned = legacy_fixture.CopyTests.owned
    candidate = legacy_fixture.CopyTests.candidate
    # Do not inherit/execute legacy test methods as mislabeled joint evidence.
    def source_snapshot(self):
        return {str(p.relative_to(self.base)):(p.read_bytes(),stat.S_IMODE(p.stat().st_mode))
                for folder in ('source','common') for p in (self.base/folder).rglob('*') if p.is_file()}

    def assert_original_tree(self, ready, trees):
        expected_files={};expected_dirs=set()
        for name,value in trees.items():
            parts=name.split('/')
            expected_dirs.update('/'.join(parts[:i]) for i in range(1,len(parts)))
            if isinstance(value,dict):
                self.assertEqual(value,{})
                expected_dirs.add(name)
            else: expected_files[name]=value
        actual_files={str(p.relative_to(ready)):p for p in ready.rglob('*') if p.is_file()}
        actual_dirs={str(p.relative_to(ready)) for p in ready.rglob('*') if p.is_dir()}
        self.assertEqual(set(actual_files),set(expected_files));self.assertEqual(actual_dirs,expected_dirs)
        for name,(body,mode) in expected_files.items():
            self.assertEqual(actual_files[name].read_bytes(),body)
            self.assertEqual(stat.S_IMODE(actual_files[name].stat().st_mode),0o700 if mode=='100755' else 0o600)
            self.assertNotIn(b'SEPARATE_DOCUMENT_CANARY_NEVER_COPY',body)
            self.assertNotIn(b'REPLACEMENT_CANARY_NEVER_COPY',body)

    def test_joint_original_tree_and_complete_request_receipt(self):
        data,trees=self.owned()
        data=joint_data(data)
        before=self.source_snapshot()
        raw=joint.canonical(data)
        value=joint.prepare_copy(raw,self.candidate(),head)
        self.assertEqual(value['status'],'prepared',value['reason'])
        self.assertEqual(value['copy_profile'],joint.PROFILE)
        self.assertEqual(value['request_sha256'],hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(value['document_context_sha256'],'6'*64)
        self.assertEqual(Path(value['copy_path'],'lib/main.dart').read_bytes(),b'\xef\xbb\xbf// selected immutable\r\n')
        self.assert_original_tree(Path(value['copy_path']),trees)
        self.assertEqual(Path(data['destination'],'previous.txt').read_bytes(),b'keep prior outputs')
        self.assertFalse(Path(value['copy_path'],'AGENTS.md').exists())
        self.assertFalse(Path(data['destination'],value['run_name'],legacy.PENDING).exists())
        after=self.source_snapshot()
        self.assertEqual(before,after)

    def test_joint_stop_after_rename_retains_complete_request_marker(self):
        data,_=self.owned();data=joint_data(data);module=self.candidate();original=module.exclusive_rename
        def rename(*args):
            original(*args);head.index._stop_requested=True
        module.exclusive_rename=rename
        raw=joint.canonical(data);value=joint.prepare_copy(raw,module,head)
        self.assertEqual(value['reason'],'stopped')
        run=Path(data['destination'])/value['run_name']
        self.assertEqual((run/legacy.PENDING).read_text(),hashlib.sha256(raw.encode()).hexdigest())
        self.assertTrue((run/('source-'+data['commit'])).is_dir())
        self.assertIsNone(value['copy_path'])

    def test_joint_existing_run_never_replaces_user_output(self):
        data,_=self.owned();data=joint_data(data);module=self.candidate()
        prior=Path(data['destination'])/('asg-self-candidate-'+'a'*8);prior.mkdir();(prior/'keep').write_bytes(b'keep')
        with patch.object(joint.base.secrets,'token_hex',return_value='a'*8):
            value=joint.prepare_copy(joint.canonical(data),module,head)
        self.assertNotEqual(value['status'],'prepared');self.assertIsNone(value['run_name'])
        self.assertEqual((prior/'keep').read_bytes(),b'keep')

    def test_isolated_eleven_asset_CLI_exact_complete_tree_and_joint_provenance(self):
        assets=['imported_joint_commit_copy.py',*legacy_fixture.ASSETS]
        outer=self.base
        for label,packed,mixed in [('loose',False,False),('packed',True,False),('mixed',True,True)]:
            with self.subTest(objects=label):
                self.base=outer/label;self.base.mkdir()
                head.index._stop_requested=False;head.index._deadline=None
                trees={'lib/main.dart':(b'original\r\n','100644'),
                       'assets/peer.bin':(b'\0\xff','100755'),
                       'mirror/peer.bin':(b'\0\xff','100755'),
                       'empty.txt':(b'','100644'),'empty-a':{},'empty-b':{}}
                data,_=self.owned(trees,packed,mixed);data=joint_data(data)
                (self.base/'source'/'README.md').write_bytes(b'SEPARATE_DOCUMENT_CANARY_NEVER_COPY')
                (self.base/'source'/'replacement-canary.txt').write_bytes(b'REPLACEMENT_CANARY_NEVER_COPY')
                before=self.source_snapshot();worker=self.base/'worker';worker.mkdir()
                for name in assets:shutil.copyfile(Path(__file__).with_name(name),worker/name)
                raw=joint.canonical(data);payload=worker/'request.json';payload.write_text(raw)
                result=subprocess.run([sys.executable,'-I','-S','-B',str(worker/assets[0]),str(payload)],
                                      capture_output=True,env={},timeout=90)
                self.assertEqual(result.stderr,b'');self.assertEqual(result.returncode,0,result.stdout)
                self.assertFalse(result.stdout.endswith(b'\n'));value=json.loads(result.stdout)
                self.assertEqual(joint.canonical(value).encode(),result.stdout)
                self.assertEqual(value['status'],'prepared',value['reason'])
                self.assertEqual(value['scope'],'imported-joint-commit-copy')
                self.assertEqual(value['copy_profile'],joint.PROFILE)
                self.assertEqual(value['request_sha256'],hashlib.sha256(raw.encode()).hexdigest())
                for key in ('joint_context_sha256','document_context_sha256','joint_plan_sha256',
                            'joint_proposal_sha256','joint_history_sha256','source_record_sha256',
                            'source_request_sha256','commit','tree','manifest_sha256','manifest_files','manifest_directories'):
                    self.assertEqual(value[key],data[key])
                self.assert_original_tree(Path(value['copy_path']),trees)
                self.assertEqual(value['files'],len([v for v in trees.values() if not isinstance(v,dict)]))
                self.assertLessEqual(value['descriptor_peak'],128)
                self.assertFalse((worker/'__pycache__').exists())
                self.assertFalse((Path(data['destination'])/value['run_name']/legacy.PENDING).exists())
                self.assertEqual(Path(data['destination'],'previous.txt').read_bytes(),b'keep prior outputs')
                self.assertEqual(self.source_snapshot(),before)
        self.base=outer

if __name__=='__main__':unittest.main()
