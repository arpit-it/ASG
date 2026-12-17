# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Joint SDK read consent cannot become legacy staging or execution authority.

Only the sibling fixture's pure data builder is called. Imported test mains,
ActualTests, native setUp methods and SDK acquisition fixtures are never run.
"""
from contextlib import ExitStack, contextmanager
import os
import socket
import subprocess
import tempfile
import time
from types import ModuleType, SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import imported_joint_dart_sdk_review as joint
from test_imported_joint_dart_sdk_review import data as joint_sdk_data

kernel = joint.kernel


class ForbiddenProducer:
    def __getattr__(self, name):
        raise AssertionError('Producer must not be consulted: ' + name)


@contextmanager
def no_effects(*, block_staging=True):
    """A refusal must occur before native, filesystem or process operations."""
    with ExitStack() as stack:
        attempted = []

        def forbidden(*args, **kwargs):
            attempted.append(True)
            raise AssertionError('Forbidden acquisition or external effect')

        for name in (
            'open', 'stat', 'lstat', 'fstat', 'scandir', 'read', 'write',
            'mkdir', 'unlink', 'rename', 'chmod', 'fchmod',
        ):
            stack.enter_context(patch.object(os, name, side_effect=forbidden))
        stack.enter_context(patch('builtins.open', side_effect=forbidden))
        stack.enter_context(patch.object(socket, 'socket', side_effect=forbidden))
        stack.enter_context(patch.object(subprocess, 'Popen', side_effect=forbidden))
        for name in ('TemporaryDirectory', 'mkdtemp', 'NamedTemporaryFile'):
            stack.enter_context(patch.object(tempfile, name, side_effect=forbidden))
        for name in (
            'acquisition_owner_class', 'SdkAcquisition', 'NonexecutingJobWorkspace',
        ):
            stack.enter_context(patch.object(kernel, name, side_effect=forbidden))
        if block_staging:
            stack.enter_context(patch.object(
                kernel, '_captured_staging_transport', side_effect=forbidden,
            ))
        yield
        if attempted:
            raise AssertionError('A forbidden effect was attempted')


def raw_joint():
    return joint.Reader.canonical(joint_sdk_data())


def legacy_outer_with_joint_review(version):
    data = dict(
        version=version,
        scope='imported-linked-dart-diagnostics-request',
        diagnostics_profile=kernel.PROFILE if version == 1 else kernel.SUPPORT_PROFILE,
        sdk_review_request=raw_joint(),
        sdk_review_receipt_sha256='a' * 64,
        sdk_identity='{}',
        replacement='abc',
        run_id='b' * 32,
    )
    if version == 2:
        data['support_manifest'] = '{}'
    data.update(
        source_verified=False, project_verified=False,
        mutation_authorized=False, execution_authorized=False,
    )
    return joint.Reader.canonical(data)


class JointSdkStagingCompatibilityTests(unittest.TestCase):
    def test_actual_joint_sdk_request_parses_read_only(self):
        supplied = joint_sdk_data()
        with no_effects():
            data, compared = joint.sdk_review_request(
                raw_joint(), joint.Comparison, joint.Reader,
            )
        self.assertEqual(data, supplied)
        self.assertEqual(data['scope'], 'imported-joint-dart-sdk-review-request')
        self.assertEqual(
            joint.Reader.canonical(compared), supplied['comparison_request'],
        )
        self.assertFalse(data['execution_authorized'])
        self.assertFalse(data['mutation_authorized'])

    def test_joint_read_wire_refuses_before_original_staging(self):
        snapshot = (kernel, joint.Comparison, joint.Reader, object(), raw_joint())
        with no_effects():
            with self.assertRaisesRegex(ValueError, 'Invalid linked diagnostics request'):
                kernel._stage_source_only_workspace(
                    ForbiddenProducer(), snapshot, time.monotonic() + 1,
                )

    def test_legacy_outer_labels_cannot_promote_nested_joint_sdk_wire(self):
        for version in (1, 2):
            with self.subTest(version=version):
                raw = legacy_outer_with_joint_review(version)
                snapshot = (kernel, joint.Comparison, joint.Reader, object(), raw)
                with no_effects(), patch.object(
                    kernel, 'sdk_review_request', wraps=kernel.sdk_review_request,
                ) as parser:
                    with self.assertRaisesRegex(ValueError, 'Invalid SDK review request'):
                        kernel._stage_source_only_workspace(
                            ForbiddenProducer(), snapshot, time.monotonic() + 1,
                        )
                    parser.assert_called_once_with(
                        raw_joint(), joint.Comparison, joint.Reader,
                    )

    def test_identical_cloned_globals_are_not_original_staging_module(self):
        clone = ModuleType('supplied_same_globals')
        clone.__dict__.update(kernel.__dict__)
        self.assertEqual(clone.__dict__, kernel.__dict__)
        self.assertIsNot(clone.__dict__, kernel.__dict__)
        snapshot = (clone, joint.Comparison, joint.Reader, object(), raw_joint())
        with no_effects(block_staging=False):
            with self.assertRaisesRegex(ValueError, 'snapshot_staging_module'):
                kernel._captured_staging_transport(ForbiddenProducer(), snapshot)

    def test_snapshot_members_refuse_before_owner_validator(self):
        candidate, raw = object(), raw_joint()
        snapshot = (kernel, joint.Comparison, joint.Reader, candidate, raw)
        fences, validator = [], Mock(return_value=None)
        owner = SimpleNamespace(_validate_sdk_request=validator)
        # This private consistency helper delegates validation. A supplied fake
        # owner passing it is NOT a descriptor, bootstrap or execution grant.
        with no_effects():
            self.assertIs(kernel._validate_captured_sdk_owner(
                snapshot, owner, raw, candidate, joint.Comparison, joint.Reader,
                lambda: fences.append(True),
            ), owner)
        self.assertEqual(fences, [True, True])
        validator.assert_called_once_with(raw, candidate, joint.Comparison, joint.Reader)

        clone = ModuleType('clone')
        clone.__dict__.update(kernel.__dict__)
        changed_snapshots = (
            (clone, *snapshot[1:]),
            (kernel, object(), *snapshot[2:]),
            (*snapshot[:2], object(), *snapshot[3:]),
            (*snapshot[:3], object(), raw),
            (*snapshot[:4], raw + ' '),
        )
        for changed in changed_snapshots:
            validator.reset_mock()
            with no_effects():
                with self.assertRaisesRegex(ValueError, 'snapshot_sdk_binding'):
                    kernel._validate_captured_sdk_owner(
                        changed, owner, raw, candidate, joint.Comparison,
                        joint.Reader, lambda: None,
                    )
            validator.assert_not_called()

    def test_source_only_version_and_purpose_refuse_before_transport(self):
        snapshot = (kernel, joint.Comparison, joint.Reader, object(), raw_joint())
        with no_effects(), patch.object(
            kernel, 'diagnostics_request', return_value=({'version': 2}, {}, {}, {}),
        ):
            with self.assertRaises(joint.Reader.Refusal) as failure:
                kernel._stage_source_only_workspace(
                    ForbiddenProducer(), snapshot, time.monotonic() + 1,
                )
            self.assertEqual(failure.exception.reason, 'invalid_output')
        with no_effects(), patch.object(
            kernel, 'diagnostics_request',
            side_effect=AssertionError('No parser for an invalid fixed purpose'),
        ):
            with self.assertRaisesRegex(ValueError, 'invalid_fixed_input_purpose'):
                kernel._stage_original_workspace(
                    ForbiddenProducer(), snapshot, time.monotonic() + 1,
                    request_version=1, analyzer_inputs=True, selected_file=True,
                )


if __name__ == '__main__':
    unittest.main()
