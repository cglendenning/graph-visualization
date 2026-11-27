/// A human-readable Wikidata statement used by the item reader.
class WikidataFact {
  const WikidataFact({
    required this.propertyId,
    required this.propertyLabel,
    required this.value,
    this.valueId,
  });

  final String propertyId;
  final String propertyLabel;
  final String value;
  final String? valueId;

  String get displayValue {
    // Wikidata dates often arrive as +1950-01-01T00:00:00Z. Keep precision
    // that is useful to a reader without exposing the query representation.
    final date = RegExp(r'^\+?(-?\d{1,6})-(\d{2})-(\d{2})').firstMatch(value);
    if (date != null) {
      final year = date.group(1)!;
      final month = date.group(2)!;
      final day = date.group(3)!;
      if (month == '01' && day == '01') return year;
      return '$year-$month-$day';
    }
    return value
        .replaceFirst(RegExp(r'^https?://www\.wikidata\.org/entity/'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Map<String, dynamic> toJson() => {
    'propertyId': propertyId,
    'propertyLabel': propertyLabel,
    'value': value,
    if (valueId != null) 'valueId': valueId,
  };

  factory WikidataFact.fromJson(Map<String, dynamic> json) => WikidataFact(
    propertyId: json['propertyId'] as String? ?? '',
    propertyLabel: json['propertyLabel'] as String? ?? '',
    value: json['value'] as String? ?? '',
    valueId: json['valueId'] as String?,
  );
}

enum WikidataFactGroup {
  identity,
  timeAndPlace,
  work,
  recognition,
  context,
}

/// Structured, screen-ready facts for the reader. Wikidata remains the
/// source of truth; this model only gives the UI a stable editorial shape.
class WikidataProfile {
  const WikidataProfile({required this.qid, required this.facts});

  final String qid;
  final List<WikidataFact> facts;

  Iterable<WikidataFact> factsFor(WikidataFactGroup group) => facts.where(
    (fact) => groupFor(fact.propertyId) == group,
  );

  static WikidataFactGroup groupFor(String propertyId) {
    if ({
      'P31',
      'P106',
      'P39',
      'P101',
      'P463',
      'P551',
      'P1344',
    }.contains(propertyId)) {
      return WikidataFactGroup.identity;
    }
    if ({
      'P569',
      'P570',
      'P571',
      'P577',
      'P580',
      'P582',
      'P585',
      'P276',
      'P19',
      'P20',
      'P17',
      'P131',
      'P36',
      'P740',
      'P937',
    }.contains(propertyId)) {
      return WikidataFactGroup.timeAndPlace;
    }
    if ({
      'P50',
      'P57',
      'P58',
      'P86',
      'P175',
      'P178',
      'P123',
      'P136',
      'P272',
      'P144',
      'P527',
    }.contains(propertyId)) {
      return WikidataFactGroup.work;
    }
    if ({'P166', 'P1411', 'P800', 'P1346'}.contains(propertyId)) {
      return WikidataFactGroup.recognition;
    }
    return WikidataFactGroup.context;
  }

  static const List<(WikidataFactGroup, String, String)> sectionOrder = [
    (WikidataFactGroup.identity, 'IDENTITY', 'What this item is'),
    (WikidataFactGroup.timeAndPlace, 'TIME & PLACE', 'When and where it belongs'),
    (WikidataFactGroup.work, 'WORK & CONTRIBUTIONS', 'Works, roles, and creations'),
    (WikidataFactGroup.recognition, 'RECOGNITION', 'Awards, distinctions, and impact'),
    (WikidataFactGroup.context, 'FURTHER CONTEXT', 'Other Wikidata connections'),
  ];

  Map<String, dynamic> toJson() => {
    'qid': qid,
    'facts': facts.map((fact) => fact.toJson()).toList(growable: false),
  };

  factory WikidataProfile.fromJson(Map<String, dynamic> json) => WikidataProfile(
    qid: json['qid'] as String? ?? '',
    facts: [
      for (final raw in json['facts'] as List<dynamic>? ?? const [])
        if (raw is Map<dynamic, dynamic>)
          WikidataFact.fromJson(raw.cast<String, dynamic>()),
    ],
  );
}
