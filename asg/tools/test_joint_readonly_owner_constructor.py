# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Constructor compatibility only; no FD acquisition or ownership positive."""
import builtins,hashlib,json,os,subprocess,sys,unittest
from types import SimpleNamespace
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
import imported_joint_dart_sdk_review as js
from test_imported_joint_dart_diagnostics_protocol import W
from test_original_sdk_owner_negative_guards import SDK as LEGACY_SDK
SDK=json.loads(W['request'])['sdk_review_request'];J=json.loads(json.loads(SDK)['comparison_request'])
L=json.loads(json.loads(LEGACY_SDK)['comparison_request'])
CANDIDATE=SimpleNamespace(_stop_requested=False,check_stop=lambda:None)
def forbidden(*a,**kw):raise AssertionError('forbidden physical operation')
@unittest.skipUnless(sys.platform=='darwin','Actual Darwin constructor only; no platform spoof')
class Tests(unittest.TestCase):
 def construct(self,factory,data,module=k):
  # Controlled inventory label avoids even /dev/fd scan; this is NOT ownership evidence.
  with patch.object(module,'_runtime_descriptors',lambda:0),patch.object(builtins,'open',forbidden),patch.object(os,'open',forbidden),patch.object(os,'scandir',forbidden),patch.object(subprocess,'Popen',forbidden):
   return factory(data,CANDIDATE)
 def test_joint_constructor_has_complete_intent_digest_and_only_seven_physical_labels(self):
  cls=k.joint_readonly_acquisition_owner_class(c,r);owner=self.construct(cls,J)
  self.assertEqual(owner.intent,J);self.assertEqual(owner.digest,hashlib.sha256(c.canonical(J).encode()).hexdigest())
  self.assertEqual(list(owner.data),['root','metadata_root','common_root','python','destination','run_name','copy_path'])
  self.assertEqual(owner.fds,{});self.assertEqual(owner.groups,[]);self.assertFalse(owner._copies_matching)
  self.assertIs(cls.__init__.__globals__,k.__dict__)
 def test_default_legacy_constructor_semantics(self):
  owner=self.construct(k.acquisition_owner_class(c,r),L)
  self.assertEqual(owner.intent,L);self.assertEqual(owner.data,c.facade(L,r));self.assertFalse(owner._copies_matching);self.assertEqual(owner._job_scratch,[])
 def test_existing_JS1_default_adapter_constructor_unchanged(self):
  cls=js.JointSdkOwner
  owner=self.construct(cls,J,js.kernel)
  self.assertEqual(owner.intent,J);self.assertEqual(owner.fds,{})
  self.assertEqual(owner._job_scratch,[]);self.assertIsNone(owner._bootstrap_grant)
 def test_constructor_crossprofile_and_invalid_private_selector_refuse(self):
  for factory,data in [(k.joint_readonly_acquisition_owner_class(c,r),L),(k.acquisition_owner_class(c,r),J)]:
   with self.assertRaises(r.Refusal):self.construct(factory,data)
  with self.assertRaises(ValueError):k._acquisition_owner_class(c,r,object())
 def test_no_constructor_admits_SDK_validation_or_parent_grant(self):
  owner=self.construct(k.joint_readonly_acquisition_owner_class(c,r),J)
  with self.assertRaises(r.Refusal):owner._validate_sdk_request(SDK,CANDIDATE,c,r)
  self.assertFalse(owner._copies_matching);self.assertIsNone(owner._bootstrap_transport);self.assertIsNone(owner._workspace_manager)
@unittest.skipUnless(sys.platform=='darwin','Actual Darwin constructor only; no platform spoof')
class LifecycleTests(unittest.TestCase):
 construct=Tests.construct
 def test_joint_Stop_deadline_closed_and_uncertain_check_and_reserve(self):
  for action in ('check','reserve'):
   for mode in ('stopped','deadline','closed','uncertain'):
    candidate=SimpleNamespace(_stop_requested=mode=='stopped',check_stop=lambda:None)
    cls=k.joint_readonly_acquisition_owner_class(c,r)
    # Only constructor fields. No acquire, parent, grant or cleanup method runs.
    with patch.object(k,'_runtime_descriptors',lambda:0):owner=cls(J,candidate)
    owner.deadline=0 if mode=='deadline' else __import__('time').monotonic()+30
    owner._closed=mode=='closed';owner.uncertain=mode=='uncertain'
    reason={'closed':'invalid_output','uncertain':'cleanup_uncertain'}.get(mode,mode)
    with self.subTest(action=action,mode=mode),patch.object(builtins,'open',forbidden),patch.object(os,'open',forbidden),patch.object(os,'scandir',forbidden),patch.object(subprocess,'Popen',forbidden):
     with self.assertRaises(r.Refusal) as error:getattr(owner,action)()
     self.assertEqual(error.exception.reason,reason)
     self.assertEqual(owner.fds,{});self.assertFalse(owner._copies_matching)
 def test_joint_inner_candidate_Stop_reaches_supercheck(self):
  calls=[]
  def stop():calls.append(1);raise r.Refusal('stopped')
  candidate=SimpleNamespace(_stop_requested=False,check_stop=stop)
  with patch.object(k,'_runtime_descriptors',lambda:0):owner=k.joint_readonly_acquisition_owner_class(c,r)(J,candidate)
  with self.assertRaises(r.Refusal) as error:owner.check()
  self.assertEqual(error.exception.reason,'stopped');self.assertEqual(calls,[1])
 def test_joint_SDK_preflight_lifecycle_reason_before_unacquired_gate(self):
  for mode,reason in [('stopped','stopped'),('deadline','deadline'),('closed','invalid_output'),('uncertain','cleanup_uncertain')]:
   candidate=SimpleNamespace(_stop_requested=mode=='stopped',check_stop=lambda:None)
   with patch.object(k,'_runtime_descriptors',lambda:0):owner=k.joint_readonly_acquisition_owner_class(c,r)(J,candidate)
   owner.deadline=0 if mode=='deadline' else __import__('time').monotonic()+30
   owner._closed=mode=='closed';owner.uncertain=mode=='uncertain'
   with self.subTest(mode=mode),patch.object(k,'joint_sdk_review_request',side_effect=forbidden),self.assertRaises(r.Refusal) as error:owner._validate_sdk_request(SDK,candidate,c,r)
   self.assertEqual(error.exception.reason,reason);self.assertFalse(owner._copies_matching)
if __name__=='__main__':unittest.main()
