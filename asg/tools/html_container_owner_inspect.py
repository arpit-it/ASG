# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Read-only fixed inert-owner observation; never a recovery or execution grant."""
import argparse
import json
import shutil
import subprocess

import html_container_ownership as ownership
import html_container_worker_probe as worker

LIMITATIONS = ('One current daemon observation only; no authenticated external authority, '
               'Stop/removal permission, cleanup proof or arbitrary-worker admission.')


def observe(directory, docker, *, run=worker.command):
    # Reject unsafe recorded input before contacting any daemon. Never use its
    # stored endpoint to select a daemon: pin the current trusted context first.
    saved = ownership.read(directory)
    probe = worker.Probe(docker, run=run)
    endpoint, _ = probe.pin_daemon()
    worker.require(endpoint == saved['daemon'], 'saved-daemon-changed')
    state = probe.inspect(saved['containerId'], saved['nonce'])
    status, running, pid = state.get('Status'), state.get('Running'), state.get('Pid')
    worker.require(type(pid) is int and type(running) is bool,
                   'invalid-owner-state')
    worker.require((status == 'created' and not running and pid == 0) or
                   (status == 'running' and running and 0 < pid <= 2147483647) or
                   (status == 'exited' and not running and pid == 0 and
                    type(state.get('ExitCode')) is int and
                    0 <= state['ExitCode'] <= 255), 'unsettled-owner-state')
    # No PID, endpoint, label, raw logs or daemon strings become action inputs.
    return {'observed': True, 'executed': False, 'state': status,
            'cleanup': 'unknown', 'lifecycle_authority': False,
            'limitations': LIMITATIONS}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('--record', required=True, help='Existing private ownership directory.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        result = observe(args.record, docker)
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'observed': False, 'executed': False, 'cleanup': 'unknown',
                  'lifecycle_authority': False, 'failure': 'owner-observation-refused',
                  'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result['observed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
