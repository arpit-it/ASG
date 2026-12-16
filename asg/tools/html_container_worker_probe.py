# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in inert-worker experiment, never an HTML execution adapter or grant."""
import argparse
import json
import math
import os
import re
import secrets
import shutil
import subprocess
import time

from generation_command import BoundedStageOutput

DIGEST = 'sha256:2f05f8a734509a7b3f26a912639488ee08f58a7b292d14d62271bcff9038768f'
IMAGE = 'mcr.microsoft.com/playwright@' + DIGEST
LABEL = 'org.asg.inert-worker-probe'
NAME = 'asg-inert-worker-probe'
MEMORY = 256 * 1024 * 1024
TMPFS = 'rw,noexec,nosuid,nodev,size=16777216,mode=1777'
# Both processes are fixed inert fixtures. No browser, input, mounts or network.
CHILD = "process.on('SIGTERM',()=>{});process.send('ASG_CHILD_READY');setTimeout(()=>process.exit(0),15000);setInterval(()=>{},1000)"
SCRIPT = ("const {spawn}=require('node:child_process');"
          "process.on('SIGTERM',()=>{});"
          "const child=spawn(process.execPath,['-e'," + json.dumps(CHILD) +
          "],{detached:true,stdio:['ignore','ignore','ignore','ipc']});"
          "child.on('message',m=>{if(m==='ASG_CHILD_READY')"
          "console.log(JSON.stringify({kind:'ASG_INERT_READY',child:child.pid}));});"
          "setTimeout(()=>process.exit(0),15000);setInterval(()=>{},1000)")
LIMITATIONS = ('Same local daemon observations only, not authenticated remote authority. '
               'No browser/HTML, credential/egress adversary or unavailable-platform acceptance. '
               'An exited container is not a general proof of renderer containment. '
               'The trusted inert timers are not an untrusted-code deadline boundary.')


class Refused(RuntimeError):
    """Static diagnostic only; raw daemon output is never a shared error."""


def require(condition, reason):
    if not condition:
        raise Refused(reason)


def command(argv, timeout=10):
    """Bound the owned CLI's output/time; never signal a discovered PID/group."""
    # Validate seconds before acquiring a process whose cleanup would be owed.
    # bool is not a duration, and arbitrary coercion must not run caller code.
    require(type(timeout) in (int, float), 'cli-invalid-timeout')
    try:
        budget = float(timeout)
    except (OverflowError, TypeError, ValueError):
        raise Refused('cli-invalid-timeout') from None
    require(math.isfinite(budget) and budget > 0, 'cli-invalid-timeout')
    environment = dict(os.environ)
    for key in ('DOCKER_HOST', 'DOCKER_CONTEXT', 'DOCKER_TLS_VERIFY', 'DOCKER_CERT_PATH'):
        environment.pop(key, None)
    # Acquisition spends the same budget. Popen itself is not interruptible here;
    # a late returned handle is refused and still receives owned cleanup.
    deadline = time.monotonic() + budget
    child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, env=environment)
    capture = None
    try:
        capture = BoundedStageOutput(child.stdout)
        while child.poll() is None:
            capture.capture(.02)
            require(not capture.overflow, 'cli-output-limit')
            require(time.monotonic() < deadline, 'cli-deadline')
        remaining = deadline - time.monotonic()
        require(remaining > 0, 'cli-deadline')
        capture.drain(min(.1, remaining))
        require(time.monotonic() < deadline, 'cli-deadline')
        require(not capture.overflow, 'cli-output-limit')
        require(child.returncode == 0, 'cli-failed')
        return capture.data.decode('utf-8', errors='strict').strip()
    finally:
        try:
            if child.poll() is None:
                child.kill()  # This Popen's still-owned CLI, never a container PID.
            child.wait(timeout=2)
        finally:
            # Capture ownership ends even when process cleanup is unconfirmed.
            # Closing these descriptors does not establish that the CLI exited.
            if capture is not None:
                capture.close()
            else:
                child.stdout.close()


