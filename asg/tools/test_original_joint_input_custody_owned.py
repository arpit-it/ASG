# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Review-only opt-in owned-parent helper; distinct from Dart issuer evidence.
Each physical case runs in its OWN Python process/session. No SDK bytes execute.
"""
from pathlib import Path
import errno,hashlib,json,os,re,subprocess,sys,tempfile,unittest
sys.dont_write_bytecode=True

MODES=('baseline','Stop-first-duplicate','epoch-mismatch','ledger-mismatch','stamp-none','close-exception')
# Fixed test instrumentation only; no caller code/fence/source hook is accepted.
OBSERVER=r''' _fixture_real_verify=_verify
 _fixture_real_open=os.open;_fixture_real_fstat=os.fstat;_fixture_real_close=os.close
 _fixture_borrow_fd=None;_fixture_fault=False;_fixture_unknown=None
 _fixture_counts=dict(probe_after_unknown=0,close_after_unknown=0,retained_before_stamp=False)
 def _fixture_cells():
  origin=globals().get('_input_origin')
  if origin is None:return None
  method=origin.retire.__func__
  return dict(zip(method.__code__.co_freevars,(cell.cell_contents for cell in method.__closure__)))
 def _fixture_open(name,flags,*args,**kwargs):
  global _fixture_borrow_fd
  fd=_fixture_real_open(name,flags,*args,**kwargs)
  if (globals().get('_input_origin') is not None and name=='.'
      and kwargs.get('dir_fd') in (90,91) and _fixture_borrow_fd is None):
   _fixture_borrow_fd=fd
   if _case_mode=='Stop-first-duplicate':
    _stop(None,None)
  return fd
 def _fixture_fstat(fd):
  global _fixture_fault,_fixture_unknown
  if fd==_fixture_unknown:_fixture_counts['probe_after_unknown']+=1
  if fd==_fixture_borrow_fd and _case_mode=='stamp-none' and not _fixture_fault:
   cells=_fixture_cells();record=cells['borrowed'][-1]
   assert record[0]==fd and record[2] is None and cells['ledger'][fd] is None
   _fixture_counts['retained_before_stamp']=True
   _fixture_fault=True;_fixture_unknown=fd
   raise OSError('injected first stamp failure')
  return _fixture_real_fstat(fd)
 def _fixture_close(fd):
  global _fixture_fault,_fixture_unknown
  if fd==_fixture_unknown:_fixture_counts['close_after_unknown']+=1
  _fixture_real_close(fd)
  if fd==_fixture_borrow_fd and _case_mode=='close-exception' and not _fixture_fault:
   _fixture_fault=True;_fixture_unknown=fd
   raise OSError('injected after real close')
 def _fixture_verify():
  global _fixture_fault,_fixture_unknown
  _fixture_real_verify()
  module=sys.modules.get('asg_snapshot_imported_linked_dart_diagnostics')
  if module is not None and hasattr(module,'NonexecutingJobWorkspace'):
   for name in ('OwnedJobScratchGrant','OwnedJobBootstrapGrant','NonexecutingJobWorkspace','_StagedSdkAcquisition','OwnedAnalyzerProcess','OwnedAnalyzerPipes'):
    setattr(module,name,_fixture_forbidden)
  cells=_fixture_cells()
  if cells is not None and cells['borrowed'] and not _fixture_fault:
   fd,epoch,stamp=cells['borrowed'][0]
   if stamp is not None and _case_mode in ('epoch-mismatch','ledger-mismatch'):
    _fixture_fault=True;_fixture_unknown=fd
    if _case_mode=='epoch-mismatch':cells['epochs'][fd]=object()
    else:cells['ledger'][fd]=('foreign','binding')
 _verify=_fixture_verify
 os.open=_fixture_open;os.fstat=_fixture_fstat;os.close=_fixture_close
'''

def _raw(text,name):
    allowed=('_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose','_originalParentCaptureBody',
       '_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointOriginalInputCustody',
       '_jointReadonlyCapsuleClose','_jointCapturedModulesRestore','_jointOriginalInputCustodyReply',
       '_originalParentCaptureTail','_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain')
    if name not in allowed:raise ValueError('Unknown fixed input fragment')
    match=re.search(r'\bconst\s+'+re.escape(name)+r"\s*=\s*r'''(.*?)''';",text,re.DOTALL)
    if match is None:raise ValueError('Missing fixed input fragment: '+name)
    return match.group(1)

def owned_case(mode):
    """Must execute only in the explicitly assigned isolated child/session."""
    if mode not in MODES or sys.platform!='darwin' or os.getpgrp()!=os.getpid():raise ValueError('Isolated Darwin helper session required')
    from test_imported_joint_dart_diagnostics_protocol import W
    from test_joint_readonly_owner_native import _fixture,_snapshot,_make_sdk
    root=Path(__file__).parents[1];text=(root/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
    base=Path(tempfile.mkdtemp(prefix='asg-input-custody-owned-')).resolve();clean=False
    sys.stderr.write('OWNED INPUT FIXTURE '+str(base)+'\n')
    def inventory():
        with os.scandir('/dev/fd') as scan:return {int(entry.name) for entry in scan}
    inventory_before=inventory()
    # Fresh isolated helper owns its FD namespace; refuse occupied roles before dup2.
    for fd in (90,91,92):
        try:os.fstat(fd)
        except OSError as error:
            if error.errno!=errno.EBADF:raise
        else:raise RuntimeError('Reserved fixture role already occupied; preserve '+str(base))
    full=json.loads(W['request']);sdk=json.loads(full['sdk_review_request']);pair=_fixture(base,json.loads(sdk['comparison_request']));sdk_root,identity=_make_sdk(base)
    canonical=lambda value:json.dumps(value,ensure_ascii=False,separators=(',',':'))
    sdk['comparison_request']=canonical(pair);sdk['sdk_root']=str(sdk_root);full['sdk_review_request']=canonical(sdk)
    full['replacement']=Path(pair['proposed_copy'],'lib/main.dart').read_bytes().decode('utf-8');full['sdk_identity']=canonical(identity);intent=canonical(full)
    container=base/'native-owned';container.mkdir(mode=0o700)
    transport=container/'transport-abcdef12';transport.mkdir(mode=0o700)
    workspace=container/'workspace-parent-abcdef12';workspace.mkdir(mode=0o700)
    nonce='a'*32;stage=workspace/('stage-parent-'+nonce);stage.mkdir(mode=0o700)
    names=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
    blobs={name:(root/'tools'/name).read_bytes() for name in names};blobs['request.json']=intent.encode()
    for name,body in blobs.items():
        p=transport/name;p.write_bytes(body);p.chmod(0o600)
    for target,parent in zip((90,91,92),(transport,workspace,stage)):
        fd=os.open(parent,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW|os.O_CLOEXEC)
        try:os.dup2(fd,target,inheritable=False)
        finally:os.close(fd)
    stats=[os.fstat(fd) for fd in (90,91,92)]
    context=dict(version=5,scope='imported-joint-dart-source-only-staging-launch',root=str(transport),device=stats[0].st_dev,inode=stats[0].st_ino,nonce=nonce,
        request_sha256=hashlib.sha256(intent.encode()).hexdigest(),request_byte_length=len(intent.encode()),
        assets=[dict(name=name,byte_length=len(blobs[name]),sha256=hashlib.sha256(blobs[name]).hexdigest()) for name in names],budget_ms=30000,
        workspace_root=str(workspace),workspace_device=stats[1].st_dev,workspace_inode=stats[1].st_ino,
        staging_root=str(stage),staging_device=stats[2].st_dev,staging_inode=stats[2].st_ino)
    before=_snapshot(base);tool_hashes={name:hashlib.sha256(body).hexdigest() for name,body in blobs.items() if name!='request.json'}
    parts=('_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose','_originalParentCaptureBody',
       '_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointOriginalInputCustody',
       '_jointReadonlyCapsuleClose','_jointCapturedModulesRestore','_jointOriginalInputCustodyReply',
       '_originalParentCaptureTail','_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain')
    # Add only this closed observer AFTER genuine original parent/source capture.
    program=''.join(_raw(text,name)+(OBSERVER if name=='_originalParentCaptureBody' else '') for name in parts)
    compile(program,'<fixed-owned-parent-test>','exec')
    if len(program.encode())>32768:raise ValueError('Owned test program exceeds fixed category')
    import contextlib,io,types
    missing=object();previous={key:sys.modules.get(key,missing) for key in ('asg_snapshot_'+name[:-3] for name in names)}
    output,errors=io.StringIO(),io.StringIO();effects=[]
    def forbidden(*a,**kw):effects.append(1);raise AssertionError('Process/SDK execution/grant forbidden')
    ns=dict(_case_mode=mode,_fixture_forbidden=forbidden,__name__='__main__')
    real_open,real_fstat,real_close=os.open,os.fstat,os.close
    old_argv=sys.argv;sys.argv=['fixed-owned-input-case',canonical(context)]
    from unittest.mock import patch
    try:
        with patch.object(subprocess,'Popen',forbidden),patch.object(os,'system',forbidden),contextlib.redirect_stdout(output),contextlib.redirect_stderr(errors):
            try:exec(compile(program,'<fixed-owned-parent-test>','exec'),ns)
            except SystemExit as error:code=error.code
    finally:
        os.open,os.fstat,os.close=real_open,real_fstat,real_close;sys.argv=old_argv
    assert not effects and _snapshot(base)==before
    assert tool_hashes=={name:hashlib.sha256((root/'tools'/name).read_bytes()).hexdigest() for name in names}
    assert all(sys.modules.get(key,missing) is value for key,value in previous.items())
    origin=ns.get('_input_origin');assert origin is not None
    method=origin.retire.__func__;cells=dict(zip(method.__code__.co_freevars,(cell.cell_contents for cell in method.__closure__)))
    quarantine=cells['quarantine'];unknown=mode not in ('baseline','Stop-first-duplicate')
    assert len(quarantine)>0 if unknown else not quarantine
    assert ns['_fixture_counts']['probe_after_unknown']==0 and ns['_fixture_counts']['close_after_unknown']==0
    if mode=='stamp-none':assert ns['_fixture_counts']['retained_before_stamp'] is True
    if mode=='baseline':
        reply=json.loads(output.getvalue())
        assert code==0 and reply['scope']=='asg-joint-original-input-custody-precheck'
        assert reply['input_parent_count']==2 and reply['input_retired'] is True
        assert reply['request_sha256']==hashlib.sha256(intent.encode()).hexdigest()
        assert reply['context_sha256']==hashlib.sha256(canonical(context).encode()).hexdigest()
        assert reply['nested_request_sha256']==hashlib.sha256(full['sdk_review_request'].encode()).hexdigest()
        assert reply['sdk_identity_sha256']==hashlib.sha256(full['sdk_identity'].encode()).hexdigest()
        assert all(reply[key] is True for key in ('owner_matched','owner_closed','sdk_identity_matched'))
        for target,key in ((90,'transport'),(91,'workspace'),(92,'staging')):assert reply[key]==list(ns['_original'][target])
    else:assert code!=0 and output.getvalue()==''
    # Unknown slot is NEVER sampled/closed by this driver. Process exit, not a
    # synthetic cleanup, ends its lifetime; diagnostic filesystem is preserved.
    if unknown:assert ns['_uncertain'] is True
    if not unknown:
        assert ns['_fds']=={} and cells['epochs']=={}
        remaining=inventory()
        assert remaining==inventory_before and not remaining.intersection({90,91,92})
        import shutil;shutil.rmtree(base);clean=True
    return dict(mode=mode,actual_owned_three_parents=True,Dart_original_issuer_proven=False,
        success_reply=mode=='baseline',quarantine=[record for record,epoch in quarantine],
        probe_after_unknown=0,close_after_unknown=0,snapshots_unchanged=True,tool_hashes_unchanged=True,
        diagnostic_path=None if clean else str(base))

@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_RUN_JOINT_INPUT_OWNED')=='1',
    'Explicit isolated owned-parent assignment required; no native Dart issuer claim.')
class OwnedInputCustodyTests(unittest.TestCase):
    def test_serial_owned_cases(self):
        for mode in MODES:
            with self.subTest(mode=mode):
                run=subprocess.run([sys.executable,'-B',__file__,'--owned-case',mode],capture_output=True,text=True,start_new_session=True,close_fds=True,timeout=60)
                self.assertEqual(run.returncode,0,msg=run.stdout+run.stderr)
                result=json.loads(run.stdout);self.assertEqual(result['mode'],mode)
                print(json.dumps(result,sort_keys=True))

if __name__=='__main__':
    if len(sys.argv)==3 and sys.argv[1]=='--owned-case':
        if os.environ.get('ASG_RUN_JOINT_INPUT_OWNED')!='1':raise SystemExit('Explicit owned assignment required')
        print(json.dumps(owned_case(sys.argv[2]),sort_keys=True))
    else:unittest.main()
