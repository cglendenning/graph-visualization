import 'dart:math';

import '../models/node_category.dart';
import '../models/wikidata_node.dart';

/// One node along the user's active exploration chain, enriched with whatever
/// Wikipedia lead text and categories are already cached in memory.
class TrailStep {
  const TrailStep({
    required this.qid,
    required this.label,
    required this.category,
    this.description = '',
    this.relationFromParent,
    this.introText,
    this.wikiCategories = const [],
  });

  final String qid;
  final String label;
  final NodeCategory category;
  final String description;
  final String? relationFromParent;
  final String? introText;
  final List<String> wikiCategories;
}

/// The active branch leading up to and including the node whose satellites
/// are being drawn.
class TrailContext {
  TrailContext(List<TrailStep> steps)
    : steps = List<TrailStep>.unmodifiable(
        steps.length <= maxSteps
            ? steps
            : steps.sublist(steps.length - maxSteps),
      );

  /// Only the most recent six hops are needed; older ancestors carry negligible
  /// recency weight and keeping the window bounded keeps scoring O(1).
  static const int maxSteps = 6;

  final List<TrailStep> steps;

  bool get isEmpty => steps.isEmpty;
  bool get isNotEmpty => steps.isNotEmpty;

  TrailStep? get current => steps.isEmpty ? null : steps.last;

  Set<String> get ancestorQids => {
    for (var i = 0; i < steps.length - 1; i++) steps[i].qid,
  };

  /// Stable key capturing the exact chain identity so prefetched draws match
  /// the direction the user arrived from.
  String get signature => steps.map((s) => s.qid).join('>');
}

/// Fast, zero-network on-device semantic scorer that biases satellite property
/// sampling and candidate ranking toward the user's current trail direction
/// while keeping room for a lateral exit.
class TrailSemantics {
  const TrailSemantics._();

  /// Exponential recency weights from newest step (index 0 from end) backward.
  ///
  /// The node just tapped carries full weight (1.0), its immediate parent
  /// carries strong continuity (0.75), and earlier ancestors fade smoothly so
  /// intentional pivots naturally redirect the thread within 1-2 hops.
  static const List<double> _recencyWeights = [
    1.00,
    0.75,
    0.45,
    0.25,
    0.14,
    0.08,
  ];

  /// Properties that deepen a conceptual, artistic, scientific, or cultural
  /// thread rather than jumping to dry administrative/geographic metadata.
  static const Set<String> thematicProperties = {
    'P136', // genre
    'P135', // movement
    'P737', // influenced by
    'P941', // inspired by
    'P144', // based on
    'P180', // depicts
    'P800', // notable work
    'P101', // field of work
    'P106', // occupation
    'P57', // director
    'P58', // screenwriter
    'P50', // author
    'P86', // composer
    'P170', // creator
    'P175', // performer
    'P161', // cast member
    'P179', // part of the series
    'P61', // discoverer or inventor
    'P138', // named after
    'P1066', // student of
    'P802', // notable student
    'P184', // doctoral advisor
    'P185', // doctoral student
    'P793', // significant event
    'P1344', // participant in
    'P463', // member of
    'P840', // narrative location
    'P2578', // is the study of
    'P366', // has use
    'P1269', // facet of
    'P2283', // uses
    'P1433', // published in
    'P155', // follows (series / works)
    'P156', // followed by
    'P264', // record label
    'P1303', // instrument
    'P407', // language of work
    'P674', // characters
    'P2408', // set in period
  };

  /// Valid but often tangential properties kept for lateral variety rather
  /// than prioritized for deep thematic traversal.
  static const Set<String> tangentialProperties = {
    'P166', // award received
    'P1411', // nominated for
    'P19', // place of birth
    'P20', // place of death
    'P69', // educated at
    'P108', // employer
    'P27', // country of citizenship
    'P495', // country of origin
    'P750', // distributed by
    'P272', // production company
    'P291', // place of publication
    'P131', // located in administrative territorial entity
    'P551', // residence
    'P119', // place of burial
    'P915', // filming location
    'P159', // headquarters location
  };

