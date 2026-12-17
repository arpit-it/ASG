# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned output-only fixtures. Never repository commands or source-body reads."""
import errno
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import imported_linked_commit_copy_recheck as h
MAC=sys.platform=='darwin'


class Tests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='asg-recheck-');self.addCleanup(self.temp.cleanup)
        self.base=Path(self.temp.name).resolve()
        spec=importlib.util.spec_from_file_location('candidate_fixture',Path(__file__).with_name('prepare_self_candidate.py'))
        self.c=importlib.util.module_from_spec(spec);spec.loader.exec_module(self.c)
        for name in ('prepare','read_git','git_storage_directories','selected_baseline','compare_candidate'):
            setattr(self.c,name,lambda *a,**k:(_ for _ in ()).throw(AssertionError('Forbidden operation')))
        self.source=self.base/'source';self.source.mkdir();(self.source/'canary').write_bytes(b'do not read')
        self.common=self.base/'common';self.private=self.common/'worktrees/private';self.private.mkdir(parents=True)
        self.dest=self.base/'output';self.dest.mkdir();self.run=self.dest/'asg-self-candidate-1234abcd';self.run.mkdir(mode=0o700)
        self.copy=self.run/('source-'+'a'*40);self.copy.mkdir();(self.copy/'lib').mkdir();(self.copy/'empty').mkdir()
        (self.copy/'lib/main.dart').write_bytes(b'\xef\xbb\xbf// original\r\n');(self.copy/'data.bin').write_bytes(b'\0\xff\r\n');(self.copy/'data.bin').chmod(0o700)
        (self.copy/'zero').write_bytes(b'')
        self.d=dict(version=1,scope='imported-linked-commit-copy-recheck-request',recheck_profile=h.PROFILE,
            root=str(self.source),metadata_root=str(self.private),common_root=str(self.common),python=sys.executable,
            destination=str(self.dest),copy_path=str(self.copy),run_name=self.run.name,commit='a'*40,tree='b'*40,
            manifest_sha256='c'*64,manifest_files=3,manifest_directories=3,expected_fingerprint='d'*64,expected_bytes=24,
            copy_history_sha256='1'*64,copy_request_sha256='2'*64,copy_receipt_sha256='3'*64,copy_attempt_id='4'*32,recheck_id='5'*32,
            source_request_sha256='6'*64,source_record_sha256='7'*64,context_sha256='8'*64,plan_sha256='9'*64,
            proposal_sha256='a'*64,comparison_sha256='b'*64,source_verified=False,mutation_authorized=False,execution_authorized=False)

    def observe(self):
        with patch('subprocess.Popen',side_effect=AssertionError('No process')):return h.observe(h.canonical(self.d),self.c)

    def refused(self,v,r):
        self.assertEqual((v['status'],v['reason']),('refused',r),v)
        self.assertTrue(all(v[k] is None for k in h.FACTS))

    def confirm(self):
        v=self.observe();self.assertEqual(v['status'],'changed',v)
        self.d.update(tree=v['observed_tree'],expected_fingerprint=v['observed_fingerprint'],manifest_files=v['files'],
            manifest_directories=v['directories'],expected_bytes=v['bytes']);return v

    def clear(self):shutil.rmtree(self.copy);self.copy.mkdir()

    def test_wire_and_nonMac_preIO(self):
        raw=h.canonical(self.d);self.assertEqual(h.request(raw),self.d)
        for change in ({'version':True},{'extra':0},{'manifest_files':True},{'execution_authorized':True},
                       {'destination':str(self.source)},{'recheck_id':'0'*32},{'manifest_directories':129}):
            with self.assertRaises(ValueError):h.request(h.canonical({**self.d,**change}))
        for raw in (json.dumps(self.d,indent=2),raw[:-1]+',"version":1}',raw+' '*32768):
            with self.assertRaises(ValueError):h.request(raw)
        with patch.object(h.sys,'platform','linux'),patch.object(h.Observer,'acquire',side_effect=AssertionError('No IO')):
            self.refused(self.observe(),'unsupported_host')

    @unittest.skipUnless(MAC,'Mac identity')
    def test_matching_complete_fingerprint_and_preservation(self):
        before={p:p.read_bytes() for p in self.base.rglob('*') if p.is_file()}
        v=self.confirm();self.assertEqual(v['directories'],3);self.assertEqual(self.observe()['status'],'matching')
        self.assertEqual(self.c.scan_candidate(self.copy)[0],v['observed_fingerprint'])
        self.assertEqual(before,{p:p.read_bytes() for p in self.base.rglob('*') if p.is_file()})

    @unittest.skipUnless(MAC,'Mac changed')
    def test_empty_binary_executable_and_directory_changes(self):
        self.confirm();(self.copy/'data.bin').write_bytes(b'\0other');self.assertEqual(self.observe()['status'],'changed')
        (self.copy/'zero').chmod(0o700);self.assertEqual(self.observe()['status'],'changed')
        (self.copy/'empty').rmdir();self.assertEqual(self.observe()['status'],'changed')
        self.clear();v=self.observe();self.assertEqual((v['status'],v['files'],v['directories'],v['bytes']),('changed',0,1,0))
        self.assertEqual(v['observed_tree'],'4b825dc642cb6eb9a060e54bf8d69288fbee4904')
        (self.copy/'empty').mkdir();v=self.observe();self.assertEqual((v['files'],v['directories']),(0,2))

    @unittest.skipUnless(MAC,'Mac markers')
    def test_markers_regular_and_dangling(self):
        for name in h.MARKERS:
            p=self.run/name
            for link in (False,True):
                if link:p.symlink_to('missing')
                else:p.write_bytes(b'pending')
                self.refused(self.observe(),'pending_copy');self.assertTrue(p.is_symlink() or p.exists());p.unlink()

    @unittest.skipUnless(MAC,'Mac final fences')
    def test_late_marker_inode_and_root_replacement(self):
        original=h.Observer.walk
        for kind in ('marker','inode','missing','root'):
            count=0
            def walk(o):
                nonlocal count
                v=original(o);count+=1
                if count==2:
                    if kind=='marker':(self.run/h.MARKERS[0]).write_bytes(b'late')
                    elif kind=='inode':p=self.copy/'zero';p.unlink();p.write_bytes(b'')
                    elif kind=='missing':(self.copy/'zero').unlink()
                    else:self.source.rename(self.base/'oldsource');self.source.mkdir()
                return v
            with patch.object(h.Observer,'walk',walk):self.refused(self.observe(),'pending_copy' if kind=='marker' else 'input_changed')
            if kind=='marker':(self.run/h.MARKERS[0]).unlink()
            if kind=='missing':(self.copy/'zero').write_bytes(b'')

    @unittest.skipUnless(MAC,'Mac final complete root catalog fence')
    def test_root_membership_change_during_last_final_catalog_refuses(self):
        validate0=h.Observer.validate;catalog0=h.Observer.catalog;self.confirm()
        for kind in ('file-add','directory-add','file-remove','directory-remove','empty-root-add'):
            if kind=='empty-root-add':self.clear()
            injected=False
            def validate(o):o.final_catalog_count=0;return validate0(o)
            def catalog(o,fd):
                nonlocal injected
                value=catalog0(o,fd)
                if o.payload:
                    o.final_catalog_count+=1
                    if o.final_catalog_count==sum(len(c)for _,c in o.readsets)and not injected:
                        injected=True
                        if kind in ('file-add','empty-root-add'):(self.copy/'late').write_bytes(b'late')
                        elif kind=='directory-add':(self.copy/'late').mkdir()
                        elif kind=='file-remove':(self.copy/'zero').unlink()
                        else:(self.copy/'empty').rmdir()
                return value
            with patch.object(h.Observer,'validate',validate),patch.object(h.Observer,'catalog',catalog):v=self.observe()
            self.assertTrue(injected);self.refused(v,'input_changed')
            if (self.copy/'late').is_dir():(self.copy/'late').rmdir()
            elif (self.copy/'late').exists():(self.copy/'late').unlink()
            if kind=='file-remove':(self.copy/'zero').write_bytes(b'')
            if kind=='directory-remove':(self.copy/'empty').mkdir()

    @unittest.skipUnless(MAC,'Mac final root after entry signature fence')
    def test_root_membership_change_during_final_entry_refuses(self):
        self.confirm();entry0=h.Observer.entry;catalog0=h.Observer.catalog;validate0=h.Observer.validate;injected=False
        def validate(o):o.final_catalog_count=0;return validate0(o)
        def catalog(o,fd):
            value=catalog0(o,fd)
            if o.payload:o.final_catalog_count+=1
            return value
        def entry(o,relative,directory=False):
            nonlocal injected
            fd=entry0(o,relative,directory)
            if o.payload and not directory and o.final_catalog_count==sum(len(c)for _,c in o.readsets)and not injected:
                injected=True;(self.copy/'late-entry').write_bytes(b'late')
            return fd
        with patch.object(h.Observer,'validate',validate),patch.object(h.Observer,'catalog',catalog),patch.object(h.Observer,'entry',entry):v=self.observe()
        self.assertTrue(injected);self.refused(v,'input_changed');self.assertTrue((self.copy/'late-entry').exists())

    @unittest.skipUnless(MAC,'Mac alias/link')
    def test_case_alias_links_hardlinks(self):
        alias={**self.d,'copy_path':str(self.copy).replace('/output/','/OUTPUT/'),'destination':str(self.dest).replace('/output','/OUTPUT')}
        self.refused(h.observe(h.canonical(alias),self.c),'input_changed')
        p=self.copy/'link';p.symlink_to('/etc/passwd');self.refused(self.observe(),'invalid_output');p.unlink()
        os.link(self.copy/'zero',p);self.refused(self.observe(),'invalid_output');p.unlink()

    @unittest.skipUnless(MAC,'Mac byte bounds')
    def test_natural_byte_bounds(self):
        self.clear()
        for i in range(8):(self.copy/str(i)).write_bytes(bytes([i])*32768)
        v=self.observe();self.assertEqual((v['status'],v['bytes']),('changed',262144))
        (self.copy/'8').write_bytes(b'x');self.refused(self.observe(),'output_limit');(self.copy/'8').unlink()
        (self.copy/'0').write_bytes(b'x'*32769);self.refused(self.observe(),'output_limit')

    @unittest.skipUnless(MAC,'Mac namespace bounds')
    def test_natural_files_directories_depth(self):
        self.clear()
        for i in range(2048):(self.copy/str(i)).write_bytes(b'')
        self.assertEqual(self.observe()['files'],2048);(self.copy/'extra').write_bytes(b'');self.refused(self.observe(),'output_limit')
        self.clear()
        for i in range(127):(self.copy/str(i)).mkdir()
        self.assertEqual(self.observe()['directories'],128);(self.copy/'extra').mkdir();self.refused(self.observe(),'output_limit')
        self.clear();p=self.copy
        for _ in range(15):p=p/'a';p.mkdir()
        self.assertEqual(self.observe()['directories'],16)
        (p/'leaf').write_bytes(b'')
        self.assertEqual(self.observe()['files'],1)
        (p/'leaf').unlink();(p/'over').mkdir()
        self.refused(self.observe(),'invalid_output')
        (p/'over/leaf').write_bytes(b'')
        self.refused(self.observe(),'invalid_output')

    @unittest.skipUnless(MAC,'Mac cancellation')
    def test_Stop_deadline_and_close_uncertainty(self):
        original=h.Observer.walk
        for kind in ('stop','deadline'):
            def walk(o):
                v=original(o)
                if kind=='stop':o.candidate._stop_requested=True
                else:o.deadline=0
                return v
            with patch.object(h.Observer,'walk',walk):self.refused(self.observe(),'stopped' if kind=='stop' else 'deadline')
            self.c._stop_requested=False
        original_close=os.close;injected=False;observers=[];factory=h.Observer
        def capture(*a):o=factory(*a);observers.append(o);return o
        def close(fd):
            nonlocal injected
            if observers and observers[0].payload and not injected:
                injected=True;original_close(fd);self.c._stop_requested=True;raise OSError(errno.EINTR,'released close')
            return original_close(fd)
        with patch.object(h,'Observer',side_effect=capture),patch('os.close',side_effect=close):self.refused(self.observe(),'cleanup_uncertain')
        self.assertTrue(injected);self.assertFalse(observers[0].fds);self.assertFalse(observers[0].scans)

    def test_post_acquisition_identity_failure_owned(self):
        original=os.fstat
        for operation in ('open','dup'):
            o=h.Observer(self.d,self.c);failed=[]
            def fstat(fd):
                if fd in o.fds and not failed:failed.append(fd);raise OSError(errno.EIO,'identity')
                return original(fd)
            with open(self.base/'owned','wb') as stream:
                with patch('os.fstat',side_effect=fstat):
                    with self.assertRaises(h.Refusal):
                        if operation=='open':o.open(self.base,os.O_RDONLY|os.O_DIRECTORY)
                        else:o.dup(stream.fileno())
            self.assertEqual(set(o.fds),set(failed))
            for fd in tuple(o.fds):o.close(fd)
            self.assertTrue(o.uncertain);self.assertFalse(o.fds)
            with self.assertRaises(OSError) as closed:original(failed[0])
            self.assertEqual(closed.exception.errno,errno.EBADF)

    @unittest.skipUnless(MAC,'Mac serialization fence')
    def test_serialization_mutation(self):
        original=h.canonical;injected=False
        def canonical(v):
            nonlocal injected
            result=original(v)
            if v.get('scope')=='imported-linked-commit-copy-recheck' and v['status']!='refused' and not injected:
                injected=True;(self.copy/'zero').write_bytes(b'late')
            return result
        with patch.object(h,'canonical',canonical):self.refused(self.observe(),'input_changed')

    @unittest.skipUnless(MAC,'Mac isolated CLI')
    def test_two_asset_cli_exact_no_newline(self):
        self.confirm();bundle=self.base/'bundle';bundle.mkdir()
        for name in ('imported_linked_commit_copy_recheck.py','prepare_self_candidate.py'):shutil.copyfile(Path(__file__).with_name(name),bundle/name)
        raw=self.base/'request.json';raw.write_text(h.canonical(self.d));raw.chmod(0o600)
        r=subprocess.run([sys.executable,'-I','-S','-B',str(bundle/'imported_linked_commit_copy_recheck.py'),str(raw)],capture_output=True,timeout=10)
        self.assertEqual(r.returncode,0,r.stderr);self.assertFalse(r.stdout.endswith(b'\n'))
        v=json.loads(r.stdout);self.assertEqual(v['status'],'matching');self.assertEqual(r.stdout.decode(),h.canonical(v));self.assertFalse((bundle/'__pycache__').exists())

    @unittest.skipUnless(MAC,'Mac aggregate descriptor ledger')
    def test_independent_128_descriptor_ledger_and_cleanup(self):
        original_open,original_dup,original_close,original_scan=os.open,os.dup,os.close,os.scandir
        original_walk=h.Observer.walk;owned=set();scans=0;peak=0;observers=[];factory=h.Observer
        def capture(*a):o=factory(*a);observers.append(o);return o
        def measure():
            nonlocal peak
            peak=max(peak,len(owned)+scans)
        def opening(*a,**k):fd=original_open(*a,**k);owned.add(fd);measure();return fd
        def duplicate(fd):child=original_dup(fd);owned.add(child);measure();return child
        def closing(fd):original_close(fd);owned.discard(fd)
        def scanning(*a,**k):
            nonlocal scans
            it=original_scan(*a,**k);scans+=1;measure()
            class Scan:
                closed=False
                def __iter__(self):return iter(it)
                def close(self):
                    nonlocal scans
                    it.close()
                    if not self.closed:scans-=1;self.closed=True
            return Scan()
        def walk(o):
            while len(o.fds)<127:o.dup(o.copy)
            return original_walk(o)
        with patch.object(h,'Observer',side_effect=capture),patch.object(factory,'walk',walk),patch('os.open',side_effect=opening),patch('os.dup',side_effect=duplicate),patch('os.close',side_effect=closing),patch('os.scandir',side_effect=scanning):
            self.refused(self.observe(),'descriptor_limit')
        self.assertEqual(peak,128);self.assertEqual(observers[0].peak,128)
        self.assertFalse(owned);self.assertEqual(scans,0);self.assertFalse(observers[0].fds)

    @unittest.skipUnless(MAC,'Mac every close phase')
    def test_first_middle_last_close_errors_and_late_Stop(self):
        factory=h.Observer;original_close=os.close
        for target in (0,3,6):
            observers=[];injected=False;calls=0
            def capture(*a):o=factory(*a);observers.append(o);return o
            def close(fd):
                nonlocal injected,calls
                if observers and observers[0].payload and not injected:
                    current=calls;calls+=1
                    if current==target:
                        injected=True;self.c._stop_requested=True
                        raise OSError(errno.EINTR,'close before release')
                return original_close(fd)
            with patch.object(h,'Observer',side_effect=capture),patch('os.close',side_effect=close):
                self.refused(self.observe(),'cleanup_uncertain')
            self.assertTrue(injected);self.assertFalse(observers[0].fds);self.c._stop_requested=False

    @unittest.skipUnless(MAC,'Mac direct CLI signal')
    def test_CLI_serialization_Stop_has_exact_refusal_no_facts(self):
        import contextlib
        import io
        import signal
        raw=self.base/'private-request';raw.write_text(h.canonical(self.d));raw.chmod(0o600)
        previous=signal.getsignal(signal.SIGTERM);original=h.canonical;injected=False;output=io.StringIO()
        def canonical(v):
            nonlocal injected
            result=original(v)
            if v.get('scope')=='imported-linked-commit-copy-recheck' and v['status']!='refused' and not injected:
                injected=True;signal.raise_signal(signal.SIGTERM)
            return result
        try:
            with patch.object(h,'canonical',canonical),contextlib.redirect_stdout(output):code=h.main([str(raw)])
        finally:signal.signal(signal.SIGTERM,previous)
        self.assertEqual(code,2);v=json.loads(output.getvalue());self.refused(v,'stopped')
        self.assertEqual(output.getvalue(),original(v));self.assertFalse(output.getvalue().endswith('\n'))

    @unittest.skipUnless(MAC,'Mac protected-only metadata')
    def test_no_protected_body_reads_and_final_run_privacy(self):
        original_open=os.open;original_walk=h.Observer.walk
        def opening(name,flags,*a,**k):
            self.assertFalse(flags & (os.O_WRONLY|os.O_RDWR|os.O_CREAT|os.O_TRUNC))
            self.assertNotIn(name,('canary','index','HEAD','config','objects','gitdir','commondir','.git'))
            return original_open(name,flags,*a,**k)
        with patch('os.open',side_effect=opening):self.assertEqual(self.observe()['status'],'changed')
        count=0
        def walk(o):
            nonlocal count
            v=original_walk(o);count+=1
            if count==2:self.run.chmod(0o755)
            return v
        with patch.object(h.Observer,'walk',walk):self.refused(self.observe(),'input_changed')


    @unittest.skipUnless(MAC,'Mac retained uncertain ownership')
    def test_persistent_close_failure_attempts_every_owned_descriptor(self):
        factory=h.Observer;original_close=os.close;observers=[];failed=[];attempted=set()
        def capture(*a):o=factory(*a);observers.append(o);return o
        def close(fd):
            if observers and observers[0].payload:
                attempted.add(fd)
                if not failed:failed.append(fd)
                if fd==failed[0]:raise OSError(errno.EIO,'persistent close')
            return original_close(fd)
        try:
            with patch.object(h,'Observer',side_effect=capture),patch('os.close',side_effect=close):
                self.refused(self.observe(),'cleanup_uncertain')
            self.assertGreater(len(attempted),1);self.assertEqual(set(observers[0].fds),set(failed))
        finally:
            for fd in failed:original_close(fd)


    @unittest.skipUnless(MAC,'Mac final joint fence ordering')
    def test_last_postserialization_catalog_mutations_refuse(self):
        original=h.Observer.catalog
        for kind in ('body','source','common','run','copy','runtime-file','runtime-parent'):
            with self.subTest(kind=kind):
                fixture=Tests();fixture.setUp()
                try:
                    runtime=fixture.base/'runtime';runtime.mkdir()
                    executable=runtime/'python';executable.write_bytes(b'owned runtime identity fixture');executable.chmod(0o700)
                    fixture.d['python']=str(executable)
                    count=0;injected=False
                    def catalog(o,fd):
                        nonlocal count,injected
                        value=original(o,fd)
                        if o.payload:
                            count+=1
                            if count==sum(len(c) for _,c in o.readsets):
                                injected=True
                                if kind=='body':(fixture.copy/'zero').write_bytes(b'late body')
                                elif kind=='runtime-file':
                                    executable.rename(runtime/'old-python');executable.write_bytes(b'replaced identity')
                                elif kind=='runtime-parent':
                                    runtime.rename(fixture.base/'old-runtime');runtime.mkdir();executable.write_bytes(b'replaced parent')
                                else:
                                    target={'source':fixture.source,'common':fixture.common,'run':fixture.run,'copy':fixture.copy}[kind]
                                    target.rename(target.parent/('old-'+target.name));target.mkdir(mode=0o700)
                        return value
                    with patch.object(h.sys,'executable',str(executable)),patch.object(h.Observer,'catalog',catalog):
                        fixture.refused(fixture.observe(),'input_changed')
                    self.assertTrue(injected)
                finally:fixture.doCleanups()

    @unittest.skipUnless(MAC,'Mac mixed final fence and cleanup')
    def test_late_body_change_close_error_Stop_uncertainty_wins(self):
        original_catalog=h.Observer.catalog;original_close=os.close;factory=h.Observer
        count=0;mutated=False;interrupted=False;observers=[]
        def capture(*a):o=factory(*a);observers.append(o);return o
        def catalog(o,fd):
            nonlocal count,mutated
            value=original_catalog(o,fd)
            if o.payload:
                count+=1
                if count==sum(len(c) for _,c in o.readsets):
                    mutated=True;(self.copy/'zero').write_bytes(b'late body')
            return value
        def close(fd):
            nonlocal interrupted
            if mutated and not interrupted:
                interrupted=True;original_close(fd);self.c._stop_requested=True
                raise OSError(errno.EINTR,'released close after late mutation')
            return original_close(fd)
        with patch.object(h,'Observer',side_effect=capture),patch.object(factory,'catalog',catalog),patch('os.close',side_effect=close):
            self.refused(self.observe(),'cleanup_uncertain')
        self.assertTrue(mutated);self.assertTrue(interrupted);self.assertFalse(observers[0].fds)


    @unittest.skipUnless(MAC,'Mac standard framework runtime')
    def test_standard_framework_python_identity_allowed(self):
        executable=str(Path(sys.executable).resolve())
        if '.framework/' not in executable:self.skipTest('Current trusted Python is not a framework installation')
        self.d['python']=executable
        self.assertEqual(h.request(h.canonical(self.d))['python'],executable)
        self.assertEqual(self.observe()['status'],'changed')
        self.d['destination']=str(self.base/'forbidden.framework')
        self.d['copy_path']=self.d['destination']+'/'+self.d['run_name']+'/source-'+self.d['commit']
        with self.assertRaises(ValueError):h.request(h.canonical(self.d))



