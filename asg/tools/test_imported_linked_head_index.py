# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned three-root/pack fixtures; no owner repository traversal or commands."""
import errno
import contextlib
import io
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

import imported_head_index as head_reader
import imported_linked_head_index as production
import imported_pack_objects as pack_module
import test_imported_head_index as head_fixture
import test_imported_index as fixture

index, linked = head_reader.index, production.linked
MAC = sys.platform == 'darwin' and hasattr(linked.fcntl, 'F_GETPATH')
LAST_REFUSAL = None
HOLD_EVENTS = []


def fingerprint(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def wire(data, expected):
    return json.dumps(dict(version=3, scope='imported-head-index-read-request',
        root=data['source'], python=data['python'], read_id='a' * 32,
        workfile_request_sha256='b' * 64, workfile_observation_sha256='c' * 64,
        index_sha256=expected['index'][1], index_byte_length=expected['index'][0],
        selected_files=expected['selected'], object_profile=head_reader.OBJECT_PROFILE,
        layout_profile=production.PROFILE, metadata_root=data['private'], common_root=data['common'],
        layout_acquisition=dict(gitfile_sha256=expected['marker'][1], gitfile_byte_length=expected['marker'][0],
                                backlink_sha256=expected['backlink'][1], backlink_byte_length=expected['backlink'][0])), separators=(',', ':'))


def observe(data, expected, mutate=None, close_stop=False, label=None):
    global LAST_REFUSAL
    readers = []
    factory, make_objects = linked._reader, production._objects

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

    def objects(facade, head):
        result = make_objects(facade, head)
        original_hold = result.store._hold
        def hold(name, limit):
            HOLD_EVENTS.append({'phase': 'before', 'name': name, 'held': len(facade.reader.fds)})
            if label == 'descriptor at hold':
                with patch.object(linked, 'DESCRIPTORS', len(facade.reader.fds)):
                    value = original_hold(name, limit)
            else:
                value = original_hold(name, limit)
            HOLD_EVENTS.append({'phase': 'after', 'name': name, 'held': len(facade.reader.fds)})
            return value
        result.store._hold = hold
        if label == 'encoded limit injected':
            result.pack.ENCODED_BYTES = 1
        return result

    original_close = production._close_owned
    def cleanup(reader):
        certain = original_close(reader)
        if close_stop:
            index._stop_requested = True
        return certain
    with patch.object(linked, '_reader', side_effect=capture), patch.object(production, '_objects', side_effect=objects), patch.object(production, '_close_owned', side_effect=cleanup):
        value = production.observe(wire(data, expected), head_reader)
    for reader in readers:
        for fd in reader.fds:
            try:
                os.fstat(fd)
            except OSError as error:
                assert error.errno == errno.EBADF
            else:
                raise AssertionError('descriptor leak')
    LAST_REFUSAL = value['reason']
    if value['status'] != 'observed':
        assert value['files'] == [] and value['object_count'] == value['object_bytes'] == 0
        assert all(value[k] is None for k in ('object_acquisition', 'reference_acquisition', 'acquisition', 'head_form', 'declared_ref', 'head_oid', 'tree_oid', 'index_sha256', 'index_byte_length', 'layout_acquisition'))
        return None
    assert value['layout_acquisition']['commondir_sha256'] == expected['commondir'][1]
    assert value['layout_acquisition']['commondir_byte_length'] == expected['commondir'][0]
    assert value['version'] == 4 and value['layout_profile'] == production.PROFILE
    assert value['request_sha256'] == hashlib.sha256(wire(data, expected).encode()).hexdigest()
    return dict(composition=dict(verifiedObjects=value['object_count'],
        wholePackIntegrityVerified=False, privateIndexMatchesHead=value['files'][0]['index_matches_tree'],
        objectAcquisition=value['object_acquisition']))

def run():
    labels=['plain','delta1','delta2','mixed','packed ref','index mode difference',
            'wrong-root pack','missing pack','pack corruption','index corruption','late pack',
            'late index','late loose appearance','Stop pread','deadline pread','descriptor at hold',
            'pack symlink','index symlink','pack hardlink','index hardlink','pack FIFO','index FIFO',
            'pack case alias','index case alias','sidecar opaque','sidecar symlink','sidecar hardlink',
            'sidecar oversized','sidecar case alias','namespace unknown','missing index','ambiguous packs',
            'header corruption','trailer mismatch','canonical mismatch','invalid delta base',
            'late sidecar','late pack lock','late private index','late private HEAD','late marker',
            'late backlink','late commondir','late private root','late common root','late source root',
            'late alternate info','late ref lock','late ref change','late private lock',
            'close EINTR','close released error','Stop after close','encoded limit injected',
            'delta32','delta33','natural object count','natural expanded bytes','unread frame changed']
    results=[]
    with tempfile.TemporaryDirectory(prefix='asg-linked-packed-object-') as temporary:
        for number,label in enumerate(labels):
            case=Path(temporary).resolve()/str(number);case.mkdir();source=case/'source';source.mkdir()
            d,loose,commit,tree=head_fixture.repository(source,symbolic=True,**({'files':{'lib/main.dart':(b'x'*32000,'100644')}} if label=='natural expanded bytes' else {}))
            contents=[(kind,head_reader.zlib.decompress(p.read_bytes()).split(b'\0',1)[1]) for (kind,oid),p in loose.items()]
            def transform(row):
                if label=='canonical mismatch' and row['kind']=='commit' and row['role']=='plain':
                    body=row['body'][:-1]+b'x';size=len(body);encoded=bytearray([0x10|(size&15)]);size>>=4
                    while size:encoded[-1]|=128;encoded.append(size&127);size>>=7
                    row['raw']=bytes(encoded)+head_reader.zlib.compress(body)
                if label=='invalid delta base' and row['role']=='delta':row['raw']=b'\x62\0'+head_reader.zlib.compress(b'\0\0')
            kinds=('commit','tree','blob') if label in ('delta1','delta2','natural object count') else ('commit',) if label in ('delta32','delta33','invalid delta base') else ('blob',) if label=='natural expanded bytes' else ()
            depth={'delta2':2,'delta32':32,'delta33':33,'natural object count':18,'natural expanded bytes':4}.get(label,1)
            raw,raw_index,rows=head_fixture.pack_fixture(contents,delta_kinds=kinds,depth=depth,extra=b'UNSELECTED-CANARY',transform=transform)
            for (kind,oid),path in loose.items():
                if label!='mixed' or kind!='commit':path.unlink()
            common=case/'common';(source/'.git').rename(common);private=common/'worktrees/owned';private.mkdir(parents=True)
            (common/'index').rename(private/'index');(common/'HEAD').rename(private/'HEAD')
            marker=source/'.git';backlink=private/'gitdir';commondir=private/'commondir';idx=private/'index';h=private/'HEAD';ref=common/'refs/heads/main'
            marker.write_text('gitdir: '+str(private)+'\n');backlink.write_text(str(marker)+'\n');commondir.write_text('../..\n')
            folder=common/'objects/pack';folder.mkdir();name='pack-'+raw[-20:].hex();pack=folder/(name+'.pack');pack_idx=folder/(name+'.idx');pack.write_bytes(raw);pack_idx.write_bytes(raw_index)
            data={'source':str(source),'private':str(private),'common':str(common),'python':str(Path(sys.executable).resolve())}
            if label=='packed ref':(common/'packed-refs').write_bytes(head_reader.PACKED_HEADER+(commit+' refs/heads/main\n').encode());ref.unlink()
            if label=='index mode difference':
                entries,_=index.decode(idx.read_bytes());e=entries[0];idx.write_bytes(fixture.encoded([fixture.entry(b'lib/main.dart',mode=0o100755,oid=bytes.fromhex(e['oid']))]))
            expected={k:fingerprint(p.read_bytes()) for k,p in [('marker',marker),('backlink',backlink),('commondir',commondir),('index',idx)]}
            expected['selected'] = d['selected_files']
            if label == 'index mode difference': expected['selected'][0]['index_mode'] = '100755'
            if label=='wrong-root pack':
                target=private/'objects';target.mkdir();folder.rename(target/'pack')
            if label=='missing pack':pack.unlink()
            if label=='pack corruption':
                changed=bytearray(pack.read_bytes());changed[rows[0]['offset']+1]^=1;pack.write_bytes(changed)
            if label in ('pack symlink','index symlink'):
                target=pack if label.startswith('pack ') else pack_idx;original_target=case/'held-target';target.rename(original_target);target.symlink_to(original_target)
            if label in ('pack hardlink','index hardlink'):os.link(pack if label.startswith('pack ') else pack_idx,case/'other-link')
            if label in ('pack FIFO','index FIFO'):
                target=pack if label.startswith('pack ') else pack_idx;target.unlink();os.mkfifo(target)
            if label in ('pack case alias','index case alias'):
                target=pack if label.startswith('pack ') else pack_idx;target.rename(folder/'temporary');(folder/'temporary').rename(target.with_name(target.name.upper()))
            if label.startswith('sidecar '):
                sidecar=folder/'multi-pack-index';sidecar.write_bytes(b'opaque')
                if label=='sidecar symlink':sidecar.rename(case/'held-sidecar');sidecar.symlink_to(case/'held-sidecar')
                if label=='sidecar hardlink':os.link(sidecar,case/'sidecar-link')
                if label=='sidecar oversized':sidecar.write_bytes(b'x'*1048577)
                if label=='sidecar case alias':sidecar.rename(folder/'temporary');(folder/'temporary').rename(folder/'Multi-pack-index')
            if label=='namespace unknown':(folder/'unknown').touch()
            if label=='missing index':pack_idx.unlink()
            extra_pack=None;extra_index=None
            if label=='ambiguous packs':
                raw2,index2,rows2=head_fixture.pack_fixture(contents,extra=b'different-extra');name2='pack-'+raw2[-20:].hex();extra_pack=folder/(name2+'.pack');extra_index=folder/(name2+'.idx');extra_pack.write_bytes(raw2);extra_index.write_bytes(index2)
            if label=='header corruption':pack.write_bytes(b'BAD!'+raw[4:])
            if label=='trailer mismatch':pack.write_bytes(raw[:-20]+b'x'*20)
            if label=='unread frame changed':
                row=next(r for r in rows if r['role']=='unselected');changed=bytearray(raw);changed[row['offset']+1]^=1;pack.write_bytes(changed)
            if label=='index corruption':
                changed=bytearray(pack_idx.read_bytes());changed[-1]^=1;pack_idx.write_bytes(changed)
            permitted=[source/'lib/main.dart',marker,backlink,commondir,idx,h,ref,common/'packed-refs',pack,pack_idx]
            permitted += [common/p.relative_to(source/'.git') for p in loose.values()]
            permitted += [p for p in (extra_pack,extra_index) if p is not None]
            allowed={(p.stat().st_dev,p.stat().st_ino) for p in permitted if p.is_file() and not p.is_symlink()}
            pack_inode=(pack.stat().st_dev,pack.stat().st_ino) if pack.is_file() else None
            extra_inode=(extra_pack.stat().st_dev,extra_pack.stat().st_ino) if extra_pack else None
            extra_ranges={(0,12),(len(raw2)-20,20)} if extra_pack else set()
            ranges={(0,12),(len(raw)-20,20)}|{(row['offset'],len(row['raw'])) for row in rows if row['role']!='unselected'}
            original=os.read;original_pread=os.pread;original_open=os.open;reads=[];pack_opens=[];original_close=os.close;close_injected=[False]
            before={p:p.read_bytes() for p in case.rglob('*') if p.is_file() and not p.is_symlink()}
            def read(fd,size):
                st=os.fstat(fd);assert(st.st_dev,st.st_ino) in allowed,'unconsented content read';assert(st.st_dev,st.st_ino) not in (pack_inode,extra_inode),'pack must use bounded pread';return original(fd,size)
            def pread(fd,size,offset):
                st=os.fstat(fd);assert(st.st_dev,st.st_ino) in allowed,'unconsented pread'
                if(st.st_dev,st.st_ino)==pack_inode:
                    assert(offset,size) in ranges,'unselected frame/range read';reads.append((offset,size))
                    if label=='Stop pread':index._stop_requested=True
                    if label=='deadline pread':index._deadline=0
                if(st.st_dev,st.st_ino)==extra_inode:assert(offset,size) in extra_ranges,'ambiguous extra selected-frame read'
                return original_pread(fd,size,offset)
            def opened(path,*args,**kwargs):
                if str(path).endswith(('.pack','.idx')):pack_opens.append(str(path))
                return original_open(path,*args,**kwargs)
            def close(fd):
                if label in ('close EINTR','close released error') and not close_injected[0]:
                    close_injected[0]=True
                    if label=='close released error':original_close(fd)
                    raise OSError(errno.EINTR,'injected close uncertainty')
                return original_close(fd)
            def mutate():
                if label=='late pack':pack.rename(folder/'old');pack.write_bytes(raw)
                if label=='late index':pack_idx.rename(folder/'old');pack_idx.write_bytes(raw_index)
                if label=='late sidecar':(folder/'multi-pack-index').write_bytes(b'appeared')
                if label=='late pack lock':pack.with_suffix('.pack.lock').touch()
                if label=='late private index':idx.write_bytes(b'changed')
                if label=='late private HEAD':h.write_text('b'*40+'\n')
                if label=='late marker':marker.write_text('gitdir: /unreviewed\n')
                if label=='late backlink':backlink.write_text('/unreviewed/.git\n')
                if label=='late commondir':commondir.write_text('../other\n')
                if label=='late private root':private.rename(private.with_name('old'));private.mkdir()
                if label=='late common root':common.rename(case/'old-common');common.mkdir()
                if label=='late source root':source.rename(case/'old-source');source.mkdir()
                if label=='late alternate info':(common/'objects/info').mkdir();(common/'objects/info/alternates').touch()
                if label=='late ref lock':(ref.parent/'main.lock').touch()
                if label=='late ref change':ref.write_text('b'*40+'\n')
                if label=='late private lock':(private/'index.lock').touch()
                if label=='late loose appearance':
                    target=common/'objects'/commit[:2]/commit[2:];target.write_bytes(b'appeared')
            HOLD_EVENTS.clear();index._stop_requested=False;refusal_reason=None
            with patch('os.close',side_effect=close),patch('os.read',side_effect=read),patch('os.pread',side_effect=pread),patch('os.open',side_effect=opened),patch('subprocess.Popen',side_effect=AssertionError('commands forbidden')):
                try:value=observe(data,expected,mutate,close_stop=label=='Stop after close',label=label)
                except (ValueError,head_reader.Refusal,pack_module.PackReadError,pack_module.PackFormatError,head_reader.zlib.error,head_reader.parser.InvalidCommitSource) as error:value=None;refusal_reason=getattr(error,'reason',type(error).__name__)
            refusal_reason=refusal_reason or LAST_REFUSAL
            accepted=label in labels[:6] or label in ('sidecar opaque','delta32','unread frame changed');assert(value is not None)==accepted,(label,value)
            if accepted:
                assert value['composition']['verifiedObjects']>=4 and not value['composition']['wholePackIntegrityVerified']
                assert value['composition']['privateIndexMatchesHead']==(label!='index mode difference')
                provenance=value['composition']['objectAcquisition']
                assert provenance['max_delta_depth']=={'delta1':1,'delta2':2,'delta32':32}.get(label,0)
                assert provenance['loose_object_count']==(1 if label=='mixed' else 0)
                assert provenance['packed_object_count']==(3 if label=='mixed' else 4+({'delta1':4,'delta2':8,'delta32':32}.get(label,0)))
                assert not provenance['whole_pack_integrity_verified']
            if label=='descriptor at hold':assert HOLD_EVENTS and not any(e['phase']=='after' for e in HOLD_EVENTS) and not any(name.endswith('.pack') for name in pack_opens)
            if not label.startswith('late '):assert before=={p:p.read_bytes() for p in before}
            if label in ('delta33','natural object count','natural expanded bytes','encoded limit injected'):assert refusal_reason=='bounds',(label,refusal_reason)
            if label.startswith('close '):assert close_injected[0]
            results.append({'case':label,'observed':accepted,'packPreadCalls':len(reads),'holdAttempts':sum(e['phase']=='before' for e in HOLD_EVENTS),'refusalReason':refusal_reason})
            index._stop_requested=False;index._deadline=None
    return results



class LinkedHeadTests(unittest.TestCase):
    def tearDown(self):
        index._stop_requested = False
        index._deadline = None

    @unittest.skipUnless(MAC, 'Mac explicit held-root profile')
    def test_reviewed_59_case_pack_matrix(self):
        cases = run()
        self.assertEqual(len(cases), 59)
        self.assertEqual(sum(c['observed'] for c in cases), 9)

    def owned(self, symbolic=True):
        temporary = tempfile.TemporaryDirectory(prefix='asg-linked-head-cli-')
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name).resolve()
        source = base / 'source'
        source.mkdir()
        d, objects, commit, tree = head_fixture.repository(source, symbolic=symbolic)
        common = base / 'common'
        (source / '.git').rename(common)
        private = common / 'worktrees/owned'
        private.mkdir(parents=True)
        for name in ('index', 'HEAD'):
            (common / name).rename(private / name)
        marker, backlink, commondir = source / '.git', private / 'gitdir', private / 'commondir'
        marker.write_text('gitdir: ' + str(private) + '\n')
        backlink.write_text(str(marker) + '\n')
        commondir.write_text('../..\n')
        data = dict(source=str(source), private=str(private), common=str(common), python=d['python'])
        expected = dict(marker=fingerprint(marker.read_bytes()), backlink=fingerprint(backlink.read_bytes()),
                        commondir=fingerprint(commondir.read_bytes()), index=fingerprint((private / 'index').read_bytes()), selected=d['selected_files'])
        return base, data, expected

    def test_strict_wire_before_io(self):
        _, data, expected = self.owned()
        raw = wire(data, expected)
        d = json.loads(raw)
        variants = ['[]', ' ' * 16385, '{"vers\\u0069on":3,' + raw[1:]]
        for update in (dict(version=True), dict(version=3.0), dict(extra=False), dict(common_root=False),
                       dict(layout_profile='other'), dict(object_profile='other'), dict(read_id='0' * 32),
                       dict(common_root=d['root']), dict(metadata_root=d['common_root'] + '/not-worktrees/owned'),
                       dict(layout_acquisition=None), dict(selected_files=[])):
            variants.append(json.dumps({**d, **update}))
        with patch.object(linked, '_reader', side_effect=AssertionError('No root IO')), patch.object(production, '_runtime', side_effect=AssertionError('No runtime IO')):
            for bad in variants:
                with self.subTest(raw=bad[:80]), self.assertRaises(ValueError):
                    production.observe(bad, head_reader)
        captured = production.request(raw, head_reader)
        d['selected_files'][0]['path'] = 'lib/other.dart'
        self.assertEqual(captured['selected_files'][0]['path'], 'lib/main.dart')

    def test_non_mac_pre_io_refusal(self):
        _, data, expected = self.owned()
        with patch.object(production.sys, 'platform', 'linux'), patch.object(linked, '_reader', side_effect=AssertionError('No root IO')):
            value = production.observe(wire(data, expected), head_reader)
        self.assertEqual((value['status'], value['reason']), ('refused', 'unsupported_layout'))
        self.assertIsNone(value['layout_acquisition'])

    @unittest.skipUnless(MAC, 'Mac explicit held-root profile')
    def test_working_snapshot_and_spelling_gate_objects(self):
        _, data, expected = self.owned()
        source = Path(data['source']) / 'lib/main.dart'
        raw = source.read_bytes()
        for change in ('bytes', 'mode', 'case', 'symlink', 'hardlink'):
            with self.subTest(change=change):
                if change == 'bytes': source.write_bytes(b'changed')
                elif change == 'mode': source.chmod(0o755)
                elif change == 'case': source.rename(source.with_name('Main.dart'))
                elif change == 'symlink': source.rename(source.with_name('original')); source.symlink_to(source.with_name('original'))
                else: os.link(source, source.with_name('peer'))
                with patch.object(production, '_objects', side_effect=AssertionError('No objects before working proof')):
                    value = production.observe(wire(data, expected), head_reader)
                self.assertNotEqual(value['status'], 'observed')
                self.assertIsNone(value['object_acquisition'])
                if change == 'case': source.with_name('Main.dart').rename(source)
                elif change == 'symlink': source.unlink(); source.with_name('original').rename(source)
                elif change == 'hardlink': source.with_name('peer').unlink()
                source.write_bytes(raw)
                source.chmod(0o600)

    @unittest.skipUnless(MAC, 'Mac explicit held-root profile')
    def test_commondir_does_not_supply_common_authority(self):
        _, data, expected = self.owned()
        marker = Path(data['private']) / 'commondir'
        for raw in (b'../other\n', b'/unreviewed\n', b'../..\nextra', b'../..\0'):
            marker.write_bytes(raw)
            roots = []
            original = index.metadata.Reader.root
            def root(reader, path):
                roots.append(path)
                return original(reader, path)
            with patch.object(index.metadata.Reader, 'root', root):
                value = production.observe(wire(data, expected), head_reader)
            self.assertNotEqual(value['status'], 'observed')
            self.assertNotIn(data['common'], roots)
        marker.write_bytes(b'../..')
        self.assertEqual(production.observe(wire(data, expected), head_reader)['status'], 'observed')

    @unittest.skipUnless(MAC, 'Mac explicit held-root profile')
    def test_detached_head_and_loose_only_and_bounds(self):
        _, data, expected = self.owned(symbolic=False)
        value = production.observe(wire(data, expected), head_reader)
        self.assertEqual(value['status'], 'observed')
        self.assertEqual(value['head_form'], 'direct_oid')
        self.assertEqual(value['reference_acquisition']['source'], 'head')
        self.assertEqual(value['object_acquisition']['packed_object_count'], 0)
        with patch.object(head_reader, 'RESPONSE_LIMIT', 128):
            value = production.observe(wire(data, expected), head_reader)
        self.assertEqual(value['reason'], 'bounds')
        for scope, name in ((data['source'], 'outside'), (data['private'], 'meta'), (data['common'], 'other')):
            created = []
            for i in range(65):
                p = Path(scope) / (name + str(i));p.touch();created.append(p)
            value = production.observe(wire(data, expected), head_reader)
            self.assertEqual(value['reason'], 'bounds')
            for p in created: p.unlink()

    @unittest.skipUnless(MAC, 'Mac explicit held-root profile')
    def test_late_cli_stop_serializes_version4_without_facts(self):
        base, data, expected = self.owned()
        payload = base / 'payload.json'
        payload.write_text(wire(data, expected))
        original_observe, original_dumps = production.observe, json.dumps
        active = []

        def capture(raw, head):
            active.append(head)
            return original_observe(raw, head)

        def dumps(value, *args, **kwargs):
            result = original_dumps(value, *args, **kwargs)
            # The candidate is serialized once under held fences, then again at
            # CLI publication. Interrupt precisely at the latter boundary.
            if (active and isinstance(value, dict) and value.get('version') == 4
                    and value.get('status') == 'observed' and active[0].index._deadline is None):
                active[0].index._stop_requested = True
            return result
        stdout = io.StringIO()
        old_mask = os.umask(0o077)
        try:
            with patch.object(production, 'observe', side_effect=capture), patch('json.dumps', side_effect=dumps), contextlib.redirect_stdout(stdout):
                code = production.main([str(payload)])
        finally:
            os.umask(old_mask)
        value = json.loads(stdout.getvalue())
        self.assertEqual(code, 2)
        self.assertEqual((value['version'], value['status'], value['reason']), (4, 'stopped', 'stopped'))
        self.assertEqual(value['files'], [])
        self.assertEqual(value['object_count'], 0)
        for key in ('object_acquisition', 'reference_acquisition', 'layout_acquisition', 'index_byte_length', 'index_sha256', 'head_oid', 'tree_oid'):
            self.assertIsNone(value[key])
        active[0].index._stop_requested = False

    def test_isolated_seven_asset_cli_and_legacy_compatibility(self):
        base, data, expected = self.owned()
        private = base / 'worker'
        private.mkdir()
        names = ['imported_linked_head_index.py', 'imported_linked_index.py', 'imported_head_index.py',
                 'imported_pack_objects.py', 'imported_commit_source.py', 'imported_index.py', 'git_head_metadata.py']
        for name in names:
            shutil.copyfile(Path(__file__).with_name(name), private / name)
        payload = private / 'request.json'
        payload.write_text(wire(data, expected))
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / names[0]), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        value = json.loads(result.stdout)
        self.assertEqual(value['status'], 'observed' if MAC else 'refused')
        self.assertEqual(value['version'], 4)
        self.assertFalse((private / '__pycache__').exists())
        for name in ('imported_linked_head_index.py', 'imported_linked_index.py'):
            (private / name).unlink()
        legacy = json.loads(wire(data, expected))
        for key in ('layout_profile', 'metadata_root', 'common_root', 'layout_acquisition'): del legacy[key]
        legacy['version'] = 2
        payload.write_text(json.dumps(legacy))
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / 'imported_head_index.py'), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        self.assertEqual(json.loads(result.stdout)['version'], 3)
        self.assertNotIn('layout_profile', json.loads(result.stdout))


if __name__ == '__main__':
    unittest.main()
