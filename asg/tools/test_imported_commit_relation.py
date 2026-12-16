# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Supplied byte fixtures only; no subprocess, network or owner repository."""
import hashlib
import importlib.util
from pathlib import Path
import unittest
import contextlib
import io
import json
import os
import struct
import sys
import tempfile
from unittest.mock import patch
import zlib

spec = importlib.util.spec_from_file_location('relation', Path(__file__).with_name('imported_commit_relation.py'))
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)


def commit(up=None, extra=b'', message=b'greeting'):
    body = b'tree ' + b'a' * 40 + b'\n'
    if up:
        body += b'parent ' + up.encode('ascii') + b'\n'
    body += b'author Example <example@example.invalid> 0 +0000\ncommitter Example <example@example.invalid> 0 +0000\n' + extra + b'\n' + message
    oid = hashlib.sha1(b'commit ' + str(len(body)).encode() + b'\0' + body).hexdigest()
    return oid, body


class Objects:
    def __init__(self, values):
        self.values = dict(values)
        self.reads = []
    def read(self, kind, oid):
        self.reads.append((kind, oid))
        if oid not in self.values:
            raise r.head.Refusal('missing_loose_object')
        return self.values[oid]


class RelationTests(unittest.TestCase):
    def setUp(self):
        r.index._stop_requested = False
        r.index._deadline = None
    def test_same_and_both_directions(self):
        a = commit(); b = commit(a[0]); c = commit(b[0]); objects = Objects([a,b,c])
        self.assertEqual(r.relationship(objects,c[0],a[0])[:4],('local_descendant',a[0],2,0))
        self.assertEqual(r.relationship(objects,a[0],c[0])[:4],('historical_descendant',a[0],0,2))
        self.assertEqual(r.relationship(objects,b[0],b[0])[:4],('same_tip',b[0],0,0))
    def test_fork_and_complete_disjoint(self):
        a = commit(); b = commit(a[0],message=b'b'); c = commit(a[0],message=b'c'); d = commit(message=b'd')
        self.assertEqual(r.relationship(Objects([a,b,c]),b[0],c[0])[:4],('linear_fork',a[0],1,1))
        self.assertEqual(r.relationship(Objects([a,d]),a[0],d[0])[:4],('separate_complete_chains',None,None,None))
    def test_message_parent_is_not_header(self):
        a = commit(message=b'parent '+b'b'*40+b'\nparent '+b'c'*40)
        self.assertIsNone(r.parent(*a))
    def test_multiple_malformed_and_ambiguous_parents_refuse(self):
        for extra in [b'parent '+b'b'*40+b'\nparent '+b'c'*40+b'\n', b'parent invalid\n', b'parent '+b'b'*40+b'\n',b'parent '+b'b'*40+b'\n continuation\n',b' author continuation\n',b'tree '+b'c'*40+b'\n']:
            with self.subTest(extra=extra), self.assertRaises((r.head.Refusal,r.head.parser.InvalidCommitSource)):
                r.parent(*commit(extra=extra))
    def test_signature_continuation_is_opaque(self):
        self.assertIsNone(r.parent(*commit(extra=b'gpgsig signed\n parent '+b'b'*40+b'\n')))
    def test_missing_object_and_sha_mismatch_refuse(self):
        a=commit('b'*40)
        with self.assertRaises(r.head.Refusal):r.relationship(Objects([a]),a[0],'c'*40)
        with self.assertRaises(r.head.parser.InvalidCommitSource):r.parent('d'*40,a[1])
    def test_32_distinct_boundary_refuses_without_partial_result(self):
        chain=[commit()]
        for _ in range(33):chain.append(commit(chain[-1][0]))
        with self.assertRaises(r.head.Refusal) as caught:r.relationship(Objects(chain),chain[-1][0],chain[0][0])
        self.assertEqual(caught.exception.reason,'bounds')
    def test_exact_32_boundary_both_directions_and_disjoint(self):
        chain=[commit()]
        for _ in range(31):chain.append(commit(chain[-1][0]))
        for a,b in ((chain[-1][0],chain[0][0]),(chain[0][0],chain[-1][0])):
            self.assertEqual(r.relationship(Objects(chain),a,b)[4],32)
        other=commit(message=b'other-root')
        self.assertEqual(r.relationship(Objects(chain[:31]+[other]),chain[30][0],other[0])[4],32)
        with self.assertRaises(r.head.Refusal):r.relationship(Objects(chain+[other]),chain[31][0],other[0])
    def test_asymmetric_fork_unique_count(self):
        a=commit();b=commit(a[0],message=b'b');c=commit(b[0],message=b'c');d=commit(a[0],message=b'd')
        self.assertEqual(r.relationship(Objects([a,b,c,d]),c[0],d[0]),('linear_fork',a[0],2,1,4))
    def test_unknown_has_no_partial_counts_or_authority(self):
        value=r.response('{}',reason='bounds')
        self.assertEqual(value['commit_count'],0)
        self.assertIsNone(value['local_distance'])
        self.assertFalse(value['mutation_authorized'])
        self.assertEqual(value['ahead_behind'],'unknown')



class OwnedReaderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='asg-relation-owned-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.root = self.base / 'working'
        self.root.mkdir()
        self.git = self.root / '.git'
        self.git.mkdir()
        (self.git / 'objects').mkdir()
        self.a=commit()
        self.b=commit(self.a[0])
        self.store(self.a); self.store(self.b)
        (self.git/'HEAD').write_text(self.b[0]+'\n')
        # This helper must not open any of these unrelated bodies.
        (self.git/'index').write_bytes(b'PRIVATE_INDEX')
        (self.git/'config').write_text('PRIVATE_CREDENTIAL')
        (self.root/'lib').mkdir()
        (self.root/'lib'/'main.dart').write_text('PRIVATE_SOURCE')
        self.h={'version':2,'scope':'imported-head-index-read-request','root':str(self.root),
            'python':str(Path(sys.executable).resolve()),'read_id':'a'*32,
            'workfile_request_sha256':'b'*64,'workfile_observation_sha256':'c'*64,
            'index_sha256':'d'*64,'index_byte_length':256,
            'selected_files':[{'path':'lib/main.dart','index_mode':'100644','index_oid':'e'*40,
            'working_sha256':'f'*64,'working_byte_length':1,'working_raw_blob':'e'*40,'working_executable':False}],
            'object_profile':r.head.OBJECT_PROFILE}
        self.d={'version':1,'scope':'imported-commit-relation-request','head_request':'',
            'head_observation_sha256':'a'*64,'public_selection_sha256':'b'*64,'public_oid':self.a[0],
            'head_oid':self.b[0],'head_form':'direct_oid','declared_ref':None,
            'commondir_sha256':None,'commondir_byte_length':None}
        r.index._deadline=None; r.index._stop_requested=False
    def store(self, value):
        oid,body=value
        target=self.git/'objects'/oid[:2]/oid[2:]
        target.parent.mkdir(exist_ok=True)
        target.write_bytes(zlib.compress(b'commit '+str(len(body)).encode()+b'\0'+body))
    def raw(self):
        self.d['head_request']=json.dumps(self.h,separators=(',',':'))
        return json.dumps(self.d,separators=(',',':'))
    def test_owned_loose_read_is_separate_and_source_index_config_unopened(self):
        names=[]; original=r.head.Reader.read
        def read(owner,fd,name,limit):
            names.append(name)
            return original(owner,fd,name,limit)
        with patch.object(r.head.Reader,'read',read):value=r.observe(self.raw())
        self.assertEqual((value['status'],value['local_distance']),('observed',1))
        self.assertTrue({'index','config','main.dart'}.isdisjoint(names))
    def test_owned_missing_corrupt_and_policy_layout_refuse_without_counts(self):
        for mode in ('missing','corrupt','shallow','replace','grafts'):
            with self.subTest(mode=mode):
                target=self.git/'objects'/self.a[0][:2]/self.a[0][2:]
                old=target.read_bytes()
                extra=None
                if mode=='missing':target.unlink()
                elif mode=='corrupt':target.write_bytes(b'bad')
                elif mode=='replace':extra=self.git/'refs'/'replace';extra.mkdir(parents=True)
                elif mode=='grafts':extra=self.git/'info'/'grafts';extra.parent.mkdir();extra.write_text('PRIVATE_GRAFT')
                else:extra=self.git/'shallow';extra.write_text('PRIVATE')
                value=r.observe(self.raw())
                self.assertEqual(value['status'],'unknown')
                self.assertEqual(value['commit_count'],0)
                self.assertIsNone(value['local_distance'])
                if mode in ('missing','corrupt'):target.write_bytes(old)
                elif extra.is_dir():extra.rmdir();extra.parent.rmdir()
                else:extra.unlink()
    def test_owned_late_head_ref_and_object_changes_refuse(self):
        original=r.relationship
        for mode in ('HEAD','object','packed-refs','ref'):
            if mode=='ref':
                refs=self.git/'refs'/'heads';refs.mkdir(parents=True,exist_ok=True)
                (refs/'main').write_text(self.b[0]+'\n')
                (self.git/'HEAD').write_text('ref: refs/heads/main\n')
                self.d.update(head_form='symbolic',declared_ref='refs/heads/main')
            def change(*args):
                result=original(*args)
                if mode=='HEAD':(self.git/'HEAD').write_text(self.a[0]+'\n')
                elif mode=='object':self.store((self.a[0],b'corrupt'))
                elif mode=='packed-refs':(self.git/'packed-refs').write_text('PRIVATE')
                else:(self.git/'refs'/'heads'/'main').write_text(self.a[0]+'\n')
                return result
            with patch.object(r,'relationship',change):value=r.observe(self.raw())
            self.assertEqual(value['status'],'unknown')
            self.assertEqual(value['commit_count'],0)
            (self.git/'HEAD').write_text(self.b[0]+'\n');self.store(self.a)
            (self.git/'packed-refs').unlink(missing_ok=True)
    def pack(self):
        values=[self.a,self.b];data=b'PACK'+struct.pack('!II',2,len(values));records=[]
        for oid,body in values:
            size=len(body);first=(1<<4)|(size&15);size>>=4;header=bytearray([first|(128 if size else 0)])
            while size:
                part=size&127;size>>=7;header.append(part|(128 if size else 0))
            frame=bytes(header)+zlib.compress(body)
            records.append((bytes.fromhex(oid),len(data),zlib.crc32(frame)&0xffffffff))
            data+=frame
        checksum=hashlib.sha1(data).digest();data+=checksum
        ordered=sorted(records);word=lambda n:struct.pack('!I',n)
        table=b'\xfftOc'+word(2)+b''.join(word(sum(x[0][0]<=i for x in ordered)) for i in range(256))
        table+=b''.join(x[0] for x in ordered)+b''.join(word(x[2]) for x in ordered)+b''.join(word(x[1]) for x in ordered)+checksum
        table+=hashlib.sha1(table).digest()
        folder=self.git/'objects'/'pack';folder.mkdir()
        name='pack-'+checksum.hex();(folder/(name+'.pack')).write_bytes(data);(folder/(name+'.idx')).write_bytes(table)
        for oid,_ in values:(self.git/'objects'/oid[:2]/oid[2:]).unlink()
        return folder/(name+'.idx')
    def test_owned_pack_read_and_late_index_replacement(self):
        table=self.pack()
        self.assertEqual(r.observe(self.raw())['status'],'observed')
        original=r.relationship
        def change(*args):
            result=original(*args);table.write_bytes(table.read_bytes()+b'x');return result
        with patch.object(r,'relationship',change):value=r.observe(self.raw())
        self.assertEqual(value['status'],'unknown')
    def test_owned_linked_markers_and_private_binding(self):
        # Production linked readers remain macOS-only. Linux CI supplies its
        # descriptor-path equivalent for this owned fixture, without changing
        # production host support or skipping marker/object checks.
        if sys.platform == 'linux':
            factory = r.linked_head.linked._reader
            def fixture_reader(module):
                reader = factory(module)
                reader.held_path = lambda fd: os.readlink('/proc/self/fd/' + str(fd))
                return reader
            supplied = patch.object(r.linked_head.linked, '_reader', fixture_reader)
            supplied.start()
            self.addCleanup(supplied.stop)
        old=self.git;self.git=self.base/'common';old.rename(self.git)
        private=self.git/'worktrees'/'id';private.mkdir(parents=True)
        (private/'HEAD').write_text(self.b[0]+'\n')
        marker=('gitdir: '+str(private)+'\n').encode();backlink=(str(self.root/'.git')+'\n').encode()
        (self.root/'.git').write_bytes(marker);(private/'gitdir').write_bytes(backlink);(private/'commondir').write_bytes(b'../..\n')
        self.h.update(version=3,layout_profile=r.linked_head.PROFILE,metadata_root=str(private),common_root=str(self.git),layout_acquisition={'gitfile_sha256':hashlib.sha256(marker).hexdigest(),'gitfile_byte_length':len(marker),'backlink_sha256':hashlib.sha256(backlink).hexdigest(),'backlink_byte_length':len(backlink)})
        self.d.update(commondir_sha256=hashlib.sha256(b'../..\n').hexdigest(),commondir_byte_length=6)
        # Common layout must not contain private declarations.
        (self.git/'HEAD').unlink()
        value=r.observe(self.raw());self.assertEqual(value['status'],'observed')
        for file,body in [(private/'commondir',b'../..'),(private/'gitdir',b'PRIVATE'),(self.root/'.git',b'PRIVATE')]:
            old=file.read_bytes();file.write_bytes(body)
            self.assertEqual(r.observe(self.raw())['status'],'unknown');file.write_bytes(old)
    def test_duplicate_deep_and_private_malformed_cli_refuse(self):
        valid=self.raw()
        malformed=[valid.replace('"version":1','"version":1,"version":1',1),
                   '['*1100+'0'+']'*1100,
                   json.dumps({**self.d,'private':'PRIVATE_CREDENTIAL'}),
                   json.dumps({**self.d,'head_form':'symbolic','declared_ref':['PRIVATE_PATH']}),
                   json.dumps({**self.d,'head_form':'symbolic','declared_ref':True})]
        for raw in malformed:
            payload=self.base/'request.json';payload.write_text(raw)
            stdout,stderr=io.StringIO(),io.StringIO()
            with contextlib.redirect_stdout(stdout),contextlib.redirect_stderr(stderr):code=r.main([str(payload)])
            self.assertEqual(code,2);self.assertEqual(stdout.getvalue(),'');self.assertEqual(stderr.getvalue(),'Commit relationship unavailable.\n')
    def test_malformed_cli_is_private_and_final_stop_has_no_facts(self):
        for nested in ([],None,0):
            self.d['head_request']=json.dumps(nested)
            payload=self.base/'request.json';payload.write_text(json.dumps(self.d))
            stdout,stderr=io.StringIO(),io.StringIO()
            with contextlib.redirect_stdout(stdout),contextlib.redirect_stderr(stderr):code=r.main([str(payload)])
            self.assertEqual(code,2);self.assertEqual(stdout.getvalue(),'');self.assertEqual(stderr.getvalue(),'Commit relationship unavailable.\n')
        payload=self.base/'request.json';payload.write_text(self.raw())
        def stopped(raw):
            value=r.response(raw,'observed',None,('local_descendant',self.a[0],1,0,2));r.index._stop_requested=True;return value
        stdout=io.StringIO()
        with patch.object(r,'observe',stopped),contextlib.redirect_stdout(stdout):self.assertEqual(r.main([str(payload)]),2)
        self.assertEqual(json.loads(stdout.getvalue())['relationship'],'unknown')

if __name__=='__main__':unittest.main()