def decoded(raw):
    try:
        def unique(pairs):
            value = {}
            for key, item in pairs:
                require(key not in value, 'duplicate-daemon-field')
                value[key] = item
            return value
        return json.loads(raw, object_pairs_hook=unique)
    except (ValueError, TypeError, RecursionError):
        raise Refused('invalid-daemon-json') from None


def create_arguments(nonce, *, script=SCRIPT):
    require(bool(re.fullmatch(r'[a-f0-9]{32}', nonce)), 'invalid-run-label')
    return ['create', '--pull=never', '--name', NAME,
            '--label', LABEL + '=' + nonce, '--user', '1000:1000',
            '--network', 'none', '--ipc', 'none', '--read-only', '--init',
            '--restart', 'no', '--stop-signal', 'SIGTERM',
            '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges=true',
            '--memory', str(MEMORY), '--memory-swap', str(MEMORY), '--cpus', '0.5',
            '--pids-limit', '32', '--tmpfs', '/tmp:' + TMPFS,
            '--ulimit', 'nofile=64:64', '--ulimit', 'core=0:0',
            '--ulimit', 'msgqueue=0:0',
            '--log-driver', 'json-file', '--log-opt', 'max-size=64k',
            '--log-opt', 'max-file=1', '--workdir', '/tmp',
            '--entrypoint', '/usr/bin/node', IMAGE, '-e', script]


def valid_container_state(state):
    """Admit only consistent fixed-worker lifecycle observations."""
    if not isinstance(state, dict):
        return False
    status, running, pid = state.get('Status'), state.get('Running'), state.get('Pid')
    if type(running) is not bool or type(pid) is not int:
        return False
    return ((status == 'created' and not running and pid == 0) or
            (status == 'running' and running and 0 < pid <= 2147483647) or
            (status == 'exited' and not running and pid == 0 and
             type(state.get('ExitCode')) is int and 0 <= state['ExitCode'] <= 255))


def validate_container(value, identifier, nonce, *, script=SCRIPT):
    """Require exact ownership AND observed policy before any lifecycle action."""
    require(isinstance(value, dict), 'invalid-container')
    config, host = value.get('Config'), value.get('HostConfig')
    require(isinstance(config, dict) and isinstance(host, dict) and
            isinstance(config.get('Labels'), dict), 'invalid-container-config')
    mounts, limits = value.get('Mounts'), host.get('Ulimits')
    require(isinstance(mounts, list) and all(isinstance(m, dict) for m in mounts) and
            isinstance(limits, list) and all(isinstance(x, dict) for x in limits),
            'invalid-container-policy')
    require(value.get('Id') == identifier and value.get('Image') == DIGEST and
            config.get('Labels', {}).get(LABEL) == nonce, 'container-identity-changed')
    require(config.get('User') == '1000:1000' and
            config.get('Entrypoint') == ['/usr/bin/node'] and
            config.get('Cmd') == ['-e', script] and
            config.get('WorkingDir') == '/tmp' and config.get('StopSignal') == 'SIGTERM' and
            config.get('OpenStdin') is False and config.get('Tty') is False,
            'worker-config-changed')
    require(host.get('NetworkMode') == 'none' and host.get('IpcMode') == 'none' and
            host.get('ReadonlyRootfs') is True and host.get('Init') is True and
            host.get('Privileged') is False and
            host.get('RestartPolicy') == {'Name': 'no', 'MaximumRetryCount': 0} and
            host.get('AutoRemove') is False and host.get('PidMode') in ('', None) and
            host.get('UTSMode') in ('', None), 'namespace-policy-changed')
    require(host.get('CapDrop') == ['ALL'] and not host.get('CapAdd') and
            host.get('SecurityOpt') == ['no-new-privileges=true'], 'security-policy-changed')
    require(host.get('Memory') == MEMORY and host.get('MemorySwap') == MEMORY and
            host.get('NanoCpus') == 500000000 and host.get('PidsLimit') == 32,
            'resource-policy-changed')
    require(host.get('Tmpfs') == {'/tmp': TMPFS} and not host.get('Binds') and
            not host.get('Devices') and not host.get('DeviceRequests') and
            not host.get('VolumesFrom') and
            all(m.get('Type') == 'tmpfs' and m.get('Destination') == '/tmp'
                and not m.get('Source') for m in mounts), 'mount-policy-changed')
    require(len(limits) == 3 and all(type(x.get('Name')) is str and
            type(x.get('Soft')) is int and type(x.get('Hard')) is int for x in limits),
            'invalid-ulimit-metadata')
    limits = {x.get('Name'): (x.get('Soft'), x.get('Hard')) for x in limits}
    require(limits == {'nofile': (64, 64), 'core': (0, 0), 'msgqueue': (0, 0)}, 'ulimit-policy-changed')
    require(host.get('LogConfig') == {'Type': 'json-file',
            'Config': {'max-size': '64k', 'max-file': '1'}}, 'log-policy-changed')
    require(isinstance(value.get('State'), dict), 'missing-container-state')
    require(valid_container_state(value['State']), 'unsettled-container-state')
    return value['State']


