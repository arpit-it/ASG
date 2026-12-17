# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded complete linked-copy comparison. No writes or repository commands."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import stat
import sys
import time

LIMIT = 32768
PROFILE = 'explicit-linked-proposed-copy-comparison-v1'
MARKERS = ('.asg-linked-copy-pending','.asg-imported-copy-pending','.asg-preparation-pending','.asg-linked-edit-pending')
KEYS = ('version','scope','comparison_profile','root','metadata_root','common_root','python','comparison_id','commit',
        'original_destination','original_run','original_copy','proposed_destination','proposed_run','proposed_copy',
        'copy_history_sha256','copy_request_sha256','copy_receipt_sha256','copy_attempt_id',
        'edit_history_sha256','edit_request_sha256','edit_receipt_sha256','edit_attempt_id',
        'source_request_sha256','source_record_sha256','context_sha256','plan_sha256','proposal_sha256','proposal_history_sha256',
        'manifest_sha256','original_tree','proposed_tree','original_fingerprint','proposed_fingerprint',
        'original_files','proposed_files','original_directories','proposed_directories','original_bytes','proposed_bytes',
        'path','before_mode','before_git_blob','before_sha256','before_byte_length','after_mode','after_git_blob','after_sha256',
        'after_byte_length','source_verified','mutation_authorized','execution_authorized')
FACTS = ('original_tree','proposed_tree','original_fingerprint','proposed_fingerprint','original_files','proposed_files',
         'original_directories','proposed_directories','original_bytes','proposed_bytes','original_selected','proposed_selected',
         'selected_matches','comparison','descriptor_peak')


def canonical(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':'))


