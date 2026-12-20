# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""PURE supplied wire only; no physical owner/kernel operation."""
import hashlib,json,unittest,builtins,os,subprocess
from unittest.mock import patch
import imported_joint_dart_diagnostics_protocol as j
k,c,r=j.kernel,j.comparison,j.reader
W={'request': '{"version":1,"scope":"imported-joint-source-diagnostics-request","diagnostics_profile":"explicit-joint-source-only-diagnostics-v1","sdk_review_request":"{\\"version\\":1,\\"scope\\":\\"imported-joint-dart-sdk-review-request\\",\\"review_profile\\":\\"explicit-joint-isolated-sdk-review-v1\\",\\"comparison_request\\":\\"{\\\\\\"version\\\\\\":1,\\\\\\"scope\\\\\\":\\\\\\"imported-joint-commit-edit-comparison-request\\\\\\",\\\\\\"comparison_profile\\\\\\":\\\\\\"explicit-joint-proposed-copy-comparison-v1\\\\\\",\\\\\\"root\\\\\\":\\\\\\"/project\\\\\\",\\\\\\"metadata_root\\\\\\":\\\\\\"/common/worktrees/owned\\\\\\",\\\\\\"common_root\\\\\\":\\\\\\"/common\\\\\\",\\\\\\"python\\\\\\":\\\\\\"/trusted/current-python\\\\\\",\\\\\\"comparison_id\\\\\\":\\\\\\"ffffffffffffffffffffffffffffffff\\\\\\",\\\\\\"commit\\\\\\":\\\\\\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\\\\\\",\\\\\\"original_destination\\\\\\":\\\\\\"/output\\\\\\",\\\\\\"original_run\\\\\\":\\\\\\"asg-self-candidate-abcdef12\\\\\\",\\\\\\"original_copy\\\\\\":\\\\\\"/output/asg-self-candidate-abcdef12/source-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\\\\\\",\\\\\\"proposed_destination\\\\\\":\\\\\\"/proposed-output\\\\\\",\\\\\\"proposed_run\\\\\\":\\\\\\"asg-self-candidate-1234abcd\\\\\\",\\\\\\"proposed_copy\\\\\\":\\\\\\"/proposed-output/asg-self-candidate-1234abcd/source-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\\\\\\",\\\\\\"copy_history_sha256\\\\\\":\\\\\\"f700aaed161af5e3d2203829a8d364ab49e3dbcb8f922ed66f30e55b03ba1a9a\\\\\\",\\\\\\"copy_request_sha256\\\\\\":\\\\\\"35dec65f665d90e519c394d7d86fdb7cc3c9976467fe75c97917b4ceb1ed0577\\\\\\",\\\\\\"copy_receipt_sha256\\\\\\":\\\\\\"a75909dcb9c1b00cc4bb477e6c336888aa897066ac18eb20e11f89aa59dba5fb\\\\\\",\\\\\\"copy_attempt_id\\\\\\":\\\\\\"11111111111111111111111111111111\\\\\\",\\\\\\"edit_history_sha256\\\\\\":\\\\\\"bd440a6f09358bf9a603681c132566d3cd5892ab225b3d4b9cd49b6ae2cd7aa6\\\\\\",\\\\\\"edit_request_sha256\\\\\\":\\\\\\"57d6daa321f5098983e999508c5055832d10bd5f88284511e6660dd6e6757b09\\\\\\",\\\\\\"edit_receipt_sha256\\\\\\":\\\\\\"3f531f29807b7dcba8f9cb99ad7a44e4eb3fd38eaeb4662a7f8dfbff6aaa704e\\\\\\",\\\\\\"edit_attempt_id\\\\\\":\\\\\\"dddddddddddddddddddddddddddddddd\\\\\\",\\\\\\"source_request_sha256\\\\\\":\\\\\\"4f97936c4483001992b454ac6da20718dc47ef544cc0d6b3d49c94def1d27871\\\\\\",\\\\\\"source_record_sha256\\\\\\":\\\\\\"963db6c9aba2898f947408d8f5c392a49581c6b27002ee21ca8e1a0e82bf02c9\\\\\\",\\\\\\"joint_context_sha256\\\\\\":\\\\\\"1e6da705d1614d4305549cca421c5d3a8a7fc686b7233ecfc19c5dc1ab26c1f7\\\\\\",\\\\\\"document_context_sha256\\\\\\":\\\\\\"3699c63935e8dccb873cee913106443d780dd336f374df17829b782386c957fe\\\\\\",\\\\\\"joint_plan_sha256\\\\\\":\\\\\\"72ce9b29df3102d501f7384979adb1c97b1be0310671b0c19da901a25ed89ed7\\\\\\",\\\\\\"joint_proposal_sha256\\\\\\":\\\\\\"a7f821e81ba81c2181137996b8cf2cdd1b5ee97209df7693b952bd968a7b5ac9\\\\\\",\\\\\\"joint_history_sha256\\\\\\":\\\\\\"199b4fbc3ec6725179bd5a4604debbbd9c01589808ccc2344f88b645af137513\\\\\\",\\\\\\"fresh_read_request_sha256\\\\\\":\\\\\\"da57efd6f17f62132cb8372b3d8194609ffbb1429993b2cf7ea4d6ad811b73e0\\\\\\",\\\\\\"fresh_read_receipt_sha256\\\\\\":\\\\\\"5b55c2d4e41e229a56d0d567a194eacf1615123a0fe898d77e51cf64a2d2a7c9\\\\\\",\\\\\\"manifest_sha256\\\\\\":\\\\\\"03125e5c0fcba39fde48158fc04a368d6c8442c7f4f9c880b8ecc7dd64842149\\\\\\",\\\\\\"original_tree\\\\\\":\\\\\\"ffffffffffffffffffffffffffffffffffffffff\\\\\\",\\\\\\"proposed_tree\\\\\\":\\\\\\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\\\\\",\\\\\\"original_fingerprint\\\\\\":\\\\\\"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff\\\\\\",\\\\\\"proposed_fingerprint\\\\\\":\\\\\\"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd\\\\\\",\\\\\\"original_files\\\\\\":2,\\\\\\"proposed_files\\\\\\":2,\\\\\\"original_directories\\\\\\":2,\\\\\\"proposed_directories\\\\\\":2,\\\\\\"original_bytes\\\\\\":1024,\\\\\\"proposed_bytes\\\\\\":949,\\\\\\"path\\\\\\":\\\\\\"lib/main.dart\\\\\\",\\\\\\"before_mode\\\\\\":\\\\\\"100644\\\\\\",\\\\\\"before_git_blob\\\\\\":\\\\\\"43a9ae1450fabd9a0890b26bd4f898f21f48a963\\\\\\",\\\\\\"before_sha256\\\\\\":\\\\\\"6790f6ab74cd451c1f38d1b8cca55c4cc4f77353cce6791af2b8bd1258bf7483\\\\\\",\\\\\\"before_byte_length\\\\\\":108,\\\\\\"after_mode\\\\\\":\\\\\\"100644\\\\\\",\\\\\\"after_git_blob\\\\\\":\\\\\\"cc1e8429f1246b0e03e839f825e77c77dea4c0e9\\\\\\",\\\\\\"after_sha256\\\\\\":\\\\\\"1125d15763357e8fe8f75b94f0aaf2a58550e7894ff31f35bd26c1cdc050d536\\\\\\",\\\\\\"after_byte_length\\\\\\":33,\\\\\\"source_verified\\\\\\":false,\\\\\\"mutation_authorized\\\\\\":false,\\\\\\"execution_authorized\\\\\\":false}\\",\\"comparison_receipt_sha256\\":\\"b40705ad2c009d1fb2d7f2656593e9e73d48d8c9ccf2111fe4cbfd9806f83c79\\",\\"sdk_root\\":\\"/sdk\\",\\"review_id\\":\\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\",\\"source_verified\\":false,\\"mutation_authorized\\":false,\\"execution_authorized\\":false}","sdk_review_receipt_sha256":"ff2479db73d38fe7539a94b75db1349b97bd25dd76e489e0dddf32b957168844","sdk_identity":"{\\"root\\":\\"/sdk\\",\\"version\\":\\"3.12.0\\",\\"runtime_sha256\\":\\"1111111111111111111111111111111111111111111111111111111111111111\\",\\"analyzer_sha256\\":\\"2222222222222222222222222222222222222222222222222222222222222222\\",\\"library_manifest_sha256\\":\\"3333333333333333333333333333333333333333333333333333333333333333\\",\\"library_files\\":1,\\"library_bytes\\":0}","replacement":"String greeting() => \'Reviewed\';\\n","run_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","source_verified":false,"project_verified":false,"mutation_authorized":false,"execution_authorized":false}', 'binding': {'version': 1, 'scope': 'imported-joint-source-only-diagnostics', 'diagnostics_profile': 'explicit-joint-source-only-diagnostics-v1', 'request_sha256': '77414362e9f0ec82e1804f57cbe34bc9ad82a40184032162392d6602260ece45', 'run_id': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'sdk_review_request_sha256': '9bae83a5a188f1be442989eb55b0d9805cd83e0acab3bc95fcd2706ac0d76b01', 'sdk_review_receipt_sha256': 'ff2479db73d38fe7539a94b75db1349b97bd25dd76e489e0dddf32b957168844', 'comparison_request_sha256': '2b3dc3350a6bd9e92935089e7a8216207b771f9ca51e704252bb6ab18e53153a', 'comparison_receipt_sha256': 'b40705ad2c009d1fb2d7f2656593e9e73d48d8c9ccf2111fe4cbfd9806f83c79', 'root': '/project', 'metadata_root': '/common/worktrees/owned', 'common_root': '/common', 'python': '/trusted/current-python', 'original_copy': '/output/asg-self-candidate-abcdef12/source-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', 'proposed_copy': '/proposed-output/asg-self-candidate-1234abcd/source-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', 'copy_history_sha256': 'f700aaed161af5e3d2203829a8d364ab49e3dbcb8f922ed66f30e55b03ba1a9a', 'edit_history_sha256': 'bd440a6f09358bf9a603681c132566d3cd5892ab225b3d4b9cd49b6ae2cd7aa6', 'copy_attempt_id': '11111111111111111111111111111111', 'edit_attempt_id': 'dddddddddddddddddddddddddddddddd', 'copy_request_sha256': '35dec65f665d90e519c394d7d86fdb7cc3c9976467fe75c97917b4ceb1ed0577', 'copy_receipt_sha256': 'a75909dcb9c1b00cc4bb477e6c336888aa897066ac18eb20e11f89aa59dba5fb', 'edit_request_sha256': '57d6daa321f5098983e999508c5055832d10bd5f88284511e6660dd6e6757b09', 'edit_receipt_sha256': '3f531f29807b7dcba8f9cb99ad7a44e4eb3fd38eaeb4662a7f8dfbff6aaa704e', 'source_request_sha256': '4f97936c4483001992b454ac6da20718dc47ef544cc0d6b3d49c94def1d27871', 'source_record_sha256': '963db6c9aba2898f947408d8f5c392a49581c6b27002ee21ca8e1a0e82bf02c9', 'joint_context_sha256': '1e6da705d1614d4305549cca421c5d3a8a7fc686b7233ecfc19c5dc1ab26c1f7', 'document_context_sha256': '3699c63935e8dccb873cee913106443d780dd336f374df17829b782386c957fe', 'joint_plan_sha256': '72ce9b29df3102d501f7384979adb1c97b1be0310671b0c19da901a25ed89ed7', 'joint_proposal_sha256': 'a7f821e81ba81c2181137996b8cf2cdd1b5ee97209df7693b952bd968a7b5ac9', 'joint_history_sha256': '199b4fbc3ec6725179bd5a4604debbbd9c01589808ccc2344f88b645af137513', 'fresh_read_request_sha256': 'da57efd6f17f62132cb8372b3d8194609ffbb1429993b2cf7ea4d6ad811b73e0', 'fresh_read_receipt_sha256': '5b55c2d4e41e229a56d0d567a194eacf1615123a0fe898d77e51cf64a2d2a7c9', 'sdk_identity_sha256': 'b66c16631dfd3e8a8ead4b1d65b15b83879d93636a1f1dae29eb4cce926d448b', 'selected_path': 'lib/main.dart', 'source_sha256': '1125d15763357e8fe8f75b94f0aaf2a58550e7894ff31f35bd26c1cdc050d536'}, 'clean': '{"version":1,"scope":"imported-joint-source-only-diagnostics","diagnostics_profile":"explicit-joint-source-only-diagnostics-v1","request_sha256":"77414362e9f0ec82e1804f57cbe34bc9ad82a40184032162392d6602260ece45","run_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sdk_review_request_sha256":"9bae83a5a188f1be442989eb55b0d9805cd83e0acab3bc95fcd2706ac0d76b01","sdk_review_receipt_sha256":"ff2479db73d38fe7539a94b75db1349b97bd25dd76e489e0dddf32b957168844","comparison_request_sha256":"2b3dc3350a6bd9e92935089e7a8216207b771f9ca51e704252bb6ab18e53153a","comparison_receipt_sha256":"b40705ad2c009d1fb2d7f2656593e9e73d48d8c9ccf2111fe4cbfd9806f83c79","root":"/project","metadata_root":"/common/worktrees/owned","common_root":"/common","python":"/trusted/current-python","original_copy":"/output/asg-self-candidate-abcdef12/source-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","proposed_copy":"/proposed-output/asg-self-candidate-1234abcd/source-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","copy_history_sha256":"f700aaed161af5e3d2203829a8d364ab49e3dbcb8f922ed66f30e55b03ba1a9a","edit_history_sha256":"bd440a6f09358bf9a603681c132566d3cd5892ab225b3d4b9cd49b6ae2cd7aa6","copy_attempt_id":"11111111111111111111111111111111","edit_attempt_id":"dddddddddddddddddddddddddddddddd","copy_request_sha256":"35dec65f665d90e519c394d7d86fdb7cc3c9976467fe75c97917b4ceb1ed0577","copy_receipt_sha256":"a75909dcb9c1b00cc4bb477e6c336888aa897066ac18eb20e11f89aa59dba5fb","edit_request_sha256":"57d6daa321f5098983e999508c5055832d10bd5f88284511e6660dd6e6757b09","edit_receipt_sha256":"3f531f29807b7dcba8f9cb99ad7a44e4eb3fd38eaeb4662a7f8dfbff6aaa704e","source_request_sha256":"4f97936c4483001992b454ac6da20718dc47ef544cc0d6b3d49c94def1d27871","source_record_sha256":"963db6c9aba2898f947408d8f5c392a49581c6b27002ee21ca8e1a0e82bf02c9","joint_context_sha256":"1e6da705d1614d4305549cca421c5d3a8a7fc686b7233ecfc19c5dc1ab26c1f7","document_context_sha256":"3699c63935e8dccb873cee913106443d780dd336f374df17829b782386c957fe","joint_plan_sha256":"72ce9b29df3102d501f7384979adb1c97b1be0310671b0c19da901a25ed89ed7","joint_proposal_sha256":"a7f821e81ba81c2181137996b8cf2cdd1b5ee97209df7693b952bd968a7b5ac9","joint_history_sha256":"199b4fbc3ec6725179bd5a4604debbbd9c01589808ccc2344f88b645af137513","fresh_read_request_sha256":"da57efd6f17f62132cb8372b3d8194609ffbb1429993b2cf7ea4d6ad811b73e0","fresh_read_receipt_sha256":"5b55c2d4e41e229a56d0d567a194eacf1615123a0fe898d77e51cf64a2d2a7c9","sdk_identity_sha256":"b66c16631dfd3e8a8ead4b1d65b15b83879d93636a1f1dae29eb4cce926d448b","selected_path":"lib/main.dart","source_sha256":"1125d15763357e8fe8f75b94f0aaf2a58550e7894ff31f35bd26c1cdc050d536","status":"clean","reason":null,"protocol_version":"1.40.1","diagnostics":[],"source_verified":false,"project_verified":false,"mutation_authorized":false,"execution_authorized":false,"recorded_at":"2026-12-17T00:00:00.000Z"}', 'sdk_identity': '{"root":"/sdk","version":"3.12.0","runtime_sha256":"1111111111111111111111111111111111111111111111111111111111111111","analyzer_sha256":"2222222222222222222222222222222222222222222222222222222222222222","library_manifest_sha256":"3333333333333333333333333333333333333333333333333333333333333333","library_files":1,"library_bytes":0}'}

