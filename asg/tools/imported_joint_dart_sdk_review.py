# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed joint SDK identity read only. Never runs the selected SDK."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import stat
import sys
import time

def bundled(name):
    spec=importlib.util.spec_from_file_location('asg_joint_sdk_'+name,Path(__file__).with_name(name+'.py'))
    module=importlib.util.module_from_spec(spec);sys.modules[spec.name]=module;spec.loader.exec_module(module);return module
kernel=bundled('imported_linked_dart_diagnostics')
pair=bundled('imported_joint_commit_edit_comparison')
class Reader:
    Observer=pair.Reader.Observer
    Refusal=pair.Reader.Refusal
    signature=staticmethod(pair.Reader.signature)
    timestamp=staticmethod(pair.Reader.timestamp)
    unique=staticmethod(pair.Reader.unique)
    path=staticmethod(pair.Reader.path)
    label=staticmethod(pair.Reader.label)
    overlaps=staticmethod(pair.Reader.overlaps)
    COMPONENT=pair.Reader.COMPONENT
    FACTS=pair.Reader.FACTS
    canonical=staticmethod(pair.canonical)
class Comparison:
    canonical=staticmethod(pair.canonical)
    request=staticmethod(pair.request)
    @staticmethod
    def observer_class(reader):
        if reader is not Reader:raise ValueError('Foreign physical reader.')
        return pair.Comparison
PROFILE='explicit-joint-isolated-sdk-review-v1'
REQUEST_LIMIT=65536
RECEIPT_LIMIT=32768
REFUSAL_REASONS=kernel.REFUSAL_REASONS
SDK_REVIEW_KEYS=('version','scope','review_profile','comparison_request','comparison_receipt_sha256','sdk_root','review_id','source_verified','mutation_authorized','execution_authorized')
LINEAGE=('root','metadata_root','common_root','python','original_copy','proposed_copy','copy_history_sha256','edit_history_sha256','copy_attempt_id','edit_attempt_id','copy_request_sha256','copy_receipt_sha256','edit_request_sha256','edit_receipt_sha256','source_request_sha256','source_record_sha256','joint_context_sha256','document_context_sha256','joint_plan_sha256','joint_proposal_sha256','joint_history_sha256','fresh_read_request_sha256','fresh_read_receipt_sha256')
def sdk_review_binding(data,compared,digest):
    return dict(version=1,scope='imported-joint-dart-sdk-review',review_profile=PROFILE,request_sha256=digest,review_id=data['review_id'],comparison_request_sha256=hashlib.sha256(data['comparison_request'].encode()).hexdigest(),comparison_receipt_sha256=data['comparison_receipt_sha256'],**{k:compared[k] for k in LINEAGE},sdk_root=data['sdk_root'])
def sdk_review_response(data, compared, digest, reader, *, reason=None, sdk=None, counts=None):
    if reason is not None and reason not in REFUSAL_REASONS:
        raise ValueError('Invalid SDK refusal reason.')
    result = sdk_review_binding(data, compared, digest)
    result.update(status='refused' if reason else 'reviewed', reason=reason,
        sdk_identity=None if reason else sdk,
        descriptor_peak=None if reason else counts['descriptor_peak'],
        read_bytes=None if reason else counts['read_bytes'],
        metadata_bytes=None if reason else counts['metadata_bytes'],
        source_verified=False, project_verified=False, mutation_authorized=False,
        execution_authorized=False, recorded_at=reader.timestamp())
    return result


