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
import test_original_joint_captured_precheck as captured
from test_imported_joint_dart_diagnostics_protocol import W, with_proposed_blob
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

 def joint_wire(self, path, body=None):
  data=json.loads(W['request'])
  review=json.loads(data['sdk_review_request'])
  compared=json.loads(review['comparison_request'])
  compared['path']=path
  if body is not None:
   data['replacement']=body
   selected=body.encode('utf-8')
   compared['after_byte_length']=len(selected)
   compared['after_sha256']=hashlib.sha256(selected).hexdigest()
   compared['after_git_blob']=hashlib.sha1(b'blob '+str(len(selected)).encode()+b'\0'+selected).hexdigest()
   compared['proposed_bytes']=compared['original_bytes']-compared['before_byte_length']+len(selected)
  review['comparison_request']=r.canonical(compared)
  data['sdk_review_request']=r.canonical(review)
  return r.canonical(data)

 def nested_layouts(self):
  deepest='lib/'+'d/'*14+'leaf.dart'
  longest='test/'+'/'.join(['a'*124]*4)+'/xx.dart'
  self.assertEqual(len(longest),512)
  return [('test/unit/value_test.dart','// café 😀\r\n'),
                    ('lib/src/value.dart',''),(deepest,'x'*16384),(longest,'// x')]

 def test_captured_precheck_restores_modules_for_nested_layouts(self):
  for path,body in self.nested_layouts():
   raw=self.joint_wire(path,body)
   # Replace only supplied request data. Keep the four captured modules intact.
   with patch.object(captured,'W',{**captured.W,'request':raw}), \
        patch.object(captured,'sources',{**captured.sources,'request.json':raw}):
    for mode in ('success','candidate-stop','post-load-revocation'):
     with self.subTest(path=path,mode=mode):
      result=captured.run_case(mode)
      self.assertTrue(result['previous_keys_restored'])
      self.assertEqual(result['effects'],0)

 def test_nested_source_only_layout_keeps_bytes_path_and_parent_order(self):
  for path,body in self.nested_layouts():
   with self.subTest(path=path):
    raw=self.joint_wire(path,body)
    data,reviewed,compared,_=k.joint_diagnostics_request(raw,c,r)
    binding=k.joint_diagnostics_binding(data,reviewed,compared,hashlib.sha256(raw.encode()).hexdigest())
    self.assertEqual(binding['selected_path'],path)
    self.assertEqual(self.run_request(raw),data['sdk_review_request'])
    files,dirs=k._workspace_source_layout(path,body.encode('utf-8'))
    self.assertEqual(files,{path:body.encode('utf-8')})
    self.assertEqual(hashlib.sha256(files[path]).hexdigest(),binding['source_sha256'])
    with self.assertRaises(TypeError):files[path]=b'replaced'
    expected=[b'source']
    for part in path.split('/')[:-1]:expected.append(expected[-1]+b'/'+part.encode('ascii'))
    self.assertEqual(dirs,tuple(expected))

 def test_joint_snapshot_refuses_changed_or_legacy_layout_before_effects(self):
  raw=self.joint_wire('test/unit/selected.dart')
  text=json.loads(raw)['replacement'].encode('utf-8')
  expected={'test/unit/selected.dart':text}
  dirs=(b'source',b'source/test',b'source/test/unit')
  for files,parents in [({'lib/main.dart':text},(b'source',b'source/lib')),
                        ({**expected,'test/peer.dart':b''},dirs),
                        ({'test/unit/selected.dart':text+b'x'},dirs),
                        (expected,dirs[1:]),(expected,dirs[::-1]),
                        (expected,(dirs[0],b'source/lib',dirs[2]))]:
   with self.subTest(paths=tuple(files),parents=parents),patch.object(
        k,'_workspace_source_layout',return_value=(files,parents)):
    with self.assertRaisesRegex(ValueError,'snapshot_joint_layout'):self.run_request(raw)

 def test_stale_or_character_length_blob_refuses_before_layout(self):
  body='// café 😀\r\n'
  valid=self.joint_wire('test/unit/value_test.dart',body)
  _,_,previous,_=k.joint_diagnostics_request(W['request'],c,r)
  wrong_length=hashlib.sha1(b'blob '+str(len(body)).encode()+b'\0'+body.encode('utf-8')).hexdigest()
  for blob in (previous['after_git_blob'],wrong_length):
   raw=with_proposed_blob(valid,blob)
   with self.subTest(blob=blob),patch.object(k,'_workspace_source_layout',wraps=k._workspace_source_layout) as layout:
    # run_request recomputes the digest for this exact canonical request.
    with self.assertRaisesRegex(ValueError,'selected git blob'):self.run_request(raw)
    layout.assert_not_called()
   with patch.object(captured,'W',{**captured.W,'request':raw}), \
        patch.object(captured,'sources',{**captured.sources,'request.json':raw}):
    result=captured.run_case('blob-mismatch')
    self.assertTrue(result['previous_keys_restored'])
    self.assertEqual(result['effects'],0)

 def test_joint_selection_limits_and_outer_digest_precede_layout(self):
  with patch.object(k,'_workspace_source_layout',side_effect=AssertionError('premature layout')):
   for path in ('lib/../else.dart','lib//else.dart','test/data.txt','bin/a.dart',
                'lib/'+'d/'*15+'a.dart','test/'+'x'*124+'.dart',
                'test/'+'/'.join(['a'*124]*4)+'/xxx.dart'):
    with self.subTest(path=path),self.assertRaises(ValueError):self.run_request(self.joint_wire(path))
   with self.assertRaises(ValueError):self.run_request(self.joint_wire('lib/a.dart','x'*16385))
   changed=self.joint_wire('lib/src/other.dart')
   with self.assertRaisesRegex(ValueError,'snapshot_joint_scope'):
    self.run_request(changed,digest=hashlib.sha256(W['request'].encode()).hexdigest())

 def test_legacy_support_order_and_default_source_are_preserved(self):
  for raw in LEGACY:
   data,_,compared,_=k.diagnostics_request(raw,c,r)
   selected=data['replacement'].encode('utf-8')
   support={}
   path='lib/main.dart'
   if data['version']==2:
    path=compared['path']
    support={'lib/peer.dart':b''}
   files,dirs=k._workspace_source_layout(path,selected,support)
   expected=(*support.items(),(path,selected))
   support.clear()
   self.assertEqual(tuple(files.items()),expected)
   self.assertEqual(dirs,(b'source',b'source/lib'))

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

 def test_stop_before_first_fence(self):
  candidate._stop_requested = True
  with self.assertRaisesRegex(ValueError, 'Snapshot preparation stopped'):
   self.run_request()
  self.assertEqual(self.fences, 0)

 def test_stop_at_first_fence_skips_parser_and_layout(self):
  def stop_at_fence():
   self.fence()
   candidate.request_stop(None, None)

  with patch.object(k, 'joint_diagnostics_request', wraps=k.joint_diagnostics_request) as parse, \
       patch.object(k, '_workspace_source_layout', wraps=k._workspace_source_layout) as layout:
   with self.assertRaisesRegex(ValueError, 'Snapshot preparation stopped'):
    self.run_request(fence=stop_at_fence)
   self.assertEqual((parse.call_count, layout.call_count), (0, 0))
  self.assertEqual(self.fences, 1)

 def test_stop_during_request_parse_skips_layout(self):
  parse = k.joint_diagnostics_request

  def parse_then_stop(raw, comparison, reader):
   parsed = parse(raw, comparison, reader)
   candidate.request_stop(None, None)
   return parsed

  with patch.object(k, 'joint_diagnostics_request', parse_then_stop), \
       patch.object(k, '_workspace_source_layout', wraps=k._workspace_source_layout) as layout:
   with self.assertRaisesRegex(ValueError, 'Snapshot preparation stopped'):
    self.run_request()
   self.assertEqual(layout.call_count, 0)
  self.assertEqual(self.fences, 1)

 def test_stop_at_final_fence_withholds_result(self):
  def stop_on_last_fence():
   self.fence()
   if self.fences == 2:
    candidate.request_stop(None, None)

  with self.assertRaisesRegex(ValueError, 'Snapshot preparation stopped'):
   self.run_request(fence=stop_on_last_fence)
  self.assertEqual(self.fences, 2)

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
