# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned linked-output fixtures. No Git, original-body or repository commands."""
import errno
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
from unittest.mock import patch
import imported_linked_commit_edit as edit
import imported_linked_commit_copy_recheck as reader
import test_imported_linked_commit_copy_recheck as owned_fixture
MAC=sys.platform=='darwin'


class EditTests(unittest.TestCase):
    def setUp(self):
        self.fixture=owned_fixture.Tests();self.fixture.setUp();self.addCleanup(self.fixture.doCleanups)
        self.f=self.fixture;self.c=self.f.c
        for name in ('prepare','write_blob','read_git','git_storage_directories','selected_baseline','compare_candidate'):
            setattr(self.c,name,lambda *a,**k:(_ for _ in ()).throw(AssertionError('Forbidden legacy entry')))
        self.destination=self.f.base/'proposed';self.destination.mkdir();(self.destination/'prior').write_bytes(b'keep earlier output')

    def data(self,before=None,replacement='\ufeff// proposed\r\n',path='lib/main.dart'):
        selected=self.f.copy/path
        if before is not None:selected.write_bytes(before)
        before=selected.read_bytes()
        if MAC:
            value=reader.observe(reader.canonical(self.f.d),self.c)
            self.assertEqual(value['status'],'changed',value)
        else:
            files={p.relative_to(self.f.copy).as_posix():('100755' if p.stat().st_mode&0o100 else '100644',p.read_bytes()) for p in self.f.copy.rglob('*') if p.is_file()}
            dirs={''}|{p.relative_to(self.f.copy).as_posix() for p in self.f.copy.rglob('*') if p.is_dir()}
            value=edit.expected_facts(files,dirs)
        manifest=[]
        for p in self.f.copy.rglob('*'):
            if p.is_file():
                body=p.read_bytes();manifest.append(dict(git_blob=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).hexdigest(),
                    mode='100755' if p.stat().st_mode&0o100 else '100644',path=p.relative_to(self.f.copy).as_posix()))
        manifest.sort(key=lambda f:f['path'])
        d=dict(version=1,scope='imported-linked-commit-edit-request',edit_profile=edit.PROFILE,root=str(self.f.source),
            metadata_root=str(self.f.private),common_root=str(self.f.common),python=sys.executable,
            original_destination=str(self.f.dest),original_run=self.f.run.name,source_copy=str(self.f.copy),destination=str(self.destination),
            attempt_id='a'*32,commit='a'*40,tree=value['observed_tree'],manifest_sha256=hashlib.sha256(json.dumps(manifest,sort_keys=True,separators=(',',':')).encode()).hexdigest(),
            manifest_files=value['files'],manifest_directories=value['directories'],original_bytes=value['bytes'],
            expected_proposed_bytes=value['bytes']-len(before)+len(replacement.encode()),
            **{k:'b'*64 for k in ('copy_history_sha256','copy_request_sha256','copy_receipt_sha256','recheck_request_sha256',
                'recheck_observation_sha256','source_request_sha256','source_record_sha256','context_sha256','plan_sha256','proposal_sha256','proposal_history_sha256')},
            copy_attempt_id='c'*32,recheck_id='d'*32,expected_source_fingerprint=value['observed_fingerprint'],path=path,before_mode='100755' if selected.stat().st_mode&0o100 else '100644',
            before_git_blob=hashlib.sha1(b'blob '+str(len(before)).encode()+b'\0'+before).hexdigest(),before_sha256=hashlib.sha256(before).hexdigest(),
            before_byte_length=len(before),replacement=replacement,after_sha256=hashlib.sha256(replacement.encode()).hexdigest(),after_byte_length=len(replacement.encode()),
            source_verified=False,original_mutation_authorized=False,execution_authorized=False)
        return {k:d[k] for k in edit.KEYS}

    def execute(self,d,cls=None):
        with patch('subprocess.Popen',side_effect=AssertionError('No child execution')):
            if cls:
                with patch.object(edit,'attempt_class',return_value=cls):return edit.prepare(edit.canonical(d),self.c,reader)
            return edit.prepare(edit.canonical(d),self.c,reader)

    def refused(self,v,reason=None):
        self.assertEqual(v['status'],'refused',v)
        if reason:self.assertEqual(v['reason'],reason,v)
        self.assertTrue(all(v[k] is None for k in edit.FACTS),v)

    def pending(self,v):
        self.assertIsNotNone(v['run_name']);self.assertTrue((self.destination/v['run_name']/edit.PENDING).exists())

    @unittest.skipUnless(MAC,'Mac exclusive linked writer')
    def test_complete_separate_output_preserves_originals_binary_empty_modes(self):
        d=self.data();before={p:p.read_bytes() for p in self.f.base.rglob('*') if p.is_file()}
        value=self.execute(d);self.assertEqual(value['status'],'prepared',value)
        output=Path(value['copy_path']);self.assertEqual((output/'lib/main.dart').read_bytes(),d['replacement'].encode())
        self.assertEqual((output/'data.bin').read_bytes(),b'\0\xff\r\n');self.assertTrue((output/'data.bin').stat().st_mode&0o100)
        self.assertTrue((output/'empty').is_dir());self.assertEqual((output/'zero').read_bytes(),b'')
        self.assertFalse((output.parent/edit.PENDING).exists());self.assertEqual(value['changed_files'],1)
        self.assertEqual(self.c.scan_candidate(output)[0],value['fingerprint'])
        for p,body in before.items():self.assertEqual(p.read_bytes(),body)

    @unittest.skipUnless(MAC,'Mac empty replacement')
    def test_empty_and_empty_before_and_format_refusals_preflight(self):
        d=self.data(b'plain','');v=self.execute(d);self.assertEqual(v['status'],'prepared',v)
        self.assertEqual((Path(v['copy_path'])/'lib/main.dart').read_bytes(),b'');self.assertEqual(v['files'],3)
        d=self.data(b'', 'new');self.assertEqual(self.execute(d)['status'],'prepared')
        for before,after in ((b'\xef\xbb\xbfplain',''),(b'// Copyright Owned\r\nold','new'),(b'noop','noop')):
            d=self.data(before,after);count=len(list(self.destination.iterdir()));v=self.execute(d)
            self.refused(v,'input_changed');self.assertIsNone(v['run_name']);self.assertEqual(len(list(self.destination.iterdir())),count)
        header='\ufeff// SPDX-License-Identifier: MPL-2.0\r\n// Copyright Owned\r\n'
        d=self.data((header+'old').encode(),header+'new');self.assertEqual(self.execute(d)['status'],'prepared')

    @unittest.skipUnless(MAC,'Mac strict and preflight facts')
    def test_strict_wire_and_stale_facts_before_run(self):
        d=self.data();raw=edit.canonical(d)
        for changes in ({'version':True},{'extra':0},{'before_byte_length':True},{'path':'../bad.dart'},
                        {'destination':str(self.f.run)},{'attempt_id':'0'*32},{'after_sha256':'f'*64}):
            with self.assertRaises(ValueError):edit.request(edit.canonical({**d,**changes}),reader)
        with self.assertRaises(ValueError):edit.request(json.dumps(d,indent=2),reader)
        with self.assertRaises(ValueError):edit.request(raw[:-1]+',"version":1}',reader)
        for changes in ({'manifest_sha256':'f'*64},{'before_git_blob':'f'*40},{'before_sha256':'f'*64},{'tree':'f'*40}):
            v=self.execute({**d,**changes});self.refused(v,'input_changed');self.assertIsNone(v['run_name'])

    @unittest.skipUnless(MAC,'Mac original marker fences')
    def test_all_original_markers_links_and_destination_alias(self):
        d=self.data()
        for name in (*reader.MARKERS,edit.PENDING):
            p=self.f.run/name;p.symlink_to('missing');v=self.execute(d);self.refused(v,'pending_copy');self.assertIsNone(v['run_name']);p.unlink()
        alias=self.f.base/'alias';alias.symlink_to(self.destination,target_is_directory=True)
        v=self.execute({**d,'destination':str(alias)});self.refused(v);self.assertIsNone(v['run_name'])

    @unittest.skipUnless(MAC,'Mac exclusive publication')
    def test_run_and_ready_collisions_preserved(self):
        d=self.data();collision=self.destination/'asg-self-candidate-1234abcd';collision.mkdir();(collision/'keep').write_bytes(b'keep')
        with patch.object(edit.secrets,'token_hex',return_value='1234abcd'):v=self.execute(d)
        self.refused(v);self.assertIsNone(v['run_name']);self.assertEqual((collision/'keep').read_bytes(),b'keep')
        cls=edit.attempt_class(reader);original=cls.publish
        def publish(o):
            (o.output_run/('source-'+d['commit'])).mkdir();return original(o)
        with patch.object(cls,'publish',publish):v=self.execute(d,cls)
        self.refused(v);self.pending(v)

    @unittest.skipUnless(MAC,'Mac Stop and close')
    def test_Stop_after_publish_and_final_close_uncertainty_restore_marker(self):
        d=self.data();cls=edit.attempt_class(reader);original=cls.publish
        def publish(o):original(o);self.c._stop_requested=True
        with patch.object(cls,'publish',publish):v=self.execute(d,cls)
        self.refused(v,'stopped');self.pending(v);self.c._stop_requested=False
        observers=[];original_init=cls.__init__;original_close=os.close;injected=False
        def capture(o,*a):original_init(o,*a);observers.append(o)
        def close(fd):
            nonlocal injected
            if observers and observers[0].marker_removed and fd==observers[0].output_run_fd and not injected:
                injected=True;original_close(fd);self.c._stop_requested=True;raise OSError(errno.EINTR,'released final close')
            return original_close(fd)
        with patch.object(cls,'__init__',capture),patch('os.close',side_effect=close):v=self.execute(d,cls)
        self.refused(v,'cleanup_uncertain');self.pending(v);self.assertFalse(observers[0].fds)

    @unittest.skipUnless(MAC,'Mac cross-root final fences')
    def test_stage_catalog_mutating_original_and_serialization_mutation_refuse(self):
        d=self.data();cls=edit.attempt_class(reader);original=cls.catalog;changed=False
        def catalog(o,fd):
            nonlocal changed
            value=original(o,fd)
            if o.output_run is not None and not changed:
                changed=True;(self.f.copy/'zero').write_bytes(b'changed during stage catalog')
            return value
        with patch.object(cls,'catalog',catalog):v=self.execute(d,cls)
        self.refused(v,'input_changed');self.pending(v)
        d=self.data();original=edit.canonical;changed=False
        def canonical(value):
            nonlocal changed
            result=original(value)
            if value.get('scope')=='imported-linked-commit-edit' and value['status']=='prepared' and not changed:
                changed=True;(self.f.copy/'zero').write_bytes(b'late body')
            return result
        with patch.object(edit,'canonical',canonical):v=self.execute(d)
        self.refused(v,'input_changed');self.pending(v)

    @unittest.skipUnless(MAC or sys.platform.startswith('linux'),'Owned isolated POSIX CLI')
    def test_isolated_three_asset_cli_exact_no_newline(self):
        d=self.data();bundle=self.f.base/'bundle';bundle.mkdir()
        for name in ('imported_linked_commit_edit.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py'):
            shutil.copyfile(Path(__file__).with_name(name),bundle/name)
        payload=self.f.base/'request.json';payload.write_text(edit.canonical(d));payload.chmod(0o600)
        result=subprocess.run([sys.executable,'-I','-S','-B',str(bundle/'imported_linked_commit_edit.py'),str(payload)],capture_output=True,timeout=10)
        self.assertEqual(result.returncode,0 if MAC else 2,result.stderr);self.assertFalse(result.stdout.endswith(b'\n'))
        value=json.loads(result.stdout);self.assertEqual(value['status'],'prepared' if MAC else 'refused')
        if not MAC:self.refused(value,'unsupported_host')
        self.assertEqual(result.stdout.decode(),edit.canonical(value))
        self.assertFalse((bundle/'__pycache__').exists())

    def test_nonMac_refuses_before_acquire_and_invalid_wire_preIO(self):
        d=self.data();cls=edit.attempt_class(reader)
        with patch.object(edit.sys,'platform','linux'),patch.object(cls,'acquire',side_effect=AssertionError('No IO')):
            self.refused(self.execute(d,cls),'unsupported_host')
        with patch('os.open',side_effect=AssertionError('No IO')):
            with self.assertRaises(ValueError):self.execute({**d,'version':True})

    @unittest.skipUnless(MAC,'Mac natural aggregate cap')
    def test_natural_adjusted_budget_before_run_exact_and_over(self):
        self.f.clear();(self.f.copy/'lib').mkdir();(self.f.copy/'lib/main.dart').write_bytes(b'a')
        for i in range(7):(self.f.copy/str(i)).write_bytes(b'x'*32768)
        (self.f.copy/'tail').write_bytes(b'x'*32767)
        d=self.data(replacement='b');self.assertEqual(d['original_bytes'],262144)
        self.assertEqual(self.execute(d)['bytes'],262144)
        count=len(list(self.destination.iterdir()));d=self.data(replacement='bb')
        with self.assertRaises(ValueError):self.execute(d)
        self.assertEqual(len(list(self.destination.iterdir())),count)
        d=self.data(replacement='b');(self.f.copy/'0').write_bytes(b'x'*32769)
        self.refused(self.execute(d),'output_limit')

    @unittest.skipUnless(MAC,'Mac root inclusive namespace bounds')
    def test_root_inclusive_depth_empty_DAG_and_namespace_caps(self):
        d=self.data();(self.f.copy/'empty/a').mkdir();(self.f.copy/'other').mkdir();(self.f.copy/'other/a').mkdir()
        p=self.f.copy
        for _ in range(15):p=p/'d';p.mkdir()
        d=self.data();v=self.execute(d);self.assertEqual(v['status'],'prepared',v)
        output=Path(v['copy_path']);self.assertTrue((output/'empty/a').is_dir());self.assertTrue((output/'other/a').is_dir())
        (p/'over').mkdir();v=self.execute(d);self.refused(v,'invalid_output');self.assertIsNone(v['run_name'])
        shutil.rmtree(self.f.copy/'d');d=self.data()
        for i in range(129):(self.f.copy/('dir'+str(i))).mkdir()
        v=self.execute(d);self.refused(v,'output_limit');self.assertIsNone(v['run_name'])

    @unittest.skipUnless(MAC,'Mac independent OS ledger')
    def test_actual_OS_ledger_normal_and_128_final_publication_fence(self):
        d=self.data();opening0,dup0,close0,scan0=os.open,os.dup,os.close,os.scandir
        for fill in (False,True):
            owned=set();scans=0;peak=0;attempts=[];cls=edit.attempt_class(reader);init0=cls.__init__;publish0=cls.publish
            def init(o,*a):init0(o,*a);attempts.append(o)
            def measure():
                nonlocal peak
                peak=max(peak,len(owned)+scans)
            def opening(*a,**k):fd=opening0(*a,**k);owned.add(fd);measure();return fd
            def dup(fd):child=dup0(fd);owned.add(child);measure();return child
            def close(fd):close0(fd);owned.discard(fd)
            def scan(*a,**k):
                nonlocal scans
                it=scan0(*a,**k);scans+=1;measure()
                class Scan:
                    closed=False
                    def __iter__(self):return iter(it)
                    def close(self):
                        nonlocal scans
                        it.close()
                        if not self.closed:scans-=1;self.closed=True
                return Scan()
            def publish(o):
                publish0(o)
                if fill:
                    while len(o.fds)+len(o.scans)<127:o.dup(o.copy)
            with patch.object(cls,'__init__',init),patch.object(cls,'publish',publish),patch('os.open',side_effect=opening),patch('os.dup',side_effect=dup),patch('os.close',side_effect=close),patch('os.scandir',side_effect=scan):
                v=self.execute(d,cls)
            self.assertFalse(owned);self.assertEqual(scans,0);self.assertFalse(attempts[0].fds)
            if fill:self.refused(v,'descriptor_limit');self.pending(v);self.assertEqual(peak,128)
            else:self.assertEqual(v['status'],'prepared',v);self.assertEqual(v['descriptor_peak'],peak)
            self.assertEqual(attempts[0].peak,peak)

    @unittest.skipUnless(MAC,'Mac acquired descriptor failures')
    def test_open_dup_and_stage_file_fstat_failures_close_owned_FDs(self):
        d=self.data();fstat0=os.fstat;dup0=os.dup
        for phase in ('open','dup','stage'):
            cls=edit.attempt_class(reader);init0=cls.__init__;write0=cls.write_file;attempts=[];failed=[];duplicated=[];armed=False
            def init(o,*a):init0(o,*a);attempts.append(o)
            def duplicate(fd):value=dup0(fd);duplicated.append(value);return value
            def write(o,parent,name,*a):
                nonlocal armed
                if name!=edit.PENDING:armed=True
                return write0(o,parent,name,*a)
            def fstat(fd):
                if attempts and fd in attempts[0].fds and attempts[0].fds[fd] is None and not failed:
                    if phase=='open' or phase=='dup' and fd in duplicated or phase=='stage' and armed:
                        failed.append(fd);raise OSError(errno.EIO,'acquired identity')
                return fstat0(fd)
            with patch.object(cls,'__init__',init),patch.object(cls,'write_file',write),patch('os.dup',side_effect=duplicate),patch('os.fstat',side_effect=fstat):v=self.execute(d,cls)
            self.assertEqual(len(failed),1);self.refused(v,'cleanup_uncertain');self.assertFalse(attempts[0].fds)
            with self.assertRaises(OSError) as closed:fstat0(failed[0])
            self.assertEqual(closed.exception.errno,errno.EBADF)
            if phase=='stage':self.pending(v)

    @unittest.skipUnless(MAC,'Mac global last-catalog fences')
    def test_last_postserialization_catalog_original_ready_root_runtime_changes(self):
        for kind in ('original-body','ready-body','original-root','ready-root','source-root','runtime'):
            fixture=EditTests();fixture.setUp()
            try:
                d=fixture.data();runtime=fixture.f.base/'runtime';runtime.mkdir();executable=runtime/'python';executable.write_bytes(b'owned identity')
                d['python']=str(executable);cls=edit.attempt_class(reader);catalog0=cls.catalog;count=0;changed=False
                def catalog(o,fd):
                    nonlocal count,changed
                    value=catalog0(o,fd)
                    if o.payload:
                        count+=1
                        if count==sum(len(c) for group in o.groups for _,c in group['sets']):
                            changed=True
                            if kind=='original-body':(fixture.f.copy/'zero').write_bytes(b'late original')
                            elif kind=='ready-body':(Path(o.output['path'])/'zero').write_bytes(b'late output')
                            elif kind=='runtime':executable.rename(runtime/'old');executable.write_bytes(b'changed runtime')
                            else:
                                target={'original-root':fixture.f.copy,'ready-root':Path(o.output['path']),'source-root':fixture.f.source}[kind]
                                target.rename(target.parent/('old-'+target.name));target.mkdir(mode=0o700)
                    return value
                with patch.object(reader.sys,'executable',str(executable)),patch.object(cls,'catalog',catalog):v=fixture.execute(d,cls)
                self.assertTrue(changed);fixture.refused(v,'input_changed');fixture.pending(v)
            finally:fixture.doCleanups()

    @unittest.skipUnless(MAC,'Mac final marker uncertainty')
    def test_unlink_uncertainty_and_marker_restore_failure_suppress_facts(self):
        d=self.data();unlink0,open0,close0=os.unlink,os.open,os.close
        for phase in ('unlink-after-effect','restore-failure'):
            cls=edit.attempt_class(reader);init0=cls.__init__;attempts=[];injected=False
            def init(o,*a):init0(o,*a);attempts.append(o)
            def unlink(name,*a,**k):
                nonlocal injected
                value=unlink0(name,*a,**k)
                if name==edit.PENDING and phase=='unlink-after-effect' and not injected:
                    injected=True;raise OSError(errno.EIO,'uncertain unlink after effect')
                return value
            def close(fd):
                nonlocal injected
                if attempts and attempts[0].marker_removed and fd==attempts[0].output_run_fd and phase=='restore-failure' and not injected:
                    injected=True;close0(fd);self.c._stop_requested=True;raise OSError(errno.EINTR,'released final close')
                return close0(fd)
            def opening(name,flags,*a,**k):
                if attempts and attempts[0].restoring and name==edit.PENDING and flags&os.O_CREAT:raise OSError(errno.EIO,'cannot restore pending')
                return open0(name,flags,*a,**k)
            with patch.object(cls,'__init__',init),patch('os.unlink',side_effect=unlink),patch('os.close',side_effect=close),patch('os.open',side_effect=opening if phase=='restore-failure' else open0):v=self.execute(d,cls)
            self.assertTrue(injected);self.refused(v,'cleanup_uncertain');self.assertIsNotNone(v['run_name'])
            self.assertTrue((self.destination/v['run_name']/('source-'+d['commit'])).is_dir());self.c._stop_requested=False
            if phase=='unlink-after-effect':self.pending(v)
            else:self.assertFalse((self.destination/v['run_name']/edit.PENDING).exists())


    @unittest.skipUnless(MAC,'Mac known rename readset transition')
    def test_same_byte_stage_file_replacement_during_publication_refuses(self):
        d=self.data();rename0=self.c.exclusive_rename
        def rename(fd,source,target):
            value=rename0(fd,source,target)
            run=next(p for p in self.destination.iterdir() if p.is_dir())
            selected=run/target/'lib/main.dart';body=selected.read_bytes();selected.unlink();selected.write_bytes(body)
            return value
        self.c.exclusive_rename=rename
        v=self.execute(d);self.refused(v,'input_changed');self.pending(v)


    @unittest.skipUnless(MAC,'Mac natural full namespace limits')
    def test_exact_2048_files_128_directories_and_one_over(self):
        for i in range(2045):(self.f.copy/('file'+str(i))).write_bytes(b'')
        d=self.data();self.assertEqual(d['manifest_files'],2048)
        self.assertEqual(self.execute(d)['status'],'prepared')
        (self.f.copy/'over').write_bytes(b'');v=self.execute(d);self.refused(v,'output_limit');self.assertIsNone(v['run_name'])
        for p in tuple(self.f.copy.iterdir()):
            if p.name.startswith('file') or p.name=='over':p.unlink()
        for i in range(125):(self.f.copy/('dir'+str(i))).mkdir()
        d=self.data();self.assertEqual(d['manifest_directories'],128)
        self.assertEqual(self.execute(d)['directories'],128)
        (self.f.copy/'one-more').mkdir();v=self.execute(d);self.refused(v,'output_limit');self.assertIsNone(v['run_name'])

    @unittest.skipUnless(MAC,'Mac text and literal bytes caps')
    def test_exact_text_bytes_lines_and_one_over_before_allocation(self):
        for after in ('x'*16384,'\n'*500):
            d=self.data(b'plain',after);self.assertEqual(self.execute(d)['status'],'prepared')
        count=len(list(self.destination.iterdir()))
        for after in ('x'*16385,'\n'*501):
            d=self.data(b'plain',after)
            with self.assertRaises(ValueError):self.execute(d)
        self.assertEqual(len(list(self.destination.iterdir())),count)

    @unittest.skipUnless(MAC,'Mac shared deadline and retained cleanup')
    def test_deadline_and_every_close_phase_uncertainty(self):
        d=self.data();cls=edit.attempt_class(reader);preflight0=cls.preflight
        def preflight(o):preflight0(o);o.deadline=0
        with patch.object(cls,'preflight',preflight):v=self.execute(d,cls)
        self.refused(v,'deadline');self.assertIsNone(v['run_name'])
        close0=os.close
        for target in (0,3,8):
            cls=edit.attempt_class(reader);init0=cls.__init__;attempts=[];count=0;injected=False
            def init(o,*a):init0(o,*a);attempts.append(o)
            def close(fd):
                nonlocal count,injected
                if attempts and attempts[0].payload and not injected:
                    current=count;count+=1
                    if current==target:
                        injected=True;self.c._stop_requested=True;raise OSError(errno.EINTR,'before close')
                return close0(fd)
            with patch.object(cls,'__init__',init),patch('os.close',side_effect=close):v=self.execute(d,cls)
            self.assertTrue(injected);self.refused(v,'cleanup_uncertain');self.pending(v);self.assertFalse(attempts[0].fds)
            self.c._stop_requested=False

    @unittest.skipUnless(MAC,'Mac late CLI serialization Stop')
    def test_direct_CLI_serialization_SIGTERM_exact_refusal(self):
        import contextlib
        import io
        import signal
        d=self.data();payload=self.f.base/'private-request';payload.write_text(edit.canonical(d));payload.chmod(0o600)
        canonical0=edit.canonical;previous=signal.getsignal(signal.SIGTERM);stream=io.StringIO();injected=False
        def canonical(value):
            nonlocal injected
            result=canonical0(value)
            if value.get('scope')=='imported-linked-commit-edit' and value['status']=='prepared' and not injected:
                injected=True;signal.raise_signal(signal.SIGTERM)
            return result
        try:
            with patch.object(edit,'canonical',canonical),contextlib.redirect_stdout(stream):code=edit.main([str(payload)])
        finally:signal.signal(signal.SIGTERM,previous)
        v=json.loads(stream.getvalue());self.assertEqual(code,2);self.refused(v,'stopped');self.pending(v)
        self.assertEqual(stream.getvalue(),canonical0(v));self.assertFalse(stream.getvalue().endswith('\n'))


    @unittest.skipUnless(MAC,'Mac stage creation parent admission')
    def test_run_relocated_during_marker_write_never_creates_stage_in_protected_storage(self):
        d=self.data();cls=edit.attempt_class(reader);write0=cls.write_file;mkdir0=os.mkdir
        moved=self.f.source/'moved-output';injected=False;stage_writes=[]
        def write(o,parent,name,body,mode):
            nonlocal injected
            value=write0(o,parent,name,body,mode)
            if name==edit.PENDING and not injected:
                injected=True;Path(o.output_run).rename(moved)
            return value
        def mkdir(name,*a,**k):
            if injected and name=='incomplete':stage_writes.append(name)
            return mkdir0(name,*a,**k)
        with patch.object(cls,'write_file',write),patch('os.mkdir',side_effect=mkdir):v=self.execute(d,cls)
        self.assertTrue(injected);self.refused(v)
        self.assertEqual(stage_writes,[])
        self.assertFalse((moved/'incomplete').exists())
        self.assertTrue((moved/edit.PENDING).exists())

    @unittest.skipUnless(MAC,'Mac final original and ready root catalog fences')
    def test_original_or_ready_root_membership_during_last_catalog_refuses(self):
        for side in ('original','ready'):
            for kind in ('file-add','directory-add','file-remove','directory-remove'):
                d=self.data();cls=edit.attempt_class(reader);validate0=cls.validate_all;catalog0=cls.catalog;injected=False
                def validate(o):o.final_catalog_count=0;return validate0(o)
                def catalog(o,fd):
                    nonlocal injected
                    value=catalog0(o,fd)
                    if o.payload:
                        o.final_catalog_count+=1
                        if o.final_catalog_count==sum(len(c)for g in o.groups for _,c in g['sets'])and not injected:
                            injected=True;root=self.f.copy if side=='original'else Path(o.output['path'])
                            if kind=='file-add':(root/'late').write_bytes(b'late')
                            elif kind=='directory-add':(root/'late').mkdir()
                            elif kind=='file-remove':(root/'zero').unlink()
                            else:(root/'empty').rmdir()
                    return value
                with patch.object(cls,'validate_all',validate),patch.object(cls,'catalog',catalog):v=self.execute(d,cls)
                self.assertTrue(injected);self.refused(v,'input_changed');self.pending(v)
                self.assertTrue(self.f.copy.exists())
                if side=='original':
                    if (self.f.copy/'late').is_dir():(self.f.copy/'late').rmdir()
                    elif (self.f.copy/'late').exists():(self.f.copy/'late').unlink()
                    if kind=='file-remove':(self.f.copy/'zero').write_bytes(b'')
                    if kind=='directory-remove':(self.f.copy/'empty').mkdir()

    @unittest.skipUnless(MAC,'Mac root catalog fence after final entries')
    def test_ready_root_membership_during_final_entry_refuses(self):
        d=self.data();cls=edit.attempt_class(reader);validate0=cls.validate_all;catalog0=cls.catalog;entry0=cls.group_entry;injected=False
        def validate(o):o.final_catalog_count=0;return validate0(o)
        def catalog(o,fd):
            value=catalog0(o,fd)
            if o.payload:o.final_catalog_count+=1
            return value
        def entry(o,group,relative,directory=False):
            nonlocal injected
            fd=entry0(o,group,relative,directory)
            if o.payload and not directory and o.final_catalog_count==sum(len(c)for g in o.groups for _,c in g['sets'])and not injected:
                injected=True;(Path(o.output['path'])/'late-entry').write_bytes(b'late')
            return fd
        with patch.object(cls,'validate_all',validate),patch.object(cls,'catalog',catalog),patch.object(cls,'group_entry',entry):v=self.execute(d,cls)
        self.assertTrue(injected);self.refused(v,'input_changed');self.pending(v)

    @unittest.skipUnless(MAC,'Mac newly allocated run identity')
    def test_replaced_destination_after_mkdir_refuses_before_marker_write(self):
        d=self.data();cls=edit.attempt_class(reader);mkdir0=os.mkdir;changed=False;old=self.f.base/'old-proposed'
        def mkdir(name,*a,**k):
            nonlocal changed
            value=mkdir0(name,*a,**k)
            if isinstance(name,str) and name.startswith('asg-self-candidate-') and not changed:
                changed=True;self.destination.rename(old);self.destination.mkdir();(self.destination/name).mkdir(mode=0o700)
            return value
        with patch('os.mkdir',side_effect=mkdir),patch.object(cls,'write_file',side_effect=AssertionError('No marker/body write before identity')):
            v=self.execute(d,cls)
        self.assertTrue(changed);self.refused(v,'input_changed')
        self.assertFalse(list(old.rglob(edit.PENDING)));self.assertFalse(list(self.destination.rglob(edit.PENDING)))


    @unittest.skipUnless(MAC,'Mac uncertain preflight is not write admission')
    def test_confirmed_close_error_during_preflight_never_allocates_run(self):
        d=self.data();close0=os.close;injected=False
        def close(fd):
            nonlocal injected
            close0(fd)
            if not injected:injected=True;raise OSError(errno.EINTR,'released preflight close')
        with patch('os.close',side_effect=close):v=self.execute(d)
        self.assertTrue(injected);self.refused(v,'cleanup_uncertain');self.assertIsNone(v['run_name'])
        self.assertEqual([p.name for p in self.destination.iterdir()],['prior'])


    @unittest.skipUnless(MAC,'Mac typed selected path compatibility')
    def test_hyphen_and_period_selected_components_supported(self):
        path='lib/my-file.test.dart';(self.f.copy/'lib/main.dart').rename(self.f.copy/path)
        d=self.data(path=path);v=self.execute(d);self.assertEqual(v['status'],'prepared',v)
        self.assertEqual((Path(v['copy_path'])/path).read_bytes(),d['replacement'].encode())
        for invalid in ('lib/../bad.dart','Lib/main.dart','lib/.hidden.dart','lib/space name.dart'):
            with self.assertRaises(ValueError):edit.request(edit.canonical({**d,'path':invalid}),reader)


    @unittest.skipUnless(MAC,'Mac retained uncertain close ownership')
    def test_persistent_close_attempts_all_others_and_retains_charge(self):
        d=self.data();cls=edit.attempt_class(reader);init0=cls.__init__;close0=os.close;attempts=[];failed=[];tried=set()
        def init(o,*a):init0(o,*a);attempts.append(o)
        def close(fd):
            if attempts and attempts[0].payload:
                tried.add(fd)
                if not failed:failed.append(fd)
                if fd==failed[0]:raise OSError(errno.EIO,'persistent owned close')
            return close0(fd)
        try:
            with patch.object(cls,'__init__',init),patch('os.close',side_effect=close):v=self.execute(d,cls)
            self.refused(v,'cleanup_uncertain');self.pending(v)
            self.assertGreater(len(tried),1);self.assertEqual(set(attempts[0].fds),set(failed))
            with self.assertRaises(reader.Refusal):attempts[0].dup(attempts[0].output_run_fd)
        finally:
            for fd in failed:close0(fd)

    @unittest.skipUnless(MAC,'Mac scanner close acquisition domain')
    def test_scandir_close_error_stops_before_output_run(self):
        d=self.data();scan0=os.scandir;injected=False;attempts=[];cls=edit.attempt_class(reader);init0=cls.__init__
        def init(o,*a):init0(o,*a);attempts.append(o)
        def scan(*a,**k):
            it=scan0(*a,**k)
            class Scan:
                def __iter__(self):return iter(it)
                def close(self):
                    nonlocal injected
                    it.close()
                    if not injected:injected=True;raise OSError(errno.EINTR,'released scanner close')
            return Scan()
        with patch.object(cls,'__init__',init),patch('os.scandir',side_effect=scan):v=self.execute(d,cls)
        self.assertTrue(injected);self.refused(v,'cleanup_uncertain');self.assertIsNone(v['run_name'])
        self.assertFalse(attempts[0].fds);self.assertFalse(attempts[0].scans)


    @unittest.skipUnless(MAC,'Mac selected executable format preservation')
    def test_selected_executable_mode_and_framework_interpreter(self):
        (self.f.copy/'lib/main.dart').chmod(0o700);d=self.data();d['python']=str(Path(sys.executable).resolve())
        v=self.execute(d);self.assertEqual(v['status'],'prepared',v)
        self.assertTrue((Path(v['copy_path'])/'lib/main.dart').stat().st_mode&0o100)
        self.assertEqual((v['selected_mode'],v['executable_changes']),('100755',0))
        v=self.execute({**d,'before_mode':'100644'});self.refused(v,'input_changed');self.assertIsNone(v['run_name'])


    @unittest.skipUnless(MAC,'Mac stage ownership before body writes')
    def test_replaced_nonempty_stage_refuses_before_any_body_write(self):
        d=self.data();cls=edit.attempt_class(reader);mkdir0=os.mkdir;write0=cls.write_file;attempts=[];init0=cls.__init__;changed=False
        def init(o,*a):init0(o,*a);attempts.append(o)
        def mkdir(name,*a,**k):
            nonlocal changed
            value=mkdir0(name,*a,**k)
            if name=='incomplete' and not changed:
                changed=True;stage=attempts[0].output_run/'incomplete';stage.rename(stage.parent/'old-incomplete');stage.mkdir()
                (stage/'foreign-canary').write_bytes(b'keep')
            return value
        def write(o,parent,name,*a):
            if name!=edit.PENDING:raise AssertionError('No body writes to replaced stage')
            return write0(o,parent,name,*a)
        with patch.object(cls,'__init__',init),patch.object(cls,'write_file',write),patch('os.mkdir',side_effect=mkdir):v=self.execute(d,cls)
        self.assertTrue(changed);self.refused(v,'input_changed');self.pending(v)
        self.assertEqual((self.destination/v['run_name']/'incomplete/foreign-canary').read_bytes(),b'keep')


    @unittest.skipUnless(MAC,'Mac protected inode before each body write')
    def test_protected_source_root_moved_into_stage_parent_never_receives_file(self):
        d=self.data();cls=edit.attempt_class(reader);write0=cls.write_file;changed=False;target=None
        def write(o,parent,name,*a):
            nonlocal changed,target
            if name=='main.dart' and not changed:
                changed=True;target=Path(o.output['path'])/'lib';target.rmdir();self.f.source.rename(target)
                # Reacquire the replaced literal parent to model the boundary race
                # before the writer's own parent validation; preserve ledger charge.
                replacement=o.group_entry(o.output,b'lib',True)
                try:return write0(o,replacement,name,*a)
                finally:o.close(replacement)
            return write0(o,parent,name,*a)
        with patch.object(cls,'write_file',write):v=self.execute(d,cls)
        self.assertTrue(changed);self.refused(v,'input_changed');self.pending(v)
        self.assertEqual((target/'canary').read_bytes(),b'do not read');self.assertFalse((target/'main.dart').exists())



if __name__=='__main__':unittest.main()
