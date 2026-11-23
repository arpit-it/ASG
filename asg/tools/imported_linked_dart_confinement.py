# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Unconnected linked-analyzer policy prerequisite; grants no execution authority.

Validation is lexical only. A future owner must independently pin/recheck real
root identities and create fresh private staging without aliases/hardlinks or
inherited protected descriptors. This module performs no IO, staging or launch.
A policy does not establish SDK trust, compatibility, consent or cleanup.
"""
from dataclasses import dataclass
import json
import posixpath


_SYSTEM_READS = ('/System', '/usr', '/bin', '/sbin', '/Library', '/private/etc',
                 '/private/var/db', '/private/preboot', '/dev')
_PROFILE_BYTES = 65536
_BUNDLES = ('.app', '.framework', '.bundle', '.xctest', '.xpc', '.plugin', '.appex')


def _path(value):
    try:
        valid = (type(value) is str and value.startswith('/') and value != '/'
                 and not value.startswith('//') and posixpath.normpath(value) == value
                 and len(value.encode('utf-8')) <= 4096
                 and not any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in value)
                 and not any(part.casefold().endswith(suffix)
                             for part in value.split('/') for suffix in _BUNDLES))
    except UnicodeError:
        valid = False
    if not valid:
        raise ValueError('Invalid linked policy path.')
    return value


def _overlaps(a, b):
    a, b = a.casefold(), b.casefold()
    return a == b or a.startswith(b + '/') or b.startswith(a + '/')


@dataclass(frozen=True, slots=True)
class LinkedAnalyzerLayout:
    """Supplied lexical layout, not observed filesystem identity or consent."""
    root: str
    metadata_root: str
    common_root: str
    original_copy: str
    proposed_copy: str
    original_sdk: str
    private_sdk: str
    source: str
    work: str

    def __post_init__(self):
        for name in self.__dataclass_fields__:
            _path(getattr(self, name))
        # Linked private metadata is intentionally nested within the common root.
        prefix = self.common_root + '/worktrees/'
        if (not self.metadata_root.startswith(prefix)
                or '/' in self.metadata_root[len(prefix):]
                or self.metadata_root[len(prefix):].casefold() in ('', '.', '..', '.git')
                or _overlaps(self.root, self.common_root)):
            raise ValueError('Invalid linked policy root geometry.')
        roots = (self.root, self.metadata_root, self.common_root)
        originals = (self.original_copy, self.proposed_copy, self.original_sdk)
        for i, value in enumerate(originals):
            if any(_overlaps(value, other) for other in roots + originals[:i]):
                raise ValueError('Overlapping protected policy paths.')
        staged = (self.private_sdk, self.source, self.work)
        for i, value in enumerate(staged):
            if any(_overlaps(value, other) for other in roots + originals + staged[:i]):
                raise ValueError('Overlapping private policy paths.')

    @property
    def protected(self):
        return (self.root, self.metadata_root, self.common_root,
                self.original_copy, self.proposed_copy, self.original_sdk)


def linked_analyzer_profile(layout):
    """Emit a bounded fixed policy only; no caller command or extra allowances.

    Only the fixed derived staged runtime may execute. This path permission does
    not bind argv, bytes, invocation count or establish SDK trust/consent.
    Executable image mapping is independently narrowed to the runtime, fixed
    snapshot and inertly tested system dependency locations. This is path-only
    permission, not image identity, signature or full SDK dependency validation.
    Explicit protected process-exec denial is independent of read denials.
    The explicit metadata denial is required: generic file-read* denial does not
    defeat the specific global metadata allowance on the tested native host.
    Broad system reads are retained only for runtime startup; protected exclusions
    remain explicit even beneath those prefixes. Writes are scratch-only.
    """
    if type(layout) is not LinkedAnalyzerLayout:
        raise ValueError('Expected a validated linked policy layout.')
    # Revalidate even a frozen object altered through low-level test/reflection APIs.
    LinkedAnalyzerLayout(**{name: getattr(layout, name)
                           for name in layout.__dataclass_fields__})

    def subpath(value):
        return '(subpath ' + json.dumps(value, ensure_ascii=False) + ')'

    runtime = _path(layout.private_sdk + '/bin/dartaotruntime')
    reads = (layout.private_sdk, layout.source, layout.work) + _SYSTEM_READS
    lines = ['(version 1)', '(deny default)', '(allow sysctl-read)',
             '(allow process-exec (literal ' + json.dumps(runtime, ensure_ascii=False) + '))',
             '(deny syscall-unix (syscall-number SYS_setsid SYS_setpgid SYS_posix_spawn))',
             '(allow signal (target same-sandbox))',
             '(allow mach-lookup (global-name "com.apple.cfprefsd.daemon") '
             '(global-name "com.apple.system.logger") (global-name "com.apple.logd") '
             '(global-name "com.apple.trustd"))',
             '(allow file-read-metadata)', '(allow file-read-data (literal "/"))',
             '(allow file-read* ' + ' '.join(map(subpath, reads)) + ')',
             '(allow file-write* ' + subpath(layout.work) + ' (literal "/dev/null"))']
    for value in layout.protected:
        scope = subpath(value)
        lines.extend(('(deny file-read* ' + scope + ')',
                      '(deny file-read-metadata ' + scope + ')',
                      '(deny file-write* ' + scope + ')',
                      '(deny process-exec ' + scope + ')'))
    # Read permission can also permit executable image loading. Add a denial,
    # rather than an allow-only rule, so broad data reads do not grant mapping.
    # These exceptions do not grant reads or override protected exclusions.
    snapshot = _path(layout.private_sdk + '/bin/snapshots/analysis_server_aot.dart.snapshot')
    images = (('literal', runtime), ('literal', snapshot),
              ('subpath', '/System/Library'), ('subpath', '/usr/lib'))
    exclusions = ' '.join('(require-not (' + kind + ' ' +
                          json.dumps(value, ensure_ascii=False) + '))'
                          for kind, value in images)
    lines.append('(deny file-map-executable (require-all ' + exclusions + '))')
    result = '\n'.join(lines) + '\n'
    if len(result.encode('utf-8')) > _PROFILE_BYTES:
        raise ValueError('Linked policy exceeds its bound.')
    return result
