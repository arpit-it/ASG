# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Portable actual fixed-fragment negatives; no native/captured pipeline execution.
Normal trusted helper imports provide definitions only. Never execute full program,
module-loader fragment, parent creator, SDK acquisition, grant or physical owner.
"""
from pathlib import Path
import ast,builtins,contextlib,hashlib,io,json,os,re,sys,textwrap,time,types,unittest
from unittest.mock import patch
import imported_linked_dart_diagnostics as diagnostic
import imported_linked_commit_edit_comparison as comparison
import imported_linked_commit_copy_recheck as reader
import prepare_self_candidate as candidate
ROOT=Path(__file__).parents[1]
TEXT=(ROOT/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
def fixed_raw(name):
    if name not in ('_jointOutputInputPrelude','_jointOutputReleaseConsumer','_jointOutputCarrierUnwrap'):
        raise AssertionError('Unknown fixed raw fragment')
    rows=re.findall(r"\bconst\s+"+re.escape(name)+r"\s*=\s*r'''([\s\S]*?)''';",TEXT)
    if len(rows)!=1:raise AssertionError('Missing/duplicate exact raw fragment')
    return textwrap.dedent(rows[0])
PRELUDE_SOURCE=fixed_raw('_jointOutputInputPrelude')
PRELUDE=compile(fixed_raw('_jointOutputCarrierUnwrap')+'\n'+PRELUDE_SOURCE,'<actual-carrier-prelude-negative-only>','exec')
# Only the two PURE class definitions; none of following prelude IO is run.
CLASSES=ast.Module(body=[n for n in ast.parse(PRELUDE_SOURCE).body if isinstance(n,ast.ClassDef)],type_ignores=[])
HELPERS={};exec(compile(CLASSES,'<pure-classes-only>','exec'),HELPERS)
ExactReleaseEOF,SealedInputMetadata=HELPERS['ExactReleaseEOF'],HELPERS['SealedInputMetadata']
CONSUMER=fixed_raw('_jointOutputReleaseConsumer')
ORIGIN_NODE=next(n for n in ast.parse(CONSUMER).body if isinstance(n,ast.FunctionDef) and n.name=='_make_joint_output_release_origin')
ORIGIN_DEFINITION=ast.get_source_segment(CONSUMER,ORIGIN_NODE)

class FullProgramCompileOnlyTests(unittest.TestCase):
 def test_exact_closed_composition_compiles_once_under_existing_bound(self):
  parts=('_jointOutputCarrierUnwrap','_originalParentCapturePrefix','_jointCapturedParentStop','_jointOutputInputPrelude',
    '_jointParentPurpose','_originalParentCaptureBody','_jointCapturedModulesLoad',
    '_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointOutputReleaseConsumer',
    '_jointReadonlyCapsuleClose','_jointCapturedModulesRestore','_jointOutputReleaseReply',
    '_originalParentCaptureTail','_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain')
  literal=''.join('$'+part for part in parts)
  pattern=r"\bconst\s+importedJointDartOutputReleasePrecheck\s*=\s*'"+re.escape(literal)+r"';"
  self.assertEqual(len(re.findall(pattern,TEXT)),1)
  values=[]
  for part in parts:
   rows=re.findall(r"\bconst\s+"+re.escape(part)+r"\s*=\s*r'''([\s\S]*?)''';",TEXT)
   self.assertEqual(len(rows),1,part);values.append(rows[0])
  source=''.join(values);tree=ast.parse(source)
  compile(tree,'<full-fixed-program-COMPILE-ONLY>','exec')
  self.assertLessEqual(len(source.encode('utf-8')),32768)
  for name in ('_capture','_catalog','_retire','_verify','_path','_sig'):
   self.assertEqual(sum(isinstance(n,ast.FunctionDef) and n.name==name for n in ast.walk(tree)),1,name)
  for n in ast.walk(tree):
   if isinstance(n,ast.Call) and isinstance(n.func,ast.Attribute) and isinstance(n.func.value,ast.Name) and n.func.value.id=='os':
    self.assertNotIn(n.func.attr,{'mkdir','write','unlink','rmdir','set_blocking'})

class CarrierOrderTests(unittest.TestCase):
 def test_native_carrier_is_unwrapped_before_actual_prefix_context_parser(self):
  original='{"version":5,"scope":"reviewed-negative-label"}'
  carrier=json.dumps(dict(version=1,scope='asg-joint-original-output-input-carrier',context=original,stdin=[1,'2',0o10600,0,501,20,0,True,True]),separators=(',',':'))
  fake=types.SimpleNamespace(argv=['-c',carrier],stderr=io.StringIO(),exit=sys.exit)
  # Pure fixed-unwrapper alone; no FD metadata or original parent constructor.
  ns={'sys':fake,'json':json}
  source=fixed_raw('_jointOutputCarrierUnwrap')
  # Its fixed imports would select real sys; patch only argv/stderr for this pure test.
  with patch.object(sys,'argv',fake.argv),patch.object(sys,'stderr',fake.stderr):
   exec(compile(source,'<actual-pure-carrier-unwrapper>','exec'),ns)
   self.assertEqual(sys.argv[1],original)
  # Check actual composed order, not a mirrored admission predicate.
  self.assertIn("'$_jointOutputCarrierUnwrap$_originalParentCapturePrefix",TEXT)
  self.assertEqual(ns['_joint_output_carrier']['context'],original)

class OriginNegativeTests(unittest.TestCase):
 def setUp(self):
  self.effects=[]
  def forbidden(*a,**kw):self.effects.append(1);raise AssertionError('native/pipe/ownership IO')
  self.forbidden=forbidden
  # Only our new actor definition executes; no captured-module bodies/SDK run.
  definition=ORIGIN_DEFINITION
  modules={'imported_linked_dart_diagnostics':diagnostic,'imported_linked_commit_edit_comparison':comparison,'imported_linked_commit_copy_recheck':reader,'prepare_self_candidate':candidate}
  full='supplied negative labels';context={'request_sha256':hashlib.sha256(full.encode()).hexdigest(),'nonce':'a'*32}
  self.ns=dict(os=os,json=json,hashlib=hashlib,sys=sys,time=time,_joint_output_origin_created=False,
   _original={90:('a',),91:('b',),92:('c',)},_fds={90:(1,90),91:(1,91),92:(1,92)},
   _sources=types.MappingProxyType({'request.json':full}),_modules=modules,c=context,
   raw=json.dumps(context,ensure_ascii=False,separators=(',',':')),_nested='nested labels',
   _owner=None,_selected_sdk=None,_owner_state={},_sdk_verified=False,
   _require_joint_output_input_seal=forbidden,_snapshot_fence=forbidden,_catalog=forbidden,_sig=forbidden,_path=forbidden,_check=forbidden,
   diagnostic=diagnostic,comparison=comparison,reader=reader,candidate=candidate)
  old=candidate._stop_requested;candidate._stop_requested=False;self.addCleanup(setattr,candidate,'_stop_requested',old)
  self.stack=contextlib.ExitStack();self.addCleanup(self.stack.close)
  for name,module in modules.items():self.stack.enter_context(patch.dict(sys.modules,{'asg_snapshot_'+name:module}))
  exec(compile(definition,'<private-release-origin-definition-only>','exec'),self.ns)
  self.origin=self.ns['_make_joint_output_release_origin']()
  for obj,name in [(builtins,'open'),(os,'open'),(os,'fstat'),(os,'stat'),(os,'scandir'),(os,'read'),(os,'set_blocking'),(os,'get_inheritable'),(os,'getpid'),(os,'write'),(os,'mkdir'),(os,'unlink'),(os,'rmdir')]:self.stack.enter_context(patch.object(obj,name,forbidden))
  self.addCleanup(lambda:self.assertEqual(self.effects,[]))
 def test_factory_constructor_and_no_arguments_are_closed(self):
  with self.assertRaisesRegex(ValueError,'constructor'):type(self.origin)(object())
  with self.assertRaisesRegex(ValueError,'repeated'):self.ns['_make_joint_output_release_origin']()
  with self.assertRaises(TypeError):self.origin.read_release_once(b'{"scope":"old-receipt"}\n')
 def test_no_verified_owner_cannot_prepare_or_restart(self):
  with self.assertRaisesRegex(ValueError,'phase'):self.origin.prepare()
  with self.assertRaisesRegex(ValueError,'repeated'):self.origin.prepare()
 def test_unprepared_read_and_write_gate_never_touch_stdin_or_write(self):
  with self.assertRaisesRegex(ValueError,'release_phase'):self.origin.read_release_once()
  with self.assertRaisesRegex(ValueError,'write_gate'):self.origin.before_first_write()
  with self.assertRaisesRegex(ValueError,'no_output_phase'):self.origin.verify_no_output()
 def test_context_rebinding_fails_before_IO(self):
  self.ns['raw']='foreign'
  with self.assertRaisesRegex(ValueError,'binding'):self.origin.prepare()
 def test_nested_rebinding_fails_before_IO(self):
  self.ns['_nested']='foreign'
  with self.assertRaisesRegex(ValueError,'binding'):self.origin.prepare()
 def test_full_source_rebinding_fails_before_IO(self):
  self.ns['_sources']=types.MappingProxyType({'request.json':'foreign'})
  with self.assertRaisesRegex(ValueError,'binding'):self.origin.prepare()
 def test_equal_value_NEW_parent_epoch_refuses_before_metadata(self):
  original=self.ns['_fds'][92];self.ns['_fds'][92]=tuple(list(original))
  self.assertEqual(self.ns['_fds'][92],original);self.assertIsNot(self.ns['_fds'][92],original)
  with self.assertRaisesRegex(ValueError,'binding'):self.origin.prepare()
 def test_module_replacement_refuses_before_metadata(self):
  with patch.dict(sys.modules,{'asg_snapshot_imported_linked_commit_copy_recheck':object()}):
   with self.assertRaisesRegex(ValueError,'module'):self.origin.prepare()
 def test_helper_replacement_foreign_globals_cannot_prepare(self):
  with patch.object(diagnostic,'_joint_output_release_packet',self.forbidden):
   with self.assertRaisesRegex(ValueError,'globals'):self.origin.prepare()
 def test_real_candidate_Stop_prevents_any_pipe_change(self):
  candidate.request_stop(None,None)
  with self.assertRaisesRegex(ValueError,'stopped'):self.origin.prepare()
 def test_foreign_self_never_reaches_observation(self):
  with self.assertRaisesRegex(ValueError,'repeated'):type(self.origin).prepare(object())
 def test_private_gate_attempt_retains_before_fallible_scope(self):
  # Negative data-only state injection: received flag alone is NOT authority.
  method=self.origin.before_first_write.__func__
  cells=dict(zip(method.__code__.co_freevars,(c.cell_contents for c in method.__closure__)))
  state=cells['state'];state['received']=True
  with self.assertRaisesRegex(ValueError,'phase'):self.origin.before_first_write()
  self.assertTrue(state['gate_attempted']);self.assertTrue(state['invalidated']);self.assertFalse(state['gate_used'])
  with self.assertRaisesRegex(ValueError,'write_gate'):self.origin.before_first_write()

class PreludeNegativeTests(unittest.TestCase):
 def refuse(self,text):
  effects=[]
  def forbidden(*a,**kw):effects.append(1);raise AssertionError('native IO forbidden')
  namespace={'sys':types.SimpleNamespace(argv=['-c',text],stderr=io.StringIO(),exit=sys.exit),'os':os,'json':json,'_check':forbidden}
  with contextlib.ExitStack() as stack:
   stack.enter_context(patch.object(sys,'argv',['-c',text]))
   stack.enter_context(patch.object(sys,'stderr',io.StringIO()))
   for obj,name in [(os,'fstat'),(os,'read'),(os,'write'),(os,'get_inheritable'),(os,'set_blocking'),(builtins,'open')]:stack.enter_context(patch.object(obj,name,forbidden))
   with self.assertRaises((ValueError,TypeError,SystemExit)):exec(PRELUDE,namespace)
  self.assertEqual(effects,[])
 def fixture(self):return dict(version=1,scope='asg-joint-original-output-input-carrier',context='reviewed raw',stdin=[1,'2',0o10600,0,501,20,0,True,True])
 def test_every_carrier_field_wrong_type_or_domain_refuses_before_IO(self):
  for key,bad in [('version',True),('version',2),('scope','legacy'),('context',1),('context',''),('context','x'*8193),('stdin',{})]:
   data=self.fixture();data[key]=bad;self.refuse(json.dumps(data,separators=(',',':')))
 def test_duplicate_unknown_and_noncanonical_carrier_refuse_before_IO(self):
  text=json.dumps(self.fixture(),separators=(',',':'))
  for bad in [text[:-1]+',"version":1}',text[:-1]+',"grant":true}',json.dumps(self.fixture()),'[]',text+'x']:
   self.refuse(bad)
 def test_wrong_metadata_geometry_refuses_before_IO(self):
  for i,bad in [(0,True),(1,0),(2,0o100600),(3,2),(6,1),(7,False),(8,False)]:
   data=self.fixture();data['stdin'][i]=bad;self.refuse(json.dumps(data,separators=(',',':')))
  for bad in [[],[1]*8,[1]*10]:
   data=self.fixture();data['stdin']=bad;self.refuse(json.dumps(data,separators=(',',':')))

class ByteMetadataTests(unittest.TestCase):
 def setUp(self):
  self.stack=[]
  def forbidden(*a,**kw):raise AssertionError('IO forbidden')
  for obj,name in [(builtins,'open'),(os,'read'),(os,'write'),(os,'fstat'),(os,'set_blocking'),(os,'mkdir')]:
   p=patch.object(obj,name,forbidden);p.start();self.addCleanup(p.stop)
 def test_exact_prefix_is_NOT_complete_until_EOF(self):
  c=ExactReleaseEOF(b'packet\n');c.feed(b'packet\n');self.assertFalse(c.complete);c.eof();self.assertTrue(c.complete)
 def test_exact_plus_extra_same_chunk_refused(self):
  c=ExactReleaseEOF(b'packet\n')
  with self.assertRaisesRegex(ValueError,'trailing'):c.feed(b'packet\nx')
  with self.assertRaises(ValueError):c.eof()
 def test_extra_after_exact_prefix_refused(self):
  c=ExactReleaseEOF(b'packet\n');c.feed(b'packet\n')
  with self.assertRaisesRegex(ValueError,'trailing'):c.feed(b'x')
  self.assertFalse(c.complete)
 def test_every_premature_EOF_refuses(self):
  for n in range(7):
   c=ExactReleaseEOF(b'packet\n')
   if n:c.feed(b'packet\n'[:n])
   with self.assertRaises(ValueError):c.eof()
 def test_Stop_or_timeout_while_waiting_EOF_cannot_complete(self):
  for reason in ['Stop','deadline']:
   c=ExactReleaseEOF(b'packet\n');c.feed(b'packet\n');c.cancel()
   with self.assertRaises(ValueError):c.eof()
   self.assertFalse(c.complete,reason)
 def test_after_EOF_is_one_use(self):
  c=ExactReleaseEOF(b'packet\n');c.feed(b'packet\n');c.eof()
  with self.assertRaises(ValueError):c.eof()
 def test_wrong_prefix_never_accepted(self):
  c=ExactReleaseEOF(b'packet\n')
  with self.assertRaises(ValueError):c.feed(b'other')
 def test_observed_Darwin_anonymous_pipe_LINKS0_shape_and_wronglink_refusal(self):
  # Owner-measured values are fixed DATA only, never an FD/issuer/epoch positive.
  native=(0,3154613860126125859,4528,0,501,20,0,True,True)
  seal=SealedInputMetadata(native);seal.check(native)
  wrong=native[:3]+(1,)+native[4:]
  with self.assertRaisesRegex(ValueError,'changed'):seal.check(wrong)
  with self.assertRaisesRegex(ValueError,'seal'):SealedInputMetadata(wrong)
 def test_native_unsigned_decimal_inode_highbit_is_lossless_and_exact(self):
  native_signed=-4290146879485690366
  unsigned=14156597194223861250
  self.assertEqual(native_signed+(1<<64),unsigned)
  wire=[0,str(unsigned),4528,0,501,20,0,True,True]
  seal=SealedInputMetadata.from_native(wire)
  seal.check((0,unsigned,4528,0,501,20,0,True,True))
  wrong=list(seal.expected);wrong[1]=native_signed
  with self.assertRaises(ValueError):seal.check(tuple(wrong))
  for bad in [native_signed,2,True,'-1','+1','01',' 1','1 ','1.0','1e1','0',
      '18446744073709551616','9'*21,'','１２','0x10']:
   altered=list(wire);altered[1]=bad
   with self.assertRaises(ValueError):SealedInputMetadata.from_native(altered)
  for value in ['1','9223372036854775808','18446744073709551615']:
   changed=list(wire);changed[1]=value
   self.assertEqual(SealedInputMetadata.from_native(changed).expected[1],int(value))
 def test_pipe_metadata_refuses_wrong_type_access_flags_and_each_field(self):
  value=(1,2,0o10600,0,501,20,0,True,True);seal=SealedInputMetadata(value);seal.check(value)
  for i in range(9):
   changed=list(value);changed[i]=not value[i] if type(value[i]) is bool else value[i]+1
   with self.assertRaises(ValueError):seal.check(tuple(changed))
  for i,v in [(1,0),(2,0o100600),(3,2),(6,1),(7,False),(8,False)]:
   changed=list(value);changed[i]=v
   with self.assertRaises(ValueError):SealedInputMetadata(tuple(changed))


# Pure synthetic policy consistency only; NEVER native ownership or output authority.
from dataclasses import replace
import ast,builtins,contextlib,hashlib,json,os,stat,subprocess,types,unittest
from unittest.mock import patch
from imported_linked_dart_diagnostics import (_JOINT_OUTPUT_CAPTURED_FILES as FILES,_JointOutputHeldObservation as Held,_JointOutputRoleSnapshot as Snapshot,_JointOutputRoleCompatibility as OutputRolePolicy,_JointOutputReleaseMatcher as ReleaseMatcher,_JointOutputPolicyRefusal as Refusal,_joint_output_release_packet as release_packet)

NONCE='a'*32;STAGE='stage-parent-'+NONCE

def signature(inode,mode=stat.S_IFDIR|0o700,size=96,clock=100):return (1,inode,mode,2,size,clock,clock+1,501,20)
def original():
 parents=(Held(signature(10),'/owned/transport-abcdef12'),Held(signature(11),'/owned/workspace-parent-abcdef12'),Held(signature(12),'/owned/workspace-parent-abcdef12/'+STAGE))
 sources=tuple((name,(1,100+i,stat.S_IFREG|0o600,1,10,100,101,501,20)) for i,name in enumerate(FILES))
 return Snapshot(parents,parents[2].signature,sources,FILES,(STAGE,),())
def packet():return release_packet(pid=111,nonce=NONCE,context_sha256='b'*64,request_sha256='c'*64,staging_identity=(1,12))
def policy():return OutputRolePolicy(original(),packet())
def stage(o,stamp):
 p=o.parents;return replace(o,parents=p[:2]+(replace(p[2],signature=stamp),),stage_entry=stamp)
def lifecycle(p,halt=None):
 o=p.original;p.accept_release(packet());p.begin_create(o)
 child=Held(signature(200),o.parents[2].path+'/'+p.child_name)
 created=replace(stage(o,signature(12,size=128,clock=110)),stage_catalog=(p.child_name,),child=child,child_entry=child.signature)
 p.ack_created(created)
 if halt=='created':return created
 p.begin_marker(created)
 marker=Held((1,201,stat.S_IFREG|0o600,1,0,120,121,501,20),child.path+'/marker')
 child2=replace(child,signature=signature(200,size=128,clock=120))
 live=replace(created,child=child2,child_entry=child2.signature,child_catalog=('marker',),marker=marker,marker_entry=marker.signature)
 p.ack_marker(live);p.begin_write(live)
 marker2=replace(marker,signature=(1,201,stat.S_IFREG|0o600,1,len(p.body),130,131,501,20))
 written=replace(live,marker=marker2,marker_entry=marker2.signature)
 p.ack_written(written)
 if halt=='written':return written
 p.readback(written,p.body);p.begin_unlink(written)
 child3=replace(child2,signature=signature(200,size=96,clock=140))
 unlinked=replace(written,child=child3,child_entry=child3.signature,child_catalog=(),marker=None,marker_entry=None)
 p.ack_unlinked(unlinked);p.begin_remove(unlinked)
 removed=replace(stage(o,signature(12,size=96,clock=150)),stage_catalog=(),child=None,child_entry=None)
 p.ack_removed(removed)
 return created,live,written,unlinked,removed

class Scan:
 def __init__(self,names):self.names=names
 def __iter__(self):return iter(types.SimpleNamespace(name=n) for n in self.names)
 def close(self):pass

def legacy_factory():
 # Only exact OLD inline guard definitions are run against pure observations.
 text=(ROOT/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
 import re
 match=re.search(r"const\s+_originalParentCapturePrefix\s*=\s*r'''(.*?)''';",text,re.DOTALL)
 prefix=match.group(1);tree=ast.parse(prefix+' pass\nexcept BaseException:pass\n')
 selected=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ('_check','_sig','_path','_parents','_catalog','_verify')]
 code=compile(ast.Module(body=selected,type_ignores=[]),'<actual-old-guards-PURE-OBSERVATIONS>','exec')
 def verify(observed):
  o=original()
  def info(sig):return types.SimpleNamespace(**dict(zip(('st_dev','st_ino','st_mode','st_nlink','st_size','st_mtime_ns','st_ctime_ns','st_uid','st_gid'),sig)))
  def observe_stat(name,*,dir_fd,follow_symlinks):return info(observed.stage_entry if dir_fd==91 else dict(observed.source_entries)[name])
  fake_os=types.SimpleNamespace(fstat=lambda fd:info(observed.parents[fd-90].signature),get_inheritable=lambda fd:observed.parents[fd-90].inheritable,
    stat=observe_stat,scandir=lambda fd:Scan((observed.transport_catalog,observed.workspace_catalog,observed.stage_catalog)[fd-90]))
  fake_fcntl=types.SimpleNamespace(F_GETPATH=50,fcntl=lambda fd,*args:observed.parents[fd-90].path.encode()+b'\0'*1024)
  ns=dict(os=fake_os,fcntl=fake_fcntl,time=types.SimpleNamespace(monotonic=lambda:0),_stopped=False,_uncertain=False,_deadline=1,
    _original={90+i:p.signature for i,p in enumerate(o.parents)},c=dict(root=o.parents[0].path,workspace_root=o.parents[1].path,staging_root=o.parents[2].path),
    _captured=dict(o.source_entries),_stage_name=STAGE,_names=FILES[:-1])
  exec(code,ns)
  try:ns['_verify']()
  except ValueError:return False
  return True
 return verify

class ReleaseTests(unittest.TestCase):
 def test_exact_chunks_once_and_no_receipt_promotion(self):
  data=packet()
  for split in range(1,len(data)):
   m=ReleaseMatcher(data);self.assertFalse(m.feed(data[:split]));self.assertTrue(m.feed(data[split:]));m.eof()
   with self.assertRaises(Refusal):m.feed(data)
  for bad in (b'{}\n',b'{"scope":"asg-linked-staging-parent-release"}\n',b'{"scope":"asg-joint-original-input-custody-precheck"}\n',data+b'x'):
   m=ReleaseMatcher(data)
   with self.assertRaises(Refusal):m.feed(bad)
   self.assertTrue(m.failed);self.assertFalse(m.complete)
 def test_every_release_field_and_order_binding(self):
  d=json.loads(packet())
  for key,value in d.items():
   changed={**d,key:value+1 if type(value)is int else [1,999] if isinstance(value,list) else value+'x'}
   m=ReleaseMatcher(packet())
   with self.subTest(key=key),self.assertRaises(Refusal):m.feed((json.dumps(changed,separators=(',',':'))+'\n').encode())
  for bad in ((json.dumps(d)+'\n').encode(),(json.dumps(dict(reversed(list(d.items()))),separators=(',',':'))+'\n').encode()):
   with self.assertRaises(Refusal):ReleaseMatcher(packet()).feed(bad)
 def test_stop_eof_and_failed_prefix_stay_closed(self):
  m=ReleaseMatcher(packet());m.feed(packet()[:10])
  with self.assertRaises(Refusal):m.eof()
  with self.assertRaises(Refusal):m.feed(packet()[10:])
  m=ReleaseMatcher(packet());m.stop()
  with self.assertRaises(Refusal):m.feed(packet())
 def test_policy_cannot_begin_or_ack_before_release(self):
  for action in (lambda p:p.begin_create(p.original),lambda p:p.ack_created(p.original),lambda p:p.begin_marker(p.original)):
   with self.assertRaises(Refusal):action(policy())
 def test_malformed_packets_and_identity_labels(self):
  for data in (None,b'[]\n',b'{}\n',packet()+b' ',b'not-json'):
   with self.assertRaises(Refusal):OutputRolePolicy(original(),data)
  for fields in ({'pid':True},{'nonce':'0'*32},{'context_sha256':'x'*64},{'staging_identity':(1,0)}):
   args=dict(pid=111,nonce=NONCE,context_sha256='b'*64,request_sha256='c'*64,staging_identity=(1,12));args.update(fields)
   with self.assertRaises(Refusal):release_packet(**args)

 def test_oversize_and_replay_never_preserve_acceptance(self):
  m=ReleaseMatcher(packet())
  with self.assertRaises(Refusal):m.feed(b'x'*2048)
  self.assertEqual(m.buffer,b'');self.assertFalse(m.complete)
  p=policy();p.accept_release(packet())
  with self.assertRaises(Refusal):p.matcher.feed(packet())
  with self.assertRaises(Refusal):p.begin_create(p.original)

class RoleTests(unittest.TestCase):
 def test_synthetic_full_lifecycle_separate_ack_never_replaces_original(self):
  p=policy();before=p.original;_,_,_,_,end=lifecycle(p)
  self.assertIs(p.original,before);self.assertNotEqual(p.stage_stamp,before.parents[2].signature)
  self.assertTrue(p.retirement_compatible(end));self.assertTrue(p.accepted(end))
  # These booleans describe consistency only: no descriptor/IO/grant API exists.
  self.assertFalse(hasattr(p,'fd'));self.assertFalse(hasattr(p,'grant'))
 def test_new_default_matches_ACTUAL_old_guard_field_mutations(self):
  old=legacy_factory();o=original();cases=[o]
  for role in range(3):
   for field in range(9):
    changed=list(o.parents[role].signature);changed[field]+=1
    parents=list(o.parents);parents[role]=replace(parents[role],signature=tuple(changed));cases.append(replace(o,parents=tuple(parents)))
   parents=list(o.parents);parents[role]=replace(parents[role],path=parents[role].path+'-foreign');cases.append(replace(o,parents=tuple(parents)))
   parents=list(o.parents);parents[role]=replace(parents[role],inheritable=True);cases.append(replace(o,parents=tuple(parents)))
  for field in range(9):
   changed=list(o.stage_entry);changed[field]+=1;cases.append(replace(o,stage_entry=tuple(changed)))
  for i in range(len(FILES)):
   for field in range(9):
    rows=list(o.source_entries);sig=list(rows[i][1]);sig[field]+=1;rows[i]=(rows[i][0],tuple(sig));cases.append(replace(o,source_entries=tuple(rows)))
  for field in ('transport_catalog','workspace_catalog','stage_catalog'):
   for values in ((),('foreign',),getattr(o,field)+('foreign',)):
    cases.append(replace(o,**{field:values}))
  def forbidden(*a,**kw):raise AssertionError('real IO forbidden')
  with contextlib.ExitStack() as stack:
   for obj,name in ((builtins,'open'),(os,'open'),(os,'fstat'),(os,'stat'),(os,'scandir'),(os,'close'),(subprocess,'Popen')):stack.enter_context(patch.object(obj,name,forbidden))
   for i,observed in enumerate(cases):
    p=policy()
    try:p.verify_original(observed);accepted=True
    except Refusal:accepted=False
    with self.subTest(case=i):self.assertEqual(accepted,old(observed))
 def test_unacknowledged_stage_change_cannot_be_accepted(self):
  p=policy();p.accept_release(packet())
  with self.assertRaises(Refusal):p.current(stage(p.original,signature(12,clock=200)))
  self.assertTrue(p.invalidated)
 def test_stage_identity_or_foreign_catalog_during_creation_refuses(self):
  for change in ('identity','catalog','path','inheritable'):
   p=policy();p.accept_release(packet());p.begin_create(p.original)
   child=Held(signature(200),p.original.parents[2].path+'/'+p.child_name)
   observed=replace(stage(p.original,signature(12,clock=200)),stage_catalog=(p.child_name,),child=child,child_entry=child.signature)
   if change=='identity':observed=stage(observed,signature(999,clock=200))
   if change=='catalog':observed=replace(observed,stage_catalog=(p.child_name,'foreign'))
   if change=='path':observed=replace(observed,child=replace(child,path='/foreign'))
   if change=='inheritable':observed=replace(observed,child=replace(child,inheritable=True))
   with self.subTest(change=change),self.assertRaises(Refusal):p.ack_created(observed)
 def test_stop_known_child_can_retire_but_never_accept(self):
  p=policy();o=p.original;p.accept_release(packet());p.begin_create(o)
  child=Held(signature(200),o.parents[2].path+'/'+p.child_name)
  created=replace(stage(o,signature(12,clock=110)),stage_catalog=(p.child_name,),child=child,child_entry=child.signature)
  p.ack_created(created);p.stop();p.begin_remove(created)
  end=stage(o,signature(12,clock=150));p.ack_removed(end)
  self.assertTrue(p.retirement_compatible(end));self.assertFalse(p.accepted(end))
 def test_stop_during_unwitnessed_creation_is_sticky_unknown(self):
  p=policy();p.accept_release(packet());p.begin_create(p.original);p.stop()
  self.assertTrue(p.uncertain)
  with self.assertRaises(Refusal):p.ack_created(p.original)
  self.assertTrue(p.uncertain)
 def test_unknown_after_retirement_never_heals(self):
  p=policy();*_,end=lifecycle(p);p.unknown()
  with self.assertRaises(Refusal):p.retirement_compatible(end)
 def test_late_retirement_ack_never_changes_input_or_source_baseline(self):
  for role in (0,1):
   for field in range(9):
    p=policy();*_,end=lifecycle(p);parents=list(end.parents);stamp=list(parents[role].signature);stamp[field]+=1
    parents[role]=replace(parents[role],signature=tuple(stamp))
    with self.subTest(role=role,field=field),self.assertRaises(Refusal):p.retirement_compatible(replace(end,parents=tuple(parents)))
  for i in range(len(FILES)):
   p=policy();*_,end=lifecycle(p);entries=list(end.source_entries);stamp=list(entries[i][1]);stamp[6]+=1;entries[i]=(entries[i][0],tuple(stamp))
   with self.subTest(source=i),self.assertRaises(Refusal):p.retirement_compatible(replace(end,source_entries=tuple(entries)))
 def test_foreign_marker_or_catalog_blocks_even_cleanup(self):
  for mutation in ('link','path','entry','catalog'):
   p=policy();written=lifecycle(p,halt='written');observed=written
   if mutation=='link':
    sig=list(written.marker.signature);sig[3]=2;observed=replace(written,marker=replace(written.marker,signature=tuple(sig)),marker_entry=tuple(sig))
   elif mutation=='path':observed=replace(written,marker=replace(written.marker,path='/foreign/marker'))
   elif mutation=='entry':observed=replace(written,marker_entry=(1,999,*written.marker.signature[2:]))
   else:observed=replace(written,child_catalog=('marker','foreign'))
   with self.subTest(mutation=mutation),self.assertRaises(Refusal):p.begin_unlink(observed)
   self.assertTrue(p.uncertain)
 def test_partial_write_Stop_cannot_ack_or_clear_uncertainty(self):
  p=policy();created=lifecycle(p,halt='created');p.begin_marker(created);p.stop()
  self.assertTrue(p.uncertain)
  with self.assertRaises(Refusal):p.ack_marker(created)
  self.assertTrue(p.uncertain)
 def test_no_filesystem_or_execution_methods_in_policy_module(self):
  import imported_linked_dart_diagnostics as output_policy
  full=ast.parse(Path(output_policy.__file__).read_text())
  selected=[node for node in full.body if isinstance(node,(ast.FunctionDef,ast.ClassDef)) and (node.name.startswith('_JointOutput') or node.name.startswith('_joint_output'))]
  tree=ast.Module(body=selected,type_ignores=[])
  names={n.func.id for n in ast.walk(tree) if isinstance(n,ast.Call) and isinstance(n.func,ast.Name)}
  self.assertFalse(names & {'open','exec','eval','compile','mkdir','unlink','rmdir','Popen'})


if __name__=='__main__':unittest.main()
