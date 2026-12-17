# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Read-only, explicitly bound linked-copy observation. No repository reads."""
import datetime
import errno
try:
    import fcntl
except ImportError:
    fcntl = None
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import posixpath
import re
import signal
import stat
import sys
import time

LIMIT = 32768
PROFILE = 'explicit-linked-original-copy-recheck-v1'
MARKERS = ('.asg-linked-copy-pending', '.asg-imported-copy-pending', '.asg-preparation-pending')
KEYS = ('version', 'scope', 'recheck_profile', 'root', 'metadata_root', 'common_root', 'python',
        'destination', 'copy_path', 'run_name', 'commit', 'tree', 'manifest_sha256',
        'manifest_files', 'manifest_directories', 'expected_fingerprint', 'expected_bytes',
        'copy_history_sha256', 'copy_request_sha256', 'copy_receipt_sha256', 'copy_attempt_id',
        'recheck_id', 'source_request_sha256', 'source_record_sha256', 'context_sha256',
        'plan_sha256', 'proposal_sha256', 'comparison_sha256', 'source_verified',
        'mutation_authorized', 'execution_authorized')
FACTS = ('observed_tree', 'observed_fingerprint', 'files', 'directories', 'bytes', 'descriptor_peak')
COMPONENT = re.compile(rb'[A-Za-z0-9_. @-]{1,100}')


class Refusal(Exception):
    def __init__(self, reason):
        self.reason = reason


def canonical(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':'))


def unique(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError('Duplicate request member.')
        value[key] = item
    return value


def overlaps(a, b):
    a, b = a.casefold(), b.casefold()
    return a == b or a.startswith(b + '/') or b.startswith(a + '/')


def path(value, bundles=True):
    return (isinstance(value, str) and value.startswith('/') and value != '/'
            and not value.startswith('//') and posixpath.normpath(value) == value
            and len(value.encode('utf-8')) <= 4096
            and not any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in value)
            and (not bundles or not any(p.casefold().endswith(s) for p in value.split('/')
                        for s in ('.app', '.framework', '.bundle', '.xctest', '.plugin', '.appex'))))


def label(value, length, nonzero=False):
    return (isinstance(value, str) and re.fullmatch('[a-f0-9]{%d}' % length, value) is not None
            and (not nonzero or value != '0' * length))


def request(raw):
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > LIMIT:
        raise ValueError('Invalid recheck request.')
    d = json.loads(raw, object_pairs_hook=unique)
    if (not isinstance(d, dict) or set(d) != set(KEYS)
            or type(d['version']) is not int or d['version'] != 1
            or d['scope'] != 'imported-linked-commit-copy-recheck-request'
            or d['recheck_profile'] != PROFILE
            or any(d[k] is not False for k in ('source_verified', 'mutation_authorized', 'execution_authorized'))
            or any(not path(d[k]) for k in ('root', 'metadata_root', 'common_root', 'destination', 'copy_path'))
            or not path(d['python'], bundles=False)
            or any(p.casefold().endswith('.app') for p in d['python'].split('/'))
            or any(not label(d[k], 40, True) for k in ('commit', 'tree'))
            or any(not label(d[k], 32, True) for k in ('copy_attempt_id', 'recheck_id'))
            or any(not label(d[k], 64) for k in ('manifest_sha256', 'expected_fingerprint',
                'copy_history_sha256', 'copy_request_sha256', 'copy_receipt_sha256',
                'source_request_sha256', 'source_record_sha256', 'context_sha256',
                'plan_sha256', 'proposal_sha256', 'comparison_sha256'))
            or not isinstance(d['run_name'], str)
            or re.fullmatch(r'asg-self-candidate-[a-f0-9]{8}', d['run_name']) is None
            or d['copy_path'] != d['destination'] + '/' + d['run_name'] + '/source-' + d['commit']
            or type(d['manifest_files']) is not int or not 1 <= d['manifest_files'] <= 2048
            or type(d['manifest_directories']) is not int or not 1 <= d['manifest_directories'] <= 128
            or type(d['expected_bytes']) is not int or not 0 <= d['expected_bytes'] <= 262144
            or d['expected_bytes'] > d['manifest_files'] * 32768):
        raise ValueError('Invalid recheck request.')
    prefix = d['common_root'] + '/worktrees/'
    if (not d['metadata_root'].startswith(prefix)
            or not COMPONENT.fullmatch(d['metadata_root'][len(prefix):].encode('utf-8'))
            or d['metadata_root'][len(prefix):].casefold() in ('.', '..', '.git')
            or overlaps(d['root'], d['common_root'])
            or any(overlaps(d['destination'], d[k]) for k in ('root', 'metadata_root', 'common_root', 'python'))
            or overlaps(d['destination'], posixpath.dirname(d['python']))
            or any(overlaps(d['python'], d[k]) for k in ('root', 'metadata_root', 'common_root'))):
        raise ValueError('Invalid recheck geometry.')
    result = {k: d[k] for k in KEYS}
    if canonical(result) != raw:
        raise ValueError('Noncanonical recheck request.')
    return result


