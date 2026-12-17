# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Actual original negative guards ONLY. No acquisition or ownership positive."""
import builtins,json,os,subprocess,unittest
from types import SimpleNamespace,ModuleType
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
SDK='{"version":1,"scope":"imported-linked-dart-sdk-review-request","diagnostics_profile":"explicit-linked-isolated-dart-diagnostics-v1","comparison_request":"{\\"version\\":1,\\"scope\\":\\"imported-linked-commit-edit-comparison-request\\",\\"comparison_profile\\":\\"explicit-linked-proposed-copy-comparison-v1\\",\\"root\\":\\"/source\\",\\"metadata_root\\":\\"/common/worktrees/owned\\",\\"common_root\\":\\"/common\\",\\"python\\":\\"/trusted/python\\",\\"comparison_id\\":\\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\",\\"commit\\":\\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\",\\"original_destination\\":\\"/original\\",\\"original_run\\":\\"asg-self-candidate-1234abcd\\",\\"original_copy\\":\\"/original/asg-self-candidate-1234abcd/source-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\",\\"proposed_destination\\":\\"/proposed\\",\\"proposed_run\\":\\"asg-self-candidate-5678abcd\\",\\"proposed_copy\\":\\"/proposed/asg-self-candidate-5678abcd/source-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\",\\"copy_history_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"copy_request_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"copy_receipt_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"copy_attempt_id\\":\\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\\",\\"edit_history_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"edit_request_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"edit_receipt_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"edit_attempt_id\\":\\"cccccccccccccccccccccccccccccccc\\",\\"source_request_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"source_record_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"context_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"plan_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"proposal_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"proposal_history_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"manifest_sha256\\":\\"9999999999999999999999999999999999999999999999999999999999999999\\",\\"original_tree\\":\\"1111111111111111111111111111111111111111\\",\\"proposed_tree\\":\\"2222222222222222222222222222222222222222\\",\\"original_fingerprint\\":\\"3333333333333333333333333333333333333333333333333333333333333333\\",\\"proposed_fingerprint\\":\\"4444444444444444444444444444444444444444444444444444444444444444\\",\\"original_files\\":1,\\"proposed_files\\":1,\\"original_directories\\":2,\\"proposed_directories\\":2,\\"original_bytes\\":2,\\"proposed_bytes\\":21,\\"path\\":\\"lib/main.dart\\",\\"before_mode\\":\\"100644\\",\\"before_git_blob\\":\\"5555555555555555555555555555555555555555\\",\\"before_sha256\\":\\"7777777777777777777777777777777777777777777777777777777777777777\\",\\"before_byte_length\\":2,\\"after_mode\\":\\"100644\\",\\"after_git_blob\\":\\"006e79a0665215aca15cac1253ddea360e9c186c\\",\\"after_sha256\\":\\"9804a035bd546bc69539ef46644d528024a1d296e6c80406a2ddec91d44c14db\\",\\"after_byte_length\\":21,\\"source_verified\\":false,\\"mutation_authorized\\":false,\\"execution_authorized\\":false}","comparison_receipt_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sdk_root":"/sdk","review_id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","source_verified":false,"mutation_authorized":false,"execution_authorized":false}'
class Producer:
 def __getattribute__(self,n):raise AssertionError('producer access forbidden:'+n)
