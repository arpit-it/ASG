# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure joint diagnostics delegation; no ownership or execution authority."""
import imported_linked_dart_diagnostics as kernel
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
PROFILE=kernel.JOINT_DIAGNOSTICS_PROFILE
FLAGS=kernel.JOINT_DIAGNOSTICS_FLAGS
KEYS=kernel.JOINT_DIAGNOSTICS_KEYS
sha=kernel._joint_diagnostics_sha
_units=kernel._joint_diagnostics_units
def request(raw):return kernel.joint_diagnostics_request(raw,comparison,reader)
def binding(d,reviewed,compared,digest):return kernel.joint_diagnostics_binding(d,reviewed,compared,digest)
def refusal(d,reviewed,compared,digest,reason='unavailable'):return kernel.joint_diagnostics_refusal(d,reviewed,compared,digest,reader,reason)
def completed(d,reviewed,compared,digest,*,status,diagnostics):return kernel.joint_diagnostics_completed(d,reviewed,compared,digest,reader,status=status,diagnostics=diagnostics)