def with_proposed_blob(raw, blob):
 data=json.loads(raw)
 review=json.loads(data['sdk_review_request'])
 compared=json.loads(review['comparison_request'])
 compared['after_git_blob']=blob
 review['comparison_request']=r.canonical(compared)
 data['sdk_review_request']=r.canonical(review)
 return r.canonical(data)

class Tests(unittest.TestCase):
 def parse(self,raw=None):return j.request(raw or W['request'])
 def test_actual_dart_fullwire_binding_exact(self):
  d,v,p,s=self.parse();self.assertEqual(j.binding(d,v,p,j.sha(W['request'])),W['binding']);self.assertEqual(r.canonical(d),W['request'])
 def test_replacement_needs_its_git_blob_id(self):
  data,_,compared,_=self.parse()
  selected=data['replacement'].encode('utf-8')
  for blob in ('f'*40,hashlib.sha1(selected).hexdigest()):
   with self.subTest(blob=blob):
    raw=with_proposed_blob(W['request'],blob)
    # The SDK-only parser has no replacement bytes to check.
    _,nested=k.joint_sdk_review_request(json.loads(raw)['sdk_review_request'],c,r)
    self.assertEqual(nested,{**compared,'after_git_blob':blob})
    with self.assertRaisesRegex(ValueError,'selected git blob'):self.parse(raw)
 def test_every_request_field_mutation_refuses(self):
  d=json.loads(W['request'])
  for key,value in d.items():
   with self.subTest(key=key):
    changed=dict(d);changed[key]=value+1 if type(value) is int else value+'-mutated' if type(value) is str else True
    with self.assertRaises((ValueError,UnicodeError)):self.parse(r.canonical(changed))
 def test_support_v2_legacy_and_duplicates_refuse(self):
  d=json.loads(W['request'])
  for change in ({'version':2},{'scope':'imported-linked-dart-diagnostics-request'},{'support_manifest':'{}'},{'version':True}):
   with self.assertRaises(ValueError):self.parse(r.canonical({**d,**change}))
  with self.assertRaises(ValueError):self.parse('{"version":1,'+W['request'][1:])
 def test_nested_sdk_identity_and_replacement_refuse(self):
  d=json.loads(W['request'])
  for key in ('sdk_review_request','sdk_identity'):
   nested=json.loads(d[key])
   for n in nested:
    changed=dict(nested);changed[n]=None
    with self.subTest(key=key,n=n),self.assertRaises((ValueError,TypeError,KeyError)):
     self.parse(r.canonical({**d,key:r.canonical(changed)}))
 def test_refusal_bytes_match_dart(self):
  d,v,p,_=self.parse()
  digest=j.sha(W['request'])
  with patch.object(r,'timestamp',lambda:'2026-12-17T00:00:00.000Z'):
   frames=[r.canonical(j.refusal(d,v,p,digest,reason))
           for reason in sorted(k.REFUSAL_REASONS)]
  self.assertEqual(len(frames),12)
  wire='\n'.join(frames).encode('utf-8')
  self.assertEqual(hashlib.sha256(wire).hexdigest(),
                   '00d5b0490f0c3a5c993b40efc881e43f05dcae916176a425c54a3f7ab74a3752')
 def test_no_io_on_full_request_and_all_refusals(self):
  def forbidden(*a,**kw):raise AssertionError('forbidden I/O')
  with patch.object(builtins,'open',forbidden),patch.object(os,'open',forbidden),patch.object(subprocess,'Popen',forbidden):
   d,v,p,s=self.parse()
   for reason in sorted(k.REFUSAL_REASONS):
    value=j.refusal(d,v,p,j.sha(W['request']),reason)
    self.assertEqual(value['status'],'stopped' if reason=='stopped' else 'unavailable');self.assertEqual(value['diagnostics'],[])
    self.assertTrue(all(value[f] is False for f in j.FLAGS))

