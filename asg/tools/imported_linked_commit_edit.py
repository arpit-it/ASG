# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded separate linked proposal output. No repository reads or commands."""
import errno
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import secrets
import signal
import stat
import sys
import time

PROFILE = 'explicit-linked-isolated-proposal-v1'
PENDING = '.asg-linked-edit-pending'
REQUEST_LIMIT, RESPONSE_LIMIT = 65536, 32768
KEYS = ('version','scope','edit_profile','root','metadata_root','common_root','python',
        'original_destination','original_run','source_copy','destination','attempt_id','commit','tree',
        'manifest_sha256','manifest_files','manifest_directories','original_bytes','expected_proposed_bytes',
        'copy_history_sha256','copy_request_sha256','copy_receipt_sha256','copy_attempt_id',
        'recheck_request_sha256','recheck_observation_sha256','recheck_id','source_request_sha256',
        'source_record_sha256','context_sha256','plan_sha256','proposal_sha256','proposal_history_sha256',
        'expected_source_fingerprint','path','before_mode','before_git_blob','before_sha256',
        'before_byte_length','replacement','after_sha256','after_byte_length','source_verified',
        'original_mutation_authorized','execution_authorized')
FACTS = ('copy_path','fingerprint','tree','files','directories','bytes','changed_files',
         'added_files','removed_files','executable_changes','descriptor_peak')


def canonical(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':'))


def text(value):
    return (isinstance(value, str) and len(value.encode('utf-8')) <= 16384
            and len(value.splitlines()) <= 500
            and not any((ord(c) < 32 and c not in '\t\r\n') or 127 <= ord(c) <= 159 for c in value))


def preserves_format(before, after):
    bom = before.startswith('\ufeff')
    if bom != after.startswith('\ufeff'): return False
    source, replacement = (before[1:], after[1:]) if bom else (before, after)
    def legal(value): return re.search(r'SPDX-License-Identifier:|copyright', value, re.IGNORECASE) is not None
    if not legal(source): return True
    match = re.match(r'^(?://[^\r\n]*(?:\r\n|\r|\n))+', source)
    header = match.group(0) if match else None
    if header is None and source.startswith('/*'):
        end = source.find('*/', 2)
        if end >= 0:
            length = end + 2
            if source.startswith('\r\n', length): length += 2
            elif source.startswith(('\r','\n'), length): length += 1
            header = source[:length]
    return header is not None and legal(header) and replacement.startswith(header)


