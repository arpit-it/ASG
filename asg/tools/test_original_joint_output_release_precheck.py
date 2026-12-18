# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Default portable negatives; one explicit-gated real-OS helper fixture.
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



# Candidate-only factoring tests. These execute definitions/pure consistency,
# not the fixed program or a captured namespace/physical parent acquisition.
def factored_raw(name):
 if name not in ('_jointFactoredOutputInputPrelude','_jointFactoredOutputReleaseConsumer'):
  raise AssertionError('Unknown factored raw fragment')
 rows=re.findall(r"\bconst\s+"+re.escape(name)+r"\s*=\s*r'''([\s\S]*?)''';",TEXT)
 if len(rows)!=1:raise AssertionError('Missing closed factored fragment')
 return textwrap.dedent(rows[0])
FACTORED_CONSUMER=factored_raw('_jointFactoredOutputReleaseConsumer')
FACTORED_NODE=next(n for n in ast.parse(FACTORED_CONSUMER).body if isinstance(n,ast.FunctionDef) and n.name=='_make_joint_output_release_origin')
FACTORED_ORIGIN=ast.get_source_segment(FACTORED_CONSUMER,FACTORED_NODE)
class FactoredOriginNegativeTests(OriginNegativeTests):
 def setUp(self):
  with patch.dict(globals(),{'ORIGIN_DEFINITION':FACTORED_ORIGIN}):
   super().setUp()

class FactoredByteParityTests(unittest.TestCase):
 def test_real_original_kernel_EOF_matches_delivered_inline_for_every_split(self):
  for cls in (ExactReleaseEOF,diagnostic._JointOutputExactReleaseEOF):
   for split in range(8):
    value=cls(b'packet\n')
    if split:value.feed(b'packet\n'[:split])
    if split<7:value.feed(b'packet\n'[split:])
    self.assertFalse(value.complete);value.eof();self.assertTrue(value.complete)
   for suffix in (b'x',b'\n'):
    value=cls(b'packet\n');value.feed(b'packet\n')
    with self.assertRaises(ValueError):value.feed(suffix)
   value=cls(b'packet\n');value.feed(b'packet\n');value.cancel()
   with self.assertRaises(ValueError):value.eof()
 def test_helper_shape_and_foreign_namespace_refuse_without_IO(self):
  def forbidden(*a,**kw):raise AssertionError('No physical effect')
  with patch.object(os,'fstat',forbidden),patch.object(os,'open',forbidden):
   for ns,cap in (({},()),(None,()),({},[None]*24)):
    with self.assertRaises(ValueError):diagnostic._joint_output_original_bindings_current(ns,cap)
   foreign=types.FunctionType(diagnostic._joint_output_original_bindings_current.__code__,{})
   cap=[None]*24;cap[9]=(diagnostic,comparison,reader,candidate)
   with self.assertRaisesRegex(ValueError,'binding'):foreign({},tuple(cap))
 def test_new_candidate_compiles_but_has_no_route_or_enum(self):
  parts=('_jointOutputCarrierUnwrap','_originalParentCapturePrefix','_jointCapturedParentStop','_jointFactoredOutputInputPrelude',
    '_jointParentPurpose','_originalParentCaptureBody','_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind',
    '_jointCapturedSdkRead','_jointFactoredOutputReleaseConsumer','_jointReadonlyCapsuleClose','_jointCapturedModulesRestore',
    '_jointOutputReleaseReply','_originalParentCaptureTail','_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain')
  literal=''.join('$'+n for n in parts)
  self.assertRegex(TEXT,r"const importedJointDartFactoredOutputReleasePrecheck\s*=\s*'"+re.escape(literal)+"';")
  values=[]
  for n in parts:
   rows=re.findall(r"\bconst\s+"+re.escape(n)+r"\s*=\s*r'''([\s\S]*?)''';",TEXT)
   self.assertEqual(len(rows),1);values.append(rows[0])
  source=''.join(values);compile(source,'<candidate-COMPILE-ONLY>','exec')
  self.assertLessEqual(len(source.encode()),32768)
  self.assertNotIn('class ExactReleaseEOF:',factored_raw('_jointFactoredOutputInputPrelude'))

class PendingWriteCleanupPolicyTests(unittest.TestCase):
 def test_pendingwrite_Stop_is_sticky_unknown_not_cleanup_authority(self):
  p=policy();written=lifecycle(p,'written')
  # Separate fresh policy at actual pending phase, with DATA-only owned-shape row.
  pending=policy();created=lifecycle(pending,'created')
  pending.begin_marker(created)
  child=replace(created.child,signature=signature(200,size=128,clock=120))
  marker=Held((1,201,stat.S_IFREG|0o600,1,0,120,121,501,20),child.path+'/marker')
  live=replace(created,child=child,child_entry=child.signature,child_catalog=('marker',),marker=marker,marker_entry=marker.signature)
  pending.ack_marker(live);pending.begin_write(live);pending.stop()
  self.assertTrue(pending.uncertain)
  with self.assertRaises(Refusal):pending.begin_unlink(written)
  with self.assertRaises(Refusal):pending.ack_written(written)
  self.assertTrue(pending.uncertain)
 def test_knownwritten_Stop_allows_only_retirement_not_newwrite_or_acceptance(self):
  p=policy();written=lifecycle(p,'written');p.stop();self.assertFalse(p.uncertain)
  p.begin_unlink(written)
  child=replace(written.child,signature=signature(200,size=96,clock=140))
  unlinked=replace(written,child=child,child_entry=child.signature,child_catalog=(),marker=None,marker_entry=None)
  p.ack_unlinked(unlinked);p.begin_remove(unlinked)
  end=replace(stage(p.original,signature(12,size=96,clock=150)),stage_catalog=(),child=None,child_entry=None)
  p.ack_removed(end);self.assertTrue(p.retirement_compatible(end));self.assertFalse(p.accepted(end))
  with self.assertRaises(Refusal):p.begin_create(end)


# Distinct marker DATA fixtures; never relabel/cast a delivered no-output policy.
def marker_packet():return diagnostic._joint_marker_release_packet(pid=111,nonce=NONCE,context_sha256='b'*64,request_sha256='c'*64,staging_identity=(1,12))
def marker_policy():return diagnostic._joint_marker_new_policy(original(),marker_packet())
def marker_lifecycle(p,halt=None):
 o=p.original;p.accept_release(marker_packet());p.begin_create(o)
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

# Actual FULL candidate methods below: negative only, NEVER original FD/owner positive.
def marker_raw(name):
 if name not in ('_jointMarkerCarrierUnwrap','_jointMarkerProbeConsumer','_jointMarkerSnapshotBridge'):
  raise AssertionError('Unknown marker raw fragment')
 rows=re.findall(r"\bconst\s+"+re.escape(name)+r"\s*=\s*r'''([\s\S]*?)''';",TEXT)
 if len(rows)!=1:raise AssertionError('Missing marker literal')
 return textwrap.dedent(rows[0])
