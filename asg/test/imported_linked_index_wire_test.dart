// SPDX-License-Identifier: MPL-2.0
// Copyright 2026 Arpit Sinha
import 'dart:convert';

import 'package:asg/controllers/imported_index_controller.dart';
import 'package:asg/models/imported_index_observation.dart';
import 'package:asg/models/imported_linked_index_intent.dart';
import 'package:asg/models/imported_workfile_comparison.dart';
import 'package:asg/models/imported_workspace_inventory_observation.dart';
import 'package:asg/services/imported_index_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'imported_commit_proposal_controller_test.dart' show ProposalRecords;
import 'imported_index_controller_test.dart' as baseline;
import 'imported_index_observation_test.dart'
    show indexObservationData, unmergedIndexData;
import 'imported_workfile_controller_test.dart' as workfile;
import 'imported_workspace_inventory_controller_test.dart' as inventory;

ImportedIndexReadRequest linkedRequest({
  String metadata = '/private/metadata',
  String nonce = 'a',
}) => ImportedIndexReadRequest.linked(
  intent: ImportedLinkedIndexIntent(
    root: '/project',
    metadataRoot: metadata,
    python: '/trusted/python',
  ),
  readId: nonce * 32,
);

Map<String, Object?> linkedObservationData(
  ImportedIndexReadRequest r, {
  bool newline = true,
}) {
  final marker = utf8.encode(
    'gitdir: ${r.linkedIntent!.metadataRoot}${newline ? '\n' : ''}',
  );
  final backlink = utf8.encode('${r.root}/.git${newline ? '\n' : ''}');
  return {
    ...indexObservationData(r),
    'version': 2,
    'layout_profile': ImportedLinkedIndexIntent.profile,
    'metadata_root': r.linkedIntent!.metadataRoot,
    'layout_acquisition': {
      'gitfile_sha256': sha256.convert(marker).toString(),
      'gitfile_byte_length': marker.length,
      'backlink_sha256': sha256.convert(backlink).toString(),
      'backlink_byte_length': backlink.length,
    },
    'repository_authenticated': false,
    'common_objects': 'unknown',
  };
}

// A current successful upstream result still must not widen older consent.
class LinkedIndex extends ImportedIndexController {
  LinkedIndex(ProposalRecords records, this.request, this.value)
    : super(
        root: '/project',
        store: ImportedIndexStore(records),
        host: baseline.IndexHost(),
      );
  final ImportedIndexReadRequest request;
  final ImportedIndexObservation value;
  @override
  bool get observationCurrent => true;
  @override
  ImportedIndexReadRequest get resultRequest => request;
  @override
  ImportedIndexObservation get observation => value;
}

