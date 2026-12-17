# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Portable fixed-fragment consistency; no native ownership positive."""
from pathlib import Path
import builtins, contextlib, hashlib, json, os, subprocess, sys, textwrap, types, unittest, ast, re
from unittest.mock import patch
# Existing source files read only; never rewrite captured source.
ROOT=Path(__file__).parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from test_imported_joint_dart_diagnostics_protocol import W
text=(ROOT/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
marker="const _jointCapturedModulesPrecheck = r'''"
_parts=('_jointCapturedModulesLoad','_jointCapturedModulesRestore','_jointCapturedModulesReply')
_composition=re.search(r"const _jointCapturedModulesPrecheck\s*=\s*'([^']*)';",text)
assert _composition is not None and _composition.group(1)==''.join('$'+part for part in _parts)
fragment=''.join(text.split("const "+part+" = r'''",1)[1].split("''';",1)[0] for part in _parts)
names=('imported_linked_dart_diagnostics.py','imported_linked_commit_edit_comparison.py','imported_linked_commit_copy_recheck.py','prepare_self_candidate.py')
sources={name:(ROOT/'tools'/name).read_text() for name in names}
sources['request.json']=W['request']
keys=['asg_snapshot_'+name[:-3] for name in names]

def run_case(mode):
    sentinels={key:object() for key in keys};missing=object()
    previous={key:sys.modules.get(key,missing) for key in keys}
    sys.modules.update(sentinels)
    effects=[];checks=[];changed=False
    state=dict(types=types,sys=sys,hashlib=hashlib,json=json,os=os,
        _names=names,_sources=types.MappingProxyType(sources),_stopped=mode=='before',
        c={'nonce':'a'*32,'request_sha256':hashlib.sha256(W['request'].encode()).hexdigest()},
        raw='supplied context',_original={90:(1,)*9,91:(2,)*9,92:(3,)*9})
    def foreign_stop():raise AssertionError('foreign function must never be called')
    def check():
        if state['_stopped']:raise ValueError('stopped')
    def verify():
        nonlocal changed
        checks.append(1);check()
        candidate=sys.modules.get(keys[-1])
        loaded=isinstance(candidate,types.ModuleType) and candidate is not sentinels[keys[-1]]
        # Observe actual module objects only; never alter captured source strings.
        if loaded and not changed and hasattr(candidate,'check_stop'):
            functions=('_precheck_joint_captured_request','joint_request','canonical','check_stop')
            for key,function in zip(keys,functions):
                module=sys.modules[key]
                assert type(module) is types.ModuleType
                assert module.__name__==key
                assert getattr(module,function).__globals__ is module.__dict__
            changed=True
            if mode=='candidate-stop':
                state['_stopped']=True;candidate.request_stop(None,None)
            elif mode=='foreign-globals':candidate.check_stop=foreign_stop
            elif mode=='module-replacement':sys.modules[keys[1]]=object()
            elif mode=='post-load-revocation':raise ValueError('revoked')
    def forbidden(*args,**kwargs):effects.append(1);raise AssertionError('forbidden effect')
    state.update(_verify=verify,_check=check)
    try:
        with contextlib.ExitStack() as stack:
            for obj,name in [(builtins,'open'),(os,'open'),(os,'stat'),(os,'scandir'),(os,'dup'),(subprocess,'Popen')]:
                stack.enter_context(patch.object(obj,name,forbidden))
            try:exec(compile(textwrap.dedent(fragment),'<exact-fixed-captured-fragment>','exec'),state)
            except ValueError:
                assert mode!='success'
            else:
                assert mode=='success'
                reply=json.loads(state['reply']);assert reply['prechecked_modules']==4
        assert not effects
        assert all(sys.modules.get(key) is value for key,value in sentinels.items())
        return {'mode':mode,'checks':len(checks),'effects':0,'previous_keys_restored':True}
    finally:
        for key,value in previous.items():
            if value is missing:sys.modules.pop(key,None)
            else:sys.modules[key]=value

class JointCapturedPrecheckTests(unittest.TestCase):
    def test_success_restores_prior_modules(self):self.assertTrue(run_case('success')['previous_keys_restored'])
    def test_prior_Stop_restores_prior_modules(self):self.assertTrue(run_case('before')['previous_keys_restored'])
    def test_candidate_Stop_restores_prior_modules(self):self.assertTrue(run_case('candidate-stop')['previous_keys_restored'])
    def test_foreign_globals_refuse_and_restore(self):self.assertTrue(run_case('foreign-globals')['previous_keys_restored'])
    def test_module_replacement_refuses_and_restores(self):self.assertTrue(run_case('module-replacement')['previous_keys_restored'])
    def test_post_load_revocation_restores(self):self.assertTrue(run_case('post-load-revocation')['previous_keys_restored'])
    def test_full_closed_program_compiles_with_one_shared_pipeline(self):
        from test_imported_linked_dart_diagnostics import bootstrap_entry_source
        parts=('_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose',
            '_originalParentCaptureBody','_jointCapturedModulesPrecheck','_originalParentCaptureTail',
            '_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain')
        expected=''.join('$'+part for part in parts)
        declaration=re.search(r"const importedJointDartCapturedSnapshotPrecheck\s*=\s*'([^']*)';",text)
        self.assertIsNotNone(declaration)
        self.assertEqual(declaration.group(1),expected)
        program=''.join(fragment if part=='_jointCapturedModulesPrecheck' else bootstrap_entry_source(part) for part in parts)
        self.assertLessEqual(len(program.encode('utf-8')),32768)
        compile(program,'<fixed-joint-captured-precheck>','exec')
        tree=ast.parse(program)
        for name in ('_capture','_catalog','_retire','_verify','_path','_sig'):
            with self.subTest(name=name):
                self.assertEqual(sum(isinstance(n,ast.FunctionDef) and n.name==name for n in ast.walk(tree)),1)

if __name__=='__main__':unittest.main()
