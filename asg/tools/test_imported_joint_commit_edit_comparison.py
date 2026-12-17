# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Supplied-only strict protocol tests; native gates require assignment."""
import hashlib
import json
import os
import unittest
import sys
import shutil
import subprocess
import tempfile
import time
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import imported_joint_commit_edit_comparison as h


def intent():
    d=dict(version=1,scope='imported-joint-commit-edit-comparison-request',comparison_profile=h.PROFILE,
           root='/fixture/source',metadata_root='/fixture/common/worktrees/owned',common_root='/fixture/common',python='/trusted/python',comparison_id='a'*32,commit='a'*40,
           original_destination='/original',original_run='asg-self-candidate-1234abcd',original_copy='/original/asg-self-candidate-1234abcd/source-'+'a'*40,
           proposed_destination='/proposed',proposed_run='asg-self-candidate-5678abcd',proposed_copy='/proposed/asg-self-candidate-5678abcd/source-'+'a'*40,
           copy_attempt_id='b'*32,edit_attempt_id='c'*32,original_tree='1'*40,proposed_tree='2'*40,
           original_fingerprint='3'*64,proposed_fingerprint='4'*64,original_files=1,proposed_files=1,original_directories=2,proposed_directories=2,original_bytes=2,proposed_bytes=3,
           path='lib/main.dart',before_mode='100644',after_mode='100644',before_git_blob='5'*40,after_git_blob='6'*40,before_sha256='7'*64,after_sha256='8'*64,before_byte_length=2,after_byte_length=3,
           source_verified=False,mutation_authorized=False,execution_authorized=False)
    for key in h.KEYS:
        if key.endswith('_sha256') and key not in d:d[key]='9'*64
    return {key:d[key] for key in h.KEYS}


