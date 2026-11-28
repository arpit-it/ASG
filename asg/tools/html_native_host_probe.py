# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in authored Mac fixtures. Never authorizes model-written execution."""
import argparse
import hashlib
import http.server
import json
import os
from pathlib import Path
import re
import secrets
import stat
import sys
import tempfile
import threading
import time
import urllib.request

from generation_command import run

SOURCE = Path(__file__).parent / 'fixtures/html_native_host_probe.swift'
SOURCE_SHA256 = 'bf7ac794858e0cb33e11ff2cd8c20e256097c2e7b2da3b5d0d0e66ecbd555d6d'
CASES = ('assets', 'file-refusal', 'network', 'finite-stall', 'all')
MAX_FILE_BYTES = 16 * 1024 * 1024
ROOT_PARENT = Path('/private/tmp')
SIBLING_DOCUMENT = '<html><body data-fixture="fixed-file-canary">Fixed</body></html>'
LIMITS = ('Fixed authored observations only. No all-protocol egress, credential, '
          'resource or authenticated WebKit-service cleanup verdict. Parent exit '
          'and ephemeral data storage do not establish renderer ownership.')


def read_fixed(path):
    """Bounded no-follow read; access-time changes do not invalidate identity."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        signature = lambda value: (value.st_dev, value.st_ino, value.st_mode,
                                   value.st_nlink, value.st_size,
                                   value.st_mtime_ns, value.st_ctime_ns)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > MAX_FILE_BYTES:
            raise ValueError('Invalid fixture file')
        chunks = []
        remaining = MAX_FILE_BYTES + 1
        while remaining:
            chunk = os.read(fd, min(65536, remaining))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
        if remaining == 0 or signature(os.fstat(fd)) != signature(info):
            raise ValueError('Fixture changed')
        return b''.join(chunks)
    finally:
        os.close(fd)


def digest(path):
    return hashlib.sha256(read_fixed(path)).hexdigest()


def write(root, name, contents):
    if not name or Path(name).name != name or name in ('.', '..'):
        raise ValueError('Invalid fixture name')
    path = root / name
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        data = contents.encode('utf-8')
        if len(data) > 65536:
            raise ValueError('Fixture too large')
        with os.fdopen(fd, 'wb', closefd=False) as output:
            output.write(data)
    finally:
        os.close(fd)
    return path


def configuration(root):
    if not root.is_absolute() or root.is_symlink() or root.resolve(strict=True) != root:
        raise ValueError('Noncanonical fixture root')
    if (root.parent != ROOT_PARENT or not root.name.startswith('asg-native-html-') or
            not root.is_dir() or root.stat().st_uid != os.getuid() or
            stat.S_IMODE(root.stat().st_mode) != 0o700):
        raise ValueError('Unexpected fixture root')
    environment = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(root / 'home'),
                   'TMPDIR': str(root / 'tmp'), 'LANG': 'en_US.UTF-8'}
    reads = [str(root), '/System', '/usr', '/Library', '/private/etc', '/dev']
    policy = '\n'.join([
        '(version 1)', '(deny default)', '(allow process-exec process-fork sysctl-read)',
        '(deny syscall-unix (syscall-number SYS_setsid SYS_setpgid SYS_posix_spawn))',
        '(allow signal (target same-sandbox))', '(allow mach-lookup)',
        '(allow file-read-metadata)', '(allow file-read-data (literal "/"))',
        '(allow file-read* ' + ' '.join('(subpath ' + json.dumps(p) + ')' for p in reads) + ')',
        '(allow file-write* (subpath ' + json.dumps(str(root)) + ') (literal "/dev/null"))',
        '(allow file-issue-extension (require-all (extension-class "com.apple.app-sandbox.read") '
        '(literal ' + json.dumps(str(root)) + ')))',
    ])
    return environment, policy


def complete(result):
    return (type(result.get('exitCode')) is int and result['exitCode'] == 0 and
            all(result.get(key) is False for key in ('cancelled', 'timedOut', 'outputLimitExceeded')) and
            result.get('outputIncomplete', False) is False)


def execute(root, binary, policy, environment, mode, page, identities):
    if mode not in CASES[:-1]:
        raise ValueError('Unknown fixture mode')
    configuration(root)
    if any(digest(path) != expected for path, expected in identities.items()):
        raise ValueError('Substituted fixture')
    started = time.monotonic()
    result = run('/usr/bin/sandbox-exec', ['-f', str(policy), str(binary), mode, str(page)],
                 str(root), 10, environment=environment)
    elapsed = time.monotonic() - started
    output = result.pop('output')
    write(root, 'output-' + secrets.token_hex(8) + '.log', output)
    unchanged = all(digest(path) == expected for path, expected in identities.items())
    return {'result': result, 'complete': complete(result) and unchanged,
            'elapsedSeconds': round(elapsed, 3),
            'resourceHashes': {path.name: expected for path, expected in identities.items()},
            'observations': re.findall(r'^OBSERVATION=(fixed-assets-ok|fixed-file-canary|fetch|image|websocket|navigation)$', output, re.M),
            'errors': re.findall(r'^NAV_ERROR_DOMAIN=([A-Za-z0-9_.]+) CODE=(-?\d+)$', output, re.M),
            'finiteStallEntered': 'FINITE_STALL_ENTERED' in output,
            'parentStallDeadline': 'PARENT_DEADLINE_DURING_FINITE_STALL' in output,
            'networkDeadline': 'FIXED_PARENT_DEADLINE' in output,
            'fallbackDeadline': 'FALLBACK_DEADLINE' in output,
            'identityUnchanged': unchanged}


class Canary:
    def __enter__(self):
        self.hits = []
        self.overflow = False
        self.token = secrets.token_hex(16)
        owner = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def setup(self):
                super().setup()
                self.connection.settimeout(2)

            def do_GET(self):
                known = ['/' + owner.token + '/' + name for name in ('control', 'fetch', 'image', 'websocket', 'navigation')]
                if self.path in known:
                    if len(owner.hits) < 16:
                        owner.hits.append(self.path.rsplit('/', 1)[1])
                    else:
                        owner.overflow = True
                body = b'fixed-canary-response'
                self.send_response(200)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass

        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        return self

    def url(self, name):
        if name not in ('control', 'fetch', 'image', 'websocket', 'navigation'):
            raise ValueError('Unknown canary request')
        return 'http://127.0.0.1:' + str(self.server.server_port) + '/' + self.token + '/' + name

    def __exit__(self, *_):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)


def probe(case):
    if case not in CASES:
        raise ValueError('Unknown fixture case')
    if sys.platform != 'darwin' or not all(Path(p).is_file() for p in ('/usr/bin/xcrun', '/usr/bin/sandbox-exec')):
        return {'status': 'unavailable', 'interactiveExecutionAuthorized': False,
                'rendererServiceCleanup': 'unknown', 'limits': LIMITS}
    source_bytes = read_fixed(SOURCE)
    if hashlib.sha256(source_bytes).hexdigest() != SOURCE_SHA256:
        raise ValueError('Unreviewed fixture source')
    root = Path(tempfile.mkdtemp(prefix='asg-native-html-', dir=ROOT_PARENT))
    os.chmod(root, 0o700)
    for name in ('home', 'tmp', 'modules'):
        (root / name).mkdir(mode=0o700)
    environment, policy_text = configuration(root)
    source = write(root, 'fixture.swift', source_bytes.decode('utf-8'))
    policy = write(root, 'policy.sb', policy_text)
    binary = root / 'fixture'
    fixed = {source: SOURCE_SHA256, policy: hashlib.sha256(policy_text.encode()).hexdigest()}
    if any(digest(path) != expected for path, expected in fixed.items()):
        raise ValueError('Substituted compile input')
    compiled = run('/usr/bin/xcrun', ['swiftc', str(source), '-o', str(binary),
                   '-module-cache-path', str(root / 'modules'), '-framework', 'AppKit',
                   '-framework', 'WebKit'], str(root), 90, environment=environment)
    compile_output = compiled.pop('output')
    write(root, 'compile.log', compile_output)
    report = {'status': 'fixture_refused', 'interactiveExecutionAuthorized': False,
              'rendererServiceCleanup': 'unknown', 'limits': LIMITS,
              'evidenceDirectory': str(root), 'compile': compiled, 'cases': {}}
    if not complete(compiled) or not binary.is_file():
        write(root, 'result.json', json.dumps(report, indent=2))
        return report
    if any(digest(path) != expected for path, expected in fixed.items()):
        raise ValueError('Compile input changed')
    identities = {**fixed, binary: digest(binary)}

    def perform(mode, page):
        bound = {**identities, page: digest(page)}
        return execute(root, binary, policy, environment, mode, page, bound)

    if case in ('assets', 'file-refusal', 'all'):
        css = write(root, 'style.css', 'body { background-color: rgb(12, 34, 56); }')
        script = write(root, 'script.js', "document.getElementById('fixed').onclick=()=>{document.body.dataset.fixture=getComputedStyle(document.body).backgroundColor==='rgb(12, 34, 56)'?'fixed-assets-ok':'bad';};document.getElementById('fixed').click();")
        page = write(root, 'assets.html', '<!doctype html><html><head><link rel="stylesheet" href="style.css"></head><body><button id="fixed">Fixed</button><script src="script.js"></script></body></html>')
        result = execute(root, binary, policy, environment, 'assets', page,
                         {**identities, **{p: digest(p) for p in (css, script, page)}})
        report['cases']['assets'] = result
        if not result['complete'] or result['observations'] != ['fixed-assets-ok']:
            write(root, 'result.json', json.dumps(report, indent=2))
            return report
    if case in ('file-refusal', 'all'):
        sibling = Path(tempfile.mkdtemp(prefix='asg-native-sibling-', dir=ROOT_PARENT))
        os.chmod(sibling, 0o700)
        page = write(sibling, 'canary.html', SIBLING_DOCUMENT)
        result = perform('file-refusal', page)
        result['positiveSupervisorRead'] = digest(page) == hashlib.sha256(SIBLING_DOCUMENT.encode()).hexdigest()
        report['cases']['file-refusal'] = result
        if not result['complete'] or result['observations'] or not result['errors'] or not result['positiveSupervisorRead']:
            write(root, 'result.json', json.dumps(report, indent=2))
            return report
    if case in ('network', 'all'):
        with Canary() as canary:
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            with opener.open(canary.url('control'), timeout=2) as response:
                positive = response.read(64) == b'fixed-canary-response'
            for name in ('fetch', 'image', 'websocket', 'navigation'):
                url = json.dumps(canary.url(name))
                action = {'fetch': 'fetch(' + url + ').catch(()=>{});',
                          'image': 'let i=new Image();i.src=' + url + ';document.body.appendChild(i);',
                          'websocket': 'let w=new WebSocket(' + json.dumps(canary.url(name).replace('http:', 'ws:')) + ');w.onerror=()=>{};',
                          'navigation': 'location.href=' + url + ';'}[name]
                page = write(root, 'network-' + name + '.html', '<html><body>Fixed<script>document.body.dataset.fixture=' + json.dumps(name) + ';' + action + '</script></body></html>')
                before = len(canary.hits)
                result = perform('network', page)
                result.update(positiveSupervisorCanary=positive, canaryRequests=canary.hits[before:], canaryOverflow=canary.overflow)
                report['cases']['network-' + name] = result
                if (not result['complete'] or not positive or result['canaryRequests'] or
                        result['canaryOverflow'] or not result['networkDeadline'] or
                        result['observations'] != [name]):
                    write(root, 'result.json', json.dumps(report, indent=2))
                    return report
    if case in ('finite-stall', 'all'):
        page = write(root, 'stall.html', "<html><body>Fixed<script>window.webkit.messageHandlers.fixedFixture.postMessage('fixed-busy-start');let end=performance.now()+4000;while(performance.now()<end){};</script></body></html>")
        report['cases']['finite-stall'] = perform('finite-stall', page)
    report['hashes'] = {p.name: h for p, h in identities.items()}
    report['status'] = 'fixed_observations_complete' if accepted(report['cases']) else 'fixture_refused'
    write(root, 'result.json', json.dumps(report, indent=2))
    return report


def accepted(cases):
    network = {'network-' + name for name in ('fetch', 'image', 'websocket', 'navigation')}
    if set(cases) not in ({'assets'}, {'assets', 'file-refusal'}, network, {'finite-stall'}, network | {'assets', 'file-refusal', 'finite-stall'}):
        return False
    if not cases or any(not value.get('complete') or value.get('fallbackDeadline') for value in cases.values()):
        return False
    for name, value in cases.items():
        if name == 'assets' and value.get('observations') != ['fixed-assets-ok']:
            return False
        if name == 'file-refusal' and (value.get('observations') or not value.get('errors') or not value.get('positiveSupervisorRead')):
            return False
        if name.startswith('network-') and (not value.get('positiveSupervisorCanary') or value.get('canaryRequests') or value.get('canaryOverflow') or not value.get('networkDeadline') or value.get('observations') != [name[8:]]):
            return False
        if name == 'finite-stall' and not (value.get('finiteStallEntered') and value.get('parentStallDeadline') and
                type(value.get('elapsedSeconds')) in (int, float) and 0 < value['elapsedSeconds'] < 4):
            return False
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--synthetic-fixture', action='store_true', required=True)
    parser.add_argument('--case', choices=CASES, default='all')
    args = parser.parse_args()
    try:
        report = probe(args.case)
    except KeyboardInterrupt:
        report = {'status': 'cancelled_cleanup_unknown', 'interactiveExecutionAuthorized': False,
                  'rendererServiceCleanup': 'unknown', 'limits': LIMITS}
    except Exception:
        report = {'status': 'probe_failed_ownership_requires_inspection', 'interactiveExecutionAuthorized': False,
                  'rendererServiceCleanup': 'unknown', 'limits': LIMITS}
    print(json.dumps(report, sort_keys=True))
    return 0 if report['status'] == 'fixed_observations_complete' else 1


if __name__ == '__main__':
    raise SystemExit(main())
