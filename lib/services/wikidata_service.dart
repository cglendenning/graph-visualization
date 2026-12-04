import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/node_category.dart';
import '../models/wikidata_profile.dart';
import '../models/wikidata_node.dart';
import 'trail_semantics.dart';
import 'wikidata_category_map.dart';
import 'wikidata_profile_store.dart';

typedef UrlFetcher = Future<String> Function(Uri url);

/// Reads the rosette straight out of Wikidata.
///
/// Wikidata states each fact once, on whichever item it belongs to — a person
/// records the city they were born in, the city records nothing about them.
/// So neighbors are gathered in both directions, and the incoming direction
/// is where almost all the interesting edges live.
///
/// Vienna alone has over 180,000 incoming statements, far too many to fetch.
/// Instead the properties are listed first (cheap), a handful are chosen at
/// random, and one neighbor is drawn at random from each. That is
/// what makes a second visit to the same topic look different.
class WikidataService {
  WikidataService({
    UrlFetcher? fetcher,
    Random? random,
    WikidataProfileStore? profileStore,
  })
    : _fetch = fetcher ?? _httpFetch,
      _random = random ?? Random(),
      _profileStore = profileStore ?? LocalWikidataProfileStore();

  final UrlFetcher _fetch;
  final Random _random;
  final WikidataProfileStore _profileStore;

  final Map<String, List<PropertyLink>> _propertyCache = {};
  final Map<String, WikidataNode> _nodeCache = {};
  final Map<String, WikidataProfile> _profileCache = {};
  Future<void>? _profileLoad;

  /// Whether an item's Wikipedia lead runs to a real paragraph.
  ///
  /// Keyed by QID and never invalidated: an article's lead does not shrink
  /// below a paragraph once it has one, and a wrong answer here only costs a
  /// slightly duller satellite.
  final Map<String, bool> _hasParagraph = {};

  /// Whether an item's Wikipedia article carries a lead pageimage.
  /// Collected alongside the intro check at zero extra network cost so
  /// starting topics and satellites can mildly prefer illustrated subjects.
  final Map<String, bool> _hasImage = {};

  /// Bounded in-memory caches of Wikipedia lead text and non-hidden categories
  /// captured during the existing batched intro check. Used on-device to score
  /// semantic continuity along a trail at zero extra network cost.
  final Map<String, String> _introTextCache = {};
  final Map<String, List<String>> _wikiCategoryCache = {};

  String? cachedIntroFor(String qid) => _introTextCache[qid];
  List<String> cachedCategoriesFor(String qid) =>
      _wikiCategoryCache[qid] ?? const [];

  /// Rosettes drawn ahead of time for satellites currently on screen.
  ///
  /// Consumed on use rather than kept: the draw is meant to be random, so a
  /// later return to the same topic should produce a different six. Keyed
  /// alongside the trail signature so each warmed draw reflects the chain that
  /// led to it.
  final Map<String, _ReadyDraw> _readyDraws = {};

  final List<String> _prefetchQueue = <String>[];
  final Map<String, TrailContext> _prefetchTrails = <String, TrailContext>{};
  final Set<String> _prefetching = <String>{};

  /// Ticks whenever something becomes ready or is consumed, so the rosette
  /// can show which satellites are already in hand.
  final ValueNotifier<int> cacheRevision = ValueNotifier<int>(0);

  void _cacheChanged() => cacheRevision.value++;

  /// Prefetches running at once.
  ///
  /// Deliberately below the six satellites on screen. Each prefetch is three
  /// queries, and firing eighteen at a public endpoint in one burst is both
  /// discourteous and a good way to get throttled. Three at a time still
  /// warms every satellite within a few seconds of the rosette appearing.
  static const int maxConcurrentPrefetch = 3;

  /// Entries held before the oldest are dropped, so a long session cannot
  /// grow the caches without bound.
  static const int maxCacheEntries = 240;

  static const Duration timeout = Duration(seconds: 20);

  static const String userAgent =
      'Perihelion/3.1 (https://github.com/cglendenning/graph-visualization)';

  static const int seatCount = 6;

  /// Properties selected for the reader. A raw item can have hundreds of
  /// statements; these are the facts that make a topic understandable.
  static const List<String> profileProperties = [
    'P31', 'P106', 'P39', 'P101', 'P463', 'P551', 'P1344',
    'P569', 'P570', 'P571', 'P577', 'P580', 'P582', 'P585',
    'P276', 'P19', 'P20', 'P17', 'P131', 'P36', 'P740', 'P937',
    'P50', 'P57', 'P58', 'P86', 'P175', 'P178', 'P123', 'P136',
    'P272', 'P144', 'P527', 'P166', 'P1411', 'P800', 'P1346',
  ];

  /// How many rows to pull per property before picking one at random.
  ///
  ///
  /// Most properties hold only one or two statements, so any offset at all
  /// runs off the end and returns nothing. Variety comes instead from which
  /// properties are drawn — there are typically 60 to 130 to choose six from,
  /// which is combinatorially far more than enough — and from picking at
  /// random among the rows each one returns.
  static const int candidatesPerProperty = 10;

  /// Properties are sampled well beyond the number of seats, because a
  /// property can hold only statements whose targets have no article and so
  /// contribute nothing after filtering. Widened rather than repeated: one
  /// larger query costs far less than several small ones in sequence.
  static const int propertiesSampled = 18;

  /// How widely covered a neighbor must be to take a seat, tried in order.
  ///
  /// Wikidata records how many language Wikipedias carry an article for each
  /// item, which is the best cheap proxy for whether a person has heard of
  /// it. Filtering on it costs nothing — it prunes before the join, so a
  /// filtered query is no slower than an unfiltered one — whereas sorting by
  /// it takes seven seconds and is unaffordable.
  ///
  /// Sixty is roughly "known outside its own country": for Vienna's natives
  /// it yields Karl Popper and Melanie Klein rather than a local pop singer.
  /// The lower tiers exist so a modest topic can still fill its seats.
  ///
  /// Measured before choosing: Vienna offers 56 neighbors at sixty, Einstein
  /// 79, artificial intelligence 33, and jazz — the thinnest real topic
  /// tested — still 12. Six seats therefore fill comfortably at the top tier,
  /// and the floor never drops below twelve here. Genuinely thin topics fall
  /// through to the unbounded pass below, which is what keeps the six.
  static const List<int> notabilityTiers = [80, 35, 15];

  /// Shortest Wikipedia intro that counts as a real paragraph.
  ///
  /// A topic whose lead is two sentences is a stub wearing an article's
  /// clothes, and landing on one is what makes a traversal feel thin. Applied
  /// to the center and to satellites alike — but dropped rather than left
  /// with an empty seat, since a duller satellite still beats a missing one.
  static const int minIntroCharacters = 300;

  /// Titles asked for in one intro lookup; the extracts API caps it at twenty.
  static const int introBatchSize = 20;

  /// How deep into a day's most-read ranking to draw starting topics from.
  ///
  /// The full top-1000 tail holds many ephemeral stubs and niche sports
  /// results; keeping the top 250 (and biasing toward the top 150) lands on
  /// evergreen, widely recognizable subjects while preserving variety.
  static const int mainstreamTopPool = 250;