def signature(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def timestamp():
    now = datetime.datetime.now(datetime.timezone.utc)
    fraction = f'{now.microsecond:06d}'
    if fraction.endswith('000'): fraction = fraction[:3]
    return now.strftime('%Y-%m-%dT%H:%M:%S.') + fraction + 'Z'


def response(d, digest, reason=None, facts=None):
    result = dict(version=1, scope='imported-linked-commit-copy-recheck', recheck_profile=PROFILE,
        request_sha256=digest, recheck_id=d['recheck_id'], root=d['root'], metadata_root=d['metadata_root'],
        common_root=d['common_root'], python=d['python'], copy_path=d['copy_path'],
        copy_history_sha256=d['copy_history_sha256'], copy_request_sha256=d['copy_request_sha256'],
        copy_receipt_sha256=d['copy_receipt_sha256'], copy_attempt_id=d['copy_attempt_id'],
        commit=d['commit'], expected_tree=d['tree'], expected_fingerprint=d['expected_fingerprint'],
        expected_files=d['manifest_files'], expected_directories=d['manifest_directories'], expected_bytes=d['expected_bytes'])
    result['status'] = 'refused' if reason else 'matching' if facts['observed_fingerprint'] == d['expected_fingerprint'] else 'changed'
    result.update({k: None if reason else facts[k] for k in FACTS})
    result.update(reason=reason, source_verified=False, mutation_authorized=False,
                  execution_authorized=False, working_tree='unknown', conflict='unknown', recorded_at=timestamp())
    return result


class Observer:
    """Every acquired descriptor is charged before its first fallible identity read."""
    def __init__(self, data, candidate):
        self.data, self.candidate = data, candidate
        self.digest = hashlib.sha256(canonical(data).encode('utf-8')).hexdigest()
        self.fds, self.scans, self.peak, self.uncertain = {}, set(), 0, False
        self.roots, self.protected, self.readsets = [], [], []
        self.deadline = time.monotonic() + 15
        self.payload = None

    def check(self):
        if self.candidate._stop_requested:
            raise Refusal('stopped')
        if time.monotonic() >= self.deadline:
            raise Refusal('deadline')
        self.candidate.check_stop()

    def reserve(self):
        self.check()
        if len(self.fds) + len(self.scans) >= 128:
            raise Refusal('descriptor_limit')
        self.peak = max(self.peak, len(self.fds) + len(self.scans) + 1)

    def acquired(self, fd):
        self.fds[fd] = None
        try:
            self.fds[fd] = signature(os.fstat(fd))[:2]
        except BaseException:
            self.uncertain = True
            raise Refusal('cleanup_uncertain') from None
        return fd

    def open(self, name, flags, parent=None):
        self.reserve()
        return self.acquired(os.open(name, flags, dir_fd=parent))

    def dup(self, fd):
        self.reserve()
        return self.acquired(os.dup(fd))

    def close(self, fd):
        identity = self.fds[fd]
        for _ in range(3):
            try: os.close(fd)
            except OSError: self.uncertain = True
            try: current = os.fstat(fd)
            except OSError as error:
                if error.errno == errno.EBADF:
                    del self.fds[fd]
                    return
                self.uncertain = True
                break
            self.uncertain = True
            if identity != (current.st_dev, current.st_ino): break
        raise Refusal('cleanup_uncertain')

    def held_path(self, fd):
        raw = fcntl.fcntl(fd, fcntl.F_GETPATH, b'\0' * 1024)
        if b'\0' not in raw: raise Refusal('invalid_output')
        return os.fsdecode(raw.split(b'\0', 1)[0])

    def directory(self, value):
        fd = self.open('/', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            for part in value.split('/')[1:]:
                child = self.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, fd)
                self.close(fd); fd = child
            if self.held_path(fd) != value:
                raise Refusal('input_changed')
            return fd
        except BaseException:
            if fd in self.fds: self.close(fd)
            raise

    def pin(self, value):
        fd = self.directory(value)
        self.roots.append((value, fd, signature(os.fstat(fd))[:2]))
        return fd

    def ancestry(self, fd):
        values = set()
        current = self.dup(fd)
        try:
            for _ in range(2049):
                before = signature(os.fstat(current))[:2]; values.add(before)
                parent = self.open('..', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, current)
                after = signature(os.fstat(parent))[:2]
                self.close(current); current = parent
                if before == after: return values
            raise Refusal('output_limit')
        finally:
            if current in self.fds: self.close(current)

    def runtime(self):
        configured = Path(self.data['python'])
        resolved = str(configured.resolve(strict=True))
        if (not path(resolved, bundles=False) or resolved != str(Path(sys.executable).resolve(strict=True))
                or any(overlaps(resolved, self.data[k]) for k in ('root', 'metadata_root', 'common_root', 'destination'))
                or overlaps(posixpath.dirname(resolved), self.data['destination'])):
            raise Refusal('invalid_output')
        info = os.stat(resolved, follow_symlinks=False)
        if not stat.S_ISREG(info.st_mode): raise Refusal('invalid_output')
        return resolved, signature(info)

    def markers(self):
        self.check()
        for marker in MARKERS:
            try: os.stat(marker, dir_fd=self.run, follow_symlinks=False)
            except FileNotFoundError: pass
            else: raise Refusal('pending_copy')

    def acquire(self):
        self.runtime_identity = self.runtime()
        for name in ('root', 'metadata_root', 'common_root'):
            self.protected.append(self.pin(self.data[name]))
        self.protected.append(self.pin(posixpath.dirname(self.runtime_identity[0])))
        self.destination = self.pin(self.data['destination'])
        output_ancestry = self.ancestry(self.destination)
        output_identity = signature(os.fstat(self.destination))[:2]
        for protected in self.protected:
            if (signature(os.fstat(protected))[:2] in output_ancestry
                    or output_identity in self.ancestry(protected)):
                raise Refusal('invalid_output')
        self.run = self.pin(self.data['destination'] + '/' + self.data['run_name'])
        if os.fstat(self.run).st_mode & 0o077: raise Refusal('invalid_output')
        self.copy = self.pin(self.data['copy_path'])
        self.markers()

    def catalog(self, fd):
        before = signature(os.fstat(fd))
        self.reserve()
        scan = os.scandir(fd)
        self.scans.add(scan)
        names = []
        try:
            for entry in scan:
                self.check()
                names.append(os.fsencode(entry.name))
                if len(names) > 2176: raise Refusal('output_limit')
        finally:
            self.close_scan(scan)
        if signature(os.fstat(fd)) != before: raise Refusal('input_changed')
        names.sort()
        return before, names

    def close_scan(self, scan):
        for _ in range(3):
            try: scan.close()
            except OSError: self.uncertain = True
            else:
                self.scans.discard(scan)
                return
        raise Refusal('cleanup_uncertain')

    def walk(self):
        fingerprint = hashlib.sha256(b'ASG candidate tree v1\0')
        readset, catalogs = {}, {}
        files, directories, total, entries = 0, 0, 0, 0
        def visit(fd, prefix, depth):
            nonlocal files, directories, total, entries
            self.check(); directories += 1
            # Root counts as directory level one, including empty leaves.
            if depth >= 16: raise Refusal('invalid_output')
            if directories > 128: raise Refusal('output_limit')
            initial, names = self.catalog(fd)
            catalogs[prefix] = (initial, names)
            entries += len(names)
            if entries > 2176: raise Refusal('output_limit')
            seen, tree = set(), []
            for name in names:
                self.check()
                relative = prefix + name
                if (depth >= 16 or not COMPONENT.fullmatch(name) or name.lower() in (b'.', b'..', b'.git')
                        or name.lower() in seen or len(relative) > 512):
                    raise Refusal('invalid_output')
                seen.add(name.lower())
                child = self.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, fd)
                try:
                    info = os.fstat(child); readset[relative] = signature(info)
                    if stat.S_ISDIR(info.st_mode):
                        fingerprint.update(b'D' + relative + b'\0')
                        oid = visit(child, relative + b'/', depth + 1)
                        tree.append((name + b'/', b'40000 ' + name + b'\0' + bytes.fromhex(oid)))
                    elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                        if info.st_size > 32768: raise Refusal('output_limit')
                        body = bytearray()
                        while len(body) <= 32768:
                            self.check(); block = os.read(child, min(8192, 32769 - len(body)))
                            if not block: break
                            body.extend(block)
                        files += 1; total += len(body)
                        if files > 2048 or len(body) > 32768 or total > 262144: raise Refusal('output_limit')
                        if len(body) != info.st_size or signature(os.fstat(child)) != signature(info):
                            raise Refusal('input_changed')
                        executable = bool(info.st_mode & stat.S_IXUSR)
                        fingerprint.update((b'X' if executable else b'F') + relative + b'\0' + hashlib.sha256(body).digest())
                        oid = hashlib.sha1(b'blob ' + str(len(body)).encode() + b'\0' + body).digest()
                        tree.append((name, (b'100755 ' if executable else b'100644 ') + name + b'\0' + oid))
                    else: raise Refusal('invalid_output')
                finally:
                    self.close(child)
            if signature(os.fstat(fd)) != initial: raise Refusal('input_changed')
            content = b''.join(item for _, item in sorted(tree))
            return hashlib.sha1(b'tree ' + str(len(content)).encode() + b'\0' + content).hexdigest()
        tree = visit(self.copy, b'', 0)
        value = dict(observed_tree=tree, observed_fingerprint=fingerprint.hexdigest(), files=files,
                     directories=directories, bytes=total, descriptor_peak=self.peak)
        self.readsets.append((readset, catalogs))
        return value

    def entry(self, relative, directory=False):
        fd = self.dup(self.copy)
        try:
            for part in relative.rstrip(b'/').split(b'/') if relative else ():
                child = self.open(part, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, fd)
                self.close(fd); fd = child
            if directory and not stat.S_ISDIR(os.fstat(fd).st_mode): raise Refusal('input_changed')
            return fd
        except BaseException:
            if fd in self.fds: self.close(fd)
            raise

    def validate(self):
        try:
            self._validate()
        except OSError:
            raise Refusal('input_changed') from None

    def _validate(self):
        self.check(); self.markers()
        # Catalog reads can race existing bodies without changing directory times.
        # Finish all catalogs before the complete entry-signature pass, then fence
        # path identities/runtime last. These are dated fences, not an atomic read.
        for _, catalogs in self.readsets:
            for relative, expected in catalogs.items():
                fd = self.entry(relative, True)
                try:
                    if self.catalog(fd) != expected: raise Refusal('input_changed')
                finally: self.close(fd)
        for readset, _ in self.readsets:
            for relative, expected in readset.items():
                fd = self.entry(relative)
                try:
                    if signature(os.fstat(fd)) != expected: raise Refusal('input_changed')
                finally: self.close(fd)
        # Root has no parent entry in the readset. Recheck its full catalog
        # metadata after ALL catalogs and entries, including empty roots; an
        # addition/removal during a later scan must not survive as stale facts.
        for _, catalogs in self.readsets:
            self.check()
            if signature(os.fstat(self.copy)) != catalogs[b''][0]:
                raise Refusal('input_changed')
        for value, held, identity in self.roots:
            current = self.directory(value)
            try:
                if (signature(os.fstat(current))[:2] != identity or signature(os.fstat(held))[:2] != identity
                        or self.held_path(held) != value): raise Refusal('input_changed')
            finally: self.close(current)
        if self.runtime() != self.runtime_identity: raise Refusal('input_changed')
        if os.fstat(self.run).st_mode & 0o077: raise Refusal('input_changed')
        self.markers(); self.check()

    def response(self, reason=None, facts=None):
        return response(self.data, self.digest, reason=reason, facts=facts)

    def refusal(self, reason):
        if self.uncertain: reason = 'cleanup_uncertain'
        value = self.response(reason)
        self.payload = canonical(value)
        return value

    def run_observation(self):
        value, reason = None, None
        try:
            self.check()
            if sys.platform != 'darwin': raise Refusal('unsupported_host')
            self.acquire()
            first = self.walk(); self.validate()
            second = self.walk(); self.validate()
            if any(first[k] != second[k] for k in FACTS if k != 'descriptor_peak'):
                raise Refusal('input_changed')
            if first['observed_fingerprint'] == self.data['expected_fingerprint'] and (
                    first['observed_tree'] != self.data['tree'] or first['files'] != self.data['manifest_files']
                    or first['directories'] != self.data['manifest_directories'] or first['bytes'] != self.data['expected_bytes']):
                raise Refusal('input_changed')
            first['descriptor_peak'] = self.peak
            value = self.response(facts=first)
            self.payload = canonical(value)
            if len(self.payload.encode('utf-8')) > LIMIT: raise Refusal('output_limit')
            self.validate()
        except Refusal as error: reason = error.reason
        except (OSError, ValueError, UnicodeError, KeyboardInterrupt):
            reason = 'stopped' if self.candidate._stop_requested else 'invalid_output'
        finally:
            for scan in tuple(self.scans):
                try: self.close_scan(scan)
                except Refusal: self.uncertain = True
            for fd in tuple(self.fds):
                try: self.close(fd)
                except Refusal: self.uncertain = True
        if self.uncertain: reason = 'cleanup_uncertain'
        else:
            try: self.check()
            except Refusal as error: reason = error.reason
        if reason or value is None: return self.refusal(reason or 'unavailable')
        return value


def observe(raw, candidate):
    return Observer(request(raw), candidate).run_observation()


def main(argv):
    observer = None
    try:
        if len(argv) != 1: raise ValueError()
        fd = os.open(argv[0], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            before = os.fstat(fd)
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > LIMIT: raise ValueError()
            raw = os.read(fd, LIMIT + 1).decode('utf-8')
            if len(raw.encode('utf-8')) != before.st_size or signature(os.fstat(fd)) != signature(before): raise ValueError()
        finally: os.close(fd)
        data = request(raw)
        spec = importlib.util.spec_from_file_location('asg_linked_recheck_candidate', Path(__file__).with_name('prepare_self_candidate.py'))
        candidate = importlib.util.module_from_spec(spec); sys.modules[spec.name] = candidate; spec.loader.exec_module(candidate)
        signal.signal(signal.SIGTERM, candidate.request_stop)
        observer = Observer(data, candidate)
        value = observer.run_observation()
        try: observer.check()
        except Refusal as error: value = observer.refusal(error.reason)
        sys.stdout.write(observer.payload)
        return 2 if value['status'] == 'refused' else 0
    except (OSError, ValueError, TypeError, UnicodeError, RecursionError):
        print('Linked-copy recheck unavailable.', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
