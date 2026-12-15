# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure bounded binary decoding: no files, subprocesses or Git commands."""
import hashlib
import itertools
import struct
import unittest
import imported_index as index


def entry(name=b'file.dart', stage=0, high=0, mode=0o100644, oid=b'a'*20):
    value = struct.pack('!10I', 0, 0, 0, 0, 0, 0, mode, 0, 0, 1)
    value += oid + struct.pack('!H', high | (stage << 12) | len(name)) + name + b'\0'
    return value + b'\0' * (-len(value) % 8)


def encoded(entries, extra=b'', version=2, count=None):
    body = b'DIRC' + struct.pack('!II', version, len(entries) if count is None else count) + b''.join(entries) + extra
    return body + hashlib.sha1(body).digest()


class StageReportingTests(unittest.TestCase):
    def refusal(self, raw, status, reason):
        with self.assertRaises(index.Refusal) as caught:
            index.decode(raw)
        self.assertEqual((caught.exception.status, caught.exception.reason), (status, reason))

    def test_all_nonempty_stage_subsets_refuse_without_returning_entries(self):
        for size in (1, 2, 3):
            for stages in itertools.combinations((1, 2, 3), size):
                with self.subTest(stages=stages):
                    self.refusal(encoded([entry(stage=s) for s in stages]), 'unsupported', 'unmerged')
        self.refusal(encoded([entry(b'a.dart'), entry(b'b.dart', 2), entry(b'c.dart')]), 'unsupported', 'unmerged')

    def test_stage_zero_and_empty_index_keep_existing_observation(self):
        entries, caches = index.decode(encoded([entry()]))
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]['path'], 'file.dart')
        self.assertEqual(caches, [])
        self.assertEqual(index.decode(encoded([])), ([], []))

    def test_invalid_duplicates_mixed_zero_order_and_case_alias_preserve_path_refusal(self):
        for entries in ([entry(stage=1), entry(stage=1)], [entry(stage=2), entry(stage=1)],
                        [entry(stage=0), entry(stage=1)], [entry(stage=1), entry(stage=0)],
                        [entry(b'B.dart', 1), entry(b'b.dart', 2)], [entry(b'z.dart', 1), entry(b'a.dart', 2)],
                        [entry(stage=1), entry(b'../outside', 2)]):
            self.refusal(encoded(entries), 'invalid', 'path')

    def test_upper_flags_mode_and_oid_keep_original_entry_refusal(self):
        for bad in (entry(stage=1, high=0x4000), entry(stage=1, high=0x8000),
                    entry(stage=1, mode=0o120000), entry(stage=1, oid=b'\0'*20)):
            self.refusal(encoded([bad]), 'unsupported', 'entry')

    def test_bad_name_length_terminator_encoding_and_bounds_never_report_unmerged(self):
        first = entry(b'a.dart', stage=1)
        for name in (b'', b'../outside', b'.git/config', b'/absolute', b'end/', b'bad\tname', 'café'.encode()):
            self.refusal(encoded([first, entry(name, stage=2)]), 'invalid', 'path')
        length = bytearray(entry(b'b.dart', stage=2))
        length[61] += 1
        self.refusal(encoded([first, bytes(length)]), 'invalid', 'path')
        missing = bytearray(entry(b'file.dart', stage=1))
        missing[-1] = 1
        self.refusal(encoded([bytes(missing)]), 'invalid', 'path')
        self.refusal(encoded([first, b'bad']), 'invalid', 'malformed')
        self.refusal(b'x' * (index.INDEX_LIMIT + 1), 'invalid', 'bounds')

    def test_whole_index_validation_precedes_unmerged_reason(self):
        first = entry(stage=1)
        self.refusal(encoded([first], extra=b'x'), 'invalid', 'malformed')
        self.refusal(encoded([first], extra=b'TREE'+struct.pack('!I', 99)), 'invalid', 'bounds')
        self.refusal(encoded([first], extra=b'LINK'+struct.pack('!I', 0)), 'unsupported', 'extension')
        tree = b'TREE'+struct.pack('!I', 0)
        self.refusal(encoded([first], extra=tree+tree), 'unsupported', 'extension')
        self.refusal(encoded([first], extra=tree), 'unsupported', 'unmerged')
        self.refusal(encoded([first], count=2), 'invalid', 'malformed')
        self.refusal(encoded([first], version=3), 'unsupported', 'format')
        self.refusal(encoded([first], count=2049), 'invalid', 'bounds')
        bad = bytearray(entry(b'filex.dart', stage=2)); bad[-1] = 1
        self.refusal(encoded([first, bytes(bad)]), 'invalid', 'malformed')
        raw=bytearray(encoded([first])); raw[-1] ^= 1
        self.refusal(bytes(raw), 'invalid', 'checksum')


if __name__ == '__main__':
    unittest.main()