def selection(value):
    if not isinstance(value,str) or len(value)>512 or any(ord(c)<32 or ord(c)>126 for c in value):return False
    parts=value.split('/')
    return (2<=len(parts)<=16 and parts[0] in ('lib','test') and parts[-1].endswith('.dart')
            and all(p not in ('.','..') and re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}',p) for p in parts))


def binding(d,digest):
    return dict(version=1,scope='imported-linked-commit-edit-comparison',comparison_profile=PROFILE,request_sha256=digest,
        comparison_id=d['comparison_id'],root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
        original_copy=d['original_copy'],proposed_copy=d['proposed_copy'],copy_history_sha256=d['copy_history_sha256'],
        edit_history_sha256=d['edit_history_sha256'],copy_attempt_id=d['copy_attempt_id'],edit_attempt_id=d['edit_attempt_id'],
        expected_original_tree=d['original_tree'],expected_proposed_tree=d['proposed_tree'],
        expected_original_fingerprint=d['original_fingerprint'],expected_proposed_fingerprint=d['proposed_fingerprint'])


def response(d,digest,reader,reason=None,facts=None,matching=False):
    value=binding(d,digest)
    value.update(status='refused' if reason else 'matching' if matching else 'changed',reason=reason)
    value.update({key:None if reason else facts[key] for key in FACTS})
    value.update(source_verified=False,mutation_authorized=False,execution_authorized=False,
                 working_tree='unknown',conflict='unknown',recorded_at=reader.timestamp())
    return value


def request(raw,reader):
    if not isinstance(raw,str) or len(raw.encode('utf-8'))>LIMIT:raise ValueError('Invalid comparison request.')
    d=json.loads(raw,object_pairs_hook=reader.unique)
    if (not isinstance(d,dict) or set(d)!=set(KEYS) or type(d['version']) is not int or d['version']!=1
            or d['scope']!='imported-linked-commit-edit-comparison-request' or d['comparison_profile']!=PROFILE
            or any(d[k] is not False for k in ('source_verified','mutation_authorized','execution_authorized'))
            or any(not reader.path(d[k]) for k in ('root','metadata_root','common_root','original_destination','original_copy','proposed_destination','proposed_copy'))
            or any(part.casefold().endswith('.xpc') for key in ('original_destination','original_copy','proposed_destination','proposed_copy') for part in d[key].split('/'))
            or not reader.path(d['python'],bundles=False) or any(p.casefold().endswith('.app') for p in d['python'].split('/'))
            or any(not reader.label(d[k],40,True) for k in ('commit','original_tree','proposed_tree','before_git_blob','after_git_blob'))
            or any(not reader.label(d[k],32,True) for k in ('comparison_id','copy_attempt_id','edit_attempt_id'))
            or any(not reader.label(d[k],64) for k in KEYS if k.endswith('_sha256') or k.endswith('_fingerprint'))
            or not selection(d['path']) or d['before_mode'] not in ('100644','100755') or d['after_mode']!=d['before_mode']
            or type(d['before_byte_length']) is not int or not 0<=d['before_byte_length']<=32768
            or type(d['after_byte_length']) is not int or not 0<=d['after_byte_length']<=16384
            or d['before_sha256']==d['after_sha256'] or d['before_git_blob']==d['after_git_blob']
            or d['original_tree']==d['proposed_tree'] or d['original_fingerprint']==d['proposed_fingerprint']):
        raise ValueError('Invalid comparison request.')
    prefix=d['common_root']+'/worktrees/'
    if (not d['metadata_root'].startswith(prefix)
            or not reader.COMPONENT.fullmatch(d['metadata_root'][len(prefix):].encode('utf-8'))
            or d['metadata_root'][len(prefix):].casefold() in ('.','..','.git')
            or reader.overlaps(d['root'],d['common_root'])
            or any(reader.overlaps(d['python'],d[k]) for k in ('root','metadata_root','common_root'))
            or reader.overlaps(d['original_destination'],d['proposed_destination'])):
        raise ValueError('Invalid comparison geometry.')
    for side in ('original','proposed'):
        if (not isinstance(d[side+'_run'],str) or re.fullmatch(r'asg-self-candidate-[a-f0-9]{8}',d[side+'_run']) is None
                or d[side+'_copy']!=d[side+'_destination']+'/'+d[side+'_run']+'/source-'+d['commit']
                or any(reader.overlaps(d[side+'_destination'],p) for p in
                    [d[k] for k in ('root','metadata_root','common_root','python')]+[str(Path(d['python']).parent)])
                or type(d[side+'_files']) is not int or not 1<=d[side+'_files']<=2048
                or type(d[side+'_directories']) is not int or not 1<=d[side+'_directories']<=128
                or type(d[side+'_bytes']) is not int or not 0<=d[side+'_bytes']<=262144
                or d[side+'_bytes']>d[side+'_files']*32768):
            raise ValueError('Invalid comparison bounds.')
    if (d['original_files']!=d['proposed_files'] or d['original_directories']!=d['proposed_directories']
            or d['original_bytes']<d['before_byte_length']
            or d['proposed_bytes']!=d['original_bytes']-d['before_byte_length']+d['after_byte_length']):
        raise ValueError('Invalid intended comparison counts.')
    value={k:d[k] for k in KEYS}
    if canonical(value)!=raw:raise ValueError('Noncanonical comparison request.')
    worst=response(value,hashlib.sha256(raw.encode()).hexdigest(),reader,'cleanup_uncertain')
    worst['recorded_at']='9999-12-31T23:59:59.123456Z'
    if len(canonical(worst).encode('utf-8'))>LIMIT:raise ValueError('Insufficient refusal capacity.')
    return value



# Pure JOINT wire protocol; no ownership or read consent.
JOINT_PROFILE='explicit-joint-proposed-copy-comparison-v1'


JOINT_KEYS = ('version','scope','comparison_profile','root','metadata_root','common_root','python','comparison_id','commit',
        'original_destination','original_run','original_copy','proposed_destination','proposed_run','proposed_copy',
        'copy_history_sha256','copy_request_sha256','copy_receipt_sha256','copy_attempt_id',
        'edit_history_sha256','edit_request_sha256','edit_receipt_sha256','edit_attempt_id',
        'source_request_sha256','source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256',
        'fresh_read_request_sha256','fresh_read_receipt_sha256',
        'manifest_sha256','original_tree','proposed_tree','original_fingerprint','proposed_fingerprint',
        'original_files','proposed_files','original_directories','proposed_directories','original_bytes','proposed_bytes',
        'path','before_mode','before_git_blob','before_sha256','before_byte_length','after_mode','after_git_blob','after_sha256',
        'after_byte_length','source_verified','mutation_authorized','execution_authorized')


def joint_binding(d,digest):
    return dict(version=1,scope='imported-joint-commit-edit-comparison',comparison_profile=JOINT_PROFILE,request_sha256=digest,
        comparison_id=d['comparison_id'],root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
        original_copy=d['original_copy'],proposed_copy=d['proposed_copy'],copy_history_sha256=d['copy_history_sha256'],
        edit_history_sha256=d['edit_history_sha256'],copy_attempt_id=d['copy_attempt_id'],edit_attempt_id=d['edit_attempt_id'],
        copy_request_sha256=d['copy_request_sha256'],copy_receipt_sha256=d['copy_receipt_sha256'],
        edit_request_sha256=d['edit_request_sha256'],edit_receipt_sha256=d['edit_receipt_sha256'],
        source_request_sha256=d['source_request_sha256'],source_record_sha256=d['source_record_sha256'],
        joint_context_sha256=d['joint_context_sha256'],document_context_sha256=d['document_context_sha256'],
        joint_plan_sha256=d['joint_plan_sha256'],joint_proposal_sha256=d['joint_proposal_sha256'],joint_history_sha256=d['joint_history_sha256'],
        fresh_read_request_sha256=d['fresh_read_request_sha256'],fresh_read_receipt_sha256=d['fresh_read_receipt_sha256'],
        expected_original_tree=d['original_tree'],expected_proposed_tree=d['proposed_tree'],
        expected_original_fingerprint=d['original_fingerprint'],expected_proposed_fingerprint=d['proposed_fingerprint'])


def joint_response(d,digest,reader,reason=None,facts=None,matching=False):
    value=joint_binding(d,digest)
    value.update(status='refused' if reason else 'matching' if matching else 'changed',reason=reason)
    value.update({key:None if reason else facts[key] for key in FACTS})
    value.update(source_verified=False,mutation_authorized=False,execution_authorized=False,
                 working_tree='unknown',conflict='unknown',recorded_at=reader.timestamp())
    return value


def joint_request(raw,reader):
    if not isinstance(raw,str) or len(raw.encode('utf-8'))>LIMIT:raise ValueError('Invalid comparison request.')
    d=json.loads(raw,object_pairs_hook=reader.unique)
    if (not isinstance(d,dict) or set(d)!=set(JOINT_KEYS) or type(d['version']) is not int or d['version']!=1
            or d['scope']!='imported-joint-commit-edit-comparison-request' or d['comparison_profile']!=JOINT_PROFILE
            or any(d[k] is not False for k in ('source_verified','mutation_authorized','execution_authorized'))
            or any(not reader.path(d[k]) for k in ('root','metadata_root','common_root','original_destination','original_copy','proposed_destination','proposed_copy'))
            or any(part.casefold().endswith('.xpc') for key in ('original_destination','original_copy','proposed_destination','proposed_copy') for part in d[key].split('/'))
            or not reader.path(d['python'],bundles=False) or any(p.casefold().endswith('.app') for p in d['python'].split('/'))
            or any(not reader.label(d[k],40,True) for k in ('commit','original_tree','proposed_tree','before_git_blob','after_git_blob'))
            or any(not reader.label(d[k],32,True) for k in ('comparison_id','copy_attempt_id','edit_attempt_id'))
            or any(not reader.label(d[k],64) for k in JOINT_KEYS if k.endswith('_sha256') or k.endswith('_fingerprint'))
            or not selection(d['path']) or d['before_mode'] not in ('100644','100755') or d['after_mode']!=d['before_mode']
            or type(d['before_byte_length']) is not int or not 0<=d['before_byte_length']<=32768
            or type(d['after_byte_length']) is not int or not 0<=d['after_byte_length']<=16384
            or d['before_sha256']==d['after_sha256'] or d['before_git_blob']==d['after_git_blob']
            or d['original_tree']==d['proposed_tree'] or d['original_fingerprint']==d['proposed_fingerprint']):
        raise ValueError('Invalid comparison request.')
    prefix=d['common_root']+'/worktrees/'
    if (not d['metadata_root'].startswith(prefix)
            or not reader.COMPONENT.fullmatch(d['metadata_root'][len(prefix):].encode('utf-8'))
            or d['metadata_root'][len(prefix):].casefold() in ('.','..','.git')
            or reader.overlaps(d['root'],d['common_root'])
            or any(reader.overlaps(d['python'],d[k]) for k in ('root','metadata_root','common_root'))
            or reader.overlaps(d['original_destination'],d['proposed_destination'])):
        raise ValueError('Invalid comparison geometry.')
    for side in ('original','proposed'):
        if (not isinstance(d[side+'_run'],str) or re.fullmatch(r'asg-self-candidate-[a-f0-9]{8}',d[side+'_run']) is None
                or d[side+'_copy']!=d[side+'_destination']+'/'+d[side+'_run']+'/source-'+d['commit']
                or any(reader.overlaps(d[side+'_destination'],p) for p in
                    [d[k] for k in ('root','metadata_root','common_root','python')]+[str(Path(d['python']).parent)])
                or type(d[side+'_files']) is not int or not 1<=d[side+'_files']<=2048
                or type(d[side+'_directories']) is not int or not 1<=d[side+'_directories']<=128
                or type(d[side+'_bytes']) is not int or not 0<=d[side+'_bytes']<=262144
                or d[side+'_bytes']>d[side+'_files']*32768):
            raise ValueError('Invalid comparison bounds.')
    if (d['original_files']!=d['proposed_files'] or d['original_directories']!=d['proposed_directories']
            or d['original_bytes']<d['before_byte_length']
            or d['proposed_bytes']!=d['original_bytes']-d['before_byte_length']+d['after_byte_length']):
        raise ValueError('Invalid intended comparison counts.')
    value={k:d[k] for k in JOINT_KEYS}
    if canonical(value)!=raw:raise ValueError('Noncanonical comparison request.')
    worst=joint_response(value,hashlib.sha256(raw.encode()).hexdigest(),reader,'cleanup_uncertain')
    worst['recorded_at']='9999-12-31T23:59:59.123456Z'
    if len(canonical(worst).encode('utf-8'))>LIMIT:raise ValueError('Insufficient refusal capacity.')
    return value


def facade(d,reader):
    return dict(version=1,scope='imported-linked-commit-copy-recheck-request',recheck_profile=reader.PROFILE,
        root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
        destination=d['original_destination'],copy_path=d['original_copy'],run_name=d['original_run'],commit=d['commit'],tree=d['original_tree'],
        manifest_sha256=d['manifest_sha256'],manifest_files=d['original_files'],manifest_directories=d['original_directories'],
        expected_fingerprint=d['original_fingerprint'],expected_bytes=d['original_bytes'],copy_history_sha256=d['copy_history_sha256'],
        copy_request_sha256=d['copy_request_sha256'],copy_receipt_sha256=d['copy_receipt_sha256'],copy_attempt_id=d['copy_attempt_id'],
        recheck_id=d['comparison_id'],source_request_sha256=d['source_request_sha256'],source_record_sha256=d['source_record_sha256'],
        context_sha256=d['context_sha256'],plan_sha256=d['plan_sha256'],proposal_sha256=d['proposal_sha256'],
        comparison_sha256=d['proposal_history_sha256'],source_verified=False,mutation_authorized=False,execution_authorized=False)


def observer_class(reader):
    class Comparison(reader.Observer):
        def read_facade(self,d):
            return facade(d,reader)

        def response(self,reason=None,facts=None,matching=False):
            return response(self.intent,self.digest,reader,reason=reason,facts=facts,matching=matching)

        def __init__(self,d,candidate):
            super().__init__(self.read_facade(d),candidate)
            self.intent=d;self.digest=hashlib.sha256(canonical(d).encode()).hexdigest()
            self.groups=[];self.runs=[];self.protected_ids=set();self.logical_bytes=0
            self.deadline=time.monotonic()+30

        def check(self):
            if self.uncertain:raise reader.Refusal('cleanup_uncertain')
            super().check()

        def acquired(self,fd):
            value=super().acquired(fd)
            if hasattr(self,'runtime_identity') and reader.signature(os.fstat(fd))[:2]==self.runtime_identity[1][:2]:
                raise reader.Refusal('invalid_output')
            return value

        def catalog(self,fd):
            if reader.signature(os.fstat(fd))[:2] in self.protected_ids:raise reader.Refusal('invalid_output')
            return super().catalog(fd)

        def disjoint(self,fd,others):
            ancestry=self.ancestry(fd);identity=reader.signature(os.fstat(fd))[:2]
            for other in others:
                if reader.signature(os.fstat(other))[:2] in ancestry or identity in self.ancestry(other):
                    raise reader.Refusal('invalid_output')

        def markers_all(self):
            self.check()
            for fd in self.runs:
                for marker in MARKERS:
                    try:os.stat(marker,dir_fd=fd,follow_symlinks=False)
                    except FileNotFoundError:pass
                    else:raise reader.Refusal('pending_copy')

        def acquire(self):
            super().acquire()
            self.disjoint(self.run,self.protected);self.disjoint(self.copy,self.protected)
            self.runs.append(self.run)
            self.groups.append(dict(side='original',fd=self.copy,path=self.intent['original_copy'],sets=[],identity=reader.signature(os.fstat(self.copy))[:2]))
            self.protected_ids={reader.signature(os.fstat(fd))[:2] for fd in self.protected}
            destination=self.pin(self.intent['proposed_destination'])
            others=self.protected+[self.destination,self.run,self.copy]
            self.disjoint(destination,others)
            run=self.pin(self.intent['proposed_destination']+'/'+self.intent['proposed_run']);self.disjoint(run,others)
            if os.fstat(run).st_mode&0o077:raise reader.Refusal('invalid_output')
            self.runs.append(run)
            copy=self.pin(self.intent['proposed_copy']);self.disjoint(copy,others)
            self.groups.append(dict(side='proposed',fd=copy,path=self.intent['proposed_copy'],sets=[],identity=reader.signature(os.fstat(copy))[:2]))
            self.markers_all()

        def group_entry(self,group,relative,directory=False):
            previous=self.copy;self.copy=group['fd']
            try:return super().entry(relative,directory)
            finally:self.copy=previous

        def group_walk(self,group):
            previous,sets=self.copy,self.readsets;self.copy,self.readsets=group['fd'],[]
            try:
                value=super().walk();group['sets'].extend(self.readsets)
                self.logical_bytes+=value['bytes']
                if self.logical_bytes>1572864:raise reader.Refusal('output_limit')
                return value
            finally:self.copy,self.readsets=previous,sets

        def capture(self,group):
            entries,_=group['sets'][0];index={};selected=None;total=0
            for relative,signature in entries.items():
                if not stat.S_ISREG(signature[2]):continue
                fd=self.group_entry(group,relative)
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
                    mode='100755' if signature[2]&stat.S_IXUSR else '100644'
                    blob=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body).hexdigest();sha=hashlib.sha256(body).hexdigest()
                    name=relative.decode('ascii');index[name]=(mode,blob,sha,len(body))
                    if name==self.intent['path']:selected=dict(mode=mode,git_blob=blob,sha256=sha,byte_length=len(body))
                finally:self.close(fd)
            self.logical_bytes+=total
            if self.logical_bytes>1572864:raise reader.Refusal('output_limit')
            return index,selected

        def validate_all(self):
            try:
                self.check();self.markers_all()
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
                for group in self.groups:
                    for _,catalogs in group['sets']:
                        self.check()
                        if reader.signature(os.fstat(group['fd']))!=catalogs[b''][0]:raise reader.Refusal('input_changed')
                for path,held,identity in self.roots:
                    fd=self.directory(path)
                    try:
                        if (reader.signature(os.fstat(fd))[:2]!=identity or reader.signature(os.fstat(held))[:2]!=identity
                                or self.held_path(held)!=path):raise reader.Refusal('input_changed')
                    finally:self.close(fd)
                if self.runtime()!=self.runtime_identity:raise reader.Refusal('input_changed')
                if any(os.fstat(fd).st_mode&0o077 for fd in self.runs):raise reader.Refusal('input_changed')
                self.markers_all();self.check()
            except OSError:raise reader.Refusal('input_changed') from None

        def classify(self,actual,selected,indexes):
            d=self.intent;all_expected=True;selected_matches=True
            for side,meta,chosen in zip(('original','proposed'),actual,selected):
                expected_selected={k:d[('before' if side=='original' else 'after')+'_'+{'mode':'mode','git_blob':'git_blob','sha256':'sha256','byte_length':'byte_length'}[k]]
                                   for k in ('mode','git_blob','sha256','byte_length')}
                same_selected=chosen==expected_selected;selected_matches=selected_matches and same_selected
                same_fingerprint=meta['observed_fingerprint']==d[side+'_fingerprint']
                same_facts=all(meta[k]==d[side+'_'+label] for k,label in
                    (('observed_tree','tree'),('files','files'),('directories','directories'),('bytes','bytes')))
                if same_fingerprint and (not same_facts or not same_selected):raise reader.Refusal('input_changed')
                all_expected=all_expected and same_fingerprint and same_facts and same_selected
            comparison=self.candidate.comparison_result(d['commit'],actual[1]['observed_fingerprint'],indexes[0],indexes[1])
            if comparison['truncated']:raise reader.Refusal('output_limit')
            same_whole=all(actual[0][k]==actual[1][k] for k in ('observed_tree','files','directories','bytes')) and selected[0]==selected[1]
            if actual[0]['observed_tree']==actual[1]['observed_tree'] and (not same_whole or comparison['changes']):
                raise reader.Refusal('input_changed')
            if actual[0]['observed_fingerprint']==actual[1]['observed_fingerprint'] and (not same_whole or comparison['changes']):
                raise reader.Refusal('input_changed')
            intended=(comparison['counts']==dict(added=0,modified=1,removed=0,executableChanged=0)
                and comparison['changes']==[dict(path=d['path'],kind='modified',executableChanged=False)])
            if all_expected and not intended:raise reader.Refusal('input_changed')
            facts={}
            for side,meta in zip(('original','proposed'),actual):
                facts.update({side+'_'+label:meta[key] for key,label in
                    (('observed_tree','tree'),('observed_fingerprint','fingerprint'),('files','files'),('directories','directories'),('bytes','bytes'))})
            facts.update(original_selected=selected[0],proposed_selected=selected[1],selected_matches=selected_matches,
                         comparison=comparison,descriptor_peak=self.peak)
            return facts,all_expected and intended

        def refusal(self,reason):
            if self.uncertain:reason='cleanup_uncertain'
            value=self.response(reason)
            self.payload=canonical(value);return value

        def run_comparison(self):
            value,reason=None,None
            try:
                self.check()
                if sys.platform!='darwin':raise reader.Refusal('unsupported_host')
                self.acquire()
                actual=[self.group_walk(group) for group in self.groups];self.validate_all()
                captures=[self.capture(group) for group in self.groups];self.validate_all()
                second=[self.group_walk(group) for group in self.groups];self.validate_all()
                for before,after in zip(actual,second):
                    if any(before[k]!=after[k] for k in reader.FACTS if k!='descriptor_peak'):raise reader.Refusal('input_changed')
                facts,matching=self.classify(actual,[v[1] for v in captures],[v[0] for v in captures])
                value=self.response(facts=facts,matching=matching);self.payload=canonical(value)
                if len(self.payload.encode('utf-8'))>LIMIT:raise reader.Refusal('output_limit')
                self.validate_all()
            except reader.Refusal as error:reason=error.reason
            except (OSError,ValueError,UnicodeError,KeyboardInterrupt):reason='stopped' if self.candidate._stop_requested else 'invalid_output'
            finally:
                for scan in tuple(self.scans):
                    try:self.close_scan(scan)
                    except reader.Refusal:self.uncertain=True
                for fd in tuple(self.fds):
                    try:self.close(fd)
                    except reader.Refusal:self.uncertain=True
            if self.uncertain:reason='cleanup_uncertain'
            else:
                try:self.check()
                except reader.Refusal as error:reason=error.reason
            if reason or value is None:return self.refusal(reason or 'unavailable')
            return value
    return Comparison


