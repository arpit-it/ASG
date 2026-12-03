# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha

"""Run one fixed Flutter operation with a deadline and owned process-group cleanup."""
import argparse
from contextlib import contextmanager, nullcontext
import json
import os
from pathlib import Path
import signal
import selectors
import stat
import subprocess
import sys
import threading
import time
import tempfile
import platform
import re
import fcntl

COMMAND_TIMEOUT_SECONDS = 180
OUTPUT_LIMIT_BYTES = 65536
RECEIPT_METADATA_LIMIT_BYTES = 4096

OPERATIONS = {
    'resolve': ['pub', 'get', '--offline'],
    'analyze': ['analyze', '--no-pub'],
    'test': ['test', '--no-pub'],
    'build': ['build', 'web', '--no-pub', '--no-web-resources-cdn'],
}

def _nonreaping_wait():
    """Exact-child exit only; no identity stamp, containment or cleanup proof.

    This helper is shipped as one standalone asset, so its stdlib-only Darwin
    binding stays here rather than importing development observation modules.
    """
    if sys.platform == 'darwin':
        import ctypes
        if platform.machine() != 'arm64' or ctypes.sizeof(ctypes.c_void_p) != 8:
            raise RuntimeError('Non-reaping supervision is unsupported on this host')
        class SigValue(ctypes.Union):
            _fields_ = [('integer', ctypes.c_int), ('pointer', ctypes.c_void_p)]
        class SigInfo(ctypes.Structure):
            _fields_ = [('signo', ctypes.c_int), ('error', ctypes.c_int),
                        ('code', ctypes.c_int), ('pid', ctypes.c_int),
                        ('uid', ctypes.c_uint), ('status', ctypes.c_int),
                        ('address', ctypes.c_void_p), ('value', SigValue),
                        ('band', ctypes.c_long), ('padding', ctypes.c_ulong * 7)]
        if ctypes.sizeof(SigInfo) != 104:
            raise RuntimeError('Unsupported non-reaping wait ABI')
        system = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
        system.waitid.argtypes = [ctypes.c_int, ctypes.c_uint, ctypes.POINTER(SigInfo), ctypes.c_int]
        system.waitid.restype = ctypes.c_int
        def query(pid):
            info = SigInfo()
            if system.waitid(1, pid, ctypes.byref(info), 0x25) != 0:
                raise ChildProcessError('Owned root is no longer waitable')
            if info.pid == 0:
                return None
            if info.signo != signal.SIGCHLD:
                raise ChildProcessError('Unexpected child event')
            return decode(pid, info.pid, info.code, info.status)
    else:
        if not all(hasattr(os, name) for name in ('waitid', 'P_PID', 'WEXITED', 'WNOHANG', 'WNOWAIT')):
            raise RuntimeError('Non-reaping supervision is unsupported on this host')
        def query(pid):
            info = os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT)
            if info is None:
                return None
            return decode(pid, info.si_pid, info.si_code, info.si_status)
    def decode(pid, reported, code, status):
        if reported != pid:
            raise ChildProcessError('Owned root exit identity changed')
        if code == 1 and 0 <= status <= 255:
            return status
        if code in (2, 3) and 0 < status < signal.NSIG:
            return -status
        raise ChildProcessError('Owned root exit is unavailable')
    return query


class BoundedStageOutput:
    """Single-threaded owned-pipe capture; EOF is never a shutdown prerequisite."""
    def __init__(self, stream):
        self.stream = stream
        self.data = bytearray()
        self.overflow = False
        self.eof = False
        self._selector = selectors.DefaultSelector()
        try:
            self._fd = stream.fileno()
            os.set_blocking(self._fd, False)
            self._selector.register(self._fd, selectors.EVENT_READ)
        except BaseException:
            self._selector.close()
            raise

    def capture(self, timeout):
        if self.eof:
            time.sleep(timeout)  # Keep live roots with closed stdout from busy-spinning.
            return
        try:
            ready = self._selector.select(timeout)
            if not ready:
                return
            chunk = os.read(self._fd, 4096)
        except (BlockingIOError, InterruptedError):
            return
        if not chunk:
            self.eof = True
            return
        remaining = OUTPUT_LIMIT_BYTES - len(self.data)
        self.data.extend(chunk[:remaining])
        self.overflow |= len(chunk) > remaining

    def drain(self, timeout=.1):
        if not 0 <= timeout <= .5:
            raise ValueError('Invalid output drain bound')
        deadline = time.monotonic() + timeout
        while not self.eof:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            self.capture(min(.01, remaining))
        return self.eof

    def close(self):
        try:
            self._selector.close()
        finally:
            self.stream.close()


