# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Pure restriction checks only; no fabricated matching/acquisition positive."""
import builtins,os,subprocess,time,unittest
from types import SimpleNamespace,ModuleType
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
import imported_joint_dart_sdk_review as js

def forbidden(*a,**kw):raise AssertionError('physical effect forbidden')
class ReachedRead(Exception):pass
class PoisonMembership:
 def __contains__(self,key):raise AssertionError('FD touched before readonly rejection')
class Tests(unittest.TestCase):
 def owner(self,cls=None):
  cls=cls or k.joint_readonly_acquisition_owner_class(c,r);o=cls.__new__(cls)
  o.candidate=SimpleNamespace(_stop_requested=False,check_stop=lambda:None)
  o._closed=False;o.uncertain=False;o.deadline=time.monotonic()+30
  o.fds={};o.scans=set();o.peak=0;o.sdk_reader=r;o._copies_matching=False
  return o
 def test_closed_profile_marker_and_no_old_full_joint_entry(self):
  self.assertFalse(hasattr(k,'joint_original_acquisition_owner_class'))
  self.assertIsInstance(self.owner(),k._JointReadonlyAcquisitionProfile)
  self.assertNotIsInstance(self.owner(k.acquisition_owner_class(c,r)),k._JointReadonlyAcquisitionProfile)
  self.assertNotIsInstance(self.owner(js.kernel.acquisition_owner_class(js.Comparison,js.Reader)),js.kernel._JointReadonlyAcquisitionProfile)
  with self.assertRaises(ValueError):k._acquisition_owner_class(c,r,object())
 def test_parent_retirement_and_support_reject_before_any_effect(self):
  o=self.owner()
  calls=[lambda:o._open_parent_directory(123,forbidden),lambda:o._open_parent_directories((123,456),forbidden),lambda:o._retain_parent_retirement((123,456),forbidden,forbidden),lambda:o.acquire_captured_support('not-a-manifest',object())]
  with patch.object(builtins,'open',forbidden),patch.object(os,'open',forbidden),patch.object(os,'dup',forbidden),patch.object(os,'fstat',forbidden),patch.object(subprocess,'Popen',forbidden):
   for call in calls:
    with self.assertRaises(r.Refusal) as e:call()
    self.assertEqual(e.exception.reason,'invalid_output')
  self.assertFalse(o._copies_matching);self.assertEqual(o.fds,{})
 def test_every_output_grant_role_rejects_before_fd_or_path(self):
  o=self.owner();o.fds=PoisonMembership()
  with patch.object(os,'fstat',forbidden),patch.object(os,'dup',forbidden),patch.object(os,'open',forbidden):
   for cls in (k.OwnedJobScratchGrant,k.OwnedJobBootstrapGrant,k._ManagedSdkGrant):
    with self.assertRaises(r.Refusal) as e:cls(o,held_fd=object(),path=object(),expected_identity=object())
    self.assertEqual(e.exception.reason,'invalid_output')
 def test_writable_unknown_flags_foreign_dup_external_registration_refuse(self):
  o=self.owner()
  with patch.object(os,'open',forbidden),patch.object(os,'dup',forbidden),patch.object(os,'fstat',forbidden):
   for flags in (os.O_WRONLY,os.O_RDWR,os.O_RDONLY|os.O_NOFOLLOW|os.O_CREAT,os.O_RDONLY|os.O_NOFOLLOW|os.O_TRUNC,os.O_RDONLY|os.O_NOFOLLOW|os.O_APPEND,os.O_RDONLY,True,-1,1<<60):
    with self.assertRaises(r.Refusal) as e:o.open('/forbidden',flags)
    self.assertEqual(e.exception.reason,'invalid_output')
   for call in (lambda:o.dup(123),lambda:o.dup(True),lambda:o.acquired(123),lambda:o.open('.',os.O_RDONLY|os.O_NOFOLLOW|os.O_DIRECTORY,123),lambda:o.open('/outside',os.O_RDONLY|os.O_NOFOLLOW|os.O_DIRECTORY)):
    with self.assertRaises(r.Refusal) as e:call()
    self.assertEqual(e.exception.reason,'invalid_output')
 def test_only_existing_read_flag_profiles_reach_read_primitive(self):
  o=self.owner();seen=[]
  def read(*a,**kw):seen.append((a,kw));raise ReachedRead()
  with patch.object(os,'open',read):
   for flags in (os.O_RDONLY|os.O_NOFOLLOW|os.O_DIRECTORY,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,os.O_RDONLY|os.O_NOFOLLOW|os.O_DIRECTORY|os.O_NONBLOCK):
    with self.assertRaises(ReachedRead):o.open('/',flags)
  self.assertEqual(len(seen),3);self.assertEqual(o.fds,{})
 def test_tracked_fd_identity_and_writable_mode_refuse_before_dup(self):
  import fcntl
  o=self.owner();o.fds={123:(1,2)}
  info=SimpleNamespace(st_dev=1,st_ino=3,st_mode=0o100644,st_nlink=1,st_size=0,st_mtime_ns=0,st_ctime_ns=0)
  with patch.object(os,'fstat',return_value=info),patch.object(fcntl,'fcntl',forbidden),patch.object(os,'dup',forbidden):
   with self.assertRaises(r.Refusal) as e:o.dup(123)
   self.assertEqual(e.exception.reason,'input_changed')
  info.st_ino=2
  with patch.object(os,'fstat',return_value=info),patch.object(fcntl,'fcntl',return_value=os.O_WRONLY),patch.object(os,'dup',forbidden):
   with self.assertRaises(r.Refusal) as e:o.dup(123)
   self.assertEqual(e.exception.reason,'input_changed')
 def test_empty_dot_parent_components_reject_before_parent_metadata(self):
  o=self.owner();o.fds={123:(1,2)}
  with patch.object(os,'open',forbidden),patch.object(os,'fstat',forbidden):
   for name in ('','.','..',b'',b'.',b'..','a/b',b'a/b','a\0b',b'a\0b'):
    with self.subTest(name=name),self.assertRaises(r.Refusal) as error:o.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_DIRECTORY,123)
    self.assertEqual(error.exception.reason,'invalid_output')
 def test_module_classes_foreign_wrappers_and_mutated_bindings_refuse(self):
  foreign=ModuleType('foreign')
  for comparison,reader in [(js.Comparison,r),(c,js.Reader),(foreign,r),(c,foreign)]:
   with self.assertRaises(ValueError):k.joint_readonly_acquisition_owner_class(comparison,reader)
  foreign.__dict__.update({name:getattr(c,name) for name in ('canonical','request','joint_request','observer_class','joint_observer_class','joint_response')})
  with self.assertRaises(ValueError):k.joint_readonly_acquisition_owner_class(foreign,r)
  expected=k._joint_readonly_module_bindings(c,r)
  with patch.object(c,'joint_request',lambda *a:forbidden()):
   with self.assertRaises(ValueError):k._require_joint_readonly_module_bindings(c,r,expected)
 def test_default_legacy_JS1_ancestry_delegate_and_Joint_foreign_fd_refuse(self):
  for module,comparison,reader in ((k,c,r),(js.kernel,js.Comparison,js.Reader)):
   cls=module.acquisition_owner_class(comparison,reader);o=self.owner(cls)
   with patch.object(cls.__bases__[0],'ancestry',return_value='DELEGATED') as forwarded:
    self.assertEqual(o.ancestry(123),'DELEGATED');forwarded.assert_called_once_with(123)
  with patch.object(os,'open',forbidden),patch.object(os,'dup',forbidden),patch.object(os,'fstat',forbidden):
   with self.assertRaises(r.Refusal) as error:self.owner().ancestry(123)
   self.assertEqual(error.exception.reason,'invalid_output')
 def test_default_legacy_and_JS1_raw_methods_delegate_unchanged(self):
  for module,comparison,reader in ((k,c,r),(js.kernel,js.Comparison,js.Reader)):
   cls=module.acquisition_owner_class(comparison,reader);o=self.owner(cls);base=cls.__bases__[0]
   for name,args in [('open',('fixed',os.O_WRONLY,None)),('dup',(123,)),('acquired',(123,))]:
    with patch.object(base,name,return_value='DELEGATED') as forwarded:
     self.assertEqual(getattr(o,name)(*args),'DELEGATED');forwarded.assert_called_once_with(*args)
 def test_Stop_closed_uncertainty_precedence_before_restricted_roles(self):
  for mode,reason in [('stop','stopped'),('closed','invalid_output'),('uncertain','cleanup_uncertain')]:
   o=self.owner();o.candidate._stop_requested=mode=='stop';o._closed=mode=='closed';o.uncertain=mode=='uncertain'
   with patch.object(os,'open',forbidden),patch.object(os,'fstat',forbidden),patch.object(os,'dup',forbidden):
    for call in (lambda:o.open('fixed',os.O_WRONLY),lambda:o.acquired(123),lambda:o.dup(123),lambda:o._open_parent_directory(123,forbidden),lambda:k.OwnedJobScratchGrant(o,held_fd=123,path='/x',expected_identity=(1,2))):
     with self.assertRaises(r.Refusal) as e:call()
     self.assertEqual(e.exception.reason,reason)
if __name__=='__main__':unittest.main()
