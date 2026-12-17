"""Scratch actual Joint negative guards ONLY; no acquisition/ownership positive."""
import builtins,contextlib,hashlib,json,os,subprocess,time,unittest
from types import ModuleType
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
import prepare_self_candidate as candidate
from test_imported_joint_dart_diagnostics_protocol import W

class Tests(unittest.TestCase):
 def setUp(self):
  self.effects=0;self.fences=0;self.calls=0;self.revoked=0
  self.raw=json.loads(W['request'])['sdk_review_request']
  cls=k.joint_readonly_acquisition_owner_class(c,r)
  self.owner=cls.__new__(cls) # Negative-only shape; never initializes/owns any descriptor.
  self.owner.candidate=candidate;self.owner.uncertain=False;self.owner._closed=False
  self.owner.deadline=time.monotonic()+30;self.owner._copies_matching=False;self.owner.fds={}
  self.snapshot=(k,c,r,candidate,self.raw)
  old=candidate._stop_requested;candidate._stop_requested=False
  self.addCleanup(setattr,candidate,'_stop_requested',old)
  self.stack=contextlib.ExitStack();self.addCleanup(self.stack.close)
  def forbidden(*a,**kw):self.effects+=1;raise AssertionError('physical call')
  for obj,name in [(builtins,'open'),(os,'open'),(os,'stat'),(os,'scandir'),(os,'dup'),(subprocess,'Popen'),(self.owner,'acquire_copies_readonly'),(self.owner,'_open_parent_directory'),(k,'OwnedJobBootstrapGrant')]:self.stack.enter_context(patch.object(obj,name,forbidden))
  self.addCleanup(lambda:self.assertEqual(self.effects,0))
  real=self.owner._validate_sdk_request
  def observed(*a):self.calls+=1;return real(*a)
  self.stack.enter_context(patch.object(self.owner,'_validate_sdk_request',observed))
 def fence(self):self.fences+=1
 def revoke(self):self.revoked+=1
 def validate(self,snapshot=None,**kw):
  return k._validate_captured_sdk_owner(self.snapshot if snapshot is None else snapshot,self.owner,kw.get('raw',self.raw),kw.get('candidate',candidate),kw.get('comparison',c),kw.get('reader',r),self.fence)
 def test_exact_original_tuple_reaches_unacquired_refusal(self):
  with self.assertRaises(r.Refusal) as error:self.validate()
  self.assertEqual(error.exception.reason,'invalid_output');self.assertEqual(self.calls,1);self.assertEqual(self.fences,1)
  self.assertFalse(self.owner._copies_matching);self.assertEqual(self.owner.fds,{})
 def test_full_joint_raw_is_NOT_nested_sdk_raw(self):
  self.assertNotEqual(hashlib.sha256(W['request'].encode()).hexdigest(),hashlib.sha256(self.raw.encode()).hexdigest())
  with self.assertRaisesRegex(ValueError,'snapshot_sdk_binding'):self.validate(raw=W['request'])
  self.assertEqual(self.calls,0)
 def test_tuple_module_candidate_and_raw_identity_fail_before_owner(self):
  foreign=ModuleType('foreign')
  rows=[(list(self.snapshot),{}),((foreign,c,r,candidate,self.raw),{}),(self.snapshot,{'candidate':foreign}),(self.snapshot,{'comparison':foreign}),(self.snapshot,{'reader':foreign}),(self.snapshot,{'raw':self.raw+' '})]
  for snapshot,kw in rows:
   with self.subTest(kw=kw),self.assertRaisesRegex(ValueError,'snapshot_sdk_binding'):self.validate(snapshot,**kw)
  self.assertEqual(self.calls,0)
 def test_Stop_deadline_closed_uncertain_refuse_actual_owner(self):
  for mode,reason in [('stopped','stopped'),('deadline','deadline'),('closed','invalid_output'),('uncertain','cleanup_uncertain')]:
   candidate._stop_requested=mode=='stopped';self.owner.deadline=0 if mode=='deadline' else time.monotonic()+30;self.owner._closed=mode=='closed';self.owner.uncertain=mode=='uncertain'
   with self.subTest(mode=mode),self.assertRaises(r.Refusal) as error:self.validate()
   self.assertEqual(error.exception.reason,reason)
 def test_bind_failure_repeated_and_revoked_never_retain_owner(self):
  for state in ({},{'sdk_attempted':True},{'sdk_invalidated':True}):
   with self.subTest(state=state),self.assertRaises((r.Refusal,ValueError)):
    k._bind_captured_sdk_owner(self.snapshot,state,self.owner,self.raw,candidate,c,r,self.fence,self.revoke)
   self.assertTrue(state['sdk_invalidated']);self.assertNotIn('sdk_owner',state)
  self.assertEqual(self.revoked,3)
 def test_fence_withdrawal_prevents_owner_validation_and_binding(self):
  def gone():raise ValueError('revoked')
  state={}
  with self.assertRaisesRegex(ValueError,'revoked'):k._bind_captured_sdk_owner(self.snapshot,state,self.owner,self.raw,candidate,c,r,gone,self.revoke)
  self.assertEqual(self.calls,0);self.assertTrue(state['sdk_attempted']);self.assertTrue(state['sdk_invalidated']);self.assertNotIn('sdk_owner',state)
if __name__=='__main__':unittest.main()
