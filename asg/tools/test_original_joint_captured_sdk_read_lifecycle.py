# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in exact captured SDK-read fragment; no original native parent custody.
Inert SDK bytes are read only, never executed. No matching state is fabricated.
"""
from pathlib import Path
import hashlib,json,os,sys,time,types,tempfile,shutil,textwrap,subprocess,unittest,re

def _sdk_fragment_literal(source_text,name):
    if name not in ('_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointReadonlyCapsuleClose','_jointCapturedModulesRestore','_jointCapturedSdkReadReply'):
        raise ValueError('Unknown fixed SDK fragment')
    match=re.search(r"\bconst\s+"+re.escape(name)+r"\s*=\s*r'''(.*?)''';",source_text,re.DOTALL)
    if match is None:raise ValueError('Missing fixed raw SDK fragment: '+name)
    return match.group(1)

def run_owned_sdk_review(asg_root, source_text, mode):
    # Caller must review pinned text/tool hashes before invoking this body.
    import importlib
    sys.path.insert(0,str(asg_root/'tools'))
    from test_imported_joint_dart_diagnostics_protocol import W
    from test_joint_readonly_owner_native import _fixture,_snapshot,_make_sdk
    base=Path(tempfile.mkdtemp(prefix='asg-joint-sdk-review-')).resolve();okay=False
    names=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
    keys=['asg_snapshot_'+name[:-3] for name in names];absent=object();previous={key:sys.modules.get(key,absent) for key in keys}
    try:
        full=json.loads(W['request']);sdk=json.loads(full['sdk_review_request']);compared=_fixture(base,json.loads(sdk['comparison_request']))
        canonical=lambda d:json.dumps(d,ensure_ascii=False,separators=(',',':'))
        sdk_root,expected_identity=_make_sdk(base)
        sdk['comparison_request']=canonical(compared);sdk['sdk_root']=str(sdk_root)
        full['sdk_review_request']=canonical(sdk)
        approved=dict(expected_identity)
        if mode.startswith('identity:'):
            key=mode.split(':',1)[1]
            approved[key]=approved[key]+1 if type(approved[key]) is int else str(approved[key])+'-changed'
            if key=='version':approved[key]='3.12.1'
            elif key.endswith('sha256'):approved[key]='0'*64
            elif key=='root':approved[key]=str(sdk_root/'foreign')
        full['sdk_identity']=canonical(approved)
        full['replacement']=Path(compared['proposed_copy'],'lib/main.dart').read_bytes().decode('utf-8')
        raw=canonical(full);sources={name:(asg_root/'tools'/name).read_text() for name in names};sources['request.json']=raw
        tool_hashes={name:hashlib.sha256((asg_root/'tools'/name).read_bytes()).hexdigest() for name in names}
        before=_snapshot(base);effects=[];deadline=time.monotonic()+15
        def check():
            if time.monotonic()>=deadline:raise ValueError('deadline')
        guarded=set();state={};triggered=False;cleanup_calls=[];matched=[]
        def forbidden(*args,**kwargs):effects.append('forbidden');raise AssertionError('SDK/process/grant/parent operation')
        def verify():
            nonlocal triggered
            check()
            module=sys.modules.get(keys[0])
            if isinstance(module,types.ModuleType) and hasattr(module,'NonexecutingJobWorkspace') and id(module) not in guarded:
                for name in ('OwnedJobScratchGrant','OwnedJobBootstrapGrant','NonexecutingJobWorkspace','_StagedSdkAcquisition','OwnedAnalyzerProcess','OwnedAnalyzerPipes'):
                    setattr(module,name,forbidden)
                assert module.SdkAcquisition.__init__.__globals__ is module.__dict__
                guarded.add(id(module))
            owner=state.get('_owner')
            if owner is not None and id(owner) not in guarded:
                owner._open_parent_directory=forbidden
                real_open=owner.open
                def observed_open(name,flags,parent=None):
                    nonlocal triggered
                    fd=real_open(name,flags,parent)
                    if mode=='Stop-during-SDK' and name==b'dartaotruntime' and not triggered:
                        assert fd in owner.fds and state.get('_selected_sdk') is not None
                        triggered=True;state['_stopped']=True;owner.candidate.request_stop(None,None)
                    return fd
                owner.open=observed_open
                real_cleanup=owner.finish_cleanup
                def cleanup():
                    cleanup_calls.append(True)
                    matched.append(owner._copies_matching)
                    real_cleanup()
                    if mode=='cleanup-uncertain':owner.uncertain=True
                    if mode=='cleanup-exception':raise OSError('injected after actual cleanup')
                    if mode=='Stop-after-close':
                        state['_stopped']=True;owner.candidate.request_stop(None,None)
                owner.finish_cleanup=cleanup
                guarded.add(id(owner))
            if owner is not None and owner._copies_matching and not triggered:
                if mode=='Stop-after-bind' and state.get('_owner_state',{}).get('sdk_owner') is owner:
                    triggered=True;state['_stopped']=True;owner.candidate.request_stop(None,None)
                elif state.get('_sdk_sample') is not None:
                    if mode=='Stop-after-sample':
                        triggered=True;state['_stopped']=True;owner.candidate.request_stop(None,None)
                    elif mode=='module-substitution':
                        triggered=True;sys.modules[keys[2]]=object()
            if state.get('_stopped'):raise ValueError('stopped')
        body=''.join(_sdk_fragment_literal(source_text,name) for name in ('_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointReadonlyCapsuleClose','_jointCapturedModulesRestore','_jointCapturedSdkReadReply'))
        state.update(dict(types=types,os=os,sys=sys,json=json,hashlib=hashlib,_names=names,_sources=types.MappingProxyType(sources),_stopped=False,
            _deadline=deadline,_verify=verify,_check=check,c={'nonce':'a'*32,'request_sha256':hashlib.sha256(raw.encode()).hexdigest()},raw='supplied-context',_original={90:(1,)*9,91:(2,)*9,92:(3,)*9}))
        from unittest.mock import patch
        def inventory():
            with os.scandir('/dev/fd') as scan:return sorted(entry.name for entry in scan)
        fds_before=inventory()
        with patch.object(subprocess,'Popen',forbidden),patch.object(os,'system',forbidden):
            error=None
            try:exec(compile(textwrap.dedent(body),'<exact-owned-capsule-fragment>','exec'),state)
            except Exception as failure:error=failure
        owner=state.get('_owner')
        if error is not None:
            reader=state.get('_modules',{}).get('imported_linked_commit_copy_recheck')
            assert isinstance(error,(ValueError,OSError)) or reader is not None and type(error) is reader.Refusal
        early=mode=='identity:root'
        if early:
            assert owner is None and cleanup_calls==[] and matched==[]
        else:
            assert owner is not None and owner._closed and not owner.fds
            assert cleanup_calls==[True] and matched==[True]
            assert state['_owner_state'].get('sdk_owner') is None
            assert state['_owner_state']['sdk_invalidated'] is True
        assert not effects and inventory()==fds_before
        assert all(sys.modules.get(key,absent) is value for key,value in previous.items())
        assert _snapshot(base)==before
        assert tool_hashes=={name:hashlib.sha256((asg_root/'tools'/name).read_bytes()).hexdigest() for name in names}
        if mode=='baseline':
            assert error is None and not owner.uncertain
            reply=json.loads(state['reply'])
            assert reply['scope']=='asg-joint-original-sdk-read-precheck'
            assert reply['owner_matched'] is True and reply['owner_closed'] is True and reply['sdk_identity_matched'] is True
            assert reply['sdk_identity_sha256']==hashlib.sha256(canonical(expected_identity).encode()).hexdigest()
        else:
            assert error is not None and 'reply' not in state
            if mode in ('Stop-during-SDK','Stop-after-bind','Stop-after-sample','module-substitution'):assert triggered
            if mode.startswith('identity:') and not early:assert error.reason=='input_changed'
        okay=mode not in ('cleanup-uncertain','cleanup-exception')
        return {'mode':mode,'genuine_matching_reached':not early,'owner_closed':owner is None or owner._closed,
            'cleanup_calls':len(cleanup_calls),'effects':0,'fixture_unchanged':True,'fds_drained':True,
            'modules_restored':True,'tool_hashes_unchanged':True,'success_reply':mode=='baseline',
            'diagnostic_path':str(base) if not okay else None}
    finally:
        for key,value in previous.items():
            if value is absent:sys.modules.pop(key,None)
            else:sys.modules[key]=value
        if okay:shutil.rmtree(base)
        else:print('PRESERVED SDK-read diagnostic fixture:',base)


@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_RUN_JOINT_CAPTURED_SDK_LIFECYCLE')=='1',
    'Explicit owned-pair/inert-SDK fixture assignment required; no SDK execution evidence.')
class CapturedSdkReadLifecycleTests(unittest.TestCase):
    def run_mode(self,mode):
        root=Path(__file__).parents[1]
        text=(root/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
        result=run_owned_sdk_review(root,text,mode)
        self.assertTrue(result['modules_restored']);self.assertEqual(result['effects'],0)
        print(json.dumps(result,sort_keys=True))
    def test_actual_baseline(self):self.run_mode('baseline')
    def test_each_approved_identity_field(self):
        for key in ('root','version','runtime_sha256','analyzer_sha256','library_manifest_sha256','library_files','library_bytes'):
            with self.subTest(key=key):self.run_mode('identity:'+key)
    def test_Stop_during_actual_SDK_acquisition(self):self.run_mode('Stop-during-SDK')
    def test_Stop_after_bind(self):self.run_mode('Stop-after-bind')
    def test_Stop_after_actual_sample(self):self.run_mode('Stop-after-sample')
    def test_Stop_after_actual_close(self):self.run_mode('Stop-after-close')
    def test_namespace_substitution_after_sample(self):self.run_mode('module-substitution')
    def test_cleanup_uncertainty(self):self.run_mode('cleanup-uncertain')
    def test_cleanup_exception(self):self.run_mode('cleanup-exception')

if __name__=='__main__':unittest.main()
