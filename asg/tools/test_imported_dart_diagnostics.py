# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import hashlib,io,json,os,shutil,subprocess,sys,tempfile,unittest
from types import SimpleNamespace
from pathlib import Path
from unittest.mock import patch
import imported_dart_diagnostics as diagnostics
import imported_commit_edit_comparison as reader
import prepare_self_candidate as candidate
from test_imported_commit_edit_comparison import ComparisonTests

class SdkReviewTests(ComparisonTests):
 def sdk_fixture(self):
  comparison=self.comparison_fixture();root=self.parent/'sdk';(root/'bin/snapshots').mkdir(parents=True);(root/'lib/core').mkdir(parents=True)
  (root/'bin/dartaotruntime').write_bytes(b'owned synthetic executable');(root/'bin/dartaotruntime').chmod(0o700)
  (root/'bin/snapshots/analysis_server_aot.dart.snapshot').write_bytes(b'owned synthetic snapshot');(root/'version').write_text('3.10.0\n')
  (root/'lib/core/core.dart').write_text('library core;\n');(root/'lib/empty.dart').write_text('')
  return root,comparison
 def test_hash_review_has_no_process_effect_and_binds_library_data(self):
  sdk,c=self.sdk_fixture()
  with patch('subprocess.Popen',side_effect=AssertionError('SDK review cannot launch')) as forbidden:
   value=diagnostics.read_sdk(str(sdk),c,candidate,reader)
   self.assertEqual(value['library_files'],2);self.assertEqual(value['library_bytes'],len(b'library core;\n'));forbidden.assert_not_called()
  self.assertEqual(diagnostics.sdk_labels(json.dumps(value),reader),value)
  (sdk/'lib/core/core.dart').write_text('changed');self.assertNotEqual(diagnostics.read_sdk(str(sdk),c,candidate,reader)['library_manifest_sha256'],value['library_manifest_sha256'])
 def test_sdk_catalog_limit_precedes_materialization_and_closes_scanner(self):
  sdk,c=self.sdk_fixture();identity=(sdk/'lib').stat();original=diagnostics.os.scandir
  class CountedScan:
   def __init__(self):self.yielded=0;self.closed=False
   def __enter__(self):return self
   def __exit__(self,*_):self.close()
   def __iter__(self):return self
   def __next__(self):
    self.yielded+=1
    if self.yielded>4097:raise AssertionError('SDK catalog consumed past first over-budget entry.')
    return type('Entry',(),{'name':f'catalog-{self.yielded:05}'})()
   def close(self):self.closed=True
  scan=CountedScan()
  def scandir(value):
   if isinstance(value,int):
    held=os.fstat(value)
    if (held.st_dev,held.st_ino)==(identity.st_dev,identity.st_ino):return scan
   return original(value)
  # Isolate entry capacity from the independently exercised wall-clock guard.
  with patch.object(diagnostics.time,'monotonic',return_value=0),patch.object(diagnostics.os,'scandir',scandir),patch('subprocess.Popen',side_effect=AssertionError('SDK budget review cannot launch')) as forbidden:
   with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader)
   forbidden.assert_not_called()
  self.assertEqual(scan.yielded,4097);self.assertTrue(scan.closed)
 def test_sdk_catalog_stop_deadline_and_iteration_error_close_before_body_reads(self):
  sdk,c=self.sdk_fixture();identity=(sdk/'lib').stat();original=diagnostics.os.scandir
  for reason in ('stop','deadline','error'):
   with self.subTest(reason=reason):
    state={'yielded':0,'closed':False,'expired':False}
    class Scan:
     def __enter__(self):return self
     def __exit__(self,*_):self.close()
     def __iter__(self):return self
     def __next__(self):
      state['yielded']+=1
      if state['yielded']>3:raise AssertionError('SDK enumeration ignored cancellation.')
      if state['yielded']==3:
       if reason=='stop':candidate._stop_requested=True
       elif reason=='deadline':state['expired']=True
       else:raise OSError('Owned scanner iteration fault.')
      return type('Entry',(),{'name':f"catalog-{state['yielded']:05}"})()
     def close(self):state['closed']=True
    scan=Scan()
    def scandir(value):
     if isinstance(value,int):
      held=os.fstat(value)
      if (held.st_dev,held.st_ino)==(identity.st_dev,identity.st_ino):return scan
     return original(value)
    with patch.object(candidate,'_stop_requested',False),patch.object(diagnostics.time,'monotonic',lambda:31 if state['expired'] else 0),patch.object(diagnostics.os,'scandir',scandir),patch('subprocess.Popen',side_effect=AssertionError('SDK budget review cannot launch')) as forbidden:
     with self.assertRaises((ValueError,OSError)):diagnostics.read_sdk(str(sdk),c,candidate,reader)
     forbidden.assert_not_called()
    self.assertEqual(state['yielded'],3);self.assertTrue(state['closed'])
 def test_sdk_catalog_natural_4096_boundary_preserves_valid_identity(self):
  sdk,c=self.sdk_fixture();library=sdk/'lib';shutil.rmtree(library);library.mkdir()
  for index in range(2048):
   (library/f'd{index:04}').mkdir();(library/f'f{index:04}.dart').write_bytes(b'')
  # Slow hosts may legitimately time out; this test isolates the entry boundary.
  with patch.object(diagnostics.time,'monotonic',return_value=0),patch('subprocess.Popen',side_effect=AssertionError('SDK budget review cannot launch')) as forbidden:
   value=diagnostics.read_sdk(str(sdk),c,candidate,reader)
   self.assertEqual(value['library_files'],2048);self.assertEqual(value['library_bytes'],0)
   self.assertEqual(diagnostics.sdk_labels(json.dumps(value),reader),value)
   (library/'overflow').mkdir()
   with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader)
   # Every individual catalog is below the cap; the aggregate still exceeds it.
   for index in range(2048):(library/f'f{index:04}.dart').rename(library/'overflow'/f'f{index:04}.dart')
   with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader)
   (library/'d2047').rmdir()
   nested=diagnostics.read_sdk(str(sdk),c,candidate,reader)
   self.assertEqual(nested['library_files'],2048);self.assertEqual(nested['library_bytes'],0)
   self.assertEqual(diagnostics.sdk_labels(json.dumps(nested),reader),nested)
   forbidden.assert_not_called()
 def test_private_destination_scanner_closes_on_empty_refusal_and_iteration_failure(self):
  sdk,c=self.sdk_fixture();original=diagnostics.os.scandir
  before={p.relative_to(sdk):p.read_bytes() for p in sdk.rglob('*') if p.is_file()}
  for mode in ('empty','nonempty','iter_error','next_error'):
   with self.subTest(mode=mode):
    output=self.parent/('scanner-'+mode);output.mkdir(mode=0o700)
    if mode=='nonempty':(output/'retained').write_bytes(b'keep')
    identity=output.stat();scans=[]
    class Scan:
     def __init__(self,fd):self.scan=original(fd);self.closed=False;self.closes=0;self.yielded=0
     def __enter__(self):return self
     def __exit__(self,*_):self.close()
     def __iter__(self):
      if mode=='iter_error':raise OSError('Owned admission iterator fault.')
      return self
     def __next__(self):
      if mode=='next_error':raise OSError('Owned admission iteration fault.')
      item=next(self.scan);self.yielded+=1;return item
     def close(self):self.closes+=1;self.scan.close();self.closed=True
    def scandir(value):
     if isinstance(value,int):
      held=os.fstat(value)
      if (held.st_dev,held.st_ino)==(identity.st_dev,identity.st_ino):
       scan=Scan(value);scans.append(scan);return scan
     return original(value)
    try:
     with patch.object(diagnostics.os,'scandir',scandir),patch('subprocess.Popen',side_effect=AssertionError('Admission cannot launch SDK programs')) as forbidden:
      if mode=='empty':
       value=diagnostics.read_sdk(str(sdk),c,candidate,reader,copy_to=output)
       self.assertEqual(value['library_files'],2)
       self.assertEqual({p.relative_to(output):p.read_bytes() for p in output.rglob('*') if p.is_file()},before)
      else:
       with self.assertRaises(ValueError if mode=='nonempty' else OSError):diagnostics.read_sdk(str(sdk),c,candidate,reader,copy_to=output)
       self.assertEqual(sorted(p.name for p in output.iterdir()),['retained'] if mode=='nonempty' else [])
      forbidden.assert_not_called()
     self.assertEqual(len(scans),1);self.assertTrue(scans[0].closed,'Destination scanner must close explicitly.')
     self.assertEqual(scans[0].closes,1)
     self.assertEqual(scans[0].yielded,1 if mode=='nonempty' else 0)
     self.assertEqual({p.relative_to(sdk):p.read_bytes() for p in sdk.rglob('*') if p.is_file()},before)
    finally:
     # Red-phase fixtures must not themselves leak the underlying real scanner.
     for scan in scans:
      if not scan.closed:scan.close()
 def test_nonprivate_destination_refuses_without_opening_scanner(self):
  sdk,c=self.sdk_fixture();output=self.parent/'nonprivate-scanner';output.mkdir(mode=0o755);output.chmod(0o755)
  identity=output.stat();original=diagnostics.os.scandir
  def scandir(value):
   if isinstance(value,int):
    held=os.fstat(value)
    if (held.st_dev,held.st_ino)==(identity.st_dev,identity.st_ino):raise AssertionError('Nonprivate destination must short-circuit before scanning.')
   return original(value)
  with patch.object(diagnostics.os,'scandir',scandir),patch('subprocess.Popen',side_effect=AssertionError('Admission cannot launch SDK programs')) as forbidden:
   with self.assertRaisesRegex(ValueError,'Private SDK destination changed'):diagnostics.read_sdk(str(sdk),c,candidate,reader,copy_to=output)
   forbidden.assert_not_called()
  self.assertEqual(list(output.iterdir()),[])
 def test_private_copy_is_exact_and_preserves_original(self):
  sdk,c=self.sdk_fixture();output=self.parent/'private-sdk';output.mkdir(mode=0o700)
  before={p:p.read_bytes() for p in sdk.rglob('*') if p.is_file()}
  value=diagnostics.read_sdk(str(sdk),c,candidate,reader,copy_to=output)
  copied=diagnostics.read_sdk(str(output),c,candidate,reader)
  self.assertEqual({**value,'root':str(output)},copied);self.assertEqual(before,{p:p.read_bytes() for p in before})
  self.assertTrue((output/'bin/dartaotruntime').stat().st_mode&0o100)
 def test_sdk_links_hardlinks_nonprivate_or_nonempty_copy_refuse(self):
  sdk,c=self.sdk_fixture();p=sdk/'lib/core/core.dart';p.unlink();p.symlink_to(sdk/'version')
  with self.assertRaises((OSError,ValueError)):diagnostics.read_sdk(str(sdk),c,candidate,reader)
  p.unlink();os.link(sdk/'version',p)
  with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader)
  p.unlink();p.write_text('restored');output=self.parent/'private-sdk';output.mkdir(mode=0o700);(output/'owner').write_text('keep')
  with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader,copy_to=output)
  self.assertEqual((output/'owner').read_text(),'keep')
 def test_sdk_overlaps_or_changed_library_cannot_be_reviewed(self):
  sdk,c=self.sdk_fixture()
  for value in [c['root'],c['original_destination'],c['proposed_copy'],c['python'],'/alias/../sdk']:
   with self.assertRaises((ValueError,OSError)):diagnostics.read_sdk(value,c,candidate,reader)
  with patch.object(diagnostics,'LIBRARY_BYTES',1):
   with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader)
 def test_copy_destination_link_cannot_retarget_sdk_writes(self):
  sdk,c=self.sdk_fixture();outside=self.parent/'outside';outside.mkdir();alias=self.parent/'alias';alias.symlink_to(outside,target_is_directory=True)
  with self.assertRaises((ValueError,OSError)):diagnostics.read_sdk(str(sdk),c,candidate,reader,copy_to=alias)
  self.assertEqual(list(outside.iterdir()),[])
 def test_sdk_changed_during_hash_refuses(self):
  sdk,c=self.sdk_fixture();original=diagnostics.os.read;changed=False
  def read(fd,size):
   nonlocal changed
   value=original(fd,size)
   if value==b'library core;\n' and not changed:(sdk/'lib/core/core.dart').write_text('changed');changed=True
   return value
  with patch.object(diagnostics.os,'read',read):
   with self.assertRaises(ValueError):diagnostics.read_sdk(str(sdk),c,candidate,reader)
 def test_strict_sdk_labels_and_cli(self):
  sdk,c=self.sdk_fixture();value=diagnostics.read_sdk(str(sdk),c,candidate,reader)
  for update in [{'extra':True},{'library_manifest_sha256':'bad'},{'library_files':True},{'library_files':2049},{'library_bytes':129*1024*1024},{'version':'latest'}]:
   with self.assertRaises(ValueError):diagnostics.sdk_labels(json.dumps({**value,**update}),reader)
  payload=self.parent/'review.json';payload.write_text(json.dumps({'version':1,'scope':'imported-dart-sdk-review-request','comparison_request':json.dumps(c,separators=(',',':')),'sdk_root':str(sdk)}))
  result=subprocess.run([sys.executable,'-I','-S','-B',diagnostics.__file__,str(payload)],capture_output=True,text=True)
  self.assertEqual(result.returncode,0,result.stderr);self.assertEqual(json.loads(result.stdout),value)

 def diagnostic_fixture(self):
  sdk,c=self.sdk_fixture();tools=diagnostics.read_sdk(str(sdk),c,candidate,reader)
  text=(self.proposed/c['path']).read_bytes().decode('utf-8')
  # Python utf-8 decoding preserves this fixture's literal BOM.
  data={'version':1,'scope':'imported-dart-diagnostics-request','comparison_request':json.dumps(c,separators=(',',':')),
   'comparison_receipt_sha256':'c'*64,'sdk_identity':json.dumps(tools,separators=(',',':')),'replacement':text,'run_id':'d'*32}
  return sdk,c,data
 def run_diagnostics(self,data):return diagnostics.diagnose(json.dumps(data,separators=(',',':'),ensure_ascii=False),candidate,reader,private_parent=self.parent)
 def support_fixture(self):
  sdk,c,d=self.diagnostic_fixture();peer=self.proposed/'test/peer.dart';body=peer.read_bytes()
  manifest={'version':1,'selected_path':c['path'],'selected_byte_length':len(d['replacement'].encode()),'files':[{'path':'test/peer.dart','byte_length':len(body),'sha256':hashlib.sha256(body).hexdigest()}]}
  d.update(version=2,support_manifest=json.dumps(manifest,separators=(',',':')))
  return sdk,c,d,manifest
 def test_support_scope_strict_bounds_geometry_and_canonical_binding(self):
  sdk,c,d,m=self.support_fixture()
  self.assertEqual(diagnostics.diagnostics_request(json.dumps(d,separators=(',',':')),reader)[0],d)
  for change in ({'version':True},{'version':1.0},{'extra':1},{'selected_path':'lib/other.dart'},{'selected_byte_length':True},{'selected_byte_length':1},{'files':[]}):
   bad={**d,'support_manifest':json.dumps({**m,**change},separators=(',',':'))}
   with self.subTest(change=change),self.assertRaises(ValueError):diagnostics.diagnostics_request(json.dumps(bad,separators=(',',':')),reader)
  for path in ('lib/../peer.dart','/lib/peer.dart','lib/Main.dart','lib/main.dart','lib/main.dart/peer.dart','pubspec.yaml','lib/peer.json'):
   m2={**m,'files':[{**m['files'][0],'path':path}]}
   with self.subTest(path=path),self.assertRaises(ValueError):diagnostics.support_manifest(json.dumps(m2,separators=(',',':')),c,len(d['replacement'].encode()))
  for raw in (d['support_manifest']+'\n',d['support_manifest'].replace('{','{"version":1,',1)):
   with self.assertRaises(ValueError):diagnostics.support_manifest(raw,c,len(d['replacement'].encode()))
  with self.assertRaises(ValueError):diagnostics.diagnostics_request(json.dumps({**d,'version':1},separators=(',',':')),reader)
 def test_support_private_staging_is_exact_and_target_is_literal(self):
  sdk,c,d,m=self.support_fixture();before={p:p.read_bytes() for root in (sdk,self.ready,self.proposed) for p in root.rglob('*') if p.is_file()}
  def analyze(source,work,copy,text,candidate,*,target_relative):
   self.assertEqual(target_relative,c['path']);self.assertEqual((source/target_relative).read_bytes(),d['replacement'].encode())
   self.assertEqual((source/'test/peer.dart').read_bytes(),b'')
   self.assertEqual(sorted(str(p.relative_to(source)) for p in source.rglob('*') if p.is_file()),['lib/main.dart','pubspec.yaml','test/peer.dart'])
   return []
  with patch.object(diagnostics,'analyze',analyze):r=self.run_diagnostics(d)
  self.assertEqual(r['status'],'clean',r);self.assertFalse(r['project_verified']);self.assertEqual(before,{p:p.read_bytes() for p in before});self.assertEqual(list(self.parent.glob('diagnostics-owned-*')),[])
 def test_support_named_byte_identity_and_link_refusals_close_all_descriptors(self):
  root=self.parent/'owned-support';(root/'lib').mkdir(parents=True);file=root/'lib/helper.dart';file.write_bytes(b'const a=1;');outside=self.parent/'outside-peer.dart';outside.write_bytes(b'const a=1;')
  row={'path':'lib/helper.dart','byte_length':len(file.read_bytes()),'sha256':hashlib.sha256(file.read_bytes()).hexdigest()}
  self.assertEqual(diagnostics.read_support_file(root,row,candidate),file.read_bytes())
  for mode in ('hash','length','symlink','fifo','hardlink','encoding','stop'):
   with self.subTest(mode=mode):
    if file.exists() or file.is_symlink():file.unlink()
    file.write_bytes(b'const a=1;');changed=dict(row)
    if mode=='hash':changed['sha256']='0'*64
    if mode=='length':changed['byte_length']+=1
    if mode=='symlink':file.unlink();file.symlink_to(self.source/'lib/main.dart')
    if mode=='fifo':file.unlink();os.mkfifo(file)
    if mode=='hardlink':file.unlink();os.link(outside,file)
    if mode=='encoding':file.write_bytes(b'\xff');changed.update(byte_length=1,sha256=hashlib.sha256(b'\xff').hexdigest())
    if mode=='stop':candidate._stop_requested=True
    before=len(os.listdir('/dev/fd'))
    try:
     with self.assertRaises((ValueError,OSError,UnicodeError,diagnostics.Refusal)):diagnostics.read_support_file(root,changed,candidate)
    finally:candidate._stop_requested=False
    self.assertEqual(len(os.listdir('/dev/fd')),before)
 def test_support_change_before_staging_or_after_analysis_never_returns_clean(self):
  sdk,c,d,m=self.support_fixture()
  for after in (False,True):
   with self.subTest(after=after):
    (self.proposed/'test/peer.dart').write_bytes(b'')
    if after:
     def analyze(source,*args,**kwargs):(source/'test/peer.dart').write_bytes(b'changed');return []
     with patch.object(diagnostics,'analyze',analyze):r=self.run_diagnostics(d)
    else:
     original=diagnostics.read_support_file
     def changed(root,row,candidate,**kwargs):
      if root==c['proposed_copy']:(Path(root)/row['path']).write_bytes(b'changed')
      return original(root,row,candidate,**kwargs)
     with patch.object(diagnostics,'read_support_file',changed),patch.object(diagnostics,'analyze') as analyzer:r=self.run_diagnostics(d);analyzer.assert_not_called()
    self.assertEqual(r['status'],'unavailable');self.assertEqual(r['diagnostics'],[]);self.assertEqual(list(self.parent.glob('diagnostics-owned-*')),[])

 def test_diagnostic_staging_uses_only_exact_bytes_and_fixed_inputs(self):
  sdk,c,d=self.diagnostic_fixture();before={p:p.read_bytes() for root in (sdk,self.ready,self.proposed) for p in root.rglob('*') if p.is_file()}
  def analyze(source,work,copy,text,candidate):
   self.assertNotEqual(copy,sdk);self.assertEqual((source/'lib/main.dart').read_bytes(),d['replacement'].encode())
   self.assertEqual(sorted(str(p.relative_to(source)) for p in source.rglob('*') if p.is_file()),['lib/main.dart','pubspec.yaml'])
   self.assertEqual((copy/'lib/core/core.dart').read_bytes(),(sdk/'lib/core/core.dart').read_bytes());return []
  with patch.object(diagnostics,'analyze',analyze):r=self.run_diagnostics(d)
  self.assertEqual(r['status'],'clean');self.assertFalse(r['project_verified']);self.assertFalse(r['execution_authorized'])
  self.assertEqual(before,{p:p.read_bytes() for p in before});self.assertEqual(list(self.parent.glob('diagnostics-owned-*')),[])
 def test_pending_or_changed_sdk_refuses_before_analyzer(self):
  sdk,c,d=self.diagnostic_fixture();marker=self.proposed.parent/'.asg-imported-edit-pending';marker.write_text('pending')
  with patch.object(diagnostics,'analyze') as launch:
   self.assertEqual(self.run_diagnostics(d)['status'],'unavailable');launch.assert_not_called()
  marker.unlink();tools=json.loads(d['sdk_identity']);tools['library_manifest_sha256']='f'*64;d['sdk_identity']=json.dumps(tools,separators=(',',':'))
  with patch.object(diagnostics,'analyze') as launch:
   self.assertEqual(self.run_diagnostics(d)['reason'],'input_changed');launch.assert_not_called()
  self.assertEqual(list(self.parent.glob('diagnostics-owned-*')),[])
 def test_changed_original_sdk_private_copy_or_proposed_tree_revokes_result(self):
  for target in ('installed','private','proposed'):
   with self.subTest(target=target):
    # Each mutation is restored after its own bounded refusal.
    sdk,c,d=self.diagnostic_fixture() if not hasattr(self,'_mutate_setup') else self._mutate_setup
    self._mutate_setup=(sdk,c,d);file=(sdk/'lib/core/core.dart') if target=='installed' else (self.proposed/'peer.bin')
    old=file.read_bytes()
    def changed(source,work,copy,text,candidate):
     if target=='private':(copy/'lib/core/core.dart').write_text('changed')
     else:file.write_bytes(b'changed')
     return []
    with patch.object(diagnostics,'analyze',changed):r=self.run_diagnostics(d)
    self.assertEqual(r['status'],'unavailable');self.assertEqual(r['reason'],'input_changed');self.assertEqual(r['diagnostics'],[])
    if target!='private':file.write_bytes(old)
    self.assertEqual(list(self.parent.glob('diagnostics-owned-*')),[])
 def test_stop_or_protocol_refusal_has_no_partial_diagnostics(self):
  sdk,c,d=self.diagnostic_fixture();candidate._stop_requested=True
  try:
   with patch.object(diagnostics,'analyze') as launch:self.assertEqual(self.run_diagnostics(d)['status'],'stopped');launch.assert_not_called()
  finally:candidate._stop_requested=False
  for reason in ('protocol','output_limit','deadline','unsupported_sdk'):
   with patch.object(diagnostics,'analyze',side_effect=diagnostics.Refusal(reason)):r=self.run_diagnostics(d)
   self.assertEqual(r['status'],'unavailable');self.assertEqual(r['reason'],reason);self.assertEqual(r['diagnostics'],[]);self.assertIsNone(r['protocol_version'])
 def test_analyzer_reader_cleanup_dominates_late_failures_without_processes(self):
  source=self.parent/'mock-source';source.mkdir();(source/'lib').mkdir();(source/'lib/main.dart').write_text('void main() {}')
  sdk=self.parent/'mock-sdk';sdk.mkdir();events_factory=diagnostics.threading.Event
  for uncertain in (False,True):
   for late in ('none','stop','output','protocol','combined'):
    with self.subTest(cleanup_uncertain=uncertain,late_failure=late):
     work=self.parent/f'mock-work-{uncertain}-{late}';work.mkdir();state=SimpleNamespace(_stop_requested=False);signals=[];threads=[]
     replies=[{'id':'1','result':{'version':'1.40.1'}},{'id':'2','result':{}},{'id':'3','result':{'errors':[]}},{'id':'4','result':{}}]
     process=SimpleNamespace(stdin=io.BytesIO(),stdout=io.BytesIO(b''.join((json.dumps(r)+'\n').encode() for r in replies)),stderr=io.BytesIO(),returncode=0,poll=lambda:0,wait=lambda timeout:0)
     def event():
      result=events_factory();signals.append(result);return result
     class Thread:
      def __init__(self,*,target,args,daemon):self.target=target;self.args=args;threads.append(self)
      def start(self):self.target(*self.args)
      def join(self,timeout):
       if late in ('stop','combined'):state._stop_requested=True
       if late in ('output','combined'):signals[0].set()
       if late in ('protocol','combined'):signals[1].set()
      def is_alive(self):return uncertain
     with patch.object(diagnostics.subprocess,'Popen',return_value=process) as launch,patch.object(diagnostics.threading,'Thread',Thread),patch.object(diagnostics.threading,'Event',event):
      expected='cleanup' if uncertain else 'stopped' if late in ('stop','combined') else 'output_limit' if late=='output' else 'protocol' if late=='protocol' else None
      if expected:
       with self.assertRaises(diagnostics.Refusal) as refusal:diagnostics.analyze(source,work,sdk,'void main() {}',state)
       self.assertEqual(str(refusal.exception),expected)
      else:self.assertEqual(diagnostics.analyze(source,work,sdk,'void main() {}',state),[])
      launch.assert_called_once()
     self.assertEqual(len(threads),2);self.assertTrue(process.stdin.closed);self.assertTrue(process.stdout.closed);self.assertTrue(process.stderr.closed)
 def test_analyzer_cleanup_refusal_survives_late_stop_in_staging(self):
  sdk,c,d=self.diagnostic_fixture()
  def uncertain(*_):
   candidate._stop_requested=True
   raise diagnostics.Refusal('cleanup')
  with patch.object(candidate,'_stop_requested',False),patch.object(diagnostics,'analyze',uncertain),patch('subprocess.Popen',side_effect=AssertionError('No analyzer or child execution')) as forbidden:
   value=self.run_diagnostics(d);forbidden.assert_not_called()
  self.assertEqual(value['status'],'unavailable');self.assertEqual(value['reason'],'cleanup')
  self.assertEqual(value['diagnostics'],[]);self.assertIsNone(value['protocol_version'])
  retained=list(self.parent.glob('diagnostics-owned-*'))
  self.assertEqual(len(retained),1)
  self.assertTrue((retained[0]/'work').is_dir())
 def test_cleanup_uncertainty_dominates_late_stop(self):
  sdk,c,d=self.diagnostic_fixture();original=diagnostics.clear_private_directory
  for uncertain,late in ((False,False),(False,True),(True,False),(True,True)):
   with self.subTest(cleanup_uncertain=uncertain,late_stop=late):
    def clear(fd):
     original(fd)
     if late:candidate._stop_requested=True
     if uncertain:raise ValueError('Owned injected cleanup uncertainty')
    with patch.object(candidate,'_stop_requested',False),patch.object(diagnostics,'analyze',return_value=[]),patch.object(diagnostics,'clear_private_directory',clear),patch('subprocess.Popen',side_effect=AssertionError('No analyzer or child execution')) as forbidden:
     value=self.run_diagnostics(d);forbidden.assert_not_called()
    expected='cleanup' if uncertain else 'stopped' if late else None
    self.assertEqual(value['reason'],expected)
    self.assertEqual(value['status'],'unavailable' if uncertain else 'stopped' if late else 'clean')
    self.assertEqual(value['diagnostics'],[])
    self.assertEqual(value['protocol_version'],None if uncertain or late else '1.40.1')
 def test_foreign_or_oversized_diagnostic_intent_has_no_dispatch(self):
  sdk,c,d=self.diagnostic_fixture()
  for change in [{'extra':True},{'version':True},{'replacement':'changed'},{'run_id':'0'*32},{'comparison_receipt_sha256':'bad'}]:
   with patch.object(diagnostics,'analyze') as launch:
    with self.assertRaises((ValueError,TypeError)):self.run_diagnostics({**d,**change})
    launch.assert_not_called()
  with self.assertRaises(ValueError):diagnostics.diagnostics_request(' '*(diagnostics.PAYLOAD_LIMIT+1),reader)

