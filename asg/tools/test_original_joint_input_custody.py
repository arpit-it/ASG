# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Scratch PRIVATE origin negatives only; no matching/SDK/FD ownership positive."""
from pathlib import Path
import ast,builtins,contextlib,hashlib,json,os,re,sys,types,unittest
from unittest.mock import patch
import imported_linked_dart_diagnostics as diagnostic
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
import prepare_self_candidate as candidate
class Tests(unittest.TestCase):
 def setUp(self):
  self.effects=[]
  def forbidden(*a,**kw):self.effects.append(1);raise AssertionError('native/authority effect')
  self.forbidden=forbidden
  fcntl=types.SimpleNamespace(fcntl=forbidden)
  # Compile only our new function definition, never captured ASG tool sources.
  source=(Path(__file__).parents[1]/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
  match=re.search(r"const\s+_jointOriginalInputCustody\s*=\s*r'''(.*?)''';",source,re.DOTALL)
  self.assertIsNotNone(match)
  fragment=ast.parse('if True:\n'+match.group(1))
  definition=next(node for node in ast.walk(fragment) if isinstance(node,ast.FunctionDef) and node.name=='_make_joint_input_origin')
  actual_definition=ast.Module(body=[definition],type_ignores=[])
  modules={'imported_linked_dart_diagnostics':diagnostic,'imported_linked_commit_edit_comparison':comparison,'imported_linked_commit_copy_recheck':reader,'prepare_self_candidate':candidate}
  full='supplied intent only';c={'request_sha256':hashlib.sha256(full.encode()).hexdigest()}
  self.ns=dict(os=os,fcntl=fcntl,json=json,hashlib=hashlib,sys=sys,_joint_input_origin_created=False,
   _original={90:('a',),91:('b',),92:('c',)},_fds={},_sources=types.MappingProxyType({'request.json':full}),
   _modules=modules,c=c,raw=json.dumps(c,ensure_ascii=False,separators=(',',':')),_nested='nested labels',
   _owner=None,_selected_sdk=None,_owner_state={},_sdk_verified=False,
   _snapshot_fence=forbidden,_retire=forbidden,_uncertain=False,
   diagnostic=diagnostic,comparison=comparison,reader=reader,candidate=candidate)
  old=candidate._stop_requested;candidate._stop_requested=False;self.addCleanup(setattr,candidate,'_stop_requested',old)
  self.stack=contextlib.ExitStack();self.addCleanup(self.stack.close)
  for name,module in modules.items():self.stack.enter_context(patch.dict(sys.modules,{'asg_snapshot_'+name:module}))
  exec(compile(actual_definition,'<actual-new-origin-definition-only>','exec'),self.ns)
  self.origin=self.ns['_make_joint_input_origin']()
  for obj,name in [(builtins,'open'),(os,'open'),(os,'fstat'),(os,'stat'),(os,'close'),(os,'get_inheritable'),(fcntl,'fcntl')]:self.stack.enter_context(patch.object(obj,name,forbidden))
  self.addCleanup(lambda:self.assertEqual(self.effects,[]))
 def test_private_constructor_and_factory_repeat_refuse(self):
  with self.assertRaisesRegex(ValueError,'constructor'):type(self.origin)(object())
  with self.assertRaisesRegex(ValueError,'repeated'):self.ns['_make_joint_input_origin']()
 def test_no_verified_SDK_owner_phase_never_reaches_parent_fence(self):
  with self.assertRaisesRegex(ValueError,'phase'):self.origin.current()
  with self.assertRaisesRegex(ValueError,'phase'):self.origin.borrow()
  with self.assertRaisesRegex(ValueError,'borrow_repeated'):self.origin.borrow()
 def test_module_global_rebinding_refuses_before_owner_or_native(self):
  self.ns['comparison']=types.ModuleType('foreign')
  with self.assertRaisesRegex(ValueError,'binding'):self.origin.current()
 def test_fullraw_nested_context_sources_and_epochs_rebinding(self):
  # Each separate origin is a fresh NEGATIVE fixture; no successful custody.
  for name,value in [('raw','changed'),('_nested','changed'),('_sources',types.MappingProxyType({'request.json':'foreign'})),('_fds',{}),('_original',{90:('x',),91:('b',),92:('c',)})]:
   original=self.ns[name];self.ns[name]=value
   with self.subTest(name=name),self.assertRaisesRegex(ValueError,'binding'):self.origin.current()
   self.ns[name]=original
 def test_foreign_module_slot_refuses_without_sampling_descriptor(self):
  with patch.dict(sys.modules,{'asg_snapshot_imported_linked_commit_copy_recheck':object()}):
   with self.assertRaisesRegex(ValueError,'module'):self.origin.current()
 def test_original_epoch_value_change_refuses_before_descriptor_sample(self):
  self.ns['_original'][90]=('foreign-epoch',)
  with self.assertRaisesRegex(ValueError,'binding'):self.origin.current()
 def test_original_function_identity_and_globals_refuse(self):
  with patch.object(candidate,'check_stop',self.forbidden):
   with self.assertRaisesRegex(ValueError,'globals'):self.origin.current()
  with patch.object(diagnostic,'_bind_captured_sdk_owner',self.forbidden):
   with self.assertRaisesRegex(ValueError,'globals'):self.origin.current()
  with patch.object(comparison,'joint_request',self.forbidden):
   with self.assertRaises(ValueError):self.origin.current()
 def test_negative_unknown_slots_never_sample_or_close_and_retain_evidence(self):
  import io
  for mode in ('epoch','ledger','stamp-none'):
   # Fresh symbolic NEGATIVE origin; owner/SDK remainNone, no matching or realFD.
   self.ns['_joint_input_origin_created']=False
   origin=self.ns['_make_joint_input_origin']()
   cells=dict(zip(origin.retire.__func__.__code__.co_freevars,(cell.cell_contents for cell in origin.retire.__func__.__closure__)))
   epoch=object();stamp=None if mode=='stamp-none' else (1,2,3,4,5,6,7,8,9)
   cells['borrowed'].append([321,epoch,stamp])
   cells['epochs'][321]=object() if mode=='epoch' else epoch
   cells['ledger'][321]=('foreign','slot') if mode=='ledger' else None if stamp is None else stamp[:2]
   output=io.StringIO()
   with self.subTest(mode=mode),contextlib.redirect_stderr(output),self.assertRaisesRegex(ValueError,'cleanup_uncertain'):
    origin.retire()
   record=json.loads(output.getvalue())
   self.assertEqual(record['slot'],321);self.assertEqual(record['expected_stamp'],None if stamp is None else list(stamp))
   self.assertTrue(self.ns['_uncertain']);self.assertNotIn(321,cells['ledger'])
   self.assertEqual(len(cells['quarantine']),1)
   self.assertIs(cells['quarantine'][0][1],epoch)
   with self.assertRaisesRegex(ValueError,'unproven'):origin.verify_retired()
 def test_Stop_is_real_candidate_refusal_before_fence(self):
  candidate.request_stop(None,None)
  with self.assertRaisesRegex(ValueError,'stopped'):self.origin.current()
 def test_unproven_retirement_and_foreign_self_refuse(self):
  with self.assertRaisesRegex(ValueError,'unproven'):self.origin.verify_retired()
  with self.assertRaisesRegex(ValueError,'inactive'):type(self.origin).current(object())
class StaticCompatibilityTests(unittest.TestCase):
 def program(self, name, parts):
  from test_imported_linked_dart_diagnostics import bootstrap_entry_source
  text=(Path(__file__).parents[1]/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
  declaration=re.search(r"const\s+"+re.escape(name)+r"\s*=\s*'([^']*)';",text)
  self.assertIsNotNone(declaration)
  self.assertEqual(declaration.group(1),''.join('$'+part for part in parts))
  return ''.join(bootstrap_entry_source(part) for part in parts)
 def test_new_closed_program_compiles_with_one_original_pipeline(self):
  program=self.program('importedJointDartOriginalInputCustodyPrecheck',(
   '_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose','_originalParentCaptureBody',
   '_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointOriginalInputCustody',
   '_jointReadonlyCapsuleClose','_jointCapturedModulesRestore','_jointOriginalInputCustodyReply',
   '_originalParentCaptureTail','_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain'))
  self.assertLessEqual(len(program.encode()),32768);compile(program,'<input-custody-COMPILE-ONLY>','exec')
  tree=ast.parse(program)
  for name in ('_capture','_catalog','_retire','_verify','_path','_sig'):
   with self.subTest(name=name):self.assertEqual(sum(isinstance(node,ast.FunctionDef) and node.name==name for node in ast.walk(tree)),1)
  calls={node.func.attr if isinstance(node.func,ast.Attribute) else node.func.id for node in ast.walk(tree) if isinstance(node,ast.Call) and isinstance(node.func,(ast.Name,ast.Attribute))}
  self.assertFalse(calls & {'_adopt_captured_sdk_parents','_open_parent_directories','create_bootstrap','NonexecutingJobWorkspace','_stage_original_workspace','Popen'})
 def test_prior_SDK_program_bytes_unchanged(self):
  program=self.program('importedJointDartCapturedSdkReadPrecheck',(
   '_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose','_originalParentCaptureBody',
   '_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointReadonlyCapsuleClose',
   '_jointCapturedModulesRestore','_jointCapturedSdkReadReply','_originalParentCaptureTail',
   '_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain'))
  self.assertEqual(hashlib.sha256(program.encode()).hexdigest(),'38152438ee1fc8b0f7630e10007fa89952ef4845d91d44633e2f037f0189e811')

if __name__=='__main__':unittest.main()
