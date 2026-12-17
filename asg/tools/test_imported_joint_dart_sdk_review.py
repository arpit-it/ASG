# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure protocol only. No native acquisition is dispatched by these tests."""
import hashlib
import ast
import inspect
import json
import os
import sys
import shutil
import subprocess
import tempfile
from pathlib import Path
import unittest
from types import SimpleNamespace
from unittest.mock import patch
import imported_joint_dart_sdk_review as h
from test_imported_joint_commit_edit_comparison import intent

def data():
    return dict(version=1,scope='imported-joint-dart-sdk-review-request',review_profile=h.PROFILE,
      comparison_request=h.Reader.canonical(intent()),comparison_receipt_sha256='b'*64,
      sdk_root='/sdk',review_id='c'*32,source_verified=False,mutation_authorized=False,execution_authorized=False)
class Tests(unittest.TestCase):
    def test_closed_attributes_and_foreign_class(self):
        attrs=lambda c:{k for k in vars(c) if not k.startswith('__')}
        self.assertEqual(attrs(h.Comparison),{'canonical','request','observer_class'})
        self.assertEqual(attrs(h.Reader),{'Observer','Refusal','signature','timestamp','unique','path','label','overlaps','COMPONENT','FACTS','canonical'})
        with self.assertRaises(ValueError):h.Comparison.observer_class(object())
    def test_strict_nested_joint_protocol_and_complete_binding(self):
        d=data();raw=h.Reader.canonical(d);a,b=h.sdk_review_request(raw,h.Comparison,h.Reader)
        v=h.sdk_review_response(a,b,hashlib.sha256(raw.encode()).hexdigest(),h.Reader,reason='stopped')
        for k in h.LINEAGE:self.assertEqual(v[k],b[k])
        for update in ({'scope':'imported-linked-dart-sdk-review-request'},{'review_profile':'legacy'},{'execution_authorized':True},{'unexpected':True}):
            with self.assertRaises(ValueError):h.sdk_review_request(h.Reader.canonical({**d,**update}),h.Comparison,h.Reader)
        nested=intent();nested['document_context_sha256']='bad';d['comparison_request']=h.Reader.canonical(nested)
        with self.assertRaises(ValueError):h.sdk_review_request(h.Reader.canonical(d),h.Comparison,h.Reader)
    def test_invalid_nested_input_never_constructs_owner(self):
        with patch.object(h,'JointSdkOwner',side_effect=AssertionError('I/O owner forbidden')):
            with self.assertRaises(ValueError):h.review_sdk('{}',SimpleNamespace(_stop_requested=False))
    def test_refusal_and_complete_digest_before_acquisition(self):
        d=data();raw=h.Reader.canonical(d)
        class NoIO:
            def __init__(self,compared,candidate):
                self.uncertain=False;self.deadline=10**30
                self.intent=compared
            def acquire_copies_readonly(self):raise h.Reader.Refusal('stopped')
            def finish_cleanup(self):pass
        with patch.object(h,'JointSdkOwner',NoIO),patch.object(h,'readonly',lambda o:None):
            v=h.review_sdk(raw,SimpleNamespace(_stop_requested=False))
        self.assertEqual(v['reason'],'stopped');self.assertEqual(v['request_sha256'],hashlib.sha256(raw.encode()).hexdigest())
        self.assertIsNone(v['sdk_identity'])
    def test_nested_owner_validator_and_forbidden_state(self):
        o=object.__new__(h.JointSdkOwner);o.check=lambda:None;o._copies_matching=True;o.candidate=object();o.intent=intent()
        o._workspace_manager=o._bootstrap_grant=o._bootstrap_transport=o._sdk_parent_retirement=None;o._job_scratch=[]
        raw=h.Reader.canonical(data())
        self.assertEqual(o._validate_sdk_request(raw,o.candidate,h.Comparison,h.Reader)['sdk_root'],'/sdk')
        with self.assertRaises(h.Reader.Refusal):o._validate_sdk_request(raw,object(),h.Comparison,h.Reader)
        o._workspace_manager=object()
        with self.assertRaises(h.Reader.Refusal):h.readonly(o)
    def test_constructor_refusal_clears_facts_without_unbound_cleanup(self):
        raw=h.Reader.canonical(data())
        with patch.object(h,'JointSdkOwner',side_effect=h.Reader.Refusal('input_changed')):
            value,payload=h._review_sdk(raw,SimpleNamespace(_stop_requested=False))
        self.assertEqual(value['reason'],'input_changed');self.assertIsNone(value['sdk_identity']);self.assertEqual(payload,h.Reader.canonical(value))
    def test_stop_latched_during_final_serialization_reuses_cleared_payload(self):
        d=data();raw=h.Reader.canonical(d);compared=intent();candidate=SimpleNamespace(_stop_requested=False)
        value=h.sdk_review_response(d,compared,hashlib.sha256(raw.encode()).hexdigest(),h.Reader,sdk='SUPPLIED SDK FACT CANARY',counts=dict(descriptor_peak=20,read_bytes=100,metadata_bytes=100))
        canonical=h.Reader.canonical
        def latch(v):
            payload=canonical(v);candidate._stop_requested=True;return payload
        with patch.object(h.Reader,'canonical',staticmethod(latch)):
            observed,payload=h._final_sdk_review(value,d,compared,hashlib.sha256(raw.encode()).hexdigest(),h.Reader,candidate,None)
        self.assertEqual(observed['reason'],'stopped');self.assertIsNone(observed['sdk_identity']);self.assertEqual(payload,canonical(observed))
        value=h.sdk_review_response(d,compared,'a'*64,h.Reader,reason='cleanup_uncertain')
        observed,payload=h._final_sdk_review(value,d,compared,'a'*64,h.Reader,candidate,None)
        self.assertEqual(observed['reason'],'cleanup_uncertain')
    def test_closed_parser_rejects_foreign_classes_and_read_only_callgraph(self):
        raw=h.Reader.canonical(data())
        for comparison,reader in ((object(),h.Reader),(h.Comparison,object())):
            with self.assertRaises(ValueError):h.sdk_review_request(raw,comparison,reader)
        tree=ast.parse(inspect.getsource(h._review_sdk))
        forbidden={'Popen','run','system','execv','execve','posix_spawn','review_publishers','create_bootstrap','acquire_captured_support','_open_parent_directories','_retain_parent_retirement'}
        self.assertFalse({node.attr for node in ast.walk(tree) if isinstance(node,ast.Attribute)}&forbidden)
        source=inspect.getsource(h)
        self.assertNotIn('subprocess',source);self.assertNotIn('setattr(',source)
        for field in ('_workspace_manager','_bootstrap_grant','_bootstrap_transport','_job_scratch','_sdk_parent_retirement'):
            o=SimpleNamespace(_workspace_manager=None,_bootstrap_grant=None,_bootstrap_transport=None,_job_scratch=[],_sdk_parent_retirement=None)
            setattr(o,field,[object()] if field=='_job_scratch' else object())
            with self.assertRaises(h.Reader.Refusal):h.readonly(o)

