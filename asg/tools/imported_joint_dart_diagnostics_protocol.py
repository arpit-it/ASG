# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure joint diagnostics wire validation and supplied-result serialization.

These records confer no ownership, read consent, staging or execution authority.
"""
import hashlib,json
import imported_linked_dart_diagnostics as kernel
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
PROFILE='explicit-joint-source-only-diagnostics-v1'
FLAGS=('source_verified','project_verified','mutation_authorized','execution_authorized')
KEYS=('version','scope','diagnostics_profile','sdk_review_request','sdk_review_receipt_sha256','sdk_identity','replacement','run_id',*FLAGS)
def sha(s):return hashlib.sha256(s.encode('utf-8')).hexdigest()
def request(raw):
    if type(raw) is not str or len(raw.encode('utf-8'))>65536:raise ValueError('request bound')
    d=json.loads(raw,object_pairs_hook=reader.unique)
    if (type(d) is not dict or list(d)!=list(KEYS) or type(d['version']) is not int or d['version']!=1
        or d['scope']!='imported-joint-source-diagnostics-request' or d['diagnostics_profile']!=PROFILE
        or any(type(d[k]) is not str for k in KEYS[3:8])
        or not reader.label(d['sdk_review_receipt_sha256'],64) or not reader.label(d['run_id'],32,True)
        or any(d[k] is not False for k in FLAGS)):raise ValueError('joint domain')
    reviewed,compared=kernel.joint_sdk_review_request(d['sdk_review_request'],comparison,reader)
    if len(d['sdk_identity'].encode())>8192:raise ValueError('identity bound')
    sdk=json.loads(d['sdk_identity'],object_pairs_hook=reader.unique)
    if kernel._sdk_identity_json(sdk,reviewed['sdk_root'],reader)!=d['sdk_identity']:raise ValueError('identity canonical')
    selected=d['replacement'].encode('utf-8')
    if len(selected)>16384 or len(selected)!=compared['after_byte_length'] or sha(d['replacement'])!=compared['after_sha256']:raise ValueError('selected bytes')
    if reader.canonical(d)!=raw:raise ValueError('canonical')
    worst=refusal(d,reviewed,compared,sha(raw),'cleanup_uncertain');worst['recorded_at']='9999-12-31T23:59:59.123456Z'
    if kernel._canonical_capacity(worst)>32768:raise ValueError('capacity')
    return d,reviewed,compared,sdk

def binding(d,reviewed,compared,digest):
    return dict(version=1,scope='imported-joint-source-only-diagnostics',diagnostics_profile=PROFILE,
      request_sha256=digest,run_id=d['run_id'],sdk_review_request_sha256=sha(d['sdk_review_request']),
      sdk_review_receipt_sha256=d['sdk_review_receipt_sha256'],comparison_request_sha256=sha(reviewed['comparison_request']),
      comparison_receipt_sha256=reviewed['comparison_receipt_sha256'],**{k:compared[k] for k in kernel.JOINT_SDK_LINEAGE},
      sdk_identity_sha256=sha(d['sdk_identity']),selected_path=compared['path'],source_sha256=sha(d['replacement']))
def refusal(d,reviewed,compared,digest,reason='unavailable'):
    if reason not in kernel.REFUSAL_REASONS:raise ValueError('reason')
    result=binding(d,reviewed,compared,digest)
    result.update(status='stopped' if reason=='stopped' else 'unavailable',reason=reason,protocol_version=None,diagnostics=[],
       **{k:False for k in FLAGS},recorded_at=reader.timestamp())
    return result

def _units(s):
    # Strict encode refuses isolated surrogate labels; Dart offsets count UTF16.
    return len(s.encode('utf-16-le'))//2

def completed(d,reviewed,compared,digest,*,status,diagnostics):
    """Serialize supplied bounded findings only. Never runs an analyzer."""
    import re
    if status not in ('clean','issues','incomplete') or type(diagnostics) is not list or len(diagnostics)>100:
        raise ValueError('diagnostics status/count')
    fields=('severity','type','code','message','offset','length','line','column')
    rows=[];units=_units(d['replacement'])
    for row in diagnostics:
        if type(row) is not dict or list(row)!=list(fields):raise ValueError('finding fields')
        if any(type(row[k]) is not str for k in fields[:4]):raise ValueError('finding strings')
        if (row['severity'] not in ('ERROR','WARNING','INFO')
            or re.fullmatch('[A-Z_]{1,80}',row['type'],re.ASCII) is None
            or re.fullmatch('[a-z0-9_]{1,120}',row['code'],re.ASCII) is None
            or not 1<=_units(row['message'])<=2048 or '\0' in row['message']):raise ValueError('finding labels')
        def integer(k,lo,hi):return type(row[k]) is int and lo<=row[k]<=hi
        if (not integer('offset',0,units) or not integer('length',0,units)
            or row['offset']+row['length']>units
            or not integer('line',1,units+1) or not integer('column',1,units+1)):raise ValueError('finding range')
        rows.append(dict(row))
    if (status=='clean') != (len(rows)==0) or (status=='incomplete') != any(r['code'].startswith('uri_') for r in rows):raise ValueError('finding status')
    value=binding(d,reviewed,compared,digest)
    value.update(status=status,reason=None,protocol_version='1.40.1',diagnostics=rows,
       **{k:False for k in FLAGS},recorded_at=reader.timestamp())
    raw=reader.canonical(value)
    if len(raw.encode('utf-8'))>32768:raise ValueError('result bound')
    return value
