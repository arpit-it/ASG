# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Owned joint-read adversaries adapted from the reviewed 64-case prerequisite."""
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

import imported_workfile_comparison as workfile
import imported_linked_workfile_comparison as production
import test_imported_index as fixture

index = workfile.index
linked = production.linked
MAC = sys.platform == 'darwin' and hasattr(linked.fcntl, 'F_GETPATH')

def fingerprint(raw):return (len(raw),hashlib.sha256(raw).hexdigest())
def blob(raw):return hashlib.sha1(b'blob '+str(len(raw)).encode()+b'\0'+raw).hexdigest()

PROFILE=production.PROFILE
CATALOG_COUNT=32;CATALOG_NAMES=65536
LEGACY_KEYS={'version','scope','root','python','comparison_id','index_request_sha256','index_observation_sha256','index_sha256','index_byte_length','selected_files'}
def wire(data,expected):
 return json.dumps({'version':2,'scope':'imported-workfile-comparison-request','root':data['root'],'python':data['python'],'comparison_id':data['read_id'],'index_request_sha256':'b'*64,'index_observation_sha256':'c'*64,'index_sha256':expected['index'][1],'index_byte_length':expected['index'][0],'selected_files':expected['selected'],'layout_profile':PROFILE,'metadata_root':data['metadata_root'],'layout_acquisition':{'gitfile_sha256':expected['gitfile'][1],'gitfile_byte_length':expected['gitfile'][0],'backlink_sha256':expected['backlink'][1],'backlink_byte_length':expected['backlink'][0]}},separators=(',',':'))

def observe(data, expected, mutate=None, close_stop=False, raw_override=None):
    raw = wire(data, expected) if raw_override is None else raw_override
    original_factory = linked._reader
    readers = []

    def factory(module):
        reader = original_factory(module)
        readers.append(reader)
        fence, close = reader.fence, reader.close
        changed = False

        def final_fence():
            nonlocal changed
            if mutate is not None and not changed:
                changed = True
                mutate()
            return fence()

        def cleanup():
            close()
            if close_stop:
                index._stop_requested = True
        reader.fence, reader.close = final_fence, cleanup
        return reader

    with patch.object(linked, '_reader', side_effect=factory), patch.object(production, 'CATALOG_COUNT', CATALOG_COUNT), patch.object(production, 'CATALOG_NAMES', CATALOG_NAMES):
        try:
            value = production.observe(raw, workfile)
        except ValueError:
            value = {'status': 'refused', 'files': [], 'reason': 'invalid request'}
    for reader in readers:
        for fd in reader.fds:
            try:
                os.fstat(fd)
            except OSError as error:
                assert error.errno == 9
            else:
                raise AssertionError('descriptor leak')
    if value['status'] != 'observed':
        assert value['files'] == []
        assert value.get('index_sha256') is None
        assert value.get('index_byte_length') is None
        assert value.get('layout_acquisition') is None
    else:
        assert value['layout_acquisition'] == json.loads(raw)['layout_acquisition']
        assert value['index_byte_length'] == json.loads(raw)['index_byte_length']
        assert value['version'] == 2 and value['layout_profile'] == PROFILE
        assert value['repository_authenticated'] is False and value['common_objects'] == 'unknown'
    return value

def multi(root,meta,expected,count,size):
 entries=[];selected=[]
 for i in range(count):
  name='lib/file%d.dart'%i;content=bytes([65+i])*size;(root/name).write_bytes(content)
  entries.append(fixture.entry(name.encode(),oid=bytes.fromhex(blob(content))))
  selected.append({'path':name,'mode':'100644','oid':blob(content)})
 raw=fixture.encoded(entries);(meta/'index').write_bytes(raw);expected.update(index=fingerprint(raw),selected=selected)
def deep(root,meta,expected,count,fill=False):
 prefix=['lib']+['d%d'%i for i in range(13)];parent=root
 for component in prefix:
  parent=parent/component;parent.mkdir(exist_ok=True)
  if fill:
   for j in range(30):(parent/('catalog%02d_'%j+'x'*104)).write_bytes(b'')
 entries=[];selected=[]
 for i in range(count):
  name='/'.join(prefix+['file%d.dart'%i]);content=b'owned dart\n';(root/name).write_bytes(content)
  entries.append(fixture.entry(name.encode(),oid=bytes.fromhex(blob(content))));selected.append({'path':name,'mode':'100644','oid':blob(content)})
 raw=fixture.encoded(entries);(meta/'index').write_bytes(raw);expected.update(index=fingerprint(raw),selected=selected)
