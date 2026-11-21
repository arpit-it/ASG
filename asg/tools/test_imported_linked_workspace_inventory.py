# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned fixture matrix for joint linked-index/literal workspace names."""
import errno
import hashlib
import io
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import ExitStack
from unittest.mock import patch

import imported_linked_workspace_inventory as production
import test_imported_index as fixture

# During a disjoint handoff, use the integration owner's exact unchanged hook
# fixture in a private directory. Integrated runs use the canonical sibling.
ASSET_ROOT = Path(__file__).parent
FIXTURE_SOURCE = Path(os.environ.get('ASG_INVENTORY_FIXTURE_SOURCE', str(ASSET_ROOT / 'imported_workspace_inventory.py')))
_fixture_directory = tempfile.TemporaryDirectory(prefix='asg-linked-inventory-module-')
_fixture_root = Path(_fixture_directory.name)
for _name in ('imported_index.py', 'git_head_metadata.py'):
    shutil.copyfile(ASSET_ROOT / _name, _fixture_root / _name)
shutil.copyfile(FIXTURE_SOURCE, _fixture_root / 'imported_workspace_inventory.py')
_spec = importlib.util.spec_from_file_location('asg_linked_inventory_test_fixture', _fixture_root / 'imported_workspace_inventory.py')
inventory = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = inventory
_spec.loader.exec_module(inventory)
index, linked = inventory.index, production.linked
PROFILE = production.PROFILE
MAC = sys.platform == 'darwin' and hasattr(linked.fcntl, 'F_GETPATH')


def identity(raw):
    return len(raw), hashlib.sha256(raw).hexdigest()