def selection(value):
    if not isinstance(value,str) or len(value)>512 or any(ord(c)>126 or ord(c)<32 for c in value):return False
    parts=value.split('/')
    return (2<=len(parts)<=16 and parts[0] in ('lib','test') and parts[-1].endswith('.dart')
            and all(p not in ('.','..') and re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}',p) is not None for p in parts))


def request(raw, reader):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT: raise ValueError('Invalid linked edit request.')
    d = json.loads(raw, object_pairs_hook=reader.unique)
    if (not isinstance(d, dict) or set(d) != set(KEYS)
            or type(d['version']) is not int or d['version'] != 1
            or d['scope'] != 'imported-linked-commit-edit-request' or d['edit_profile'] != PROFILE
            or any(d[k] is not False for k in ('source_verified','original_mutation_authorized','execution_authorized'))
            or any(not reader.path(d[k]) for k in ('root','metadata_root','common_root','original_destination','source_copy','destination'))
            or not reader.path(d['python'], bundles=False)
            or any(p.casefold().endswith('.app') for p in d['python'].split('/'))
            or any(not reader.label(d[k],40,True) for k in ('commit','tree','before_git_blob'))
            or any(not reader.label(d[k],32,True) for k in ('attempt_id','copy_attempt_id','recheck_id'))
            or any(not reader.label(d[k],64) for k in KEYS if k.endswith('_sha256') or k == 'expected_source_fingerprint')
            or not isinstance(d['original_run'],str) or re.fullmatch(r'asg-self-candidate-[a-f0-9]{8}',d['original_run']) is None
            or d['source_copy'] != d['original_destination']+'/'+d['original_run']+'/source-'+d['commit']
            or not selection(d['path']) or d['before_mode'] not in ('100644','100755')
            or type(d['manifest_files']) is not int or not 1 <= d['manifest_files'] <= 2048
            or type(d['manifest_directories']) is not int or not 1 <= d['manifest_directories'] <= 128
            or type(d['original_bytes']) is not int or not 0 <= d['original_bytes'] <= 262144
            or type(d['before_byte_length']) is not int or not 0 <= d['before_byte_length'] <= 16384
            or type(d['after_byte_length']) is not int or not text(d['replacement'])
            or d['after_byte_length'] != len(d['replacement'].encode('utf-8'))
            or d['after_sha256'] != hashlib.sha256(d['replacement'].encode('utf-8')).hexdigest()
            or type(d['expected_proposed_bytes']) is not int or not 0 <= d['expected_proposed_bytes'] <= 262144
            or d['expected_proposed_bytes'] != d['original_bytes']-d['before_byte_length']+d['after_byte_length']
            or d['original_bytes'] > d['manifest_files']*32768 or d['original_bytes'] < d['before_byte_length']):
        raise ValueError('Invalid linked edit request.')
    facade = read_request(d, reader)
    reader.request(reader.canonical(facade))
    protected = [d[k] for k in ('root','metadata_root','common_root','python')]
    protected += [str(Path(d['python']).parent),str(Path(d['source_copy']).parent)]
    if any(reader.overlaps(d['destination'],p) for p in protected): raise ValueError('Invalid linked edit geometry.')
    result = {k:d[k] for k in KEYS}
    if canonical(result) != raw: raise ValueError('Noncanonical linked edit request.')
    return result


def read_request(d, reader):
    return dict(version=1,scope='imported-linked-commit-copy-recheck-request',recheck_profile=reader.PROFILE,
        root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
        destination=d['original_destination'],copy_path=d['source_copy'],run_name=d['original_run'],commit=d['commit'],tree=d['tree'],
        manifest_sha256=d['manifest_sha256'],manifest_files=d['manifest_files'],manifest_directories=d['manifest_directories'],
        expected_fingerprint=d['expected_source_fingerprint'],expected_bytes=d['original_bytes'],copy_history_sha256=d['copy_history_sha256'],
        copy_request_sha256=d['copy_request_sha256'],copy_receipt_sha256=d['copy_receipt_sha256'],copy_attempt_id=d['copy_attempt_id'],
        recheck_id=d['recheck_id'],source_request_sha256=d['source_request_sha256'],source_record_sha256=d['source_record_sha256'],
        context_sha256=d['context_sha256'],plan_sha256=d['plan_sha256'],proposal_sha256=d['proposal_sha256'],
        comparison_sha256=d['proposal_history_sha256'],source_verified=False,mutation_authorized=False,execution_authorized=False)


def response(d,digest,reader,reason=None,run=None,facts=None):
    result = dict(version=1,scope='imported-linked-commit-edit',edit_profile=PROFILE,request_sha256=digest,attempt_id=d['attempt_id'],
        root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],source_copy=d['source_copy'],
        destination=d['destination'],commit=d['commit'],original_tree=d['tree'],expected_source_fingerprint=d['expected_source_fingerprint'],
        copy_history_sha256=d['copy_history_sha256'],recheck_request_sha256=d['recheck_request_sha256'],
        recheck_observation_sha256=d['recheck_observation_sha256'],proposal_history_sha256=d['proposal_history_sha256'],
        selected_path=d['path'],selected_mode=d['before_mode'],before_sha256=d['before_sha256'],after_sha256=d['after_sha256'],
        after_byte_length=d['after_byte_length'],manifest_files=d['manifest_files'],manifest_directories=d['manifest_directories'],
        expected_proposed_bytes=d['expected_proposed_bytes'],status='refused' if reason else 'prepared',reason=reason,run_name=run)
    result.update({k:None if reason else facts[k] for k in FACTS})
    result.update(source_verified=False,original_mutation_authorized=False,execution_authorized=False,
                  working_tree='unknown',conflict='unknown',recorded_at=reader.timestamp())
    return result


