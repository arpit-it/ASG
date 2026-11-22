# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned all-object and output-publication fixtures. No Git or project commands."""
import errno
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import imported_head_index as head
import imported_linked_commit_copy as copy
import test_imported_head_index as fixture

MAC = sys.platform == 'darwin'
ASSETS = ['imported_linked_commit_copy.py', 'imported_linked_commit_source.py',
          'imported_linked_head_index.py', 'imported_linked_index.py', 'imported_head_index.py',
          'imported_pack_objects.py', 'imported_commit_source.py', 'imported_index.py',
          'git_head_metadata.py', 'prepare_self_candidate.py']


class CopyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='asg-linked-copy-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        head.index._stop_requested = False
        head.index._deadline = None

    def tearDown(self):
        head.index._stop_requested = False
        head.index._deadline = None

    def owned(self, trees=None, packed=False, mixed=False):
        selected = b'\xef\xbb\xbf// selected immutable\r\n'
        trees = trees if trees is not None else {'lib/main.dart': (selected, '100644'),
            'assets/peer.bin': (b'\0\xffBINARY\r\n', '100755'), 'empty': {}}
        root = self.base / 'source';root.mkdir()
        d, loose, commit, tree = fixture.repository(root, files={'lib/main.dart': (b'working untouched', '100644')}, tree_files=trees)
        if packed:
            contents = [(kind, head.zlib.decompress(p.read_bytes()).split(b'\0', 1)[1]) for (kind, oid), p in loose.items()]
            pack, idx, _ = fixture.pack_fixture(contents, delta_kinds=('commit', 'tree', 'blob'), depth=2)
            folder = root / '.git/objects/pack';folder.mkdir()
            name = 'pack-' + pack[-20:].hex();(folder / (name + '.pack')).write_bytes(pack);(folder / (name + '.idx')).write_bytes(idx)
            for (kind, oid), p in loose.items():
                if not mixed or kind != 'commit':p.unlink()
            for directory in (root/'.git/objects').iterdir():
                if directory.is_dir() and not any(directory.iterdir()): directory.rmdir()
        common = self.base / 'common';(root / '.git').rename(common)
        private = common / 'worktrees/owned';private.mkdir(parents=True)
        for name in ('HEAD', 'index'):(common / name).rename(private / name)
        marker, backlink, commondir = root / '.git', private / 'gitdir', private / 'commondir'
        marker.write_text('gitdir: ' + str(private) + '\n');backlink.write_text(str(marker) + '\n');commondir.write_text('../..\n')
        proof = {}
        for key, p in [('gitfile', marker), ('backlink', backlink), ('commondir', commondir)]:
            proof[key + '_sha256'] = hashlib.sha256(p.read_bytes()).hexdigest();proof[key + '_byte_length'] = p.stat().st_size
        source = dict(version=1, scope='imported-linked-commit-source-read-request', source_profile=copy.source.PROFILE,
            root=str(root), metadata_root=str(private), common_root=str(common), python=str(Path(sys.executable).resolve()),
            read_id='a'*32, head_request_sha256='b'*64, head_observation_sha256='c'*64,
            index_sha256=d['index_sha256'], index_byte_length=d['index_byte_length'], layout_acquisition=proof,
            commit=commit, selected_paths=['lib/main.dart'])
        source_raw = copy.source.canonical(copy.source.request(json.dumps(source), head))
        observed = copy.source.observe(source_raw, head)
        self.assertEqual(observed['status'], 'observed', observed['reason'])
        output = self.base / 'output';output.mkdir();(output / 'previous.txt').write_bytes(b'keep prior outputs')
        data = dict(version=1, scope='imported-linked-commit-copy-request', copy_profile=copy.PROFILE,
            source_request=source_raw, source_request_sha256=hashlib.sha256(source_raw.encode()).hexdigest(),
            root=str(root), metadata_root=str(private), common_root=str(common), python=source['python'],
            destination=str(output), attempt_id='d'*32, commit=commit, tree=tree,
            manifest_sha256=observed['manifest_sha256'], manifest_files=observed['manifest_files'],
            manifest_directories=observed['manifest_directories'], source_record_sha256='1'*64,context_sha256='2'*64,
            plan_sha256='3'*64,proposal_sha256='4'*64,history_sha256='5'*64,
            selected_files=[{k: f[k] for k in ('path','mode','git_blob','sha256','byte_length')} for f in observed['files']],
            source_verified=False, applies_replacement=False)
        data = {key: data[key] for key in copy.KEYS}
        return data, trees

    def candidate(self):
        module = copy.load('asg_linked_copy_test_candidate', 'prepare_self_candidate.py')
        for name in ('prepare', 'read_git', 'git_storage_directories', 'selected_baseline', 'compare_candidate'):
            setattr(module, name, lambda *a, **k: (_ for _ in ()).throw(AssertionError('Legacy command route forbidden')))
        return module

    def prepare(self, data, **kwargs):
        before = {p: p.read_bytes() for root in (Path(data['root']), Path(data['common_root']))
                  for p in root.rglob('*') if p.is_file() and not p.is_symlink()}
        module = self.candidate(); original_os = module.os
        with patch('subprocess.Popen', side_effect=AssertionError('No commands')):
            value = copy.prepare_copy(copy.canonical(data), module, head)
        self.assertIs(module.os, original_os)
        self.assertEqual(before, {p: p.read_bytes() for p in before})
        self.assertEqual((Path(data['destination']) / 'previous.txt').read_bytes(), b'keep prior outputs')
        self.assertFalse(value['source_verified']);self.assertFalse(value['applies_replacement'])
        self.assertEqual(value['working_tree'], 'unknown')
        if value['status'] != 'prepared':
            self.assertTrue(all(value[k] is None for k in copy.FACTS))
        return value

    @unittest.skipUnless(MAC, 'Mac held-root/exclusive publication')
    def test_complete_original_binary_modes_empty_and_DAG_paths(self):
        for packed, mixed in [(False,False),(True,False),(True,True)]:
            with self.subTest(packed=packed,mixed=mixed):
                if (self.base / 'source').exists():
                    for name in ('source','common','output'):shutil.rmtree(self.base / name)
                trees = {'lib/main.dart': (b'original\r\n', '100644'), 'assets/peer.bin': (b'\0\xff', '100755'),
                         'mirror/peer.bin': (b'\0\xff', '100755'), 'empty-a': {}, 'empty-b': {}}
                data, _ = self.owned(trees,packed,mixed)
                value = self.prepare(data)
                self.assertEqual(value['status'],'prepared',value['reason'])
                ready = Path(value['copy_path'])
                self.assertEqual((ready/'assets/peer.bin').read_bytes(),b'\0\xff')
                self.assertEqual((ready/'mirror/peer.bin').read_bytes(),b'\0\xff')
                self.assertTrue((ready/'empty-a').is_dir());self.assertTrue((ready/'empty-b').is_dir())
                self.assertTrue((ready/'assets/peer.bin').stat().st_mode & 0o100)
                self.assertFalse((ready/'lib/main.dart').stat().st_mode & 0o100)
                self.assertFalse((ready.parent/copy.PENDING).exists())
                self.assertLessEqual(value['descriptor_peak'],128)
                self.assertEqual(value['directories'],data['manifest_directories'])

    @unittest.skipUnless(MAC, 'Mac held-root/exclusive publication')
    def test_missing_or_oversized_unselected_blob_refuses_before_run(self):
        for missing in (True,False):
            if (self.base/'source').exists():
                for name in ('source','common','output'):shutil.rmtree(self.base/name)
            body=b'x'*32769 if not missing else b'peer'
            data,_=self.owned({'lib/main.dart':(b'selected','100644'),'assets/peer.bin':(body,'100644')})
            if missing:
                oid=fixture.oid('blob',body);(Path(data['common_root'])/'objects'/oid[:2]/oid[2:]).unlink()
            value=self.prepare(data)
            self.assertNotEqual(value['status'],'prepared');self.assertIsNone(value['run_name'])
            self.assertIn(value['reason'],('object_unavailable','invalid_object'))
            self.assertEqual([p.name for p in Path(data['destination']).iterdir()],['previous.txt'])

    @unittest.skipUnless(MAC, 'Mac held-root/exclusive publication')
    def test_materialized_bytes_count_reused_blob_per_path(self):
        for count in (8,9):
            if (self.base/'source').exists():
                for name in ('source','common','output'):shutil.rmtree(self.base/name)
            body=b'A'*32768;trees={'lib/main.dart':(body,'100644')}
            trees.update({'assets/f%d.bin'%i:(body,'100644') for i in range(count-1)})
            data,_=self.owned(trees);value=self.prepare(data)
            if count==8:
                self.assertEqual(value['status'],'prepared',value['reason']);self.assertEqual(value['bytes'],262144)
            else:
                self.assertEqual(value['reason'],'output_limit');self.assertIsNone(value['run_name'])

    def test_strict_request_and_non_mac_before_IO(self):
        if not MAC:self.skipTest('Owned source fixture is Mac profile')
        data,_=self.owned();raw=copy.canonical(data)
        for changes in (dict(version=True),dict(extra=False),dict(destination=data['root']),dict(source_verified=True),dict(manifest_directories=True)):
            with self.assertRaises(ValueError):copy.request(copy.canonical({**data,**changes}),head)
        with self.assertRaises(ValueError):copy.request(json.dumps(data,indent=2),head)
        with patch.object(copy.sys,'platform','linux'),patch.object(copy.Attempt,'acquire',side_effect=AssertionError('No IO')):
            value=copy.prepare_copy(raw,self.candidate(),head)
        self.assertEqual(value['reason'],'unsupported_host')

    @unittest.skipUnless(MAC, 'Mac held-root/exclusive publication')
    def test_stop_after_rename_retains_pending_run(self):
        data,_=self.owned();module=self.candidate();original=module.exclusive_rename
        def rename(*args):
            original(*args);head.index._stop_requested=True
        module.exclusive_rename=rename
        value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertEqual(value['reason'],'stopped')
        run=Path(data['destination'])/value['run_name'];self.assertTrue((run/copy.PENDING).exists())
        self.assertTrue((run/('source-'+data['commit'])).is_dir())

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_cleanup_uncertainty_outranks_Stop_and_restores_pending(self):
        data,_=self.owned();module=self.candidate();current=[];factory=copy.Attempt;original_close=os.close
        def capture(*args):
            attempt=factory(*args);current.append(attempt);return attempt
        injected=False
        def close(fd):
            nonlocal injected
            if current and fd==current[0].run_fd and current[0].marker_removed and not injected:
                injected=True;original_close(fd);head.index._stop_requested=True
                raise OSError(errno.EINTR,'released final close uncertainty')
            return original_close(fd)
        with patch.object(copy,'Attempt',side_effect=capture),patch('os.close',side_effect=close):value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertTrue(injected);self.assertEqual(value['reason'],'cleanup_uncertain')
        self.assertTrue((Path(data['destination'])/value['run_name']/copy.PENDING).exists())
        self.assertTrue(all(value[k] is None for k in copy.FACTS));self.assertFalse(current[0].budget.fds)

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_joint_FD_limit_at_publication_is128(self):
        data,_=self.owned();module=self.candidate();current=[];factory=copy.Attempt;original=module.exclusive_rename
        def capture(*args):
            attempt=factory(*args);current.append(attempt);return attempt
        def rename(*args):
            a=current[0]
            while a.budget.count()<127:a.budget.dup(a.reader.fds[0])
            return original(*args)
        module.exclusive_rename=rename
        with patch.object(copy,'Attempt',side_effect=capture):value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertEqual(value['reason'],'descriptor_limit');self.assertEqual(current[0].budget.peak,128)
        self.assertFalse(current[0].budget.fds);self.assertTrue((Path(data['destination'])/value['run_name']/copy.PENDING).exists())

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_no_replace_and_output_mutation(self):
        data,_=self.owned();module=self.candidate();name='asg-self-candidate-'+'a'*8
        prior=Path(data['destination'])/name;prior.mkdir();(prior/'keep').write_bytes(b'keep')
        with patch.object(copy.secrets,'token_hex',return_value='a'*8):value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertNotEqual(value['status'],'prepared');self.assertIsNone(value['run_name']);self.assertEqual((prior/'keep').read_bytes(),b'keep')
        shutil.rmtree(prior);original=module.exclusive_rename
        def rename(fd,old,new):
            os.mkdir(new,dir_fd=fd);return original(fd,old,new)
        module.exclusive_rename=rename;value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertNotEqual(value['status'],'prepared');self.assertTrue((Path(data['destination'])/value['run_name']/copy.PENDING).exists())

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_destination_alias_and_late_private_index(self):
        data,_=self.owned();alias=self.base/'alias';alias.symlink_to(data['destination'],target_is_directory=True)
        value=copy.prepare_copy(copy.canonical({**data,'destination':str(alias)}),self.candidate(),head)
        self.assertNotEqual(value['status'],'prepared');self.assertIsNone(value['run_name'])
        module=self.candidate();original=module.write_blob;changed=False
        def write(*args):
            nonlocal changed
            result=original(*args)
            if not changed:changed=True;(Path(data['metadata_root'])/'index').write_bytes(b'changed')
            return result
        module.write_blob=write;value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertEqual(value['reason'],'input_changed');self.assertTrue((Path(data['destination'])/value['run_name']/copy.PENDING).exists())

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_isolated_ten_asset_CLI_exact_framing(self):
        data,_=self.owned();worker=self.base/'worker';worker.mkdir()
        for name in ASSETS:shutil.copyfile(Path(__file__).with_name(name),worker/name)
        payload=worker/'request.json';payload.write_text(copy.canonical(data))
        result=subprocess.run([sys.executable,'-I','-S','-B',str(worker/ASSETS[0]),str(payload)],capture_output=True,env={})
        self.assertEqual(result.stderr,b'');self.assertEqual(result.returncode,0)
        self.assertFalse(result.stdout.endswith(b'\n'));value=json.loads(result.stdout)
        self.assertEqual(copy.canonical(value).encode(),result.stdout);self.assertEqual(value['status'],'prepared')
        self.assertFalse((worker/'__pycache__').exists())

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_late_CLI_Stop_restores_marker(self):
        import contextlib,io
        data,_=self.owned();payload=self.base/'request.json';payload.write_text(copy.canonical(data))
        original=copy.canonical;active=[];factory=copy.Attempt
        def capture(*args):
            attempt=factory(*args);active.append(attempt);return attempt
        def stop(value):
            result=original(value)
            if active and isinstance(value,dict) and value.get('status')=='prepared' and active[0].index._deadline is None:active[0].index._stop_requested=True
            return result
        output=io.StringIO()
        with patch.object(copy,'Attempt',side_effect=capture),patch.object(copy,'canonical',side_effect=stop),contextlib.redirect_stdout(output):code=copy.main([str(payload)])
        value=json.loads(output.getvalue());self.assertEqual(code,2);self.assertEqual(value['reason'],'stopped')
        self.assertTrue((Path(data['destination'])/value['run_name']/copy.PENDING).exists());self.assertTrue(all(value[k] is None for k in copy.FACTS))

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_natural_object_and_expanded_store_limits_precede_staging(self):
        for kind in ('count','expanded'):
            if (self.base/'source').exists():
                for name in ('source','common','output'):shutil.rmtree(self.base/name)
            trees={'lib/main.dart':(b'selected','100644')}
            trees.update({'assets/f%03d.bin'%i:((bytes([i])*32000 if kind=='expanded' else bytes([i])), '100644') for i in range(9 if kind=='expanded' else 70)})
            data,_=self.owned(trees,packed=True)
            value=self.prepare(data)
            self.assertEqual(value['reason'],'object_limit',kind);self.assertIsNone(value['run_name'])

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_independent_owned_descriptor_ledger_never_exceeds128(self):
        data,_=self.owned();module=self.candidate();attempts=[];factory=copy.Attempt
        def capture(*args):
            a=factory(*args);attempts.append(a);return a
        rename=module.exclusive_rename
        def publish(*args):
            a=attempts[0]
            while a.budget.count()<127:a.budget.dup(a.reader.fds[0])
            return rename(*args)
        module.exclusive_rename=publish
        opened,scans,peak=set(),0,0
        original_open,original_dup,original_close,original_scan=os.open,os.dup,os.close,os.scandir
        def measure():
            nonlocal peak
            for fd in tuple(opened):
                try:os.fstat(fd)
                except OSError:opened.discard(fd)
            peak=max(peak,len(opened)+scans)
        def opening(*args,**kwargs):
            fd=original_open(*args,**kwargs);opened.add(fd);measure();return fd
        def duplicate(fd):
            child=original_dup(fd);opened.add(child);measure();return child
        def closing(fd):
            original_close(fd);opened.discard(fd)
        def scanning(*args,**kwargs):
            nonlocal scans
            iterator=original_scan(*args,**kwargs);scans+=1;measure()
            class Scan:
                closed=False
                def __enter__(self):return self
                def __iter__(self):return iter(iterator)
                def close(self):
                    nonlocal scans
                    iterator.close()
                    if not self.closed:scans-=1;self.closed=True
                def __exit__(self,*exc):self.close();return False
            return Scan()
        with patch.object(copy,'Attempt',side_effect=capture),patch('os.open',side_effect=opening),patch('os.dup',side_effect=duplicate),patch('os.close',side_effect=closing),patch('os.scandir',side_effect=scanning):
            value=copy.prepare_copy(copy.canonical(data),module,head);measure()
        self.assertEqual(value['reason'],'descriptor_limit');self.assertEqual(peak,128)
        self.assertEqual(scans,0);self.assertFalse(opened);self.assertEqual(attempts[0].budget.peak,128)

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_root_and_destination_replacements_refuse(self):
        for kind in ('root','destination'):
            if (self.base/'source').exists():
                for name in ('source','common','output'):
                    if (self.base/name).exists():shutil.rmtree(self.base/name)
                for name in self.base.glob('old-*'):shutil.rmtree(name)
            data,_=self.owned();original=copy.Attempt.write
            def write(attempt):
                path=Path(data[kind]);path.rename(self.base/('old-'+kind));path.mkdir()
                return original(attempt)
            with patch.object(copy.Attempt,'write',write):value=copy.prepare_copy(copy.canonical(data),self.candidate(),head)
            self.assertNotEqual(value['status'],'prepared');self.assertTrue(all(value[k] is None for k in copy.FACTS))

    @unittest.skipUnless(MAC, 'Mac publication')
    def test_published_tree_mutation_fails_final_rescan(self):
        data,_=self.owned();module=self.candidate();original=module.exclusive_rename
        def rename(fd,old,new):
            result=original(fd,old,new)
            run=next(p for p in Path(data['destination']).iterdir() if p.is_dir())
            (run/new/'lib/main.dart').write_bytes(b'changed after staging');return result
        module.exclusive_rename=rename;value=copy.prepare_copy(copy.canonical(data),module,head)
        self.assertEqual(value['reason'],'output_changed');self.assertTrue((Path(data['destination'])/value['run_name']/copy.PENDING).exists())

    @unittest.skipUnless(MAC, 'Mac retained source descriptors')
    def test_uncertain_source_closes_keep_owned_descriptor_budget(self):
        data,_=self.owned();module=self.candidate();attempts=[];factory=copy.Attempt
        def capture(*args):
            attempt=factory(*args);attempts.append(attempt);return attempt
        original_write=copy.Attempt.write
        def write(attempt):
            # Fill the retained source ledger to its natural bound, then refuse
            # output admission. Failed source cleanup must not erase ownership.
            while len(attempt.reader.fds)<128:
                attempt.reader.fds.append(os.dup(attempt.reader.fds[0]))
            return original_write(attempt)
        try:
            with patch.object(copy,'Attempt',side_effect=capture),patch.object(factory,'write',write),patch.object(copy.source.linked_head,'_close_owned',return_value=False):
                value=copy.prepare_copy(copy.canonical(data),module,head)
            attempt=attempts[0]
            self.assertEqual(value['reason'],'cleanup_uncertain')
            self.assertTrue(all(value[k] is None for k in copy.FACTS))
            self.assertEqual(attempt.budget.count(),128)
            with self.assertRaises(copy.Refusal) as refused:
                attempt.budget.open(self.base/'must-not-open',os.O_WRONLY|os.O_CREAT,0o600)
            self.assertEqual(refused.exception.reason,'descriptor_limit')
            self.assertFalse((self.base/'must-not-open').exists())
        finally:
            for attempt in attempts:
                for fd in attempt.reader.fds:
                    try:os.close(fd)
                    except OSError:pass

    def test_acquired_descriptor_identity_failure_is_owned_and_closed(self):
        class Reader:
            fds = []
        for operation in ('open', 'dup'):
            budget = copy.Budget(Reader(), head.index)
            original = os.fstat
            acquired = []
            def broken(fd):
                if fd in budget.fds and not acquired:
                    acquired.append(fd)
                    raise OSError(errno.EIO, 'injected identity failure')
                return original(fd)
            with open(self.base/'owned', 'wb') as stream:
                with patch('os.fstat', side_effect=broken):
                    with self.assertRaises(copy.Refusal):
                        if operation == 'open':
                            budget.open(self.base/'owned', os.O_RDONLY)
                        else:
                            budget.dup(stream.fileno())
            self.assertTrue(budget.uncertain)
            self.assertFalse(budget.fds)
            self.assertEqual(len(acquired), 1)
            with self.assertRaises(OSError) as closed:
                original(acquired[0])
            self.assertEqual(closed.exception.errno, errno.EBADF)



if __name__=='__main__':unittest.main()
