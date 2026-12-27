# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha

"""Explicit artifact download with private numeric telemetry and owned resume."""
import argparse
import fnmatch
import json
import os
import re
import stat
from pathlib import Path, PurePosixPath
import threading
import time

ALLOW = ['*.json', '*.safetensors', '*.txt', '*.model', '*.jinja', 'README.md', 'LICENSE*']
IGNORE = ['*.py', '*.bin', '*.pt', '*.pth']
REQUIRED_METADATA = {'config.json', 'tokenizer.json', 'tokenizer_config.json'}
WEIGHT_INDEX = 'model.safetensors.index.json'
MIN_WEIGHT_BYTES = 512
CHECKPOINT_METADATA = REQUIRED_METADATA | {WEIGHT_INDEX}
MARKER = '.asg-download.json'
COMMIT = re.compile(r'[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?')


class InvalidCheckpointMetadata(ValueError):
    """A checkpoint listing was refused before touching the destination."""


class MissingResumeFolder(ValueError):
    """Resume found no destination, distinct from an existing unowned folder."""


def allowed(name):
    # The hub interprets allow_patterns as globs, even for individual files.
    if not isinstance(name, str) or not name or any(c in name for c in '*?[\x00'):
        return False
    path = PurePosixPath(name)
    if path.as_posix() != name or not path.parts:
        return False
    # Protect local state on case-insensitive volumes too.
    if path.parts[0].casefold() in (MARKER, '.cache'):
        return False
    return (not path.is_absolute() and '..' not in path.parts and '\\' not in name
            and any(fnmatch.fnmatch(name, p) for p in ALLOW)
            and not any(fnmatch.fnmatch(name, p) for p in IGNORE))


def _unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError('Duplicate partial download marker field')
    return fields


def _raise_scan_error(error):
    # os.walk skips unreadable directories by default, hiding unchecked files.
    raise error


def _single_link_file(path):
    # The Hub can overwrite existing files in place, including cached state.
    # A hard link would also change another path, even outside the destination.
    metadata = path.lstat()
    if not stat.S_ISREG(metadata.st_mode) or metadata.st_nlink != 1:
        raise ValueError('Download files must be regular files with one link')
    return metadata


def prepare_destination(destination, repository, revision, resume):
    identity = {'version': 1, 'repository': repository, 'revision': revision}
    if destination.is_symlink():
        raise ValueError('Linked destinations cannot be resumed')
    if destination.exists():
        if not resume:
            raise RuntimeError('Destination exists; refusing to overwrite files. Use Resume for an ASG partial download.')
        marker = destination / MARKER
        try:
            marker_info = _single_link_file(marker)
        except (FileNotFoundError, NotADirectoryError):
            raise ValueError('No matching ASG partial download') from None
        if marker_info.st_size > 4096:
            raise ValueError('No matching ASG partial download')
        saved = json.loads(marker.read_text(), object_pairs_hook=_unique_fields)
        # JSON true and 1.0 compare equal to 1 in Python.
        if not isinstance(saved, dict) or type(saved.get('version')) is not int:
            raise ValueError('Invalid partial download marker version')
        if saved != identity:
            raise ValueError('Partial download belongs to another repository or revision')
        for root, folders, files in os.walk(
                destination, onerror=_raise_scan_error, followlinks=False):
            directory = Path(root)
            if any(not stat.S_ISDIR((directory / name).lstat().st_mode) for name in folders):
                raise ValueError('Linked partial download directories are not supported')
            for name in files:
                _single_link_file(directory / name)
    else:
        if resume:
            raise MissingResumeFolder('No partial download to resume')
        destination.mkdir()
        (destination / MARKER).write_text(json.dumps(identity))


def _verify_artifact(destination, name, size):
    # Inspect each component again after the transfer, without resolving links.
    path = destination
    parts = PurePosixPath(name).parts
    for part in parts:
        if not stat.S_ISDIR(path.lstat().st_mode):
            raise ValueError('Invalid downloaded artifact directory')
        path = path / part
    if _single_link_file(path).st_size != size:
        raise ValueError('Downloaded artifact size mismatch')


def _has_conflicting_paths(files):
    # Compare selected files without changing the paths sent to the Hub.
    paths = {PurePosixPath(name.lower()) for name in files}
    if len(paths) != len(files):
        return True
    # A selected file cannot also be a directory. Check only actual ancestors.
    return any(parent in paths for path in paths for parent in path.parents)


def _has_checkpoint_layout(files, invalid_prefixes):
    # Native discovery scans the root and three visible directory levels.
    # A listed shard can live deeper than its index. Only the final local
    # scan can verify the actual mapping, contents and architecture.
    for name, size in files.items():
        if not name.endswith('.safetensors') or size < MIN_WEIGHT_BYTES:
            continue
        prefix = ''
        for part in name.split('/', 3):
            index = files.get(prefix + WEIGHT_INDEX)
            # Match NativeRuntimeHost.scan without excluding valid siblings.
            # An oversized index cannot authorize standalone fallback.
            if (index is not None and 0 < index <= 8 * 1024 * 1024) or (
                    index is None and name == prefix + 'model.safetensors'):
                if (prefix not in invalid_prefixes
                        and files.get(prefix + 'config.json', 0) <= 1024 * 1024
                        and all(files.get(prefix + key, 0) > 0 for key in REQUIRED_METADATA)):
                    return True
            if part.startswith('.'):
                break
            prefix += part + '/'
    return False