def forbidden(*a,**kw):raise AssertionError('physical operation forbidden')
class Guards(unittest.TestCase):
 def setUp(self):
  self.candidate=SimpleNamespace(_stop_requested=False,check_stop=lambda:None)
  # Exact original class with ONLY negative-guard state; do not run host-only
  # constructor or assert ownership. copiesMatching is NEVER true in this test.
  cls=k.acquisition_owner_class(c,r)
  self.owner=cls.__new__(cls)
  self.owner.candidate=self.candidate
  self.owner.uncertain=False;self.owner._closed=False
  self.owner.deadline=__import__('time').monotonic()+30
  self.owner._copies_matching=False;self.owner.fds={}
  self.snapshot=(k,c,r,self.candidate,SDK)
  self.stack=__import__('contextlib').ExitStack()
  for obj,name in [(builtins,'open'),(os,'open'),(os,'scandir'),(subprocess,'Popen')]:self.stack.enter_context(patch.object(obj,name,forbidden))
  self.stack.enter_context(patch.object(self.owner,'acquire_copies_readonly',forbidden))
  self.stack.enter_context(patch.object(self.owner,'_open_parent_directory',forbidden))
  self.stack.enter_context(patch.object(k,'OwnedJobBootstrapGrant',side_effect=forbidden))
  self.addCleanup(self.stack.close)
 def validate(self,snapshot=None,raw=SDK,candidate=None,comparison=c,reader=r):
  self.fences=0;self.owner_calls=0
  def fence():self.fences+=1
  real=self.owner._validate_sdk_request
  def observed(*args):self.owner_calls+=1;return real(*args)
  with patch.object(self.owner,'_validate_sdk_request',observed):return k._validate_captured_sdk_owner(self.snapshot if snapshot is None else snapshot,self.owner,raw,candidate or self.candidate,comparison,reader,fence)
 def test_snapshot_structure_module_raw_candidate_and_modules_fail_before_owner(self):
  foreign=ModuleType('foreign')
  cases=[(list(self.snapshot),{}),((k,c,r,self.candidate),{}),((foreign,c,r,self.candidate,SDK),{}),(self.snapshot,{'raw':SDK+' '}),(self.snapshot,{'raw':b'bytes'}),(self.snapshot,{'candidate':SimpleNamespace()}),(self.snapshot,{'comparison':foreign}),(self.snapshot,{'reader':foreign})]
  for snapshot,kw in cases:
   with self.subTest(kw=kw),self.assertRaisesRegex(ValueError,'^snapshot_sdk_binding$'):self.validate(snapshot,**kw)
   self.assertEqual(self.fences,1);self.assertEqual(self.owner_calls,0)
 def test_exact_original_snapshot_reaches_real_owner_but_unacquired_refuses(self):
  with self.assertRaises(r.Refusal) as error:self.validate()
  self.assertEqual(error.exception.reason,'invalid_output');self.assertEqual(self.fences,1);self.assertEqual(self.owner_calls,1)
  self.assertFalse(self.owner._copies_matching);self.assertEqual(self.owner.fds,{})
 def test_Stop_and_deadline_reach_owner_check_before_unacquired_guard(self):
  for mode in ('stopped','deadline'):
   self.candidate._stop_requested=mode=='stopped';self.owner.deadline=0 if mode=='deadline' else __import__('time').monotonic()+30
   with self.subTest(mode=mode),self.assertRaises(r.Refusal) as error:self.validate()
   self.assertEqual(error.exception.reason,mode);self.assertEqual(self.owner_calls,1);self.assertEqual(self.fences,1)
 def test_closed_and_uncertain_precedence_uses_actual_owner(self):
  for closed,uncertain,reason in [(True,False,'invalid_output'),(False,True,'cleanup_uncertain'),(True,True,'cleanup_uncertain')]:
   self.owner._closed=closed;self.owner.uncertain=uncertain
   with self.subTest(reason=reason),self.assertRaises(r.Refusal) as error:self.validate()
   self.assertEqual(error.exception.reason,reason);self.assertEqual(self.owner_calls,1)
 def test_foreign_module_transport_guard_never_touches_producer(self):
  snap=(ModuleType('foreign'),c,r,self.candidate,SDK)
  for fn,message in [(k._captured_sdk_transport,'snapshot_sdk_module'),(k._captured_staging_transport,'snapshot_staging_module')]:
   with self.assertRaisesRegex(ValueError,'^'+message+'$'):fn(Producer(),snap)
 def test_bind_failure_and_repeat_invalidate_without_retaining_owner(self):
  for state,expected in [({},r.Refusal),({'sdk_attempted':True,'sdk_owner':self.owner},ValueError)]:
   revoked=[];fences=[]
   with self.subTest(state=state),self.assertRaises(expected):k._bind_captured_sdk_owner(self.snapshot,state,self.owner,SDK,self.candidate,c,r,lambda:fences.append(1),lambda:revoked.append(1))
   self.assertTrue(state['sdk_invalidated']);self.assertTrue(state['sdk_attempted']);self.assertNotIn('sdk_owner',state);self.assertEqual(revoked,[1])
   self.assertEqual(fences,[] if expected is ValueError else [1])
if __name__=='__main__':unittest.main()