def run(executable, arguments, cwd, timeout, parent_pid=None, environment=None, *, launch_observer=None):
    query_exit = _nonreaping_wait()  # Refuse unavailable capability before launch.
    owner = os.getpid()
    owned_pid = None
    captured = None
    cancelled = threading.Event()
    previous = {}
    if threading.current_thread() is threading.main_thread():
        for sig in (signal.SIGTERM, signal.SIGINT):
            previous[sig] = signal.signal(sig, lambda *_: cancelled.set())
    process = None
    timed_out = False
    def root_exit():
        def require_owned():
            if (os.getpid() != owner or process.pid != owned_pid or
                    process.returncode is not None):
                raise ChildProcessError('Exclusive root ownership is unavailable')
        require_owned()
        result = query_exit(owned_pid)
        require_owned()
        return result
    def signal_group(sig):
        # A successful exact-child WNOWAIT query pins ownership even for a fast
        # exited root. Never use poll/wait to decide whether signaling is safe.
        root_exit()
        try:
            os.killpg(owned_pid, sig)
        except ProcessLookupError:
            pass
        except PermissionError:
            if root_exit() is None:
                raise
    try:
        environment = environment if environment is not None else dict(os.environ, FLUTTER_SUPPRESS_ANALYTICS='true', DART_SUPPRESS_ANALYTICS='true', FLUTTER_STORAGE_BASE_URL='http://127.0.0.1:1')
        if parent_pid and os.getppid() != parent_pid:
            raise InterruptedError('Generation caller exited before launch')
        process = subprocess.Popen([executable, *arguments], cwd=cwd, env=environment, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        owned_pid = process.pid
        captured = BoundedStageOutput(process.stdout)
        deadline = time.monotonic() + timeout
        if launch_observer is not None:
            # Historical direct-child creation only. The root may already have
            # exited; retained ownership does not establish tool exec or cleanup.
            root_exit()
            try:
                launch_observer()
            except Exception:
                raise RuntimeError('Command-root observation could not be retained') from None
            if time.monotonic() >= deadline:
                timed_out = True
        while root_exit() is None:
            if parent_pid and os.getppid() != parent_pid:
                cancelled.set()
            if captured.overflow or cancelled.is_set() or time.monotonic() >= deadline:
                timed_out = time.monotonic() >= deadline
                break
            captured.capture(.05)
        # Always clean descendants too, even if a parent exited leaving workers.
        signal_group(signal.SIGTERM)
        grace_deadline = time.monotonic() + 2
        while root_exit() is None and time.monotonic() < grace_deadline:
            captured.capture(.01)
        signal_group(signal.SIGKILL)
        process.wait(timeout=2)  # Final group signal precedes the only normal reap.
        settled = captured.drain()
        if parent_pid and os.getppid() != parent_pid:
            cancelled.set()
        output = bytes(captured.data).decode('utf-8', errors='replace')
        return {**({'outputIncomplete': True} if not settled else {}),
                'exitCode': process.returncode if not settled else (-1 if timed_out or cancelled.is_set() or captured.overflow else process.returncode),
                'cancelled': cancelled.is_set(), 'timedOut': timed_out, 'outputLimitExceeded': captured.overflow, 'output': output}
    finally:
        failed = sys.exc_info()[0] is not None
        try:
            if process is not None and process.returncode is None:
                try:
                    signal_group(signal.SIGKILL)
                    process.wait(timeout=2)
                except (OSError, subprocess.SubprocessError):
                    if not failed:
                        raise
        finally:
            try:
                if captured is not None:
                    captured.close()
                elif process is not None:
                    process.stdout.close()
            except OSError:
                if not failed:
                    raise
            finally:
                for sig, handler in previous.items():
                    signal.signal(sig, handler)


def candidate_profile(directory, sdk, pub_cache, temporary, *, offline=False, preserved_outputs=()):
    # Seatbelt restrictions are inherited by all spawned tool/test processes.
    # No candidate-controlled path is interpolated as profile syntax.
    def subpath(value):
        return '(subpath ' + json.dumps(str(value)) + ')'
    reads = [directory, sdk, pub_cache, temporary, '/System', '/usr', '/bin',
             '/sbin', '/Library', '/private/etc', '/private/var/db', '/private/preboot', '/dev']
    return '\n'.join([
        '(version 1)', '(deny default)',
        '(allow process-exec process-fork sysctl-read)',
        '(deny syscall-unix (syscall-number SYS_setsid SYS_setpgid SYS_posix_spawn))',
        '(allow signal (target same-sandbox))',
        '(allow mach-lookup (global-name "com.apple.cfprefsd.daemon") '
        '(global-name "com.apple.system.logger") (global-name "com.apple.logd") '
        '(global-name "com.apple.trustd"))',
        '(allow file-read-metadata)', '(allow file-read-data (literal "/"))',
        '(allow file-read* ' + ' '.join(map(subpath, reads)) + ')',
        '(allow file-write* ' + subpath(directory) + ' ' + subpath(temporary) +
        ' (literal "/dev/null"))',
        *(['(deny file-write-unlink (literal ' + json.dumps(str(directory)) + '))']
          if offline else []),
        *(['(deny file-write-unlink (literal ' + json.dumps(str(directory / 'build')) + '))']
          if preserved_outputs else []),
        *['(deny file-write* ' + subpath(output) + ')' for output in preserved_outputs],
        *([] if offline else [
            '(allow network-inbound (local ip "localhost:*"))',
            '(allow network-outbound (remote ip "localhost:*"))',
        ]),
    ])


def named_test_arguments(directory, test_file, test_name):
    """Validate an authored selector before creating caches or launching code."""
    if (not isinstance(test_file, str) or len(test_file) > 240 or
            not re.fullmatch(r'test/(?:[a-zA-Z0-9_]+/)*[a-zA-Z0-9_]+_test\.dart', test_file) or
            not isinstance(test_name, str) or not test_name.strip() or len(test_name) > 200 or
            re.search(r'[\x00-\x1f\x7f]', test_name)):
        raise ValueError('Invalid named Flutter test target')
    directory = Path(directory)
    if not directory.is_absolute() or directory.resolve() != directory or not directory.is_dir():
        raise ValueError('Expected a canonical generated project directory')
    target = directory
    for part in test_file.split('/'):
        target = target / part
        if target.is_symlink():
            raise ValueError('Linked test target refused')
    if not target.is_file() or target.resolve() != target:
        raise ValueError('Named test file unavailable')
    # Flutter --plain-name is a substring match. Anchoring an escaped literal
    # selects the full name, including group prefixes, without shell parsing.
    return ['test', '--no-pub', '--reporter', 'json', '--name',
            '^' + re.escape(test_name) + '$', test_file]


def named_test_result(result, test_file, test_name):
    """Fail closed unless the bounded JSON stream proves one executed pass.

    This is command evidence only, not a semantic or revision-bound verdict.
    Raw events (including test prints, errors and private paths) are discarded.
    """
    passed = False
    reason = 'commandFailed'
    if (result.get('exitCode') == 0 and
            not any(result.get(k) for k in ('timedOut', 'cancelled', 'outputLimitExceeded', 'outputIncomplete'))):
        reason = 'incompleteProtocol'
        try:
            events = [json.loads(line) for line in result['output'].splitlines() if line.strip()]
            if (not events or any(not isinstance(e, dict) for e in events) or
                    events[0].get('type') != 'start' or
                    events[0].get('protocolVersion') != '0.1.1' or
                    sum(e.get('type') == 'start' for e in events) != 1 or
                    sum(e.get('type') == 'done' for e in events) != 1 or
                    events[-1].get('type') != 'done' or events[-1].get('success') is not True):
                raise ValueError('Incomplete protocol')
            starts, finishes = {}, {}
            for event in events:
                kind = event.get('type')
                if kind == 'error':
                    raise ValueError('Test error')
                if kind == 'testStart':
                    test = event['test']
                    identifier = test['id']
                    if type(identifier) is not int or identifier in starts or not isinstance(test['name'], str):
                        raise ValueError('Invalid test start')
                    starts[identifier] = test
                if kind == 'testDone':
                    identifier = event['testID']
                    if type(identifier) is not int or identifier not in starts or identifier in finishes:
                        raise ValueError('Invalid test completion')
                    if (type(event.get('hidden')) is not bool or
                            event.get('skipped') is not False or event.get('result') != 'success'):
                        raise ValueError('Skipped or failed test')
                    finishes[identifier] = event
            if set(starts) != set(finishes):
                raise ValueError('Unfinished tests')
            visible = [starts[i] for i, event in finishes.items() if not event['hidden']]
            if len(visible) == 1 and visible[0]['name'] == test_name:
                passed, reason = True, 'executedExactTest'
            else:
                reason = 'missingOrAmbiguousTest'
        except (ValueError, KeyError, TypeError):
            reason = 'invalidOrIncompleteProtocol'
    return {
        **result,
        'exitCode': result['exitCode'] if result.get('outputIncomplete') else (0 if passed else (result['exitCode'] or -1)),
        'output': 'Named Flutter test passed.' if passed else 'Named Flutter test did not establish a pass.',
        'targetedTest': {'file': test_file, 'name': test_name,
                         'status': 'passed' if passed else 'notPassed', 'reason': reason},
    }



def validate_offline_snapshot(directory, pub_cache):
    """Refuse aliases to outside inodes before creating or updating work files."""
    overlay = directory / '.dart_tool' / 'asg_pub_cache'
    allowed_links = {overlay / name: pub_cache / name
                     for name in ('hosted', 'hosted-hashes', 'git')}
    plugin_directories = {directory / platform / 'flutter' / 'ephemeral' / '.plugin_symlinks'
                          for platform in ('linux', 'windows')}
    count = 0

    def allowed_link(candidate):
        target = candidate.resolve(strict=True)
        if candidate in allowed_links:
            return target == allowed_links[candidate].resolve(strict=True)
        # Flutter's offline resolve regenerates these links for desktop plugins.
        # Only existing package directories in the trusted, read-only cache qualify.
        return (candidate.parent in plugin_directories and target.is_dir()
                and any(target.is_relative_to(pub_cache / name)
                        and target != pub_cache / name for name in ('hosted', 'git')))

    def visit(folder, depth):
        nonlocal count
        if depth > 24:
            raise ValueError('Snapshot exceeds directory depth limit')
        with os.scandir(folder) as entries:
            for entry in entries:
                count += 1
                if count > 8192:
                    raise ValueError('Snapshot exceeds entry limit')
                info = entry.stat(follow_symlinks=False)
                candidate = Path(entry.path)
                if stat.S_ISDIR(info.st_mode):
                    visit(candidate, depth + 1)
                elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                    continue
                elif stat.S_ISLNK(info.st_mode) and allowed_link(candidate):
                    continue
                else:
                    raise ValueError('Linked or unsupported snapshot entry')

    visit(directory, 0)


@contextmanager
def offline_snapshot_slot(directory):
    """Lock the snapshot inode across offline operations and SDK selections."""
    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError('An offline operation already owns this snapshot') from None
        yield
    finally:
        os.close(descriptor)

def offline_snapshot_root(directory):
    # The app passes the Flutter project inside a prepared source snapshot.
    source = directory.parent
    if (directory.name.lower() == 'asg'
            and re.fullmatch(r'source-[a-f0-9]{40}', source.name.lower())
            and re.fullmatch(r'asg-self-candidate-[a-z0-9_]{8}', source.parent.name.lower())):
        return source
    return directory


def directories_overlap(first, second):
    # Filesystem identity also catches case aliases on macOS.
    return (any(first.samefile(ancestor) for ancestor in (second, *second.parents))
            or any(second.samefile(ancestor) for ancestor in first.parents))


def offline_sdk_file(path, snapshot_root):
    # Validate the actual startup input before the helper creates any output.
    resolved = path.resolve(strict=True)
    if any(snapshot_root.samefile(parent) for parent in resolved.parents):
        raise ValueError('SDK startup file overlaps snapshot')
    metadata = resolved.stat()
    if not stat.S_ISREG(metadata.st_mode):
        raise ValueError('Offline snapshot checks require regular SDK startup files')
    if metadata.st_nlink != 1:
        raise ValueError('Offline snapshot checks refuse hard-linked SDK startup files')
    return resolved


def confined_operation(directory, sdk, operation, timeout, parent_pid, test_file=None, test_name=None, *, offline=False, launch_observer=None):
    if launch_observer is not None and (offline or test_file is not None or test_name is not None):
        raise ValueError('Launch observation requires ordinary confined verification')
    if offline:
        if operation not in ('resolve', 'analyze', 'build'):
            raise ValueError('Only offline snapshot checks are allowed')
        if not directory.is_absolute() or directory.resolve(strict=True) != directory:
            raise ValueError('Expected a canonical snapshot directory')
        if any(part.lower().endswith('.app') for part in directory.parts):
            raise ValueError('Choose a snapshot outside application bundles.')
    arguments = OPERATIONS[operation]
    if test_file is not None or test_name is not None:
        if operation != 'test':
            raise ValueError('Named targets require the confined test operation')
        arguments = named_test_arguments(directory, test_file, test_name)
    if platform.system() != 'Darwin' or not Path('/usr/bin/sandbox-exec').is_file():
        raise RuntimeError('Confined candidate verification requires macOS sandbox-exec')
    sdk = Path(sdk).resolve(strict=True)
    pub_cache = Path(os.environ.get('PUB_CACHE', str(Path.home() / '.pub-cache'))).resolve(strict=True)
    # Refuse cache/tool roots overlapping the candidate or private home itself.
    home = Path.home().resolve()
    if pub_cache == home or sdk == home or directory == home or directory in sdk.parents or directory in pub_cache.parents:
        raise ValueError('Unsafe candidate tool/cache roots')
    if offline:
        snapshot_root = offline_snapshot_root(directory)
        if any(directories_overlap(snapshot_root, root) for root in (sdk, pub_cache)):
            raise ValueError('Snapshot overlaps tool or cache roots')
    offline_build = offline and operation == 'build'
    build_directory = directory / 'build'
    dart = sdk / 'bin/cache/dart-sdk/bin/dart'
    snapshot = sdk / 'bin/cache/flutter_tools.snapshot'
    packages = sdk / 'packages/flutter_tools/.dart_tool/package_config.json'
    cache_lock = sdk / 'bin/cache/lockfile'
    if offline:
        dart, snapshot, packages, cache_lock = (
            offline_sdk_file(path, snapshot_root)
            for path in (dart, snapshot, packages, cache_lock)
        )
    elif not all(p.is_file() for p in (dart, snapshot, packages)):
        raise ValueError('Confined verification requires initialized cached Flutter tools')
    slot = offline_snapshot_slot(directory) if offline else nullcontext()
    with slot, tempfile.TemporaryDirectory(prefix='asg-confined-') as temp:
        if offline:
            validate_offline_snapshot(directory, pub_cache)
        preserved_outputs = ()
        if offline and build_directory.is_dir():
            preserved_outputs = tuple(path for path in build_directory.iterdir()
                                      if path.name == 'web' or path.name.startswith('asg-web-'))
        if offline_build:
            build_directory.mkdir(exist_ok=True)
            web_output = Path(tempfile.mkdtemp(prefix='asg-web-', dir=build_directory))
            arguments = [*arguments, '--output=' + web_output.relative_to(directory).as_posix()]
        temporary = Path(temp).resolve()
        (temporary / 'home').mkdir()
        profile = temporary / 'candidate.sb'
        profile.write_text(candidate_profile(directory, sdk, pub_cache, temporary, offline=offline,
                                             preserved_outputs=preserved_outputs))
        # Package content stays read-only. Pub's active_roots bookkeeping lives
        # in a candidate-local overlay that remains valid across the four steps.
        cache = directory / '.dart_tool' / 'asg_pub_cache'
        for folder in (directory / '.dart_tool', cache):
            if folder.is_symlink():
                raise ValueError('Linked candidate cache refused')
            folder.mkdir(exist_ok=True)
            if folder.resolve() != folder:
                raise ValueError('Candidate cache path changed')
        for name in ('hosted', 'hosted-hashes', 'git'):
            source = pub_cache / name
            target = cache / name
            if source.exists():
                if not target.exists() and not target.is_symlink():
                    target.symlink_to(source, target_is_directory=True)
                if not target.is_symlink() or target.resolve() != source.resolve():
                    raise ValueError('Unexpected candidate package overlay')
        environment = {
            'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
            'HOME': str(temporary / 'home'), 'TMPDIR': str(temporary) + '/',
            'PUB_CACHE': str(cache), 'FLUTTER_ROOT': str(sdk),
            'FLUTTER_SUPPRESS_ANALYTICS': 'true', 'DART_SUPPRESS_ANALYTICS': 'true',
            'CI': 'true', 'LANG': 'en_US.UTF-8', 'FLUTTER_ALREADY_LOCKED': 'true',
            'FLUTTER_STORAGE_BASE_URL': 'http://127.0.0.1:1',
        }
        # Trusted supervisor owns the existing SDK cache lock; sandboxed tools
        # inherit no writable SDK descriptor and cannot update the SDK/cache.
        lock = cache_lock.open('r+b')
        deadline = time.monotonic() + timeout
        try:
            while True:
                try:
                    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError('Flutter SDK cache lock deadline exceeded')
                    time.sleep(0.05)
            result = run('/usr/bin/sandbox-exec', [
            '-f', str(profile), str(dart), '--packages=' + str(packages),
            str(snapshot), '--no-version-check', *arguments,
        ], str(directory), max(1, deadline - time.monotonic()), parent_pid, environment,
            **({'launch_observer': launch_observer} if launch_observer is not None else {}))
            if offline_build and result['exitCode'] == 0 and not result.get('outputIncomplete'):
                validate_offline_snapshot(directory, pub_cache)
                for name in ('index.html', 'main.dart.js'):
                    artifact = web_output / name
                    if (not artifact.is_file() or artifact.resolve() != artifact
                            or artifact.stat().st_size == 0):
                        raise ValueError('Expected newly generated web artifacts')
                result['artifactPath'] = web_output.relative_to(directory).as_posix()
            return named_test_result(result, test_file, test_name) if test_file is not None else result
        finally:
            lock.close()



class CompletionReceipt:
    """Opt-in evidence for a trusted caller; never grants replay or cleanup authority."""
    def __init__(self, directory, project, sdk, operation):
        self.fd = None
        directory = Path(directory)
        if (operation not in OPERATIONS or not directory.is_absolute() or
                directory.resolve(strict=True) != directory or not directory.is_dir()):
            raise ValueError('Invalid completion receipt directory')
        roots = (Path(project).resolve(strict=True), Path(sdk).resolve(strict=True),
                 Path(os.environ.get('PUB_CACHE', str(Path.home() / '.pub-cache'))).resolve())
        def overlaps(root):
            if root.exists():
                return directories_overlap(directory, root)
            # Optional caches may be absent. Compare existing ancestors without
            # provisioning a cache or dropping inode/case-alias checks.
            return any(directory.samefile(parent) for parent in root.parents if parent.exists())
        if directory == Path.home().resolve() or any(overlaps(root) for root in roots):
            raise ValueError('Completion receipts overlap execution roots')
        self.fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            metadata = os.fstat(self.fd)
            if metadata.st_uid != os.getuid() or stat.S_IMODE(metadata.st_mode) & 0o077:
                raise ValueError('Completion receipt directory must be private')
            self.context = self._context()
            self.operation = operation
            # Validate the larger launch envelope before even publishing intent.
            # An intent that fits alone is not sufficient for this observation.
            self._encode(self._launch_observation(), RECEIPT_METADATA_LIMIT_BYTES)
            self._publish(operation + '.intent.json', {
                'version': 1, 'context': self.context, 'operation': operation},
                limit=RECEIPT_METADATA_LIMIT_BYTES)
        except BaseException:
            self.close()
            raise

    def _context(self):
        descriptor = os.open('context.json', os.O_RDONLY | os.O_NOFOLLOW, dir_fd=self.fd)
        with os.fdopen(descriptor, 'rb') as stream:
            metadata = os.fstat(stream.fileno())
            if not stat.S_ISREG(metadata.st_mode) or metadata.st_size > RECEIPT_METADATA_LIMIT_BYTES:
                raise ValueError('Invalid completion receipt context')
            raw = stream.read(RECEIPT_METADATA_LIMIT_BYTES + 1)
        if len(raw) > RECEIPT_METADATA_LIMIT_BYTES:
            raise ValueError('Oversized completion receipt context')
        def unique_members(pairs):
            value = {}
            for key, item in pairs:
                if key in value:
                    raise ValueError('Duplicate completion receipt context member')
                value[key] = item
            return value
        value = json.loads(raw, object_pairs_hook=unique_members)
        if (not isinstance(value, dict) or set(value) != {
                'version', 'dispatchId', 'sourceFingerprint', 'approvalFingerprint', 'executionFingerprint', 'hostSessionId'} or
                type(value['version']) is not int or value['version'] != 1 or
                not isinstance(value['dispatchId'], str) or
                not re.fullmatch(r'[a-zA-Z0-9_-]{1,128}:[1-9][0-9]*', value['dispatchId']) or
                not isinstance(value['hostSessionId'], str) or
                not re.fullmatch(r'[a-zA-Z0-9_-]{1,128}', value['hostSessionId']) or
                any(not isinstance(value[key], str) or not re.fullmatch('[a-f0-9]{64}', value[key])
                    for key in ('sourceFingerprint', 'approvalFingerprint', 'executionFingerprint'))):
            raise ValueError('Invalid completion receipt context')
        return value

    @staticmethod
    def _encode(value, limit):
        encoded = json.dumps(value, ensure_ascii=True, separators=(',', ':')).encode('ascii')
        if len(encoded) > limit:
            raise ValueError('Oversized completion receipt')
        return encoded

    def _launch_observation(self):
        return {'version': 1, 'context': self.context, 'operation': self.operation,
                'observation': 'commandRootCreated'}

    def observe_launch(self):
        if self.fd is None:
            raise ValueError('Closed completion receipt')
        if self._context() != self.context:
            raise ValueError('Completion receipt context changed')
        self._publish(self.operation + '.launch.json', self._launch_observation(),
                      limit=RECEIPT_METADATA_LIMIT_BYTES)

    def _publish(self, name, value, *, limit=512 * 1024):
        # Atomic, exclusive publication via a file descriptor anchored to the
        # private directory. An existing intent, launch or result is never replaced.
        temporary = '.' + name + '-' + os.urandom(16).hex()
        encoded = self._encode(value, limit)
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                             0o600, dir_fd=self.fd)
        try:
            with os.fdopen(descriptor, 'wb') as stream:
                stream.write(encoded)
                stream.flush()
                os.fsync(stream.fileno())
            os.link(temporary, name, src_dir_fd=self.fd, dst_dir_fd=self.fd, follow_symlinks=False)
            os.fsync(self.fd)
        finally:
            os.unlink(temporary, dir_fd=self.fd)

    def publish(self, result):
        if self.fd is None:
            raise ValueError('Closed completion receipt')
        if self._context() != self.context:
            raise ValueError('Completion receipt context changed')
        if (not isinstance(result, dict) or set(result) - {'outputIncomplete'} != {
                'exitCode', 'output', 'timedOut', 'outputLimitExceeded', 'cancelled'} or
                ('outputIncomplete' in result and type(result['outputIncomplete']) is not bool) or
                type(result['exitCode']) is not int or not isinstance(result['output'], str) or
                len(result['output']) > OUTPUT_LIMIT_BYTES or
                any(type(result[key]) is not bool for key in ('timedOut', 'outputLimitExceeded', 'cancelled'))):
            raise ValueError('Invalid completion receipt result')
        self._publish(self.operation + '.result.json', {
            'version': 1, 'context': self.context, 'operation': self.operation,
            'result': result, 'cleanup': 'unknown'})

    def close(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--operation', choices=OPERATIONS, required=True)
    parser.add_argument('--sdk', required=True)
    parser.add_argument('--confined', action='store_true')
    parser.add_argument('--offline-snapshot-check', action='store_true')
    parser.add_argument('--directory', required=True)
    parser.add_argument('--completion-receipts')
    parser.add_argument('--owner-pid', type=int)
    parser.add_argument('--test-file')
    parser.add_argument('--test-name')
    parser.add_argument('--timeout', type=int, choices=[COMMAND_TIMEOUT_SECONDS], default=COMMAND_TIMEOUT_SECONDS)
    parser.add_argument('--output-limit', type=int, choices=[OUTPUT_LIMIT_BYTES], default=OUTPUT_LIMIT_BYTES)
    args = parser.parse_args()
    targeted = args.test_file is not None or args.test_name is not None
    if targeted and (not args.confined or args.operation != 'test' or
                     args.test_file is None or args.test_name is None):
        parser.error('Named targets require --confined --operation test and both selectors')
    if args.completion_receipts and (not args.confined or targeted or args.offline_snapshot_check):
        parser.error('Completion receipts require ordinary confined candidate verification')
    if args.completion_receipts and args.owner_pid is None:
        parser.error('Completion receipts require an explicit caller process')
    parent_pid = args.owner_pid if args.owner_pid is not None else os.getppid()
    if args.owner_pid is not None and (parent_pid <= 1 or os.getppid() != parent_pid):
        raise InterruptedError('Generation caller is no longer the current parent')
    directory = Path(args.directory)
    if not directory.is_absolute() or directory.resolve() != directory or not directory.is_dir():
        raise ValueError('Expected a canonical generated project directory')
    if args.offline_snapshot_check and (
            not args.confined or args.operation not in ('resolve', 'analyze', 'build')):
        parser.error('Snapshot operations require confined resolve, analysis or web build')
    executable = Path(args.sdk) / 'bin/flutter'
    selectors = {'test_file': args.test_file, 'test_name': args.test_name} if targeted else {}
    if args.offline_snapshot_check:
        def stop_setup(_signal, _frame):
            raise InterruptedError('Snapshot check stopped')
        signal.signal(signal.SIGTERM, stop_setup)
        selectors['offline'] = True
    receipt = (CompletionReceipt(args.completion_receipts, directory, args.sdk, args.operation)
               if args.completion_receipts else None)
    try:
        if receipt is not None:
            selectors['launch_observer'] = receipt.observe_launch
        result = (confined_operation(directory, args.sdk, args.operation, args.timeout, parent_pid,
                                     **selectors)
                  if args.confined else run(str(executable), ['--no-version-check', *OPERATIONS[args.operation]], str(directory), args.timeout, parent_pid))
        if receipt is not None:
            receipt.publish(result)
        print(json.dumps(result))
    finally:
        if receipt is not None:
            receipt.close()

if __name__ == '__main__':
    main()