def transfer(repository, revision, destination, resume, hub, emit=print, interval=0.5):
    # Resolve a branch once and pin the whole transfer to that immutable revision.
    info = hub.HfApi().model_info(repository, revision=revision, files_metadata=True)
    resolved = getattr(info, 'sha', None)
    if not isinstance(resolved, str) or not COMMIT.fullmatch(resolved):
        raise ValueError('Model revision did not resolve to a commit')
    if COMMIT.fullmatch(revision) and revision.lower() != resolved.lower():
        raise ValueError('Resolved model revision differs from the requested commit')
    pinned = resolved.lower()
    files = {}
    invalid_prefixes = set()
    for artifact in info.siblings:
        name = artifact.rfilename
        if not allowed(name):
            if isinstance(name, str) and name.endswith('.safetensors'):
                raise InvalidCheckpointMetadata('Unsupported model weight path')
            continue
        size = getattr(artifact, 'size', None)
        if name in files or type(size) is not int or size <= 0:
            if name.endswith('.safetensors'):
                raise InvalidCheckpointMetadata('Invalid or duplicate model weight metadata')
            if name in CHECKPOINT_METADATA:
                raise InvalidCheckpointMetadata('Invalid or duplicate checkpoint metadata')
            # Nested metadata can be auxiliary to a valid model elsewhere.
            # Preserve filtering, but never let a dropped index or duplicate
            # qualify its own folder, regardless of listing order.
            folder, separator, basename = name.rpartition('/')
            if basename in CHECKPOINT_METADATA:
                invalid_prefixes.add(folder + separator)
        if type(size) is not int or size < 0:
            continue
        # MLX sees every model*.safetensors in its own folder, including
        # unindexed extras. A small file only rules out that candidate.
        if name.endswith('.safetensors') and size < MIN_WEIGHT_BYTES:
            folder, separator, basename = name.rpartition('/')
            if basename.startswith('model'):
                invalid_prefixes.add(folder + separator)
        files[name] = size
    if _has_conflicting_paths(files):
        raise InvalidCheckpointMetadata('Conflicting model file paths')
    if not _has_checkpoint_layout(files, invalid_prefixes):
        raise InvalidCheckpointMetadata('Incomplete checkpoint layout')
    prepare_destination(destination, repository, pinned, resume)
    total = sum(files.values())
    stop = threading.Event()
    from tqdm.auto import tqdm
    lock = threading.Lock()
    # Count completed local artifacts plus Hub reconstruction callbacks, never
    # .incomplete file lengths: Xet can preallocate those before bytes arrive.
    baseline = sum(size for name, size in files.items()
                   if (destination / name).is_file()
                   and (destination / name).stat().st_size == size)
    counters = {'logical': baseline, 'network': 0}
    last_network, last_time = 0, time.monotonic()

    class Progress(tqdm):
        def __init__(self, *args, **kwargs):
            self.kind = ('logical' if str(kwargs.get('desc', '')).startswith('Reconstructing')
                         else 'network' if kwargs.get('desc') == 'Downloading bytes' else None)
            super().__init__(*args, **kwargs)

        def update(self, n=1):
            if self.kind and n is not None:
                with lock:
                    # Hub rolls reconstruction back when a server ignores Range.
                    if self.kind == 'logical':
                        counters['logical'] = max(baseline, counters['logical'] + int(n))
                    else:
                        counters['network'] += max(0, int(n))
            return super().update(n)

    def report(final=False):
        nonlocal last_network, last_time
        now = time.monotonic()
        with lock:
            current = min(total, counters['logical'])
            network = counters['network']
        speed = max(0, network - last_network) / max(0.001, now - last_time)
        emit(json.dumps({'v': 1, 'event': 'progress', 'bytes': total if final else current,
                         'total': total, 'speed': 0 if final else round(speed, 1)}, separators=(',', ':')), flush=True)
        last_network, last_time = network, now

    def monitor():
        while not stop.wait(interval):
            try:
                report()
            except OSError:
                pass  # transient file rename; next observation retries
    report()
    worker = threading.Thread(target=monitor, daemon=True)
    worker.start()
    try:
        hub.snapshot_download(repo_id=repository, revision=pinned,
                              local_dir=str(destination), allow_patterns=list(files),
                              ignore_patterns=IGNORE, max_workers=4, tqdm_class=Progress)
        for name, size in files.items():
            _verify_artifact(destination, name, size)
    finally:
        stop.set()
        worker.join(timeout=2)
    report(final=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--repository', required=True)
    parser.add_argument('--revision', required=True)
    parser.add_argument('--destination', required=True)
    parser.add_argument('--resume', action='store_true')
    args = parser.parse_args()
    try:
        import huggingface_hub as hub
    except ImportError:
        print('{"v":1,"event":"missing_dependency"}', flush=True)
        raise
    try:
        transfer(args.repository, args.revision, Path(args.destination), args.resume, hub)
    except MissingResumeFolder:
        print('{"v":1,"event":"missing_resume_folder"}', flush=True)
        raise SystemExit(2) from None
    except InvalidCheckpointMetadata:
        print('{"v":1,"event":"invalid_checkpoint_metadata"}', flush=True)
        raise SystemExit(2) from None


if __name__ == '__main__':
    main()
