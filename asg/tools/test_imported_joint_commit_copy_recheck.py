# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Supplied-only joint protocol tests. No native/project/model/network dispatch."""
import hashlib
import json
import unittest
import os
import sys
import shutil
import subprocess
import tempfile
import time
from pathlib import Path
from unittest.mock import patch
import imported_joint_commit_copy_recheck as h


def intent():
    d = dict(version=1, scope='imported-joint-commit-copy-recheck-request', recheck_profile=h.PROFILE,
             root='/fixture/source', metadata_root='/fixture/common/worktrees/private', common_root='/fixture/common',
             python='/trusted/python', destination='/output', copy_path='/output/asg-self-candidate-1234abcd/source-'+'a'*40,
             run_name='asg-self-candidate-1234abcd', commit='a'*40, tree='b'*40, manifest_sha256='c'*64,
             manifest_files=3, manifest_directories=3, expected_fingerprint='d'*64, expected_bytes=24,
             copy_history_sha256='1'*64, copy_request_sha256='2'*64, copy_receipt_sha256='3'*64,
             copy_attempt_id='4'*32, recheck_id='5'*32, source_request_sha256='6'*64, source_record_sha256='7'*64,
             joint_context_sha256='8'*64, document_context_sha256='9'*64, joint_plan_sha256='a'*64,
             joint_proposal_sha256='b'*64, joint_history_sha256='c'*64, source_verified=False,
             mutation_authorized=False, execution_authorized=False)
    return {k:d[k] for k in h.KEYS}


