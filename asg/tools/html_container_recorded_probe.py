# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in recorded fixed inert probe; never arbitrary execution or recovery."""
import argparse
import json
import shutil
import subprocess

import html_container_ownership as ownership
import html_container_worker_probe as worker

LIMITATIONS = (worker.LIMITATIONS + ' Saved identity never grants recovery authority; '
               'missing records do not prove launch absence. No process-loss recovery claim.')


class RecordedInertProbe(worker.Probe):
    def __init__(self, docker, directory, **options):
        super().__init__(docker, **options)
        self.directory = directory
        self.publication = 'not-attempted'
        self.creation_publication = 'not-attempted'

    def _admit(self):
        worker.require(self.script == worker.SCRIPT and
                       self.ready_kind == 'ASG_INERT_READY', 'non-inert-script-refused')
        ownership.require_empty(self.directory)

    def pin_daemon(self):
        endpoint, result = super().pin_daemon()
        ownership.require_endpoint(endpoint)
        return endpoint, result

    def plan(self):
        self._admit()
        return dict(self.preflight(), executed=False,
                    ownership_publication='not-attempted',
                    creation_intent_publication='not-attempted', limitations=LIMITATIONS)

    def before_create(self, nonce):
        value = ownership.creation_intent(self.daemon_endpoint, nonce)
        ownership.publish_intent(self.directory, value)
        worker.require(ownership.read_intent(self.directory) == value,
                       'creation-intent-readback-changed')
        self.creation_publication = 'confirmed'

    def before_start(self, identifier, nonce):
        intent = ownership.creation_intent(self.daemon_endpoint, nonce)
        worker.require(ownership.read_intent(self.directory) == intent,
                       'creation-intent-changed')
        value = ownership.identity(self.daemon_endpoint, identifier, nonce)
        ownership.publish(self.directory, value)
        worker.require(ownership.read(self.directory) == value and
                       ownership.read_intent(self.directory) == intent,
                       'ownership-readback-changed')
        self.publication = 'confirmed'
        # Publication is not a live ownership observation. Reinspect immediately
        # before Start; changed identity/policy must not inherit record authority.
        state = self.inspect(identifier, nonce)
        worker.require(state.get('Status') == 'created' and
                       state.get('Running') is False and
                       type(state.get('Pid')) is int and state['Pid'] == 0,
                       'recorded-created-state-changed')

    def execute(self):
        self.publication = 'unconfirmed'
        self.creation_publication = 'unconfirmed'
        self._admit()
        result = super().execute()
        result['ownership_publication'] = self.publication
        result['creation_intent_publication'] = self.creation_publication
        result['limitations'] = LIMITATIONS
        result['passed'] = (result['passed'] and self.publication == 'confirmed' and
                            self.creation_publication == 'confirmed')
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('--record', required=True, help='Existing canonical private empty directory.')
    parser.add_argument('--execute', action='store_true', help='Run only the fixed inert fixture.')
    args = parser.parse_args(argv)
    try:
        docker = shutil.which('docker')
        worker.require(docker is not None, 'docker-unavailable')
        probe = RecordedInertProbe(docker, args.record)
        result = probe.execute() if args.execute else probe.plan()
    except (worker.Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'cleanup': 'unknown', 'ownership_publication': 'unconfirmed',
                  'creation_intent_publication': 'unconfirmed',
                  'failure': 'recorded-probe-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
