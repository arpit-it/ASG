# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed joint original-only copy protocol. No document injection or replacement."""
import hashlib
import importlib.util
import json
import os
import stat
from pathlib import Path
import signal
import sys
import time

spec = importlib.util.spec_from_file_location('asg_joint_copy_kernel', Path(__file__).with_name('imported_linked_commit_copy.py'))
base = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = base
spec.loader.exec_module(base)
source, canonical, destination_path = base.source, base.canonical, base.destination_path
load, Refusal, FACTS, overlaps = base.load, base.Refusal, base.FACTS, base.overlaps
PROFILE = 'explicit-joint-original-baseline-v1'
REQUEST_LIMIT, RESPONSE_LIMIT = base.REQUEST_LIMIT, base.RESPONSE_LIMIT
KEYS = ('version', 'scope', 'copy_profile', 'source_request', 'source_request_sha256',
        'root', 'metadata_root', 'common_root', 'python', 'destination', 'attempt_id',
        'commit', 'tree', 'manifest_sha256', 'manifest_files', 'manifest_directories',
        'source_record_sha256', 'joint_context_sha256', 'document_context_sha256', 'joint_plan_sha256', 'joint_proposal_sha256',
        'joint_history_sha256', 'selected_files', 'source_verified', 'applies_replacement')

def request(raw, head):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > REQUEST_LIMIT:
        raise ValueError('Invalid copy request.')
    data = json.loads(raw, object_pairs_hook=head.index.unique)
    if (not isinstance(data, dict) or set(data) != set(KEYS)
            or type(data['version']) is not int or data['version'] != 1
            or data['scope'] != 'imported-joint-commit-copy-request'
            or data['copy_profile'] != PROFILE or data['source_verified'] is not False
            or data['applies_replacement'] is not False
            or not isinstance(data['source_request'], str)
            or not destination_path(data['destination'], head.index)
            or not head.label(data['attempt_id'], 32) or data['attempt_id'] == '0' * 32
            or not all(head.label(data[k], 64) for k in (
                'source_request_sha256', 'manifest_sha256', 'source_record_sha256',
                'joint_context_sha256', 'document_context_sha256', 'joint_plan_sha256', 'joint_proposal_sha256', 'joint_history_sha256'))
            or not all(head.parser.valid_oid(data[k]) for k in ('commit', 'tree'))
            or type(data['manifest_files']) is not int or not 1 <= data['manifest_files'] <= 2048
            or type(data['manifest_directories']) is not int or not 1 <= data['manifest_directories'] <= 128):
        raise ValueError('Invalid copy request.')
    parent = source.request(data['source_request'], head)
    if (source.canonical(parent) != data['source_request']
            or hashlib.sha256(data['source_request'].encode('utf-8')).hexdigest() != data['source_request_sha256']
            or any(data[k] != parent[k] for k in ('root', 'metadata_root', 'common_root', 'python', 'commit'))
            or any(overlaps(data['destination'], p) for p in (
                data['root'], data['metadata_root'], data['common_root'], data['python'], str(Path(data['python']).parent)))):
        raise ValueError('Invalid copy request.')
    selected = data['selected_files']
    if not isinstance(selected, list) or len(selected) != len(parent['selected_paths']):
        raise ValueError('Invalid copy request.')
    checked, total = [], 0
    for item, path in zip(selected, parent['selected_paths']):
        if (not isinstance(item, dict) or set(item) != {'path', 'mode', 'git_blob', 'sha256', 'byte_length'}
                or item['path'] != path or item['mode'] not in ('100644', '100755')
                or not head.parser.valid_oid(item['git_blob']) or not head.label(item['sha256'], 64)
                or type(item['byte_length']) is not int or not 0 <= item['byte_length'] <= 32768):
            raise ValueError('Invalid copy request.')
        total += item['byte_length']
        checked.append({k: item[k] for k in ('path', 'mode', 'git_blob', 'sha256', 'byte_length')})
    if total > 65536:
        raise ValueError('Invalid copy request.')
    data['selected_files'] = checked
    result = {key: data[key] for key in KEYS}
    if canonical(result) != raw:
        raise ValueError('Noncanonical copy request.')
    return result


def response(data, digest, head, reason, run=None):
    value = {'version': 1, 'scope': 'imported-joint-commit-copy', 'copy_profile': PROFILE,
             'request_sha256': digest, 'attempt_id': data['attempt_id'], 'root': data['root'],
             'metadata_root': data['metadata_root'], 'common_root': data['common_root'],
             'destination': data['destination'], 'commit': data['commit'], 'tree': data['tree'],
             'source_request_sha256': data['source_request_sha256'], 'source_record_sha256': data['source_record_sha256'],
             'joint_context_sha256': data['joint_context_sha256'], 'document_context_sha256': data['document_context_sha256'], 'joint_plan_sha256': data['joint_plan_sha256'],
             'joint_proposal_sha256': data['joint_proposal_sha256'], 'joint_history_sha256': data['joint_history_sha256'],
             'manifest_sha256': data['manifest_sha256'], 'manifest_files': data['manifest_files'],
             'manifest_directories': data['manifest_directories'], 'status': 'refused' if reason else 'prepared',
             'reason': reason, 'run_name': run}
    value.update({key: None for key in FACTS})
    value.update(source_verified=False, applies_replacement=False, working_tree='unknown',
                 conflict='unknown', recorded_at=head.index.timestamp())
    return value


class JointAttempt(base.Attempt):
    def emit_response(self, reason, run=None):
        return response(self.data, self.digest, self.head, reason, run)


def prepare_copy(raw, candidate, head):
    data = request(raw, head)
    attempt = JointAttempt(data, head, candidate)
    try:
        return attempt.prepare()
    finally:
        attempt.restore_module()


def main(argv):
    attempt = None
    try:
        head = load('asg_linked_copy_head', 'imported_head_index.py')
        candidate = load('asg_linked_copy_candidate', 'prepare_self_candidate.py')
        os.umask(0o077)
        if len(argv) != 1: raise ValueError()
        signal.signal(signal.SIGTERM, head.index.stop)
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > REQUEST_LIMIT: raise ValueError()
            raw = os.read(fd, REQUEST_LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or head.index.metadata.signature(os.fstat(fd)) != head.index.metadata.signature(before): raise ValueError()
        finally: os.close(fd)
        data = request(raw, head)
        attempt = JointAttempt(data, head, candidate)
        value = attempt.prepare()
        payload = canonical(value)
        if len(payload.encode('utf-8')) > RESPONSE_LIMIT: value = attempt.refuse('response_limit'); payload = canonical(value)
        if head.index._stop_requested and value['reason'] != 'cleanup_uncertain': value = attempt.refuse('stopped'); payload = canonical(value)
        elif value['reason'] != 'cleanup_uncertain' and (time.monotonic() >= attempt.deadline or head.index._deadline is not None and time.monotonic() >= head.index._deadline): value = attempt.refuse('deadline'); payload = canonical(value)
        sys.stdout.write(payload)
        return 0 if value['status'] == 'prepared' else 2
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Original linked baseline unavailable.', file=sys.stderr)
        return 2
    finally:
        if attempt is not None: attempt.restore_module()


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
