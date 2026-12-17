# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
"""Portable supplied-data compatibility; never acquires copies, SDK or owners."""
import hashlib
import inspect
import os
import subprocess
import unittest
from unittest.mock import patch
import imported_linked_commit_edit_comparison as legacy
import imported_linked_commit_copy_recheck as reader
import imported_linked_dart_diagnostics as kernel
import imported_joint_commit_edit_comparison as joint
import imported_joint_dart_sdk_review as sdk

GOLDENS = {
    "legacy_pair_request": "ac614f4a30cd1db447a9ab698241cbda561628840de2e8f7839a016b632e4ad2",
    "legacy_pair_refused": "40f7e99e69815eabd402a37a1d34def0c331c0adef4430e99ed9f81708046429",
    "legacy_pair_matching": "bd577a771c82220104e297776dac762be0261dedb85f635e4b24947c2b8dab66",
    "legacy_sdk_request": "324fda57d870e7843363926a1c57b3890720e02ed3fa65763b2548561e841cd5",
    "legacy_sdk_refused": "2c192e685a767be968a7f82b44181ac5be9cb84a87ce1512c9232962231a9862",
    "legacy_sdk_reviewed": "1c55b0a68079edba0477050b6ca829d7f9d57b48917cc970dea835d52c22191a",
    "joint_pair_request": "fb906a2c5b8fd9f508f21cf3482b621af24ee08d728c46e0485ddd4300b02f10",
    "joint_pair_refused": "868856d484ff1c6c7b1768f5ffafb62bc323402c04fef48249caa2cc29e7f361",
    "joint_pair_matching": "e872bc6db7ee8ff89a4782c77248634457a344fb6fd1544c171c97ff77091185",
    "joint_sdk_request": "6c12bda6d4c20b5a155504d0abee28d9bbc13ff394b58e0ea9a746f651a811c9",
    "joint_sdk_refused": "d2b12ea27d76be1c102ed6d6a0a0e578add9eb4939bde3b0620a64dceee04032",
    "joint_sdk_reviewed": "8883aabb75f37c00b9a51e04aa6e0865f60e38d05dee44c8b2c41f35b4563cc4"
}
AT='2026-12-17T00:00:00.123456Z'

def pair_data(domain):
    target=legacy if domain=='legacy' else joint
    d=dict(version=1,scope='imported-linked-commit-edit-comparison-request' if domain=='legacy' else 'imported-joint-commit-edit-comparison-request',comparison_profile=target.PROFILE,
      root='/source',metadata_root='/common/worktrees/owned',common_root='/common',python='/trusted/python',comparison_id='a'*32,commit='a'*40,
      original_destination='/original',original_run='asg-self-candidate-1234abcd',original_copy='/original/asg-self-candidate-1234abcd/source-'+'a'*40,
      proposed_destination='/proposed',proposed_run='asg-self-candidate-5678abcd',proposed_copy='/proposed/asg-self-candidate-5678abcd/source-'+'a'*40,
      copy_attempt_id='b'*32,edit_attempt_id='c'*32,original_tree='1'*40,proposed_tree='2'*40,original_fingerprint='3'*64,proposed_fingerprint='4'*64,
      original_files=1,proposed_files=1,original_directories=2,proposed_directories=2,original_bytes=2,proposed_bytes=3,
      path='lib/main.dart',before_mode='100644',after_mode='100644',before_git_blob='5'*40,after_git_blob='6'*40,before_sha256='7'*64,after_sha256='8'*64,before_byte_length=2,after_byte_length=3,
      source_verified=False,mutation_authorized=False,execution_authorized=False)
    for key in target.KEYS:
        if key.endswith('_sha256') and key not in d:d[key]='9'*64
    return {k:d[k] for k in target.KEYS}

def sdk_data(domain):
    d=dict(version=1,scope='imported-linked-dart-sdk-review-request' if domain=='legacy' else 'imported-joint-dart-sdk-review-request')
    d['diagnostics_profile' if domain=='legacy' else 'review_profile']=kernel.PROFILE if domain=='legacy' else sdk.PROFILE
    d.update(comparison_request=reader.canonical(pair_data(domain)),comparison_receipt_sha256='d'*64,sdk_root='/sdk',review_id='e'*32,source_verified=False,mutation_authorized=False,execution_authorized=False)
    return d

def supplied_facts(d):
    out={k:d[k] for k in ('original_tree','proposed_tree','original_fingerprint','proposed_fingerprint','original_files','proposed_files','original_directories','proposed_directories','original_bytes','proposed_bytes')}
    for side,prefix in (('original','before'),('proposed','after')):
        out[side+'_selected']={k:d[prefix+'_'+('byte_length' if k=='byte_length' else k)] for k in ('mode','git_blob','sha256','byte_length')}
    out.update(selected_matches=True,comparison=dict(schemaVersion=1,commit=d['commit'],digest=d['proposed_fingerprint'],counts=dict(added=0,modified=1,removed=0,executableChanged=0),changes=[dict(path=d['path'],kind='modified',executableChanged=False)],truncated=False),descriptor_peak=16)
    return out

