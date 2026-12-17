# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Closed joint read-only recheck profile; original complete request stays bound."""
import importlib.util
import json
import os
from pathlib import Path
import posixpath
import re
import signal
import stat
import sys

spec = importlib.util.spec_from_file_location('asg_joint_recheck_kernel', Path(__file__).with_name('imported_linked_commit_copy_recheck.py'))
base = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = base
spec.loader.exec_module(base)
LIMIT, FACTS = base.LIMIT, base.FACTS
canonical, unique, path, label = base.canonical, base.unique, base.path, base.label
COMPONENT, overlaps = base.COMPONENT, base.overlaps
signature, timestamp, Refusal = base.signature, base.timestamp, base.Refusal
PROFILE = 'explicit-joint-original-copy-recheck-v1'
KEYS = ('version', 'scope', 'recheck_profile', 'root', 'metadata_root', 'common_root', 'python',
        'destination', 'copy_path', 'run_name', 'commit', 'tree', 'manifest_sha256',
        'manifest_files', 'manifest_directories', 'expected_fingerprint', 'expected_bytes',
        'copy_history_sha256', 'copy_request_sha256', 'copy_receipt_sha256', 'copy_attempt_id',
        'recheck_id', 'source_request_sha256', 'source_record_sha256', 'joint_context_sha256', 'document_context_sha256',
        'joint_plan_sha256', 'joint_proposal_sha256', 'joint_history_sha256', 'source_verified',
        'mutation_authorized', 'execution_authorized')

def request(raw):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > LIMIT:
        raise ValueError('Invalid recheck request.')
    d = json.loads(raw, object_pairs_hook=unique)
    if (not isinstance(d, dict) or set(d) != set(KEYS)
            or type(d['version']) is not int or d['version'] != 1
            or d['scope'] != 'imported-joint-commit-copy-recheck-request'
            or d['recheck_profile'] != PROFILE
            or any(d[k] is not False for k in ('source_verified', 'mutation_authorized', 'execution_authorized'))
            or any(not path(d[k]) for k in ('root', 'metadata_root', 'common_root', 'destination', 'copy_path'))
            or not path(d['python'], bundles=False)
            or any(p.casefold().endswith('.app') for p in d['python'].split('/'))
            or any(not label(d[k], 40, True) for k in ('commit', 'tree'))
            or any(not label(d[k], 32, True) for k in ('copy_attempt_id', 'recheck_id'))
            or any(not label(d[k], 64) for k in ('manifest_sha256', 'expected_fingerprint',
                'copy_history_sha256', 'copy_request_sha256', 'copy_receipt_sha256',
                'source_request_sha256', 'source_record_sha256', 'joint_context_sha256', 'document_context_sha256',
                'joint_plan_sha256', 'joint_proposal_sha256', 'joint_history_sha256'))
            or not isinstance(d['run_name'], str)
            or re.fullmatch(r'asg-self-candidate-[a-f0-9]{8}', d['run_name']) is None
            or d['copy_path'] != d['destination'] + '/' + d['run_name'] + '/source-' + d['commit']
            or type(d['manifest_files']) is not int or not 1 <= d['manifest_files'] <= 2048
            or type(d['manifest_directories']) is not int or not 1 <= d['manifest_directories'] <= 128
            or type(d['expected_bytes']) is not int or not 0 <= d['expected_bytes'] <= 262144
            or d['expected_bytes'] > d['manifest_files'] * 32768):
        raise ValueError('Invalid recheck request.')
    prefix = d['common_root'] + '/worktrees/'
    if (not d['metadata_root'].startswith(prefix)
            or not COMPONENT.fullmatch(d['metadata_root'][len(prefix):].encode('utf-8'))
            or d['metadata_root'][len(prefix):].casefold() in ('.', '..', '.git')
            or overlaps(d['root'], d['common_root'])
            or any(overlaps(d['destination'], d[k]) for k in ('root', 'metadata_root', 'common_root', 'python'))
            or overlaps(d['destination'], posixpath.dirname(d['python']))
            or any(overlaps(d['python'], d[k]) for k in ('root', 'metadata_root', 'common_root'))):
        raise ValueError('Invalid recheck geometry.')
    result = {k: d[k] for k in KEYS}
    if canonical(result) != raw:
        raise ValueError('Noncanonical recheck request.')
    return result



def response(d, digest, reason=None, facts=None):
    result = dict(version=1, scope='imported-joint-commit-copy-recheck', recheck_profile=PROFILE,
        request_sha256=digest, recheck_id=d['recheck_id'], root=d['root'], metadata_root=d['metadata_root'],
        common_root=d['common_root'], python=d['python'], copy_path=d['copy_path'],
        copy_history_sha256=d['copy_history_sha256'], copy_request_sha256=d['copy_request_sha256'],
        copy_receipt_sha256=d['copy_receipt_sha256'], copy_attempt_id=d['copy_attempt_id'],
        source_request_sha256=d['source_request_sha256'], source_record_sha256=d['source_record_sha256'],
        joint_context_sha256=d['joint_context_sha256'], document_context_sha256=d['document_context_sha256'],
        joint_plan_sha256=d['joint_plan_sha256'], joint_proposal_sha256=d['joint_proposal_sha256'],
        joint_history_sha256=d['joint_history_sha256'],
        commit=d['commit'], expected_tree=d['tree'], expected_fingerprint=d['expected_fingerprint'],
        expected_files=d['manifest_files'], expected_directories=d['manifest_directories'], expected_bytes=d['expected_bytes'])
    result['status'] = 'refused' if reason else 'matching' if facts['observed_fingerprint'] == d['expected_fingerprint'] else 'changed'
    result.update({k: None if reason else facts[k] for k in FACTS})
    result.update(reason=reason, source_verified=False, mutation_authorized=False,
                  execution_authorized=False, working_tree='unknown', conflict='unknown', recorded_at=timestamp())
    return result


class Observer(base.Observer):
    def response(self, reason=None, facts=None):
        return response(self.data, self.digest, reason=reason, facts=facts)


def observe(raw, candidate):
    return Observer(request(raw), candidate).run_observation()


def main(argv):
    observer = None
    try:
        if len(argv) != 1: raise ValueError()
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > LIMIT: raise ValueError()
            raw = os.read(fd, LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or signature(os.fstat(fd)) != signature(before): raise ValueError()
        finally: os.close(fd)
        data = request(raw)
        spec = importlib.util.spec_from_file_location('asg_linked_recheck_candidate', Path(__file__).with_name('prepare_self_candidate.py'))
        candidate = importlib.util.module_from_spec(spec); sys.modules[spec.name] = candidate; spec.loader.exec_module(candidate)
        signal.signal(signal.SIGTERM, candidate.request_stop)
        observer = Observer(data, candidate)
        value = observer.run_observation()
        try: observer.check()
        except Refusal as error: value = observer.refusal(error.reason)
        sys.stdout.write(observer.payload)
        return 2 if value['status'] == 'refused' else 0
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Joint-copy recheck unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
