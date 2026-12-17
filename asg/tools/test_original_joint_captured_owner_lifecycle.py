# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in owned-pair fragment lifecycle; not ORIGINAL native parent custody."""
from pathlib import Path
import hashlib,json,os,sys,time,types,tempfile,shutil,textwrap,subprocess,unittest,re

def _capsule_fragment_literal(source_text,name):
    if name not in ('_jointReadonlyCapsuleBody','_jointReadonlyCapsuleAcquireBind','_jointReadonlyCapsuleClose','_jointCapturedModulesLoad','_jointCapturedModulesRestore','_jointReadonlyCapsuleReply'):raise ValueError('Unknown fixed fragment')
    if name=='_jointReadonlyCapsuleBody':
        parts=('_jointReadonlyCapsuleAcquireBind','_jointReadonlyCapsuleClose')
        declaration=re.search(r"const _jointReadonlyCapsuleBody\s*=\s*'([^']*)';",source_text)
        assert declaration is not None and declaration.group(1)==''.join('$'+part for part in parts)
        return ''.join(_capsule_fragment_literal(source_text,part) for part in parts)
    return source_text.split('const '+name+" = r'''",1)[1].split("''';",1)[0]

def run_owned_capsule_review(asg_root, source_text, mode):
    # Caller must review pinned text/tool hashes before invoking this body.
    import importlib
    sys.path.insert(0,str(asg_root/'tools'))
    from test_imported_joint_dart_diagnostics_protocol import W
    from test_joint_readonly_owner_native import _fixture,_snapshot
    base=Path(tempfile.mkdtemp(prefix='asg-joint-capsule-review-')).resolve();okay=False
    names=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
    keys=['asg_snapshot_'+name[:-3] for name in names];absent=object();previous={key:sys.modules.get(key,absent) for key in keys}
    try:
        full=json.loads(W['request']);sdk=json.loads(full['sdk_review_request']);compared=_fixture(base,json.loads(sdk['comparison_request']))
        canonical=lambda d:json.dumps(d,ensure_ascii=False,separators=(',',':'))
        sdk['comparison_request']=canonical(compared);full['sdk_review_request']=canonical(sdk)
        full['replacement']=Path(compared['proposed_copy'],'lib/main.dart').read_bytes().decode('utf-8')
        raw=canonical(full);sources={name:(asg_root/'tools'/name).read_text() for name in names};sources['request.json']=raw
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
                for name in ('SdkAcquisition','OwnedJobScratchGrant','OwnedJobBootstrapGrant','NonexecutingJobWorkspace','_StagedSdkAcquisition','OwnedAnalyzerProcess','OwnedAnalyzerPipes'):
                    setattr(module,name,forbidden)
                guarded.add(id(module))
            owner=state.get('_owner')
            if owner is not None and id(owner) not in guarded:
                owner._open_parent_directory=forbidden
                real_cleanup=owner.finish_cleanup
                def cleanup():
                    cleanup_calls.append(True)
                    matched.append(owner._copies_matching)
                    real_cleanup()
                    if mode=='cleanup-uncertain':owner.uncertain=True
                    if mode=='cleanup-exception':raise OSError('injected after actual cleanup')
                owner.finish_cleanup=cleanup
                guarded.add(id(owner))
            if owner is not None and owner._copies_matching and not triggered:
                if mode=='Stop-after-acquire':
                    triggered=True;state['_stopped']=True;owner.candidate.request_stop(None,None)
                elif mode=='module-substitution':
                    triggered=True;sys.modules[keys[2]]=object()
                elif mode=='Stop-after-bind' and state.get('_owner_state',{}).get('sdk_owner') is owner:
                    triggered=True;state['_stopped']=True;owner.candidate.request_stop(None,None)
            if state.get('_stopped'):raise ValueError('stopped')
        body=''.join(_capsule_fragment_literal(source_text,name) for name in ('_jointCapturedModulesLoad','_jointReadonlyCapsuleBody','_jointCapturedModulesRestore','_jointReadonlyCapsuleReply'))
        state.update(dict(types=types,os=os,sys=sys,json=json,hashlib=hashlib,_names=names,_sources=types.MappingProxyType(sources),_stopped=False,
            _deadline=deadline,_verify=verify,_check=check,c={'nonce':'a'*32,'request_sha256':hashlib.sha256(raw.encode()).hexdigest()},raw='supplied-context',_original={90:(1,)*9,91:(2,)*9,92:(3,)*9}))
        from unittest.mock import patch
        def inventory():
            with os.scandir('/dev/fd') as scan:return sorted(entry.name for entry in scan)
        fds_before=inventory()
        with patch.object(subprocess,'Popen',forbidden),patch.object(os,'system',forbidden):
            error=None
            try:exec(compile(textwrap.dedent(body),'<exact-owned-capsule-fragment>','exec'),state)
            except (ValueError,OSError) as failure:error=failure
        owner=state['_owner']
        assert owner is not None and owner._closed and not owner.fds
        assert cleanup_calls==[True] and matched==[True]
        assert not effects and inventory()==fds_before
        assert state['_owner_state'].get('sdk_owner') is None
        assert state['_owner_state']['sdk_invalidated'] is True
        assert all(sys.modules.get(key,absent) is value for key,value in previous.items())
        assert _snapshot(base)==before
        if mode=='baseline':
            assert error is None and not owner.uncertain
            reply=json.loads(state['reply'])
            assert reply['scope']=='asg-joint-original-readonly-capsule'
            assert reply['owner_matched'] is True and reply['owner_closed'] is True
        else:
            assert error is not None and 'reply' not in state
            if mode.startswith('Stop') or mode=='module-substitution':assert triggered
        # Injected uncertain/exception verdicts preserve diagnostic artifacts even
        # though this fixture's real cleanup has drained its actual descriptors.
        okay=mode not in ('cleanup-uncertain','cleanup-exception')
        return {'mode':mode,'genuine_matching_reached':True,'owner_closed':True,
            'cleanup_calls':1,'effects':0,'fixture_unchanged':True,'fds_drained':True,
            'modules_restored':True,'success_reply':mode=='baseline',
            'diagnostic_path':str(base) if not okay else None}
    finally:
        for key,value in previous.items():
            if value is absent:sys.modules.pop(key,None)
            else:sys.modules[key]=value
        if okay:shutil.rmtree(base)
        else:print('PRESERVED unrun/review fixture:',base)