def vectors():
    values={}
    sdk_identity=reader.canonical(dict(root='/sdk',version='3.12.0',runtime_sha256='d'*64,analyzer_sha256='e'*64,library_manifest_sha256='f'*64,library_files=1,library_bytes=0))
    with patch.object(reader,'timestamp',lambda:AT),patch.object(joint.Reader,'timestamp',staticmethod(lambda:AT)),patch.object(sdk.Reader,'timestamp',staticmethod(lambda:AT)):
        for domain in ('legacy','joint'):
            module,physical=(legacy,reader) if domain=='legacy' else (joint,joint.Reader)
            d=pair_data(domain);raw=reader.canonical(d);module.request(raw,physical);digest=hashlib.sha256(raw.encode()).hexdigest()
            values[domain+'_pair_request']=raw
            values[domain+'_pair_refused']=reader.canonical(module.response(d,digest,physical,'stopped'))
            values[domain+'_pair_matching']=reader.canonical(module.response(d,digest,physical,facts=supplied_facts(d),matching=True))
            packet=sdk_data(domain);raw=reader.canonical(packet);digest=hashlib.sha256(raw.encode()).hexdigest()
            if domain=='legacy':parsed,compared=kernel.sdk_review_request(raw,legacy,reader);response=kernel.sdk_review_response;physical=reader
            else:parsed,compared=sdk.sdk_review_request(raw,sdk.Comparison,sdk.Reader);response=sdk.sdk_review_response;physical=sdk.Reader
            values[domain+'_sdk_request']=raw
            values[domain+'_sdk_refused']=reader.canonical(response(parsed,compared,digest,physical,reason='stopped'))
            values[domain+'_sdk_reviewed']=reader.canonical(response(parsed,compared,digest,physical,sdk=sdk_identity,counts=dict(descriptor_peak=16,read_bytes=0,metadata_bytes=0)))
    return values

class ProtocolFactoringTests(unittest.TestCase):
    def test_reviewed_canonical_request_and_supplied_response_bytes(self):
        for name,value in vectors().items():
            with self.subTest(vector=name):self.assertEqual(hashlib.sha256(value.encode()).hexdigest(),GOLDENS[name])

    def test_public_helper_signatures_and_closed_identity_guard(self):
        self.assertEqual(str(inspect.signature(joint.request)),'(raw, reader)')
        self.assertEqual(str(inspect.signature(joint.response)),'(d, digest, reader, reason=None, facts=None, matching=False)')
        self.assertEqual(str(inspect.signature(sdk.sdk_review_request)),'(raw, comparison, reader)')
        self.assertEqual(str(inspect.signature(sdk.sdk_review_response)),'(data, compared, digest, reader, *, reason=None, sdk=None, counts=None)')
        raw=reader.canonical(sdk_data('joint'))
        for comparison,physical in ((object(),sdk.Reader),(sdk.Comparison,object())):
            with self.assertRaisesRegex(ValueError,'Foreign closed SDK'):sdk.sdk_review_request(raw,comparison,physical)

    def test_pair_missing_fields_cross_profile_duplicates_and_authority_refuse(self):
        d=pair_data('joint')
        for key in d:
            bad=dict(d);bad.pop(key)
            with self.subTest(missing=key),self.assertRaises(ValueError):joint.request(reader.canonical(bad),joint.Reader)
        for change in ({'scope':'imported-linked-commit-edit-comparison-request'},{'comparison_profile':legacy.PROFILE},{'context_sha256':'a'*64},{'version':1.0},{'version':True},{'execution_authorized':True}):
            with self.assertRaises(ValueError):joint.request(reader.canonical({**d,**change}),joint.Reader)
        raw=reader.canonical(d)
        with self.assertRaises(ValueError):joint.request(raw[:-1]+',"version":1}',joint.Reader)

    def test_sdk_missing_fields_mixed_nested_profile_and_noncanonical_refuse(self):
        d=sdk_data('joint')
        for key in d:
            bad=dict(d);bad.pop(key)
            with self.subTest(missing=key),self.assertRaises(ValueError):sdk.sdk_review_request(reader.canonical(bad),sdk.Comparison,sdk.Reader)
        for change in ({'scope':'imported-linked-dart-sdk-review-request'},{'review_profile':kernel.PROFILE},{'comparison_request':reader.canonical(pair_data('legacy'))},{'version':1.0},{'execution_authorized':True},{'extra':False}):
            with self.assertRaises(ValueError):sdk.sdk_review_request(reader.canonical({**d,**change}),sdk.Comparison,sdk.Reader)
        with self.assertRaises(ValueError):sdk.sdk_review_request(reader.canonical(d)+'\n',sdk.Comparison,sdk.Reader)

    def test_pure_vectors_have_no_filesystem_process_or_owner_effects(self):
        with patch.object(os,'open',side_effect=AssertionError('No file acquisition')),patch.object(os,'scandir',side_effect=AssertionError('No catalogs')),patch.object(subprocess,'Popen',side_effect=AssertionError('No process')),patch.object(sdk,'JointSdkOwner',side_effect=AssertionError('No owner')):
            self.assertEqual(len(vectors()),12)

if __name__=='__main__':unittest.main()