  /// Domain-specific property boosts keyed by the active node's category.
  static const Map<NodeCategory, Set<String>> _categoryPreferredProps = {
    NodeCategory.work: {
      'P136', 'P135', 'P57', 'P50', 'P86', 'P170', 'P175', 'P161', 'P144',
      'P737', 'P941', 'P180', 'P179', 'P674', 'P840', 'P2408',
    },
    NodeCategory.person: {
      'P800', 'P101', 'P106', 'P135', 'P136', 'P737', 'P1066', 'P802', 'P184',
      'P185', 'P1303', 'P463', 'P1344', 'P61',
    },
    NodeCategory.concept: {
      'P101', 'P2578', 'P366', 'P1269', 'P2283', 'P61', 'P135', 'P136', 'P737',
      'P138', 'P180', 'P800',
    },
    NodeCategory.movement: {
      'P135', 'P136', 'P737', 'P941', 'P800', 'P101', 'P170', 'P50', 'P57',
      'P86', 'P175', 'P793',
    },
    NodeCategory.event: {
      'P793', 'P1344', 'P710', 'P276', 'P155', 'P156', 'P828', 'P1542', 'P180',
    },
    NodeCategory.place: {
      'P840', 'P793', 'P138', 'P180', 'P276', 'P135', 'P136', 'P463', 'P800',
    },
    NodeCategory.organization: {
      'P101', 'P452', 'P112', 'P463', 'P135', 'P136', 'P800', 'P793', 'P1344',
    },
    NodeCategory.thing: {
      'P366', 'P2283', 'P61', 'P138', 'P180', 'P101', 'P1269', 'P136', 'P800',
    },
  };

  /// Boilerplate Wikipedia category patterns that group unrelated subjects
  /// (birth/death years, living people, administrative maintenance tags).
  static final RegExp _boilerplateCategory = RegExp(
    r'^(living people|possibly living people|year of (birth|death)|'
    r'\d{4} (births|deaths|establishments|disestablishments)|'
    r'\d{1,2}(st|nd|rd|th)-century (births|deaths)|'
    r'articles |all articles|pages |commons category|cs1 |webarchive|'
    r'use (dmy|mdy|american|british) |short description|wikipedia )',
    caseSensitive: false,
  );

  static const Set<String> _stopWords = {
    'the', 'and', 'for', 'that', 'with', 'from', 'this', 'were', 'was', 'are',
    'has', 'have', 'had', 'his', 'her', 'its', 'their', 'they', 'who', 'which',
    'also', 'been', 'into', 'than', 'then', 'when', 'where', 'while', 'about',
    'after', 'before', 'between', 'during', 'under', 'over', 'through', 'most',
    'more', 'some', 'such', 'only', 'other', 'many', 'much', 'very', 'well',
    'known', 'born', 'died', 'called', 'named', 'used', 'made', 'work', 'works',
    'first', 'second', 'third', 'one', 'two', 'three', 'four', 'five', 'new',
    'old', 'part', 'time', 'year', 'years', 'life', 'world', 'state', 'states',
    'united', 'american', 'british', 'english', 'french', 'german', 'italian',
    'russian', 'spanish', 'japanese', 'chinese', 'national', 'international',
    'city', 'country', 'region', 'people', 'person', 'male', 'female', 'men',
    'women', 'century', 'early', 'late', 'modern', 'former', 'current', 'main',
    'list', 'category', 'article', 'wikipedia', 'history', 'including', 'based',
    'became', 'began', 'later', 'often', 'since', 'until', 'both',
    'each', 'being', 'there', 'these', 'those', 'them', 'what', 'whose',
    'would', 'could', 'should', 'still', 'just', 'like', 'best',
    'large', 'small', 'major', 'minor', 'high', 'long', 'great', 'several',
    'various', 'different', 'around', 'along', 'within', 'without',
  };

  /// Orders [properties] so thematic and category-aligned properties are
  /// sampled in early SPARQL slices while still preserving controlled random
  /// variety and a few tangential properties for the lateral exit seat.
  static List<PropertyLink> orderProperties(
    List<PropertyLink> properties,
    TrailContext? trail,
    Random random,
  ) {
    if (properties.length <= 1) return List<PropertyLink>.of(properties);
    if (trail == null || trail.isEmpty) {
      return List<PropertyLink>.of(properties)..shuffle(random);
    }

    final currentCategory = trail.current?.category;
    final catPreferred = currentCategory == null
        ? const <String>{}
        : (_categoryPreferredProps[currentCategory] ?? const <String>{});

    final scored = <(double score, PropertyLink link)>[];
    for (final link in properties) {
      var score = 0.0;
      if (catPreferred.contains(link.pid)) score += 1.4;
      if (thematicProperties.contains(link.pid)) score += 0.9;
      if (tangentialProperties.contains(link.pid)) score -= 0.7;
      // Add generous random jitter so visits stay varied across sessions
      // while clearly lifting thematic properties into the first slice.
      score += random.nextDouble() * 1.1;
      scored.add((score, link));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));