class CapsuleLiteralCompatibilityTests(unittest.TestCase):
    def test_exact_old_capsule_body_golden_and_closed_resolver(self):
        text=(Path(__file__).parents[1]/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
        body=_capsule_fragment_literal(text,'_jointReadonlyCapsuleBody')
        self.assertEqual(hashlib.sha256(body.encode()).hexdigest(),'0e37f84612c3634b37af9dd515043de0440f33b9447185a97ca693549c55f6cf')
        with self.assertRaises(ValueError):_capsule_fragment_literal(text,'unknown_permission')
        composed=''.join(_capsule_fragment_literal(text,name) for name in ('_jointCapturedModulesLoad','_jointReadonlyCapsuleBody','_jointCapturedModulesRestore','_jointReadonlyCapsuleReply'))
        compile(textwrap.dedent(composed),'<fixed-old-capsule-fragment>','exec')

@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_RUN_JOINT_CAPSULE_LIFECYCLE')=='1',
    'Explicit owned-pair lifecycle assignment required; no SDK/native producer evidence.')
class JointCapsuleLifecycleTests(unittest.TestCase):
    def run_mode(self, mode):
        root=Path(__file__).parents[1]
        text=(root/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
        result=run_owned_capsule_review(root,text,mode)
        self.assertTrue(result['genuine_matching_reached'])
        self.assertEqual(result['cleanup_calls'],1)
        self.assertTrue(result['modules_restored'])
        print(json.dumps(result,sort_keys=True))
    def test_actual_baseline(self):self.run_mode('baseline')
    def test_actual_Stop_after_acquire(self):self.run_mode('Stop-after-acquire')
    def test_actual_Stop_after_bind(self):self.run_mode('Stop-after-bind')
    def test_actual_module_substitution(self):self.run_mode('module-substitution')
    def test_actual_cleanup_uncertainty(self):self.run_mode('cleanup-uncertain')
    def test_actual_cleanup_exception(self):self.run_mode('cleanup-exception')

if __name__=='__main__':unittest.main()