class FixedAnalyzerLaunchTests(unittest.TestCase):
 class ReaderThread:
  def __init__(self,*,target,args,daemon):self.target,self.args=target,args
  def start(self):self.target(*self.args)
  def join(self,timeout):pass
  def is_alive(self):return False
 def fixture_paths(self, root):
  root=Path(root).resolve();source=root/'source';work=root/'work';sdk=root/'sdk'
  for path in (source,work,sdk):path.mkdir(mode=0o700)
  return source,work,sdk
 def test_actual_launch_argv_descriptor_configuration_and_policy_without_child(self):
  with tempfile.TemporaryDirectory(prefix='asg-fixed-launch-') as root:
   source,work,sdk=self.fixture_paths(root)
   with patch.object(diagnostics.subprocess,'Popen',side_effect=OSError('fixed refusal')) as launch:
    with self.assertRaises(diagnostics.Refusal) as refused:
     diagnostics.analyze(source,work,sdk,'void main() {}\n',SimpleNamespace(_stop_requested=False))
   self.assertEqual(str(refused.exception),'protocol');launch.assert_called_once()
   argv=launch.call_args.args[0];options=launch.call_args.kwargs
   self.assertEqual(argv,['/usr/bin/sandbox-exec','-f',str(work/'policy.sb'),
    str(sdk/'bin/dartaotruntime'),str(sdk/'bin/snapshots/analysis_server_aot.dart.snapshot'),
    '--protocol=analyzer','--client-id=asg-isolated-file-diagnostics','--dart-sdk='+str(sdk),
    '--cache='+str(work/'cache'),'--packages='+str(work/'package_config.json')])
   self.assertEqual(set(options),{'cwd','env','stdin','stdout','stderr','start_new_session','preexec_fn','close_fds'})
   self.assertEqual(options['cwd'],work)
   self.assertEqual(options['env'],{'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8'})
   for key in ('stdin','stdout','stderr'):self.assertEqual(options[key],subprocess.PIPE)
   self.assertIs(options['close_fds'],True);self.assertIs(options['start_new_session'],False)
   self.assertIs(options['preexec_fn'],diagnostics.analyzer_limits)
   # Inspect the policy actually named by the intercepted argv. This legacy
   # unlinked policy is not LinkedAnalyzerLayout confinement or child FD proof.
   policy=Path(argv[2]);self.assertEqual(policy.stat().st_mode & 0o777,0o600)
   body=policy.read_text();self.assertIn('(deny default)',body)
   self.assertIn('(allow process-exec sysctl-read)',body)
   for path in (source,work,sdk):self.assertIn(json.dumps(str(path)),body)
   package=json.loads((work/'package_config.json').read_text())
   self.assertEqual(package['packages'][0]['rootUri'],source.as_uri()+'/')
 def test_process_cleanup_faults_join_readers_and_refuse(self):
  for mode in ('terminate','kill','wait','stdin'):
   with self.subTest(mode=mode),tempfile.TemporaryDirectory() as root:
    source,work,sdk=self.fixture_paths(root);joined=[]
    class Input(io.BytesIO):
     def close(self):
      if mode=='stdin':raise OSError('Injected close failure')
      super().close()
    def wait(timeout):
     if mode!='stdin':raise subprocess.TimeoutExpired('fixed fixture',timeout)
     return 0
    def terminate():
     if mode=='terminate':raise OSError('Injected terminate failure')
    def kill():
     if mode=='kill':raise OSError('Injected kill failure')
    class Thread(self.ReaderThread):
     def join(self,timeout):joined.append(timeout)
    process=SimpleNamespace(stdin=Input(),stdout=io.BytesIO(),stderr=io.BytesIO(),
     returncode=0,poll=lambda:0 if mode=='stdin' else None,wait=wait,terminate=terminate,kill=kill)
    try:
     with patch.object(diagnostics.subprocess,'Popen',return_value=process),patch.object(diagnostics.threading,'Thread',Thread),patch.object(diagnostics.queue.Queue,'get',side_effect=diagnostics.Refusal('protocol')):
      with self.assertRaisesRegex(diagnostics.Refusal,'^cleanup$'):
       diagnostics.analyze(source,work,sdk,'',SimpleNamespace(_stop_requested=False))
     self.assertEqual(joined,[2,2])
     self.assertTrue(process.stdout.closed and process.stderr.closed)
     if mode!='stdin':self.assertTrue(process.stdin.closed)
    finally:io.BytesIO.close(process.stdin)
 def test_nonobject_results_refuse_at_every_fixed_response_and_close_streams(self):
  with tempfile.TemporaryDirectory(prefix='asg-result-shapes-') as root:
   for identifier in ('1','2','3','4'):
    for index,malformed in enumerate((None,[],True,0,1.5,'text')):
     with self.subTest(response=identifier,result=malformed):
      case=Path(root)/(identifier+'-'+str(index));case.mkdir()
      source,work,sdk=self.fixture_paths(case)
      replies=[{'id':'1','result':{'version':'1.40.1'}},{'id':'2','result':{}},
       {'id':'3','result':{'errors':[]}},{'id':'4','result':{}}]
      replies[int(identifier)-1]['result']=malformed
      process=SimpleNamespace(stdin=io.BytesIO(),stdout=io.BytesIO(b''.join((json.dumps(v)+'\n').encode() for v in replies)),
       stderr=io.BytesIO(),returncode=0,poll=lambda:0,wait=lambda timeout:0)
      with patch.object(diagnostics.subprocess,'Popen',return_value=process) as launch,patch.object(diagnostics.threading,'Thread',self.ReaderThread):
       with self.assertRaises(diagnostics.Refusal) as refused:
        diagnostics.analyze(source,work,sdk,'void main() {}',SimpleNamespace(_stop_requested=False))
       self.assertEqual(str(refused.exception),'protocol');launch.assert_called_once()
      self.assertTrue(all(stream.closed for stream in (process.stdin,process.stdout,process.stderr)))
 def test_missing_optional_ack_results_preserve_existing_empty_object_behavior(self):
  with tempfile.TemporaryDirectory(prefix='asg-optional-results-') as root:
   source,work,sdk=self.fixture_paths(root)
   replies=[{'id':'1','result':{'version':'1.40.1'}},{'id':'2'},
    {'id':'3','result':{'errors':[]}},{'id':'4'}]
   process=SimpleNamespace(stdin=io.BytesIO(),stdout=io.BytesIO(b''.join((json.dumps(v)+'\n').encode() for v in replies)),
    stderr=io.BytesIO(),returncode=0,poll=lambda:0,wait=lambda timeout:0)
   with patch.object(diagnostics.subprocess,'Popen',return_value=process),patch.object(diagnostics.threading,'Thread',self.ReaderThread):
    self.assertEqual(diagnostics.analyze(source,work,sdk,'void main() {}',SimpleNamespace(_stop_requested=False)),[])
   self.assertTrue(all(stream.closed for stream in (process.stdin,process.stdout,process.stderr)))
 def test_reader_faults_never_pass_and_close_uncertainty_dominates_stop(self):
  raw=b''.join((json.dumps(v)+'\n').encode() for v in [
   {'id':'1','result':{'version':'1.40.1'}},{'id':'2','result':{}},
   {'id':'3','result':{'errors':[]}},{'id':'4','result':{}}])
  for channel in ('stdout','stderr'):
   for mode in ('read','close'):
    for late_stop in (False,True):
     with self.subTest(channel=channel,mode=mode,late_stop=late_stop),tempfile.TemporaryDirectory(prefix='asg-reader-fault-') as root:
      state=SimpleNamespace(_stop_requested=False);escaped=[]
      class FaultStream(io.BytesIO):
       def read1(self,size):
        part=super().read1(size)
        if not part and mode=='read':raise OSError('fixed reader fault')
        return part
       def close(self):
        if mode=='close':raise OSError('fixed close fault')
        super().close()
      class Thread:
       def __init__(self,*,target,args,daemon):self.target,self.args=target,args
       def start(self):
        try:self.target(*self.args)
        except BaseException as error:escaped.append(type(error).__name__)
       def join(self,timeout):
        if late_stop:state._stop_requested=True
       def is_alive(self):return False
      source,work,sdk=self.fixture_paths(root)
      process=SimpleNamespace(stdin=io.BytesIO(),stdout=FaultStream(raw) if channel=='stdout' else io.BytesIO(raw),
       stderr=FaultStream() if channel=='stderr' else io.BytesIO(),returncode=0,poll=lambda:0,wait=lambda timeout:0)
      try:
       with patch.object(diagnostics.subprocess,'Popen',return_value=process),patch.object(diagnostics.threading,'Thread',Thread):
        with self.assertRaises(diagnostics.Refusal) as refused:
         diagnostics.analyze(source,work,sdk,'void main() {}',state)
       expected='cleanup' if mode=='close' else 'stopped' if late_stop else 'protocol'
       self.assertEqual(str(refused.exception),expected)
       self.assertEqual(escaped,[])
       self.assertTrue(process.stdin.closed)
       if mode=='read':self.assertTrue(process.stdout.closed and process.stderr.closed)
      finally:
       for stream in (process.stdin,process.stdout,process.stderr):io.BytesIO.close(stream)
 def test_stopped_analysis_never_calls_subprocess(self):
  with tempfile.TemporaryDirectory(prefix='asg-stopped-launch-') as root:
   source,work,sdk=self.fixture_paths(root)
   with patch.object(diagnostics.subprocess,'Popen',side_effect=AssertionError('No child allowed')) as launch:
    with self.assertRaises(diagnostics.Refusal) as refused:
     diagnostics.analyze(source,work,sdk,'void main() {}\n',SimpleNamespace(_stop_requested=True))
   self.assertEqual(str(refused.exception),'stopped');launch.assert_not_called()

if __name__=='__main__':
 names=[n for n in SdkReviewTests.__dict__ if n.startswith('test_')];r=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite(SdkReviewTests(n) for n in names));raise SystemExit(not r.wasSuccessful())
