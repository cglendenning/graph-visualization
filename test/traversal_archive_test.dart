import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:perihelion/models/node_category.dart';
import 'package:perihelion/models/wikidata_node.dart';
import 'package:perihelion/services/traversal_archive.dart';
import 'package:perihelion/services/traversal_session.dart';
import 'package:perihelion/services/wikidata_service.dart';

String _bindings(List<Map<String, Map<String, String>>> rows) => jsonEncode({
  'results': {'bindings': rows},
});

Map<String, Map<String, String>> _row(Map<String, String> values) => {
  for (final e in values.entries) e.key: {'value': e.value},
};

const _wd = 'http://www.wikidata.org/prop/direct/';
const _entity = 'http://www.wikidata.org/entity/';

class _World {
  int draw = 0;

  Future<String> call(Uri url) async {
    if (url.host == 'en.wikipedia.org') {
      final titles = url.queryParameters['titles'];
      if (titles != null) {
        return jsonEncode({
          'query': {
            'pages': [
              for (final title in titles.split('|'))
                {
                  'title': title,
                  'pageprops': {'wikibase_item': 'Q${title.split(' ').last}'},
                  'extract': 'x' * (WikidataService.minIntroCharacters + 20),
                },
            ],
          },
        });
      }
    }

    final query = url.queryParameters['query']!;
    if (query.contains('SELECT DISTINCT ?pd')) {
      return _bindings([
        _row({'pd': '${_wd}P19', 'dir': 'in'}),
      ]);
    }
    if (query.contains('rdfs:label')) {
      return _bindings([
        _row({'label': 'A topic'}),
      ]);
    }
    final base = 1000 + draw++ * 100;
    return _bindings([
      for (var i = 0; i < 8; i++)
        _row({
          'pd': '${_wd}P19',
          'dir': 'in',
          'other': '$_entity Q${base + i}'.replaceAll(' ', ''),
          'article': 'Person ${base + i}',
          'otherLabel': 'Person ${base + i}',
          'propLabel': 'place of birth',
          'type': '${_entity}Q5',
        }),
    ]);
  }
}

class _MemoryArchiveStore implements TraversalArchiveStore {
  TraversalArchive? archive;

  @override
  Future<TraversalArchive?> load() async => archive;

  @override
  Future<void> save(TraversalArchive value) async =>
      archive = TraversalArchive.fromJson(value.toJson());
}

WikidataNode _node(String qid) => WikidataNode(
  qid: qid,
  label: 'Topic $qid',
  description: 'description',
  category: NodeCategory.concept,
);

void main() {
  test('rosette snapshots survive JSON round trips', () {
    final state = RosetteState(
      center: _node('Q1'),
      seats: [
        WikidataNeighbor(
          node: _node('Q2'),
          relation: 'part of',
          incoming: false,
        ),
        null,
        null,
        null,
        null,
        null,
      ],
      depth: 3,
      degree: 12,
    );
    final entry = TrailEntry(
      id: 'root',
      parentId: null,
      rosette: state,
      createdAt: DateTime.utc(2026, 9, 28),
      children: ['child'],
    );
    final archive = TraversalArchive(
      entries: {'root': entry},
      roots: ['root'],
      currentId: 'root',
    );

    final restored = TraversalArchive.fromJson(archive.toJson());
    expect(restored.currentId, 'root');
    expect(restored.roots, ['root']);
    expect(restored.entries['root']!.children, ['child']);
    expect(restored.entries['root']!.rosette.center.qid, 'Q1');
    expect(restored.entries['root']!.rosette.seats.first!.node.qid, 'Q2');
  });

  test(
    'a second satellite from an old screen becomes a sibling branch',
    () async {
      final world = _World();
      final store = _MemoryArchiveStore();
      final session = TraversalSession(
        service: WikidataService(fetcher: world.call, random: Random(2)),
        archiveStore: store,
      );

      await session.startAt('Q1');
      final rootId = session.currentTrailId!;
      final root = session.rosette!;
      final first = root.occupied.first.node.qid;
      final second = root.occupied.elementAt(1).node.qid;

      await session.jumpTo(first);
      final firstBranchId = session.currentTrailId!;
      await session.goBack();
      await session.jumpTo(second);
      final secondBranchId = session.currentTrailId!;

      final savedRoot = session.trailEntry(rootId)!;
      expect(savedRoot.children, [firstBranchId, secondBranchId]);
      expect(session.trailRoots, hasLength(1));

      await session.restore(firstBranchId);
      expect(session.rosette!.center.qid, first);
      expect(session.canGoBack, isTrue);
      await session.goBack();
      expect(session.rosette!.center.qid, 'Q1');

      expect(store.archive!.currentId, rootId);
    },
  );

  test(
    'tapping the return satellite steps back without creating a duplicate loop node',
    () async {
      final world = _World();
      final store = _MemoryArchiveStore();
      final session = TraversalSession(
        service: WikidataService(fetcher: world.call, random: Random(5)),
        archiveStore: store,
      );

      await session.startAt('Q1');
      final rootId = session.currentTrailId!;
      final rootSeats = [for (final s in session.rosette!.seats) s?.node.qid];
      final childQid = session.rosette!.occupied.first.node.qid;

      await session.jumpTo(childQid);
      expect(session.trailEntries, hasLength(2));
      expect(session.rosette!.seatOf('Q1'), isNotNull);
      expect(session.isAncestor('Q1'), isTrue);
      expect(session.prefetchTrailsForCurrent().containsKey('Q1'), isFalse);

      // Tap the return satellite Q1 directly rather than the BACK button.
      final drawsBefore = world.draw;
      await session.jumpTo('Q1');

      expect(world.draw, drawsBefore, reason: 'returning via satellite must not redraw');
      expect(session.currentTrailId, rootId);
      expect(session.depth, 0);
      expect(session.trailEntries, hasLength(2));
      expect(
        [for (final s in session.rosette!.seats) s?.node.qid],
        equals(rootSeats),
      );
      expect(store.archive!.currentId, rootId);
    },
  );
}
