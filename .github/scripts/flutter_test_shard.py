# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Run one disjoint file partition of the complete Flutter test directory."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def select_test_files(repo_root: Path, total: int, index: int) -> list[str]:
    if (
        type(total) is not int
        or type(index) is not int
        or total < 1
        or not 0 <= index < total
    ):
        raise ValueError("Invalid shard index or count.")
    app = repo_root.resolve() / "asg"
    tests = app / "test"
    if app.is_symlink() or tests.is_symlink() or not tests.is_dir():
        raise ValueError("Expected a regular Flutter test directory.")
    paths = []

    def refuse_walk_error(error):
        raise error

    for directory, directories, files in os.walk(
        tests, followlinks=False, onerror=refuse_walk_error
    ):
        if any((Path(directory) / name).is_symlink() for name in directories):
            raise ValueError("Linked test directories are refused.")
        for name in files:
            if not name.endswith("_test.dart"):
                continue
            path = Path(directory) / name
            if path.is_symlink() or not path.is_file():
                raise ValueError("Expected regular Dart test files.")
            relative = path.relative_to(app).as_posix()
            if "?" in relative:
                raise ValueError("Flutter test-filter query syntax in paths is refused.")
            if any(ord(char) < 32 or ord(char) == 127 for char in relative):
                raise ValueError("Control characters in test paths are refused.")
            paths.append(relative)
    paths.sort()
    if not paths or len(paths) != len(set(paths)):
        raise ValueError("Missing or duplicate test inventory.")
    selected = paths[index::total]
    if not selected:
        raise ValueError("Empty shards are refused; no unfiltered test fallback.")
    return selected


def main(argv=None, *, repo_root: Path | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--total-shards", type=int, required=True)
    parser.add_argument("--shard-index", type=int, required=True)
    parser.add_argument("--machine", action="store_true")
    parser.add_argument(
        "--list", action="store_true",
        help="Print the assigned file inventory without running tests.",
    )
    args = parser.parse_args(argv)
    root = (repo_root or Path(__file__).resolve().parents[2]).resolve()
    try:
        selected = select_test_files(root, args.total_shards, args.shard_index)
    except (OSError, ValueError) as error:
        print(f"Flutter shard selection failed: {error}", file=sys.stderr)
        return 2
    if args.list:
        print(json.dumps(selected, ensure_ascii=True))
        return 0
    fingerprint = hashlib.sha256(
        json.dumps(selected, separators=(",", ":")).encode()
    ).hexdigest()
    print(
        f"Flutter file shard {args.shard_index}/{args.total_shards}: "
        f"{len(selected)} files; SHA256 {fingerprint}",
        file=sys.stderr, flush=True,
    )
    command = ["flutter", "test", "--no-pub"]
    if args.machine:
        command.append("--machine")
    command.extend(selected)
    try:
        return subprocess.run(command, cwd=root / "asg", check=False).returncode
    except OSError as error:
        print(f"Flutter shard execution failed: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
