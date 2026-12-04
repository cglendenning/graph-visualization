import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:perihelion/models/node_category.dart';
import 'package:perihelion/services/trail_semantics.dart';
import 'package:perihelion/services/wikidata_service.dart';

const _wd = 'http://www.wikidata.org/prop/direct/';
const _entity = 'http://www.wikidata.org/entity/';

void main() {
  group('TrailSemantics scoring', () {
    test('advances a Sideshow -> Freaks trail toward horror/cult/circus topics',
        () {
      final trail = TrailContext([
        const TrailStep(
          qid: 'Q1534976',
          label: 'Sideshow',
          category: NodeCategory.concept,
          description: 'secondary circus attraction showcasing performers',
          introText:
              'A sideshow is an extra show connected to a circus, carnival, or fair featuring unusual performers and curiosities.',
          wikiCategories: ['Category:Sideshows', 'Category:Circus skills'],
        ),
        const TrailStep(
          qid: 'Q1133723',
          label: 'Freaks',
          category: NodeCategory.work,
          description: '1932 American pre-Code horror film by Tod Browning',
          relationFromParent: 'depicts',
          introText:
              'Freaks is a 1932 American pre-Code horror film produced and directed by Tod Browning about circus sideshow performers that became a cult classic.',
          wikiCategories: [
            'Category:1932 horror films',
            'Category:Circus films',
            'Category:Pre-Code films',
            'Category:Cult films',
          ],
        ),
      ]);
      final profile = TrailSemantics.buildTrailProfile(trail);

      final todBrowning = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q51476',
        pid: 'P57',
        label: 'Tod Browning',
        relation: 'director',
        category: NodeCategory.person,
        introText:
            'Tod Browning was an American film director known for pre-Code horror films including Dracula and Freaks.',
        wikiCategories: ['Category:American horror film directors'],
      );

      final cultFilm = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q219557',
        pid: 'P136',
        label: 'Cult film',
        relation: 'genre',
        category: NodeCategory.concept,
        introText:
            'A cult film is a film that has acquired a dedicated cult following across horror and midnight cinema.',
        wikiCategories: ['Category:Cult films', 'Category:Film genres'],
      );

      final california = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q99',
        pid: 'P915',
        label: 'California',
        relation: 'filming location',
        category: NodeCategory.place,
        introText:
            'California is a state in the Western United States on the Pacific Coast, known for agriculture and Silicon Valley.',
        wikiCategories: ['Category:States of the United States'],
      );

      expect(todBrowning, greaterThan(california + 0.15));
      expect(cultFilm, greaterThan(california + 0.15));
    });

    test('recency weighting lets intentional pivots redirect the thread', () {
      final trail = TrailContext([
        const TrailStep(
          qid: 'Q1',
          label: 'Quantum mechanics',
          category: NodeCategory.concept,
          introText:
              'Quantum mechanics is a fundamental theory in physics describing atoms and subatomic particles.',
          wikiCategories: ['Category:Quantum mechanics'],
        ),
        const TrailStep(
          qid: 'Q2',
          label: 'Vienna',
          category: NodeCategory.place,
          introText: 'Vienna is the capital city of Austria.',
        ),
        const TrailStep(
          qid: 'Q3',
          label: 'Sideshow',
          category: NodeCategory.concept,
          introText: 'A sideshow is a circus and carnival performance.',
          wikiCategories: ['Category:Sideshows'],
        ),
        const TrailStep(
          qid: 'Q4',
          label: 'Freaks',
          category: NodeCategory.work,
          introText:
              'Freaks is a pre-Code horror film about circus sideshow performers.',
          wikiCategories: ['Category:Circus films', 'Category:Cult films'],
        ),
      ]);
      final profile = TrailSemantics.buildTrailProfile(trail);

      final horrorScore = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q10',
        pid: 'P136',
        label: 'Horror film',
        relation: 'genre',
        category: NodeCategory.concept,
        introText:
            'Horror film is a genre that explores fear, circus macabre, and cult cinema.',
        wikiCategories: ['Category:Cult films'],
      );

      final physicsScore = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q11',
        pid: 'P101',
        label: 'Wave function',
        relation: 'field of work',
        category: NodeCategory.concept,
        introText:
            'A wave function in quantum mechanics describes subatomic particles.',
        wikiCategories: ['Category:Quantum mechanics'],
      );

      expect(horrorScore, greaterThan(physicsScore));
    });

    test('ignores boilerplate Wikipedia categories like Living people', () {
      final trail = TrailContext([
        const TrailStep(
          qid: 'Q1',
          label: 'Marie Curie',
          category: NodeCategory.person,
          wikiCategories: ['Category:1867 births', 'Category:Living people'],
        ),
      ]);
      final profile = TrailSemantics.buildTrailProfile(trail);
      expect(profile.categories, isEmpty);
    });

    test('demotes older ancestors so the chain moves forward', () {
      final trail = TrailContext([
        const TrailStep(
          qid: 'Q100',
          label: 'Sideshow',
          category: NodeCategory.concept,
          wikiCategories: ['Category:Sideshows'],
        ),
        const TrailStep(
          qid: 'Q200',
          label: 'Freaks',
          category: NodeCategory.work,
          wikiCategories: ['Category:Sideshows'],
        ),
      ]);
      final profile = TrailSemantics.buildTrailProfile(trail);

      final ancestorScore = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q100',
        pid: 'P180',
        label: 'Sideshow',
        relation: 'depicts',
        category: NodeCategory.concept,
        wikiCategories: ['Category:Sideshows'],
      );
      final freshScore = TrailSemantics.scoreCandidate(
        trailProfile: profile,
        trail: trail,
        qid: 'Q300',
        pid: 'P180',
        label: 'Carnival sideshow',
        relation: 'depicts',
        category: NodeCategory.concept,
        wikiCategories: ['Category:Sideshows'],
      );

      expect(freshScore, greaterThan(ancestorScore + 0.5));
    });
  });

  group('WikidataService semantic selection and prefetch', () {
    test('selects focused satellites plus a lateral exit using cached Wikipedia context',
        () async {
      final service = WikidataService(
        random: Random(7),
        fetcher: (url) async {
          if (url.host == 'en.wikipedia.org') {
            return jsonEncode({
              'query': {
                'pages': [
                  {
                    'title': 'Tod Browning',
                    'pageprops': {'wikibase_item': 'Q101'},
                    'pageimage': 'Tod.jpg',
                    'extract':
                        'Tod Browning was a renowned director of pre-Code horror films and circus melodramas including Freaks and Dracula. ' * 4,
                    'categories': [
                      {'title': 'Category:Circus films'},
                      {'title': 'Category:American horror film directors'},
                    ],
                  },
                  {
                    'title': 'Cult film',
                    'pageprops': {'wikibase_item': 'Q102'},
                    'pageimage': 'Cult.jpg',
                    'extract':
                        'A cult film is a cinema work with a devoted fandom, often emerging from midnight horror screenings and sideshow curiosity. ' * 4,
                    'categories': [
                      {'title': 'Category:Cult films'},
                    ],
                  },
                  {
                    'title': 'Pre-Code Hollywood',
                    'pageprops': {'wikibase_item': 'Q103'},
                    'pageimage': 'PreCode.jpg',
                    'extract':
                        'Pre-Code Hollywood was the era of American cinema before strict censorship, producing daring horror films like Freaks. ' * 4,
                    'categories': [
                      {'title': 'Category:Pre-Code films'},
                    ],
                  },
                  {
                    'title': 'Horror film',
                    'pageprops': {'wikibase_item': 'Q104'},
                    'pageimage': 'Horror.jpg',
                    'extract':
                        'Horror film is a genre designed to frighten audiences, including classic 1930s circus and monster cinema. ' * 4,
                    'categories': [
                      {'title': 'Category:Cult films'},
                    ],
                  },
                  {
                    'title': 'Circus',
                    'pageprops': {'wikibase_item': 'Q105'},
                    'pageimage': 'Circus.jpg',
                    'extract':
                        'A circus is a company of performers showcasing acrobatics, clowns, and sideshow acts under a big top. ' * 4,
                    'categories': [
                      {'title': 'Category:Circus films'},
                    ],
                  },
                  {
                    'title': 'Culver City',
                    'pageprops': {'wikibase_item': 'Q106'},
                    'pageimage': 'Culver.jpg',
                    'extract':
                        'Culver City is a suburban municipality in Los Angeles County with parks, schools, and local civic offices. ' * 4,
                    'categories': [
                      {'title': 'Category:Cities in California'},
                    ],
                  },
                  {
                    'title': 'Monochrome',
                    'pageprops': {'wikibase_item': 'Q107'},
                    'pageimage': 'Mono.jpg',
                    'extract':
                        'Monochrome describes photography or visual art produced in shades of a single hue or black and white pigments. ' * 4,
                    'categories': [
                      {'title': 'Category:Color'},
                    ],
                  },
                ],
              },
            });
          }

          final q = url.queryParameters['query']!;
          if (q.contains('SELECT DISTINCT ?pd')) {
            return jsonEncode({
              'results': {
                'bindings': [
                  {'pd': {'value': '${_wd}P57'}, 'dir': {'value': 'out'}},
                  {'pd': {'value': '${_wd}P136'}, 'dir': {'value': 'out'}},
                  {'pd': {'value': '${_wd}P135'}, 'dir': {'value': 'out'}},
                  {'pd': {'value': '${_wd}P180'}, 'dir': {'value': 'out'}},
                  {'pd': {'value': '${_wd}P915'}, 'dir': {'value': 'out'}},
                  {'pd': {'value': '${_wd}P462'}, 'dir': {'value': 'out'}},
                ],
              },
            });
          }

          return jsonEncode({
            'results': {
              'bindings': [
                for (final row in [
                  ['P57', 'Q101', 'Tod Browning', 'director', 'Q5'],
                  ['P136', 'Q102', 'Cult film', 'genre', 'Q151885'],
                  ['P135', 'Q103', 'Pre-Code Hollywood', 'movement', 'Q968159'],
                  ['P136', 'Q104', 'Horror film', 'genre', 'Q151885'],
                  ['P180', 'Q105', 'Circus', 'depicts', 'Q151885'],
                  ['P915', 'Q106', 'Culver City', 'filming location', 'Q515'],
                  ['P462', 'Q107', 'Monochrome', 'color', 'Q151885'],
                ])
                  {
                    'pd': {'value': '$_wd${row[0]}'},
                    'dir': {'value': 'out'},
                    'other': {'value': '$_entity${row[1]}'},
                    'article': {'value': row[2]},
                    'otherLabel': {'value': row[2]},
                    'propLabel': {'value': row[3]},
                    'type': {'value': '$_entity${row[4]}'},
                  },
              ],
            },
          });
        },
      );

      final trail = TrailContext([
        const TrailStep(
          qid: 'Q1534976',
          label: 'Sideshow',
          category: NodeCategory.concept,
          introText: 'A sideshow features circus performers.',
          wikiCategories: ['Category:Sideshows'],
        ),
        const TrailStep(
          qid: 'Q1133723',
          label: 'Freaks',
          category: NodeCategory.work,
          introText: 'Freaks is a 1932 pre-Code horror cult film about circus sideshow performers directed by Tod Browning.',
          wikiCategories: [
            'Category:Circus films',
            'Category:Cult films',
            'Category:Pre-Code films',
          ],
        ),
      ]);

      final result = await service.sampleNeighbors('Q1133723', trail: trail);
      expect(result, hasLength(6));

      // First 4 seats must all come from the focused cinema/horror/circus pool.
      final focusedQids = {'Q101', 'Q102', 'Q103', 'Q104', 'Q105'};
      expect(
        result.take(4).every((n) => focusedQids.contains(n.node.qid)),
        isTrue,
      );

      // Seat index 4 (5th pick) should be one of the lateral off-ramps.
      expect({'Q106', 'Q107'}, contains(result[4].node.qid));
    });

    test('prefetch respects trail signature for instant hits and re-warms on new direction',
        () async {
      var networkCalls = 0;
      final service = WikidataService(
        random: Random(3),
        fetcher: (url) async {
          networkCalls++;
          final q = url.queryParameters['query'] ?? '';
          if (q.contains('SELECT DISTINCT ?pd')) {
            return jsonEncode({
              'results': {
                'bindings': [
                  {'pd': {'value': '${_wd}P136'}, 'dir': {'value': 'out'}},
                ],
              },
            });
          }
          if (q.contains('rdfs:label')) {
            return jsonEncode({
              'results': {
                'bindings': [
                  {'label': {'value': 'Freaks'}, 'type': {'value': '${_entity}Q11424'}},
                ],
              },
            });
          }
          return jsonEncode({
            'results': {
              'bindings': [
                {
                  'pd': {'value': '${_wd}P136'},
                  'dir': {'value': 'out'},
                  'other': {'value': '${_entity}Q102'},
                  'otherLabel': {'value': 'Cult film'},
                  'propLabel': {'value': 'genre'},
                  'type': {'value': '${_entity}Q151885'},
                },
              ],
            },
          });
        },
      );

      final trailA = TrailContext([
        const TrailStep(qid: 'Q1', label: 'Sideshow', category: NodeCategory.concept),
        const TrailStep(qid: 'Q1133723', label: 'Freaks', category: NodeCategory.work),
      ]);
      final trailB = TrailContext([
        const TrailStep(qid: 'Q2', label: 'MGM', category: NodeCategory.organization),
        const TrailStep(qid: 'Q1133723', label: 'Freaks', category: NodeCategory.work),
      ]);

      service.prefetch(['Q1133723'], trails: {'Q1133723': trailA});
      while (service.isPrefetching) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final afterPrefetch = networkCalls;
      expect(service.hasReadyDraw('Q1133723'), isTrue);

      // Matching trail signature hits cache with zero extra network calls!
      await service.sampleNeighbors('Q1133723', trail: trailA);
      expect(networkCalls, afterPrefetch);

      // Re-warming with trailA then requesting trailB does not reuse trailA's draw.
      service.prefetch(['Q1133723'], trails: {'Q1133723': trailA});
      while (service.isPrefetching) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final afterSecondPrefetch = networkCalls;
      await service.sampleNeighbors('Q1133723', trail: trailB);
      expect(networkCalls, greaterThan(afterSecondPrefetch));
    });
  });
}