  /// Candidates drawn from one day's most-read list before checking them.
  static const int mainstreamCandidates = 20;

  /// Most-read days to try before settling for a plain random article.
  static const int mainstreamAttempts = 3;

  /// Earliest day with a most-read list worth drawing from.
  static final DateTime pageviewsEpoch = DateTime.utc(2016, 1, 1);

  /// Slices of the property list to try before giving up on the neat path.
  ///
  /// Without this a well-connected topic could run a dozen queries back to
  /// back, each a second or two, and the jump would appear to hang.
  static const int maxRounds = 3;

  /// Total time one rosette may spend querying before it settles for what it
  /// already has. A partly filled rosette beats a spinner.
  static const Duration sampleBudget = Duration(seconds: 14);

  /// Properties that describe Wikimedia's own bookkeeping rather than the
  /// subject, plus a few that are true but never interesting to look at.
  static const Set<String> blockedProperties = {
    'P31', // instance of — the category chip already says this
    'P279', // subclass of
    'P910', // topic's main category
    'P1424', // topic's main template
    'P1343', // described by source
    'P5008', // on focus list of Wikimedia project
    'P373', // Commons category
    'P935', // Commons gallery
    'P8408', // KBpedia
    'P1889', // different from
    'P460', // said to be the same as
    'P1382', // partially coincident with
    'P2860', // cites work
    'P921', // main subject (fires on millions of papers)
    'P1445', // fictional universe described in
    'P527', // has part — usually administrative
    'P361', // part of
    'P17', // country — true of nearly everything, says little
    'P971', // category combines topics
    'P301', // category's main topic
    'P4224', // category contains
    'P1754', // category related to list
    'P6365', // member category
    'P21', // sex or gender — rarely an interesting hop
    'P735', // given name
    'P734', // family name
    'P1412', // languages spoken, written or signed
    'P6886', // writing language
    'P2936', // language used
    'P2439', // language
    'P2959', // permanent duplicated item
    'P1435', // heritage designation
    'P1853', // blood type
    'P38', // currency
    'P421', // located in time zone
  };

  /// Wikimedia's own pages — categories, list articles, templates,
  /// disambiguation stubs. They carry sitelinks, so the notability filter
  /// lets them through; they are excluded by what they are instead.
  static const List<String> wikimediaInternalTypes = [
    'Q4167836', // Wikimedia category
    'Q13406463', // Wikimedia list article
    'Q11266439', // Wikimedia template
    'Q4167410', // Wikimedia disambiguation page
    'Q17442446', // Wikimedia internal item
    'Q11753321', // Wikimedia navigational template
  ];

  static final RegExp _qid = RegExp(r'^Q\d+$');
  static final RegExp _pid = RegExp(r'^P\d+$');

  /// Titles from Wikipedia's own namespaces — project pages, categories,
  /// templates and the like.
  ///
  /// Some carry no "instance of" statement at all, so filtering by type
  /// cannot catch them; the prefix always gives them away.
  static final RegExp _namespacedTitle = RegExp(
    r'^(Wikipedia|Category|Portal|Template|Help|Module|Draft|MediaWiki|Talk|'
    r'File|Book|Special|Wikt|User)\s*:',
    caseSensitive: false,
  );

  /// Ephemeral, list, and index articles that spike in daily pageviews
  /// without making strong editorial starting topics.
  static final RegExp _ephemeralTitle = RegExp(
    r'^(List of|Lists of|Deaths in|Timeline of|Index of|Outline of|'
    r'Glossary of|Bibliography of|\d{4}(?:\s|$|[–-]))|'
    r'\((?:disambiguation|filmography|discography|season)\)$',
    caseSensitive: false,
  );