    final ordered = scored.map((e) => e.$2).toList(growable: true);
    // Reserve ~4 slots in the first slice for random lower-ranked properties so
    // the lateral exit seat has surprising non-echo-chamber options to draw from.
    if (ordered.length > 18) {
      final tail = ordered.sublist(18)..shuffle(random);
      final lateralCount = min(4, tail.length);
      final lateralPicks = tail.take(lateralCount).toList(growable: false);
      final remainingTail = tail.skip(lateralCount).toList(growable: false);
      final head = ordered.sublist(0, 14);
      final displaced = ordered.sublist(14, 18);
      return [...head, ...lateralPicks, ...displaced, ...remainingTail];
    }
    return ordered;
  }

  /// Builds a normalized weighted term + category profile for the trail.
  static SemanticProfile buildTrailProfile(TrailContext trail) {
    final weights = <String, double>{};
    final categories = <String, double>{};
    final count = trail.steps.length;

    for (var i = 0; i < count; i++) {
      final step = trail.steps[i];
      final distanceFromEnd = count - 1 - i;
      final recency = distanceFromEnd < _recencyWeights.length
          ? _recencyWeights[distanceFromEnd]
          : _recencyWeights.last;

      _addText(weights, step.label, recency * 2.5);
      if (step.description.isNotEmpty) {
        _addText(weights, step.description, recency * 2.0);
      }
      if (step.relationFromParent != null &&
          step.relationFromParent!.isNotEmpty) {
        _addText(weights, step.relationFromParent!, recency * 1.3);
      }
      if (step.introText != null && step.introText!.isNotEmpty) {
        final snippet = step.introText!.length > 900
            ? step.introText!.substring(0, 900)
            : step.introText!;
        _addText(weights, snippet, recency * 1.0);
      }
      for (final rawCat in step.wikiCategories) {
        final clean = _cleanCategory(rawCat);
        if (clean == null) continue;
        final lower = clean.toLowerCase();
        categories[lower] = max(categories[lower] ?? 0, recency);
        _addText(weights, clean, recency * 2.2);
      }
    }

    return SemanticProfile(
      terms: _l2Normalize(weights),
      categories: categories,
    );
  }

  /// Builds a normalized profile for a single candidate satellite.
  static SemanticProfile buildCandidateProfile({
    required String label,
    String? relation,
    String? introText,
    List<String> wikiCategories = const [],
  }) {
    final weights = <String, double>{};
    final categories = <String, double>{};

    _addText(weights, label, 2.2);
    if (relation != null && relation.isNotEmpty) {
      _addText(weights, relation, 1.0);
    }
    if (introText != null && introText.isNotEmpty) {
      final snippet = introText.length > 900
          ? introText.substring(0, 900)
          : introText;
      _addText(weights, snippet, 1.0);
    }
    for (final rawCat in wikiCategories) {
      final clean = _cleanCategory(rawCat);
      if (clean == null) continue;
      categories[clean.toLowerCase()] = 1.0;
      _addText(weights, clean, 2.0);
    }

    return SemanticProfile(
      terms: _l2Normalize(weights),
      categories: categories,
    );
  }

  /// Computes a composite semantic relevance score for one candidate satellite
  /// relative to [trailProfile] and [trail]. Higher means deeper along the
  /// active thread; near-zero means a lateral jump.
  static double scoreCandidate({
    required SemanticProfile trailProfile,
    required TrailContext trail,
    required String qid,
    required String pid,
    required String label,
    required String relation,
    required NodeCategory category,
    String? introText,
    List<String> wikiCategories = const [],
    bool hasImage = false,
  }) {
    final candidate = buildCandidateProfile(
      label: label,
      relation: relation,
      introText: introText,
      wikiCategories: wikiCategories,
    );

    // 1. Term + bigram cosine similarity (0.0 .. 1.0).
    var score = _cosine(trailProfile.terms, candidate.terms);

    // 2. Exact non-boilerplate Wikipedia category overlap (high precision).
    var exactCatBonus = 0.0;
    for (final cat in candidate.categories.keys) {
      final trailWeight = trailProfile.categories[cat];
      if (trailWeight != null) {
        exactCatBonus += 0.24 * trailWeight;
      }
    }
    score += min(exactCatBonus, 0.55);

    // 3. Property thematic relevance.
    if (thematicProperties.contains(pid)) {
      score += 0.08;
    } else if (tangentialProperties.contains(pid)) {
      score -= 0.06;
    }

    // 4. Mild preference for illustrated satellites (keeps editorial rich).
    if (hasImage) score += 0.03;

    // 5. Avoid cycling back onto an older ancestor already in this branch.
    if (trail.ancestorQids.contains(qid)) {
      score -= 0.85;
    }

    return score;
  }

  static String? _cleanCategory(String raw) {
    final stripped = raw
        .replaceFirst(RegExp(r'^Category:', caseSensitive: false), '')
        .replaceAll('_', ' ')
        .trim();
    if (stripped.isEmpty || _boilerplateCategory.hasMatch(stripped)) {
      return null;
    }
    return stripped;
  }

  static void _addText(Map<String, double> weights, String text, double scale) {
    final tokens = _tokenize(text);
    if (tokens.isEmpty) return;
    final counts = <String, int>{};
    for (final token in tokens) {
      counts[token] = (counts[token] ?? 0) + 1;
    }
    // Add adjacent bigrams for multi-word concepts ("horror film", "cult film",
    // "quantum mechanics", "silent cinema", etc.).
    for (var i = 0; i + 1 < tokens.length; i++) {
      final bigram = '${tokens[i]}_${tokens[i + 1]}';
      counts[bigram] = (counts[bigram] ?? 0) + 1;
    }
    for (final entry in counts.entries) {
      final tf = 1.0 + log(entry.value);
      final isBigram = entry.key.contains('_');
      final boost = isBigram ? 1.35 : 1.0;
      weights[entry.key] = (weights[entry.key] ?? 0) + tf * scale * boost;
    }
  }

  static List<String> _tokenize(String text) {
    final raw = text.toLowerCase().split(RegExp(r'[^a-z0-9]+'));
    final result = <String>[];
    for (var word in raw) {
      if (word.length < 3) continue;
      if (_stopWords.contains(word)) continue;
      // Drop standalone 4-digit years so two unrelated 1932 events don't fake
      // similarity solely via the year number.
      if (RegExp(r'^\d{4}$').hasMatch(word)) continue;
      word = _lightStem(word);
      if (word.length < 3 || _stopWords.contains(word)) continue;
      result.add(word);
    }
    return result;
  }

  /// Minimal suffix normalizer so "films"/"film", "directors"/"director",
  /// "circuses"/"circus", "horror"/"horrors" match cleanly without heavy NLP.
  static String _lightStem(String word) {
    if (word.length > 5 && word.endsWith('ies')) {
      return '${word.substring(0, word.length - 3)}y';
    }
    if (word.length > 5 && word.endsWith('ing')) {
      return word.substring(0, word.length - 3);
    }
    if (word.length > 5 && word.endsWith('ed')) {
      return word.substring(0, word.length - 2);
    }
    if (word.length > 4 && word.endsWith('es') && !word.endsWith('ses')) {
      return word.substring(0, word.length - 2);
    }
    if (word.length > 4 && word.endsWith('s') && !word.endsWith('ss')) {
      return word.substring(0, word.length - 1);
    }
    return word;
  }

  static Map<String, double> _l2Normalize(Map<String, double> raw) {
    if (raw.isEmpty) return const {};
    var sumSq = 0.0;
    for (final v in raw.values) {
      sumSq += v * v;
    }
    if (sumSq <= 0) return const {};
    final invNorm = 1.0 / sqrt(sumSq);
    return {for (final e in raw.entries) e.key: e.value * invNorm};
  }

  static double _cosine(Map<String, double> a, Map<String, double> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final smaller = a.length <= b.length ? a : b;
    final larger = identical(smaller, a) ? b : a;
    var dot = 0.0;
    for (final entry in smaller.entries) {
      final other = larger[entry.key];
      if (other != null) dot += entry.value * other;
    }
    return dot;
  }
}

/// Normalized sparse term + category vector for fast cosine scoring.
class SemanticProfile {
  const SemanticProfile({
    required this.terms,
    required this.categories,
  });

  final Map<String, double> terms;
  final Map<String, double> categories;

  bool get isEmpty => terms.isEmpty && categories.isEmpty;
}
