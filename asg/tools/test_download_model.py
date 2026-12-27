# SPDX-License-Identifier: MPL-2.0
# Copyright 2026 Arpit Sinha
import importlib.util
import json
from pathlib import Path
import tempfile
import time
import types
import unittest
from unittest.mock import patch
import sys
class Tqdm:
    def __init__(self,*a,**kw): pass
    def update(self,n=1): pass
sys.modules.setdefault("tqdm.auto",types.SimpleNamespace(tqdm=Tqdm))

spec = importlib.util.spec_from_file_location('download_model', Path(__file__).with_name('download_model.py'))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

def artifact_size(name, metadata_bytes=8):
    return 512 if name.endswith('.safetensors') else metadata_bytes


class DownloadTests(unittest.TestCase):
    def hub(self, download):
        files = [('model.safetensors', 1024), ('config.json', 2), ('tokenizer.json', 2),
                 ('tokenizer_config.json', 2), ('bad.py', 100), ('../escape.json', 1)]
        info = types.SimpleNamespace(sha='a' * 40, siblings=[
            types.SimpleNamespace(rfilename=name, size=size) for name, size in files])
        return types.SimpleNamespace(HfApi=lambda: types.SimpleNamespace(model_info=lambda *a,**kw: info), snapshot_download=download)

    def test_invalid_resolution_never_prepares_or_downloads(self):
        for resolved in (None, '', 'main', 'a' * 39, 'z' * 40, 'b' * 40):
            with self.subTest(resolved=resolved), tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                hub.HfApi().model_info().sha = resolved
                with self.assertRaisesRegex(ValueError, 'revision'):
                    requested = 'a' * 40 if resolved == 'b' * 40 else 'main'
                    module.transfer('owner/model', requested, target, False, hub)
                self.assertFalse(target.exists())

    def test_conflicting_pin_preserves_partial_download(self):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / 'model'
            module.prepare_destination(target, 'owner/model', 'a' * 40, False)
            marker = (target / module.MARKER).read_bytes()
            payload = target / 'model.safetensors'
            payload.write_bytes(b'partial')
            hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
            with self.assertRaisesRegex(ValueError, 'revision'):
                module.transfer('owner/model', 'b' * 40, target, True, hub)
            self.assertEqual((target / module.MARKER).read_bytes(), marker)
            self.assertEqual(payload.read_bytes(), b'partial')

    def test_ambiguous_resume_markers_preserve_partial_files(self):
        for fields in ('"version":true', '"version":1.0', '"version":0,"version":1',
                       '"version":1,"revision":"other"', '"version":1,"repository":"other"'):
            with self.subTest(fields=fields), tempfile.TemporaryDirectory() as root:
                target = Path(root)
                marker = target / module.MARKER
                raw = '{' + fields + ',"repository":"owner/model","revision":"' + 'a' * 40 + '"}'
                marker.write_text(raw)
                payload = target / 'model.safetensors'
                payload.write_bytes(b'partial')
                hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                with self.assertRaises(ValueError):
                    module.transfer('owner/model', 'main', target, True, hub)
                self.assertEqual(marker.read_text(), raw)
                self.assertEqual(payload.read_bytes(), b'partial')

    def test_resume_refuses_shared_files_before_progress_and_allows_retry(self):
        cache = '.cache/huggingface/download/weights.incomplete'
        for name in (module.MARKER, 'model.safetensors', cache):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                marker = (target / module.MARKER).read_bytes()
                (target / cache).parent.mkdir(parents=True)
                (target / cache).write_bytes(b'partial')
                (target / 'model.safetensors').write_bytes(b'x' * 1024)
                for metadata in ('config.json', 'tokenizer.json', 'tokenizer_config.json'):
                    (target / metadata).write_bytes(b'{}')
                shared = target / name
                original = shared.read_bytes()
                outside = Path(root) / 'PRIVATE'
                outside.hardlink_to(shared)
                calls, events = [], []
                hub = self.hub(lambda **kw: calls.append(kw['revision']))

                def resume():
                    module.transfer('owner/model', 'main', target, True, hub,
                                    emit=lambda line, **kw: events.append(json.loads(line)))

                with self.assertRaises(ValueError):
                    resume()
                self.assertEqual((calls, events), ([], []))
                self.assertTrue(shared.samefile(outside))
                self.assertEqual(outside.read_bytes(), original)
                self.assertEqual((target / module.MARKER).read_bytes(), marker)
                self.assertEqual((target / cache).read_bytes(), b'partial')

                # Only an independent copy in the fixture permits reuse.
                shared.unlink()
                shared.write_bytes(original)
                resume()
                self.assertEqual(calls, ['a' * 40])
                self.assertEqual(events[-1]['bytes'], 1030)
                self.assertEqual(outside.read_bytes(), original)

    @unittest.skipUnless(hasattr(module.os, 'mkfifo'), 'Requires named pipes')
    def test_resume_refuses_non_regular_entries(self):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / 'model'
            module.prepare_destination(target, 'owner/model', 'a' * 40, False)
            pipe = target / 'model.safetensors'
            module.os.mkfifo(pipe)
            with self.assertRaises(ValueError):
                module.prepare_destination(target, 'owner/model', 'a' * 40, True)
            self.assertTrue(pipe.is_fifo())

    def test_incomplete_resume_scan_preserves_partial_download(self):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / 'model'
            module.prepare_destination(target, 'owner/model', 'a' * 40, False)
            nested = target / 'nested'
            nested.mkdir()
            payload = nested / 'weights.safetensors'
            payload.write_bytes(b'partial')
            marker = (target / module.MARKER).read_bytes()
            scan = module.os.scandir

            def restricted(path):
                if Path(path) == nested:
                    raise PermissionError('Unreadable directory')
                return scan(path)

            hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
            with patch.object(module.os, 'scandir', restricted):
                with self.assertRaises(PermissionError):
                    module.transfer('owner/model', 'main', target, True, hub)
            self.assertEqual(payload.read_bytes(), b'partial')
            self.assertEqual((target / module.MARKER).read_bytes(), marker)
            module.prepare_destination(target, 'owner/model', 'a' * 40, True)

    def test_invalid_weight_metadata_blocks_new_and_resumed_transfers(self):
        cases = [('other.safetensors', size) for size in (None, -1, 0, True, 1.5)]
        cases.extend([('model.safetensors', 99), ('part?.safetensors', 99),
                      ('./weights.safetensors', 99), ('bad\x00/shard.safetensors', 99)])
        for name, size in cases:
            for resume in (False, True):
                with self.subTest(name=name, size=size, resume=resume), tempfile.TemporaryDirectory() as root:
                    target = Path(root) / 'model'
                    payload = target / 'model.safetensors'
                    if resume:
                        module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                        payload.write_bytes(b'partial')
                    hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                    info = hub.HfApi().model_info()
                    info.siblings.append(types.SimpleNamespace(rfilename=name, size=size))
                    with patch.object(module, 'prepare_destination') as prepare:
                        with self.assertRaisesRegex(ValueError, 'weight'):
                            module.transfer('owner/model', 'main', target, resume, hub)
                        prepare.assert_not_called()
                    if resume:
                        self.assertEqual(payload.read_bytes(), b'partial')
                    else:
                        self.assertFalse(target.exists())

    def test_invalid_checkpoint_metadata_refused_before_preparing_or_resuming(self):
        names = ('config.json', 'tokenizer.json', 'tokenizer_config.json',
                 'model.safetensors.index.json')
        for resume in (False, True):
            with tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                payload = target / 'model.safetensors'
                marker = target / module.MARKER
                if resume:
                    module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                    marker_bytes = marker.read_bytes()
                    payload.write_bytes(b'partial')
                events = []

                def emit(line, **kwargs):
                    events.append(json.loads(line))

                hub = self.hub(lambda **kwargs: self.fail('Unexpected download'))
                info = hub.HfApi().model_info()
                weight = info.siblings[0]
                for name in names:
                    for sizes in ((None,), (-1,), (0,), (True,), (1.5,), (2, 2)):
                        with self.subTest(name=name, sizes=sizes, resume=resume):
                            info.siblings = [weight] + [
                                types.SimpleNamespace(rfilename=name, size=size) for size in sizes]
                            with patch.object(module, 'prepare_destination',
                                              side_effect=AssertionError('Unexpected preparation')):
                                with self.assertRaisesRegex(ValueError, 'metadata'):
                                    module.transfer('owner/model', 'main', target, resume, hub, emit)
                            self.assertEqual(events, [])
                            if resume:
                                self.assertEqual(marker.read_bytes(), marker_bytes)
                                self.assertEqual(payload.read_bytes(), b'partial')
                            else:
                                self.assertFalse(target.exists())

                # Corrected metadata can retry the same pinned selection. Nested
                # metadata and optional documentation retain ordinary filtering.
                files = {'model.safetensors': b'x' * 1024, 'README.md': b'',
                         **{name: b'{}' for name in names}}
                info.siblings = [types.SimpleNamespace(rfilename=name, size=len(data))
                                 for name, data in files.items()]
                info.siblings.append(types.SimpleNamespace(rfilename='nested/config.json', size=None))
                info.siblings.append(types.SimpleNamespace(rfilename='bad\x00.json', size=2))

                def finish(**kwargs):
                    self.assertEqual(kwargs['revision'], 'a' * 40)
                    self.assertCountEqual(kwargs['allow_patterns'], files)
                    for name, data in files.items():
                        (target / name).write_bytes(data)

                hub.snapshot_download = finish
                module.transfer('owner/model', 'main', target, resume, hub, emit)
                self.assertEqual(events[-1]['bytes'], 1032)
                self.assertEqual(events[-1]['total'], 1032)
                self.assertNotIn(root, json.dumps(events))

    def test_incomplete_layout_never_prepares_or_resumes(self):
        required = ['config.json', 'tokenizer.json', 'tokenizer_config.json']
        standalone = [*required, 'model.safetensors']
        index = 'model.safetensors.index.json'
        invalid = [[name for name in standalone if name != missing] for missing in required]
        invalid.extend([
            [*required, 'part.safetensors'],
            ['config.json', 'tokenizer.json', 'elsewhere/tokenizer_config.json',
             'model.safetensors'],
            ['one/' + name for name in [*required, index]] + ['two/part.safetensors'],
            ['.hidden/' + name for name in standalone],
            ['one/two/three/four/' + name for name in standalone],
        ])
        for resume in (False, True):
            with tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                payload = target / 'model.safetensors'
                marker = target / module.MARKER
                if resume:
                    module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                    payload.write_bytes(b'partial')
                    saved = marker.read_bytes()
                for names in invalid:
                    with self.subTest(resume=resume, names=names):
                        hub = self.hub(lambda **kw: self.fail('Unexpected download'))
                        hub.HfApi().model_info().siblings = [
                            types.SimpleNamespace(rfilename=name, size=artifact_size(name)) for name in names]
                        with patch.object(module, 'prepare_destination') as prepare:
                            with self.assertRaises(module.InvalidCheckpointMetadata):
                                module.transfer('owner/model', 'main', target, resume, hub,
                                                emit=lambda *a, **kw: self.fail('Progress'))
                            prepare.assert_not_called()
                        if resume:
                            self.assertEqual(marker.read_bytes(), saved)
                            self.assertEqual(payload.read_bytes(), b'partial')
                        else:
                            self.assertFalse(target.exists())

    def test_small_weights_refused_before_preparing_or_resuming(self):
        class Prepared(Exception):
            pass

        index = 'model.safetensors.index.json'
        layouts = [
            ([], 'model.safetensors'),
            (['model.safetensors'], 'model-old.safetensors'),
            ([index, 'part.safetensors'], 'model.safetensors'),
            ([index, 'part.safetensors'], 'model-old.safetensors'),
            ([index], 'deep/part.safetensors'),
        ]
        for resume in (False, True):
            with tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                marker = target / module.MARKER
                partial = target / 'model.safetensors'
                if resume:
                    module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                    saved = marker.read_bytes()
                    partial.write_bytes(b'partial')
                hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                info = hub.HfApi().model_info()

                def attempt():
                    module.transfer('owner/model', 'main', target, resume, hub,
                                    emit=lambda *a, **kw: self.fail('Unexpected progress'))

                for prefix in ('', 'one/two/three/'):
                    for other, small in layouts:
                        with self.subTest(resume=resume, prefix=prefix, other=other, small=small):
                            info.siblings = [types.SimpleNamespace(rfilename=prefix + n, size=1024)
                                             for n in (*module.REQUIRED_METADATA, *other)]
                            weight = types.SimpleNamespace(rfilename=prefix + small, size=511)
                            info.siblings.append(weight)
                            with patch.object(module, 'prepare_destination', side_effect=Prepared) as prepare:
                                with self.assertRaises(module.InvalidCheckpointMetadata):
                                    attempt()
                                prepare.assert_not_called()
                                if resume:
                                    self.assertEqual(marker.read_bytes(), saved)
                                    self.assertEqual(partial.read_bytes(), b'partial')
                                else:
                                    self.assertFalse(target.exists())
                                weight.size = 512
                                with self.assertRaises(Prepared):
                                    attempt()

    def test_small_auxiliary_weights_do_not_disqualify_other_checkpoints(self):
        for prefix in ('', 'sibling/', 'variants/child/'):
            for indexed in (False, True):
                with self.subTest(prefix=prefix, indexed=indexed), tempfile.TemporaryDirectory() as root:
                    target = Path(root) / 'model'
                    files = {'variants/' + name: 8 for name in module.REQUIRED_METADATA}
                    files['variants/model.safetensors'] = 511
                    files.update({prefix + name: 8 for name in module.REQUIRED_METADATA})
                    files[prefix + 'auxiliary.safetensors'] = 1
                    if indexed:
                        files[prefix + 'model.safetensors.index.json'] = 8
                        files[prefix + 'deep/part.safetensors'] = 512
                    else:
                        files[prefix + 'model.safetensors'] = 512

                    def finish(**kwargs):
                        self.assertCountEqual(kwargs['allow_patterns'], files)
                        for name, size in files.items():
                            path = target / name
                            path.parent.mkdir(parents=True, exist_ok=True)
                            path.write_bytes(b'x' * size)

                    hub = self.hub(finish)
                    hub.HfApi().model_info().siblings = [
                        types.SimpleNamespace(rfilename=n, size=s) for n, s in files.items()]
                    events = []
                    module.transfer('owner/model', 'main', target, False, hub,
                                    emit=lambda line, **kw: events.append(json.loads(line)))
                    self.assertEqual(events[-1]['bytes'], sum(files.values()))

    def test_native_metadata_limits_before_preparing_new_or_resumed_download(self):
        class Prepared(Exception):
            pass

        for prefix in ('', 'one/two/three/'):
            for field, limit in [('config.json', 1024 ** 2),
                                 ('model.safetensors.index.json', 8 * 1024 ** 2)]:
                for resume in (False, True):
                    with (self.subTest(prefix=prefix, field=field, resume=resume),
                          tempfile.TemporaryDirectory() as root):
                        target = Path(root) / 'model'
                        payload = target / 'model.safetensors'
                        marker = target / module.MARKER
                        if resume:
                            module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                            saved = marker.read_bytes()
                            payload.write_bytes(b'partial')
                        hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                        info = hub.HfApi().model_info()
                        names = ['model.safetensors', 'config.json', 'tokenizer.json',
                                 'tokenizer_config.json']
                        info.siblings = [types.SimpleNamespace(rfilename=prefix + n, size=1024)
                                         for n in names if n != field]
                        record = types.SimpleNamespace(rfilename=prefix + field, size=limit + 1)
                        info.siblings.append(record)

                        def attempt():
                            module.transfer('owner/model', 'main', target, resume, hub,
                                            emit=lambda *a, **kw: self.fail('Unexpected progress'))

                        with patch.object(module, 'prepare_destination', side_effect=Prepared) as prepare:
                            with self.assertRaises(module.InvalidCheckpointMetadata):
                                attempt()
                            prepare.assert_not_called()
                            if resume:
                                self.assertEqual(marker.read_bytes(), saved)
                                self.assertEqual(payload.read_bytes(), b'partial')
                            else:
                                self.assertFalse(target.exists())
                            record.size = limit
                            with self.assertRaises(Prepared):
                                attempt()
                            record.size = limit + 1
                            info.siblings.extend(types.SimpleNamespace(rfilename='valid/' + n, size=1024)
                                                 for n in names)
                            with self.assertRaises(Prepared):
                                attempt()

    def test_nested_metadata_refusal_preserves_destination_and_retry(self):
        prefix = 'PRIVATE/variant/'
        metadata = ('config.json', 'tokenizer.json', 'tokenizer_config.json',
                    'model.safetensors.index.json')
        paths = [prefix + name for name in (*metadata, 'model.safetensors')]

        def entry(name, size=8):
            return types.SimpleNamespace(rfilename=name, size=artifact_size(name, size))

        for resume in (False, True):
            with tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                payload = target / paths[-1]
                marker = target / module.MARKER
                if resume:
                    module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                    saved = marker.read_bytes()
                    payload.parent.mkdir(parents=True)
                    payload.write_bytes(b'partial')
                events = []

                def emit(line, **kw):
                    events.append(json.loads(line))

                hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                info = hub.HfApi().model_info()
                for name in metadata:
                    # A discarded index must not make the single-weight
                    # fallback eligible, even with a complete tokenizer.
                    for sizes in ((8, 8), (None, 8), (8, None), (0, 8),
                                  (None,), (-1,), (0,), (True,), (1.5,)):
                        with self.subTest(name=name, sizes=sizes, resume=resume):
                            info.siblings = [entry(path) for path in paths if path != prefix + name]
                            info.siblings.extend(entry(prefix + name, size) for size in sizes)
                            with patch.object(module, 'prepare_destination',
                                              side_effect=AssertionError('Unexpected preparation')):
                                with self.assertRaises(module.InvalidCheckpointMetadata) as refusal:
                                    module.transfer('owner/model', 'main', target, resume, hub, emit)
                            self.assertNotIn('PRIVATE', str(refusal.exception))
                            self.assertEqual(events, [])
                            if resume:
                                self.assertEqual(marker.read_bytes(), saved)
                                self.assertEqual(payload.read_bytes(), b'partial')
                            else:
                                self.assertFalse(target.exists())

                # Invalid auxiliary metadata in an ancestor does not
                # disqualify the corrected nested model.
                info.siblings = [entry(path) for path in paths] + [entry('PRIVATE/config.json', None)]

                def finish(**kw):
                    self.assertEqual(kw['revision'], 'a' * 40)
                    self.assertCountEqual(kw['allow_patterns'], paths)
                    payload.parent.mkdir(parents=True, exist_ok=True)
                    for path in paths:
                        (target / path).write_bytes(b'x' * artifact_size(path))

                hub.snapshot_download = finish
                module.transfer('owner/model', 'main', target, resume, hub, emit)
                self.assertEqual(events[-1]['bytes'], 512 + 8 * len(metadata))
                self.assertNotIn('PRIVATE', json.dumps(events))

    def test_complete_nested_checkpoint_can_retry_in_collection(self):
        for indexed in (False, True):
            with self.subTest(indexed=indexed), tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                prefix = 'one/two/three/'
                names = ['config.json', 'tokenizer.json', 'tokenizer_config.json']
                if indexed:
                    names.extend(['model.safetensors.index.json', 'deep/weights/part.safetensors'])
                else:
                    names.append('model.safetensors')
                paths = [prefix + name for name in names] + ['auxiliary/config.json']
                events = []

                def download(**kwargs):
                    self.assertEqual(kwargs['revision'], 'a' * 40)
                    self.assertCountEqual(kwargs['allow_patterns'], paths)
                    for name in paths:
                        file = target / name
                        file.parent.mkdir(parents=True, exist_ok=True)
                        file.write_bytes(b'x' * 512 if name.endswith('.safetensors') else b'{}')

                hub = self.hub(download)
                info = hub.HfApi().model_info()
                info.siblings = [types.SimpleNamespace(rfilename=n, size=artifact_size(n, 2)) for n in paths]
                missing = info.siblings.pop(0)
                with self.assertRaises(module.InvalidCheckpointMetadata):
                    module.transfer('owner/model', 'main', target, False, hub,
                                    emit=lambda *a, **kw: self.fail('Progress'))
                self.assertFalse(target.exists())
                info.siblings.append(missing)
                module.transfer('owner/model', 'main', target, False, hub,
                                emit=lambda line, **kw: events.append(json.loads(line)))
                self.assertEqual(events[-1]['bytes'], 512 + 2 * (len(paths) - 1))

    def test_path_conflicts_refused_before_preparation_and_allow_corrected_retry(self):
        paths = ['config.json', 'tokenizer.json', 'tokenizer_config.json', 'model.safetensors',
                 'PRIVATE/É.safetensors', 'other/É.safetensors', 'README.md',
                 'parts/weights.safetensors', 'parts/other.safetensors', 'config.json.old/options.json']

        def entry(name):
            return types.SimpleNamespace(rfilename=name, size=artifact_size(name))

        for resume in (False, True):
            with tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                marker = target / module.MARKER
                weight = target / 'model.safetensors'
                if resume:
                    module.prepare_destination(target, 'owner/model', 'a' * 40, False)
                    saved = marker.read_bytes()
                    weight.write_bytes(b'partial')
                hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
                info = hub.HfApi().model_info()
                events = []

                def transfer():
                    module.transfer('owner/model', 'main', target, resume, hub,
                                    emit=lambda line, **kw: events.append(json.loads(line)))

                for alias in ('CONFIG.json', 'MODEL.safetensors', 'private/É.safetensors',
                              'PRIVATE/é.safetensors', 'CONFIG.json/options.json',
                              'tokenizer.json/deep/options.json', 'Parts/WEIGHTS.safetensors/chunk.json',
                              'parts/weights.safetensors/deep/chunk.json'):
                    for first in (False, True):
                        with self.subTest(resume=resume, alias=alias, first=first):
                            names = [alias, *paths] if first else [*paths, alias]
                            info.siblings = [entry(name) for name in names]
                            with patch.object(module, 'prepare_destination',
                                              side_effect=AssertionError('Unexpected preparation')):
                                with self.assertRaises(module.InvalidCheckpointMetadata) as refusal:
                                    transfer()
                            self.assertNotIn(alias, str(refusal.exception))
                            self.assertEqual(events, [])
                            if resume:
                                self.assertEqual(marker.read_bytes(), saved)
                                self.assertEqual(weight.read_bytes(), b'partial')
                            else:
                                self.assertFalse(target.exists())

                # Exact optional duplicates coalesce and ignored paths never compete.
                extras = ['README.md', 'readme.md', 'CONFIG.JSON', 'CONFIG.json/ignored.py']
                info.siblings = [entry(name) for name in (*paths, *extras)]

                def finish(**kw):
                    self.assertCountEqual(kw['allow_patterns'], paths)
                    self.assertEqual(kw['revision'], 'a' * 40)
                    for name in paths:
                        file = target / name
                        file.parent.mkdir(parents=True, exist_ok=True)
                        file.write_bytes(b'x' * artifact_size(name))

                hub.snapshot_download = finish
                transfer()
                self.assertEqual(events[-1]['bytes'], sum(map(artifact_size, paths)))
                self.assertNotIn('PRIVATE', json.dumps(events))

    def test_cli_reports_only_fixed_preflight_event_for_invalid_metadata(self):
        import os
        import subprocess
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as tmp:
            root = Path(tmp)
            (root / 'huggingface_hub.py').write_text("""
from types import SimpleNamespace as Record
class HfApi:
    def model_info(self, repo, revision, **kwargs):
        entries = [Record(rfilename='model.safetensors', size=1024)]
        if revision == 'missing':
            entries.clear()
        elif revision in ('no-tokenizer', 'no-index'):
            entries.extend([Record(rfilename='config.json', size=2),
                            Record(rfilename='tokenizer.json', size=2)])
            if revision == 'no-index':
                entries[0].rfilename = 'part.safetensors'
                entries.append(Record(rfilename='tokenizer_config.json', size=2))
        elif revision in ('nested', 'collision', 'file-as-directory'):
            entries = [Record(rfilename='PRIVATE/' + name, size=512) for name in (
                'config.json', 'tokenizer.json', 'tokenizer_config.json', 'model.safetensors')]
            if revision == 'collision':
                entries.append(Record(rfilename='private/CONFIG.json', size=512))
            elif revision == 'file-as-directory':
                entries.append(Record(rfilename='private/CONFIG.json/options.json', size=2))
            else:
                entries.append(Record(rfilename='PRIVATE/model.safetensors.index.json', size=None))
        elif revision == 'transport':
            raise ValueError('Invalid or duplicate checkpoint metadata')
        else:
            entries.append(Record(rfilename=revision, size=0))
        return Record(sha='a' * 40, siblings=entries)
""")
            cases = ['tokenizer_config.json', 'PRIVATE.safetensors', 'PRIVATE?.safetensors',
                     'missing', 'no-tokenizer', 'no-index', 'nested', 'collision', 'file-as-directory', 'transport']
            for i, revision in enumerate(cases):
                with self.subTest(revision=revision):
                    target = root / f'model-{i}'
                    result = subprocess.run([
                        sys.executable, '-B', '-S', module.__file__, '--repository', 'owner/model',
                        '--revision', revision, '--destination', str(target),
                    ], env=dict(os.environ, PYTHONPATH=tmp), capture_output=True, timeout=10)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(target.exists())
                    if revision == 'transport':
                        self.assertEqual(result.stdout, b'')
                    else:
                        self.assertEqual(result.stdout.splitlines(), [
                            b'{"v":1,"event":"invalid_checkpoint_metadata"}'])
                        self.assertEqual(result.stderr, b'')

    def test_weight_paths_match_catalog_selection(self):
        # Mirror the indexed and standalone cases in model_catalog_test.dart.
        for name in ('weights/../part.safetensors', '/part.safetensors',
                     'weights//part.safetensors', 'weights/./part.safetensors',
                     r'weights\part.safetensors', 'part*.safetensors',
                     'part?.safetensors', 'part[1].safetensors',
                     '.Cache/part.safetensors', '.ASG-download.json/part.safetensors'):
            with self.subTest(name=name):
                self.assertFalse(module.allowed(name))
        self.assertTrue(module.allowed('weights/part.safetensors'))

    def test_download_selection_excludes_aliases_and_patterns(self):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / 'model'

            def download(**kwargs):
                self.assertCountEqual(kwargs['allow_patterns'], [
                    'model.safetensors', 'config.json', 'tokenizer.json',
                    'tokenizer_config.json', 'nested/tokenizer.json'])
                (target / 'model.safetensors').write_bytes(b'x' * 1024)
                for name in ('config.json', 'tokenizer.json', 'tokenizer_config.json'):
                    (target / name).write_bytes(b'{}')
                (target / 'nested').mkdir()
                (target / 'nested/tokenizer.json').write_bytes(b'{}')

            hub = self.hub(download)
            info = hub.HfApi().model_info()
            for name in ('./.asg-download.json', '.ASG-download.json',
                         './.cache/config.json', '.Cache/config.json',
                         'nested//config.json', '*.json', 'a?.txt',
                         '[ab].json', 'nested/tokenizer.json'):
                info.siblings.append(types.SimpleNamespace(rfilename=name, size=2))
            module.transfer('owner/model', 'main', target, False, hub, emit=lambda *a, **kw: None)
            self.assertEqual(json.loads((target / module.MARKER).read_text())['repository'],
                             'owner/model')

    def test_linked_artifacts_never_confirm_completion(self):
        for link in ('symlink', 'parent', 'hardlink'):
            with self.subTest(link=link), tempfile.TemporaryDirectory() as root:
                target = Path(root) / 'model'
                other = Path(root) / 'other'
                other.mkdir()
                source = other / 'model.safetensors'
                source.write_bytes(b'x' * 1024)
                events = []

                reached = []

                def download(**kwargs):
                    reached.append(True)
                    for name in ('config.json', 'tokenizer.json', 'tokenizer_config.json',
                                 'model.safetensors.index.json'):
                        (target / name).write_bytes(b'{}')
                    nested = target / 'nested'
                    if link == 'parent':
                        nested.symlink_to(other, target_is_directory=True)
                    else:
                        nested.mkdir()
                        artifact = nested / source.name
                        if link == 'hardlink':
                            artifact.hardlink_to(source)
                        else:
                            artifact.symlink_to(source)

                hub = self.hub(download)
                siblings = hub.HfApi().model_info().siblings
                siblings[0].rfilename = 'nested/model.safetensors'
                siblings.append(types.SimpleNamespace(
                    rfilename='model.safetensors.index.json', size=2))
                with self.assertRaises(ValueError):
                    module.transfer('owner/model', 'main', target, False, hub,
                                    emit=lambda line, **kw: events.append(json.loads(line)))
                self.assertEqual(reached, [True])
                self.assertEqual(source.read_bytes(), b'x' * 1024)
                self.assertFalse(any(e['bytes'] == e['total'] for e in events))

    def test_real_partial_files_progress_and_pinned_resume(self):
        with tempfile.TemporaryDirectory() as root:
            destination=Path(root)/'model'
            calls=[]; events=[]
            def first(**kw):
                calls.append(kw)
                kw['tqdm_class'](desc='Reconstructing (incomplete total...)',unit='B',disable=True).update(256)
                kw['tqdm_class'](desc='Downloading bytes',unit='B',disable=True).update(256)
                (destination/'model.safetensors').write_bytes(b'x'*256)
                time.sleep(.04)
                raise OSError('offline')
            with self.assertRaises(OSError):
                module.transfer('owner/model','main',destination,False,self.hub(first),emit=lambda s,**kw:events.append(json.loads(s)),interval=.01)
            self.assertEqual((destination/'model.safetensors').stat().st_size,256)
            self.assertTrue(any(e['bytes']==256 and e['speed']>0 for e in events))
            def finish(**kw):
                calls.append(kw)
                self.assertEqual((destination/'model.safetensors').stat().st_size,256)
                (destination/'model.safetensors').write_bytes(b'x'*1024)
                for name in ('config.json', 'tokenizer.json', 'tokenizer_config.json'):
                    (destination / name).write_bytes(b'{}')
            module.transfer('owner/model','a' * 40,destination,True,self.hub(finish),emit=lambda s,**kw:events.append(json.loads(s)))
            self.assertEqual(events[-1]['bytes'],1030)
            self.assertEqual(calls[-1]['revision'],'a' * 40)
            self.assertNotIn('bad.py',calls[-1]['allow_patterns'])
            self.assertNotIn('../escape.json',calls[-1]['allow_patterns'])
            self.assertNotIn(str(destination),json.dumps(events))

    def test_missing_resume_folder_stops_before_progress_or_transfer(self):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root) / 'model'
            hub = self.hub(lambda **kw: self.fail('Unexpected transfer'))
            with self.assertRaisesRegex(ValueError, '^No partial download to resume$'):
                module.transfer('owner/model', 'main', target, True, hub,
                                emit=lambda *a, **kw: self.fail('Unexpected progress'))
            self.assertFalse(target.exists())

    def test_cli_missing_resume_folder_event_is_private_and_specific(self):
        import os
        import subprocess
        with tempfile.TemporaryDirectory(prefix='PRIVATE ') as tmp:
            root = Path(tmp)
            (root / 'huggingface_hub.py').write_text("""
from types import SimpleNamespace as Record
class HfApi:
    def model_info(self, repo, revision, **kwargs):
        if revision == 'transport':
            raise ValueError('No partial download to resume')
        files = [Record(rfilename=name, size=512) for name in (
            'config.json', 'tokenizer.json', 'tokenizer_config.json', 'model.safetensors')]
        return Record(sha='a' * 40, siblings=files)
""")
            missing = root / 'PRIVATE absent'
            unowned = root / 'unowned'
            unowned.mkdir()
            different = root / 'different'
            module.prepare_destination(different, 'owner/model', 'b' * 40, False)
            marker = (different / module.MARKER).read_bytes()
            linked = root / 'linked'
            linked.symlink_to(missing, target_is_directory=True)
            for target, revision in ((missing, 'main'), (unowned, 'main'), (different, 'main'),
                                     (linked, 'main'), (missing, 'transport')):
                with self.subTest(folder=target.name, revision=revision):
                    result = subprocess.run([
                        sys.executable, '-B', '-S', module.__file__, '--repository', 'owner/model',
                        '--revision', revision, '--destination', str(target), '--resume',
                    ], env=dict(os.environ, PYTHONPATH=tmp), capture_output=True, timeout=10)
                    self.assertNotEqual(result.returncode, 0)
                    if target == missing and revision == 'main':
                        self.assertEqual(result.returncode, 2)
                        self.assertEqual(result.stdout, b'{"v":1,"event":"missing_resume_folder"}\n')
                        self.assertEqual(result.stderr, b'')
                    else:
                        self.assertEqual(result.stdout, b'')
                    self.assertFalse(missing.exists())
                    self.assertTrue(linked.is_symlink())
                    self.assertEqual(list(unowned.iterdir()), [])
                    self.assertEqual((different / module.MARKER).read_bytes(), marker)

    def test_existing_unowned_mismatched_and_linked_destinations_refused(self):
        with tempfile.TemporaryDirectory() as root:
            target=Path(root)/'model'; target.mkdir()
            with self.assertRaises(RuntimeError): module.prepare_destination(target,'a','b',False)
            with self.assertRaises(ValueError): module.prepare_destination(target,'a','b',True)
            (target/module.MARKER).write_text(json.dumps({'version':1,'repository':'a','revision':'b'}))
            with self.assertRaises(ValueError): module.prepare_destination(target,'a','other',True)
            (target/'link').symlink_to(Path(root))
            with self.assertRaises(ValueError): module.prepare_destination(target,'a','b',True)
            self.assertTrue((target/'link').is_symlink())

    def test_hub_range_retry_rolls_back_reconstructed_bytes(self):
        with tempfile.TemporaryDirectory() as root:
            events=[]
            def retry(**kw):
                bar=kw['tqdm_class'](desc='Reconstructing',disable=True)
                bar.update(60);bar.update(-60);bar.update(1)
                time.sleep(.04)
                raise OSError('fixture retry')
            with self.assertRaises(OSError):
                module.transfer('owner/model','pin',Path(root)/'model',False,self.hub(retry),emit=lambda s,**kw:events.append(json.loads(s)),interval=.01)
            self.assertEqual(events[-1]['bytes'],1)

    def test_actual_helper_process_pause_and_restart_resume(self):
        import subprocess
        import os
        import sys
        with tempfile.TemporaryDirectory() as root:
            root=Path(root)
            (root/'huggingface_hub.py').write_text("""
from pathlib import Path
from types import SimpleNamespace
import time
class HfApi:
 def model_info(self,*a,**kw):
  files = [SimpleNamespace(rfilename='model.safetensors',size=600)]
  files.extend(SimpleNamespace(rfilename=n,size=2) for n in metadata)
  return SimpleNamespace(sha='b' * 40,siblings=files)
metadata = ('config.json', 'tokenizer.json', 'tokenizer_config.json')
def snapshot_download(**kw):
 d=Path(kw['local_dir']);f=d/'model.safetensors'
 n=f.stat().st_size if f.exists() else 0
 logical=kw['tqdm_class'](desc='Reconstructing',disable=True)
 network=kw['tqdm_class'](desc='Downloading bytes',disable=True)
 for i in range(n,600,6):
  with f.open('ab') as out: out.write(b'x'*6)
  logical.update(6);network.update(6);time.sleep(.02)
 for name in metadata: (d / name).write_bytes(b'{}')
""")
            tqdm=root/'tqdm';tqdm.mkdir();(tqdm/'__init__.py').write_text('')
            (tqdm/'auto.py').write_text('class tqdm:\n def __init__(self,*a,**kw): pass\n def update(self,n): pass\n')
            target=root/'model'
            args=[sys.executable,str(Path(module.__file__)), '--repository','owner/model','--revision','pin','--destination',str(target)]
            env=dict(os.environ,PYTHONPATH=str(root))
            child=subprocess.Popen(args,env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
            try:
                first=json.loads(child.stdout.readline())
                self.assertEqual(first['bytes'],0)
                progressed=json.loads(child.stdout.readline())
                self.assertGreater(progressed['bytes'],0)
                self.assertGreater(progressed['speed'],0)
                child.terminate();child.wait(timeout=5)
                partial=(target/'model.safetensors').stat().st_size
                self.assertTrue(0<partial<600)
            finally:
                if child.poll() is None: child.kill();child.wait()
                child.stdout.close();child.stderr.close()
            result=subprocess.run(args+['--resume'],env=env,capture_output=True,text=True,timeout=10)
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertEqual((target/'model.safetensors').read_bytes(),b'x'*600)
            events=[json.loads(line) for line in result.stdout.splitlines()]
            self.assertEqual(events[-1]['bytes'],606)
            self.assertNotIn(str(root),result.stdout)

if __name__=='__main__': unittest.main()