class ResponseCompatibilityTests(unittest.TestCase):
    def test_default_observer_response_is_byte_identical_without_io(self):
        data = dict(recheck_id='1'*32, root='/source', metadata_root='/common/worktrees/owned',
                    common_root='/common', python='/trusted/python', copy_path='/output/run/source',
                    copy_history_sha256='2'*64, copy_request_sha256='3'*64,
                    copy_receipt_sha256='4'*64, copy_attempt_id='5'*32, commit='6'*40,
                    tree='7'*40, expected_fingerprint='8'*64, manifest_files=1,
                    manifest_directories=2, expected_bytes=3)
        observer = h.Observer(data, object())
        facts = dict(observed_tree=data['tree'], observed_fingerprint=data['expected_fingerprint'],
                     files=1, directories=2, bytes=3, descriptor_peak=4)
        for reason, observed in [('stopped', None), ('cleanup_uncertain', None),
                                 (None, facts), (None, {**facts, 'observed_fingerprint':'9'*64})]:
            with self.subTest(reason=reason, facts=observed), patch.object(h, 'timestamp', return_value='fixed'):
                expected = h.response(data, observer.digest, reason=reason, facts=observed)
                actual = observer.response(reason=reason, facts=observed)
                self.assertEqual(h.canonical(actual).encode(), h.canonical(expected).encode())
                self.assertEqual(actual['recheck_profile'], h.PROFILE)
        self.assertEqual(observer.fds, {})
        self.assertEqual(observer.scans, set())


if __name__=='__main__':unittest.main()
