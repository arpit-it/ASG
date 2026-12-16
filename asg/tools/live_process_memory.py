# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Bounded process-memory observations for explicit local profiling.

Physical footprint, process-lifetime peak, RSS and MLX allocation metrics have
separate meanings. None establishes total model memory or hardware suitability.
"""
import json

MAX_SUMMARY_BYTES = 131072


def _unique_members(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('Ambiguous process-memory summary.')
        result[key] = value
    return result


def _integer(value):
    return type(value) is int and 0 <= value <= (1 << 63) - 1


def parse_footprint(raw, expected_pid):
    """Validate one byte-unit summary, without authenticating its producer."""
    if type(expected_pid) is not int or not 0 < expected_pid < (1 << 31):
        raise ValueError('Invalid selected process.')
    try:
        if not isinstance(raw, str) or len(raw.encode('utf-8')) > MAX_SUMMARY_BYTES:
            raise ValueError('Invalid process-memory summary size.')
        data = json.loads(raw, object_pairs_hook=_unique_members)
        if not isinstance(data, dict):
            raise ValueError()
        if data.get('unit') != 'byte' or type(data.get('bytes per unit')) is not int or data['bytes per unit'] != 1:
            raise ValueError()
        if data.get('errors') != [] or data.get('warnings') != []:
            raise ValueError()
        processes = data.get('processes')
        if not isinstance(processes, list) or len(processes) != 1:
            raise ValueError()
        process = processes[0]
        if not isinstance(process, dict) or type(process.get('pid')) is not int or process['pid'] != expected_pid:
            raise ValueError()
        auxiliary = process.get('auxiliary')
        if not isinstance(auxiliary, dict):
            raise ValueError()
        current = auxiliary.get('phys_footprint')
        peak = auxiliary.get('phys_footprint_peak')
        total = data.get('total footprint')
        footprint = process.get('footprint')
        if not all(_integer(value) for value in (current, peak, total, footprint)):
            raise ValueError()
        if current != footprint or total != current or peak < current:
            raise ValueError()
    except (ValueError, TypeError, UnicodeError, RecursionError):
        raise ValueError('Process-memory summary is unavailable or inconsistent.') from None
    return {
        'pid': expected_pid,
        'physical_footprint_bytes': current,
        'process_lifetime_peak_bytes': peak,
        'source': 'macos_footprint',
        'scope': 'One process; lifetime peak is not attributed to an individual request. Not total model memory or hardware suitability.',
    }


def _process_identity(pid, run, uid):
    import hashlib
    import subprocess
    result = run(
        ['/bin/ps', '-p', str(pid), '-o', 'uid=', '-o', 'lstart=', '-o', 'comm='],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2,
        check=True, env={'PATH': '/usr/bin:/bin', 'LC_ALL': 'C'},
    )
    raw = result.stdout
    if not isinstance(raw, bytes) or not 1 <= len(raw) <= 4096:
        raise ValueError()
    lines = raw.decode('utf-8').strip().splitlines()
    if len(lines) != 1 or any(ord(c) < 32 for c in lines[0]):
        raise ValueError()
    fields = lines[0].split(None, 6)
    if len(fields) != 7 or not fields[0].isdigit() or int(fields[0]) != uid:
        raise ValueError()
    if not fields[6] or not fields[5].isdigit():
        raise ValueError()
    return hashlib.sha256(lines[0].encode('utf-8')).hexdigest()


def observe_process_memory(pid, *, run=None, system=None):
    """Read only one owner-selected process, never its memory contents.

    Start-time/executable equality is a best-effort observation (ps start-time
    resolution is one second), not an ownership lease or model authentication.
    The fixed trusted OS summary tool has a five-second deadline. Its file read
    is bounded independently; no generic program or process action is accepted.
    """
    import os
    import stat
    import subprocess
    import sys
    import tempfile
    from pathlib import Path

    if type(pid) is not int or not 0 < pid < (1 << 31):
        raise ValueError('Invalid selected process.')
    if (system or sys.platform) != 'darwin':
        raise ValueError('OS process-memory observation is unavailable on this host.')
    run = run or subprocess.run
    uid = os.getuid()
    try:
        before = _process_identity(pid, run, uid)
        with tempfile.TemporaryDirectory(prefix='asg-process-memory-') as root:
            output = Path(root) / 'summary.json'
            fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            os.close(fd)
            run(
                ['/usr/bin/footprint', '-p', str(pid), '--noCategories',
                 '-f', 'bytes', '-j', str(output)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                timeout=5, check=True,
                env={'PATH': '/usr/bin:/bin', 'LC_ALL': 'C'},
            )
            fd = os.open(output, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, 'rb') as stream:
                info = os.fstat(stream.fileno())
                if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or
                        info.st_uid != uid or not 1 <= info.st_size <= MAX_SUMMARY_BYTES):
                    raise ValueError()
                raw = stream.read(MAX_SUMMARY_BYTES + 1)
            if len(raw) > MAX_SUMMARY_BYTES:
                raise ValueError()
            result = parse_footprint(raw.decode('utf-8'), pid)
        after = _process_identity(pid, run, uid)
        if before != after:
            raise ValueError()
    except (OSError, ValueError, UnicodeError, subprocess.SubprocessError):
        raise ValueError('OS process-memory observation is unavailable or changed.') from None
    result['process_identity_sha256'] = before
    result['selection_scope'] = (
        'Owner-selected PID, not authenticated model binding. Best-effort '
        'same-user ps start-time/executable identity; one-second start resolution.'
    )
    return result
