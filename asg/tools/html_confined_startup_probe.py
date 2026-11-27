# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Fixed-source developer experiment; never authorizes candidate execution."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
from urllib.parse import quote

from generation_command import run

CHROME = Path('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
DOCUMENT = '<html><body id="result">initial<script>document.body.dataset.probe="fixed-counter-1"</script></body></html>'
MARKER = 'data-probe="fixed-counter-1"'


def configuration(root):
    """Canonical private paths prevent symlink spelling and socket-length errors."""
    root = root.resolve(strict=True)
    temporary = root / 'tmp'
    profile = root / 'profile'
    temporary.mkdir(mode=0o700)
    profile.mkdir(mode=0o700)
    environment = {
        'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(root),
        'TMPDIR': str(temporary), 'MAC_CHROMIUM_TMPDIR': str(temporary),
        'LANG': 'en_US.UTF-8',
    }
    reads = [str(root), '/Applications/Google Chrome.app', '/System',
             '/usr', '/Library', '/private/etc', '/dev']
    policy = '\n'.join([
        '(version 1)', '(deny default)',
        '(allow process-exec process-fork sysctl-read)',
        '(deny syscall-unix (syscall-number SYS_setsid SYS_setpgid SYS_posix_spawn))',
        '(allow signal (target same-sandbox))', '(allow mach-lookup)',
        '(allow file-read-metadata)', '(allow file-read-data (literal "/"))',
        '(allow file-read* ' + ' '.join('(subpath ' + json.dumps(p) + ')' for p in reads) + ')',
        '(allow file-write* (subpath ' + json.dumps(str(root)) + ') (literal "/dev/null"))',
    ])
    arguments = ['--headless', '--disable-background-networking',
                 '--disable-component-update', '--no-first-run',
                 '--no-default-browser-check', '--user-data-dir=' + str(profile),
                 '--dump-dom', 'data:text/html,' + quote(DOCUMENT, safe='')]
    return environment, policy, arguments


def probe():
    if sys.platform != 'darwin' or not CHROME.is_file() or not Path('/usr/bin/sandbox-exec').is_file():
        return {'status': 'unavailable', 'interactiveExecutionAuthorized': False}
    before = hashlib.sha256(CHROME.read_bytes()).hexdigest()
    # Keep failed ownership evidence instead of deleting files after uncertainty.
    root = Path(tempfile.mkdtemp(prefix='asg-probe-', dir='/private/tmp'))
    os.chmod(root, 0o700)
    environment, policy, arguments = configuration(root)
    policy_path = root / 'policy.sb'
    policy_path.write_text(policy)
    os.chmod(policy_path, 0o600)
    result = run('/usr/bin/sandbox-exec', ['-f', str(policy_path), str(CHROME), *arguments],
                 str(root), 10, environment=environment)
    after = hashlib.sha256(CHROME.read_bytes()).hexdigest()
    output = result.pop('output')
    observed = (result['exitCode'] == 0 and MARKER in output and before == after
                and not result.get('outputIncomplete') and not result['outputLimitExceeded']
                and not result['cancelled'] and not result['timedOut'])
    report = {**result, 'status': 'fixed_document_observed' if observed else 'startup_refused',
              'interactiveExecutionAuthorized': False, 'chromeSha256': before,
              'binaryUnchanged': before == after,
              'documentSha256': hashlib.sha256(DOCUMENT.encode()).hexdigest(),
              'policySha256': hashlib.sha256(policy.encode()).hexdigest(),
              'socketDirectoryFailure': 'Failed to create socket directory' in output,
              'sessionEscapeDenied': 'setsid: Operation not permitted' in output}
    report_path = root / 'result.json'
    report_path.write_text(json.dumps(report, indent=2) + '\n')
    os.chmod(report_path, 0o600)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--synthetic-fixture', required=True, action='store_true')
    parser.parse_args()
    try:
        report = probe()
    except Exception:
        # Never echo raw browser paths, transport errors or inherited secrets.
        report = {'status': 'probe_failed_ownership_requires_inspection',
                  'interactiveExecutionAuthorized': False}
    print(json.dumps(report, sort_keys=True))
    return 0 if report['status'] == 'fixed_document_observed' else 1


if __name__ == '__main__':
    raise SystemExit(main())