class CompletedTests(unittest.TestCase):
 parse=Tests.parse
 def row(self,**kw):return dict(severity='WARNING',type='STATIC_WARNING',code='unused_local_variable',message='fixed supplied warning',offset=0,length=1,line=1,column=1,**kw)
 def build(self,status,rows):
  d,v,p,s=self.parse()
  with patch.object(r,'timestamp',lambda:'2026-12-17T00:00:00.000Z'):
   return j.completed(d,v,p,j.sha(W['request']),status=status,diagnostics=rows)
 def test_completed_unicode_wire_matches_dart(self):
  row=self.row()
  row['message']='é😀\n"quoted"'
  wire=r.canonical(self.build('issues',[row])).encode('utf-8')
  self.assertEqual(len(wire),3008)
  self.assertEqual(hashlib.sha256(wire).hexdigest(),
                   '6f2ed74729be861fde20dbd1f6d386c9ae01dbfae40a8583d6febf50114f2708')
 def test_completed_positive_and_immutable_snapshot(self):
  for status,rows in [('clean',[]),('issues',[self.row()]),('incomplete',[{**self.row(),'code':'uri_does_not_exist'}])]:
   value=self.build(status,rows);self.assertEqual(value['status'],status)
   self.assertTrue(all(value[f] is False for f in j.FLAGS))
   if rows:rows[0]['message']='caller changed';self.assertEqual(value['diagnostics'][0]['message'],'fixed supplied warning')
 def test_completed_has_no_io(self):
  def forbidden(*a,**kw):raise AssertionError('forbidden I/O')
  with patch.object(builtins,'open',forbidden),patch.object(os,'open',forbidden),patch.object(subprocess,'Popen',forbidden):
   for status,rows in [('clean',[]),('issues',[self.row()]),('incomplete',[{**self.row(),'code':'uri_missing'}])]:self.build(status,rows)
 def test_each_finding_field_negative(self):
  mutations={'severity':'FATAL','type':'lower','code':'UPPER','message':'','offset':-1,'length':999999,'line':0,'column':True}
  for key,value in mutations.items():
   with self.subTest(key=key),self.assertRaises(ValueError):self.build('issues',[{**self.row(),key:value}])
  for row in [{**self.row(),'extra':1},{k:v for k,v in self.row().items() if k!='type'},dict(reversed(list(self.row().items())))]:
   with self.assertRaises(ValueError):self.build('issues',[row])
 def test_status_count_range_and_unicode_bounds(self):
  for status,rows in [('clean',[self.row()]),('issues',[]),('incomplete',[self.row()]),('issues',[{**self.row(),'code':'uri_missing'}]),('stopped',[]),('issues',[self.row()]*101)]:
   with self.assertRaises(ValueError):self.build(status,rows)
  for message in ['x'*2049,'\ud800','nul\0text','😀'*1025]:
   with self.assertRaises((ValueError,UnicodeError)):self.build('issues',[{**self.row(),'message':message}])
  self.build('issues',[{**self.row(),'message':'😀'*1024}])
 def test_complete_result_utf8_limit_below_finding_count_limit(self):
  limit = 32768
  rows = [{**self.row(), 'message': 'é'} for _ in range(16)]
  # Fill the remaining wire budget after the complete metadata is encoded.
  initial = r.canonical(self.build('issues', rows)).encode('utf-8')
  pairs, extra = divmod(limit - len(initial), 2 * len(rows))
  for row in rows:
   row['message'] += 'é' * pairs
  rows[-1]['message'] += 'x' * extra
  result = self.build('issues', rows)
  self.assertEqual(len(r.canonical(result).encode('utf-8')), limit)
  self.assertEqual(result['diagnostics'], rows)

  rows[-1]['message'] += 'x'
  overflow = r.canonical({**result, 'diagnostics': rows})
  self.assertLess(len(overflow), limit)
  self.assertEqual(len(overflow.encode('utf-8')), limit + 1)
  with self.assertRaisesRegex(ValueError, 'result bound'):
   self.build('issues', rows)

  d, v, p, _ = self.parse()
  refusal = j.refusal(d, v, p, j.sha(W['request']), 'output_limit')
  self.assertEqual(refusal['status'], 'unavailable')
  self.assertEqual(refusal['reason'], 'output_limit')
  self.assertIsNone(refusal['protocol_version'])
  self.assertEqual(refusal['diagnostics'], [])
  self.assertEqual(refusal['request_sha256'], result['request_sha256'])
  self.assertTrue(all(refusal[flag] is False for flag in j.FLAGS))

 def test_finding_coordinates_across_mixed_line_endings(self):
  data = json.loads(W['request'])
  review = json.loads(data['sdk_review_request'])
  compared = json.loads(review['comparison_request'])
  text = '😀A\r\n\nB\rC\n'
  encoded = text.encode('utf-8')
  compared['proposed_bytes'] += len(encoded) - compared['after_byte_length']
  compared['after_byte_length'] = len(encoded)
  compared['after_sha256'] = j.sha(text)
  header = b'blob ' + str(len(encoded)).encode('ascii') + b'\0'
  compared['after_git_blob'] = hashlib.sha1(header + encoded).hexdigest()
  review['comparison_request'] = r.canonical(compared)
  data['sdk_review_request'] = r.canonical(review)
  data['replacement'] = text
  raw = r.canonical(data)
  d, v, p, _ = self.parse(raw)

  def finding(offset, line, column):
   return {**self.row(), 'offset':offset, 'length':0, 'line':line, 'column':column}

  def complete(rows):
   return j.completed(d, v, p, j.sha(raw), status='issues', diagnostics=rows)

  valid = [finding(*position) for position in [
   (10,5,1), (4,1,5), (1,1,2), (8,4,1), (2,1,3), (5,2,1), (6,3,1), (0,1,1),
  ]]
  self.assertEqual(complete(valid)['diagnostics'], valid)
  for position in [
   (0,2,1), (0,1,2), (1,1,1), (2,1,2), (4,2,1), (5,1,6), (8,3,3), (10,4,3),
  ]:
   with self.subTest(position=position), self.assertRaises(ValueError):
    complete([*valid, finding(*position)])

 def test_utf16_source_offsets_and_full_output_bound(self):
  d,v,p,s=self.parse();d={**d,'replacement':'😀'}
  value=j.completed(d,v,p,'a'*64,status='issues',diagnostics=[{**self.row(),'offset':1,'column':2,'length':1}])
  self.assertEqual(value['diagnostics'][0]['offset'],1)
  with self.assertRaises(ValueError):j.completed(d,v,p,'a'*64,status='issues',diagnostics=[{**self.row(),'offset':2,'column':3,'length':1}])
  with self.assertRaises(ValueError):self.build('issues',[{**self.row(),'message':'x'*2048}]*100)

if __name__=='__main__':unittest.main()