def changeproof(raw,key,value):
 data=json.loads(raw);data['layout_acquisition'][key]=value;return json.dumps(data)

def run():
 cases=[]
 with tempfile.TemporaryDirectory(prefix='asg-linked-workfile-') as temp,patch('subprocess.Popen',side_effect=AssertionError('No command')):
  base=Path(temp).resolve()
  def case(name,ok=False,setup=None,mutate=None,close_stop=False,fd_limit=None,raw_edit=None,raw_override=None,hash_stop=False,catalog_count=32,catalog_names=65536,caller_change=False):
   index._stop_requested=False;index._deadline=None
   folder=base/str(len(cases));folder.mkdir();root=folder/'root';meta=folder/'meta';root.mkdir();meta.mkdir();(root/'lib').mkdir()
   content=b'owned dart\n';source=root/'lib/main.dart';source.write_bytes(content);source.chmod(0o644)
   marker=root/'.git';backlink=meta/'gitdir';idx=meta/'index'
   marker.write_text('gitdir: '+str(meta)+'\n');backlink.write_text(str(marker)+'\n')
   entry=fixture.entry(oid=bytes.fromhex(blob(content)));raw=fixture.encoded([entry]);idx.write_bytes(raw)
   (meta/'commondir').symlink_to(folder/'unread-common');(meta/'HEAD').write_text('unread')
   data={'version':2,'scope':'imported-index-read-request','root':str(root),'metadata_root':str(meta),'python':str(Path(sys.executable).resolve()),'read_id':'a'*32,'layout_profile':linked.PROFILE}
   expected={'gitfile':fingerprint(marker.read_bytes()),'backlink':fingerprint(backlink.read_bytes()),'index':fingerprint(raw),'selected':[{'path':'lib/main.dart','mode':'100644','oid':blob(content)}]}
   if setup:setup(root,meta,data,expected)
   allowed=set()
   for p in [marker,backlink,idx,source]+[root/e['path'] for e in expected['selected']]:
    if p.exists():
     st=p.stat();allowed.add((st.st_dev,st.st_ino))
   encoded=wire(data,expected)
   if raw_edit:encoded=raw_edit(encoded)
   if raw_override is not None:encoded=raw_override
   original=os.read;original_sha=hashlib.sha256;original_factory=linked._reader;original_runtime=linked._interpreter;roots_opened=[];runtime_checks=[]
   def factory(module):roots_opened.append(True);return original_factory(module)
   def runtime(*args):runtime_checks.append(True);return original_runtime(*args)
   def sha(raw=b''):
    if hash_stop and raw==b'owned dart\n':index._stop_requested=True
    return original_sha(raw)
   def read(fd,n):
    st=os.fstat(fd);assert(st.st_dev,st.st_ino)in allowed,'unconsented content';return original(fd,n)
   before={p:p.read_bytes() for p in folder.rglob('*') if p.is_file() and not p.is_symlink()}
   with patch('os.read',side_effect=read),patch.object(linked,'DESCRIPTORS',128 if fd_limit is None else fd_limit),patch.dict(globals(),CATALOG_COUNT=catalog_count,CATALOG_NAMES=catalog_names),patch('hashlib.sha256',side_effect=sha),patch.object(linked,'_reader',side_effect=factory),patch.object(linked,'_interpreter',side_effect=runtime):
    mutation=(lambda:(data.update(root='/unreviewed'),expected['selected'][0].update(oid='f'*40))) if caller_change else (None if mutate is None else lambda:mutate(root,meta))
    value=observe(data,expected,mutation,close_stop,encoded)
   assert(value['status']=='observed')==ok,(name,value)
   if raw_edit or raw_override is not None or name=='early Stop':assert not roots_opened and not runtime_checks,'invalid wire reached host IO'
   if name in ('natural catalog count overflow','catalog count budget'):assert value['reason']=='bounds',value
   if name in ('natural aggregate catalog name overflow','aggregate catalog name budget'):assert value['reason']=='bounds',value
   if name=='selected aggregate bound':assert value['reason']=='bounds',value
   if ok:
    assert value['request_sha256']==hashlib.sha256(encoded.encode()).hexdigest()
    if name=='matching':assert value['files'][0]['raw_blob_matches'] and value['files'][0]['executable_matches']
    if name=='different raw bytes':assert not value['files'][0]['raw_blob_matches'] and value['files'][0]['executable_matches']
    if name=='different executable bit':assert value['files'][0]['raw_blob_matches'] and not value['files'][0]['executable_matches']
   if not mutate:
    assert before=={p:p.read_bytes() for p in before},'probe wrote fixture'
   cases.append({'case':name,'status':value['status']})
  case('matching',True)
  case('caller mutations cannot rewire snapshot',True,caller_change=True)
  case('Stop during selected hashing',hash_stop=True)
  case('catalog count budget',catalog_count=2)
  case('aggregate catalog name budget',catalog_names=1)
  case('different raw bytes',True,setup=lambda r,m,d,e:(r/'lib/main.dart').write_bytes(b'different\n'))
  case('different executable bit',True,setup=lambda r,m,d,e:(r/'lib/main.dart').chmod(0o755))
  case('marker LF changed',setup=lambda r,m,d,e:(r/'.git').write_bytes((r/'.git').read_bytes().rstrip(b'\n')))
  case('backlink changed',setup=lambda r,m,d,e:(m/'gitdir').write_text('/unreviewed/.git\n'))
  case('foreign metadata root',setup=lambda r,m,d,e:d.update(metadata_root=str(m)+'-other'))
  case('retained index changed',setup=lambda r,m,d,e:(m/'index').write_bytes(b'changed'))
  case('index lock',setup=lambda r,m,d,e:(m/'index.lock').write_bytes(b''))
  case('missing selection',setup=lambda r,m,d,e:(r/'lib/main.dart').unlink())
  case('unindexed selection',setup=lambda r,m,d,e:e['selected'][0].update(path='lib/other.dart'))
  case('leaf case alias',setup=lambda r,m,d,e:(r/'lib/main.dart').rename(r/'lib/Main.dart'))
  case('parent case alias',setup=lambda r,m,d,e:(r/'lib').rename(r/'Lib'))
  case('selected symlink',setup=lambda r,m,d,e:((r/'lib/main.dart').rename(r/'lib/owned'),(r/'lib/main.dart').symlink_to(r/'lib/owned')))
  case('selected hardlink',setup=lambda r,m,d,e:os.link(r/'lib/main.dart',r/'lib/linked'))
  case('file bound',setup=lambda r,m,d,e:(r/'lib/main.dart').write_bytes(b'x'*32769))
  case('catalog bound',setup=lambda r,m,d,e:[(r/'lib'/str(i)).write_bytes(b'') for i in range(65)])
  case('descriptor bound',fd_limit=8)
  case('late source bytes',mutate=lambda r,m:(r/'lib/main.dart').write_bytes(b'late'))
  case('late source inode',mutate=lambda r,m:((r/'lib/main.dart').rename(r/'lib/old'),(r/'lib/main.dart').write_bytes(b'owned dart\n')))
  case('late source mode',mutate=lambda r,m:(r/'lib/main.dart').chmod(0o755))
  case('late marker bytes',mutate=lambda r,m:(r/'.git').write_bytes(b'late'))
  case('late index inode',mutate=lambda r,m:((m/'index').rename(m/'old'),(m/'index').write_bytes((m/'old').read_bytes())))
  case('late lock',mutate=lambda r,m:(m/'index.lock').write_bytes(b''))
  case('late selected catalog',mutate=lambda r,m:(r/'lib/new').write_bytes(b''))
  case('Stop after candidate',mutate=lambda r,m:setattr(index,'_stop_requested',True))
  case('deadline after candidate',mutate=lambda r,m:setattr(index,'_deadline',0))
  case('Stop during close',close_stop=True)
  case('early Stop',setup=lambda r,m,d,e:setattr(index,'_stop_requested',True))
  case('late backlink inode',mutate=lambda r,m:((m/'gitdir').rename(m/'old-backlink'),(m/'gitdir').write_bytes((m/'old-backlink').read_bytes())))
  case('late worktree root inode',mutate=lambda r,m:(r.rename(r.with_name('root-old')),r.mkdir()))
  case('late metadata root inode',mutate=lambda r,m:(m.rename(m.with_name('meta-old')),m.mkdir()))
  case('late worktree root case rename',mutate=lambda r,m:r.rename(r.with_name('Root')))
  case('late metadata root case rename',mutate=lambda r,m:m.rename(m.with_name('Meta')))
  case('late selected parent inode',mutate=lambda r,m:((r/'lib').rename(r/'lib-old'),(r/'lib').mkdir()))
  case('late selected leaf case rename',mutate=lambda r,m:(r/'lib/main.dart').rename(r/'lib/Main.dart'))
  case('wrong index mode declaration',setup=lambda r,m,d,e:e['selected'][0].update(mode='100755'))
  case('wrong index object declaration',setup=lambda r,m,d,e:e['selected'][0].update(oid='d'*40))
  case('selected aggregate bound',setup=lambda r,m,d,e:multi(r,m,e,3,32768))
  case('selected aggregate exact bound',True,setup=lambda r,m,d,e:multi(r,m,e,2,32768))
  case('four selected files exact aggregate bound',True,setup=lambda r,m,d,e:multi(r,m,e,4,16384))
  case('natural catalog count exact boundary',True,setup=lambda r,m,d,e:deep(r,m,e,2))
  case('natural catalog count overflow',setup=lambda r,m,d,e:deep(r,m,e,3))
  case('natural aggregate catalog name overflow',setup=lambda r,m,d,e:deep(r,m,e,2,True))
  for label,edit in [('version boolean',{'version':True}),('unknown field',{'extra':False}),('wrong scope',{'scope':'other'}),('wrong profile',{'layout_profile':'direct'}),('bad nonce',{'comparison_id':'0'*32}),('nonstring metadata',{'metadata_root':False}),('boolean index size',{'index_byte_length':True}),('wrong provenance',{'index_observation_sha256':'bad'}),('empty selected',{'selected_files':[]}),('traversal selected',{'selected_files':[{'path':'lib/../main.dart','mode':'100644','oid':'a'*40}]}),('aliased duplicate selected',{'selected_files':[{'path':'lib/main.dart','mode':'100644','oid':'a'*40},{'path':'lib/Main.dart','mode':'100644','oid':'a'*40}]}),('bad proof type',{'layout_acquisition':False})]:
   case(label,raw_edit=lambda raw,edit=edit:json.dumps({**json.loads(raw),**edit}))
  case('duplicate escaped request key',raw_edit=lambda raw:'{"vers\\u0069on":2,'+raw[1:])
  case('extra nested proof key',raw_edit=lambda raw:changeproof(raw,'extra',False))
  case('boolean marker length',raw_edit=lambda raw:changeproof(raw,'gitfile_byte_length',True))
  case('foreign expected marker',raw_edit=lambda raw:changeproof(raw,'gitfile_sha256','d'*64))
  case('oversized request',raw_override=' '*16385)
  index._stop_requested=False;index._deadline=None
 return cases


