# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Opt-in owned pair and inert SDK reads. Never runs SDK or project programs.

Default discovery skips BOTH native methods. Explicit sole Mac assignment is
required. Supplied history labels are fixed fixtures, not original authority.
"""
import hashlib,json,os,shutil,stat,sys,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
import imported_linked_dart_diagnostics as k
import imported_linked_commit_edit_comparison as c
import imported_linked_commit_copy_recheck as r
import prepare_self_candidate as candidate
from test_imported_joint_dart_diagnostics_protocol import W

PAIR_MODES=('baseline','stop_before','deadline_before','stop_after_first_fd','unsafe_run_mode','symlink_file','changed_after_catalog','close_uncertain')
SDK_MODES=('baseline','foreign_raw','foreign_candidate','foreign_comparison','foreign_reader','foreign_intent','sdk_geometry','invalid_sdk_version','symlink_snapshot','Stop_after_pair','deadline_after_pair','Stop_during_sdk','sdk_identity_changed')
from types import ModuleType

def _sha(b):return hashlib.sha256(b).hexdigest()

def _forbidden(*a,**kw):raise AssertionError('SDK/process/grant/staging _forbidden')

def _snapshot(base):
    result={}
    def visit(p):
        s=p.lstat();row={'mode':stat.S_IMODE(s.st_mode),'kind':stat.S_IFMT(s.st_mode),'device':s.st_dev,'inode':s.st_ino}
        if stat.S_ISREG(s.st_mode):row.update(bytes=s.st_size,sha256=_sha(p.read_bytes()))
        elif stat.S_ISLNK(s.st_mode):row['target']=os.readlink(p)
        elif not stat.S_ISDIR(s.st_mode):raise AssertionError('_fixture special file')
        result[str(p.relative_to(base))]=row
        if stat.S_ISDIR(s.st_mode):
            for q in sorted(p.iterdir(),key=lambda p:p.name.encode()):visit(q)
    visit(base);return result

def _oid(kind,body):return hashlib.sha1(kind+b' '+str(len(body)).encode()+b'\0'+body).digest()

def _facts(folder):
    fingerprint=hashlib.sha256(b'ASG candidate tree v1\0');counts={'files':0,'directories':0,'bytes':0}
    def visit(parent,prefix=b''):
        counts['directories']+=1;rows=[]
        for p in sorted(parent.iterdir(),key=lambda p:p.name.encode()):
            name=p.name.encode();relative=prefix+name
            if p.is_dir():
                fingerprint.update(b'D'+relative+b'\0');tree=visit(p,relative+b'/');rows.append((name+b'/',b'40000 '+name+b'\0'+tree))
            else:
                body=p.read_bytes();executable=bool(p.stat().st_mode&stat.S_IXUSR)
                counts['files']+=1;counts['bytes']+=len(body)
                fingerprint.update((b'X' if executable else b'F')+relative+b'\0'+hashlib.sha256(body).digest())
                rows.append((name,(b'100755 ' if executable else b'100644 ')+name+b'\0'+_oid(b'blob',body)))
        return _oid(b'tree',b''.join(v for _,v in sorted(rows)))
    tree=visit(folder).hex();return {**counts,'tree':tree,'fingerprint':fingerprint.hexdigest()}

def _fixture(base,template):
    source=base/'source';source.mkdir();(source/'AGENTS.md').write_bytes(b'SEPARATE SOURCE DOC CANARY\n');(source/'README.md').write_bytes(b'OWNER README CANARY\n')
    private=base/'common/worktrees/owned';private.mkdir(parents=True)
    outside=base/'outside';outside.mkdir();(outside/'canary').write_bytes(b'OUTSIDE PAIR CANARY NEVER ACQUIRED\n')
    d=dict(template);d.update(root=str(source),metadata_root=str(private),common_root=str(base/'common'),python=str(Path(sys.executable).resolve(strict=True)))
    for side,run,body in [('original','asg-self-candidate-1234abcd',b'// fixed original\r\n'),('proposed','asg-self-candidate-5678abcd',b'// fixed proposed\r\n')]:
        destination=base/side;destination.mkdir();parent=destination/run;parent.mkdir(mode=0o700)
        folder=parent/('source-'+d['commit']);folder.mkdir()
        for directory in ('lib','assets','tool','empty-directory'):(folder/directory).mkdir()
        files={'lib/main.dart':body,'assets/binary.bin':b'\x00\xff\x7f\x00','assets/empty.bin':b'','tool/inert.sh':b'INERT FIXTURE BYTES; NEVER EXECUTED\n'}
        for name,value in files.items():
            p=folder/name;p.write_bytes(value);p.chmod(0o755 if name=='tool/inert.sh' else 0o644)
        meta=_facts(folder)
        d.update({side+'_destination':str(destination),side+'_run':run,side+'_copy':str(folder)})
        for key,value in meta.items():d[side+'_'+key]=value
        before='before' if side=='original' else 'after'
        d.update({before+'_mode':'100644',before+'_git_blob':_oid(b'blob',body).hex(),before+'_sha256':_sha(body),before+'_byte_length':len(body)})
    return d

def _pair_case(base,mode,k,c,r,candidate,template):
    d=_fixture(base,template);events=[];original=Path(d['original_copy']);proposed=Path(d['proposed_copy'])
    if mode=='unsafe_run_mode':(proposed.parent).chmod(0o755)
    if mode=='symlink_file':
        (proposed/'assets/binary.bin').unlink();(proposed/'assets/binary.bin').symlink_to(base/'outside/canary')
    d=c.joint_request(c.canonical(d),r)
    before=_snapshot(base);inventory=k._runtime_descriptors();owner=None;reason=None;cleanup=None
    candidate._stop_requested=False
    expected={'baseline':None,'stop_before':'stopped','deadline_before':'deadline','stop_after_first_fd':'stopped','unsafe_run_mode':'invalid_output','symlink_file':'invalid_output','changed_after_catalog':'input_changed','close_uncertain':'cleanup_uncertain'}[mode]
    try:
        owner=k.joint_readonly_acquisition_owner_class(c,r)(d,candidate)
        if mode=='stop_before':candidate._stop_requested=True
        if mode=='deadline_before':owner.deadline=0
        if mode=='stop_after_first_fd':
            opened=owner.open
            def stop_after_open(*a,**kw):
                fd=opened(*a,**kw);assert fd in owner.fds;events.append('actual_readonly_fd_retained');candidate._stop_requested=True;return fd
            owner.open=stop_after_open
        if mode=='changed_after_catalog':
            walk=owner.group_walk
            def replace_after_catalog(group):
                value=walk(group)
                if not events:
                    old=original/'lib/main.dart';saved=old.with_name('main.retained');old.rename(saved);old.write_bytes(b'// foreign replacement\n');old.chmod(0o644)
                    events.append('owned_fixture_selected_identity_replaced_after_actual_walk')
                return value
            owner.group_walk=replace_after_catalog
        if mode=='close_uncertain':
            close=owner.close
            def uncertain_after_actual_close(fd):
                result=close(fd)
                if not events:
                    events.append('actual_fd_closed_then_injected_uncertainty');owner.uncertain=True;raise r.Refusal('cleanup_uncertain')
                return result
            owner.close=uncertain_after_actual_close
        try:owner.acquire_copies_readonly()
        except (OSError,ValueError,UnicodeError,r.Refusal) as e:
            reason=e.reason if isinstance(e,r.Refusal) else 'invalid_output'
        if reason is None:
            assert mode=='baseline' and owner._copies_matching
            assert len(owner.groups)==2 and all(g['sets'] for g in owner.groups)
            events.append('actual_original_complete_pair_readset_matching')
        assert reason==expected,(mode,reason,expected)
    finally:
        if owner is not None:
            try:owner.finish_cleanup()
            except r.Refusal as e:cleanup=e.reason
        candidate._stop_requested=False
    assert owner is not None
    assert not owner.fds and not owner.scans
    assert owner._bootstrap_grant is None and owner._bootstrap_transport is None and owner._workspace_manager is None and owner._job_scratch==[]
    assert owner._sdk_parent_retirement is None and owner._sdk_parent_epochs=={}
    assert cleanup==('cleanup_uncertain' if mode=='close_uncertain' else None),(mode,cleanup)
    assert k._runtime_descriptors()==inventory,'descriptor count changed'
    after=_snapshot(base)
    if mode=='changed_after_catalog':
        # Sole allowed mutation is the declared owned _fixture test hook. Source,
        # documents, canary, proposed tree and every other entry must match.
        allowed={'original/'+d['original_run']+'/'+original.name+'/lib/main.dart','original/'+d['original_run']+'/'+original.name+'/lib/main.retained'}
        assert {p:v for p,v in before.items() if p not in allowed}=={p:v for p,v in after.items() if p not in allowed}
        assert len(events)==1
    else:assert before==after,'read-only whole _fixture changed'
    return {'mode':mode,'reason':reason,'cleanup':cleanup,'events':events,'before_sha256':_sha(json.dumps(before,sort_keys=True).encode()),'after_sha256':_sha(json.dumps(after,sort_keys=True).encode()),'owner_fds_empty':True,'no_bootstrap_state':True}

def _make_sdk(base):
    root=base/'sdk';(root/'bin/snapshots').mkdir(parents=True);(root/'lib/core').mkdir(parents=True)
    bodies={'bin/dartaotruntime':b'INERT SDK RUNTIME CANARY; NEVER EXECUTED\n','bin/snapshots/analysis_server_aot.dart.snapshot':b'INERT SNAPSHOT CANARY\x00\xff','version':b'3.12.0\n','lib/core/core.dart':b'library inert_core;\n','lib/empty.dart':b''}
    for name,body in bodies.items():
        p=root/name;p.write_bytes(body);p.chmod(0o755 if name=='bin/dartaotruntime' else 0o644)
    digest=hashlib.sha256(b'ASG Dart SDK libraries v1\0');digest.update(b'Dcore\0');digest.update(b'Fcore/core.dart\0'+hashlib.sha256(bodies['lib/core/core.dart']).digest());digest.update(b'Fempty.dart\0'+hashlib.sha256(b'').digest())
    sample=dict(root=str(root),version='3.12.0',runtime_sha256=hashlib.sha256(bodies['bin/dartaotruntime']).hexdigest(),analyzer_sha256=hashlib.sha256(bodies['bin/snapshots/analysis_server_aot.dart.snapshot']).hexdigest(),library_manifest_sha256=digest.hexdigest(),library_files=2,library_bytes=len(bodies['lib/core/core.dart']))
    return root,sample

def _sdk_case(base,mode,k,c,r,candidate,template):
    intent=_fixture(base,template);sdk_root,expected_sample=_make_sdk(base);events=[]
    if mode=='invalid_sdk_version':(sdk_root/'version').write_bytes(b'NOT_A_VERSION\n')
    if mode=='symlink_snapshot':
        target=sdk_root/'bin/snapshots/analysis_server_aot.dart.snapshot';target.unlink();target.symlink_to(base/'outside/canary')
    intent=c.joint_request(c.canonical(intent),r)
    packet=dict(version=1,scope='imported-joint-dart-sdk-review-request',review_profile=k.JOINT_SDK_PROFILE,comparison_request=c.canonical(intent),comparison_receipt_sha256='b'*64,sdk_root=str(sdk_root),review_id='c'*32,source_verified=False,mutation_authorized=False,execution_authorized=False)
    raw=r.canonical(packet);before=_snapshot(base);inventory=k._runtime_descriptors();owner=None;sdk=None;reason=None;cleanup=None;sample=None
    expected_reason={'baseline':None,'foreign_raw':'parser_ValueError','foreign_candidate':'invalid_output','foreign_comparison':'invalid_output','foreign_reader':'invalid_output','foreign_intent':'input_changed','sdk_geometry':'invalid_output','invalid_sdk_version':'invalid_output','symlink_snapshot':'invalid_output','Stop_after_pair':'stopped','deadline_after_pair':'deadline','Stop_during_sdk':'stopped','sdk_identity_changed':'input_changed'}[mode]
    candidate._stop_requested=False
    try:
        owner=k.joint_readonly_acquisition_owner_class(c,r)(intent,candidate)
        owner.acquire_copies_readonly()
        assert owner._copies_matching and len(owner.groups)==2 and all(g['sets'] for g in owner.groups)
        events.append('genuine_original_pair_matching')
        # These exact unproved pathways are prohibited even after real readsets.
        with patch.object(owner,'_open_parent_directory',side_effect=_forbidden),patch.object(owner,'_open_parent_directories',side_effect=_forbidden),patch.object(owner,'_retain_parent_retirement',side_effect=_forbidden),patch.object(owner,'acquire_captured_support',side_effect=_forbidden):
            try:
                used_raw=raw;used_candidate=candidate;used_comparison=c;used_reader=r
                if mode=='foreign_raw':used_raw=raw+' '
                if mode=='foreign_candidate':used_candidate=object()
                if mode=='foreign_comparison':used_comparison=ModuleType('foreign')
                if mode=='foreign_reader':used_reader=ModuleType('foreign')
                if mode=='foreign_intent':used_raw=r.canonical({**packet,'comparison_request':c.canonical({**intent,'comparison_id':'d'*32})})
                if mode=='Stop_after_pair':candidate._stop_requested=True
                if mode=='deadline_after_pair':owner.deadline=0
                reviewed=owner._validate_sdk_request(used_raw,used_candidate,used_comparison,used_reader)
                events.append('exact_original_owner_SDK_request_validated')
                selected_root=str(base/'source') if mode=='sdk_geometry' else reviewed['sdk_root']
                sdk=k.SdkAcquisition(owner,selected_root)
                if mode=='Stop_during_sdk':
                    read=sdk._file
                    def stop_after_real_read(*a,**kw):
                        result=read(*a,**kw);events.append('actual_SDK_file_read_before_ownedStop');candidate._stop_requested=True;return result
                    sdk._file=stop_after_real_read
                sample=sdk.acquire_readonly()
                assert sample==expected_sample
                events.append('inert_SDK_identity_matches_independent_byte_manifest')
                if mode=='sdk_identity_changed':
                    (sdk_root/'version').write_bytes(b'3.12.1\n');events.append('owned_fixture_SDK_version_changed_after_actual_sample')
                owner.fence(sdk)
                events.append('original_copy_and_SDK_full_fences_passed')
            except r.Refusal as e:reason=e.reason;sample=None
            except (OSError,UnicodeError) as e:reason='invalid_output';sample=None
            except ValueError as e:reason='parser_ValueError';sample=None
        assert reason==expected_reason,(mode,reason,expected_reason)
    finally:
        if owner is not None:
            try:owner.finish_cleanup()
            except r.Refusal as e:cleanup=e.reason;sample=None
        candidate._stop_requested=False
    assert owner is not None and not owner.fds and not owner.scans
    assert owner._bootstrap_grant is None and owner._bootstrap_transport is None and owner._workspace_manager is None and owner._job_scratch==[]
    assert owner._sdk_parent_retirement is None and owner._sdk_parent_epochs=={}
    assert cleanup is None,(mode,cleanup)
    assert k._runtime_descriptors()==inventory
    after=_snapshot(base)
    if mode=='sdk_identity_changed':
        assert {p:v for p,v in before.items() if p!='sdk/version'}=={p:v for p,v in after.items() if p!='sdk/version'}
    else:assert before==after,'readonly full fixture changed'
    # Only after successful fences+whole cleanup may supplied identity labels be
    # externally recorded. Every refusal clears sample; never SDK trust/consent.
    assert (sample is not None)==(mode=='baseline')
    return dict(mode=mode,reason=reason,cleanup=cleanup,events=events,sample=sample,before_sha256=_sha(json.dumps(before,sort_keys=True).encode()),after_sha256=_sha(json.dumps(after,sort_keys=True).encode()),handles_drained=True,no_bootstrap_state=True)

@unittest.skipUnless(sys.platform=='darwin' and os.environ.get('ASG_JOINT_READONLY_OWNER_NATIVE')=='true',
    'Explicit sole native Mac assignment required; no platform spoof')
class NativeTests(unittest.TestCase):
    def run_modes(self,modes,sdk=False):
        # All paths are created below this newly owned root. No application,
        # checkout, model or installed SDK path is mutated. Unknowns preserve it.
        root=Path(tempfile.mkdtemp(prefix='asg-joint-readonly-native-')).resolve()
        okay=False;results=[]
        try:
            template=json.loads(json.loads(json.loads(W['request'])['sdk_review_request'])['comparison_request'])
            assert k.joint_readonly_acquisition_owner_class.__globals__ is k.__dict__
            assert c.observer_class.__globals__ is c.__dict__ and r.Observer.__init__.__globals__ is r.__dict__
            import subprocess
            from contextlib import ExitStack
            with ExitStack() as stack:
                for obj,name in ((subprocess,'Popen'),(os,'system'),(k,'OwnedJobScratchGrant'),(k,'OwnedJobBootstrapGrant'),(k,'NonexecutingJobWorkspace'),(k,'_StagedSdkAcquisition'),(k,'OwnedAnalyzerProcess'),(k,'OwnedAnalyzerPipes')):
                    stack.enter_context(patch.object(obj,name,side_effect=_forbidden))
                if not sdk:stack.enter_context(patch.object(k,'SdkAcquisition',side_effect=_forbidden))
                for mode in modes:
                    base=root/mode;base.mkdir(mode=0o700)
                    # Stop immediately on an unknown failure; do not continue
                    # with potentially unsettled descriptors or partial state.
                    result=(_sdk_case if sdk else _pair_case)(base,mode,k,c,r,candidate,template)
                    results.append(result)
            self.assertEqual(len(results),len(modes))
            # Actual identities, never a capability or a trusted CI attestation.
            identities={Path(module.__file__).name:_sha(Path(module.__file__).read_bytes()) for module in (k,c,r,candidate)}
            receipt=dict(kind='inert_sdk' if sdk else 'pair',sources=identities,cases=results,owned_root=str(root))
            okay=True
        finally:
            candidate._stop_requested=False
            if okay:shutil.rmtree(root)
            else:print('PRESERVED owned fixture after failure:',root,file=sys.stderr)
        self.assertFalse(root.exists(),'owned fixture cleanup not confirmed')
        print(json.dumps({**receipt,'owned_root_removed':True},sort_keys=True))
    def test_owned_original_pair_eight_cases(self):self.run_modes(PAIR_MODES)
    def test_owned_inert_sdk_thirteen_cases(self):self.run_modes(SDK_MODES,sdk=True)

if __name__=='__main__':unittest.main()
