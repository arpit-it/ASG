# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed read-only joint pair profile. No legacy DTO/receipt conversion."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import stat
import sys

def bundled(name):
    spec=importlib.util.spec_from_file_location('asg_joint_pair_'+name,Path(__file__).with_name(name+'.py'))
    value=importlib.util.module_from_spec(spec);sys.modules[spec.name]=value;spec.loader.exec_module(value);return value

base=bundled('imported_linked_commit_edit_comparison')
joint_reader=bundled('imported_joint_commit_copy_recheck')
class Reader:
    # Exactly ten audited attributes; no dynamic module forwarding.
    Observer=joint_reader.Observer
    Refusal=joint_reader.Refusal
    signature=staticmethod(joint_reader.signature)
    timestamp=staticmethod(joint_reader.timestamp)
    unique=staticmethod(joint_reader.unique)
    path=staticmethod(joint_reader.path)
    label=staticmethod(joint_reader.label)
    overlaps=staticmethod(joint_reader.overlaps)
    COMPONENT=joint_reader.COMPONENT
    FACTS=joint_reader.FACTS

LIMIT=32768
PROFILE='explicit-joint-proposed-copy-comparison-v1'
canonical=base.canonical
selection=base.selection
FACTS=base.FACTS
KEYS = ('version','scope','comparison_profile','root','metadata_root','common_root','python','comparison_id','commit',
        'original_destination','original_run','original_copy','proposed_destination','proposed_run','proposed_copy',
        'copy_history_sha256','copy_request_sha256','copy_receipt_sha256','copy_attempt_id',
        'edit_history_sha256','edit_request_sha256','edit_receipt_sha256','edit_attempt_id',
        'source_request_sha256','source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256',
        'fresh_read_request_sha256','fresh_read_receipt_sha256',
        'manifest_sha256','original_tree','proposed_tree','original_fingerprint','proposed_fingerprint',
        'original_files','proposed_files','original_directories','proposed_directories','original_bytes','proposed_bytes',
        'path','before_mode','before_git_blob','before_sha256','before_byte_length','after_mode','after_git_blob','after_sha256',
        'after_byte_length','source_verified','mutation_authorized','execution_authorized')

def binding(d,digest):
    return dict(version=1,scope='imported-joint-commit-edit-comparison',comparison_profile=PROFILE,request_sha256=digest,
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
            or d['scope']!='imported-joint-commit-edit-comparison-request' or d['comparison_profile']!=PROFILE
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


class Comparison(base.observer_class(Reader)):
    def read_facade(self,d):
        # Physical containment state only, never a legacy request or receipt.
        return dict(root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
                    destination=d['original_destination'],run_name=d['original_run'],copy_path=d['original_copy'])

    def response(self,reason=None,facts=None,matching=False):
        return response(self.intent,self.digest,Reader,reason=reason,facts=facts,matching=matching)


def observe(raw,candidate):
    return Comparison(request(raw,Reader),candidate).run_comparison()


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
        reader=Reader;data=request(raw,reader)
        candidate=bundled('prepare_self_candidate');signal.signal(signal.SIGTERM,candidate.request_stop)
        observer=Comparison(data,candidate);value=observer.run_comparison()
        try:observer.check()
        except reader.Refusal as error:value=observer.refusal(error.reason)
        sys.stdout.write(observer.payload)
        return 2 if value['status']=='refused' else 0
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        print('Joint-copy comparison unavailable.',file=sys.stderr);return 2


if __name__=='__main__':raise SystemExit(main(sys.argv[1:]))
