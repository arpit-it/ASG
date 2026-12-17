# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Existing constructor profile gates only; no Joint acquisition capability."""
import builtins,json,os,subprocess,sys,unittest
from contextlib import ExitStack
from types import SimpleNamespace
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
import imported_joint_dart_diagnostics_protocol as j
# Existing JS1 imports its trusted fixed helper source only. No review is run.
import imported_joint_dart_sdk_review as js
from test_imported_joint_dart_diagnostics_protocol import W

def forbidden(*args,**kwargs):raise AssertionError('physical operation forbidden')
class PureProfileGuards(unittest.TestCase):
 def setUp(self):
  self.stack=ExitStack();self.addCleanup(self.stack.close)
  for obj,name in [(builtins,'open'),(os,'open'),(os,'scandir'),(subprocess,'Popen')]:self.stack.enter_context(patch.object(obj,name,forbidden))
  self.intent=j.request(W['request'])[2]
 def test_joint_full_intent_remains_pure_and_default_legacy_parser_refuses(self):
  raw=c.canonical(self.intent)
  self.assertEqual(c.joint_request(raw,r),self.intent)
  with self.assertRaises(ValueError):c.request(raw,r)
 def test_mixed_joint_legacy_profiles_refuse_both_strict_parsers(self):
  for changed in [{'scope':'imported-linked-commit-edit-comparison-request'}, {'comparison_profile':c.PROFILE}, {'version':True}, {'joint_plan_sha256':'z'*64}]:
   raw=c.canonical({**self.intent,**changed})
   with self.subTest(changed=changed),self.assertRaises(ValueError):c.joint_request(raw,r)
   with self.assertRaises(ValueError):c.request(raw,r)
 def test_existing_JS1_readonly_parser_keeps_joint_identity(self):
  value=js.Comparison.request(c.canonical(self.intent),js.Reader)
  self.assertEqual(value,self.intent)
  self.assertEqual(js.Comparison.canonical(value),c.canonical(self.intent))

class ConstructorProfileGuards(unittest.TestCase):
 @unittest.skipUnless(sys.platform=='darwin','actual Darwin constructor parser guard; no platform spoof')
 def test_actual_host_legacy_constructor_refuses_joint_before_base_or_inventory(self):
  intent=j.request(W['request'])[2]
  cls=k.acquisition_owner_class(c,r)
  # Calling actual constructor exclusively with unsupported Joint input cannot
  # establish ownership. It must refuse before base initialization or inventory.
  candidate=SimpleNamespace(_stop_requested=False,check_stop=forbidden)
  with ExitStack() as stack:
   for obj,name in [(builtins,'open'),(os,'open'),(os,'scandir'),(subprocess,'Popen')]:stack.enter_context(patch.object(obj,name,forbidden))
   stack.enter_context(patch.object(cls.__bases__[0],'__init__',side_effect=forbidden))
   stack.enter_context(patch.object(k,'_runtime_descriptors',side_effect=forbidden))
   with self.assertRaises(r.Refusal) as error:cls(intent,candidate)
   self.assertEqual(error.exception.reason,'invalid_output')

if __name__=='__main__':unittest.main()
