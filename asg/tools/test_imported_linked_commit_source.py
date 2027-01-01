# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned immutable-tree/blob fixtures; command-free production composition."""
import base64
import contextlib
import errno
import hashlib
import io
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
import imported_linked_commit_source as production
import test_imported_head_index as fixture

linked_head, index, parser = production.linked_head, head.index, head.parser
MAC = sys.platform == 'darwin' and hasattr(linked_head.linked.fcntl, 'F_GETPATH')
LAST_REASON = None


def fingerprint(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def source_wire(raw, commit, paths):
    d = json.loads(raw)
    return json.dumps(dict(version=1, scope='imported-linked-commit-source-read-request',
        source_profile=production.PROFILE, root=d['root'], metadata_root=d['metadata_root'],
        common_root=d['common_root'], python=d['python'], read_id=d['read_id'],
        head_request_sha256=hashlib.sha256(raw.encode()).hexdigest(), head_observation_sha256='c' * 64,
        index_sha256=d['index_sha256'], index_byte_length=d['index_byte_length'],
        layout_acquisition=d['layout_acquisition'], commit=commit, selected_paths=paths), separators=(',', ':'))


def observe(raw, commit, paths, mutate=None, close_stop=False):
    global LAST_REASON
    readers = []
    factory = linked_head.linked._reader
    original_close = linked_head._close_owned

    def capture(module):
        reader = factory(module)
        readers.append(reader)
        fence = reader.fence
        mutated = False
        def final_fence():
            nonlocal mutated
            if mutate is not None and not mutated:
                mutated = True
                mutate()
            fence()
        reader.fence = final_fence
        return reader

    def cleanup(reader):
        result = original_close(reader)
        if close_stop:
            index._stop_requested = True
        return result
    with patch.object(linked_head.linked, '_reader', side_effect=capture), patch.object(linked_head, '_close_owned', side_effect=cleanup):
        value = production.observe(source_wire(raw, commit, paths), head)
    for reader in readers:
        for fd in reader.fds:
            try:
                os.fstat(fd)
            except OSError as error:
                assert error.errno == errno.EBADF
            else:
                raise AssertionError('descriptor leak')
    assert value['source_verified'] is False
    assert all(value[k] is False for k in ('repository_authenticated', 'git_state_verified', 'mutation_authorized', 'commit_authorized'))
    assert value['working_tree'] == value['conflict'] == 'unknown'
    LAST_REASON = value['reason']
    if value['status'] != 'observed':
        assert value['manifest'] == value['files'] == []
        assert value['object_count'] == value['object_bytes'] == 0
        assert all(value[k] is None for k in ('commit', 'tree', 'index_sha256', 'index_byte_length', 'layout_acquisition', 'manifest_sha256', 'manifest_files', 'manifest_directories', 'object_acquisition'))
        return None
    expected = production.request(source_wire(raw, commit, paths), head)
    assert value['request_sha256'] == hashlib.sha256(production.canonical(expected).encode()).hexdigest()
    assert value['layout_acquisition'] == expected['layout_acquisition']
    assert value['manifest_files'] == len(value['manifest'])
    assert value['object_count'] == value['object_acquisition']['loose_object_count'] + value['object_acquisition']['packed_object_count']
    assert value['object_bytes'] == value['object_acquisition']['expanded_bytes']
    return value

def run():
    global LAST_REASON
    labels=['loose','packed','mixed','BOM CRLF','multibyte','empty executable','explicit commit differs HEAD',
            'working body changed','missing selection','invalid UTF8','NUL','late object','late index','late common','Stop','deadline',
            'packed delta2','DAG repeated tree','empty tree','four selections','aggregate boundary','aggregate overflow',
            'oversized immutable blob','tree depth bound','directory bound','manifest bound','oversized tree object',
            'late tree','late marker','late backlink','late commondir','late private root','late source root','late private lock',
            'late packed index','late pack','packed wrong root','object symlink','object hardlink','corrupt immutable blob',
            'corrupt immutable tree','corrupt immutable commit','invalid commit','duplicate selection','five selections','case selection',
            'close EINTR','close released error','Stop after close','Stop during blob read','deadline during blob read',
            'unselected unsupported mode','case collided manifest','alternate store']
    results=[]
    with tempfile.TemporaryDirectory(prefix='asg-linked-commit-source-') as temporary:
        for number,label in enumerate(labels):
            case=Path(temporary).resolve()/str(number);case.mkdir();source=case/'source';source.mkdir()
            body={'BOM CRLF':b'\xef\xbb\xbfvoid main() {}\r\n','multibyte':'// café\nvoid main() {}\n'.encode(),'empty executable':b'','invalid UTF8':b'\xff','NUL':b'void\0main'}.get(label,b'void main() {}\n')
            mode='100755' if label=='empty executable' else '100644'
            if label=='oversized immutable blob':body=b'x'*32769
            if label in ('aggregate boundary','aggregate overflow'):body=b'x'*32768
            working_files={'lib/main.dart':(b'bounded working fixture',mode),'test/peer.dart':(b'UNSELECTED-BLOB-CANARY','100644')}
            tree_files={'lib/main.dart':(body,mode),'test/peer.dart':(b'UNSELECTED-BLOB-CANARY','100644')}
            paths=['lib/main.dart']
            if label=='DAG repeated tree':tree_files['copy/peer.dart']=tree_files['test/peer.dart']
            if label=='empty tree':tree_files['empty']={}
            if label=='four selections':
                for n in range(3):tree_files['test/file'+str(n)+'.dart']=(b'selected '+str(n).encode(),'100644')
                paths=['lib/main.dart','test/file0.dart','test/file1.dart','test/file2.dart']
            if label in ('aggregate boundary','aggregate overflow'):
                tree_files['lib/second.dart']=(body,'100644');paths.append('lib/second.dart')
                if label=='aggregate overflow':tree_files['lib/third.dart']=(body,'100644');paths.append('lib/third.dart')
            if label=='tree depth bound':tree_files['other/'+'/'.join('d'+str(n) for n in range(15))+'/peer.dart']=(b'peer','100644')
            if label=='directory bound':
                for n in range(130):tree_files['dir'+str(n).zfill(3)+'/peer.dart']=(b'peer','100644')
            if label=='manifest bound':
                for d in range(21):
                    for n in range(100):tree_files['dir'+str(d).zfill(2)+'/file'+str(n).zfill(3)+'.dart']=(b'peer','100644')
            if label=='oversized tree object':
                for n in range(1800):tree_files['wide'+str(n).zfill(4)+'.dart']=(b'peer','100644')
            if label=='unselected unsupported mode':tree_files['bad.link']=(b'lib/main.dart','120000')
            if label=='case collided manifest':tree_files['LIB/other.dart']=(b'peer','100644')
            d,loose,commit,tree=fixture.repository(source,files=working_files,tree_files=tree_files,symbolic=True)
            selected_oids={fixture.oid('blob',tree_files[path][0]) for path in paths}
            selected_oid=fixture.oid('blob',body)
            contents=[(kind,head.zlib.decompress(p.read_bytes()).split(b'\0',1)[1]) for (kind,oid),p in loose.items()]
            pack_bytes=None;rows=[]
            if label in ('packed','mixed','packed delta2','late packed index','late pack','packed wrong root'):
                pack_bytes,pack_index,rows=fixture.pack_fixture(contents,delta_kinds=('commit','tree','blob') if label=='packed delta2' else (),depth=2)
                for (kind,oid),p in loose.items():
                    if label!='mixed' or kind!='commit':p.unlink()
            common=case/'common';(source/'.git').rename(common);private=common/'worktrees/owned';private.mkdir(parents=True)
            (common/'index').rename(private/'index');(common/'HEAD').rename(private/'HEAD')
            marker=source/'.git';backlink=private/'gitdir';common_line=private/'commondir';idx=private/'index'
            marker.write_text('gitdir: '+str(private)+'\n');backlink.write_text(str(marker)+'\n');common_line.write_text('../..\n')
            pack=None;pack_idx=None
            if pack_bytes is not None:
                folder=common/'objects/pack';folder.mkdir();name='pack-'+pack_bytes[-20:].hex();pack=folder/(name+'.pack');pack_idx=folder/(name+'.idx');pack.write_bytes(pack_bytes);pack_idx.write_bytes(pack_index)
            if label=='explicit commit differs HEAD':(private/'HEAD').write_text('b'*40+'\n')
            if label=='packed wrong root':
                target=private/'objects';target.mkdir();pack.parent.rename(target/'pack')
            if label in ('object symlink','object hardlink'):
                target=common/'objects'/selected_oid[:2]/selected_oid[2:]
                if label=='object symlink':target.rename(case/'held-object');target.symlink_to(case/'held-object')
                else:os.link(target,case/'object-link')
            if label in ('corrupt immutable blob','corrupt immutable tree','corrupt immutable commit'):
                kind=label.split()[-1];target=next(path for (k,oid),path in loose.items() if k==kind);target=common/target.relative_to(source/'.git');target.write_bytes(b'bad compressed bytes')
            if label=='alternate store':(common/'objects/info').mkdir();(common/'objects/info/alternates').write_bytes(b'/never-follow')
            if label=='working body changed':(source/'lib/main.dart').write_bytes(b'changed working bytes must never be read')
            selected_file=next(f for f in d['selected_files'] if f['path']=='lib/main.dart')
            proof={'gitfile_byte_length':marker.stat().st_size,'gitfile_sha256':fingerprint(marker.read_bytes())[1],
                   'backlink_byte_length':backlink.stat().st_size,'backlink_sha256':fingerprint(backlink.read_bytes())[1],
                   'commondir_byte_length':common_line.stat().st_size,'commondir_sha256':fingerprint(common_line.read_bytes())[1]}
            raw=json.dumps({**d,'version':3,'object_profile':head.OBJECT_PROFILE,'layout_profile':linked_head.PROFILE,
                'root':str(source),'metadata_root':str(private),'common_root':str(common),'layout_acquisition':proof,'selected_files':[selected_file]})
            permitted=[marker,backlink,common_line,idx]
            permitted += [common/p.relative_to(source/'.git') for (kind,oid),p in loose.items() if kind!='blob' or oid in selected_oids]
            permitted += [p for p in (pack,pack_idx) if p is not None]
            allowed={(p.stat().st_dev,p.stat().st_ino) for p in permitted if p.is_file() and not p.is_symlink()}
            pack_inode=(pack.stat().st_dev,pack.stat().st_ino) if pack and pack.is_file() else None
            selected_bodies={tree_files[path][0] for path in paths}
            allowed_blob_bodies=selected_bodies|{b'base'+b for b in selected_bodies}|{b'chain'+bytes([n])+b for n in range(2) for b in selected_bodies}
            ranges={(0,12),(len(pack_bytes)-20,20)}|{(r['offset'],len(r['raw'])) for r in rows if r['kind']!='blob' or r['body'] in allowed_blob_bodies} if pack else set()
            before={p:p.read_bytes() for p in case.rglob('*') if p.is_file() and not p.is_symlink()}
            original=os.read;original_pread=os.pread;original_close=os.close;close_injected=[False];read_calls=[0]
            blob_path=common/'objects'/selected_oid[:2]/selected_oid[2:];blob_inode=(blob_path.stat().st_dev,blob_path.stat().st_ino) if blob_path.is_file() and not blob_path.is_symlink() else None
            def read(fd,size):
                st=os.fstat(fd);assert(st.st_dev,st.st_ino) in allowed,'working/HEAD/ref/unselected-body content read';assert(st.st_dev,st.st_ino)!=pack_inode,'pack whole read';read_calls[0]+=1
                result=original(fd,size)
                if(st.st_dev,st.st_ino)==blob_inode:
                    if label=='Stop during blob read':index._stop_requested=True
                    if label=='deadline during blob read':index._deadline=0
                return result
            def pread(fd,size,offset):
                st=os.fstat(fd);assert(st.st_dev,st.st_ino) in allowed
                if(st.st_dev,st.st_ino)==pack_inode:assert(offset,size) in ranges,'unselected blob frame read'
                return original_pread(fd,size,offset)
            def close(fd):
                if label in ('close EINTR','close released error') and not close_injected[0]:
                    close_injected[0]=True
                    if label=='close released error':original_close(fd)
                    raise OSError(errno.EINTR,'injected close uncertainty')
                return original_close(fd)
            def mutate():
                if label=='late object':(common/'objects'/selected_oid[:2]/selected_oid[2:]).write_bytes(b'changed')
                if label=='late index':idx.write_bytes(b'changed')
                if label=='late common':common.rename(case/'old-common');common.mkdir()
                if label=='late tree':
                    target=next(path for (kind,oid),path in loose.items() if kind=='tree');target=common/target.relative_to(source/'.git');target.write_bytes(b'changed')
                if label=='late marker':marker.write_text('gitdir: /other\n')
                if label=='late backlink':backlink.write_text('/other/.git\n')
                if label=='late commondir':common_line.write_text('../other\n')
                if label=='late private root':private.rename(private.with_name('old'));private.mkdir()
                if label=='late source root':source.rename(case/'old-source');source.mkdir()
                if label=='late private lock':(private/'index.lock').touch()
                if label=='late packed index':pack_idx.write_bytes(b'changed')
                if label=='late pack':pack.write_bytes(b'changed')
                if label=='Stop':index._stop_requested=True
                if label=='deadline':index._deadline=0
            index._stop_requested=False
            with patch('os.close',side_effect=close),patch('os.read',side_effect=read),patch('os.pread',side_effect=pread),patch('subprocess.Popen',side_effect=AssertionError('commands forbidden')):
                chosen=['lib/missing.dart'] if label=='missing selection' else ['lib/MAIN.dart'] if label=='case selection' else ['lib/main.dart']*2 if label=='duplicate selection' else ['lib/'+str(n)+'.dart' for n in range(5)] if label=='five selections' else paths
                try:value=observe(raw,'0'*40 if label=='invalid commit' else commit,chosen,mutate,close_stop=label=='Stop after close')
                except ValueError:value=None;LAST_REASON='preIO invalid request'
            accepted=label in labels[:8] or label in ('packed delta2','DAG repeated tree','empty tree','four selections','aggregate boundary');assert(value is not None)==accepted,(label,value)
            if accepted:
                expected_manifest=[{'path':path,'mode':v[1],'git_blob':fixture.oid('blob',v[0])} for path,v in sorted(tree_files.items()) if not isinstance(v,dict)]
                assert value['commit']==commit and value['tree']==tree and value['manifest_files']==len(expected_manifest)
                assert value['manifest_sha256']==hashlib.sha256(json.dumps(expected_manifest,sort_keys=True,separators=(',',':')).encode('ascii')).hexdigest()
                assert len(value['files'])==len(paths) and [file['path'] for file in value['files']]==paths
                for file,path in zip(value['files'],paths):
                    expected_body,expected_mode=tree_files[path]
                    assert base64.b64decode(file['content_base64'])==expected_body and file['sha256']==hashlib.sha256(expected_body).hexdigest() and file['byte_length']==len(expected_body) and file['mode']==expected_mode
                if label=='empty tree':assert value['manifest_directories']==4
                if label=='DAG repeated tree':assert value['manifest_directories']==4
            if label in ('tree depth bound','directory bound','manifest bound','aggregate overflow'):
                assert LAST_REASON=={'tree depth bound':'tree_limit','directory bound':'tree_limit','manifest bound':'tree_limit','aggregate overflow':'sources_limit'}[label],(label,LAST_REASON)
            if label in ('oversized immutable blob','oversized tree object'):assert LAST_REASON=='invalid_object',(label,LAST_REASON)
            if label in ('invalid commit','duplicate selection','five selections'):assert read_calls[0]==0
            if label.startswith('close '):assert close_injected[0] and LAST_REASON=='cleanup_uncertain'
            if not label.startswith('late '):assert before=={p:p.read_bytes() for p in before}
            results.append({'case':label,'observed':accepted,'completeManifestFiles':value['manifest_files'] if value else None,'refusalReason':LAST_REASON})
            index._stop_requested=False;index._deadline=None
    return results



class LinkedSourceTests(unittest.TestCase):
    def tearDown(self):
        index._stop_requested = False
        index._deadline = None

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_reviewed_54_case_matrix(self):
        results = run()
        self.assertEqual(len(results), 54)
        self.assertEqual(sum(c['observed'] for c in results), 13)

    def owned(self):
        temporary = tempfile.TemporaryDirectory(prefix='asg-linked-source-wire-')
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name).resolve()
        root = base / 'source'
        root.mkdir()
        d, loose, commit, tree = fixture.repository(root, symbolic=True)
        common = base / 'common'
        (root / '.git').rename(common)
        private = common / 'worktrees/owned'
        private.mkdir(parents=True)
        for name in ('HEAD', 'index'):
            (common / name).rename(private / name)
        marker, backlink, commondir = root / '.git', private / 'gitdir', private / 'commondir'
        marker.write_text('gitdir: ' + str(private) + '\n')
        backlink.write_text(str(marker) + '\n')
        commondir.write_text('../..\n')
        proof = {}
        for name, p in [('gitfile', marker), ('backlink', backlink), ('commondir', commondir)]:
            proof[name + '_sha256'] = hashlib.sha256(p.read_bytes()).hexdigest()
            proof[name + '_byte_length'] = p.stat().st_size
        data = dict(version=1, scope='imported-linked-commit-source-read-request', source_profile=production.PROFILE,
                    root=str(root), metadata_root=str(private), common_root=str(common), python=d['python'],
                    read_id='a' * 32, head_request_sha256='b' * 64, head_observation_sha256='c' * 64,
                    index_sha256=d['index_sha256'], index_byte_length=d['index_byte_length'],
                    layout_acquisition=proof, commit=commit, selected_paths=['lib/main.dart'])
        return base, data

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_absent_reviewed_commit_with_missing_or_empty_pack_directory(self):
        base, data = self.owned()
        folder = base / 'common' / 'objects' / 'pack'
        raw = json.dumps(dict(data, commit='d' * 40))
        for empty in (False, True):
            with self.subTest(empty=empty):
                if empty:
                    folder.mkdir()
                result = production.observe(raw, head)
                self.assertEqual((result['status'], result['reason']), ('refused', 'object_unavailable'))
                self.assertEqual(result['files'], [])
                self.assertEqual(result['manifest'], [])
                self.assertIsNone(result['object_acquisition'])
                self.assertIsNone(result['commit'])
                self.assertEqual(folder.exists(), empty)
                if empty:
                    self.assertEqual(list(folder.iterdir()), [])

    def test_canonical_request_and_private_snapshot(self):
        _, data = self.owned()
        raw = json.dumps(data)
        other = dict(reversed(list(json.loads(raw).items())))
        other['layout_acquisition'] = dict(reversed(list(data['layout_acquisition'].items())))
        first = production.request(raw, head)
        second = production.request(json.dumps(other, indent=3), head)
        self.assertEqual(production.canonical(first), production.canonical(second))
        self.assertEqual(list(first), list(production.KEYS))
        self.assertEqual(list(first['layout_acquisition']), list(production.PROOF_KEYS))
        data['selected_paths'][0] = 'lib/other.dart'
        self.assertEqual(first['selected_paths'], ['lib/main.dart'])
        with patch.object(production.sys, 'platform', 'linux'):
            one = production.observe(raw, head)
            two = production.observe(json.dumps(other, indent=3), head)
        self.assertEqual(one['request_sha256'], two['request_sha256'])

    def test_strict_request_before_io(self):
        _, data = self.owned()
        raw = json.dumps(data)
        invalid = ['[]', ' ' * 65537, '{"vers\\u0069on":1,' + raw[1:]]
        for fields in (dict(version=True), dict(version=1.0), dict(extra=None), dict(scope='other'),
                       dict(source_profile='other'), dict(head_request_sha256='bad'), dict(index_byte_length=True),
                       dict(common_root=data['root']), dict(metadata_root=data['common_root'] + '/wrong/owned'),
                       dict(commit='0' * 40), dict(selected_paths=['test/z.dart', 'lib/main.dart']),
                       dict(selected_paths=['lib/main.dart', 'lib/Main.dart']), dict(layout_acquisition=None)):
            invalid.append(json.dumps({**data, **fields}))
        proof = {**data['layout_acquisition'], 'commondir_byte_length': True}
        invalid.append(json.dumps({**data, 'layout_acquisition': proof}))
        with patch.object(linked_head, '_runtime', side_effect=AssertionError('No runtime IO')), patch.object(linked_head.linked, '_reader', side_effect=AssertionError('No root IO')):
            for value in invalid:
                with self.subTest(raw=value[:60]), self.assertRaises(ValueError):
                    production.observe(value, head)

    def test_non_mac_refusal_is_bound_and_fact_free(self):
        _, data = self.owned()
        with patch.object(production.sys, 'platform', 'linux'), patch.object(linked_head.linked, '_reader', side_effect=AssertionError('No root IO')):
            value = production.observe(json.dumps(data), head)
        self.assertEqual((value['status'], value['reason']), ('refused', 'unsupported_host'))
        self.assertIsNone(value['commit'])
        self.assertEqual(value['files'], [])
        self.assertEqual(value['root'], data['root'])

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_response_limit_and_stop_at_serialization(self):
        _, data = self.owned()
        raw = json.dumps(data)
        with patch.object(production, 'RESPONSE_LIMIT', 128):
            value = production.observe(raw, head)
        self.assertEqual(value['reason'], 'response_limit')
        original = production.canonical
        def stop(value):
            result = original(value)
            if isinstance(value, dict) and value.get('status') == 'observed':
                index._stop_requested = True
            return result
        with patch.object(production, 'canonical', side_effect=stop):
            value = production.observe(raw, head)
        self.assertEqual((value['status'], value['reason']), ('stopped', 'stopped'))
        self.assertEqual(value['manifest'], [])
        self.assertIsNone(value['object_acquisition'])

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_late_cli_stop_clears_source_and_manifest(self):
        base, data = self.owned()
        payload = base / 'request.json'
        payload.write_text(json.dumps(data))
        original_observe, original_canonical = production.observe, production.canonical
        active = []
        def capture(raw, module):
            active.append(module)
            return original_observe(raw, module)
        def stop(value):
            result = original_canonical(value)
            if (active and isinstance(value, dict) and value.get('status') == 'observed'
                    and active[0].index._deadline is None):
                active[0].index._stop_requested = True
            return result
        stdout = io.StringIO()
        old_mask = os.umask(0o077)
        try:
            with patch.object(production, 'observe', side_effect=capture), patch.object(production, 'canonical', side_effect=stop), contextlib.redirect_stdout(stdout):
                code = production.main([str(payload)])
        finally:
            os.umask(old_mask)
        value = json.loads(stdout.getvalue())
        self.assertEqual((code, value['status'], value['reason']), (2, 'stopped', 'stopped'))
        self.assertEqual(value['scope'], 'imported-linked-commit-source-observation')
        self.assertEqual(value['manifest'], [])
        self.assertEqual(value['files'], [])
        self.assertIsNone(value['layout_acquisition'])
        self.assertIsNone(value['object_acquisition'])
        self.assertIsNone(value['commit'])
        self.assertFalse(value['source_verified'])
        active[0].index._stop_requested = False

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_uncertain_close_dominates_stop_and_deadline(self):
        _, data = self.owned()
        original = linked_head._close_owned
        for interrupt in ('stop', 'deadline'):
            with self.subTest(interrupt=interrupt):
                index._stop_requested = False
                def close(reader):
                    original(reader)
                    if interrupt == 'stop':
                        index._stop_requested = True
                    else:
                        index._deadline = 0
                    return False
                with patch.object(linked_head, '_close_owned', side_effect=close):
                    value = production.observe(json.dumps(data), head)
                self.assertEqual((value['status'], value['reason']), ('refused', 'cleanup_uncertain'))
                self.assertEqual(value['files'], [])
                self.assertEqual(value['manifest'], [])
                self.assertIsNone(value['object_acquisition'])
                self.assertIsNone(value['commit'])
                self.assertEqual(value['object_count'], 0)
        index._stop_requested = False

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_late_cli_stop_preserves_uncertain_close(self):
        base, data = self.owned()
        payload = base / 'uncertain-request.json'
        payload.write_text(json.dumps(data))
        original_observe, original_canonical = production.observe, production.canonical
        active = []
        def capture(raw, module):
            active.append(module)
            original_close = production.linked_head._close_owned
            def close(reader):
                original_close(reader)
                return False
            with patch.object(production.linked_head, '_close_owned', side_effect=close):
                return original_observe(raw, module)
        def stop(value):
            result = original_canonical(value)
            if active and value.get('reason') == 'cleanup_uncertain':
                active[0].index._stop_requested = True
            return result
        stdout = io.StringIO()
        old_mask = os.umask(0o077)
        try:
            with patch.object(production, 'observe', side_effect=capture), patch.object(production, 'canonical', side_effect=stop), contextlib.redirect_stdout(stdout):
                code = production.main([str(payload)])
        finally:
            os.umask(old_mask)
        value = json.loads(stdout.getvalue())
        self.assertEqual((code, value['status'], value['reason']), (2, 'refused', 'cleanup_uncertain'))
        self.assertEqual(value['files'], [])
        self.assertEqual(value['manifest'], [])
        self.assertIsNone(value['object_acquisition'])
        self.assertIsNone(value['commit'])
        active[0].index._stop_requested = False

    @unittest.skipUnless(MAC, 'Mac explicit immutable-source profile')
    def test_late_head_ref_and_working_body_changes_are_outside_content_readset(self):
        _, data = self.owned()
        root, private, common = Path(data['root']), Path(data['metadata_root']), Path(data['common_root'])
        controls = [root / '.git', private / 'gitdir', private / 'commondir', private / 'index']
        allowed = {(p.stat().st_dev, p.stat().st_ino) for p in controls + [p for p in (common / 'objects').rglob('*') if p.is_file()]}
        original_read, factory = os.read, linked_head.linked._reader
        def read(fd, count):
            info = os.fstat(fd)
            self.assertIn((info.st_dev, info.st_ino), allowed, 'Working/HEAD/ref bytes were not consented')
            return original_read(fd, count)
        def capture(module):
            reader = factory(module)
            fence, changed = reader.fence, False
            def mutate():
                nonlocal changed
                if not changed:
                    changed = True
                    (root / 'lib/main.dart').write_bytes(b'new working bytes')
                    (private / 'HEAD').write_text('b' * 40 + '\n')
                    (common / 'refs/heads/main').write_text('c' * 40 + '\n')
                fence()
            reader.fence = mutate
            return reader
        with patch('os.read', side_effect=read), patch.object(linked_head.linked, '_reader', side_effect=capture):
            value = production.observe(json.dumps(data), head)
        self.assertEqual(value['status'], 'observed')
        self.assertEqual(value['commit'], data['commit'])
        self.assertEqual(base64.b64decode(value['files'][0]['content_base64']), b'void main() {}\n')
        self.assertFalse(value['source_verified'])

    def test_isolated_eight_asset_cli_and_invalid_unbound_refusal(self):
        base, data = self.owned()
        private = base / 'worker'
        private.mkdir()
        names = ['imported_linked_commit_source.py', 'imported_linked_head_index.py', 'imported_linked_index.py',
                 'imported_head_index.py', 'imported_pack_objects.py', 'imported_commit_source.py', 'imported_index.py', 'git_head_metadata.py']
        for name in names:
            shutil.copyfile(Path(__file__).with_name(name), private / name)
        payload = private / 'request.json'
        payload.write_text(json.dumps(data))
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / names[0]), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        value = json.loads(result.stdout)
        self.assertEqual(value['status'], 'observed' if MAC else 'refused')
        self.assertEqual(result.returncode, 0 if MAC else 2)
        self.assertFalse(value['source_verified'])
        self.assertFalse((private / '__pycache__').exists())
        payload.write_text('{bad')
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / names[0]), str(payload)], capture_output=True, text=True, env={})
        value = json.loads(result.stdout)
        self.assertEqual((value['status'], value['reason']), ('refused', 'invalid_request'))
        for key in ('request_sha256', 'read_id', 'root', 'metadata_root', 'common_root'):
            self.assertIsNone(value[key])


if __name__ == '__main__':
    unittest.main()
