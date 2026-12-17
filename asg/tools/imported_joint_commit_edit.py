# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Closed joint isolated one-path replacement profile; no source mutation or execution."""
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

def bundled(name):
    spec=importlib.util.spec_from_file_location('asg_joint_edit_'+name,Path(__file__).with_name(name+'.py'))
    value=importlib.util.module_from_spec(spec);sys.modules[spec.name]=value;spec.loader.exec_module(value);return value

base=bundled('imported_linked_commit_edit')
joint_reader=bundled('imported_joint_commit_copy_recheck')
class Reader:
    MARKERS=joint_reader.base.MARKERS
    Observer=joint_reader.Observer
    PROFILE=joint_reader.PROFILE
    Refusal=joint_reader.Refusal
    canonical=staticmethod(joint_reader.canonical)
    label=staticmethod(joint_reader.label)
    overlaps=staticmethod(joint_reader.overlaps)
    path=staticmethod(joint_reader.path)
    request=staticmethod(joint_reader.request)
    signature=staticmethod(joint_reader.signature)
    timestamp=staticmethod(joint_reader.timestamp)
    unique=staticmethod(joint_reader.unique)

PROFILE='explicit-joint-isolated-proposal-v1'
REQUEST_LIMIT,RESPONSE_LIMIT=base.REQUEST_LIMIT,base.RESPONSE_LIMIT
KEYS = ('version','scope','edit_profile','root','metadata_root','common_root','python',
        'original_destination','original_run','source_copy','destination','attempt_id','commit','tree',
        'manifest_sha256','manifest_files','manifest_directories','original_bytes','expected_proposed_bytes',
        'copy_history_sha256','copy_request_sha256','copy_receipt_sha256','copy_attempt_id',
        'recheck_request_sha256','recheck_observation_sha256','recheck_id','source_request_sha256',
        'source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256',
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
            or d['scope'] != 'imported-joint-commit-edit-request' or d['edit_profile'] != PROFILE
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
    validated=reader.request(reader.canonical(facade))
    if hashlib.sha256(reader.canonical(validated).encode()).hexdigest()!=d['recheck_request_sha256']:
        raise ValueError('Joint recheck request digest changed.')
    protected = [d[k] for k in ('root','metadata_root','common_root','python')]
    protected += [str(Path(d['python']).parent),str(Path(d['source_copy']).parent)]
    if any(reader.overlaps(d['destination'],p) for p in protected): raise ValueError('Invalid linked edit geometry.')
    result = {k:d[k] for k in KEYS}
    if canonical(result) != raw: raise ValueError('Noncanonical linked edit request.')
    return result


def read_request(d, reader):
    return dict(version=1,scope='imported-joint-commit-copy-recheck-request',recheck_profile=reader.PROFILE,
        root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],
        destination=d['original_destination'],copy_path=d['source_copy'],run_name=d['original_run'],commit=d['commit'],tree=d['tree'],
        manifest_sha256=d['manifest_sha256'],manifest_files=d['manifest_files'],manifest_directories=d['manifest_directories'],
        expected_fingerprint=d['expected_source_fingerprint'],expected_bytes=d['original_bytes'],copy_history_sha256=d['copy_history_sha256'],
        copy_request_sha256=d['copy_request_sha256'],copy_receipt_sha256=d['copy_receipt_sha256'],copy_attempt_id=d['copy_attempt_id'],
        recheck_id=d['recheck_id'],source_request_sha256=d['source_request_sha256'],source_record_sha256=d['source_record_sha256'],
        joint_context_sha256=d['joint_context_sha256'],document_context_sha256=d['document_context_sha256'],joint_plan_sha256=d['joint_plan_sha256'],joint_proposal_sha256=d['joint_proposal_sha256'],
        joint_history_sha256=d['joint_history_sha256'],source_verified=False,mutation_authorized=False,execution_authorized=False)


def response(d,digest,reader,reason=None,run=None,facts=None):
    result = dict(version=1,scope='imported-joint-commit-edit',edit_profile=PROFILE,request_sha256=digest,attempt_id=d['attempt_id'],
        root=d['root'],metadata_root=d['metadata_root'],common_root=d['common_root'],python=d['python'],source_copy=d['source_copy'],
        destination=d['destination'],commit=d['commit'],original_tree=d['tree'],expected_source_fingerprint=d['expected_source_fingerprint'],
        copy_history_sha256=d['copy_history_sha256'],recheck_request_sha256=d['recheck_request_sha256'],
        recheck_observation_sha256=d['recheck_observation_sha256'],joint_history_sha256=d['joint_history_sha256'],
        source_request_sha256=d['source_request_sha256'],source_record_sha256=d['source_record_sha256'],joint_context_sha256=d['joint_context_sha256'],document_context_sha256=d['document_context_sha256'],joint_plan_sha256=d['joint_plan_sha256'],joint_proposal_sha256=d['joint_proposal_sha256'],copy_request_sha256=d['copy_request_sha256'],copy_receipt_sha256=d['copy_receipt_sha256'],copy_attempt_id=d['copy_attempt_id'],
        selected_path=d['path'],selected_mode=d['before_mode'],before_sha256=d['before_sha256'],after_sha256=d['after_sha256'],
        after_byte_length=d['after_byte_length'],manifest_files=d['manifest_files'],manifest_directories=d['manifest_directories'],
        expected_proposed_bytes=d['expected_proposed_bytes'],status='refused' if reason else 'prepared',reason=reason,run_name=run)
    result.update({k:None if reason else facts[k] for k in FACTS})
    result.update(source_verified=False,original_mutation_authorized=False,execution_authorized=False,
                  working_tree='unknown',conflict='unknown',recorded_at=reader.timestamp())
    return result



def attempt_class(reader):
    class JointAttempt(base.attempt_class(reader)):
        def original_read_request(self,d):
            value=read_request(d,reader)
            return reader.request(reader.canonical(value))
        def emit_edit_response(self,reason=None,run=None,facts=None):
            return response(self.intent,self.digest,reader,reason=reason,run=run,facts=facts)
    return JointAttempt

def prepare(raw,candidate,reader):
    return attempt_class(reader)(request(raw,reader),candidate).run_operation()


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
        reader=Reader;data=request(raw,reader)
        candidate=bundled('prepare_self_candidate');signal.signal(signal.SIGTERM,candidate.request_stop)
        attempt=attempt_class(reader)(data,candidate);value=attempt.run_operation()
        try:attempt.check()
        except reader.Refusal as error:value=attempt.refuse(error.reason)
        sys.stdout.write(attempt.payload)
        return 0 if value['status']=='prepared' else 2
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        print('Linked proposed copy unavailable. Inspect any reported run.',file=sys.stderr);return 2


if __name__=='__main__':raise SystemExit(main(sys.argv[1:]))