class Probe:
    # Repository-authored fixed probes only. This internal API is not a sandbox.
    script = SCRIPT
    ready_kind = 'ASG_INERT_READY'

    def __init__(self, docker, run=command, pause=time.sleep, now=time.monotonic):
        self.docker, self.run, self.pause, self.now = docker, run, pause, now
        self.prefix = [docker]
        self.daemon_endpoint = None
        self.state_observation_refused = False

    def call(self, *args):
        return self.run(self.prefix + list(args))

    def pin_daemon(self):
        """Read and pin current daemon/policy; this grants no launch admission."""
        host = decoded(self.call('context', 'inspect', '--format',
                                 '{{json .Endpoints.docker.Host}}'))
        require(isinstance(host, str) and host.startswith('unix:///') and
                '\x00' not in host and '\n' not in host, 'nonlocal-daemon-refused')
        # Pin all further calls; ambient DOCKER_HOST/CONTEXT cannot redirect them.
        self.prefix = [self.docker, '--host', host]
        self.daemon_endpoint = host
        server = decoded(self.call('version', '--format', '{{json .Server}}'))
        require(isinstance(server, dict) and server.get('Os') == 'linux' and
                server.get('Arch') == 'arm64', 'unsupported-daemon')
        security = decoded(self.call('info', '--format', '{{json .SecurityOptions}}'))
        require(isinstance(security, list) and
                'name=seccomp,profile=builtin' in security, 'default-seccomp-unverified')
        image = decoded(self.call('image', 'inspect', IMAGE))
        require(isinstance(image, list) and len(image) == 1 and
                isinstance(image[0], dict) and image[0].get('Id') == DIGEST and image[0].get('Os') == 'linux' and
                image[0].get('Architecture') == 'arm64' and
                isinstance(image[0].get('RepoDigests'), list) and
                IMAGE in image[0]['RepoDigests'], 'cached-image-mismatch')
        return host, {'eligible': True, 'image': IMAGE,
                      'daemon_version': server.get('Version'), 'limitations': LIMITATIONS}

    def preflight(self):
        _, result = self.pin_daemon()
        residue = self.call('container', 'ls', '--all', '--no-trunc',
                            '--filter', 'label=' + LABEL, '--format', '{{.ID}}')
        require(residue == '', 'prior-probe-needs-reconciliation')
        return result

    def inspect(self, identifier, nonce):
        require(bool(re.fullmatch(r'[a-f0-9]{64}', identifier)), 'invalid-container-id')
        value = decoded(self.call('container', 'inspect', identifier))
        require(isinstance(value, list) and len(value) == 1, 'invalid-inspection')
        try:
            return validate_container(value[0], identifier, nonce, script=self.script)
        except Refused as error:
            if str(error) in ('missing-container-state', 'unsettled-container-state'):
                self.state_observation_refused = True
            raise

    def cleanup(self, identifier, nonce):
        # A later plausible response cannot erase an uncertain lifecycle observation.
        require(not self.state_observation_refused, 'prior-state-observation-refused')
        state = self.inspect(identifier, nonce)
        stop_requested = state.get('Running') is True
        if stop_requested:
            self.call('stop', '--time', '1', identifier)
            state = self.inspect(identifier, nonce)
        require(state.get('Running') is False and type(state.get('Pid')) is int and
                state['Pid'] == 0 and
                state.get('Status') in ('exited', 'created'), 'stop-unsettled')
        exit_code = state.get('ExitCode') if state['Status'] == 'exited' else None
        require(exit_code is None or (type(exit_code) is int and 0 <= exit_code <= 255),
                'invalid-exit-observation')
        self.call('rm', identifier)  # No --force; never remove an active object.
        remaining = self.call('container', 'ls', '--all', '--no-trunc',
                              '--filter', 'id=' + identifier, '--format', '{{.ID}}')
        require(remaining == '', 'removal-unconfirmed')
        return {'observed_exit_code': exit_code, 'stop_requested': stop_requested}

    def before_create(self, nonce):
        """Optional repository-owned prerequisite; no external effect is implied."""

    def before_start(self, identifier, nonce):
        """Optional repository-owned prerequisite; returning does not grant recovery."""

    def execute(self):
        result = self.preflight()
        nonce, identifier = secrets.token_hex(16), None
        result.update({'executed': True, 'passed': False, 'cleanup': 'unknown',
                       'run_label': nonce})
        try:
            # An indeterminate create response never grants name-based Stop.
            result['requested_name'] = NAME
            self.before_create(nonce)
            identifier = self.call(*create_arguments(nonce, script=self.script))
            require(bool(re.fullmatch(r'[a-f0-9]{64}', identifier)), 'invalid-created-id')
            result['container_id'] = identifier
            state = self.inspect(identifier, nonce)
            require(state.get('Status') == 'created' and state.get('Running') is False,
                    'unexpected-created-state')
            self.before_start(identifier, nonce)
            self.call('start', identifier)
            deadline = self.now() + 5
            while True:
                require(self.now() < deadline, 'worker-ready-deadline')
                state = self.inspect(identifier, nonce)
                require(state.get('Running') is True, 'worker-not-running')
                require(self.now() < deadline, 'worker-ready-deadline')
                raw = self.call('logs', identifier)
                require(self.now() < deadline, 'worker-ready-deadline')
                if raw:
                    ready = decoded(raw)
                    require(isinstance(ready, dict) and set(ready) == {'kind', 'child'} and
                            ready['kind'] == self.ready_kind and
                            type(ready['child']) is int and 0 < ready['child'] <= 2147483647,
                            'invalid-worker-ready')
                    result['ready'] = True
                    break
                require(self.now() < deadline, 'worker-ready-deadline')
                self.pause(.1)
        except (Refused, OSError, ValueError, subprocess.SubprocessError):
            result['failure'] = 'worker-observation-failed'
        finally:
            if identifier and re.fullmatch(r'[a-f0-9]{64}', identifier):
                try:
                    result.update(self.cleanup(identifier, nonce))
                    if result.get('ready') and not result['stop_requested']:
                        result['failure'] = 'worker-exited-before-stop'
                    result['cleanup'] = 'own-container-removed'
                except (Refused, OSError, ValueError, subprocess.SubprocessError):
                    result['failure'] = 'cleanup-unconfirmed'
            result['passed'] = result.get('ready') is True and 'failure' not in result and \
                result['cleanup'] == 'own-container-removed'
        return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Run one fixed inert worker; never pull.')
    args = parser.parse_args(argv)
    docker = shutil.which('docker')
    try:
        require(docker is not None, 'docker-unavailable')
        probe = Probe(docker)
        result = probe.execute() if args.execute else dict(probe.preflight(), executed=False)
    except (Refused, OSError, ValueError, subprocess.SubprocessError):
        result = {'eligible': False, 'executed': False, 'passed': False,
                  'failure': 'preflight-refused', 'limitations': LIMITATIONS}
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get('passed', result.get('eligible', False)) else 1


if __name__ == '__main__':
    raise SystemExit(main())
