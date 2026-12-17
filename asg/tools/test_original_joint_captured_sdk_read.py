# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Static fixed SDK-read compatibility only. Never executes captured programs."""
from pathlib import Path
import ast,hashlib,re,unittest
from test_imported_linked_dart_diagnostics import bootstrap_entry_source
from test_original_joint_captured_owner_lifecycle import _capsule_fragment_literal

class CapturedSdkReadStaticTests(unittest.TestCase):
    def text(self):return (Path(__file__).parents[1]/'lib/services/imported_linked_dart_bootstrap_entry.dart').read_text()
    def parts(self,text,name,parts):
        match=re.search(r"const "+re.escape(name)+r"\s*=\s*'([^']*)';",text)
        self.assertIsNotNone(match)
        self.assertEqual(match.group(1),''.join('$'+part for part in parts))
        return ''.join(_capsule_fragment_literal(text,part) if part=='_jointReadonlyCapsuleBody' else bootstrap_entry_source(part) for part in parts)
    def test_original_capsule_program_bytes_unchanged(self):
        text=self.text()
        program=self.parts(text,'importedJointDartReadonlyCapsulePrecheck',(
            '_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose','_originalParentCaptureBody',
            '_jointCapturedModulesLoad','_jointReadonlyCapsuleBody','_jointCapturedModulesRestore','_jointReadonlyCapsuleReply',
            '_originalParentCaptureTail','_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain'))
        self.assertEqual(hashlib.sha256(program.encode()).hexdigest(),'8d9544767a864ba6a60a78d343004f01e66aed955748f8ebdec38458b9d11b20')
    def test_new_closed_program_compiles_and_keeps_one_authority_pipeline(self):
        text=self.text()
        program=self.parts(text,'importedJointDartCapturedSdkReadPrecheck',(
            '_originalParentCapturePrefix','_jointCapturedParentStop','_jointParentPurpose','_originalParentCaptureBody',
            '_jointCapturedModulesLoad','_jointReadonlyCapsuleAcquireBind','_jointCapturedSdkRead','_jointReadonlyCapsuleClose',
            '_jointCapturedModulesRestore','_jointCapturedSdkReadReply','_originalParentCaptureTail',
            '_jointCapturedPrecheckFinish','_importedLinkedDartStagingDrain'))
        self.assertLessEqual(len(program.encode()),32768)
        compile(program,'<fixed-SDK-read-compile-only>','exec')
        tree=ast.parse(program)
        for name in ('_capture','_catalog','_retire','_verify','_path','_sig'):
            with self.subTest(name=name):self.assertEqual(sum(isinstance(n,ast.FunctionDef) and n.name==name for n in ast.walk(tree)),1)
        calls={n.func.attr if isinstance(n.func,ast.Attribute) else n.func.id for n in ast.walk(tree) if isinstance(n,ast.Call) and isinstance(n.func,(ast.Name,ast.Attribute))}
        self.assertFalse(calls & {'Popen','adopt','create_staging_bootstrap','NonexecutingJobWorkspace','_stage_original_workspace'})
        self.assertTrue({'SdkAcquisition','acquire_readonly','fence','finish_cleanup','_bind_captured_sdk_owner'} <= calls)

if __name__=='__main__':unittest.main()