MARKER_SOURCE=marker_raw('_jointMarkerProbeConsumer')
MARKER_NODE=next(n for n in ast.parse(MARKER_SOURCE).body if isinstance(n,ast.FunctionDef) and n.name=='_make_joint_output_release_origin')
MARKER_DEFINITION="_joint_marker_strict_fence=_snapshot_fence\n_previous={}\n_missing=object()\n"+ast.get_source_segment(MARKER_SOURCE,MARKER_NODE)
class FullMarkerOriginNegativeTests(OriginNegativeTests):
 def setUp(self):
  closed_data = "_owner=diagnostic._JointReadonlyAcquisitionProfile()\n_owner._closed=True\n_owner.uncertain=False\n_owner._copies_matching=False\n_owner.fds={}\n_owner.scans=set()\n_owner.check=_snapshot_fence\n_owner.fence=_snapshot_fence\n"
  with patch.dict(globals(),{'ORIGIN_DEFINITION':closed_data+MARKER_DEFINITION}):
   super().setUp()
  self.ns['_joint_marker_origin']=self.origin
 def test_unprepared_read_and_write_gate_never_touch_stdin_or_write(self):
  with self.assertRaisesRegex(ValueError,'release_phase'):self.origin.read_release_once()
  with self.assertRaisesRegex(ValueError,'write_gate'):self.origin.before_first_write()
  with self.assertRaises(KeyError):self.origin.terminal_report()
 def cleanup_cells(self):
  fn=self.origin.run_marker.__func__
  return dict(zip(fn.__code__.co_freevars,(c.cell_contents for c in fn.__closure__)))
 def test_actual_cleanup_private_method_refuses_unprepared_without_metadata(self):
  cells=self.cleanup_cells()
  with self.assertRaisesRegex(ValueError,'cleanup_unprepared'):cells['cleanup_marker']()
 def test_actual_cleanup_refuses_unwitnessed_epoch_before_any_metadata_or_close(self):
  cells=self.cleanup_cells();state=cells['state'];state['creation_attempted']=True
  state['policy']=marker_policy();state['child']=(3,object())
  with self.assertRaisesRegex(ValueError,'close_epoch'):cells['cleanup_marker']()
  self.assertTrue(state['policy'].uncertain)
 def test_each_helper_rebind_refuses_before_foreign_function_is_invoked(self):
  cap=diagnostic._joint_marker_capture_bindings(self.ns)
  checked=diagnostic._joint_marker_bindings_current
  def foreign(*a,**kw):raise AssertionError('Foreign helper was called')
  for fn in cap[24]:
   with patch.object(diagnostic,fn.__name__,foreign):
    with self.assertRaisesRegex(ValueError,'helper_changed'):
     checked(self.ns,cap)
 def test_restored_binding_checks_actual_expected_slots_not_live_cached_modules(self):
  # Pure data/current-functions consistency only; no owner is made live.
  cap=diagnostic._joint_marker_capture_bindings(self.ns)
  previous=self.ns['_previous'];missing=self.ns['_missing']
  for name in cap[8]:previous['asg_snapshot_'+name]=missing
  with self.assertRaisesRegex(ValueError,'restore_slots'):
   diagnostic._joint_marker_restored_bindings_current(self.ns,cap,(previous,missing))
  for name in cap[8]:sys.modules.pop('asg_snapshot_'+name,None)
  diagnostic._joint_marker_restored_bindings_current(self.ns,cap,(previous,missing))
  with self.assertRaisesRegex(ValueError,'restore_binding'):
   diagnostic._joint_marker_restored_bindings_current(self.ns,cap,(dict(previous),missing))

 def test_private_gate_attempt_retains_before_fallible_scope(self):
  method=self.origin.before_first_write.__func__
  cells=dict(zip(method.__code__.co_freevars,(c.cell_contents for c in method.__closure__)))
  state=cells['state'];state['received']=True
  with self.assertRaisesRegex(ValueError,'phase'):self.origin.before_first_write()
  self.assertTrue(state['gate_attempted']);self.assertTrue(state['invalidated'])
  self.assertNotIn('gate_used',state) # Dead no-output-only state is not authority.
  with self.assertRaisesRegex(ValueError,'write_gate'):self.origin.before_first_write()
 def test_foreign_global_origin_refuses_before_bridge_callback(self):
  class Foreign:
   def role_fence(self):raise AssertionError('Foreign bridge callback invoked')
  self.ns['_joint_marker_origin']=Foreign()
  with self.assertRaisesRegex(ValueError,'marker_invalidated'):self.origin.prepare()
 def private_function(self,name):
  # Inspect actual private closures only; do not restore or fabricate a grant.
  seen=set();pending=[self.origin.run_marker.__func__]
  while pending:
   fn=pending.pop()
   if id(fn) in seen:continue
   seen.add(id(fn))
   if fn.__name__==name:return fn
   if fn.__closure__:
    pending.extend(c.cell_contents for c in fn.__closure__ if isinstance(c.cell_contents,types.FunctionType))
  raise AssertionError(name)
 def actual_retire_definition(self):
  rows=re.findall(r"\bconst\s+_originalParentCapturePrefix\s*=\s*r'''([\s\S]*?)''';",TEXT)
  tree=ast.parse(rows[0]+' pass\nexcept BaseException:pass\n')
  nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ('_sig','_retire')]
  self.ns['errno']=diagnostic.errno
  self.ns.setdefault('_uncertain',False)
  exec(compile(ast.Module(body=nodes,type_ignores=[]),'<actual-original-retire-definitions-only>','exec'),self.ns)
 def assert_native_return_rejected(self,returned):
  # Mocked syscall return, never a caller-supplied adoption/ownership claim.
  state=self.native_return_creating_state();before=dict(self.ns['_fds'])
  with patch.object(os,'open',lambda *a,**kw:returned),patch.object(os,'close',self.forbidden):
   with self.assertRaisesRegex(ValueError,'marker_descriptor'):self.private_function('retain_private')()
  self.assertTrue(state['policy'].uncertain);self.assertEqual(self.ns['_fds'],before)
  self.assertIsNone(state['child']);self.assertEqual(self.effects,[])
 def test_actual_pending_descriptor_shape_and_parent_collision_refuse_before_IO(self):self.assert_native_return_rejected(None)
 def test_actual_return_true_refuses(self):self.assert_native_return_rejected(True)
 def test_actual_return_false_refuses(self):self.assert_native_return_rejected(False)
 def test_actual_return_negative_refuses(self):self.assert_native_return_rejected(-1)
 def test_actual_return_zero_refuses(self):self.assert_native_return_rejected(0)
 def test_actual_return_stdin_refuses(self):self.assert_native_return_rejected(1)
 def test_actual_return_stdout_refuses(self):self.assert_native_return_rejected(2)
 def test_actual_return_float_refuses(self):self.assert_native_return_rejected(3.0)
 def test_actual_return_string_refuses(self):self.assert_native_return_rejected('3')
 def test_actual_return_transport_collision_refuses(self):self.assert_native_return_rejected(90)
 def test_actual_return_workspace_collision_refuses(self):self.assert_native_return_rejected(91)
 def test_actual_return_stage_collision_refuses(self):self.assert_native_return_rejected(92)
 def test_actual_pending_descriptor_capacity_refuses_without_sampling_or_adoption(self):
  state=self.native_return_creating_state();retain=self.private_function('retain_private')
  closure=dict(zip(retain.__code__.co_freevars,(c.cell_contents for c in retain.__closure__)))
  epochs=closure['private_epochs'];epochs.update({7:(object(),(1,7)),8:(object(),(1,8))})
  before=dict(self.ns['_fds']);retained=dict(epochs)
  with patch.object(os,'open',lambda *a,**kw:9),patch.object(os,'close',self.forbidden):
   with self.assertRaisesRegex(ValueError,'marker_descriptor'):retain()
  self.assertTrue(state['policy'].uncertain);self.assertEqual(self.ns['_fds'],before)
  self.assertEqual(epochs,retained);self.assertIsNone(state['child']);self.assertEqual(self.effects,[])
 def test_actual_retain_records_None_and_epoch_BEFORE_first_sampling_failure(self):
  state=self.native_return_creating_state();calls=[]
  def sample(fd):
   self.assertEqual(fd,3);self.assertIsNone(self.ns['_fds'][3]);self.assertEqual(state['child'][0],3)
   calls.append(fd);raise OSError('symbolic first sample refused')
  with patch.object(os,'open',lambda *a,**kw:3),patch.object(os,'fstat',sample),patch.object(os,'close',self.forbidden):
   with self.assertRaises(OSError):self.private_function('retain_private')()
  self.assertEqual(calls,[3]);self.assertIsNone(self.ns['_fds'][3])
 def test_actual_retain_Stop_retains_None_then_original_drain_never_probes_unknown(self):
  state=self.native_return_creating_state()
  def returned(*a,**kw):candidate.request_stop(0,0);return 3
  with patch.object(os,'open',returned):
   with self.assertRaisesRegex(ValueError,'stopped'):self.private_function('retain_private')()
  self.assertIsNone(self.ns['_fds'][3]);self.assertEqual(state['child'][0],3)
  self.actual_retire_definition()
  with patch.object(os,'close',self.forbidden):
   with self.assertRaisesRegex(ValueError,'closure'):self.ns['_retire'](3)
   with self.assertRaises(KeyError):self.ns['_retire'](3)
  self.assertTrue(self.ns['_uncertain']);self.assertEqual(state['child'][0],3)
 def native_return_creating_state(self):
   state=self.cleanup_cells()['state'];p=marker_policy();p.accept_release(marker_packet());p.begin_create(p.original);state['policy']=p;state['creation_attempted']=True
   return state
 def test_port_is_noarg_and_cannot_adopt_supplied_fd(self):
   self.native_return_creating_state()
   with self.assertRaises(TypeError):self.private_function('retain_private')('child',33)
   self.assertEqual(self.effects,[])
 def test_actual_return_None_retained_before_first_sample_failure(self):
   state=self.native_return_creating_state();events=[]
   def returned(*a,**kw):events.append('native-return');self.assertEqual(kw,{'dir_fd':92});return 33
   def first(fd):
    events.append('first-sample');self.assertEqual(fd,33);self.assertIsNone(self.ns['_fds'][fd]);self.assertEqual(state['child'][0],fd)
    raise OSError('symbolic identity failure')
   with patch.object(os,'open',returned),patch.object(os,'fstat',first):
    with self.assertRaises(OSError):self.private_function('retain_private')()
   self.assertEqual(events,['native-return','first-sample']);self.assertIsNone(self.ns['_fds'][33])
   with self.assertRaisesRegex(ValueError,'replay'):self.private_function('retain_private')()
 def test_Stop_at_actual_return_retains_slot_without_sampling(self):
   state=self.native_return_creating_state()
   def returned(*a,**kw):candidate.request_stop(0,0);return 33
   with patch.object(os,'open',returned):
    with self.assertRaisesRegex(ValueError,'stopped'):self.private_function('retain_private')()
   self.assertIsNone(self.ns['_fds'][33]);self.assertEqual(state['child'][0],33);self.assertEqual(self.effects,[])
 def test_foreign_original_before_open_refuses_without_IO(self):
   self.native_return_creating_state();self.ns['_joint_marker_origin']=object()
   with self.assertRaisesRegex(ValueError,'invalidated'):self.private_function('retain_private')()
   self.assertEqual(self.effects,[])
 def test_return_collision_never_samples_or_overwrites_parent(self):
   state=self.native_return_creating_state();expected=self.ns['_fds'][90]
   with patch.object(os,'open',lambda *a,**kw:90):
    with self.assertRaisesRegex(ValueError,'descriptor'):self.private_function('retain_private')()
   self.assertIs(self.ns['_fds'][90],expected);self.assertTrue(state['policy'].uncertain);self.assertEqual(self.effects,[])
 def test_fixed_child_then_marker_returns_use_distinct_private_epochs(self):
   state=self.native_return_creating_state();self.actual_retire_definition();p=state['policy'];calls=[]
   directory=types.SimpleNamespace(st_dev=1,st_ino=200,st_mode=0o40700,st_nlink=2,st_size=0,st_mtime_ns=1,st_ctime_ns=1,st_uid=501,st_gid=20)
   marker=types.SimpleNamespace(st_dev=1,st_ino=201,st_mode=0o100600,st_nlink=1,st_size=0,st_mtime_ns=1,st_ctime_ns=1,st_uid=501,st_gid=20)
   def opened(*a,**kw):calls.append((a,kw));return 33 if len(calls)==1 else 34
   with patch.object(os,'open',opened),patch.object(os,'fstat',lambda fd:directory if fd==33 else marker),patch.object(os,'get_inheritable',lambda fd:False):
    self.assertEqual(self.private_function('retain_private')(),33)
    child_slot=state['child']
    # Actual pure policy lifecycle supplies labels only, never native ownership.
    policy=marker_policy();created=marker_lifecycle(policy,'created');policy.begin_marker(created);state['policy']=policy
    self.assertEqual(self.private_function('retain_private')(),34)
    with self.assertRaisesRegex(ValueError,'replay'):self.private_function('retain_private')()
   self.assertIsNot(child_slot[1],state['marker'][1]);self.assertIs(state['child'],child_slot)
   self.assertEqual(calls[0][1],{'dir_fd':92});self.assertEqual(calls[1][1],{'dir_fd':33})
   self.assertEqual(self.ns['_fds'][33],(1,200));self.assertEqual(self.ns['_fds'][34],(1,201))
   self.assertEqual(self.effects,[])
 def test_supplied_namespace_return_flags_do_not_choose_actual_return(self):
   state=self.native_return_creating_state();self.ns['_joint_staging_return_fd']=999;self.ns['_joint_staging_return_epoch']=object();seen=[]
   def first(fd):seen.append(fd);raise OSError('symbolic first sample')
   with patch.object(os,'open',lambda *a,**kw:33),patch.object(os,'fstat',first):
    with self.assertRaises(OSError):self.private_function('retain_private')()
   self.assertEqual(seen,[33]);self.assertIsNot(state['child'][1],self.ns['_joint_staging_return_epoch']);self.assertNotIn(999,self.ns['_fds'])
 def run_after_mkdir_fault(self,stop):
   state=self.cleanup_cells()['state'];policy=marker_policy();policy.accept_release(marker_packet())
   state['policy']=policy;state['received']=True;events=[];outputs=[]
   self.ns['_stopped']=False;self.ns['_deadline']=self.ns['time'].monotonic()+30
   run=self.origin.run_marker.__func__
   cells=dict(zip(run.__code__.co_freevars,run.__closure__))
   original_binding=cells['binding'].cell_contents
   def bind():
    if outputs and not stop:raise OSError('symbolic after mkdir return')
    original_binding()
   replacements={'scope':lambda:None,'observe_role':lambda:policy.original,'binding':bind}
   for name,value in replacements.items():
    cell=cells[name];old=cell.cell_contents;cell.cell_contents=value
    self.stack.callback(setattr,cell,'cell_contents',old)
   def mkdir(*a,**kw):
    self.assertTrue(state['creation_attempted']) # BEFORE native call too.
    self.assertEqual(kw,{'dir_fd':92});events.append('mkdir');outputs.append('owned-child-symbol')
    if stop:candidate.request_stop(0,0)
   with patch.object(os,'mkdir',mkdir):
    with self.assertRaisesRegex(ValueError,'cleanup_unprepared'):self.origin.run_marker()
   self.assertTrue(state['creation_attempted']);self.assertTrue(policy.uncertain)
   self.assertEqual(outputs,['owned-child-symbol']);self.assertEqual(events,['mkdir'])
   report=diagnostic._joint_marker_terminal_report(state,policy,self.ns['_owner'],self.ns['_fds'])
   self.assertEqual(report['status'],'unknown');self.assertFalse(report['cleanup_known'])
   self.assertFalse(report['marker_retired']);self.assertEqual(report['unknown_slots'],[dict(role='child',fd=None,state='unwitnessed')])
   self.assertEqual(self.effects,[])
 def test_actual_run_failure_after_mkdir_keeps_creation_intent_and_unknown(self):
   self.run_after_mkdir_fault(False)
 def test_actual_run_Stop_after_mkdir_keeps_creation_intent_and_unknown(self):
   self.run_after_mkdir_fault(True)
 def test_reentry_during_actual_mocked_open_never_reopens_and_retains_first_return(self):
   state=self.native_return_creating_state();events=[];retain=self.private_function('retain_private')
   def opened(*a,**kw):
    events.append('open')
    with self.assertRaisesRegex(ValueError,'replay'):retain()
    return 33
   def sample(fd):
    self.assertEqual(fd,33);self.assertIsNone(self.ns['_fds'][33]);self.assertEqual(state['child'][0],33)
    events.append('sample');raise OSError('symbolic first sample fail')
   with patch.object(os,'open',opened),patch.object(os,'fstat',sample):
    with self.assertRaisesRegex(ValueError,'invalidated'):retain()
   self.assertEqual(events,['open']);self.assertTrue(state['invalidated'])
   self.assertIsNone(self.ns['_fds'][33]);self.assertEqual(state['child'][0],33);self.assertEqual(self.effects,[])
 def test_reentry_during_binding_is_sticky_before_open(self):
   state=self.native_return_creating_state();retain=self.private_function('retain_private')
   cells=dict(zip(retain.__code__.co_freevars,retain.__closure__));cell=cells['binding'];old=cell.cell_contents;events=[]
   def bind():
    events.append('binding')
    with self.assertRaisesRegex(ValueError,'replay'):retain()
    old()
   cell.cell_contents=bind
   try:
    with self.assertRaisesRegex(ValueError,'invalidated'):retain()
   finally:cell.cell_contents=old
   self.assertEqual(events,['binding']);self.assertTrue(state['invalidated']);self.assertIsNone(state['child']);self.assertEqual(self.effects,[])
 def test_scope_pure_phase_flags_and_foreign_roles(self):
   # PURE phase-data truth table; never ownership or a grant.
   owner=self.ns['_owner'];sdk=object.__new__(diagnostic.SdkAcquisition);sdk.owner=owner;owner._copies_matching=True;owner._closed=False;owner.uncertain=False
   state={'sdk_owner':owner};cap=diagnostic._joint_marker_capture_bindings(self.ns)
   cases=['valid','verified','owner','sdk','global_owner','global_sdk','state_identity','state_owner','invalidated','copies','closed','uncertain','sdk_type','sdk_owner']
   for case in cases:
    owner._copies_matching=True;owner._closed=False;owner.uncertain=False;sdk.owner=owner
    d=dict(_sdk_verified=True,owner=owner,sdk=sdk,_owner=owner,_selected_sdk=sdk,_owner_state=state,owner_state=state,owner_profile=diagnostic._JointReadonlyAcquisitionProfile,sdk_class=diagnostic.SdkAcquisition)
    state.clear();state['sdk_owner']=owner
    if case=='verified':d['_sdk_verified']=False
    elif case=='owner':d['owner']=None
    elif case=='sdk':d['sdk']=None
    elif case=='global_owner':d['_owner']=object()
    elif case=='global_sdk':d['_selected_sdk']=object()
    elif case=='state_identity':d['_owner_state']=dict(state)
    elif case=='state_owner':state['sdk_owner']=object()
    elif case=='invalidated':state['sdk_invalidated']=True
    elif case=='copies':owner._copies_matching=False
    elif case=='closed':owner._closed=True
    elif case=='uncertain':owner.uncertain=True
    elif case=='sdk_type':d['sdk']=types.SimpleNamespace(owner=owner);d['_selected_sdk']=d['sdk']
    elif case=='sdk_owner':sdk.owner=object()
    for name in ('_sdk_verified','_owner','_selected_sdk','_owner_state'):self.ns[name]=d[name]
    expected=case=='valid'
    actual=diagnostic._joint_marker_bindings_current(self.ns,cap,scope_data=(d['owner'],d['sdk'],state,d['sdk_class'],d['owner_profile']))
    with self.subTest(case=case):self.assertEqual(actual,expected)
   self.assertEqual(self.effects,[])
 def test_scope_foreign_class_selectors_refuse_without_callbacks(self):
  cap=diagnostic._joint_marker_capture_bindings(self.ns);calls=[]
  class ForeignMeta(type):
   def __instancecheck__(cls,value):calls.append('instancecheck');return True
  class Foreign(metaclass=ForeignMeta):pass
  for sdk_class,profile in ((Foreign,cap[19]),(cap[18],Foreign),(Foreign,Foreign)):
   with self.subTest(sdk_class=sdk_class,profile=profile):
    with self.assertRaisesRegex(ValueError,'marker_scope_classes'):
     diagnostic._joint_marker_bindings_current(self.ns,cap,scope_data=(object(),object(),{},sdk_class,profile))
    self.assertEqual(calls,[]);self.assertEqual(self.effects,[])
 def test_scope_equal_named_sdk_class_refuses_before_attributes(self):
  cap=diagnostic._joint_marker_capture_bindings(self.ns);calls=[]
  class Sentinel:
   def __getattribute__(self,name):calls.append(name);raise AssertionError('foreign attribute callback')
  foreign=type(cap[18].__name__,(),{})
  with self.assertRaisesRegex(ValueError,'marker_scope_classes'):
   diagnostic._joint_marker_bindings_current(self.ns,cap,scope_data=(Sentinel(),Sentinel(),{},foreign,cap[19]))
  self.assertEqual(calls,[]);self.assertEqual(self.effects,[])
 def test_actual_output_epoch_and_birth_ledger_refuse_BEFORE_sampling(self):
  cells=self.cleanup_cells();state=cells['state'];state['policy']=marker_policy()
  close=self.private_function('close_private')
  capture=dict(zip(close.__code__.co_freevars,(c.cell_contents for c in close.__closure__)))
  witness=capture['output_witness'];w=dict(zip(witness.__code__.co_freevars,(c.cell_contents for c in witness.__closure__)))
  epochs=w['private_epochs'];birth=(1,999);epoch=object()
  state['child']=(3,epoch);epochs[3]=(object(),birth);self.ns['_fds'][3]=birth
  with self.assertRaisesRegex(ValueError,'close_epoch'):witness('child')
  state['policy']=marker_policy();epochs[3]=(epoch,birth);self.ns['_fds'][3]=tuple(list(birth))
  with self.assertRaisesRegex(ValueError,'close_epoch'):witness('child')
  self.assertTrue(state['policy'].uncertain)
 def test_actual_uncertain_retire_cannot_retry_through_cleanup_or_final_drain(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   closed=[]
   original_close=os.close
   def close_fault(fd):
    if fd==3:closed.append(fd);raise OSError('symbolic child close acknowledgement unknown')
    return original_close(fd)
   self.stack.enter_context(patch.object(os,'close',close_fault))
   with self.assertRaises(OSError):self.private_function('cleanup_marker')()
   self.assertNotIn(3,self.ns['_fds']);self.assertTrue(self.ns['_uncertain'])
   before=len(events)
   with self.assertRaisesRegex(ValueError,'close_epoch'):self.private_function('cleanup_marker')()
   with self.assertRaises(KeyError):self.ns['_retire'](3)
   self.assertEqual(len(events),before);self.assertEqual(closed,[3]);self.assertTrue(p.uncertain)
  finally:self.stack.close()

 def symbolic_cleanup_rows(self, readback=False, fail_scan_close=False, stopped=True, created=False):
  """CONTROL FLOW only: no physical fd/owner; all metadata/syscalls are fakes.
  The closed profile datum has copiesMatching FALSE and SDK remains None, so it
  cannot pass normal scope/create/write. Never infer genuine ownership here.
  """
  p=marker_policy();written=marker_lifecycle(p,'created' if created else 'written')
  if readback:p.readback(written,p.body)
  if stopped:p.stop()
  cells=self.cleanup_cells();state=cells['state']
  state.update(policy=p,creation_attempted=True,marker_attempted=not created,written=0 if created else len(p.body))
  witness=self.private_function('output_witness')
  wc=dict(zip(witness.__code__.co_freevars,(c.cell_contents for c in witness.__closure__)))
  for name,fd,row in [('child',3,written.child),('marker',4,written.marker)]:
   if row is None:continue
   epoch=object();birth=row.signature[:2]
   self.ns['_fds'][fd]=birth;wc['private_epochs'][fd]=(epoch,birth);state[name]=(fd,epoch)
  self.ns['_captured']=dict(written.source_entries)
  self.ns['_names']=FILES[:-1];self.ns['_stage_name']=STAGE
  self.actual_retire_definition()
  current={'row':written};events=[];closed=set();removed={}
  def info(sig):return types.SimpleNamespace(**dict(zip(('st_dev','st_ino','st_mode','st_nlink','st_size','st_mtime_ns','st_ctime_ns','st_uid','st_gid'),sig)))
  def fstat(fd):
   if fd in closed:raise OSError(9,'symbolic closed descriptor')
   o=current['row']
   if fd in (90,91,92):return info(o.parents[fd-90].signature)
   if fd in removed:return info(removed[fd])
   return info((o.child if fd==3 else o.marker).signature)
  def stat_row(name,*,dir_fd,follow_symlinks):
   o=current['row']
   if dir_fd==90:return info(dict(o.source_entries)[name])
   if dir_fd==91:return info(o.stage_entry)
   if dir_fd==92:
    if o.child_entry is None:raise FileNotFoundError(2,'symbolic absent child entry')
    return info(o.child_entry)
   if dir_fd==3:return info(o.marker_entry)
   raise AssertionError('Unknown symbolic stat')
  def path(fd):
   o=current['row']
   return o.parents[fd-90].path if fd in (90,91,92) else (o.child if fd==3 else o.marker).path
  class ScanRows:
   def __init__(self,rows):self.rows=rows
   def __iter__(self):return iter(types.SimpleNamespace(name=n) for n in self.rows)
   def close(self):
    events.append('scan-close')
    if fail_scan_close:raise OSError('symbolic scanner close unknown')
  def scan(fd):
   o=current['row'];events.append(('scan',fd))
   return ScanRows(o.transport_catalog if fd==90 else o.workspace_catalog if fd==91 else o.stage_catalog if fd==92 else o.child_catalog)
  def unlink(name,*,dir_fd):
   self.assertEqual((name,dir_fd),('marker',3));events.append('unlink')
   o=current['row'];sig=list(o.marker.signature);sig[3]=0;removed[4]=tuple(sig)
   child=replace(o.child,signature=signature(200,size=96,clock=140))
   current['row']=replace(o,child=child,child_entry=child.signature,child_catalog=(),marker=None,marker_entry=None)
  def rmdir(name,*,dir_fd):
   self.assertEqual((name,dir_fd),(p.child_name,92));events.append('rmdir')
   o=current['row'];sig=list(o.child.signature);removed[3]=tuple(sig) # Darwin removed directory retains links2
   current['row']=replace(stage(o,signature(12,size=96,clock=150)),stage_catalog=(),child=None,child_entry=None)
  def close(fd):events.append(('close',fd));closed.add(fd)
  for name,fn in [('fstat',fstat),('stat',stat_row),('scandir',scan),('get_inheritable',lambda fd:False),('unlink',unlink),('rmdir',rmdir),('close',close)]:
   self.stack.enter_context(patch.object(os,name,fn))
  self.ns['_path']=path
  return p,state,current,events,wc['private_epochs']
 def test_actual_knowncreated_Stop_cleanup_never_creates_or_unlinks_marker(self):
  # Actual private cleanup branch with supplied rows, NOT native ownership.
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows(created=True)
   candidate.request_stop(0,0)
   self.assertTrue(candidate._stop_requested)
   self.private_function('cleanup_marker')()
   self.assertEqual(p.phase,'retired');self.assertFalse(p.uncertain)
   self.assertNotIn('unlink',events);self.assertEqual(events.count('rmdir'),1)
   self.assertIn(('close',3),events);self.assertNotIn(('close',4),events)
   self.assertFalse(p.accepted(current['row']));self.assertEqual(epochs,{})
   self.assertEqual(self.effects,[])
  finally:self.stack.close()
 def test_actual_marker_close_return_then_ACK_fault_never_retries_or_removes_child(self):
  # Mock syscall-side close completion then lost ACK; never a real FD claim.
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   original_close=os.close;attempts=[]
   def close_then_fault(fd):
    attempts.append(fd);original_close(fd)
    raise OSError('symbolic close returned but acknowledgement lost')
   self.stack.enter_context(patch.object(os,'close',close_then_fault))
   with self.assertRaises(OSError):self.private_function('cleanup_marker')()
   self.assertEqual(attempts,[4]);self.assertIn(('close',4),events)
   self.assertNotIn('rmdir',events);self.assertNotIn(4,self.ns['_fds'])
   self.assertTrue(self.ns['_uncertain']);self.assertTrue(state['unlinked'])
   before=len(events)
   with self.assertRaisesRegex(ValueError,'cleanup_unknown'):self.private_function('cleanup_marker')()
   with self.assertRaises(KeyError):self.ns['_retire'](4)
   self.assertEqual(attempts,[4]);self.assertEqual(len(events),before)
   self.assertFalse(state['finished']);self.assertEqual(self.effects,[])
  finally:self.stack.close()
 def test_actual_knownwritten_Stop_cleanup_has_no_live_or_newwrite_path(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   candidate.request_stop(None,None)
   self.private_function('cleanup_marker')()
   self.assertEqual(p.phase,'retired');self.assertFalse(p.uncertain)
   self.assertFalse(p.accepted(current['row']));self.assertEqual(epochs,{})
   self.assertEqual([e for e in events if e in ('unlink','rmdir')],['unlink','rmdir'])
   self.assertEqual([e for e in events if isinstance(e,tuple) and e[0]=='close'],[('close',4),('close',3)])
   self.assertEqual(self.effects,[]) # open/mkdir/write/_check/liveowner are forbidden.
  finally:self.stack.close()
 def test_actual_knownreadback_Stop_cleanup_has_no_live_or_newwrite_path(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows(readback=True)
   candidate.request_stop(None,None);self.private_function('cleanup_marker')()
   self.assertEqual(p.phase,'retired');self.assertFalse(p.uncertain)
   self.assertFalse(p.accepted(current['row']));self.assertEqual(epochs,{})
   self.assertEqual(self.effects,[])
  finally:self.stack.close()
 def test_actual_scanner_close_failure_is_sticky_before_any_cleanup_mutation(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows(fail_scan_close=True)
   with self.assertRaisesRegex(ValueError,'scan_close'):self.private_function('cleanup_marker')()
   self.assertTrue(p.uncertain);self.assertTrue(p.invalidated)
   self.assertNotIn('unlink',events);self.assertNotIn('rmdir',events)
   before=len(events)
   with self.assertRaisesRegex(ValueError,'cleanup_unknown'):self.private_function('cleanup_marker')()
   self.assertEqual(len(events),before);self.assertFalse(state['finished'])
   with self.assertRaises(KeyError):self.origin.terminal_report()
  finally:self.stack.close()
 def test_actual_marker_close_unknown_blocks_rmdir_and_retry_after_unlink(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   failures=[]
   def close_fault(fd):failures.append(fd);raise OSError('symbolic marker close unknown')
   self.stack.enter_context(patch.object(os,'close',close_fault))
   with self.assertRaises(OSError):self.private_function('cleanup_marker')()
   self.assertTrue(self.ns['_uncertain']);self.assertTrue(state['unlinked'])
   self.assertNotIn('rmdir',events);before=len(events)
   with self.assertRaisesRegex(ValueError,'cleanup_unknown'):self.private_function('cleanup_marker')()
   self.assertEqual(len(events),before);self.assertEqual(failures,[4])
   self.assertNotIn(4,self.ns['_fds']);self.assertFalse(state['finished'])
  finally:self.stack.close()
 def test_retired_state_requires_empty_owner_scans(self):
  try:
   owner=self.ns['_owner'];state=dict(invalidated=False,finished=True)
   diagnostic._joint_marker_retired_state(state,{},owner)
   scan=object();owner.scans.add(scan)
   with self.assertRaisesRegex(ValueError,'marker_retirement_unproven'):
    diagnostic._joint_marker_retired_state(state,{},owner)
   self.assertEqual(owner.scans,{scan})
   self.assertEqual(self.effects,[])
  finally:self.stack.close()
 def check_restored_final_role(self,*,stopped,readback=True):
  try:
   # Supplied marker and retirement rows only, never native ownership.
   _,state,_,events,_=self.symbolic_cleanup_rows(readback=readback,stopped=stopped)
   self.private_function('cleanup_marker')();state.update(finished=True,verified=readback)
   previous=self.ns['_previous'];missing=self.ns['_missing']
   for name in self.ns['_modules']:
    key='asg_snapshot_'+name;previous[key]=missing;sys.modules.pop(key,None)
   self.ns['_check']=lambda:None # Pure final clock/Stop check, no live scope.
   candidate.request_stop(None,None) # A live candidate call would now refuse.
   known=self.origin.terminal_report()
   self.assertEqual(known['status'],'stopped' if stopped else 'complete')
   self.assertTrue(known['cleanup_known']);self.assertTrue(known['owner_closed'])
   self.assertIs(known['marker_verified'],readback);self.assertTrue(known['marker_retired'])
   scan=object();owner=self.ns['_owner'];owner.scans.add(scan)
   before=list(events)
   report=self.origin.terminal_report()
   self.assertEqual((report['status'],report['reason']),('unknown','cleanup_uncertain'))
   self.assertTrue(report['uncertain'])
   for key in ('owner_closed','cleanup_known','marker_verified','marker_retired'):
    self.assertFalse(report[key],key)
   self.assertEqual(owner.scans,{scan});self.assertEqual(events,before)
   self.assertEqual(self.effects,[])
  finally:self.stack.close()
 def test_actual_restored_final_role_does_not_call_liveowner_or_scope(self):
  self.check_restored_final_role(stopped=False,readback=False)
 def test_actual_restored_verified_role_requires_empty_owner_scans(self):
  self.check_restored_final_role(stopped=False)
 def test_actual_restored_stopped_role_requires_empty_owner_scans(self):
  self.check_restored_final_role(stopped=True)

 def test_actual_removed_child_parent_entry_present_refuses_and_stays_unknown(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   original_stat=os.stat
   def present(name,*,dir_fd,follow_symlinks):
    if dir_fd==92 and current['row'].child is None:return object()
    return original_stat(name,dir_fd=dir_fd,follow_symlinks=follow_symlinks)
   self.stack.enter_context(patch.object(os,'stat',present))
   with self.assertRaisesRegex(ValueError,'child_absence'):self.private_function('cleanup_marker')()
   self.assertTrue(p.uncertain);self.assertTrue(state['removed']);self.assertNotIn(('close',3),events)
   before=len(events)
   with self.assertRaisesRegex(ValueError,'directory_unwitnessed'):self.private_function('close_private')('child')
   self.assertEqual(len(events),before)
  finally:self.stack.close()
 def test_actual_removed_child_foreign_held_identity_refuses_before_retire(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   original_fstat=os.fstat
   def foreign(fd):
    value=original_fstat(fd)
    if fd==3 and current['row'].child is None:
     value=types.SimpleNamespace(**vars(value));value.st_ino+=1
    return value
   self.stack.enter_context(patch.object(os,'fstat',foreign))
   with self.assertRaisesRegex(ValueError,'directory_identity'):self.private_function('cleanup_marker')()
   self.assertTrue(p.uncertain);self.assertNotIn(('close',3),events)
  finally:self.stack.close()
 def test_actual_unlinked_regular_marker_still_requires_zero_links(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   original_fstat=os.fstat
   def linked(fd):
    value=original_fstat(fd)
    if fd==4 and state['unlinked']:
     value=types.SimpleNamespace(**vars(value));value.st_nlink=1
    return value
   self.stack.enter_context(patch.object(os,'fstat',linked))
   with self.assertRaisesRegex(ValueError,'not_removed'):self.private_function('cleanup_marker')()
   self.assertTrue(p.uncertain);self.assertNotIn(('close',4),events);self.assertNotIn('rmdir',events)
  finally:self.stack.close()
 def test_actual_unknown_child_retirement_refuses_before_any_sampling(self):
  try:
   p,state,current,events,epochs=self.symbolic_cleanup_rows()
   p.phase='retired';p.unknown();state['removed']=True
   sampled=[]
   def forbidden(*args,**kwargs):sampled.append(True);raise AssertionError('unknown slot sampled')
   with patch.object(os,'stat',forbidden),patch.object(os,'fstat',forbidden):
    with self.assertRaisesRegex(ValueError,'directory_unwitnessed'):self.private_function('close_private')('child')
   self.assertEqual(sampled,[])
  finally:self.stack.close()

class FullMarkerPureHelperTests(unittest.TestCase):
 def test_complete_marker_path_must_fit_before_release(self):
  base=original()
  for component in ('a'*222,'Ω'*111):
   for extra in ('','x'):
    with self.subTest(multibyte=not component.isascii(),extra=extra):
     prefix=('/'+component)*4+extra
     parents=tuple(replace(row,path=prefix+row.path) for row in base.parents)
     snapshot=replace(base,parents=parents)
     staging=parents[2].path
     self.assertEqual(len(staging.encode('utf-8')),971 if extra else 970)
     self.assertTrue(all(len(part.encode('utf-8'))<=255 for part in staging.split('/')))
     # The no-output precheck never needs space for a child or its marker.
     self.assertEqual(OutputRolePolicy(snapshot,packet()).phase,'sealed')
     if extra:
      with self.assertRaisesRegex(Refusal,'path bound'):
       diagnostic._joint_marker_new_policy(snapshot,marker_packet())
     else:
      policy=diagnostic._joint_marker_new_policy(snapshot,marker_packet())
      self.assertEqual(policy.phase,'sealed')
      _,live,_,_,retired=marker_lifecycle(policy)
      self.assertEqual(len(live.marker.path.encode('utf-8')),1023)
      self.assertTrue(policy.accepted(retired))
 def test_marker_carrier_refuses_delivered_handshake_domain_before_IO(self):
  source=marker_raw('_jointMarkerCarrierUnwrap')
  data=dict(version=1,scope='asg-joint-original-output-input-carrier',context='reviewed raw',stdin=[0,'2',4528,0,501,20,0,True,True])
  with patch.object(sys,'argv',['-c',json.dumps(data,separators=(',',':'))]),patch.object(sys,'stderr',io.StringIO()):
   with self.assertRaises(SystemExit):exec(compile(source,'<marker-pure-domain-negative>','exec'),{})
 def test_released_compatibility_equals_original_pure_phase_not_permission(self):
  p=marker_policy();o=p.original
  with self.assertRaises(ValueError):diagnostic._joint_marker_released_observation_compatible(p,o)
  p.accept_release(marker_packet());diagnostic._joint_marker_released_observation_compatible(p,o)
  p.stop()
  with self.assertRaises(ValueError):diagnostic._joint_marker_released_observation_compatible(p,o)
  with self.assertRaises(ValueError):diagnostic._joint_marker_released_observation_compatible(object(),o)
 def test_packet_derivation_matches_delivered_canonical_bytes(self):
  c={'nonce':NONCE,'request_sha256':'c'*64};raw='fixed raw context';originals={92:(1,12)}
  actual=diagnostic._joint_marker_packet_from_context(111,c,raw,originals)
  self.assertEqual(actual,diagnostic._joint_marker_release_packet(pid=111,nonce=NONCE,context_sha256=hashlib.sha256(raw.encode()).hexdigest(),request_sha256='c'*64,staging_identity=(1,12)))
 def live(self):
  p=marker_policy();created=marker_lifecycle(p,'created');p.begin_marker(created)
  child=replace(created.child,signature=signature(200,size=128,clock=120))
  marker=Held((1,201,stat.S_IFREG|0o600,1,0,120,121,501,20),child.path+'/marker')
  live=replace(created,child=child,child_entry=child.signature,child_catalog=('marker',),marker=marker,marker_entry=marker.signature)
  p.ack_marker(live);p.begin_write(live)
  return p,live
 def test_pending_write_requires_exact_private_shape_and_count_then_Stop_is_unknown(self):
  p,live=self.live();diagnostic._joint_marker_pending_write_compatible(p,live,0)
  sig=list(live.marker.signature);sig[4]=1;sig[5]+=1;sig[6]+=1
  marker=replace(live.marker,signature=tuple(sig));partial=replace(live,marker=marker,marker_entry=marker.signature)
  diagnostic._joint_marker_pending_write_compatible(p,partial,1)
  p.stop();self.assertTrue(p.uncertain)
  with self.assertRaises(ValueError):diagnostic._joint_marker_pending_write_compatible(p,partial,1)
  with self.assertRaises(Refusal):p.ack_written(partial)
 def test_each_pending_marker_or_child_identity_count_path_catalog_mutation_refuses(self):
  for field in ('childpath','markerpath','count','stagecatalog','childcatalog','inherit','identity'):
   p,o=self.live()
   if field=='childpath':o=replace(o,child=replace(o.child,path='/foreign'),marker=replace(o.marker,path='/foreign/marker'))
   elif field=='markerpath':o=replace(o,marker=replace(o.marker,path=o.marker.path+'foreign'))
   elif field=='count':
    sig=list(o.marker.signature);sig[4]=1;marker=replace(o.marker,signature=tuple(sig));o=replace(o,marker=marker,marker_entry=marker.signature)
   elif field=='stagecatalog':o=replace(o,stage_catalog=(p.child_name,'foreign'))
   elif field=='childcatalog':o=replace(o,child_catalog=('marker','foreign'))
   elif field=='inherit':o=replace(o,marker=replace(o.marker,inheritable=True))
   else:
    sig=list(o.marker.signature);sig[1]+=1;marker=replace(o.marker,signature=tuple(sig));o=replace(o,marker=marker,marker_entry=marker.signature)
   with self.assertRaises(ValueError,msg=field):diagnostic._joint_marker_pending_write_compatible(p,o,0)
   self.assertTrue(p.uncertain,field)
 def test_new_marker_helpers_foreign_function_globals_are_rejected(self):
  expected=diagnostic._joint_marker_helper_bindings()
  diagnostic._require_joint_marker_helper_bindings(expected)
  fn=diagnostic._joint_marker_pending_write_compatible
  foreign=types.FunctionType(fn.__code__,{})
  with patch.object(diagnostic,'_joint_marker_pending_write_compatible',foreign):
   with self.assertRaisesRegex(ValueError,'helper_changed'):diagnostic._require_joint_marker_helper_bindings(expected)
 def test_output_and_scan_slots_keep_existing_descriptor_limit(self):
  diagnostic._joint_marker_descriptor_headroom(110,0,1)
  for row in ((111,0,1),(110,1,1),(109,0,3),(-1,0,0),(True,0,0)):
   with self.assertRaises(ValueError):diagnostic._joint_marker_descriptor_headroom(*row)
 def test_all_new_kernel_helpers_are_PURE_no_IO_or_execution_calls(self):
  tree=ast.parse(Path(diagnostic.__file__).read_text())
  selected=[n for n in tree.body if isinstance(n,ast.FunctionDef) and (n.name.startswith('_joint_marker') or n.name.startswith('_require_joint_marker'))]
  self.assertTrue(selected)
  for node in selected:
   for call in ast.walk(node):
    if isinstance(call,ast.Call):
     self.assertNotIn(getattr(call.func,'id',''),{'open','exec','eval','compile','__import__'})
     if isinstance(call.func,ast.Attribute) and isinstance(call.func.value,ast.Name):
      self.assertNotIn(call.func.value.id,{'os','subprocess','fcntl','socket'})
 def test_full_newmarker_program_compiles_once_and_uses_original_retire(self):
  names=('_jointMarkerCarrierUnwrap','_originalParentCapturePrefix','_jointCapturedParentStop','_jointFactoredOutputInputPrelude',
   '_jointParentPurpose','_originalParentCaptureBody','_jointCapturedModulesLoad','_jointMarkerSnapshotBridge',
   '_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointMarkerProbeConsumer','_jointReadonlyCapsuleClose',
   '_jointCapturedModulesRestore','_jointMarkerTerminalFinish','_jointMarkerTerminalDrain')
  literal=''.join('$'+n for n in names)
  self.assertRegex(TEXT,r"const importedJointDartSourceFreeMarkerProbe\s*=\s*'"+re.escape(literal)+"';")
  parts=[]
  for name in names:
   rows=re.findall(r"\bconst\s+"+re.escape(name)+r"\s*=\s*r'''([\s\S]*?)''';",TEXT)
   self.assertEqual(len(rows),1);parts.append(rows[0])
  source=''.join(parts);tree=ast.parse(source);compile(tree,'<FULL-marker-COMPILEONLY>','exec')
  self.assertLessEqual(len(source.encode()),32768)
  for name in ('_capture','_parents','_retire','_catalog','_sig','_path'):
   self.assertEqual(sum(isinstance(n,ast.FunctionDef) and n.name==name for n in ast.walk(tree)),1,name)
  self.assertNotRegex(MARKER_SOURCE,r'_original\[[^]]+\]\s*=')

class MarkerTerminalProtocolTests(unittest.TestCase):
 def args(self):
  c={'nonce':'a'*32,'request_sha256':'b'*64};sig=[1,2,0o40700,2,96,1,2,501,20]
  return c,42,{90:sig,91:[1,3,*sig[2:]],92:[1,4,*sig[2:]]},{'sdk_identity':'fixed inert SDK'},'fixed nested','fixed raw'
 def report(self,status='complete'):
  return dict(status=status,reason=None if status=='complete' else 'stopped' if status=='stopped' else 'cleanup_uncertain',phase='retired' if status!='unknown' else 'writing',owner_closed=True,marker_verified=status!='unknown',marker_retired=status!='unknown',cleanup_known=status!='unknown',uncertain=status=='unknown',unknown_slots=[])
 def value(self,status='complete',**flags):
  return json.loads(diagnostic._joint_marker_terminal_packet(*self.args(),self.report(status),flags.get('failed',[]),flags.get('uncertain',False),flags.get('stopped',False)))
 def test_distinct_packet_and_policy_domains_reject_relabel(self):
  kw=dict(pid=42,nonce='a'*32,context_sha256='b'*64,request_sha256='c'*64,staging_identity=(1,4))
  old=diagnostic._joint_output_release_packet(**kw);new=diagnostic._joint_marker_release_packet(**kw)
  self.assertNotEqual(old,new);self.assertEqual(json.loads(new)['action'],'source-free-marker-and-retire')
  with self.assertRaises(ValueError):diagnostic._joint_marker_release_labels(old)
  with self.assertRaises(ValueError):diagnostic._joint_output_release_labels(new)
  diagnostic._joint_marker_release_labels(new);diagnostic._joint_output_release_labels(old)
 def test_complete_stopped_unknown_roundtrip_and_unknown_dominates(self):
  for status in ('complete','stopped','unknown'):diagnostic._joint_marker_terminal_validate(self.value(status))
  for flags in ({'uncertain':True},{'failed':[92]},{'uncertain':True,'stopped':True}):
   value=self.value('complete',**flags);self.assertEqual(value['status'],'unknown');self.assertFalse(value['cleanup_known']);self.assertTrue(value['uncertain'])
  value=self.value('complete',stopped=True);self.assertEqual(value['status'],'stopped');self.assertTrue(value['cleanup_known'])
 def test_each_false_authority_flag_and_binding_fact_refuses(self):
  for key in ('writable_grant','execution_authorized','mutation_authorized','source_verified','project_verified'):
   v=self.value();v[key]=True
   with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_validate(v)
  for key,bad in [('owner_matched',False),('sdk_identity_matched',False),('owner_closed',False),('marker_retired',False),('cleanup_known',False),('uncertain',True),('pid',True),('prechecked_modules',True),('phase','writing'),('reason','stopped')]:
   v=self.value();v[key]=bad
   with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_validate(v)
 def test_complete_AND_stopped_static_ownership_facts_cannot_be_false(self):
  for status in ('complete','stopped'):
   for key in ('owner_matched','sdk_identity_matched'):
    v=self.value(status);v[key]=False
    with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_validate(v)
 def test_unknown_cannot_claim_retired_and_stopped_requires_known_record(self):
  for key,bad in [('marker_retired',True),('marker_verified',True),('cleanup_known',True),('uncertain',False)]:
   v=self.value('unknown');v[key]=bad
   with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_validate(v)
  for key,bad in [('cleanup_known',False),('phase','writing'),('owner_closed',False),('uncertain',True)]:
   v=self.value('stopped');v[key]=bad
   with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_validate(v)
 def test_slots_bounded_exact_diagnostics_only_and_no_binding_override(self):
  v=self.value('unknown');v['unknown_slots']=[dict(role='marker',fd=3,state='pending')];diagnostic._joint_marker_terminal_validate(v)
  for rows in ([dict(role='marker',fd=True,state='pending')],[dict(role='marker',fd=None,state='pending')],[dict(role='evil',fd=3,state='pending')],v['unknown_slots']*6):
   changed=dict(v);changed['unknown_slots']=rows
   with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_validate(changed)
  report=self.report();report['pid']=123
  with self.assertRaises(ValueError):diagnostic._joint_marker_terminal_packet(*self.args(),report,[],False,False)

class RemovedDirectoryDataRegressionTests(unittest.TestCase):
 def data(self):
  p=marker_policy();created,live,written,unlinked,removed=marker_lifecycle(p)
  return dict(policy=p,removed=True,child_retirement=unlinked.child.signature),removed
 def test_owned_Mac_fact_removed_directory_retains_links2_without_weakening_file_zero(self):
  # Fixed DATA from separately observed owner experiment, NOT ownership proof.
  # Before2/after2 at same dev+ino on this Mac; other systems may report zero.
  for links in (0,2):
   state,observed=self.data();before=state['child_retirement'];after=list(before);after[3]=links
   diagnostic._joint_marker_removed_directory(state,tuple(after),observed)
  for field in (0,1,2,7,8):
   state,observed=self.data();after=list(state['child_retirement']);after[field]+=1
   with self.assertRaises(ValueError):diagnostic._joint_marker_removed_directory(state,tuple(after),observed)
  state,observed=self.data();after=list(state['child_retirement']);after[3]=3
  with self.assertRaises(ValueError):diagnostic._joint_marker_removed_directory(state,tuple(after),observed)
 def test_removed_directory_requires_exact_empty_parent_and_absent_child_role(self):
  for field in ('catalog','child','unwitnessed','unknown'):
   state,observed=self.data()
   if field=='catalog':observed=replace(observed,stage_catalog=('foreign',))
   elif field=='child':observed=replace(observed,child_entry=state['child_retirement'])
   elif field=='unwitnessed':state['removed']=False
   else:state['policy'].unknown()
   with self.assertRaises(ValueError):diagnostic._joint_marker_removed_directory(state,state['child_retirement'],observed)

@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_MARKER_REAL_RETIRE_NATIVE')=='true',
 'Explicit owned real-OS retire helper negative fixture')
class RealRetireCloseAckFixtureTests(unittest.TestCase):
 def test_native_close_ack_loss_cannot_probe_or_close_reused_descriptor(self):
  # Real OS negative only; supplied helper ledger is NOT original-owner proof.
  import tempfile,errno
  rows=re.findall(r"const _originalParentCapturePrefix\s*=\s*r'''([\s\S]*?)''';",TEXT)
  self.assertEqual(len(rows),1)
  self.assertEqual(hashlib.sha256(rows[0].encode()).hexdigest(),
   '195d8ef7c15513fee0cd74b2b231fedd7342989306fb387a00594e4f0615a60c')
  tree=ast.parse(rows[0]+' pass\nexcept BaseException:pass\n')
  nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ('_sig','_retire')]
  self.assertEqual(len(nodes),2)
  ns={'os':os,'errno':errno,'_uncertain':False,'_fds':{}}
  exec(compile(ast.Module(body=nodes,type_ignores=[]),'<actual-retire-definitions-only>','exec'),ns)
  root=Path(tempfile.mkdtemp(prefix='asg-real-retire-ack-'))
  fd=None;replacement=None;retire_attempted=False;close_attempted=False;closed_returned=False;events=[]
  try:
   fd=os.open(root/'marker',os.O_CREAT|os.O_EXCL|os.O_RDWR|os.O_NOFOLLOW|os.O_CLOEXEC,0o600)
   self.assertEqual(os.write(fd,b'FIXED ORIGINAL MARKER'),len(b'FIXED ORIGINAL MARKER'))
   info=os.fstat(fd);ns['_fds'][fd]=(info.st_dev,info.st_ino)
   close=os.close;fstat=os.fstat
   def sample(owned):
    self.assertEqual(owned,fd);events.append('initial-owned-fstat');return fstat(owned)
   def close_then_fault(owned):
    nonlocal close_attempted,closed_returned
    self.assertEqual(owned,fd);events.append('owned-native-close')
    close_attempted=True;close(owned);closed_returned=True
    raise OSError(errno.EIO,'fixed lost close acknowledgement')
   retire_attempted=True # A helper-entry failure also makes this lifetime uncertain.
   with patch.object(os,'fstat',sample),patch.object(os,'close',close_then_fault):
    with self.assertRaises(OSError) as raised:ns['_retire'](fd)
   self.assertEqual(raised.exception.errno,errno.EIO)
   self.assertTrue(close_attempted);self.assertTrue(closed_returned);self.assertTrue(ns['_uncertain'])
   self.assertNotIn(fd,ns['_fds'])
   self.assertEqual(events,['initial-owned-fstat','owned-native-close'])
   # Do NOT probe the uncertain old lifetime. This is a new owned open/epoch.
   replacement=os.open(root/'replacement',os.O_CREAT|os.O_EXCL|os.O_RDWR|os.O_NOFOLLOW|os.O_CLOEXEC,0o600)
   self.assertEqual(replacement,fd,'Actual descriptor-number reuse is required')
   self.assertEqual(os.write(replacement,b'NEW OWNED LIFETIME'),len(b'NEW OWNED LIFETIME'))
   before=ns['_sig'](os.fstat(replacement));forbidden=[]
   def no_probe(*args,**kwargs):
    forbidden.append('forbidden');raise AssertionError('Old lifetime sampled/closed')
   with patch.object(os,'fstat',no_probe),patch.object(os,'close',no_probe):
    with self.assertRaises(KeyError):ns['_retire'](fd)
   self.assertEqual(forbidden,[]);self.assertTrue(ns['_uncertain'])
   self.assertEqual(ns['_sig'](os.fstat(replacement)),before)
   self.assertEqual(os.pread(replacement,64,0),b'NEW OWNED LIFETIME')
   print('Actual retire helper: close ACK uncertain, number reused, retry syscalls=0; no original-owner/nativeACK proof')
  finally:
   # Only the separately owned new lifetime is closed; never retry old fd.
   if replacement is not None:os.close(replacement)
   if fd is not None and not retire_attempted:os.close(fd)
   print('PRESERVED real retire helper fixture',str(root))

if __name__=='__main__':unittest.main()