def observe(raw,candidate,reader):
    return observer_class(reader)(request(raw,reader),candidate).run_comparison()


def bundled(name):
    spec=importlib.util.spec_from_file_location('asg_linked_comparison_'+name,Path(__file__).with_name(name+'.py'))
    value=importlib.util.module_from_spec(spec);sys.modules[spec.name]=value;spec.loader.exec_module(value);return value


def main(argv):
    try:
        if len(argv)!=1:raise ValueError()
        fd=os.open(argv[0],os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        try:
            info=os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1 or info.st_size>LIMIT:raise ValueError()
            raw=os.read(fd,LIMIT+1).decode('utf-8')
            if len(raw.encode('utf-8'))!=info.st_size:raise ValueError()
            current=os.fstat(fd)
            if (current.st_dev,current.st_ino,current.st_size,current.st_mtime_ns,current.st_ctime_ns)!=(info.st_dev,info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns):raise ValueError()
        finally:os.close(fd)
        reader=bundled('imported_linked_commit_copy_recheck');data=request(raw,reader)
        candidate=bundled('prepare_self_candidate');signal.signal(signal.SIGTERM,candidate.request_stop)
        observer=observer_class(reader)(data,candidate);value=observer.run_comparison()
        try:observer.check()
        except reader.Refusal as error:value=observer.refusal(error.reason)
        sys.stdout.write(observer.payload)
        return 2 if value['status']=='refused' else 0
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        print('Linked-copy comparison unavailable.',file=sys.stderr);return 2


def joint_observer_class(reader):
    """Closed seven-label physical base only; no legacy DTO or receipt cast."""
    class JointOriginalComparison(observer_class(reader)):
        def read_facade(self,d):
            return dict(root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],destination=d['original_destination'],run_name=d['original_run'],copy_path=d['original_copy'])
        def response(self,reason=None,facts=None,matching=False):
            return joint_response(self.intent,self.digest,reader,reason,facts,matching)
    return JointOriginalComparison

if __name__=='__main__':raise SystemExit(main(sys.argv[1:]))
