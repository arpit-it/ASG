# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure snapshot consistency tests; no original ownership positive."""
import builtins, contextlib, hashlib, json, os, subprocess, unittest
from types import ModuleType
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
import prepare_self_candidate as candidate
from test_imported_joint_dart_diagnostics_protocol import W
from test_joint_diagnostics_protocol_compatibility import LEGACY

class Tests(unittest.TestCase):
 def setUp(self):
  self.effects=0;self.fences=0
  def forbidden(*a,**kw):self.effects+=1;raise AssertionError('forbidden effect')
  stack=contextlib.ExitStack();self.addCleanup(stack.close)
  for obj,name in [(builtins,'open'),(os,'open'),(os,'scandir'),(os,'stat'),(os,'dup'),(subprocess,'Popen'),(k,'acquisition_owner_class'),(k,'joint_readonly_acquisition_owner_class'),(k,'OwnedJobBootstrapGrant'),(k,'NonexecutingJobWorkspace')]:
   stack.enter_context(patch.object(obj,name,forbidden))
  old=candidate._stop_requested;candidate._stop_requested=False
  self.addCleanup(setattr,candidate,'_stop_requested',old)
  self.addCleanup(lambda:self.assertEqual(self.effects,0))
 def fence(self):self.fences+=1
 def run_request(self,raw=None,digest=None,fence=None,**kw):
  raw=W['request'] if raw is None else raw
  return k._precheck_joint_captured_request(raw,hashlib.sha256(raw.encode()).hexdigest() if digest is None else digest,kw.get('candidate',candidate),kw.get('comparison',c),kw.get('reader',r),fence or self.fence)
 def test_exact_original_globals_nested_bytes_only(self):
  self.assertIs(k._precheck_joint_captured_request.__globals__,k.__dict__)
  self.assertEqual(self.run_request(),json.loads(W['request'])['sdk_review_request']);self.assertEqual(self.fences,2)
 def test_full_digest_and_each_field_mutation(self):
  with self.assertRaisesRegex(ValueError,'snapshot_joint_scope'):self.run_request(digest='0'*64)
  data=json.loads(W['request'])
  for key,value in data.items():
   changed={**data,key:value+1 if type(value)is int else value+'x' if type(value)is str else True}
   with self.subTest(key=key),self.assertRaises((ValueError,UnicodeError)):self.run_request(r.canonical(changed))
 def test_legacy_domains_and_support_cannot_relabel(self):
  for raw in LEGACY:
   with self.assertRaises(ValueError):self.run_request(raw)
  d=json.loads(W['request'])
  for changes in ({'version':2},{'support_manifest':'{}'},{'scope':'imported-linked-dart-diagnostics-request'}):
   with self.assertRaises(ValueError):self.run_request(r.canonical({**d,**changes}))
 def test_stop_before_and_after_actual_parse(self):
  candidate._stop_requested=True
  with self.assertRaisesRegex(ValueError,'Snapshot preparation stopped'):self.run_request()
  self.assertEqual(self.fences,0);candidate._stop_requested=False
  def stop_after_fence():self.fences+=1;candidate.request_stop(None,None)
  with self.assertRaisesRegex(ValueError,'Snapshot preparation stopped'):self.run_request(fence=stop_after_fence)
  self.assertEqual(self.fences,1);candidate._stop_requested=False;self.fences=0
  def stop_on_last_fence():
   self.fences+=1
   if self.fences==2:candidate.request_stop(None,None)
  with self.assertRaisesRegex(ValueError,'Snapshot preparation stopped'):self.run_request(fence=stop_on_last_fence)
  self.assertEqual(self.fences,2)
 def test_foreign_modules_and_foreign_function_globals(self):
  for kw in ({'candidate':ModuleType('foreign')},{'comparison':ModuleType('foreign')},{'reader':ModuleType('foreign')}):
   with self.assertRaises(ValueError):self.run_request(**kw)
  with patch.object(c,'joint_request',lambda *a:None):
   with self.assertRaises(ValueError):self.run_request()
 def test_reentrant_graph_mutation_and_revocation(self):
  old=c.joint_request
  def mutate():
   self.fences+=1
   if self.fences==2:c.joint_request=lambda *a:None
  try:
   with self.assertRaises(ValueError):self.run_request(fence=mutate)
  finally:c.joint_request=old
  oldstop=candidate.check_stop;self.fences=0
  def mutate_candidate():
   self.fences+=1
   if self.fences==2:candidate.check_stop=lambda:None
  try:
   with self.assertRaisesRegex(ValueError,'candidate_changed'):self.run_request(fence=mutate_candidate)
  finally:candidate.check_stop=oldstop
  def revoked():raise ValueError('revoked')
  with self.assertRaisesRegex(ValueError,'revoked'):self.run_request(fence=revoked)
 def test_existing_legacy_precheck_unchanged_default(self):
  self.assertEqual(k._precheck_captured_request(LEGACY[1],hashlib.sha256(LEGACY[1].encode()).hexdigest(),candidate,c,r,self.fence),json.loads(LEGACY[1])['sdk_review_request'])
  with self.assertRaises(ValueError):k._precheck_captured_request(W['request'],hashlib.sha256(W['request'].encode()).hexdigest(),candidate,c,r,self.fence)
if __name__=='__main__':unittest.main()
