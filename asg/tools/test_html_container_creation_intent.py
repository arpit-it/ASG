# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import html_container_ownership as ownership


class IntentTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='asg-create-intent-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.intent = ownership.creation_intent('unix:///local.sock', 'b' * 32)

    def test_intent_roundtrip_is_plan_only_and_never_substitutes_for_owner(self):
        ownership.publish_intent(self.root, self.intent)
        self.assertEqual(ownership.read_intent(self.root), self.intent)
        self.assertEqual((self.root / ownership.INTENT_NAME).stat().st_mode & 0o777, 0o600)
        for field in ['containerId', 'started', 'cleanup', 'outcome']:
            self.assertNotIn(field, self.intent)
        with self.assertRaises(FileNotFoundError):
            ownership.read(self.root)

    def test_intent_is_exclusive_and_legacy_ownership_format_stays_readable(self):
        value = ownership.identity('unix:///local.sock', 'a' * 64, 'b' * 32)
        ownership.publish(self.root, value)
        self.assertEqual(ownership.read(self.root), value)
        ownership.publish_intent(self.root, self.intent)
        before = (self.root / ownership.INTENT_NAME).read_bytes()
        with self.assertRaises(FileExistsError):
            ownership.publish_intent(self.root, self.intent)
        self.assertEqual((self.root / ownership.INTENT_NAME).read_bytes(), before)
        self.assertEqual(ownership.read(self.root), value)

    def test_schema_does_not_accept_ownership_outcome_unknown_fields_or_wrong_types(self):
        owner = ownership.identity('unix:///local.sock', 'a' * 64, 'b' * 32)
        values = [owner, {**self.intent, 'containerId': 'a' * 64},
                  {**self.intent, 'cleanup': 'done'}, {**self.intent, 'version': True},
                  {**self.intent, 'nonce': []}, {**self.intent, 'kind': 'complete'},
                  {**self.intent, 'daemon': 'ssh://other'},
                  {**self.intent, 'policySha256': 'c' * 64}, {}]
        for value in values:
            with self.subTest(value=value), self.assertRaises(ValueError):
                ownership.publish_intent(self.root, value)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_reader_refuses_duplicate_oversized_or_wrong_role_content(self):
        target = self.root / ownership.INTENT_NAME
        owner = ownership.identity('unix:///local.sock', 'a' * 64, 'b' * 32)
        for raw in [b'x' * (ownership.LIMIT + 1),
                    ('{"version":1,' + json.dumps(self.intent)[1:]).encode(),
                    json.dumps(owner).encode()]:
            target.write_bytes(raw)
            target.chmod(0o600)
            with self.assertRaises(ValueError):
                ownership.read_intent(self.root)

    def test_linked_intent_target_never_overwrites_or_follows(self):
        target = self.root / 'retained'
        target.write_text('retained bytes')
        target.chmod(0o600)
        (self.root / ownership.INTENT_NAME).symlink_to(target)
        with self.assertRaises(FileExistsError):
            ownership.publish_intent(self.root, self.intent)
        with self.assertRaises(OSError):
            ownership.read_intent(self.root)
        self.assertEqual(target.read_text(), 'retained bytes')

    def test_current_fixed_policy_change_invalidates_stored_intent(self):
        ownership.publish_intent(self.root, self.intent)
        with patch.object(ownership.probe, 'SCRIPT', 'changed fixed script'):
            with self.assertRaises(ValueError):
                ownership.read_intent(self.root)


if __name__ == '__main__':
    unittest.main()