def observe(raw, mutate=None, close_mode=None, callers=None, mutate_at=1):
    original_factory = production._inventory

    def factory(data, module):
        joint = original_factory(data, module)
        if callers is not None:
            callers.append(joint)
        fence, close = joint.fence, joint.reader.close
        count = 0

        def final_fence():
            nonlocal count
            count += 1
            if mutate is not None and count == mutate_at:
                mutate()
            fence()

        def cleanup():
            joint.closed_fds = tuple(joint.reader.fds)
            joint.fd_high_water = len(joint.closed_fds)
            original_close, position = os.close, 0

            def close_one(fd):
                nonlocal position
                position += 1
                trigger = 1 if close_mode and close_mode.endswith('first') else max(1, len(joint.closed_fds) // 2) if close_mode and close_mode.endswith('middle') else len(joint.closed_fds)
                if position == trigger:
                    if close_mode and close_mode.startswith('stop'):
                        index._stop_requested = True
                    if close_mode and close_mode.startswith('deadline'):
                        index._deadline = 0
                    if close_mode == 'eintr-middle':
                        raise OSError(errno.EINTR, 'owned injected interrupt')
                original_close(fd)
            with patch('os.close', side_effect=close_one):
                close()
        joint.fence, joint.reader.close = final_fence, cleanup
        return joint

    with patch.object(production, '_inventory', side_effect=factory):
        return production.observe(raw, inventory)

def run():
    cases=[]
    with tempfile.TemporaryDirectory(prefix='asg-linked-inventory-v2-') as temporary:
        base=Path(temporary).resolve()
        def case(label, observed=False, setup=None, mutate=None, edit=None, raw_override=None, close_mode=None, check=None, mutate_at=1, limits=None, expected_reason=None):
            folder=base/str(len(cases));folder.mkdir();root=folder/'source';meta=folder/'private'
            root.mkdir();meta.mkdir();(root/'lib').mkdir()
            target=root/'lib/main.dart';target.write_bytes(b'owned working content must not be read');target.chmod(0o644)
            (root/'lib/extra.txt').write_bytes(b'unindexed content must not be read')
            marker=root/'.git';backlink=meta/'gitdir';marker.write_text('gitdir: '+str(meta)+'\n');backlink.write_text(str(marker)+'\n')
            raw_index=fixture.encoded([fixture.entry()]);(meta/'index').write_bytes(raw_index)
            (meta/'commondir').symlink_to(folder/'never-follow');(meta/'HEAD').write_bytes(b'never read')
            proof={'gitfile_sha256':identity(marker.read_bytes())[1],'gitfile_byte_length':marker.stat().st_size,
                   'backlink_sha256':identity(backlink.read_bytes())[1],'backlink_byte_length':backlink.stat().st_size}
            data={'version':2,'scope':'imported-workspace-inventory-request','root':str(root),
                  'metadata_root':str(meta),'python':str(Path(sys.executable).resolve()),'inventory_id':'a'*32,
                  'index_request_sha256':'b'*64,'index_observation_sha256':'c'*64,
                  'index_sha256':identity(raw_index)[1],'index_byte_length':len(raw_index),'scope_paths':['lib'],
                  'layout_profile':PROFILE,'layout_acquisition':proof}
            if setup:setup(root,meta,data)
            root=Path(data['root']);meta=Path(data['metadata_root']);marker=root/'.git';backlink=meta/'gitdir';proof=data['layout_acquisition']
            raw=json.dumps(data,separators=(',',':'))
            if edit:raw=edit(raw)
            if raw_override is not None:raw=raw_override
            before={p:p.read_bytes() for p in folder.rglob('*') if p.is_file() and not p.is_symlink()}
            allowed={(p.stat().st_dev,p.stat().st_ino) for p in [marker,backlink,meta/'index'] if p.exists()}
            original_read=os.read;calls=[];runtime=[];original_runtime=linked._interpreter
            def read(fd,length):
                st=os.fstat(fd);assert(st.st_dev,st.st_ino)in allowed,'unconsented content read';return original_read(fd,length)
            def interpreter(*args):runtime.append(True);return original_runtime(*args)
            index._stop_requested=False;index._deadline=None
            if label=='early Stop':index._stop_requested=True
            with ExitStack() as stack:
                stack.enter_context(patch('os.read',side_effect=read))
                stack.enter_context(patch('subprocess.Popen',side_effect=AssertionError('No external command')))
                stack.enter_context(patch.object(linked,'_interpreter',side_effect=interpreter))
                if limits:
                    stack.enter_context(patch.dict(inventory.__dict__,limits))
                if edit or raw_override is not None:
                    for name in ['open','stat','scandir','readlink']:
                        stack.enter_context(patch('os.'+name,side_effect=AssertionError('Invalid request reached filesystem')))

                try:value=observe(raw,None if mutate is None else lambda:mutate(root,meta),close_mode,calls,mutate_at)
                except ValueError:value=None
            if edit or raw_override is not None or label=='early Stop':assert not calls and not runtime,'invalid input reached host IO'
            assert(value is not None and value['status']=='observed')==observed,(label,value)
            for joint in calls:
                for fd in joint.closed_fds:
                    try:os.fstat(fd)
                    except OSError as e:assert e.errno==9
                    else:raise AssertionError('descriptor leak')
            if value is not None:
                assert value['request_sha256']==hashlib.sha256(raw.encode()).hexdigest()
                assert value['version']==2 and value['layout_profile']==PROFILE and value['metadata_root']==data['metadata_root']
                assert all(value[k] is False for k in ['git_state_verified','repository_authenticated','mutation_authorized','commit_authorized'])
                assert value['git_untracked']==value['git_ignored']==value['git_filters']==value['common_objects']=='unknown'
                if observed:assert value['layout_acquisition']==proof
                else:
                    assert value['layout_acquisition'] is None and value['index_sha256'] is None and value['index_byte_length'] is None
                    assert value['files']==value['scope_paths']==value['index_paths_not_seen']==[]
            if expected_reason is not None:assert value['reason']==expected_reason,(label,value)
            if label.startswith('Stop') or label=='early Stop':assert value['status']=='stopped' and value['reason']=='stopped'
            if label.startswith('deadline'):assert value['status']=='unavailable' and value['reason']=='unavailable'
            if label.startswith('late ') or label.startswith('second fence'):assert value['status']=='changed' and value['reason']=='changed',(label,value)
            if check:check(value)
            if not mutate:assert before=={p:p.read_bytes() for p in before},'reader wrote fixture'
            index._stop_requested=False;index._deadline=None
            cases.append({'case':label,'observed':observed,'retainedFdHighWater':max((j.fd_high_water for j in calls),default=0)})
        def index_data(meta,data,names):
            raw=fixture.encoded([fixture.entry(n.encode()) for n in names]);(meta/'index').write_bytes(raw)
            data.update(index_sha256=identity(raw)[1],index_byte_length=len(raw))
        def missing_check(value):assert value['index_paths_not_seen']==['lib/main.dart']
        def many(root,meta,data,count):
            (root/'lib/extra.txt').unlink()
            for i in range(count-1):(root/('lib/f%03d.txt'%i)).write_bytes(b'not read')
        def scope_pair(root,meta,data):
            (root/'test').mkdir();(root/'test/z.dart').write_bytes(b'not read');data['scope_paths']=['lib','test']
        def shared_prefix(root,meta,data):
            (root/'lib/a').mkdir();(root/'lib/b').mkdir();(root/'lib/a/a.txt').write_bytes(b'not read');(root/'lib/b/b.txt').write_bytes(b'not read');data['scope_paths']=['lib/a','lib/b']
        case('matching',True)
        def asymmetric(root,meta,data):
            parent=meta.parent/'nested';parent.mkdir();deeper=parent/'private';meta.rename(deeper)
            (root/'.git').write_text('gitdir: '+str(deeper)+'\n')
            data['metadata_root']=str(deeper)
            data['layout_acquisition']['gitfile_sha256']=identity((root/'.git').read_bytes())[1]
            data['layout_acquisition']['gitfile_byte_length']=(root/'.git').stat().st_size
        case('asymmetric deeper metadata root',True,setup=asymmetric)

        case('missing indexed name',True,setup=lambda r,m,d:(r/'lib/main.dart').unlink(),check=missing_check)
        case('root scope excludes .git',True,setup=lambda r,m,d:d.update(scope_paths=['.']))
        case('disjoint scopes',True,setup=scope_pair)
        case('shared prefix scopes',True,setup=shared_prefix)
        case('absent reviewed scope',setup=lambda r,m,d:d.update(scope_paths=['absent']))
        case('scope is indexed leaf',setup=lambda r,m,d:d.update(scope_paths=['lib/main.dart']))
        case('indexed ancestor is file',setup=lambda r,m,d:index_data(m,d,['lib']))
        case('indexed descendant conflicts file',setup=lambda r,m,d:index_data(m,d,['lib/main.dart/x']))
        case('out of scope case namespace conflict',setup=lambda r,m,d:index_data(m,d,['lib/main.dart','other/A.dart','other/a.dart']))
        case('out of scope ancestor conflict',setup=lambda r,m,d:index_data(m,d,['lib/main.dart','other','other/a']))
        case('case alias',setup=lambda r,m,d:(r/'lib/main.dart').rename(r/'lib/Main.dart'))
        case('source symlink',setup=lambda r,m,d:((r/'lib/main.dart').unlink(),(r/'lib/main.dart').symlink_to(r/'lib/extra.txt')))
        case('source hardlink',setup=lambda r,m,d:os.link(r/'lib/main.dart',r/'lib/peer'))
        case('marker bytes changed',setup=lambda r,m,d:(r/'.git').write_text('gitdir: /unreviewed\n'))
        case('backlink bytes changed',setup=lambda r,m,d:(m/'gitdir').write_text('/unreviewed/.git\n'))
        case('index changed',setup=lambda r,m,d:(m/'index').write_bytes(b'changed'))
        case('index lock',setup=lambda r,m,d:(m/'index.lock').write_bytes(b''))
        case('late marker inode',mutate=lambda r,m:((r/'.git').rename(r/'old'),(r/'.git').write_bytes((r/'old').read_bytes())))
        case('late backlink inode',mutate=lambda r,m:((m/'gitdir').rename(m/'old'),(m/'gitdir').write_bytes((m/'old').read_bytes())))
        case('late index inode',mutate=lambda r,m:((m/'index').rename(m/'old'),(m/'index').write_bytes((m/'old').read_bytes())))
        case('late index lock',mutate=lambda r,m:(m/'index.lock').write_bytes(b''))
        case('late root inode',mutate=lambda r,m:(r.rename(r.with_name('source-old')),r.mkdir()))
        case('late metadata root inode',mutate=lambda r,m:(m.rename(m.with_name('private-old')),m.mkdir()))
        case('late root case',mutate=lambda r,m:r.rename(r.with_name('Source')))
        case('late metadata root case',mutate=lambda r,m:m.rename(m.with_name('Private')))
        case('late selected catalog',mutate=lambda r,m:(r/'lib/new').write_bytes(b''))
        case('late root catalog',mutate=lambda r,m:(r/'new').write_bytes(b''))
        case('late leaf inode',mutate=lambda r,m:((r/'lib/main.dart').rename(r/'lib/old'),(r/'lib/main.dart').write_bytes(b'new')))
        case('late leaf mode',mutate=lambda r,m:(r/'lib/main.dart').chmod(0o755))
        case('late missing indexed path appears',setup=lambda r,m,d:(r/'lib/main.dart').unlink(),mutate=lambda r,m:(r/'lib/main.dart').write_bytes(b'appeared'))
        case('natural joint FD exact boundary',True,setup=lambda r,m,d:many(r,m,d,127-(2*len(r.parts)+4)))
        case('natural joint FD overflow',setup=lambda r,m,d:many(r,m,d,128-(2*len(r.parts)+4)),expected_reason='bounds')
        case('root catalog64 exact',True,setup=lambda r,m,d:[(r/('outside%02d'%i)).mkdir() for i in range(62)])
        case('root catalog64 overflow',setup=lambda r,m,d:[(r/('outside%02d'%i)).mkdir() for i in range(63)],expected_reason='bounds')
        def missing_names(root,meta,data,count,length=24):
            names=['lib/main.dart']+['lib/'+('%04d'%i)+'x'*(length-8) for i in range(count)]
            index_data(meta,data,sorted(names))
        def depth(root,meta,data,count):
            parent=root/'lib'
            for i in range(count):parent=parent/('d%d'%i);parent.mkdir()
        case('missing result count exact256',True,setup=lambda r,m,d:missing_names(r,m,d,254))
        case('missing result count overflow257',setup=lambda r,m,d:missing_names(r,m,d,255),expected_reason='bounds')
        case('missing aggregate names below64KiB',True,setup=lambda r,m,d:missing_names(r,m,d,63,1024))
        case('missing aggregate names beyond64KiB',setup=lambda r,m,d:missing_names(r,m,d,64,1024),expected_reason='bounds')
        case('depth8 exact',True,setup=lambda r,m,d:depth(r,m,d,7))
        case('depth9 overflow',setup=lambda r,m,d:depth(r,m,d,8),expected_reason='bounds')
        case('namespace count guard',limits={'INDEX_NAMESPACE_COUNT':1},expected_reason='bounds')
        case('namespace byte guard',limits={'INDEX_NAMESPACE_BYTES':5},expected_reason='bounds')
        case('directory count guard',limits={'DIRECTORIES':1},expected_reason='bounds')
        case('path length guard',limits={'PATH_BYTES':5},expected_reason='bounds')
        case('response size guard',limits={'RESPONSE_LIMIT':128},expected_reason='bounds')
        case('nested git refuses',setup=lambda r,m,d:(r/'lib/.git').mkdir())
        case('scope directory symlink refuses',setup=lambda r,m,d:((r/'alias').symlink_to(r/'lib'),d.update(scope_paths=['alias'])))
        case('early Stop')
        case('Stop at candidate',mutate=lambda r,m:setattr(index,'_stop_requested',True))
        case('deadline at candidate',mutate=lambda r,m:setattr(index,'_deadline',0))
        for phase in ['first','middle','last']:
            case('Stop during close '+phase,close_mode='stop-'+phase)
            case('deadline during close '+phase,close_mode='deadline-'+phase)
        case('interrupted close refuses facts and retries owned cleanup',close_mode='eintr-middle',expected_reason='unavailable')
        case('second fence catalog mutation',mutate=lambda r,m:(r/'lib/new').write_bytes(b''),mutate_at=2)
        case('second fence index lock',mutate=lambda r,m:(m/'index.lock').write_bytes(b''),mutate_at=2)
        case('out of scope content metadata may change',True,setup=lambda r,m,d:(r/'outside.txt').write_bytes(b'outside'),mutate=lambda r,m:(r/'outside.txt').write_bytes(b'new content'))
        case('missing selected subtree refuses scope',setup=lambda r,m,d:((r/'lib/main.dart').unlink(),(r/'lib/extra.txt').unlink(),(r/'lib').rmdir()))
        case('empty selected directory yields missing declaration',True,setup=lambda r,m,d:((r/'lib/main.dart').unlink(),(r/'lib/extra.txt').unlink()),check=missing_check)
        case('missing indexed descendants of present subdir',True,setup=lambda r,m,d:((r/'lib/sub').mkdir(),index_data(m,d,['lib/sub/absent.dart'])),check=lambda value:None)

        for label,changes in [('version boolean',{'version':True}),('version float',{'version':2.0}),('profile changed',{'layout_profile':'other'}),('scope changed',{'scope':'other'}),('extra key',{'extra':False}),('bad nonce',{'inventory_id':'0'*32}),('bool index size',{'index_byte_length':True}),('bad parent label',{'index_request_sha256':'bad'}),('metadata bool',{'metadata_root':False}),('overlapping root',{'metadata_root':'/'}),('empty scopes',{'scope_paths':[]}),('nested scopes',{'scope_paths':['lib','lib/a']}),('aliased scopes',{'scope_paths':['LIB','lib']}),('unsorted scopes',{'scope_paths':['test','lib']}),('traversal scopes',{'scope_paths':['lib/../x']}),('git scope',{'scope_paths':['.git']}),('root combined scope',{'scope_paths':['.','lib']}),('proof null',{'layout_acquisition':None})]:
            case(label,edit=lambda raw,changes=changes:json.dumps({**json.loads(raw),**changes}))
        for key,value in [('gitfile_byte_length',True),('backlink_sha256','d'*64),('extra',False)]:
            case('proof '+key,edit=lambda raw,key=key,value=value:json.dumps({**json.loads(raw),'layout_acquisition':{**json.loads(raw)['layout_acquisition'],key:value}}))
        case('duplicate escaped key',edit=lambda raw:'{"vers\\u0069on":2,'+raw[1:])
        case('oversized request',raw_override=' '*16385)
        case('nonobject request',raw_override='[]')
    return cases



class LinkedInventoryTests(unittest.TestCase):
    def tearDown(self):
        index._stop_requested = False
        index._deadline = None

    @unittest.skipUnless(MAC, 'Mac held-root inventory profile')
    def test_reviewed_89_case_joint_read_matrix(self):
        cases = run()
        self.assertEqual(len(cases), 89)
        self.assertEqual(sum(case['observed'] for case in cases), 14)

    def owned(self):
        temporary = tempfile.TemporaryDirectory(prefix='asg-linked-inventory-cli-')
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name).resolve()
        root, meta = base / 'root', base / 'meta'
        root.mkdir()
        meta.mkdir()
        (root / 'lib').mkdir()
        (root / 'lib/main.dart').write_bytes(b'never read source bytes')
        (root / 'lib/extra.txt').write_bytes(b'never read extra bytes')
        marker, backlink = root / '.git', meta / 'gitdir'
        marker.write_text('gitdir: ' + str(meta) + '\n')
        backlink.write_text(str(marker) + '\n')
        raw = fixture.encoded([fixture.entry()])
        (meta / 'index').write_bytes(raw)
        (meta / 'commondir').symlink_to(base / 'never-open')
        (meta / 'HEAD').write_bytes(b'never read')
        proof = dict(gitfile_sha256=identity(marker.read_bytes())[1], gitfile_byte_length=marker.stat().st_size,
                     backlink_sha256=identity(backlink.read_bytes())[1], backlink_byte_length=backlink.stat().st_size)
        data = dict(version=2, scope='imported-workspace-inventory-request', root=str(root),
                    python=str(Path(sys.executable).resolve()), inventory_id='a' * 32,
                    index_request_sha256='b' * 64, index_observation_sha256='c' * 64,
                    index_sha256=identity(raw)[1], index_byte_length=len(raw), scope_paths=['lib'],
                    layout_profile=PROFILE, metadata_root=str(meta), layout_acquisition=proof)
        return base, data

    def test_non_mac_refuses_before_root_io(self):
        _, data = self.owned()
        with patch.object(production.sys, 'platform', 'linux'), patch.object(production, '_inventory', side_effect=AssertionError('No root IO')), patch.object(linked, '_interpreter', side_effect=AssertionError('No runtime IO')):
            value = production.observe(json.dumps(data), inventory)
        self.assertEqual((value['status'], value['reason']), ('unsupported', 'unsupported_layout'))
        self.assertIsNone(value['layout_acquisition'])
        self.assertEqual(value['files'], [])

    def test_invalid_request_before_io_and_private_selection(self):
        _, data = self.owned()
        raw = json.dumps(data)
        parsed = production.request(raw, inventory)
        data['scope_paths'][0] = '.git'
        data['layout_acquisition']['gitfile_sha256'] = 'f' * 64
        self.assertEqual(parsed['scope_paths'], ('lib',))
        self.assertNotEqual(parsed['layout_acquisition']['gitfile_sha256'], 'f' * 64)
        with patch.object(linked, '_interpreter', side_effect=AssertionError('No runtime IO')), patch.object(production, '_inventory', side_effect=AssertionError('No root IO')):
            for bad in ('[]', ' ' * 16385, raw.replace('"version": 2', '"version": true')):
                with self.assertRaises(ValueError):
                    production.observe(bad, inventory)

    def test_isolated_five_asset_cli_and_legacy_three_asset_cli(self):
        base, data = self.owned()
        private = base / 'private'
        private.mkdir()
        for name in ('imported_linked_workspace_inventory.py', 'imported_linked_index.py', 'imported_index.py', 'git_head_metadata.py'):
            shutil.copyfile(ASSET_ROOT / name, private / name)
        shutil.copyfile(FIXTURE_SOURCE, private / 'imported_workspace_inventory.py')
        payload = private / 'request.json'
        payload.write_text(json.dumps(data))
        paths = [Path(data['root']) / '.git', Path(data['root']) / 'lib/main.dart', Path(data['root']) / 'lib/extra.txt', Path(data['metadata_root']) / 'gitdir', Path(data['metadata_root']) / 'index']
        before = {p: p.read_bytes() for p in paths}
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / 'imported_linked_workspace_inventory.py'), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        value = json.loads(result.stdout)
        self.assertEqual(value['status'], 'observed' if MAC else 'unsupported')
        self.assertEqual(result.returncode, 0 if MAC else 2)
        self.assertEqual(before, {p: p.read_bytes() for p in paths})
        self.assertFalse((private / '__pycache__').exists())
        if MAC:
            self.assertEqual(value['layout_acquisition'], data['layout_acquisition'])
            self.assertEqual(value['files'], [{'path': 'lib/extra.txt', 'index_declaration': 'not_declared'}, {'path': 'lib/main.dart', 'index_declaration': 'indexed'}])
        for name in ('imported_linked_workspace_inventory.py', 'imported_linked_index.py'):
            (private / name).unlink()
        for key in ('layout_profile', 'metadata_root', 'layout_acquisition'):
            del data[key]
        data['version'] = 1
        payload.write_text(json.dumps(data))
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / 'imported_workspace_inventory.py'), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        value = json.loads(result.stdout)
        self.assertEqual(value['version'], 1)
        self.assertNotIn('layout_acquisition', value)
        self.assertEqual(value['status'], 'unsupported')

    def test_legacy_cli_final_stop_preserves_linked_envelope(self):
        base, data = self.owned()
        payload = base / 'final-stop.json'
        raw = json.dumps(data)
        payload.write_text(raw)
        def late_stop(_):
            index._stop_requested = True
            value = inventory.response(hashlib.sha256(raw.encode()).hexdigest(), 'observed', None)
            value.update(index_sha256=data['index_sha256'], index_byte_length=data['index_byte_length'],
                         scope_paths=list(data['scope_paths']),
                         files=[{'path': 'lib/main.dart', 'index_declaration': 'indexed'}],
                         index_paths_not_seen=['lib/missing.dart'])
            return production._extend(value, data, data['layout_acquisition'])
        output = io.StringIO()
        previous_mask = os.umask(0o077)
        try:
            with patch.object(inventory, 'observe', side_effect=late_stop), patch('signal.signal'), patch('sys.stdout', output):
                self.assertEqual(inventory.main([str(payload)]), 2)
            value = json.loads(output.getvalue())
            self.assertEqual((value['version'], value['status'], value['reason']), (2, 'stopped', 'stopped'))
            self.assertEqual(value['layout_profile'], production.PROFILE)
            self.assertEqual(value['metadata_root'], data['metadata_root'])
            self.assertEqual(value['common_objects'], 'unknown')
            self.assertIsNone(value['layout_acquisition'])
            self.assertIsNone(value['index_sha256'])
            self.assertIsNone(value['index_byte_length'])
            self.assertEqual(value['files'], [])
            self.assertEqual(value['scope_paths'], [])
            self.assertEqual(value['index_paths_not_seen'], [])
        finally:
            os.umask(previous_mask)
            index._stop_requested = False

    @unittest.skipUnless(MAC, 'Mac held-root inventory profile')
    def test_repeated_interrupted_owned_close_recovers_but_refuses(self):
        _, data = self.owned()
        original_close, interrupted = os.close, {}
        readers = []
        factory = production._inventory

        def capture(parsed, module):
            joint = factory(parsed, module)
            readers.append(joint.reader)
            return joint

        def close(fd):
            if readers and fd == readers[0].fds[len(readers[0].fds) // 2] and interrupted.get(fd, 0) < 2:
                interrupted[fd] = interrupted.get(fd, 0) + 1
                raise OSError(errno.EINTR, 'owned interrupted close')
            return original_close(fd)
        with patch.object(production, '_inventory', side_effect=capture), patch('os.close', side_effect=close):
            value = production.observe(json.dumps(data), inventory)
        self.assertEqual(list(interrupted.values()), [2])
        self.assertEqual((value['status'], value['reason']), ('unavailable', 'unavailable'))
        self.assertEqual(value['files'], [])
        self.assertIsNone(value['layout_acquisition'])
        for reader in readers:
            for fd in reader.fds:
                with self.assertRaises(OSError):
                    os.fstat(fd)


if __name__ == '__main__':
    unittest.main()