  /// Extracts a clean `File:...` title from a Wikidata P18/P10/P51 value.
  ///
  /// Wikidata SPARQL returns media properties as full Special:FilePath URIs
  /// (e.g. `http://commons.wikimedia.org/wiki/Special:FilePath/Foo%20bar.jpg`).
  /// Passing that raw URI to Commons fails with `missing: true`, so we
  /// normalize both URIs and bare filenames into a canonical `File:` title.
  static String? extractCommonsFileName(String? raw) {
    if (raw == null) return null;
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.pathSegments.isEmpty) return null;
      final segments = uri.pathSegments;
      final filePathIdx = segments.indexWhere(
        (s) => s.toLowerCase() == 'special:filepath',
      );
      if (filePathIdx != -1 && filePathIdx + 1 < segments.length) {
        trimmed = segments.sublist(filePathIdx + 1).join('/');
      } else {
        trimmed = segments.last;
      }
      try {
        trimmed = Uri.decodeComponent(trimmed);
      } on ArgumentError {
        // Keep raw segment if percent-encoding is malformed.
      }
    }

    trimmed = trimmed.replaceAll('_', ' ').trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.toLowerCase().startsWith('file:')) {
      final rest = trimmed.substring(5).trim();
      return rest.isEmpty ? null : 'File:$rest';
    }
    return 'File:$trimmed';
  }

  // ---------------------------------------------------------------- queries

  static Uri sparqlUrl(String query) => Uri.https(
    'query.wikidata.org',
    '/sparql',
    {'query': query, 'format': 'json'},
  );

  static Uri randomArticleUrl() => Uri.https('en.wikipedia.org', '/w/api.php', {
    'action': 'query',
    'format': 'json',
    'formatversion': '2',
    'generator': 'random',
    'grnnamespace': '0',
    'grnlimit': '1',
    'prop': 'pageprops',
    'ppprop': 'wikibase_item',
  });

  /// The thousand most-read articles on one day.
  ///
  /// Wikipedia's own traffic is the cheapest honest signal for whether a
  /// topic is one people actually care about. A uniformly random article has
  /// a median of 2.5 language editions and a 281-character lead; a random
  /// article from this list has 47.5 and 1,524.
  static Uri topPageviewsUrl(DateTime day) {
    String two(int value) => value.toString().padLeft(2, '0');
    return Uri.https(
      'wikimedia.org',
      '/api/rest_v1/metrics/pageviews/top/en.wikipedia/all-access/'
          '${day.year}/${two(day.month)}/${two(day.day)}',
    );
  }

  /// Lead paragraphs and Wikidata ids for up to [introBatchSize] articles.
  ///
  /// The item id is asked for alongside the extract so results can be keyed
  /// by QID directly. Matching them back by title would be wrong: Wikipedia
  /// normalizes and follows redirects, so the title asked for is often not
  /// the title returned.
  static Uri articleIntrosUrl(List<String> titles) =>
      Uri.https('en.wikipedia.org', '/w/api.php', {
        'action': 'query',
        'format': 'json',
        'formatversion': '2',
        'titles': titles.join('|'),
        'prop': 'pageprops|extracts|pageimages|categories',
        'ppprop': 'wikibase_item',
        'piprop': 'name',
        'exintro': '1',
        'explaintext': '1',
        'exlimit': '$introBatchSize',
        'clshow': '!hidden',
        'cllimit': 'max',
      });

  static Uri profileUrl(String qid) {
    final values = profileProperties.map((pid) => 'wdt:$pid').join(' ');
    return sparqlUrl('''
SELECT DISTINCT ?property ?propertyLabel ?value ?valueLabel WHERE {
  VALUES ?property { $values }
  wd:$qid ?property ?value .
  ?property rdfs:label ?propertyLabel .
  FILTER(lang(?propertyLabel) = "en")
  OPTIONAL {
    ?value rdfs:label ?valueLabel .
    FILTER(lang(?valueLabel) = "en")
  }
}
LIMIT 80''');
  }

  /// A random topic from the whole of English Wikipedia.
  ///
  /// Drawn from Wikipedia rather than Wikidata directly: a third of Wikidata
  /// is bot-imported scholarly records, so a raw random item is almost never
  /// something a person would want to land on.
  Future<String> randomStartQid() async {
    final body = await _get(randomArticleUrl());
    final json = _decode(body);
    final pages = (json['query'] as Map<String, dynamic>?)?['pages'];
    if (pages is! List || pages.isEmpty) {
      throw const WikidataUnavailable('Wikipedia returned no random article.');
    }
    final qid =
        ((pages.first as Map<String, dynamic>)['pageprops']
                as Map<String, dynamic>?)?['wikibase_item']
            as String?;
    if (qid == null || !_qid.hasMatch(qid)) {
      // Some articles have no Wikidata item; drawing again is cheaper than
      // reasoning about which ones.
      return randomStartQid();
    }
    return qid;
  }

  /// A topic worth landing on: widely read, and with a lead of real substance.
  ///
  /// Falls back to a plain random article when the most-read list cannot be
  /// reached, because an obscure topic still beats no topic at all.
  Future<String> mainstreamStartQid() async {
    for (var attempt = 0; attempt < mainstreamAttempts; attempt++) {
      try {
        final qid = await _mostReadStartQid();
        if (qid != null) return qid;
      } on Object catch (error) {
        debugPrint(
          'Perihelion: most-read draw failed ($error); '
          'falling back to a random article.',
        );
        break;
      }
    }
    return randomStartQid();
  }

  /// One attempt at a most-read topic, or null if that day yielded nothing.
  Future<String?> _mostReadStartQid() async {
    final json = _decode(await _get(topPageviewsUrl(_randomPageviewDay())));
    final items = json['items'];
    if (items is! List || items.isEmpty) return null;
    final articles = (items.first as Map<String, dynamic>)['articles'];
    if (articles is! List) return null;

    final titles = <String>[];
    for (final entry in articles) {
      if (entry is! Map<String, dynamic>) continue;
      final raw = entry['article'];
      if (raw is! String) continue;
      final title = raw.replaceAll('_', ' ');
      // The most-read list is dominated by the front page, project pages,
      // lists, and ephemeral death/year digests.
      if (title == 'Main Page' ||
          title == 'Search' ||
          _namespacedTitle.hasMatch(title) ||
          _ephemeralTitle.hasMatch(title)) {
        continue;
      }
      titles.add(title);
      if (titles.length >= mainstreamTopPool) break;
    }
    if (titles.isEmpty) return null;

    // Weight toward the upper half of the pool so recognizable evergreen
    // topics appear first while still varying across the top 250.
    final upperCutoff = min(140, titles.length);
    final upper = titles.sublist(0, upperCutoff)..shuffle(_random);
    final lower = titles.sublist(upperCutoff)..shuffle(_random);
    final pool = [...upper, ...lower];

    final passing = await _itemsWithParagraph(
      pool.take(mainstreamCandidates).toList(growable: false),
      preferIllustrated: true,
    );
    if (passing.isEmpty) return null;
    return passing[_random.nextInt(passing.length)];
  }

  /// A day whose most-read list has settled. Recent days are excluded because
  /// the ranking is still being computed for them.
  DateTime _randomPageviewDay() {
    final latest = DateTime.now().toUtc().subtract(const Duration(days: 2));
    final span = latest.difference(pageviewsEpoch).inDays;
    if (span <= 0) return pageviewsEpoch;
    return pageviewsEpoch.add(Duration(days: _random.nextInt(span)));
  }

  /// Of [titles], the QIDs whose lead reaches [minIntroCharacters].
  ///
  /// When [preferIllustrated] is true, articles that also carry a Wikipedia
  /// lead `pageimage` are returned if any exist in the batch; otherwise all
  /// paragraph-length items are returned so text-only topics still work.
  Future<List<String>> _itemsWithParagraph(
    List<String> titles, {
    bool preferIllustrated = false,
  }) async {
    final passing = <String>[];
    final illustrated = <String>[];
    for (var i = 0; i < titles.length; i += introBatchSize) {
      final batch = titles.skip(i).take(introBatchSize).toList(growable: false);
      final json = _decode(await _get(articleIntrosUrl(batch)));
      final pages = (json['query'] as Map<String, dynamic>?)?['pages'];
      if (pages is! List) continue;
      for (final page in pages) {
        if (page is! Map<String, dynamic>) continue;
        final qid =
            (page['pageprops'] as Map<String, dynamic>?)?['wikibase_item'];
        if (qid is! String || !_qid.hasMatch(qid)) continue;
        final intro = (page['extract'] as String?)?.trim() ?? '';
        if (intro.isNotEmpty) {
          _remember(
            _introTextCache,
            qid,
            intro.length > 900 ? intro.substring(0, 900) : intro,
          );
        }
        final rawCats = page['categories'];
        if (rawCats is List && rawCats.isNotEmpty) {
          final catNames = <String>[
            for (final entry in rawCats)
              if (entry is Map<String, dynamic> && entry['title'] is String)
                entry['title'] as String,
          ];
          if (catNames.isNotEmpty) {
            _remember(_wikiCategoryCache, qid, catNames);
          }
        }
        final hasImage =
            page['pageimage'] is String &&
            (page['pageimage'] as String).trim().isNotEmpty;
        _remember(_hasImage, qid, hasImage);
        final ok = intro.length >= minIntroCharacters;
        _remember(_hasParagraph, qid, ok);
        if (ok) {
          passing.add(qid);
          if (hasImage) illustrated.add(qid);
        }
      }
    }
    if (preferIllustrated && illustrated.isNotEmpty) return illustrated;
    return passing;
  }

  /// Finds the Wikidata item best matching [phrase].
  ///
  /// Ranked by how many language Wikipedias carry the article, which picks
  /// the concept over a work named after it: "jazz" returns the genre, not
  /// a Queen album of the same name. Null when nothing matches.
  Future<String?> findTopic(String phrase) async {
    final cleaned = phrase.trim().replaceAll('"', '');
    if (cleaned.isEmpty) return null;

    final rows = await _select('''
SELECT ?item WHERE {
  SERVICE wikibase:mwapi {
    bd:serviceParam wikibase:endpoint "www.wikidata.org" ;
                    wikibase:api "EntitySearch" ;
                    mwapi:search "$cleaned" ;
                    mwapi:language "en" ;
                    mwapi:limit "20" .
    ?item wikibase:apiOutputItem mwapi:item .
  }
  ?item wikibase:sitelinks ?n .
  ?sl schema:about ?item ; schema:isPartOf <https://en.wikipedia.org/> .
  FILTER NOT EXISTS { ?item wdt:P31 ?internal .
    VALUES ?internal { ${wikimediaInternalTypes.map((q) => 'wd:$q').join(' ')} } }
}
ORDER BY DESC(?n)
LIMIT 1''');
    if (rows.isEmpty) return null;
    final qid = _localName(_value(rows.first, 'item') ?? '');
    return _qid.hasMatch(qid) ? qid : null;
  }

  /// Label, description, category and the optional Commons image for one item.
  Future<WikidataNode> node(String qid) async {
    _requireQid(qid);
    final cached = _nodeCache[qid];
    if (cached != null) return cached;

    // The article title is asked for as a fallback name. Wikidata's English
    // label is missing more often than one would expect — Q36301 is Anne
    // Hathaway, labelled in Arabic, Czech, Greek, Hebrew and Korean but not
    // English — and without a fallback the app shows a bare Q-number and then
    // searches Wikipedia for it, which of course finds nothing.
    final query =
        '''
SELECT ?label ?description ?type ?article ?image WHERE {
  OPTIONAL { wd:$qid rdfs:label ?label . FILTER(lang(?label) = "en") }
  OPTIONAL { wd:$qid schema:description ?description . FILTER(lang(?description) = "en") }
  OPTIONAL { wd:$qid wdt:P31 ?type }
  OPTIONAL { wd:$qid wdt:P18 ?image }
  OPTIONAL { ?sitelink schema:about wd:$qid ;
                       schema:isPartOf <https://en.wikipedia.org/> ;
                       schema:name ?article }
}
LIMIT 20''';

    final rows = await _select(query);
    if (rows.isEmpty) {
      throw WikidataUnavailable('Wikidata has no item $qid.');
    }
    // Scanned across rows rather than read off the first: the P31 join
    // multiplies rows, and an optional can be unbound on any one of them.
    String? firstOf(String key) {
      for (final row in rows) {
        final value = _value(row, key);
        if (value != null && value.isNotEmpty) return value;
      }
      return null;
    }

    final article = firstOf('article');
    final label = firstOf('label') ?? article ?? qid;
    final description = firstOf('description') ?? '';
    final imageFileName = extractCommonsFileName(firstOf('image'));
    final types = rows
        .map((r) => _value(r, 'type'))
        .whereType<String>()
        .map(_localName)
        .toList(growable: false);

    final result = WikidataNode(
      qid: qid,
      label: label,
      description: description,
      category: WikidataCategoryMap.forTypes(types),
      imageFileName: imageFileName,
      articleTitle: article,
    );
    _remember(_nodeCache, qid, result);
    return result;
  }

  /// Structured facts for the item reader, cached on disk as well as in
  /// memory. The graph uses [node] for lightweight satellite draws; this
  /// richer query only runs when a reader page is opened.
  Future<WikidataProfile> profileFor(String qid) async {
    _requireQid(qid);
    await _ensureProfilesLoaded();
    final cached = _profileCache[qid];
    if (cached != null) return cached;

    final json = _decode(await _get(profileUrl(qid)));
    final rows =
        ((json['results'] as Map<String, dynamic>?)?['bindings'] as List<dynamic>?)
            ?.whereType<Map<String, dynamic>>()
            .toList(growable: false);
    if (rows == null) {
      throw const WikidataUnavailable('Wikidata returned no profile facts.');
    }

    final facts = <WikidataFact>[];
    final seen = <String>{};
    for (final row in rows) {
      final propertyId = _localName(_value(row, 'property') ?? '');
      final propertyLabel = _value(row, 'propertyLabel');
      final rawValue = _value(row, 'value');
      if (!_pid.hasMatch(propertyId) ||
          propertyLabel == null ||
          rawValue == null ||
          rawValue.isEmpty) {
        continue;
      }
      final value = _value(row, 'valueLabel') ?? rawValue;
      final key = '$propertyId|$value';
      if (!seen.add(key)) continue;
      facts.add(
        WikidataFact(
          propertyId: propertyId,
          propertyLabel: propertyLabel,
          value: value,
          valueId: rawValue.startsWith('http') ? _localName(rawValue) : null,
        ),
      );
    }
    facts.sort((a, b) {
      final group = WikidataProfile.groupFor(a.propertyId).index.compareTo(
        WikidataProfile.groupFor(b.propertyId).index,
      );
      return group == 0
          ? a.propertyLabel.compareTo(b.propertyLabel)
          : group;
    });

    final profile = WikidataProfile(
      qid: qid,
      facts: List<WikidataFact>.unmodifiable(facts),
    );
    _profileCache[qid] = profile;
    try {
      await _profileStore.save(_profileCache);
    } on Object {
      // A storage failure must not turn a successfully fetched item into an
      // unusable reader screen.
    }
    return profile;
  }

  Future<void> _ensureProfilesLoaded() async {
    final running = _profileLoad;
    if (running != null) {
      await running;
      return;
    }
    final load = _profileStore.load().then(_profileCache.addAll);
    _profileLoad = load;
    await load;
  }

  /// Every property with at least one statement joining [qid] to another
  /// item, in either direction. Cached: this does not change between visits.
  Future<List<PropertyLink>> propertiesFor(String qid) async {
    _requireQid(qid);
    final cached = _propertyCache[qid];
    if (cached != null) return cached;

    final query =
        '''
SELECT DISTINCT ?pd ?dir WHERE {
  {
    SELECT DISTINCT ?pd ("out" AS ?dir) WHERE {
      wd:$qid ?pd ?o . ?prop wikibase:directClaim ?pd .
      FILTER(isIRI(?o))
    }
    LIMIT 100
  } UNION {
    SELECT DISTINCT ?pd ("in" AS ?dir) WHERE {
      ?s ?pd wd:$qid . ?prop wikibase:directClaim ?pd .
    }
    LIMIT 100
  }
}
LIMIT 200''';

    final rows = await _select(query);
    final links = <PropertyLink>[];
    for (final row in rows) {
      final pid = _localName(_value(row, 'pd') ?? '');
      if (!_pid.hasMatch(pid)) continue;
      // Blocked properties are kept here and filtered when sampling, so the
      // last-resort pass can still reach them rather than leaving a seat empty.
      links.add(PropertyLink(pid: pid, incoming: _value(row, 'dir') == 'in'));
    }
    _remember(_propertyCache, qid, links);
    return links;
  }

  /// Draws six neighbors, semantically biased toward [trail] when present
  /// while reserving a lateral exit seat and guaranteeing every satellite has
  /// an English Wikipedia article.
  Future<List<WikidataNeighbor>> sampleNeighbors(
    String qid, {
    TrailContext? trail,
  }) async {
    // A draw warmed while the user was reading is taken as-is when its trail
    // signature matches (or when no trail was specified), keeping taps instant.
    final wantSig = trail?.signature ?? '';
    final ready = _readyDraws[qid];
    if (ready != null &&
        ready.neighbors.isNotEmpty &&
        (wantSig.isEmpty ||
            ready.signature.isEmpty ||
            ready.signature == wantSig)) {
      _readyDraws.remove(qid);
      _cacheChanged();
      return ready.neighbors;
    }
    return _drawNeighbors(qid, trail: trail);
  }

  /// Warms [qids] in the background so tapping one is instant.
  ///
  /// When [trails] is provided, each satellite's draw is semantically biased
  /// by the exact chain that would reach it if tapped.
  void prefetch(Iterable<String> qids, {Map<String, TrailContext>? trails}) {
    for (final qid in qids) {
      if (!_qid.hasMatch(qid)) continue;
      final trail = trails?[qid];
      final wantSig = trail?.signature ?? '';
      final existing = _readyDraws[qid];
      if (existing != null &&
          (wantSig.isEmpty || existing.signature == wantSig)) {
        continue;
      }
      if (existing != null && wantSig.isNotEmpty) {
        // Trail direction changed since this QID was last warmed; replace it.
        _readyDraws.remove(qid);
        _cacheChanged();
      }
      if (trail != null) {
        _prefetchTrails[qid] = trail;
      }
      if (_prefetching.contains(qid) || _prefetchQueue.contains(qid)) {
        continue;
      }
      _prefetchQueue.add(qid);
    }
    _drainPrefetchQueue();
  }

  /// Drops queued work that is no longer worth doing — the user has moved on
  /// and those satellites are off screen. Work already in flight is allowed
  /// to finish, since its result is still worth caching.
  void cancelPendingPrefetch() {
    _prefetchQueue.clear();
    _prefetchTrails.clear();
  }

  /// Whether any warming is still queued or in flight.
  bool get isPrefetching =>
      _prefetching.isNotEmpty || _prefetchQueue.isNotEmpty;

  /// Whether [qid] can be seated instantly from a warmed draw.
  bool hasReadyDraw(String qid) => _readyDraws.containsKey(qid);

  /// Random topics already drawn and waiting, so "new topic" is immediate.
  final List<String> _readyRandom = <String>[];
  bool _warmingRandom = false;

  /// How many random topics to keep in hand.
  ///
  /// One, not two. Each attempt costs several queries, and warming a pair
  /// inside a small attempt budget usually meant warming neither.
  static const int randomTopicsWarm = 1;

  /// Attempts allowed when warming a topic.
  static const int randomWarmAttempts = 8;

  /// Seats a warmed topic must reach. Slightly under six: insisting on a
  /// perfect rosette rejected most articles and left nothing warm at all.
  static const int randomWarmMinSeats = seatCount - 1;

  /// Takes a pre-drawn random topic, or null if none is ready yet.
  String? takeWarmRandomQid() {
    if (_readyRandom.isEmpty) return null;
    final qid = _readyRandom.removeAt(0);
    _cacheChanged();
    return qid;
  }

  bool get hasWarmRandomTopic => _readyRandom.isNotEmpty;

  /// Tops up the pool of random topics in the background.
  ///
  /// Only topics that fill every seat are kept, so pressing "new topic" never
  /// lands on a stub — the same standard the foreground path applies, paid
  /// for while the user is reading instead of while they wait.
  void prefetchRandomTopics() {
    if (_warmingRandom || _readyRandom.length >= randomTopicsWarm) return;
    _warmingRandom = true;
    unawaited(_warmRandom());
  }

  Future<void> _warmRandom() async {
    try {
      var attempts = 0;
      while (_readyRandom.length < randomTopicsWarm &&
          attempts < randomWarmAttempts) {
        attempts++;
        final qid = await mainstreamStartQid();
        if (_readyRandom.contains(qid)) continue;
        final center = await node(qid);
        final rootTrail = TrailContext([
          TrailStep(
            qid: center.qid,
            label: center.label,
            category: center.category,
            description: center.description,
          ),
        ]);
        final draw = await _drawNeighbors(qid, trail: rootTrail);
        if (draw.length < randomWarmMinSeats) continue;
        _remember(_readyDraws, qid, _ReadyDraw(draw, rootTrail.signature));
        _readyRandom.add(qid);
        _cacheChanged();
      }
    } on Object catch (error) {
      // Not fatal — pressing "new topic" falls back to drawing on demand.
      debugPrint('Perihelion: random topic warm failed: $error');
    } finally {
      _warmingRandom = false;
    }
  }

  void _drainPrefetchQueue() {
    while (_prefetching.length < maxConcurrentPrefetch &&
        _prefetchQueue.isNotEmpty) {
      final qid = _prefetchQueue.removeAt(0);
      final trail = _prefetchTrails.remove(qid);
      _prefetching.add(qid);
      unawaited(_warm(qid, trail: trail));
    }
  }

  Future<void> _warm(String qid, {TrailContext? trail}) async {
    try {
      await node(qid);
      final draw = await _drawNeighbors(qid, trail: trail);
      if (draw.isNotEmpty) {
        _remember(_readyDraws, qid, _ReadyDraw(draw, trail?.signature ?? ''));
        _cacheChanged();
      }
    } on Object catch (error) {
      // Not fatal — the tap will fetch on demand. Logged rather than
      // swallowed so a systematic prefetch failure is visible in the console.
      debugPrint('Perihelion: prefetch for $qid failed: $error');
    } finally {
      _prefetching.remove(qid);
      _drainPrefetchQueue();
    }
  }

  /// Inserts into a bounded cache, evicting the oldest entry when full.
  static void _remember<T>(Map<String, T> cache, String key, T value) {
    if (cache.length >= maxCacheEntries && !cache.containsKey(key)) {
      cache.remove(cache.keys.first);
    }
    cache[key] = value;
  }

  TrailContext? _enrichTrail(TrailContext? trail) {
    if (trail == null || trail.isEmpty) return null;
    final enriched = <TrailStep>[
      for (final step in trail.steps)
        TrailStep(
          qid: step.qid,
          label: step.label,
          category: step.category,
          description: step.description.isNotEmpty
              ? step.description
              : (_nodeCache[step.qid]?.description ?? ''),
          relationFromParent: step.relationFromParent,
          introText: step.introText ?? _introTextCache[step.qid],
          wikiCategories: step.wikiCategories.isNotEmpty
              ? step.wikiCategories
              : (_wikiCategoryCache[step.qid] ?? const []),
        ),
    ];
    return TrailContext(enriched);
  }

  Future<List<WikidataNeighbor>> _drawNeighbors(
    String qid, {
    TrailContext? trail,
  }) async {
    final all = await propertiesFor(qid);
    if (all.isEmpty) return const [];

    final enrichedTrail = _enrichTrail(trail);
    final trailProfile = enrichedTrail == null
        ? null
        : TrailSemantics.buildTrailProfile(enrichedTrail);

    final unblocked = all
        .where((link) => !blockedProperties.contains(link.pid))
        .toList(growable: false);
    final preferred = TrailSemantics.orderProperties(
      unblocked,
      enrichedTrail,
      _random,
    );

    final chosen = <WikidataNeighbor>[];
    final taken = <String>{};
    final clock = Stopwatch()..start();

    // A couple of slices, because one can come back empty when none of its
    // targets have an article of their own. Strictly bounded: chaining a
    // dozen queries is what made a jump look like it had frozen.
    // Each round widens the net: a fresh slice of properties, and a lower bar
    // for how widely known a neighbor has to be. The best-known candidates
    // therefore take seats first, and the obscure ones only fill what is left.
    for (
      var round = 0;
      round < maxRounds &&
          round < notabilityTiers.length &&
          chosen.length < seatCount &&
          clock.elapsed < sampleBudget;
      round++
    ) {
      var slice = preferred
          .skip(round * propertiesSampled)
          .take(propertiesSampled)
          .toList(growable: false);
      // Once the property list is exhausted, keep going on the first slice
      // with the lower bar rather than stopping early.
      if (slice.isEmpty) {
        slice = preferred.take(propertiesSampled).toList(growable: false);
      }
      if (slice.isEmpty) break;
      final rows = await _neighborRows(
        qid,
        slice,
        requireArticle: true,
        minSitelinks: notabilityTiers[round],
      );
      _absorb(
        await _keepWithParagraph(rows),
        qid,
        chosen,
        taken,
        trail: enrichedTrail,
        trailProfile: trailProfile,
      );
    }

    // Last resort for a thinly connected topic: drop the sitelink floor and
    // paragraph length check, and let blocked properties back in, while STILL
    // strictly requiring an English Wikipedia article so every satellite opens
    // a real article in the reader.
    if (chosen.length < seatCount && clock.elapsed < sampleBudget) {
      final fallback = TrailSemantics.orderProperties(
        all,
        enrichedTrail,
        _random,
      );
      final rows = await _neighborRows(
        qid,
        fallback.take(propertiesSampled).toList(growable: false),
        requireArticle: true,
        minSitelinks: 0,
      );
      _absorb(
        rows,
        qid,
        chosen,
        taken,
        trail: enrichedTrail,
        trailProfile: trailProfile,
      );
    }

    // A stub — a hamlet, a minor species — can genuinely hold fewer than six
    // statements. Step out one hop through a neighbor already on screen.
    // One seed, one query: listing a neighbor's properties can take ten
    // seconds on its own if that neighbor happens to be a country.
    if (chosen.length < seatCount &&
        chosen.isNotEmpty &&
        clock.elapsed < sampleBudget) {
      await _fillFromSecondHop(
        chosen.first,
        qid,
        chosen,
        taken,
        trail: enrichedTrail,
        trailProfile: trailProfile,
      );
    }

    return chosen.take(seatCount).toList(growable: false);
  }

  Future<void> _fillFromSecondHop(
    WikidataNeighbor seed,
    String centerQid,
    List<WikidataNeighbor> chosen,
    Set<String> taken, {
    TrailContext? trail,
    SemanticProfile? trailProfile,
  }) async {
    // Outgoing statements only. The incoming direction is the expensive one,
    // and a stub's neighbor is reached purely to borrow a few extra seats.
    final rows = await _select('''
SELECT ?pd ?dir ?other ?article ?otherLabel ?propLabel ?type WHERE {
  BIND("out" AS ?dir)
  wd:${seed.node.qid} ?pd ?other .
  ?prop wikibase:directClaim ?pd .
  ?sl schema:about ?other ; schema:isPartOf <https://en.wikipedia.org/> ;
      schema:name ?article .
  FILTER NOT EXISTS { ?other wdt:P31 ?internal .
    VALUES ?internal { ${wikimediaInternalTypes.map((q) => 'wd:$q').join(' ')} } }
  OPTIONAL { ?other wdt:P31 ?type }
  SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
}
LIMIT 60''');

    final staged = <WikidataNeighbor>[];
    _absorb(
      rows,
      seed.node.qid,
      staged,
      {...taken, centerQid},
      trail: trail,
      trailProfile: trailProfile,
    );

    for (final hop in staged) {
      if (chosen.length == seatCount) return;
      if (hop.node.qid == centerQid || taken.contains(hop.node.qid)) continue;
      taken.add(hop.node.qid);
      chosen.add(
        WikidataNeighbor(
          node: hop.node,
          relation: 'via ${seed.node.label}',
          incoming: false,
        ),
      );
    }
  }

  Future<List<Map<String, dynamic>>> _neighborRows(
    String qid,
    List<PropertyLink> links, {
    required bool requireArticle,
    required int minSitelinks,
  }) async {
    if (links.isEmpty) return const [];

    final fitted = _fitToUrl(
      links,
      (candidate) => _buildRowsQuery(
        qid,
        candidate,
        requireArticle: requireArticle,
        minSitelinks: minSitelinks,
      ),
    );

    return _select(
      _buildRowsQuery(
        qid,
        fitted,
        requireArticle: requireArticle,
        minSitelinks: minSitelinks,
      ),
    );
  }

  String _buildRowsQuery(
    String qid,
    List<PropertyLink> links, {
    required bool requireArticle,
    required int minSitelinks,
  }) {
    final blocks = links
        .map((link) {
          final pattern = link.incoming
              ? '?other wdt:${link.pid} wd:$qid .'
              : 'wd:$qid wdt:${link.pid} ?other .';
          final tag = '${link.pid}${link.incoming ? 'i' : 'o'}';
          // schema:name carries the article title, which the paragraph check
          // needs. It rides along on a join that already had to happen, so it
          // costs nothing; resolving QIDs to titles afterwards would cost a
          // whole extra round trip per round.
          final article = requireArticle
              ? '?sl$tag schema:about ?other ; '
                    'schema:isPartOf <https://en.wikipedia.org/> ; '
                    'schema:name ?article .'
              : 'FILTER(isIRI(?other))';
          final notable = minSitelinks > 0
              ? '?other wikibase:sitelinks ?n$tag . FILTER(?n$tag >= $minSitelinks)'
              : '';
          return '''
  {
    SELECT ?pd ?dir ?other ?article WHERE {
      BIND(wdt:${link.pid} AS ?pd) BIND("${link.incoming ? 'in' : 'out'}" AS ?dir)
      $pattern
      $article
      $notable
    }
    LIMIT $candidatesPerProperty
  }''';
        })
        .join('\n  UNION');

    // Stated once over the whole result rather than inside each subquery.
    // Repeating it per property pushed the request URL past 9kB and the
    // endpoint answered 414, which in the app looked like a dead tap.
    final internal =
        'FILTER NOT EXISTS { ?other wdt:P31 ?internal . '
        'VALUES ?internal { '
        '${wikimediaInternalTypes.map((q) => 'wd:$q').join(' ')} } }';

    return '''
SELECT ?pd ?dir ?other ?article ?otherLabel ?propLabel ?type WHERE {
$blocks
  ?prop wikibase:directClaim ?pd .
  $internal
  OPTIONAL { ?other wdt:P31 ?type }
  SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
}
LIMIT 600''';
  }

  /// A name worth showing, or null when the row has none.
  ///
  /// Prefers the English label and falls back to the English article title,
  /// which is present whenever the row survived the requireArticle join.
  static String? _readableLabel(Map<String, dynamic> row, String qid) {
    final label = _value(row, 'otherLabel');
    if (label != null && label.isNotEmpty && label != qid) return label;
    final article = _value(row, 'article');
    if (article != null && article.isNotEmpty) return article;
    return null;
  }

  /// Drops rows whose article is a stub, so satellites lead somewhere worth
  /// going.
  ///
  /// Deliberately not applied to the passes below the tiered rounds: those
  /// exist to guarantee six seats, and a duller satellite beats an empty one.
  /// The rule therefore binds whenever it can be met and lifts by itself
  /// exactly when it would otherwise starve a seat.
  Future<List<Map<String, dynamic>>> _keepWithParagraph(
    List<Map<String, dynamic>> rows,
  ) async {
    final unknown = <String>{};
    for (final row in rows) {
      final qid = _localName(_value(row, 'other') ?? '');
      if (!_qid.hasMatch(qid) || _hasParagraph.containsKey(qid)) continue;
      final title = _value(row, 'article');
      if (title != null && title.isNotEmpty) unknown.add(title);
    }

    if (unknown.isNotEmpty) {
      try {
        await _itemsWithParagraph(unknown.toList(growable: false));
      } on Object catch (error) {
        // Losing the check is not worth losing the rosette over: fall through
        // and seat the candidates unfiltered.
        debugPrint(
          'Perihelion: intro check failed ($error); '
          'seating satellites without it.',
        );
        return rows;
      }
    }

    final kept = rows
        .where((row) {
          final qid = _localName(_value(row, 'other') ?? '');
          return _hasParagraph[qid] ?? false;
        })
        .toList(growable: false);
    return kept;
  }

  /// Adds whatever [rows] can contribute to [chosen].
  ///
  /// When [trail] and [trailProfile] are present, seats are chosen with
  /// semantic awareness of the active chain: 4 focused seats that deepen the
  /// current direction, 1 lateral/serendipitous exit seat from a distinct
  /// property/category, and a 6th focused backup seat (used at roots or if
  /// the return link matches another candidate).
  void _absorb(
    List<Map<String, dynamic>> rows,
    String centerQid,
    List<WikidataNeighbor> chosen,
    Set<String> taken, {
    TrailContext? trail,
    SemanticProfile? trailProfile,
  }) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    final types = <String, List<String>>{};
    for (final row in rows) {
      final other = _localName(_value(row, 'other') ?? '');
      if (!_qid.hasMatch(other) || other == centerQid) continue;
      final pid = _localName(_value(row, 'pd') ?? '');
      if (blockedProperties.contains(pid)) continue;
      final key = '$pid|${_value(row, 'dir')}';
      (grouped[key] ??= []).add(row);
      final type = _value(row, 'type');
      if (type != null) (types[other] ??= []).add(_localName(type));
    }
    if (grouped.isEmpty) return;

    if (trail != null && trailProfile != null && !trailProfile.isEmpty) {
      _absorbSemantically(
        grouped: grouped,
        types: types,
        chosen: chosen,
        taken: taken,
        trail: trail,
        trailProfile: trailProfile,
      );
      return;
    }

    final groups = grouped.values.toList()..shuffle(_random);

    for (final group in groups) {
      if (chosen.length == seatCount) return;
      _take(group, types, chosen, taken, freshCategoryOnly: true);
    }
    for (final group in groups) {
      if (chosen.length == seatCount) return;
      _take(group, types, chosen, taken, freshCategoryOnly: false);
    }
    for (final group in groups) {
      while (chosen.length < seatCount &&
          _take(group, types, chosen, taken, freshCategoryOnly: false)) {
        // Keep drawing from this property until it runs dry.
      }
      if (chosen.length == seatCount) return;
    }
  }

  void _absorbSemantically({
    required Map<String, List<Map<String, dynamic>>> grouped,
    required Map<String, List<String>> types,
    required List<WikidataNeighbor> chosen,
    required Set<String> taken,
    required TrailContext trail,
    required SemanticProfile trailProfile,
  }) {
    final scored = <_ScoredCandidate>[];
    final seenInRound = <String>{};

    for (final entry in grouped.entries) {
      final propKey = entry.key;
      final pid = propKey.split('|').first;
      for (final row in entry.value) {
        final qid = _localName(_value(row, 'other') ?? '');
        if (taken.contains(qid) || !seenInRound.add(qid)) continue;
        final label = _readableLabel(row, qid);
        if (label == null || _namespacedTitle.hasMatch(label)) continue;
        final article = _value(row, 'article');
        if (article != null && _namespacedTitle.hasMatch(article)) continue;

        final category = WikidataCategoryMap.forTypes(types[qid] ?? const []);
        final relation = _value(row, 'propLabel') ?? 'related to';
        final baseScore = TrailSemantics.scoreCandidate(
          trailProfile: trailProfile,
          trail: trail,
          qid: qid,
          pid: pid,
          label: label,
          relation: relation,
          category: category,
          introText: _introTextCache[qid],
          wikiCategories: _wikiCategoryCache[qid] ?? const [],
          hasImage: _hasImage[qid] == true,
        );
        final neighbor = WikidataNeighbor(
          node: WikidataNode(
            qid: qid,
            label: label,
            description: '',
            category: category,
            articleTitle: article,
          ),
          relation: relation,
          incoming: _value(row, 'dir') == 'in',
        );
        scored.add(
          _ScoredCandidate(
            neighbor: neighbor,
            propKey: propKey,
            baseScore: baseScore,
            rankScore: baseScore + _random.nextDouble() * 0.05,
          ),
        );
      }
    }

    if (scored.isEmpty) return;

    final usedProps = <String>{};
    final usedCategories = chosen.map((n) => n.node.category).toSet();
    final remaining = List<_ScoredCandidate>.of(scored)
      ..sort((a, b) => b.rankScore.compareTo(a.rankScore));

    void accept(_ScoredCandidate pick) {
      remaining.remove(pick);
      taken.add(pick.neighbor.node.qid);
      usedProps.add(pick.propKey);
      usedCategories.add(pick.neighbor.node.category);
      chosen.add(pick.neighbor);
    }

    // Reserve slot index 4 (the 5th chosen neighbor) as a lateral off-ramp
    // when we have enough candidates; seats 0..3 stay strongly focused, and
    // seat 5 is a 5th focused pick (shown at roots or if return link collides).
    const int lateralSeatIndex = 4;

    while (chosen.length < seatCount && remaining.isNotEmpty) {
      if (chosen.length == lateralSeatIndex && remaining.length >= 2) {
        final lateral = _pickLateralExit(
          remaining,
          usedProps: usedProps,
          usedCategories: usedCategories,
          ancestorQids: trail.ancestorQids,
        );
        if (lateral != null) {
          accept(lateral);
          continue;
        }
      }

      final focused = _pickFocused(
        remaining,
        usedProps: usedProps,
        usedCategories: usedCategories,
      );
      accept(focused);
    }
  }

  /// Picks the strongest semantically aligned candidate, preferring an unused
  /// property and gently preferring a fresh category when its score is close.
  _ScoredCandidate _pickFocused(
    List<_ScoredCandidate> remaining, {
    required Set<String> usedProps,
    required Set<NodeCategory> usedCategories,
  }) {
    final freshProp = remaining
        .where((c) => !usedProps.contains(c.propKey))
        .toList(growable: false);
    final pool = freshProp.isNotEmpty ? freshProp : remaining;
    final best = pool.first;

    // If a fresh-category candidate is nearly as semantically relevant, take
    // it so the rosette keeps visual/conceptual variety without going off-topic.
    for (final candidate in pool) {
      if (best.rankScore - candidate.rankScore > 0.10) break;
      if (!usedCategories.contains(candidate.neighbor.node.category)) {
        return candidate;
      }
    }
    return best;
  }

  /// Picks a surprising but recognizable lateral exit: non-ancestor, distinct
  /// property (and ideally distinct category), from the lower-similarity half
  /// of the pool so the user always has an off-ramp out of a deep tunnel.
  _ScoredCandidate? _pickLateralExit(
    List<_ScoredCandidate> remaining, {
    required Set<String> usedProps,
    required Set<NodeCategory> usedCategories,
    required Set<String> ancestorQids,
  }) {
    final nonAncestors = remaining
        .where((c) => !ancestorQids.contains(c.neighbor.node.qid))
        .toList(growable: false);
    if (nonAncestors.isEmpty) return null;

    // Take the lower-similarity half of remaining candidates so the exit
    // genuinely pivots away from the current thread.
    final tailStart = nonAncestors.length ~/ 2;
    final lowerBand = nonAncestors.sublist(tailStart);

    final distinctPropCat = lowerBand
        .where(
          (c) =>
              !usedProps.contains(c.propKey) &&
              !usedCategories.contains(c.neighbor.node.category),
        )
        .toList(growable: false);
    final distinctProp = lowerBand
        .where((c) => !usedProps.contains(c.propKey))
        .toList(growable: false);
    final pool = distinctPropCat.isNotEmpty
        ? distinctPropCat
        : (distinctProp.isNotEmpty ? distinctProp : lowerBand);

    final illustrated = pool
        .where((c) => _hasImage[c.neighbor.node.qid] == true)
        .toList(growable: false);
    final finalPool = illustrated.isNotEmpty ? illustrated : pool;
    return finalPool[_random.nextInt(finalPool.length)];
  }

  /// Seats one neighbor from [group] if it can. Returns whether it did.
  bool _take(
    List<Map<String, dynamic>> group,
    Map<String, List<String>> types,
    List<WikidataNeighbor> chosen,
    Set<String> taken, {
    required bool freshCategoryOnly,
  }) {
    final onScreen = chosen.map((n) => n.node.category).toSet();

    final candidates = <Map<String, dynamic>>[];
    for (final row in group) {
      final qid = _localName(_value(row, 'other') ?? '');
      if (taken.contains(qid)) continue;
      // wikibase:label hands back the bare Q-number when an item has no
      // English label. The article title is the better name in that case,
      // and discarding the candidate would lose genuinely notable topics.
      final label = _readableLabel(row, qid);
      if (label == null) continue;
      // A page from Wikipedia's own scaffolding is not a topic.
      if (_namespacedTitle.hasMatch(label)) continue;
      final article = _value(row, 'article');
      if (article != null && _namespacedTitle.hasMatch(article)) continue;
      if (freshCategoryOnly) {
        final category = WikidataCategoryMap.forTypes(types[qid] ?? const []);
        if (onScreen.contains(category)) continue;
      }
      candidates.add(row);
    }
    if (candidates.isEmpty) return false;

    // Mildly prefer satellites known to carry an illustration when the
    // property group offers both illustrated and unillustrated choices.
    final illustrated = candidates
        .where((row) => _hasImage[_localName(_value(row, 'other') ?? '')] == true)
        .toList(growable: false);
    final pool = illustrated.isNotEmpty ? illustrated : candidates;

    final row = pool[_random.nextInt(pool.length)];
    final qid = _localName(_value(row, 'other')!);
    taken.add(qid);
    chosen.add(
      WikidataNeighbor(
        node: WikidataNode(
          qid: qid,
          label: _readableLabel(row, qid)!,
          description: '',
          category: WikidataCategoryMap.forTypes(types[qid] ?? const []),
          articleTitle: _value(row, 'article'),
        ),
        relation: _value(row, 'propLabel') ?? 'related to',
        incoming: _value(row, 'dir') == 'in',
      ),
    );
    return true;
  }

  // ------------------------------------------------------------- plumbing

  void _requireQid(String qid) {
    if (!_qid.hasMatch(qid)) {
      throw ArgumentError('Not a Wikidata item id: $qid');
    }
  }

  static String _localName(String iri) =>
      iri.contains('/') ? iri.split('/').last : iri;

  static String? _value(Map<String, dynamic> row, String key) =>
      (row[key] as Map<String, dynamic>?)?['value'] as String?;

  /// Longest request URL to send.
  ///
  /// The endpoint answers 414 somewhere above nine kilobytes, and a 414 in
  /// the app is indistinguishable from a tap that does nothing. Queries are
  /// trimmed to stay well under it rather than discovering the ceiling in
  /// front of a user.
  static const int maxRequestUrlLength = 7000;

  /// Drops properties from the end until the request will fit.
  static List<PropertyLink> _fitToUrl(
    List<PropertyLink> links,
    String Function(List<PropertyLink>) build,
  ) {
    var fitted = links;
    while (fitted.length > 1 &&
        sparqlUrl(build(fitted)).toString().length > maxRequestUrlLength) {
      fitted = fitted.sublist(0, fitted.length - 1);
    }
    return fitted;
  }

  Future<List<Map<String, dynamic>>> _select(String query) async {
    final body = await _get(sparqlUrl(query));
    final json = _decode(body);
    final bindings =
        (json['results'] as Map<String, dynamic>?)?['bindings']
            as List<dynamic>?;
    if (bindings == null) {
      throw const WikidataUnavailable('Wikidata returned no results block.');
    }
    return bindings.cast<Map<String, dynamic>>();
  }

  Map<String, dynamic> _decode(String body) {
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } on FormatException catch (error) {
      throw WikidataUnavailable(
        'Wikidata returned an unreadable response.',
        cause: error,
      );
    }
  }

  Future<String> _get(Uri url) async {
    try {
      return await _fetch(url).timeout(timeout);
    } on WikidataUnavailable {
      rethrow;
    } on Object catch (error) {
      throw WikidataUnavailable(
        'Could not reach Wikidata. Check your connection and try again.',
        cause: error,
      );
    }
  }

  static Future<String> _httpFetch(Uri url) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url);
      request.headers
        ..set(HttpHeaders.userAgentHeader, userAgent)
        ..set(HttpHeaders.acceptHeader, 'application/sparql-results+json');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Wikidata responded ${response.statusCode}',
          uri: url,
        );
      }
      return await response.transform(utf8.decoder).join();
    } finally {
      client.close();
    }
  }
}

class _ReadyDraw {
  const _ReadyDraw(this.neighbors, this.signature);

  final List<WikidataNeighbor> neighbors;
  final String signature;
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.neighbor,
    required this.propKey,
    required this.baseScore,
    required this.rankScore,
  });

  final WikidataNeighbor neighbor;
  final String propKey;
  final double baseScore;
  final double rankScore;
}

/// Convenience for the UI, which colors by category.
extension WikidataNodeColor on WikidataNode {
  NodeCategory get resolvedCategory => category;
}