def expected_facts(files, directories):
    """Pure full-tree derivation, including literal empty directory paths."""
    digest = hashlib.sha256(b'ASG candidate tree v1\0')
    def visit(prefix):
        rows=[]
        children={p.rsplit('/',1)[-1]:('dir',p) for p in directories if p and p.rpartition('/')[0]==prefix}
        children.update({p.rsplit('/',1)[-1]:('file',p) for p in files if p.rpartition('/')[0]==prefix})
        for name,(kind,path) in sorted(children.items()):
            encoded=name.encode('ascii');relative=path.encode('ascii')
            if kind=='dir':
                digest.update(b'D'+relative+b'\0');oid=visit(path)
                rows.append((encoded+b'/',b'40000 '+encoded+b'\0'+oid))
            else:
                mode,body=files[path];executable=mode=='100755'
                digest.update((b'X' if executable else b'F')+relative+b'\0'+hashlib.sha256(body).digest())
                oid=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).digest()
                rows.append((encoded,mode.encode()+b' '+encoded+b'\0'+oid))
        body=b''.join(row for _,row in sorted(rows))
        return hashlib.sha1(b'tree '+str(len(body)).encode()+b'\0'+body).digest()
    tree=visit('').hex()
    return dict(observed_tree=tree,observed_fingerprint=digest.hexdigest(),files=len(files),directories=len(directories),
                bytes=sum(len(body) for _,body in files.values()))