class Tests(unittest.TestCase):
    def test_strict_complete_joint_request_and_refusal_binding(self):
        d=intent();raw=h.canonical(d)
        self.assertEqual(h.request(raw,h.Reader),d)
        digest=hashlib.sha256(raw.encode()).hexdigest()
        value=h.response(d,digest,h.Reader,'stopped')
        self.assertEqual(value['request_sha256'],digest)
        for key in ('document_context_sha256','joint_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256','fresh_read_request_sha256','fresh_read_receipt_sha256','edit_receipt_sha256'):
            self.assertEqual(value[key],d[key])
        self.assertTrue(all(value[key] is None for key in h.FACTS))
        self.assertLessEqual(len(h.canonical(value).encode()),32768)

    def test_each_identity_missing_or_private_malformed_refuses(self):
        d=intent()
        for key in h.KEYS:
            wrong=dict(d);wrong.pop(key)
            with self.assertRaises(ValueError):h.request(h.canonical(wrong),h.Reader)
        for key in [k for k in h.KEYS if k.endswith('_sha256')]:
            for value in (None,True,'/PRIVATE/CANARY','f'*65):
                with self.assertRaises(ValueError):h.request(h.canonical({**d,key:value}),h.Reader)

    def test_legacy_profile_schema_cannot_be_converted(self):
        d=intent()
        for update in ({'scope':'imported-linked-commit-edit-comparison-request'},{'comparison_profile':h.base.PROFILE},{'context_sha256':'a'*64},{'version':1.0},{'version':True},{'execution_authorized':True}):
            with self.assertRaises(ValueError):h.request(h.canonical({**d,**update}),h.Reader)

    def test_equal_labels_unsafe_geometry_and_noncanonical_input_refuse(self):
        d=intent()
        for update in ({'original_tree':d['proposed_tree']},{'original_fingerprint':d['proposed_fingerprint']},{'before_sha256':d['after_sha256']},{'before_git_blob':d['after_git_blob']},{'after_mode':'100755'},{'proposed_destination':'/original/nested'},{'path':'lib/../main.dart'},{'proposed_bytes':4},{'original_files':True}):
            with self.assertRaises(ValueError):h.request(h.canonical({**d,**update}),h.Reader)
        raw=h.canonical(d)
        for bad in (raw+'\n',raw[:-1]+',"version":1}',raw+' '*32768,json.dumps(d,indent=2),'null','[]'):
            with self.assertRaises(ValueError):h.request(bad,h.Reader)

    @unittest.skipUnless(os.environ.get('ASG_JOINT_COMPARISON_NATIVE')=='true','Explicit assigned native fixture only')
    def test_packaged_joint_pair_cli_preserves_owned_outputs(self):
        self.assertEqual(sys.platform,'darwin')
        with tempfile.TemporaryDirectory(prefix='asg-joint-pair-cli-') as temp:
            base=Path(temp).resolve();source=base/'source';source.mkdir();(source/'AGENTS.md').write_bytes(b'SEPARATE DOC CANARY NOT IN OUTPUT')
            common=base/'common';private=common/'worktrees/owned';private.mkdir(parents=True)
            original=base/'original';proposed=base/'proposed';original.mkdir();proposed.mkdir()
            first_run=original/'asg-self-candidate-1234abcd';second_run=proposed/'asg-self-candidate-5678abcd'
            first_run.mkdir(mode=0o700);second_run.mkdir(mode=0o700)
            first=first_run/('source-'+'a'*40);second=second_run/first.name;first.mkdir();second.mkdir()
            for folder,body in ((first,b'// original\r\n'),(second,b'// proposed text\r\n')):
                (folder/'lib').mkdir();(folder/'lib/main.dart').write_bytes(body);(folder/'README.md').write_bytes(b'unchanged baseline\n')
            def object_hash(kind,body):return hashlib.sha1(kind+b' '+str(len(body)).encode()+b'\0'+body).digest()
            def tree(folder):
                rows=[]
                for child in folder.iterdir():
                    name=child.name.encode()
                    if child.is_dir():rows.append((name+b'/',b'40000 '+name+b'\0'+tree(child)))
                    else:rows.append((name,b'100644 '+name+b'\0'+object_hash(b'blob',child.read_bytes())))
                return object_hash(b'tree',b''.join(v for _,v in sorted(rows)))
            def fingerprint(folder):
                digest=hashlib.sha256(b'ASG candidate tree v1\0')
                def visit(parent,prefix=b''):
                    for child in sorted(parent.iterdir(),key=lambda p:p.name.encode()):
                        relative=prefix+child.name.encode()
                        if child.is_dir():digest.update(b'D'+relative+b'\0');visit(child,relative+b'/')
                        else:digest.update(b'F'+relative+b'\0'+hashlib.sha256(child.read_bytes()).digest())
                visit(folder);return digest.hexdigest()
            d=intent();d.update(root=str(source),metadata_root=str(private),common_root=str(common),python=sys.executable,
                original_destination=str(original),original_run=first_run.name,original_copy=str(first),proposed_destination=str(proposed),proposed_run=second_run.name,proposed_copy=str(second))
            for side,folder in (('original',first),('proposed',second)):
                d.update({side+'_tree':tree(folder).hex(),side+'_fingerprint':fingerprint(folder),side+'_files':2,side+'_directories':2,side+'_bytes':sum(p.stat().st_size for p in folder.rglob('*') if p.is_file())})
            for side,folder in (('before',first),('after',second)):
                body=(folder/'lib/main.dart').read_bytes();d.update({side+'_git_blob':object_hash(b'blob',body).hex(),side+'_sha256':hashlib.sha256(body).hexdigest(),side+'_byte_length':len(body)})
            bundle=base/'bundle';bundle.mkdir()
            for name in ('imported_joint_commit_edit_comparison.py','imported_linked_commit_edit_comparison.py','imported_joint_commit_copy_recheck.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py'):
                shutil.copyfile(Path(__file__).with_name(name),bundle/name)
            raw=base/'request.json';raw.write_text(h.canonical(d));raw.chmod(0o600)
            def snapshot():
                return {str(p.relative_to(base)):(p.lstat().st_mode & 0xffff,p.stat().st_size if p.is_file() else None,hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else 'directory') for p in [base,*base.rglob('*')]}
            def call(status,reason=None):
                before=snapshot();result=subprocess.run([sys.executable,'-I','-S','-B',str(bundle/'imported_joint_commit_edit_comparison.py'),str(raw)],capture_output=True,timeout=30)
                self.assertEqual(result.stderr,b'');self.assertEqual(result.returncode,2 if reason else 0)
                value=json.loads(result.stdout);self.assertEqual((value['status'],value['reason']),(status,reason))
                self.assertEqual(value['request_sha256'],hashlib.sha256(raw.read_bytes()).hexdigest());self.assertEqual(value['document_context_sha256'],d['document_context_sha256'])
                self.assertEqual(result.stdout.decode(),h.canonical(value));self.assertEqual(snapshot(),before);self.assertFalse((bundle/'__pycache__').exists())
                return value
            self.assertEqual(call('matching')['comparison']['counts']['modified'],1)
            original_tree=d['original_tree'];d['original_tree']='f'*40;raw.write_text(h.canonical(d));call('refused','input_changed');d['original_tree']=original_tree;raw.write_text(h.canonical(d))
            # Controlled pre-walk boundary only; original main handler and strict
            # observer/serializer handle actual SIGTERM, not a fake result.
            wrapper=bundle/'stop_boundary.py';ready=base/'ready';release=base/'release'
            wrapper.write_text("""import importlib.util,sys,time
from pathlib import Path
spec=importlib.util.spec_from_file_location('joint_pair_stop_fixture',Path(__file__).with_name('imported_joint_commit_edit_comparison.py'))
h=importlib.util.module_from_spec(spec);spec.loader.exec_module(h)
original=h.Comparison.run_comparison
def boundary(self):
    Path(sys.argv[2]).write_text('ready')
    end=time.monotonic()+5
    while not Path(sys.argv[3]).exists():
        if time.monotonic()>end:raise ValueError('fixture deadline')
        time.sleep(.005)
    return original(self)
h.Comparison.run_comparison=boundary
raise SystemExit(h.main([sys.argv[1]]))
""")
            before=snapshot();worker=subprocess.Popen([sys.executable,'-I','-S','-B',str(wrapper),str(raw),str(ready),str(release)],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            try:
                end=time.monotonic()+5
                while not ready.exists():self.assertIsNone(worker.poll());self.assertLess(time.monotonic(),end);time.sleep(.005)
                worker.terminate();release.write_text('release');out,err=worker.communicate(timeout=10)
                self.assertEqual((worker.returncode,err),(2,b''));value=json.loads(out)
                self.assertEqual((value['status'],value['reason']),('refused','stopped'));self.assertTrue(all(value[k] is None for k in h.FACTS));self.assertEqual(out.decode(),h.canonical(value))
            finally:
                if worker.poll() is None:worker.kill();worker.communicate(timeout=5)
                for owned in (ready,release):
                    if owned.exists():owned.unlink()
            self.assertEqual(snapshot(),before)
            (second/'README.md').write_bytes(b'second independent manual change')
            self.assertEqual(call('changed')['comparison']['counts']['modified'],2)
            (second_run/'.asg-linked-edit-pending').write_bytes(b'unknown pending marker retained');call('refused','pending_copy')

    def test_exact_ten_attributes_physical_only_facade_without_legacy_dto(self):
        self.assertEqual({k for k in h.Reader.__dict__ if not k.startswith('__')},{'Observer','Refusal','signature','timestamp','unique','path','label','overlaps','COMPONENT','FACTS'})
        d=intent()
        with patch.object(h.base,'facade',side_effect=AssertionError('Legacy DTO not allowed')):
            physical=h.Comparison.read_facade(object(),d)
        self.assertEqual(set(physical),{'root','metadata_root','common_root','python','destination','run_name','copy_path'})
        self.assertEqual(physical['copy_path'],d['original_copy'])
        self.assertNotIn('scope',physical);self.assertNotIn('comparison_profile',physical)

    def test_distinct_emitter_preserves_complete_intent_and_no_legacy_response(self):
        d=intent();digest=hashlib.sha256(h.canonical(d).encode()).hexdigest()
        owner=SimpleNamespace(intent=d,digest=digest)
        with patch.object(h.base,'response',side_effect=AssertionError('Legacy receipt not allowed')):
            value=h.Comparison.response(owner,reason='cleanup_uncertain')
        self.assertEqual(value['comparison_profile'],h.PROFILE)
        self.assertEqual(value['scope'],'imported-joint-commit-edit-comparison')
        self.assertEqual(value['document_context_sha256'],d['document_context_sha256'])
        self.assertTrue(all(value[k] is None for k in h.FACTS))
        self.assertEqual(h.base.MARKERS,('.asg-linked-copy-pending','.asg-imported-copy-pending','.asg-preparation-pending','.asg-linked-edit-pending'))


if __name__=='__main__':unittest.main()