def sdk_review_request(raw, comparison, reader):
    """Strict supplied-data preflight. It never creates ownership or read consent."""
    if comparison is not Comparison or reader is not Reader:raise ValueError('Foreign closed SDK protocol.')
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid SDK review request.')
    data = json.loads(raw, object_pairs_hook=reader.unique)
    if (not isinstance(data, dict) or set(data) != set(SDK_REVIEW_KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-joint-dart-sdk-review-request'
            or data['review_profile'] != PROFILE
            or not isinstance(data['comparison_request'], str)
            or not reader.label(data['comparison_receipt_sha256'], 64)
            or not reader.label(data['review_id'], 32, True)
            or not kernel._sdk_path(data['sdk_root'], reader)
            or any(data[key] is not False for key in ('source_verified', 'mutation_authorized', 'execution_authorized'))):
        raise ValueError('Invalid SDK review request.')
    compared = comparison.request(data['comparison_request'], reader)
    protected = [compared[key] for key in ('root', 'metadata_root', 'common_root', 'python',
        'original_destination', 'original_copy', 'proposed_destination', 'proposed_copy')]
    protected.extend((compared['original_destination'] + '/' + compared['original_run'],
        compared['proposed_destination'] + '/' + compared['proposed_run'],
        os.path.dirname(compared['python'])))
    if any(reader.overlaps(data['sdk_root'], value) for value in protected):
        raise ValueError('Invalid SDK review geometry.')
    canonical = reader.canonical({key: data[key] for key in SDK_REVIEW_KEYS})
    if canonical != raw:
        raise ValueError('Noncanonical SDK review request.')
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    worst = sdk_review_response(data, compared, digest, reader, reason='cleanup_uncertain')
    worst['recorded_at'] = '9999-12-31T23:59:59.123456Z'
    if kernel._canonical_capacity(worst) > RECEIPT_LIMIT:
        raise ValueError('Insufficient SDK refusal capacity.')
    return data, compared


def _final_sdk_review(value, data, compared, digest, reader, candidate, deadline):
    # Serialization is part of the bounded job. Signals latched there must revoke
    # reviewed facts; confirmed cleanup uncertainty always keeps precedence.
    for _ in range(3):
        payload = reader.canonical(value)
        oversized = len(payload.encode('utf-8')) > RECEIPT_LIMIT
        reason = value['reason']
        if reason != 'cleanup_uncertain':
            if candidate._stop_requested:
                reason = 'stopped'
            elif reason is None and deadline is not None and time.monotonic() >= deadline:
                reason = 'deadline'
        if oversized and reason not in ('cleanup_uncertain', 'stopped', 'deadline'):
            reason = 'output_limit'
        if reason != value['reason'] or oversized:
            value = sdk_review_response(data, compared, digest, reader, reason=reason)
            continue
        return value, payload
    raise ValueError('SDK response could not be finalized within its bound.')


class JointSdkOwner(kernel.acquisition_owner_class(Comparison,Reader)):
    def _validate_sdk_request(self,raw,candidate,comparison_module,reader_module):
        self.check()
        if (not self._copies_matching or candidate is not self.candidate or comparison_module is not Comparison or reader_module is not Reader):
            raise Reader.Refusal('invalid_output')
        data,compared=sdk_review_request(raw,Comparison,Reader)
        if compared!=self.intent:raise Reader.Refusal('input_changed')
        readonly(self);self.check();return data

def readonly(owner):
    if (owner._workspace_manager is not None or owner._bootstrap_grant is not None or owner._bootstrap_transport is not None or owner._job_scratch or owner._sdk_parent_retirement is not None):
        raise Reader.Refusal('invalid_output')

def _review_sdk(raw, candidate, *, deadline=None):
    comparison,reader=Comparison,Reader
    """Observe a fresh matching pair and SDK, then clear all facts on any refusal.

    The selected SDK is never executed. External SDK labels are constructed only
    after global original-baseline fences AND confirmed whole-owner cleanup.
    Durable current journals and one-use read consent remain the caller's duty.
    """
    data,compared=sdk_review_request(raw,comparison,reader)
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()
    sample = counts = None
    reason = None
    owner = None
    try:
        owner = JointSdkOwner(compared, candidate)
        if deadline is not None:
            owner.deadline = min(owner.deadline, deadline)
        owner.acquire_copies_readonly()
        owner._validate_sdk_request(raw, candidate, comparison, reader)
        # Pin SDK directory identity for full root separation, but reject stale
        # transport BEFORE any SDK runtime/snapshot/library payload acquisition.
        sdk = kernel.SdkAcquisition(owner, data['sdk_root'])
        readonly(owner)
        provisional = sdk.acquire_readonly()
        readonly(owner)
        owner.fence(sdk)
        # No preliminary reply/identity serialization before BOTH owners close.
        readonly(owner)
        owner.fence(sdk)
        counts = dict(descriptor_peak=owner.peak, read_bytes=owner.sdk_budget.read_bytes,
                      metadata_bytes=owner.sdk_budget.metadata_bytes)
        sample = provisional
    except reader.Refusal as error:
        reason = error.reason if error.reason in REFUSAL_REASONS else 'unavailable'
    except KeyboardInterrupt:
        reason = 'stopped'
    except (OSError, ValueError, TypeError, UnicodeError):
        reason = 'stopped' if candidate._stop_requested else 'invalid_output'
    finally:
        if owner is not None:
            try:
                try: readonly(owner)
                finally: owner.finish_cleanup()
            except (reader.Refusal, OSError, ValueError, KeyboardInterrupt):
                reason = 'cleanup_uncertain'
        if owner is not None and owner.uncertain:
            reason = 'cleanup_uncertain'
        if reason != 'cleanup_uncertain' and candidate._stop_requested:
            reason = 'stopped'
    if reason is None and owner is not None:
        if time.monotonic() >= owner.deadline:
            reason = 'deadline'
    if reason is None and (sample is None or counts is None):
        reason = 'unavailable'
    identity = None
    if reason is None:
        try: identity = kernel._sdk_identity_json(sample, data['sdk_root'], reader)
        except (ValueError, TypeError, UnicodeError): reason = 'invalid_output'
    value = sdk_review_response(data, compared, digest, reader, reason=reason,
                                sdk=identity, counts=counts)
    value, payload = _final_sdk_review(value, data, compared, digest, reader, candidate,
                                owner.deadline if owner is not None else deadline)
    return value,payload

def review_sdk(raw,candidate,*,deadline=None):
    return _review_sdk(raw,candidate,deadline=deadline)[0]

def main(argv):
    try:
        if len(argv)!=1:raise ValueError()
        fd=os.open(argv[0],os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        try:
            info=os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1 or info.st_size>REQUEST_LIMIT:raise ValueError()
            raw=os.read(fd,REQUEST_LIMIT+1).decode('utf-8')
            if len(raw.encode())!=info.st_size or Reader.signature(os.fstat(fd))!=Reader.signature(info):raise ValueError()
        finally:os.close(fd)
        candidate=bundled('prepare_self_candidate')
        signal.signal(signal.SIGTERM,candidate.request_stop)
        value,payload=_review_sdk(raw,candidate)
        sys.stdout.write(payload);return 2 if value['status']=='refused' else 0
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        print('Joint SDK review unavailable.',file=sys.stderr);return 2
if __name__=='__main__':raise SystemExit(main(sys.argv[1:]))