class Tests(unittest.TestCase):
    def test_exact_joint_request_and_full_dictionary_digest(self):
        d=intent(); raw=h.canonical(d)
        self.assertEqual(h.request(raw),d)
        observer=h.Observer(d, object())
        self.assertEqual(observer.digest,hashlib.sha256(raw.encode()).hexdigest())
        for key in ('document_context_sha256','joint_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256'):
            changed={**d,key:'f'*64}
            self.assertNotEqual(h.Observer(changed,object()).digest,observer.digest)

    def test_legacy_profile_never_converted(self):
        d=intent()
        for update in ({'scope':'imported-linked-commit-copy-recheck-request'},
                       {'recheck_profile':h.base.PROFILE}, {'context_sha256':'e'*64}, {'version':1.0}, {'version':True}):
            with self.assertRaises(ValueError): h.request(h.canonical({**d,**update}))
        old={k:v for k,v in d.items() if not k.startswith('joint_') and k!='document_context_sha256'}
        old.update(context_sha256='1'*64,plan_sha256='2'*64,proposal_sha256='3'*64,comparison_sha256='4'*64)
        with self.assertRaises(ValueError):h.request(h.canonical(old))

    def test_every_joint_identity_required_and_bounded(self):
        d=intent()
        for key in h.KEYS:
            wrong=dict(d);del wrong[key]
            with self.assertRaises(ValueError):h.request(h.canonical(wrong))
        for key in ('document_context_sha256','joint_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256'):
            for bad in (None,True,'/PRIVATE/canary','1'*65):
                with self.assertRaises(ValueError):h.request(h.canonical({**d,key:bad}))

    def test_duplicate_noncanonical_deep_and_private_malformed_refuse(self):
        raw=h.canonical(intent())
        for bad in (raw[:-1]+',"version":1}',json.dumps(intent(),indent=2),raw+' '*32768,'[]','null','['*1000+']'*1000):
            with self.assertRaises((ValueError,RecursionError)):h.request(bad)
        for update in ({'destination':'/fixture/source'}, {'python':'/fixture/common/python'},
                       {'copy_path':'/PRIVATE/canary'}, {'recheck_id':'0'*32}, {'expected_bytes':True},
                       {'execution_authorized':True}, {'manifest_files':2049}):
            with self.assertRaises(ValueError):h.request(h.canonical({**intent(),**update}))

    def test_bound_response_echoes_all_source_and_joint_provenance(self):
        d=intent();observer=h.Observer(d,object())
        facts=dict(observed_tree=d['tree'],observed_fingerprint=d['expected_fingerprint'],files=3,directories=3,bytes=24,descriptor_peak=12)
        matching=observer.response(facts=facts)
        self.assertEqual(matching['status'],'matching')
        for key in ('source_request_sha256','source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256'):
            self.assertEqual(matching[key],d[key])
        self.assertEqual(matching['request_sha256'],observer.digest)
        self.assertEqual(matching['scope'],'imported-joint-commit-copy-recheck')
        self.assertFalse(matching['mutation_authorized']);self.assertFalse(matching['execution_authorized'])
        changed=observer.response(facts={**facts,'observed_fingerprint':'e'*64})
        self.assertEqual(changed['status'],'changed')

    def test_all_refusals_suppress_facts_and_preserve_joint_binding(self):
        observer=h.Observer(intent(),object())
        for reason in ('input_changed','stopped','cleanup_uncertain','pending_copy','unsupported_host'):
            value=observer.response(reason=reason)
            self.assertEqual(value['status'],'refused');self.assertEqual(value['reason'],reason)
            self.assertTrue(all(value[k] is None for k in h.FACTS))
            self.assertEqual(value['document_context_sha256'],intent()['document_context_sha256'])

    @unittest.skipUnless(os.environ.get('ASG_JOINT_RECHECK_NATIVE')=='true','Explicit assigned native fixture only')
    def test_packaged_joint_cli_owned_output_read_only(self):
        self.assertEqual(sys.platform,'darwin')
        with tempfile.TemporaryDirectory(prefix='asg-joint-recheck-cli-') as temp:
            base=Path(temp).resolve();source=base/'source';source.mkdir();(source/'canary').write_bytes(b'private source never modified')
            common=base/'common';private=common/'worktrees/owned';private.mkdir(parents=True)
            output=base/'output';output.mkdir();run=output/'asg-self-candidate-1234abcd';run.mkdir(mode=0o700)
            target=run/('source-'+'a'*40);target.mkdir();body=b'original baseline\r\n';file=target/'README.md';file.write_bytes(body)
            blob=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).digest()
            tree_body=b'100644 README.md\0'+blob
            tree=hashlib.sha1(b'tree '+str(len(tree_body)).encode()+b'\0'+tree_body).hexdigest()
            fingerprint=hashlib.sha256(b'ASG candidate tree v1\0FREADME.md\0'+hashlib.sha256(body).digest()).hexdigest()
            d=intent();d.update(root=str(source),metadata_root=str(private),common_root=str(common),python=sys.executable,destination=str(output),copy_path=str(target),tree=tree,manifest_files=1,manifest_directories=1,expected_bytes=len(body),expected_fingerprint=fingerprint)
            bundle=base/'bundle';bundle.mkdir()
            for name in ('imported_joint_commit_copy_recheck.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py'):
                shutil.copyfile(Path(__file__).with_name(name),bundle/name)
            request=base/'request.json';request.write_text(h.canonical(d));request.chmod(0o600)
            def snapshot():
                result={}
                for p in [base,*base.rglob('*')]:
                    info=p.lstat()
                    result[str(p.relative_to(base))]=(info.st_mode & 0xffff,info.st_size if p.is_file() else None,hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else 'directory')
                return result
            def call(status,reason=None):
                before=snapshot()
                result=subprocess.run([sys.executable,'-I','-S','-B',str(bundle/'imported_joint_commit_copy_recheck.py'),str(request)],capture_output=True,timeout=20)
                self.assertEqual(result.stderr,b'');self.assertEqual(result.returncode,2 if status=='refused' else 0)
                value=json.loads(result.stdout);self.assertEqual(value['status'],status);self.assertEqual(value['reason'],reason)
                self.assertEqual(result.stdout.decode(),h.canonical(value));self.assertEqual(value['request_sha256'],hashlib.sha256(request.read_bytes()).hexdigest())
                self.assertEqual(value['document_context_sha256'],d['document_context_sha256']);self.assertEqual(snapshot(),before)
                self.assertFalse((bundle/'__pycache__').exists())
                return value
            call('matching')
            # Instrument only the pre-walk boundary; the real main installs its
            # real SIGTERM handler and original observer/serializer remain used.
            wrapper=bundle/'stop_boundary.py';ready=base/'ready';release=base/'release'
            wrapper.write_text("""import importlib.util,sys,time
from pathlib import Path
spec=importlib.util.spec_from_file_location('joint_stop_fixture',Path(__file__).with_name('imported_joint_commit_copy_recheck.py'))
h=importlib.util.module_from_spec(spec);spec.loader.exec_module(h)
original=h.Observer.run_observation
def boundary(self):
    Path(sys.argv[2]).write_text('ready')
    deadline=time.monotonic()+5
    while not Path(sys.argv[3]).exists():
        if time.monotonic()>deadline:raise ValueError('fixture deadline')
        time.sleep(.005)
    return original(self)
h.Observer.run_observation=boundary
raise SystemExit(h.main([sys.argv[1]]))
""")
            before_stop=snapshot()
            worker=subprocess.Popen([sys.executable,'-I','-S','-B',str(wrapper),str(request),str(ready),str(release)],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            try:
                deadline=time.monotonic()+5
                while not ready.exists():
                    self.assertIsNone(worker.poll())
                    self.assertLess(time.monotonic(),deadline)
                    time.sleep(.005)
                worker.terminate();release.write_text('release')
                stdout,stderr=worker.communicate(timeout=10)
                self.assertEqual((worker.returncode,stderr),(2,b''))
                stopped=json.loads(stdout);self.assertEqual((stopped['status'],stopped['reason']),('refused','stopped'))
                self.assertTrue(all(stopped[k] is None for k in h.FACTS))
                self.assertEqual(stdout.decode(),h.canonical(stopped))
            finally:
                if worker.poll() is None:worker.kill();worker.communicate(timeout=5)
                for owned in (ready,release):
                    if owned.exists():owned.unlink()
            self.assertEqual(snapshot(),before_stop)
            d['tree']='f'*40;request.write_text(h.canonical(d));call('refused','input_changed')
            d['tree']=tree;request.write_text(h.canonical(d));file.write_bytes(b'changed manually')
            call('changed')
            (run/'.asg-linked-copy-pending').write_bytes(b'unknown marker retained');call('refused','pending_copy')

    def test_observer_override_never_uses_legacy_emitter(self):
        observer=h.Observer(intent(),object())
        with patch.object(h.base,'response',side_effect=AssertionError('No legacy response')):
            self.assertEqual(observer.response(reason='stopped')['recheck_profile'],h.PROFILE)
        self.assertEqual(h.base.MARKERS,('.asg-linked-copy-pending','.asg-imported-copy-pending','.asg-preparation-pending'))


if __name__=='__main__':unittest.main()