class ActualTests(unittest.TestCase):
    @unittest.skipUnless(os.environ.get('ASG_JOINT_SDK_REVIEW_NATIVE')=='true','Explicit sole native assignment required')
    def test_packaged_seven_asset_read_only_SDK_identity(self):
        self.assertEqual(sys.platform,'darwin')
        with tempfile.TemporaryDirectory(prefix='asg-joint-sdk-cli-') as temp:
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
            for name in ('imported_joint_dart_sdk_review.py','imported_linked_dart_diagnostics.py','imported_joint_commit_edit_comparison.py','imported_linked_commit_edit_comparison.py','imported_joint_commit_copy_recheck.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py'):
                shutil.copyfile(Path(__file__).with_name(name),bundle/name)
            sdk=base/'sdk';(sdk/'bin/snapshots').mkdir(parents=True);(sdk/'lib').mkdir()
            runtime=sdk/'bin/dartaotruntime';runtime.write_text('#!/bin/sh\necho FORBIDDEN > "'+str(base/'SDK_EXECUTED')+'"\n');runtime.chmod(0o755)
            (sdk/'bin/snapshots/analysis_server_aot.dart.snapshot').write_bytes(b'INERT SNAPSHOT CANARY')
            (sdk/'version').write_text('3.12.0\n');(sdk/'lib/core.dart').write_bytes(b'// inert library')
            packet=data();packet['comparison_request']=h.Reader.canonical(d);packet['sdk_root']=str(sdk)
            raw=base/'request.json';raw.write_text(h.Reader.canonical(packet));raw.chmod(0o600)
            def snapshot():
                return {str(p.relative_to(base)):(p.lstat().st_mode & 0xffff,p.stat().st_size if p.is_file() else None,hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else 'directory') for p in [base,*base.rglob('*')]}
            def call(status,reason=None):
                before=snapshot();result=subprocess.run([sys.executable,'-I','-S','-B',str(bundle/'imported_joint_dart_sdk_review.py'),str(raw)],capture_output=True,timeout=30,env={})
                self.assertEqual(result.stderr,b'');self.assertEqual(result.returncode,2 if reason else 0)
                value=json.loads(result.stdout);self.assertEqual((value['status'],value['reason']),(status,reason))
                self.assertEqual(value['request_sha256'],hashlib.sha256(raw.read_bytes()).hexdigest());self.assertEqual(value['document_context_sha256'],d['document_context_sha256'])
                self.assertEqual(result.stdout.decode(),h.Reader.canonical(value));self.assertEqual(snapshot(),before);self.assertFalse((bundle/'__pycache__').exists())
                return value
            reviewed=call('reviewed');self.assertEqual(json.loads(reviewed['sdk_identity'])['root'],str(sdk))
            self.assertFalse((base/'SDK_EXECUTED').exists())
            d['original_tree']='f'*40;packet['comparison_request']=h.Reader.canonical(d);raw.write_text(h.Reader.canonical(packet));call('refused','input_changed')

if __name__=='__main__':unittest.main()
