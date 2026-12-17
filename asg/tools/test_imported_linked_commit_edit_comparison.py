# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned complete two-copy read-only fixtures, without Git or writer dispatch."""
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
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
import test_imported_linked_commit_copy_recheck as owned_fixture
MAC=sys.platform=='darwin'


def tree(directory):
    rows=[]
    for child in directory.iterdir():
        name=child.name.encode('ascii')
        if child.is_dir():oid=bytes.fromhex(tree(child));rows.append((name+b'/',b'40000 '+name+b'\0'+oid))
        else:
            body=child.read_bytes();oid=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).digest()
            mode=b'100755' if child.stat().st_mode&0o100 else b'100644'
            rows.append((name,mode+b' '+name+b'\0'+oid))
    body=b''.join(row for _,row in sorted(rows))
    return hashlib.sha1(b'tree '+str(len(body)).encode()+b'\0'+body).hexdigest()


def selected(file):
    body=file.read_bytes()
    return dict(mode='100755' if file.stat().st_mode&0o100 else '100644',
        git_blob=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).hexdigest(),
        sha256=hashlib.sha256(body).hexdigest(),byte_length=len(body))


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.f=owned_fixture.Tests();self.f.setUp();self.addCleanup(self.f.doCleanups);self.c=self.f.c
        self.destination=self.f.base/'proposed';self.destination.mkdir();self.run=self.destination/'asg-self-candidate-5678abcd';self.run.mkdir(mode=0o700)
        self.copy=self.run/self.f.copy.name;shutil.copytree(self.f.copy,self.copy)
        (self.copy/'lib/main.dart').write_bytes(b'\xef\xbb\xbf// proposed\r\n')
        for name in ('prepare','write_blob','read_git','git_storage_directories','selected_baseline','compare_candidate','exclusive_rename','publish_verified_snapshot'):
            setattr(self.c,name,lambda *a,**k:(_ for _ in ()).throw(AssertionError('Forbidden writer/Git entry')))

    def data(self,path='lib/main.dart'):
        values={}
        for side,directory in (('original',self.f.copy),('proposed',self.copy)):
            fp,index=self.c.scan_candidate(directory)
            values.update({side+'_tree':tree(directory),side+'_fingerprint':fp,side+'_files':len(index),
                side+'_directories':1+sum(p.is_dir() for p in directory.rglob('*')),
                side+'_bytes':sum(p.stat().st_size for p in directory.rglob('*') if p.is_file())})
        before,after=selected(self.f.copy/path),selected(self.copy/path)
        d=dict(version=1,scope='imported-linked-commit-edit-comparison-request',comparison_profile=comparison.PROFILE,
            root=str(self.f.source),metadata_root=str(self.f.private),common_root=str(self.f.common),python=sys.executable,
            comparison_id='a'*32,commit='a'*40,original_destination=str(self.f.dest),original_run=self.f.run.name,original_copy=str(self.f.copy),
            proposed_destination=str(self.destination),proposed_run=self.run.name,proposed_copy=str(self.copy),
            **{k:'b'*64 for k in ('copy_history_sha256','copy_request_sha256','copy_receipt_sha256','edit_history_sha256','edit_request_sha256',
                'edit_receipt_sha256','source_request_sha256','source_record_sha256','context_sha256','plan_sha256','proposal_sha256','proposal_history_sha256','manifest_sha256')},
            copy_attempt_id='c'*32,edit_attempt_id='d'*32,**values,path=path,
            **{'before_'+k:v for k,v in before.items()},**{'after_'+k:v for k,v in after.items()},
            source_verified=False,mutation_authorized=False,execution_authorized=False)
        return {k:d[k] for k in comparison.KEYS}

    def execute(self,d,cls=None):
        open0=os.open
        def opening(name,flags,*a,**k):
            self.assertFalse(flags&(os.O_WRONLY|os.O_RDWR|os.O_CREAT|os.O_TRUNC|os.O_APPEND),'No product write opens')
            return open0(name,flags,*a,**k)
        with patch('subprocess.Popen',side_effect=AssertionError('No repository commands')),patch('os.open',side_effect=opening):
            if cls:
                with patch.object(comparison,'observer_class',return_value=cls):return comparison.observe(comparison.canonical(d),self.c,reader)
            return comparison.observe(comparison.canonical(d),self.c,reader)

    def refused(self,v,reason):
        self.assertEqual((v['status'],v['reason']),('refused',reason),v)
        self.assertTrue(all(v[k] is None for k in comparison.FACTS),v)

    def test_default_facade_and_response_hooks_preserve_legacy_bytes(self):
        d=self.data();observer=comparison.observer_class(reader)(d,self.c)
        self.assertEqual(observer.fds,{})
        self.assertEqual(comparison.canonical(observer.read_facade(d)),comparison.canonical(comparison.facade(d,reader)))
        self.assertEqual(observer.digest,hashlib.sha256(comparison.canonical(d).encode()).hexdigest())
        with patch.object(reader,'timestamp',return_value='fixed'):
            for matching in (False,True):
                facts={key:None for key in comparison.FACTS}
                expected=comparison.response(d,observer.digest,reader,facts=facts,matching=matching)
                actual=observer.response(facts=facts,matching=matching)
                self.assertEqual(comparison.canonical(actual).encode(),comparison.canonical(expected).encode())
            expected=comparison.response(d,observer.digest,reader,reason='stopped')
            actual=observer.response(reason='stopped')
            self.assertEqual(comparison.canonical(actual).encode(),comparison.canonical(expected).encode())

    def test_explicit_adapter_keeps_full_intent_digest_before_IO(self):
        d={**self.data(),'comparison_profile':'explicit-joint-proposed-copy-comparison-v1',
           'document_context_sha256':'e'*64}
        physical={k:d[k] for k in ('root','metadata_root','common_root','python')}
        physical.update(destination=d['original_destination'],run_name=d['original_run'],copy_path=d['original_copy'])
        class ExplicitComparison(comparison.observer_class(reader)):
            def read_facade(self,value):
                return physical
            def response(self,reason=None,facts=None,matching=False):
                return dict(request_sha256=self.digest,document_context_sha256=self.intent['document_context_sha256'],reason=reason)
        with patch.object(comparison,'facade',side_effect=AssertionError('No legacy facade')):
            observer=ExplicitComparison(d,self.c)
        self.assertEqual(observer.data,physical)
        self.assertEqual(observer.fds,{})
        self.assertEqual(observer.digest,hashlib.sha256(comparison.canonical(d).encode()).hexdigest())
        self.assertNotEqual(observer.digest,hashlib.sha256(comparison.canonical(physical).encode()).hexdigest())
        self.assertEqual(observer.response('stopped'),dict(request_sha256=observer.digest,document_context_sha256='e'*64,reason='stopped'))

    def test_strict_request_and_nonMac_beforeIO(self):
        d=self.data();raw=comparison.canonical(d);self.assertEqual(comparison.request(raw,reader),d)
        for change in ({'version':True},{'extra':None},{'original_files':True},{'after_byte_length':-1},
                       {'proposed_destination':d['original_destination']},{'python':d['root']+'/python'},
                       {'after_mode':'100755'},{'path':'../bad.dart'}):
            with self.assertRaises(ValueError):comparison.request(comparison.canonical({**d,**change}),reader)
        for invalid in (json.dumps(d,indent=2),raw[:-1]+',"version":1}',raw+' '*32768):
            with self.assertRaises(ValueError):comparison.request(invalid,reader)
        cls=comparison.observer_class(reader)
        with patch.object(comparison.sys,'platform','linux'),patch.object(cls,'acquire',side_effect=AssertionError('No IO')):
            self.refused(self.execute(d,cls),'unsupported_host')

    @unittest.skipUnless(MAC,'Mac full two-tree observation')
    def test_matching_selected_maps_and_zero_product_writes(self):
        d=self.data();before={p:p.read_bytes() for p in self.f.base.rglob('*') if p.is_file()}
        v=self.execute(d);self.assertEqual(v['status'],'matching',v)
        self.assertEqual(list(v['original_selected']),['mode','git_blob','sha256','byte_length'])
        self.assertEqual(v['original_selected'],selected(self.f.copy/'lib/main.dart'))
        self.assertEqual(v['proposed_selected'],selected(self.copy/'lib/main.dart'))
        self.assertEqual(v['comparison']['counts'],dict(added=0,modified=1,removed=0,executableChanged=0))
        self.assertFalse(v['comparison']['truncated']);self.assertTrue(v['selected_matches'])
        self.assertEqual(before,{p:p.read_bytes() for p in self.f.base.rglob('*') if p.is_file()})

    @unittest.skipUnless(MAC,'Mac binary/mode/missing observation')
    def test_changed_binary_mode_missing_and_directory_only_facts(self):
        d=self.data();(self.copy/'data.bin').write_bytes(b'\0changed');v=self.execute(d)
        self.assertEqual(v['status'],'changed');self.assertTrue(v['selected_matches']);self.assertEqual(v['comparison']['counts']['modified'],2)
        (self.copy/'data.bin').write_bytes(b'\0\xff\r\n');(self.copy/'lib/main.dart').chmod(0o700)
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertFalse(v['selected_matches']);self.assertEqual(v['comparison']['counts']['executableChanged'],1)
        (self.copy/'lib/main.dart').unlink();v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertIsNone(v['proposed_selected'])
        (self.copy/'lib/main.dart').write_bytes((self.f.copy/'lib/main.dart').read_bytes());(self.copy/'new-empty').mkdir()
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertEqual(v['comparison']['changes'],[])
        self.assertEqual(v['proposed_directories'],d['proposed_directories']+1)

    @unittest.skipUnless(MAC,'Mac zero selected preserved')
    def test_empty_replacement_missing_zero_and_empty_actual_roots(self):
        (self.copy/'lib/main.dart').write_bytes(b'');d=self.data();v=self.execute(d);self.assertEqual(v['status'],'matching',v)
        self.assertEqual(v['proposed_selected']['byte_length'],0)
        self.assertEqual(v['proposed_selected']['sha256'],hashlib.sha256(b'').hexdigest())
        (self.copy/'lib/main.dart').unlink();v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertIsNone(v['proposed_selected'])
        for directory in (self.f.copy,self.copy):shutil.rmtree(directory);directory.mkdir()
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertEqual(v['comparison']['changes'],[])
        self.assertEqual((v['original_files'],v['proposed_files'],v['original_directories'],v['proposed_directories']),(0,0,1,1))
        self.assertIsNone(v['original_selected']);self.assertIsNone(v['proposed_selected'])

    @unittest.skipUnless(MAC,'Mac contradictory expected facts')
    def test_expected_fingerprint_inconsistent_tree_counts_selected_refuses(self):
        d=self.data()
        for change in ({'original_tree':'f'*40},{'before_sha256':'f'*64},{'before_git_blob':'f'*40},
                       {'original_directories':4,'proposed_directories':4}):
            self.refused(self.execute({**d,**change}),'input_changed')

    @unittest.skipUnless(MAC,'Mac every marker on both runs')
    def test_all_four_markers_regular_and_dangling_on_both_runs(self):
        d=self.data()
        for run in (self.f.run,self.run):
            for name in comparison.MARKERS:
                for link in (False,True):
                    marker=run/name
                    if link:marker.symlink_to('missing')
                    else:marker.write_bytes(b'pending')
                    self.refused(self.execute(d),'pending_copy');self.assertTrue(marker.exists() or marker.is_symlink());marker.unlink()

    @unittest.skipUnless(MAC,'Mac no alias/link scopes')
    def test_case_links_hardlinks_overlapping_physical_parents(self):
        d=self.data();alias={**d,'proposed_destination':str(self.destination).upper(),'proposed_copy':str(self.copy).replace(str(self.destination),str(self.destination).upper())}
        self.refused(self.execute(alias),'input_changed')
        p=self.copy/'bad';p.symlink_to('/etc/passwd');self.refused(self.execute(d),'invalid_output');p.unlink()
        os.link(self.copy/'zero',p);self.refused(self.execute(d),'invalid_output');p.unlink()
        (self.copy/'aliasdir').symlink_to(self.f.copy/'empty',target_is_directory=True);self.refused(self.execute(d),'invalid_output')

    @unittest.skipUnless(MAC or sys.platform.startswith('linux'),'Owned isolated POSIX CLI')
    def test_isolated_three_asset_CLI_exact_canonical_bytes(self):
        d=self.data();bundle=self.f.base/'bundle';bundle.mkdir()
        for name in ('imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py'):
            shutil.copyfile(Path(__file__).with_name(name),bundle/name)
        payload=self.f.base/'request.json';payload.write_text(comparison.canonical(d));payload.chmod(0o600)
        r=subprocess.run([sys.executable,'-I','-S','-B',str(bundle/'imported_linked_commit_edit_comparison.py'),str(payload)],capture_output=True,timeout=10)
        self.assertEqual(r.returncode,0 if MAC else 2,r.stderr);self.assertFalse(r.stdout.endswith(b'\n'))
        v=json.loads(r.stdout);self.assertEqual(r.stdout.decode(),comparison.canonical(v))
        self.assertEqual(v['status'],'matching' if MAC else 'refused')
        if not MAC:self.refused(v,'unsupported_host')
        self.assertFalse((bundle/'__pycache__').exists())

    @unittest.skipUnless(MAC,'Mac natural row and path bounds')
    def test_exact_100_rows_101_and_independent_path_budget(self):
        d=self.data()
        for i in range(99):(self.copy/('add'+str(i))).write_bytes(b'')
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertEqual(len(v['comparison']['changes']),100)
        (self.copy/'over').write_bytes(b'');self.refused(self.execute(d),'output_limit')
        for p in tuple(self.copy.iterdir()):
            if p.name.startswith('add') or p.name=='over':p.unlink()
        long=self.copy/('A'*100)/('B'*100);long.mkdir(parents=True)
        for i in range(50):(long/(str(i).zfill(3)+'x'*97)).write_bytes(b'')
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertFalse(v['comparison']['truncated'])
        for i in range(50,55):(long/(str(i).zfill(3)+'x'*97)).write_bytes(b'')
        self.refused(self.execute(d),'output_limit')

    @unittest.skipUnless(MAC,'Mac whole UTF8 envelope bound')
    def test_natural_envelope_overflow_without_row_or_path_truncation(self):
        deep=self.f.base
        target=1000-len(('/proposed/'+self.run.name+'/'+self.copy.name).encode())
        while len(str(deep).encode())<target:
            size=min(200,target-len(str(deep).encode())-1)
            if size<=0:break
            deep=deep/('"'*size);deep.mkdir()
        self.f.source.rename(deep/'source');self.f.source=deep/'source'
        self.f.common.rename(deep/'common');self.f.common=deep/'common';self.f.private=self.f.common/'worktrees/private'
        oldrun=self.f.run.name;oldcopy=self.f.copy.name;self.f.dest.rename(deep/'original');self.f.dest=deep/'original'
        self.f.run=self.f.dest/oldrun;self.f.copy=self.f.run/oldcopy
        self.destination.rename(deep/'proposed');self.destination=deep/'proposed';self.run=self.destination/self.run.name;self.copy=self.run/self.copy.name
        d=self.data();root_fd=os.open(self.copy,os.O_RDONLY|os.O_DIRECTORY)
        try:
            os.mkdir('X'*64,dir_fd=root_fd);long_fd=os.open('X'*64,os.O_RDONLY|os.O_DIRECTORY,dir_fd=root_fd)
            try:
                for i in range(99):
                    fd=os.open(str(i).zfill(3)+'x'*97,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600,dir_fd=long_fd);os.close(fd)
            finally:os.close(long_fd)
        finally:os.close(root_fd)
        comparison0=self.c.comparison_result;observed=[]
        def result(*a):v=comparison0(*a);observed.append(v);return v
        with patch.object(self.c,'comparison_result',side_effect=result):v=self.execute(d)
        self.assertFalse(observed[0]['truncated']);self.assertEqual(len(observed[0]['changes']),100)
        self.assertLessEqual(sum(len(row['path']) for row in observed[0]['changes']),16384)
        self.refused(v,'output_limit');self.assertLessEqual(len(comparison.canonical(v).encode()),32768)

    @unittest.skipUnless(MAC,'Mac natural logical body limits')
    def test_both_exact_256KiB_and_per_file_overflow(self):
        for directory,selected_body in ((self.f.copy,b'old'),(self.copy,b'new')):
            shutil.rmtree(directory);(directory/'lib').mkdir(parents=True)
            (directory/'lib/main.dart').write_bytes(selected_body)
            for i in range(7):(directory/str(i)).write_bytes(b'x'*32768)
            (directory/'tail').write_bytes(b'x'*32765)
        d=self.data();cls=comparison.observer_class(reader);init0=cls.__init__;objects=[]
        def init(o,*a):init0(o,*a);objects.append(o)
        with patch.object(cls,'__init__',init):v=self.execute(d,cls)
        self.assertEqual(v['status'],'matching',v);self.assertEqual((v['original_bytes'],v['proposed_bytes']),(262144,262144))
        self.assertEqual(objects[0].logical_bytes,1572864)
        (self.copy/'over').write_bytes(b'x');self.refused(self.execute(d),'output_limit');(self.copy/'over').unlink()
        (self.copy/'tail').unlink();(self.copy/'0').write_bytes(b'x'*32769);self.refused(self.execute(d),'output_limit')

    @unittest.skipUnless(MAC,'Mac natural complete namespace bounds')
    def test_2048_files_128_dirs_and_root_inclusive_depth(self):
        for directory in (self.f.copy,self.copy):
            for i in range(2045):(directory/('file'+str(i))).write_bytes(b'')
        d=self.data();self.assertEqual(self.execute(d)['status'],'matching')
        (self.copy/'one-over').write_bytes(b'');self.refused(self.execute(d),'output_limit')
        for directory in (self.f.copy,self.copy):
            for p in tuple(directory.iterdir()):
                if p.name.startswith('file') or p.name=='one-over':p.unlink()
            for i in range(125):(directory/('dir'+str(i))).mkdir()
        d=self.data();self.assertEqual(self.execute(d)['original_directories'],128)
        (self.copy/'over').mkdir();self.refused(self.execute(d),'output_limit')
        for directory in (self.f.copy,self.copy):
            for p in tuple(directory.iterdir()):
                if p.name.startswith('dir') or p.name=='over':p.rmdir()
            p=directory
            for _ in range(15):p=p/'d';p.mkdir()
        d=self.data();self.assertEqual(self.execute(d)['status'],'matching')
        (p/'over').mkdir();self.refused(self.execute(d),'invalid_output')

    @unittest.skipUnless(MAC,'Mac relative path bytes bound')
    def test_exact_512_relative_path_and_one_over(self):
        d=self.data();parent=self.copy
        for _ in range(5):parent=parent/('a'*100);parent.mkdir()
        (parent/'abcdefg').write_bytes(b'');v=self.execute(d);self.assertEqual(v['status'],'changed')
        self.assertEqual(max(len(row['path']) for row in v['comparison']['changes']),512)
        (parent/'abcdefgh').write_bytes(b'');self.refused(self.execute(d),'invalid_output')


    @unittest.skipUnless(MAC,'Mac global final catalog order')
    def test_last_postserialization_catalog_mutations_across_roots(self):
        for kind in ('original-body','proposed-body','original-root-add','proposed-root-add','original-root-replace','runtime'):
            fixture=ComparisonTests();fixture.setUp()
            try:
                d=fixture.data();runtime=fixture.f.base/'runtime';runtime.mkdir();executable=runtime/'python';executable.write_bytes(b'owned runtime metadata')
                d['python']=str(executable);cls=comparison.observer_class(reader);catalog0=cls.catalog;count=0;changed=False
                def catalog(o,fd):
                    nonlocal count,changed
                    result=catalog0(o,fd)
                    if o.payload:
                        count+=1
                        if count==sum(len(c) for group in o.groups for _,c in group['sets']):
                            changed=True
                            if kind=='original-body':(fixture.f.copy/'zero').write_bytes(b'late original')
                            elif kind=='proposed-body':(fixture.copy/'zero').write_bytes(b'late proposed')
                            elif kind=='original-root-add':(fixture.f.copy/'new').mkdir()
                            elif kind=='proposed-root-add':(fixture.copy/'new').write_bytes(b'')
                            elif kind=='runtime':executable.rename(runtime/'old');executable.write_bytes(b'new identity')
                            else:fixture.f.copy.rename(fixture.f.run/'old');fixture.f.copy.mkdir()
                    return result
                with patch.object(reader.sys,'executable',str(executable)),patch.object(cls,'catalog',catalog):v=fixture.execute(d,cls)
                self.assertTrue(changed);fixture.refused(v,'input_changed')
            finally:fixture.doCleanups()

    @unittest.skipUnless(MAC,'Mac full root metadata after ALL entries')
    def test_late_final_entry_root_add_and_empty_root_late_add(self):
        d=self.data();cls=comparison.observer_class(reader);entry0=cls.group_entry;count=0;changed=False
        def entry(o,group,relative,directory=False):
            nonlocal count,changed
            fd=entry0(o,group,relative,directory)
            if o.payload and not directory:
                count+=1
                if count==sum(len(e) for g in o.groups for e,_ in g['sets']):
                    changed=True;(self.f.copy/'root-late').write_bytes(b'')
            return fd
        with patch.object(cls,'group_entry',entry):self.refused(self.execute(d,cls),'input_changed')
        self.assertTrue(changed)
        for directory in (self.f.copy,self.copy):shutil.rmtree(directory);directory.mkdir()
        cls=comparison.observer_class(reader);catalog0=cls.catalog;count=0;changed=False
        def catalog(o,fd):
            nonlocal count,changed
            value=catalog0(o,fd)
            if o.payload:
                count+=1
                if count==sum(len(c) for g in o.groups for _,c in g['sets']):changed=True;(self.f.copy/'late-empty-root').mkdir()
            return value
        with patch.object(cls,'catalog',catalog):self.refused(self.execute(d,cls),'input_changed')
        self.assertTrue(changed)

    @unittest.skipUnless(MAC,'Mac protected root metadata only')
    def test_protected_working_root_moved_into_copy_never_catalogued(self):
        d=self.data();cls=comparison.observer_class(reader);walk0=cls.group_walk;scan0=os.scandir;identity=os.stat(self.f.source).st_ino;changed=False
        def walk(o,group):
            nonlocal changed
            if group['side']=='proposed' and not changed:changed=True;self.f.source.rename(self.copy/'moved-working-root')
            return walk0(o,group)
        def scan(fd):
            if isinstance(fd,int):self.assertNotEqual(os.fstat(fd).st_ino,identity,'No protected-root enumeration')
            return scan0(fd)
        with patch.object(cls,'group_walk',walk),patch('os.scandir',side_effect=scan):self.refused(self.execute(d,cls),'invalid_output')
        self.assertTrue(changed)

    @unittest.skipUnless(MAC,'Mac one independent128descriptor ledger')
    def test_actual_OS_descriptor_ledger_normal_and_final_capacity(self):
        d=self.data();open0,dup0,close0,scan0=os.open,os.dup,os.close,os.scandir
        for fill in (False,True):
            objects=[];cls=comparison.observer_class(reader);init0=cls.__init__;classify0=cls.classify;owned=set();scans=0;peak=0
            def init(o,*a):init0(o,*a);objects.append(o)
            def measure():
                nonlocal peak
                peak=max(peak,len(owned)+scans)
            def opening(*a,**k):fd=open0(*a,**k);owned.add(fd);measure();return fd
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
            def classify(o,*a):
                value=classify0(o,*a)
                if fill:
                    while len(o.fds)+len(o.scans)<127:o.dup(o.copy)
                return value
            with patch.object(cls,'__init__',init),patch.object(cls,'classify',classify),patch('os.open',side_effect=opening),patch('os.dup',side_effect=dup),patch('os.close',side_effect=close),patch('os.scandir',side_effect=scan):v=self.execute(d,cls)
            self.assertFalse(owned);self.assertFalse(objects[0].fds);self.assertEqual(scans,0);self.assertEqual(objects[0].peak,peak)
            if fill:self.refused(v,'descriptor_limit');self.assertEqual(peak,128)
            else:self.assertEqual(v['status'],'matching');self.assertEqual(v['descriptor_peak'],peak)

    @unittest.skipUnless(MAC,'Mac acquisition fault ownership')
    def test_open_dup_identity_and_scandir_close_failures_clear_facts(self):
        d=self.data();fstat0,dup0,scan0=os.fstat,os.dup,os.scandir
        for phase in ('open','dup','scan'):
            objects=[];cls=comparison.observer_class(reader);init0=cls.__init__;failed=[];duplicates=[]
            def init(o,*a):init0(o,*a);objects.append(o)
            def dup(fd):child=dup0(fd);duplicates.append(child);return child
            def fstat(fd):
                if objects and fd in objects[0].fds and objects[0].fds[fd] is None and not failed:
                    if phase=='open' or phase=='dup' and fd in duplicates:failed.append(fd);raise OSError(errno.EIO,'identity read')
                return fstat0(fd)
            def scan(*a,**k):
                it=scan0(*a,**k)
                class Scan:
                    def __iter__(self):return iter(it)
                    def close(self):
                        it.close()
                        if not failed:failed.append('scan');raise OSError(errno.EINTR,'released scan close')
                return Scan()
            with patch.object(cls,'__init__',init),patch('os.fstat',side_effect=fstat),patch('os.dup',side_effect=dup),patch('os.scandir',side_effect=scan if phase=='scan' else scan0):v=self.execute(d,cls)
            self.refused(v,'cleanup_uncertain');self.assertTrue(failed);self.assertFalse(objects[0].fds);self.assertFalse(objects[0].scans)

    @unittest.skipUnless(MAC,'Mac shared cancellation and uncertain closes')
    def test_Stop_deadline_and_first_middle_last_close_errors(self):
        d=self.data();cls=comparison.observer_class(reader);walk0=cls.group_walk
        for reason in ('stopped','deadline'):
            def walk(o,g):
                value=walk0(o,g)
                if reason=='stopped':self.c._stop_requested=True
                else:o.deadline=0
                return value
            with patch.object(cls,'group_walk',walk):self.refused(self.execute(d,cls),reason)
            self.c._stop_requested=False
        close0=os.close
        for target in (0,3,8):
            objects=[];cls=comparison.observer_class(reader);init0=cls.__init__;count=0;injected=False
            def init(o,*a):init0(o,*a);objects.append(o)
            def close(fd):
                nonlocal count,injected
                if objects and objects[0].payload and not injected:
                    current=count;count+=1
                    if current==target:injected=True;close0(fd);self.c._stop_requested=True;raise OSError(errno.EINTR,'released late close')
                return close0(fd)
            with patch.object(cls,'__init__',init),patch('os.close',side_effect=close):self.refused(self.execute(d,cls),'cleanup_uncertain')
            self.assertTrue(injected);self.assertFalse(objects[0].fds);self.c._stop_requested=False

    @unittest.skipUnless(MAC,'Mac retained unknown ownership')
    def test_persistent_close_attempts_every_other_owned_descriptor(self):
        d=self.data();cls=comparison.observer_class(reader);init0=cls.__init__;close0=os.close;objects=[];failed=[];attempted=set()
        def init(o,*a):init0(o,*a);objects.append(o)
        def close(fd):
            if objects and objects[0].payload:
                attempted.add(fd)
                if not failed:failed.append(fd)
                if fd==failed[0]:raise OSError(errno.EIO,'persistent close')
            return close0(fd)
        try:
            with patch.object(cls,'__init__',init),patch('os.close',side_effect=close):self.refused(self.execute(d,cls),'cleanup_uncertain')
            self.assertGreater(len(attempted),1);self.assertEqual(set(objects[0].fds),set(failed))
            with self.assertRaises(reader.Refusal):objects[0].dup(objects[0].copy)
        finally:
            for fd in failed:close0(fd)

    @unittest.skipUnless(MAC,'Mac canonical serialization Stop')
    def test_direct_CLI_late_SIGTERM_refuses_exactly(self):
        import contextlib
        import io
        import signal
        d=self.data();payload=self.f.base/'payload';payload.write_text(comparison.canonical(d));payload.chmod(0o600)
        canonical0=comparison.canonical;previous=signal.getsignal(signal.SIGTERM);injected=False;stream=io.StringIO()
        def canonical(value):
            nonlocal injected
            result=canonical0(value)
            if value.get('scope')=='imported-linked-commit-edit-comparison' and value['status']!='refused' and not injected:
                injected=True;signal.raise_signal(signal.SIGTERM)
            return result
        try:
            with patch.object(comparison,'canonical',canonical),contextlib.redirect_stdout(stream):code=comparison.main([str(payload)])
        finally:signal.signal(signal.SIGTERM,previous)
        self.assertTrue(injected);self.assertEqual(code,2);v=json.loads(stream.getvalue());self.refused(v,'stopped')
        self.assertEqual(stream.getvalue(),canonical0(v));self.assertFalse(stream.getvalue().endswith('\n'))


    @unittest.skipUnless(MAC,'Mac selected zero/binary/directory identity')
    def test_zero_before_hyphen_path_framework_and_actual_binary_change(self):
        for directory in (self.f.copy,self.copy):(directory/'lib/main.dart').rename(directory/'lib/my-file.test.dart')
        (self.f.copy/'lib/my-file.test.dart').write_bytes(b'')
        d=self.data('lib/my-file.test.dart');d['python']=str(Path(sys.executable).resolve())
        v=self.execute(d);self.assertEqual(v['status'],'matching',v);self.assertEqual(v['original_selected']['byte_length'],0)
        (self.copy/'lib/my-file.test.dart').write_bytes(b'\0'*32768)
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertEqual(v['proposed_selected']['byte_length'],32768)
        (self.copy/'lib/my-file.test.dart').unlink();(self.copy/'lib/my-file.test.dart').mkdir()
        v=self.execute(d);self.assertEqual(v['status'],'changed');self.assertIsNone(v['proposed_selected'])

    def test_xpc_copy_bundle_and_wrong_selected_after_metadata_preIO(self):
        d=self.data();destination=str(self.f.base/'forbidden.xpc')
        with self.assertRaises(ValueError):comparison.request(comparison.canonical({**d,'proposed_destination':destination,
            'proposed_copy':destination+'/'+d['proposed_run']+'/source-'+d['commit']}),reader)
        for change in ({'after_byte_length':True},{'after_git_blob':'0'*40},{'original_bytes':-1}):
            with self.assertRaises(ValueError):comparison.request(comparison.canonical({**d,**change}),reader)



if __name__=='__main__':unittest.main()