void main() {
  test('legacy exact wire stays version1 and never upgrades implicitly', () {
    final r = ImportedIndexReadRequest(
      root: '/project',
      python: '/trusted/python',
      readId: 'a' * 32,
    );
    expect(
      r.requestJson,
      '{"version":1,"scope":"imported-index-read-request","root":"/project","python":"/trusted/python","read_id":"${'a' * 32}"}',
    );
    expect(r.directDirectory, true);
    final d = indexObservationData(r);
    final observed = ImportedIndexObservation.fromJson(
      jsonEncode(d),
      request: r,
    );
    expect(observed.directDirectory, true);
    expect(observed.linkedAcquisition, null);
    expect(observed.recordJson, jsonEncode(d));
    expect(
      () => ImportedIndexReadRequest.restore(
        jsonEncode({
          ...jsonDecode(r.requestJson) as Map<String, dynamic>,
          'metadata_root': '/private/metadata',
        }),
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedIndexObservation.fromJson(
        jsonEncode(linkedObservationData(linkedRequest())),
        request: r,
      ),
      throwsFormatException,
    );
  });

  test('version2 binds exact roots profile nonce and interpreter', () {
    final r = linkedRequest();
    expect(r.directDirectory, false);
    expect(ImportedIndexReadRequest.restore(r.requestJson).matches(r), true);
    expect(linkedRequest(metadata: '/other/metadata').digest, isNot(r.digest));
    expect(linkedRequest(nonce: 'b').digest, isNot(r.digest));
    final raw = jsonDecode(r.requestJson) as Map<String, dynamic>;
    for (final edit in [
      <String, Object?>{'version': 1},
      {'version': true},
      {'layout_profile': 'direct'},
      {'metadata_root': '/PROJECT/private'},
      {'metadata_root': '/trusted/python/child'},
      {'metadata_root': '/project'},
      {'metadata_root': 'relative'},
      {'python': '/private/METADATA/python'},
      {'metadata_root': null},
      {'extra': false},
    ]) {
      expect(
        () => ImportedIndexReadRequest.restore(jsonEncode({...raw, ...edit})),
        throwsFormatException,
      );
    }
    for (final key in ['metadata_root', 'layout_profile']) {
      expect(
        () =>
            ImportedIndexReadRequest.restore(jsonEncode({...raw}..remove(key))),
        throwsFormatException,
      );
    }
    expect(
      () => ImportedIndexReadRequest.restore(
        '{"metadata_root":"/other",${r.requestJson.substring(1)}',
      ),
      throwsFormatException,
    );
  });

  test(
    'observed provenance requires exact literal hashes and byte lengths',
    () {
      final r = linkedRequest();
      for (final newline in [true, false]) {
        final d = linkedObservationData(r, newline: newline);
        final observed = ImportedIndexObservation.fromJson(
          jsonEncode(d),
          request: r,
        );
        expect(observed.observed, true);
        expect(observed.directDirectory, false);
        expect(
          observed.linkedAcquisition!.gitfileHash,
          (d['layout_acquisition'] as Map)['gitfile_sha256'],
        );
        expect(observed.entries.single.path, 'lib/main.dart');
        expect(observed.authorizesMutation, false);
        final proof = d['layout_acquisition'] as Map<String, Object?>;
        for (final edit in [
          <String, Object?>{'gitfile_sha256': 'd' * 64},
          {'backlink_sha256': 'e' * 64},
          {'gitfile_byte_length': true},
          {'backlink_byte_length': 4096},
          {'gitfile_byte_length': (proof['gitfile_byte_length'] as int) + 1},
          {'extra': 'unknown'},
        ]) {
          expect(
            () => ImportedIndexObservation.fromJson(
              jsonEncode({
                ...d,
                'layout_acquisition': {...proof, ...edit},
              }),
              request: r,
            ),
            throwsFormatException,
          );
        }
      }
      final d = linkedObservationData(r);
      for (final edit in [
        <String, Object?>{'version': 1},
        {'metadata_root': '/other'},
        {'layout_profile': 'direct'},
        {'repository_authenticated': true},
        {'common_objects': 'verified'},
        {'layout_acquisition': null},
        {'request_sha256': linkedRequest(nonce: 'b').digest},
      ]) {
        expect(
          () => ImportedIndexObservation.fromJson(
            jsonEncode({...d, ...edit}),
            request: r,
          ),
          throwsFormatException,
        );
      }
      expect(
        () => ImportedIndexObservation.fromJson(
          jsonEncode(d),
          request: linkedRequest(metadata: '/other'),
        ),
        throwsFormatException,
      );
    },
  );

  test('refusals contain no partial marker or index facts', () {
    final r = linkedRequest();
    final d = {
      ...linkedObservationData(r),
      'status': 'unsupported',
      'reason': 'layout',
      'format': null,
      'index_sha256': null,
      'index_byte_length': null,
      'entries': <Object?>[],
      'optional_caches': <Object?>[],
      'layout_acquisition': null,
    };
    final value = ImportedIndexObservation.fromJson(jsonEncode(d), request: r);
    expect(value.observed, false);
    expect(value.linkedAcquisition, null);
    expect(value.directDirectory, false);
    expect(
      () => ImportedIndexObservation.fromJson(
        jsonEncode({
          ...d,
          'layout_acquisition': linkedObservationData(r)['layout_acquisition'],
        }),
        request: r,
      ),
      throwsFormatException,
    );
    expect(
      () => ImportedIndexObservation.fromJson(
        jsonEncode({...d}..remove('metadata_root')),
        request: r,
      ),
      throwsFormatException,
    );
  });

  test(
    'successful linked index cannot authorize older downstream requests',
    () {
      final r = linkedRequest();
      final value = ImportedIndexObservation.fromJson(
        jsonEncode(linkedObservationData(r)),
        request: r,
      );
      expect(
        () => ImportedWorkfileRequest.create(
          indexRequest: r,
          indexObservation: value,
          paths: ['lib/main.dart'],
          comparisonId: 'b' * 32,
        ),
        throwsFormatException,
      );
      expect(
        () => ImportedWorkspaceInventoryRequest.create(
          indexRequest: r,
          indexObservation: value,
          scopes: ['lib'],
          inventoryId: 'b' * 32,
        ),
        throwsFormatException,
      );
    },
  );

  test('current linked upstream requires separate file and inventory consent without automatic reads', () async {
    final records = await baseline.indexRecords();
    final before = Map.of(records.values);
    final r = linkedRequest();
    final upstream = LinkedIndex(
      records,
      r,
      ImportedIndexObservation.fromJson(
        jsonEncode(linkedObservationData(r)),
        request: r,
      ),
    );
    final wh = workfile.WorkfileHost(), ih = inventory.InventoryHost();
    final wc = workfile.workfileController(records, wh, upstream);
    final ic = inventory.inventoryController(records, ih, upstream);
    expect(wc.canPrepare, true);
    expect(ic.canPrepare, true);
    final pending = await wc.prepare(['lib/main.dart']);
    expect(pending!.directDirectory, false);
    await wc.inspect(pending, confirmed: false);
    final names = await ic.prepare(['lib']);
    expect(names!.directDirectory, false);
    await ic.inspect(names, confirmed: false);
    expect(wh.calls, 0);
    expect(ih.calls, 0);
    expect(records.values, before);
    wc.dispose();
    ic.dispose();
    upstream.dispose();
  });
  test(
    'linked unmerged refusal grants no downstream comparison or inventory',
    () async {
      final records = await baseline.indexRecords(), request = linkedRequest();
      final data = {
        ...linkedObservationData(request),
        ...unmergedIndexData(request),
        'version': 2,
        'layout_acquisition': null,
      };
      final value = ImportedIndexObservation.fromJson(
        jsonEncode(data),
        request: request,
      );
      expect(value.reason, 'unmerged');
      expect(value.observed, false);
      expect(value.entries, isEmpty);
      expect(value.linkedAcquisition, isNull);
      final upstream = LinkedIndex(records, request, value),
          wh = workfile.WorkfileHost(),
          ih = inventory.InventoryHost();
      final wc = workfile.workfileController(records, wh, upstream),
          ic = inventory.inventoryController(records, ih, upstream);
      final before = Map.of(records.values);
      expect(wc.canPrepare, false);
      expect(ic.canPrepare, false);
      expect(await wc.prepare(['lib/main.dart']), isNull);
      expect(await ic.prepare(['lib']), isNull);
      expect(wh.calls, 0);
      expect(ih.calls, 0);
      expect(records.values, before);
      wc.dispose();
      ic.dispose();
      upstream.dispose();
    },
  );
}