class LinkedWorkfileTests(unittest.TestCase):
    def tearDown(self):
        index._stop_requested = False
        index._deadline = None

    @unittest.skipUnless(MAC, 'Mac held-root joint-read profile')
    def test_reviewed_adversarial_matrix(self):
        cases = run()
        self.assertEqual(len(cases), 64)
        self.assertEqual(sum(c['status'] == 'observed' for c in cases), 7)

    def owned(self):
        temp = tempfile.TemporaryDirectory(prefix='asg-linked-workfile-cli-')
        self.addCleanup(temp.cleanup)
        base = Path(temp.name).resolve()
        root, meta = base / 'root', base / 'meta'
        root.mkdir()
        meta.mkdir()
        (root / 'lib').mkdir()
        content = b'owned dart\n'
        (root / 'lib/main.dart').write_bytes(content)
        (root / 'lib/main.dart').chmod(0o644)
        marker, backlink = root / '.git', meta / 'gitdir'
        marker.write_text('gitdir: ' + str(meta) + '\n')
        backlink.write_text(str(marker) + '\n')
        raw = fixture.encoded([fixture.entry(oid=bytes.fromhex(blob(content)))])
        (meta / 'index').write_bytes(raw)
        (meta / 'commondir').symlink_to(base / 'never-open')
        (meta / 'HEAD').write_bytes(b'never read')
        data = dict(root=str(root), metadata_root=str(meta), python=str(Path(sys.executable).resolve()), read_id='a' * 32)
        expected = dict(gitfile=fingerprint(marker.read_bytes()), backlink=fingerprint(backlink.read_bytes()), index=fingerprint(raw), selected=[dict(path='lib/main.dart', mode='100644', oid=blob(content))])
        return base, data, expected

    def test_non_mac_refusal_before_root_io(self):
        _, data, expected = self.owned()
        with patch.object(production.sys, 'platform', 'linux'), patch.object(linked, '_reader', side_effect=AssertionError('No root IO')):
            value = production.observe(wire(data, expected), workfile)
        self.assertEqual(value['status'], 'refused')
        self.assertEqual(value['reason'], 'unavailable')
        self.assertIsNone(value['layout_acquisition'])
        self.assertEqual(value['files'], [])

    def test_isolated_five_asset_cli_and_legacy_three_assets(self):
        base, data, expected = self.owned()
        private = base / 'private'
        private.mkdir()
        source = Path(__file__).parent
        names = ['imported_linked_workfile_comparison.py', 'imported_workfile_comparison.py',
                 'imported_linked_index.py', 'imported_index.py', 'git_head_metadata.py']
        for name in names:
            shutil.copyfile(source / name, private / name)
        payload = private / 'payload.json'
        payload.write_text(wire(data, expected))
        before = {p: p.read_bytes() for p in [Path(data['root']) / '.git', Path(data['root']) / 'lib/main.dart', Path(data['metadata_root']) / 'gitdir', Path(data['metadata_root']) / 'index']}
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / names[0]), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        value = json.loads(result.stdout)
        self.assertEqual(value['status'], 'observed' if MAC else 'refused')
        self.assertEqual(result.returncode, 0 if MAC else 2)
        self.assertEqual(before, {p: p.read_bytes() for p in before})
        self.assertFalse((private / '__pycache__').exists())
        self.assertNotIn('content', value['files'][0] if MAC else value)
        for name in ('imported_linked_index.py', 'imported_linked_workfile_comparison.py'):
            (private / name).unlink()
        old = json.loads(wire(data, expected))
        for key in ('layout_profile', 'metadata_root', 'layout_acquisition'):
            del old[key]
        old['version'] = 1
        payload.write_text(json.dumps(old))
        result = subprocess.run([sys.executable, '-I', '-S', '-B', str(private / 'imported_workfile_comparison.py'), str(payload)], capture_output=True, text=True, env={})
        self.assertEqual(result.stderr, '')
        self.assertEqual(json.loads(result.stdout)['version'], 1)
        self.assertNotIn('layout_profile', json.loads(result.stdout))

    @unittest.skipUnless(MAC, 'Mac held-root joint-read profile')
    def test_raw_modes_empty_binary_lf_and_response_bound(self):
        _, data, expected = self.owned()
        source = Path(data['root']) / 'lib/main.dart'
        for raw in (b'', bytes(range(256)), b'owned dart\r\n'):
            source.write_bytes(raw)
            value = observe(data, expected)
            self.assertEqual(value['status'], 'observed')
            self.assertEqual(value['files'][0]['raw_blob'], blob(raw))
            self.assertEqual(value['files'][0]['sha256'], hashlib.sha256(raw).hexdigest())
            self.assertFalse(value['files'][0]['raw_blob_matches'])
        with patch.object(workfile, 'RESPONSE_LIMIT', 128):
            self.assertEqual(observe(data, expected)['reason'], 'bounds')
        for name, p in [('gitfile', Path(data['root']) / '.git'), ('backlink', Path(data['metadata_root']) / 'gitdir')]:
            p.write_bytes(p.read_bytes().rstrip(b'\n'))
            expected[name] = fingerprint(p.read_bytes())
        self.assertEqual(observe(data, expected)['status'], 'observed')

    def test_invalid_wire_never_reaches_runtime_or_reader(self):
        _, data, expected = self.owned()
        raw = wire(data, expected)
        with patch.object(linked, '_interpreter', side_effect=AssertionError('No runtime IO')), patch.object(linked, '_reader', side_effect=AssertionError('No root IO')):
            for bad in (' ' * 16385, '[]', raw.replace('"version":2', '"version":true'), changeproof(raw, 'backlink_byte_length', True)):
                with self.assertRaises(ValueError):
                    production.observe(bad, workfile)


if __name__ == '__main__':
    unittest.main()
