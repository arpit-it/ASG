# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha

import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import flutter_test_shard as shard


class FileShardTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="asg-ci-shard-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.tests = self.root / "asg" / "test"
        self.tests.mkdir(parents=True)

    def add(self, name):
        path = self.tests / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("void main() {}\n")
        return path

    def test_partitions_are_stable_complete_and_disjoint_for_odd_inventory(self):
        for name in ["z_test.dart", "nested/b_test.dart", "a_test.dart", "space name_test.dart", "nested/c_test.dart"]:
            self.add(name)
        self.add("unrelated.dart")
        zero = shard.select_test_files(self.root, 2, 0)
        one = shard.select_test_files(self.root, 2, 1)
        all_files = shard.select_test_files(self.root, 1, 0)
        self.assertEqual(all_files, sorted([
            "test/z_test.dart", "test/nested/b_test.dart", "test/a_test.dart",
            "test/space name_test.dart", "test/nested/c_test.dart",
        ]))
        self.assertEqual(sorted(zero + one), all_files)
        self.assertFalse(set(zero) & set(one))
        self.assertEqual([len(zero), len(one)], [3, 2])
        self.assertEqual(zero, shard.select_test_files(self.root, 2, 0))
        self.assertEqual((self.tests / "unrelated.dart").read_text(), "void main() {}\n")

    def test_invalid_counts_and_indices_fail_before_execution(self):
        self.add("a_test.dart")
        for total, index in [(0, 0), (-1, 0), (2, -1), (2, 2), (True, 0), (2, False)]:
            with self.subTest(total=total, index=index), self.assertRaises(ValueError):
                shard.select_test_files(self.root, total, index)

    def test_empty_inventory_and_empty_shards_are_refused(self):
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)
        self.add("a_test.dart")
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 1)

    def test_missing_test_directory_is_refused(self):
        self.tests.rmdir()
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)

    def test_linked_file_is_refused(self):
        target = self.root / "outside_test.dart"
        target.write_text("void main() {}")
        (self.tests / "link_test.dart").symlink_to(target)
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)

    def test_linked_directory_and_linked_test_root_are_refused(self):
        target = self.root / "outside"
        target.mkdir()
        (target / "a_test.dart").write_text("void main() {}")
        link = self.tests / "linked"
        link.symlink_to(target, target_is_directory=True)
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)
        link.unlink()
        self.tests.rmdir()
        self.tests.symlink_to(target, target_is_directory=True)
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)

    def test_control_character_path_is_refused(self):
        self.add("bad\nname_test.dart")
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)

    def test_flutter_query_path_is_refused(self):
        self.add("a_test.dart")
        self.add("a_test.dart?name=selected_test.dart")
        with self.assertRaises(ValueError):
            shard.select_test_files(self.root, 2, 0)

    def test_listing_never_constructs_a_process(self):
        self.add("a_test.dart")
        with mock.patch.object(shard.subprocess, "run") as run, contextlib.redirect_stdout(io.StringIO()) as output:
            result = shard.main(["--total-shards=1", "--shard-index=0", "--list"], repo_root=self.root)
        self.assertEqual(result, 0)
        self.assertEqual(json.loads(output.getvalue()), ["test/a_test.dart"])
        run.assert_not_called()

    def test_fixed_argument_vector_and_failure_status_are_preserved(self):
        self.add("space;name_test.dart")
        with mock.patch.object(shard.subprocess, "run", return_value=mock.Mock(returncode=7)) as run, contextlib.redirect_stderr(io.StringIO()):
            result = shard.main(["--total-shards=1", "--shard-index=0", "--machine"], repo_root=self.root)
        self.assertEqual(result, 7)
        run.assert_called_once_with(["flutter", "test", "--no-pub", "--machine", "test/space;name_test.dart"], cwd=self.root / "asg", check=False)

    def test_selection_failure_never_falls_back_to_full_suite(self):
        with mock.patch.object(shard.subprocess, "run") as run, contextlib.redirect_stderr(io.StringIO()):
            result = shard.main(["--total-shards=2", "--shard-index=0"], repo_root=self.root)
        self.assertEqual(result, 2)
        run.assert_not_called()

    def test_missing_flutter_is_a_failure(self):
        self.add("a_test.dart")
        with mock.patch.object(shard.subprocess, "run", side_effect=FileNotFoundError("fixture")), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(shard.main(["--total-shards=1", "--shard-index=0"], repo_root=self.root), 2)


if __name__ == "__main__":
    unittest.main()