def attempt_class(reader):
    class Attempt(reader.Observer):
        def original_read_request(self,d):
            return read_request(d,reader)

        def emit_edit_response(self,reason=None,run=None,facts=None):
            return response(self.intent,self.digest,reader,reason=reason,run=run,facts=facts)

        def __init__(self,d,candidate):
            super().__init__(self.original_read_request(d),candidate)
            self.intent,self.reader=d,reader
            self.digest=hashlib.sha256(canonical(d).encode()).hexdigest()
            self.groups=[];self.output_run=self.output_run_fd=None
            self.output_identity=None;self.marker_removed=False;self.restoring=False
            self.deadline=time.monotonic()+45

        def check(self):
            if not self.restoring:
                if self.uncertain:raise reader.Refusal('cleanup_uncertain')
                super().check()

        def open(self,name,flags,parent=None,mode=0o777):
            self.reserve()
            return self.acquired(os.open(name,flags,mode,dir_fd=parent))

        def group_walk(self,group):
            saved_copy,saved_sets=self.copy,self.readsets
            self.copy,self.readsets=group['fd'],[]
            try:
                facts=super().walk();group['sets'].extend(self.readsets);return facts
            finally:self.copy,self.readsets=saved_copy,saved_sets

        def group_entry(self,group,relative,directory=False):
            saved=self.copy;self.copy=group['fd']
            try:return super().entry(relative,directory)
            finally:self.copy=saved

        def original_markers(self):
            super().markers()
            try:os.stat(PENDING,dir_fd=self.run,follow_symlinks=False)
            except FileNotFoundError:pass
            else:raise reader.Refusal('pending_copy')

        def marker(self):
            fd=self.open(PENDING,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,self.output_run_fd)
            try:
                info=os.fstat(fd)
                if (not stat.S_ISREG(info.st_mode) or info.st_nlink!=1 or info.st_mode&0o077
                        or os.read(fd,65)!=self.digest.encode() or reader.signature(os.fstat(fd))!=reader.signature(info)):
                    raise reader.Refusal('input_changed')
            finally:self.close(fd)

        def scope_fences(self):
            for value,held,identity in self.roots:
                current=self.directory(value)
                try:
                    if (reader.signature(os.fstat(current))[:2]!=identity or reader.signature(os.fstat(held))[:2]!=identity
                            or self.held_path(held)!=value):raise reader.Refusal('input_changed')
                finally:self.close(current)
            for group in self.groups:
                current=self.directory(group['path'])
                try:
                    if (reader.signature(os.fstat(current))[:2]!=group['identity']
                            or reader.signature(os.fstat(group['fd']))[:2]!=group['identity']
                            or self.held_path(group['fd'])!=group['path']):raise reader.Refusal('input_changed')
                finally:self.close(current)
            if self.runtime()!=self.runtime_identity:raise reader.Refusal('input_changed')
            if os.fstat(self.run).st_mode&0o077:raise reader.Refusal('input_changed')
            self.original_markers()
            if self.output_run is not None:
                if os.fstat(self.output_run_fd).st_mode&0o077:raise reader.Refusal('input_changed')
                for name in reader.MARKERS:
                    try:os.stat(name,dir_fd=self.output_run_fd,follow_symlinks=False)
                    except FileNotFoundError:pass
                    else:raise reader.Refusal('pending_copy')
                self.marker()
            self.check()

        def validate_all(self):
            try:
                self.check();self.original_markers()
                # GLOBAL ordering: no later output catalog may invalidate an earlier original entry fence.
                for group in self.groups:
                    for _,catalogs in group['sets']:
                        for relative,expected in catalogs.items():
                            fd=self.group_entry(group,relative,True)
                            try:
                                if self.catalog(fd)!=expected:raise reader.Refusal('input_changed')
                            finally:self.close(fd)
                for group in self.groups:
                    for entries,_ in group['sets']:
                        for relative,expected in entries.items():
                            fd=self.group_entry(group,relative)
                            try:
                                if reader.signature(os.fstat(fd))!=expected:raise reader.Refusal('input_changed')
                            finally:self.close(fd)
                # A root is absent from its own entry readset. Compare every
                # retained full root signature after the global catalog/entry
                # passes, using only the snapshot (or our validated rename).
                for group in self.groups:
                    for _,catalogs in group['sets']:
                        self.check()
                        if reader.signature(os.fstat(group['fd']))!=catalogs[b''][0]:
                            raise reader.Refusal('input_changed')
                self.scope_fences()
            except OSError:raise reader.Refusal('input_changed') from None

        def acquire(self):
            super().acquire();self.original_markers()
            self.original=dict(fd=self.copy,path=self.intent['source_copy'],sets=[],identity=reader.signature(os.fstat(self.copy))[:2])
            self.groups.append(self.original)
            self.new_destination=self.pin(self.intent['destination'])
            ancestry=self.ancestry(self.new_destination);identity=reader.signature(os.fstat(self.new_destination))[:2]
            for protected in self.protected+[self.run,self.copy]:
                if (reader.signature(os.fstat(protected))[:2] in ancestry or identity in self.ancestry(protected)):
                    raise reader.Refusal('invalid_output')

        def preflight(self):
            d=self.intent;first=self.group_walk(self.original)
            expected=dict(observed_tree=d['tree'],observed_fingerprint=d['expected_source_fingerprint'],files=d['manifest_files'],
                          directories=d['manifest_directories'],bytes=d['original_bytes'])
            if any(first[k]!=v for k,v in expected.items()):raise reader.Refusal('input_changed')
            entries,catalogs=self.original['sets'][0];self.files={};self.directories={p.rstrip(b'/').decode('ascii') for p in catalogs}
            total=0
            for relative,signature in entries.items():
                if not stat.S_ISREG(signature[2]):continue
                fd=self.group_entry(self.original,relative)
                try:
                    if reader.signature(os.fstat(fd))!=signature:raise reader.Refusal('input_changed')
                    body=bytearray()
                    while len(body)<=32768:
                        self.check();block=os.read(fd,min(8192,32769-len(body)))
                        if not block:break
                        body.extend(block)
                    total+=len(body)
                    if len(body)>32768 or total>262144:raise reader.Refusal('output_limit')
                    if len(body)!=signature[4] or reader.signature(os.fstat(fd))!=signature:raise reader.Refusal('input_changed')
                    self.files[relative.decode('ascii')]=('100755' if signature[2]&stat.S_IXUSR else '100644',bytes(body))
                finally:self.close(fd)
            manifest=[dict(git_blob=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).hexdigest(),mode=mode,path=path)
                      for path,(mode,body) in sorted(self.files.items())]
            manifest_digest=hashlib.sha256(json.dumps(manifest,sort_keys=True,separators=(',',':')).encode('ascii')).hexdigest()
            if manifest_digest!=d['manifest_sha256']:raise reader.Refusal('input_changed')
            selected=self.files.get(d['path'])
            if selected is None:raise reader.Refusal('input_changed')
            mode,before=selected;after=d['replacement'].encode('utf-8')
            if (mode!=d['before_mode'] or len(before)!=d['before_byte_length'] or hashlib.sha256(before).hexdigest()!=d['before_sha256']
                    or hashlib.sha1(b'blob '+str(len(before)).encode()+b'\0'+before).hexdigest()!=d['before_git_blob']
                    or not text(before.decode('utf-8')) or not preserves_format(before.decode('utf-8'),d['replacement']) or before==after):
                raise reader.Refusal('input_changed')
            if total!=d['original_bytes'] or total-len(before)+len(after)!=d['expected_proposed_bytes']:
                raise reader.Refusal('input_changed')
            if total-len(before)+len(after)>262144:raise reader.Refusal('output_limit')
            self.write_forbidden={reader.signature(os.fstat(fd))[:2] for fd in self.protected+[self.run,self.copy]}
            self.write_forbidden.update(signature[:2] for signature,_ in catalogs.values())
            self.proposed=dict(self.files);self.proposed[d['path']]=(mode,after)
            self.expected=expected_facts(self.proposed,self.directories)
            if self.expected['observed_tree']==d['tree'] or self.expected['observed_fingerprint']==d['expected_source_fingerprint']:
                raise reader.Refusal('input_changed')
            second=self.group_walk(self.original)
            if any(second[k]!=v for k,v in expected.items()):raise reader.Refusal('input_changed')
            self.validate_all()

        def writable_parent(self,fd,expected):
            if self.held_path(fd)!=expected or self.ancestry(fd)&self.write_forbidden:
                raise reader.Refusal('input_changed')

        def write_file(self,parent,name,body,mode):
            if name==PENDING:expected=str(self.output_run)
            else:
                expected=self.held_path(parent)
                if expected!=self.output['path'] and not expected.startswith(self.output['path']+'/'):
                    raise reader.Refusal('input_changed')
            self.writable_parent(parent,expected)
            fd=self.open(name,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,parent,mode)
            try:
                offset=0
                while offset<len(body):
                    self.check();size=os.write(fd,body[offset:offset+8192])
                    if size<=0:raise reader.Refusal('unavailable')
                    offset+=size
                os.fsync(fd)
            finally:self.close(fd)

        def fresh_root(self,fd,path):
            if self.held_path(fd)!=path or os.fstat(fd).st_mode&0o077:raise reader.Refusal('input_changed')
            identity=reader.signature(os.fstat(fd))[:2];ancestry=self.ancestry(fd)
            # Scope-check directory metadata before enumerating any newly acquired
            # run/stage; a replaced child must not turn into protected-root reads.
            for protected in self.protected+[self.run,self.copy]:
                if (reader.signature(os.fstat(protected))[:2] in ancestry or identity in self.ancestry(protected)):
                    raise reader.Refusal('invalid_output')
            if self.catalog(fd)[1]:raise reader.Refusal('input_changed')

        def make_run(self):
            self.validate_all();self.check()
            name='asg-self-candidate-'+secrets.token_hex(4)
            os.mkdir(name,0o700,dir_fd=self.new_destination)
            self.output_run=Path(self.intent['destination'])/name
            # Acquire the new run relative to its already held parent, then prove
            # literal parent/run identity and empty private ownership BEFORE writes.
            self.output_run_fd=self.open(name,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,self.new_destination)
            self.output_identity=reader.signature(os.fstat(self.output_run_fd))[:2]
            current=self.directory(self.intent['destination'])
            try:
                if (reader.signature(os.fstat(current))[:2]!=reader.signature(os.fstat(self.new_destination))[:2]
                        or self.held_path(self.output_run_fd)!=str(self.output_run)):
                    raise reader.Refusal('input_changed')
            finally:self.close(current)
            self.fresh_root(self.output_run_fd,str(self.output_run))
            self.roots.append((str(self.output_run),self.output_run_fd,self.output_identity))
            self.write_file(self.output_run_fd,PENDING,self.digest.encode(),0o600)
            # Marker flush/close can yield; re-admit the held parent before the
            # next side effect if the run moved beneath protected storage.
            self.writable_parent(self.output_run_fd,str(self.output_run))
            os.mkdir('incomplete',0o700,dir_fd=self.output_run_fd)
            stage=self.open('incomplete',os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,self.output_run_fd)
            self.output=dict(fd=stage,path=str(self.output_run/'incomplete'),sets=[],identity=reader.signature(os.fstat(stage))[:2])
            self.fresh_root(stage,self.output['path'])
            self.groups.append(self.output)

        def write(self):
            self.make_run()
            for path in sorted(self.directories-{''},key=lambda p:(p.count('/'),p)):
                self.check();parent,_,name=path.rpartition('/')
                fd=self.group_entry(self.output,parent.encode(),True)
                try:
                    self.writable_parent(fd,self.output['path']+('/'+parent if parent else ''))
                    os.mkdir(name,0o700,dir_fd=fd)
                finally:self.close(fd)
            for path,(mode,body) in sorted(self.proposed.items()):
                self.check();parent,_,name=path.rpartition('/')
                fd=self.group_entry(self.output,parent.encode(),True)
                try:self.write_file(fd,name,body,0o700 if mode=='100755' else 0o600)
                finally:self.close(fd)
            self.check_output();self.validate_all()

        def check_output(self):
            value=self.group_walk(self.output)
            if any(value[k]!=v for k,v in self.expected.items()):raise reader.Refusal('input_changed')

        def publish(self):
            self.validate_all();self.check()
            name='source-'+self.intent['commit']
            before=reader.signature(os.fstat(self.output['fd']))
            self.candidate.exclusive_rename(self.output_run_fd,'incomplete',name)
            self.output['path']=str(self.output_run/name)
            after=reader.signature(os.fstat(self.output['fd']))
            # Own rename may change only the held root's ctime. Retain every
            # staged child identity/catalog through publication; do not bless a
            # same-byte replacement by dropping the earlier stage readset.
            if before[:-1]!=after[:-1]:raise reader.Refusal('input_changed')
            for _,catalogs in self.output['sets']:
                previous,names=catalogs[b'']
                if previous!=before:raise reader.Refusal('input_changed')
                catalogs[b'']=(after,names)
            self.check_output();self.validate_all()

        def restore_marker(self):
            if self.output_run is None or self.output_identity is None:return
            self.restoring=True;fd=None
            try:
                fd=self.directory(str(self.output_run))
                if reader.signature(os.fstat(fd))[:2]!=self.output_identity:raise reader.Refusal('cleanup_uncertain')
                try:self.write_file(fd,PENDING,self.digest.encode(),0o600)
                except FileExistsError:pass
                self.marker_removed=False
            except (OSError,ValueError,reader.Refusal):self.uncertain=True
            finally:
                if fd is not None and fd in self.fds:
                    try:self.close(fd)
                    except reader.Refusal:self.uncertain=True
                self.restoring=False

        def refuse(self,reason):
            if self.marker_removed:self.restore_marker()
            if self.uncertain:reason='cleanup_uncertain'
            value=self.emit_edit_response(reason,self.output_run.name if self.output_run else None)
            self.payload=canonical(value);return value

        def run_operation(self):
            value,reason=None,None
            try:
                self.check()
                if sys.platform!='darwin':raise reader.Refusal('unsupported_host')
                self.acquire();self.preflight();self.write();self.publish()
                facts=dict(copy_path=self.output['path'],fingerprint=self.expected['observed_fingerprint'],tree=self.expected['observed_tree'],
                    files=self.expected['files'],directories=self.expected['directories'],bytes=self.expected['bytes'],
                    changed_files=1,added_files=0,removed_files=0,executable_changes=0,descriptor_peak=self.peak)
                value=self.emit_edit_response(run=self.output_run.name,facts=facts)
                self.payload=canonical(value)
                if len(self.payload.encode('utf-8'))>RESPONSE_LIMIT:raise reader.Refusal('output_limit')
                self.validate_all()
            except reader.Refusal as error:reason=error.reason
            except (OSError,ValueError,TypeError,UnicodeError,KeyboardInterrupt):reason='stopped' if self.candidate._stop_requested else 'invalid_output'
            finally:
                for scan in tuple(self.scans):
                    try:self.close_scan(scan)
                    except reader.Refusal:self.uncertain=True
                for fd in tuple(self.fds):
                    if fd==self.output_run_fd:continue
                    try:self.close(fd)
                    except reader.Refusal:self.uncertain=True
                if self.uncertain:reason='cleanup_uncertain'
                else:
                    try:self.check()
                    except reader.Refusal as error:reason=error.reason
                if reason is None:
                    try:
                        current=self.directory(str(self.output_run))
                        try:
                            if reader.signature(os.fstat(current))[:2]!=self.output_identity:raise reader.Refusal('input_changed')
                        finally:self.close(current)
                        self.marker();self.check();self.marker_removed=True;os.unlink(PENDING,dir_fd=self.output_run_fd)
                    except reader.Refusal as error:reason=error.reason
                    except OSError:reason='cleanup_uncertain'
                if self.output_run_fd in self.fds:
                    try:self.close(self.output_run_fd)
                    except reader.Refusal:self.uncertain=True
                if self.uncertain:reason='cleanup_uncertain'
                else:
                    try:self.check()
                    except reader.Refusal as error:reason=error.reason
            if reason is not None or value is None:return self.refuse(reason or 'unavailable')
            return value
    return Attempt


