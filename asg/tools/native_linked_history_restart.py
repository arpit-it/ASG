# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Explicit two-process historical fixture; never builds or installs an app."""
import argparse
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
from native_restart_probe import BUNDLE, inspect_bundle

KEYS = {'version', 'bundle', 'mode', 'nonce', 'launch', 'pid', 'mapSha256',
        'historySha256', 'records', 'historicalOnly', 'currentAuthority',
        'workerCalls', 'physicalContextVerified'}


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('Duplicate report member')
        result[key] = value
    return result


def read_report(file, nonce, launch):
    if file.is_symlink() or not file.is_file() or file.stat().st_size > 4096:
        raise ValueError('Invalid report file')
    value = json.loads(file.read_text(), object_pairs_hook=unique_object)
    if (not isinstance(value, dict) or set(value) != KEYS or
            type(value['version']) is not int or value['version'] != 1 or
            type(value['launch']) is not int or value['launch'] != launch or
            value['bundle'] != BUNDLE or value['mode'] != 'linked-history' or
            value['nonce'] != nonce or type(value['pid']) is not int or value['pid'] <= 1 or
            type(value['records']) is not int or value['records'] != 5 or
            type(value['workerCalls']) is not int or value['workerCalls'] != 0 or
            value['historicalOnly'] is not True or value['currentAuthority'] is not False or
            value['physicalContextVerified'] is not False):
        raise ValueError('Historical fixture observation mismatch')
    for key in ('mapSha256', 'historySha256'):
        if (not isinstance(value[key], str) or len(value[key]) != 64 or
                any(c not in '0123456789abcdef' for c in value[key])):
            raise ValueError('Invalid historical digest')
    return value


def run_probe(bundle):
    if sys.platform != 'darwin':
        raise ValueError('Mac fixture only')
    executable, identity = inspect_bundle(bundle)
    root = Path(tempfile.mkdtemp(prefix='asg-linked-history-')).resolve()
    nonce = secrets.token_hex(16)
    reports = []
    for launch in (1, 2):
        if inspect_bundle(bundle) != (executable, identity):
            raise ValueError('Fixture binary changed')
        challenge = root / 'challenge.json'
        if launch == 2:
            if challenge.is_symlink() or not challenge.is_file():
                raise ValueError('Challenge replaced')
            challenge.unlink()
        with challenge.open('x') as stream:
            json.dump({'mode': 'linked-history', 'nonce': nonce, 'launch': launch}, stream)
        # Only the returned live child handle is owned. subprocess.run kills and
        # reaps its own child on timeout; no saved PID is ever used for control.
        completed = subprocess.run([str(executable)],
                                   env={**os.environ, 'ASG_LINKED_HISTORY_ROOT': str(root)},
                                   capture_output=True, timeout=30)
        if completed.returncode != 0:
            raise ValueError('Disposable linked history fixture failed')
        reports.append(read_report(root / f'launch-{launch}.json', nonce, launch))
    if (inspect_bundle(bundle) != (executable, identity) or
            reports[0]['pid'] == reports[1]['pid'] or
            any(reports[0][key] != reports[1][key] for key in ('mapSha256', 'historySha256', 'records'))):
        raise ValueError('Process restart history identity mismatch')
    return {'version': 1, 'bundleSha256': identity, 'control': str(root),
            'suppliedHistoricalFixture': True, 'nativeAnalysisVerified': False,
            'launches': reports}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', required=True)
    parser.add_argument('--run', action='store_true')
    args = parser.parse_args()
    if args.run:
        result = run_probe(args.bundle)
    else:
        executable, digest = inspect_bundle(args.bundle)
        result = {'executable': str(executable), 'bundleSha256': digest, 'launched': False}
    print(json.dumps(result, sort_keys=True))


if __name__ == '__main__':
    main()
