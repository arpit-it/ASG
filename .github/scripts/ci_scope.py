# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Conservatively classify an exact PR diff; unknown inputs require full CI."""
import json
import os
from pathlib import Path
import re
import subprocess

SAFE_HISTORY = frozenset({
    'asg/docs/REQUIREMENTS.md',
    'asg/docs/history/AGENT_MEMORY.md',
    'asg/docs/history/PROGRESS.md',
})


def history_only(raw: bytes) -> bool:
    parts = raw.split(b'\0')
    if not raw or parts[-1] != b'' or (len(parts) - 1) % 2:
        return False
    for status, path in zip(parts[:-1:2], parts[1:-1:2]):
        try:
            if status != b'M' or path.decode('utf-8', errors='strict') not in SAFE_HISTORY:
                return False
        except UnicodeError:
            return False
    return True


def requires_full(event_name: str, event: dict, *, run=subprocess.run) -> bool:
    if event_name != 'pull_request':
        return True
    base = event.get('pull_request', {}).get('base', {}).get('sha')
    if not isinstance(base, str) or not re.fullmatch(r'[0-9a-f]{40}', base):
        return True
    result = run(['git', 'diff', '--no-renames', '--name-status', '-z', base, 'HEAD'],
                 capture_output=True, check=False)
    return result.returncode != 0 or not history_only(result.stdout)


def main():
    try:
        event = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
        full = requires_full(os.environ.get('GITHUB_EVENT_NAME', ''), event)
    except (OSError, ValueError, TypeError, AttributeError, KeyError):
        full = True
    value = 'true' if full else 'false'
    with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
        output.write(f'full={value}\n')
    print('Runtime checks required: focused on PRs, full on manual dispatch.' if full else 'History-only diff: policy checks required.')


if __name__ == '__main__':
    main()