def prepare(raw,candidate,reader):
    return attempt_class(reader)(request(raw,reader),candidate).run_operation()


def bundled(name):
    spec=importlib.util.spec_from_file_location('asg_linked_edit_'+name,Path(__file__).with_name(name+'.py'))
    value=importlib.util.module_from_spec(spec);sys.modules[spec.name]=value;spec.loader.exec_module(value);return value


def main(argv):
    attempt=None
    try:
        if len(argv)!=1:raise ValueError()
        fd=os.open(argv[0],os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        try:
            info=os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1 or info.st_size>REQUEST_LIMIT:raise ValueError()
            raw=os.read(fd,REQUEST_LIMIT+1).decode('utf-8')
            if len(raw.encode('utf-8'))!=info.st_size or (os.fstat(fd).st_mtime_ns,os.fstat(fd).st_ctime_ns)!=(info.st_mtime_ns,info.st_ctime_ns):raise ValueError()
        finally:os.close(fd)
        reader=bundled('imported_linked_commit_copy_recheck');data=request(raw,reader)
        candidate=bundled('prepare_self_candidate');signal.signal(signal.SIGTERM,candidate.request_stop)
        attempt=attempt_class(reader)(data,candidate);value=attempt.run_operation()
        try:attempt.check()
        except reader.Refusal as error:value=attempt.refuse(error.reason)
        sys.stdout.write(attempt.payload)
        return 0 if value['status']=='prepared' else 2
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        print('Linked proposed copy unavailable. Inspect any reported run.',file=sys.stderr);return 2


if __name__=='__main__':raise SystemExit(main(sys.argv[1:]))
