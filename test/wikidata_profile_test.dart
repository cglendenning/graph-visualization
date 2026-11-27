import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:perihelion/models/wikidata_profile.dart';
import 'package:perihelion/services/wikidata_profile_store.dart';
import 'package:perihelion/services/wikidata_service.dart';

class _MemoryProfileStore implements WikidataProfileStore {
  Map<String, WikidataProfile> values = {};

  @override
  Future<Map<String, WikidataProfile>> load() async => values;

  @override
  Future<void> save(Map<String, WikidataProfile> profiles) async {
    values = Map<String, WikidataProfile>.of(profiles);
  }
}

String _bindings(List<Map<String, Map<String, String>>> rows) => jsonEncode({
  'results': {'bindings': rows},
});

Map<String, Map<String, String>> _row(Map<String, String> values) => {
  for (final entry in values.entries) entry.key: {'value': entry.value},
};

void main() {
  test('profile groups structured facts and formats Wikidata dates', () async {
    final store = _MemoryProfileStore();
    var calls = 0;
    final service = WikidataService(
      profileStore: store,
      fetcher: (url) async {
        calls++;
        expect(url.queryParameters['query'], contains('VALUES ?property'));
        return _bindings([
          _row({
            'property': 'http://www.wikidata.org/prop/direct/P569',
            'propertyLabel': 'date of birth',
            'value': '+1879-03-14T00:00:00Z',
          }),
          _row({
            'property': 'http://www.wikidata.org/prop/direct/P106',
            'propertyLabel': 'occupation',
            'value': 'http://www.wikidata.org/entity/Q169470',
            'valueLabel': 'physicist',
          }),
        ]);
      },
    );

    final profile = await service.profileFor('Q937');
    expect(profile.facts, hasLength(2));
    expect(profile.factsFor(WikidataFactGroup.timeAndPlace).single.displayValue, '1879-03-14');
    expect(profile.factsFor(WikidataFactGroup.identity).single.displayValue, 'physicist');
    expect(store.values['Q937']!.facts, hasLength(2));

    await service.profileFor('Q937');
    expect(calls, 1);
  });
}
