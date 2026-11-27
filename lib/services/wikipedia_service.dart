import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/wikipedia_extract.dart';

/// Fetches a page body for [url]. Injected so the service can be tested
/// without a network.
typedef WikipediaFetcher = Future<String> Function(Uri url);

/// Retrieves article extracts and structured editorial sections from Wikipedia.
///
/// Nothing here is bundled with the app: the CC BY-SA text is fetched when a
/// detail screen asks for it and cached locally on device. That is what keeps
/// the shipped asset entirely public domain.
class WikipediaService {
  WikipediaService({WikipediaFetcher? fetcher})
      : _fetch = fetcher ?? _httpFetch,
        _diskCacheEnabled = fetcher == null;

  final WikipediaFetcher _fetch;
  final bool _diskCacheEnabled;

  /// Successful lookups only. A failure is worth retrying when the user
  /// returns, since the usual cause is a dropped connection.
  final Map<String, WikipediaExtract> _cache = <String, WikipediaExtract>{};
  final Map<String, WikipediaArticle> _articleCache =
      <String, WikipediaArticle>{};
  Future<void>? _diskLoad;
  Future<void>? _articleDiskLoad;

  static const Duration timeout = Duration(seconds: 12);

  /// Maximum narrative sections to include after the lead so the detail screen
  /// reads like a focused magazine feature rather than a full encyclopedia dump.
  static const int maxEditorialSections = 3;
  static const int maxParagraphsPerSection = 3;

  /// Backmatter and list headings skipped when shaping the editorial reader.
  static final Set<String> _skippedSections = {
    'see also',
    'references',
    'notes',
    'external links',
    'further reading',
    'bibliography',
    'citations',
    'sources',
    'footnotes',
    'gallery',
    'discography',
    'filmography',
    'awards',
    'awards and nominations',
    'honors and awards',
    'honours and awards',
    'selected works',
    'works',
    'publications',
    'explanatory notes',
    'general references',
    'notes and references',
    'citations and notes',
    'references and notes',
  };

  /// Wikimedia's User-Agent policy requires a descriptive agent with a way to
  /// make contact; requests without one are refused.
  static const String userAgent =
      'Perihelion/3.3 (https://github.com/cglendenning/graph-visualization)';

  static Uri endpointFor(String title) =>
      Uri.https('en.wikipedia.org', '/w/api.php', {
        'action': 'query',
        'format': 'json',
        'formatversion': '2',
        'prop': 'extracts',
        'exintro': '1',
        'explaintext': '1',
        'redirects': '1',
        'titles': title,
      });

  /// Fetches the full plain-text article with `== Heading ==` markers plus the
  /// canonical lead page image name so the detail reader can present a
  /// structured editorial story.
  static Uri articleEndpointFor(String title) =>
      Uri.https('en.wikipedia.org', '/w/api.php', {
        'action': 'query',
        'format': 'json',
        'formatversion': '2',
        'prop': 'extracts|pageimages',
        'explaintext': '1',
        'exsectionformat': 'wiki',
        'exlimit': '1',
        'piprop': 'name',
        'redirects': '1',
        'titles': title,
      });

  static Uri articleUrlFor(String title) =>
      Uri.https('en.wikipedia.org', '/wiki/${title.replaceAll(' ', '_')}');

  bool isCached(String title) => _cache.containsKey(title);
  bool isArticleCached(String title) => _articleCache.containsKey(title);

  /// Returns the lead section for [title].
  ///
  /// Throws [WikipediaUnavailable] with a message intended for display.
  Future<WikipediaExtract> extractFor(String title) async {
    if (_diskCacheEnabled) await _ensureDiskLoaded();
    final cached = _cache[title];
    if (cached != null) return cached;

    final String body;
    try {
      body = await _fetch(endpointFor(title)).timeout(timeout);
    } on Object catch (error) {
      throw WikipediaUnavailable(
        'Could not reach Wikipedia. Check your connection and try again.',
        cause: error,
      );
    }

    final extract = _parse(body, title);
    _cache[title] = extract;
    if (_diskCacheEnabled) await _saveDiskCache();
    return extract;
  }

  /// Returns a structured editorial article (lead + opening narrative
  /// sections) for [title].
  Future<WikipediaArticle> articleFor(String title) async {
    if (_diskCacheEnabled) await _ensureArticleDiskLoaded();
    final cached = _articleCache[title];
    if (cached != null) return cached;

    final String body;
    try {
      body = await _fetch(articleEndpointFor(title)).timeout(timeout);
    } on Object catch (error) {
      throw WikipediaUnavailable(
        'Could not reach Wikipedia. Check your connection and try again.',
        cause: error,
      );
    }

    final article = parseArticle(body, title);
    _articleCache[title] = article;
    if (_diskCacheEnabled) await _saveArticleDiskCache();
    return article;
  }

  Future<void> _ensureDiskLoaded() async {
    final running = _diskLoad;
    if (running != null) {
      await running;
      return;
    }
    final load = _loadDiskCache();
    _diskLoad = load;
    await load;
  }

  Future<void> _ensureArticleDiskLoaded() async {
    final running = _articleDiskLoad;
    if (running != null) {
      await running;
      return;
    }
    final load = _loadArticleDiskCache();
    _articleDiskLoad = load;
    await load;
  }

  Future<File> get _cacheFile async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/perihelion-wikipedia-extracts.json');
  }

  Future<File> get _articleCacheFile async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/perihelion-wikipedia-articles.json');
  }

  Future<void> _loadDiskCache() async {
    try {
      final file = await _cacheFile;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        if (entry.value is Map<dynamic, dynamic>) {
          _cache[entry.key] = WikipediaExtract.fromJson(
            (entry.value as Map<dynamic, dynamic>).cast<String, dynamic>(),
          );
        }
      }
    } on Object {
      // A stale local cache is equivalent to a cold cache.
    }
  }

  Future<void> _saveDiskCache() async {
    try {
      final file = await _cacheFile;
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({
          for (final entry in _cache.entries) entry.key: entry.value.toJson(),
        }),
        flush: true,
      );
      await temporary.rename(file.path);
    } on Object {
      // Network-backed reading remains available if storage is unavailable.
    }
  }

  Future<void> _loadArticleDiskCache() async {
    try {
      final file = await _articleCacheFile;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        if (entry.value is Map<dynamic, dynamic>) {
          _articleCache[entry.key] = WikipediaArticle.fromJson(
            (entry.value as Map<dynamic, dynamic>).cast<String, dynamic>(),
          );
        }
      }
    } on Object {
      // A stale local cache is equivalent to a cold cache.
    }
  }

  Future<void> _saveArticleDiskCache() async {
    try {
      final file = await _articleCacheFile;
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({
          for (final entry in _articleCache.entries)
            entry.key: entry.value.toJson(),
        }),
        flush: true,
      );
      await temporary.rename(file.path);
    } on Object {
      // Network-backed reading remains available if storage is unavailable.
    }
  }

  WikipediaExtract _parse(String body, String requestedTitle) {
    final page = _firstPage(body, requestedTitle);
    final text = (page['extract'] as String?)?.trim();
    if (text == null || text.isEmpty) {
      throw WikipediaUnavailable(
        'The Wikipedia article for "$requestedTitle" has no summary.',
      );
    }

    final canonical = page['title'] as String? ?? requestedTitle;
    return WikipediaExtract(
      title: canonical,
      text: text,
      articleUrl: articleUrlFor(canonical),
    );
  }

  WikipediaArticle parseArticle(String body, String requestedTitle) {
    final page = _firstPage(body, requestedTitle);
    final raw = (page['extract'] as String?)?.trim();
    if (raw == null || raw.isEmpty) {
      throw WikipediaUnavailable(
        'The Wikipedia article for "$requestedTitle" has no summary.',
      );
    }

    final canonical = page['title'] as String? ?? requestedTitle;
    final rawPageImage = (page['pageimage'] as String?)?.trim();
    final leadImageFileName =
        rawPageImage != null && rawPageImage.isNotEmpty
            ? (rawPageImage.toLowerCase().startsWith('file:')
                ? rawPageImage
                : 'File:${rawPageImage.replaceAll('_', ' ')}')
            : null;

    final lines = raw.split('\n');
    final leadBuffer = <String>[];
    final parsedSections = <ArticleSection>[];

    String? currentHeading;
    var currentParagraphs = <String>[];
    var skippedTotal = false;

    void flushSection() {
      if (currentHeading == null) return;
      final cleaned = currentParagraphs
          .map((p) => p.trim())
          .where((p) => p.length >= 40)
          .take(maxParagraphsPerSection)
          .toList(growable: false);
      if (cleaned.isNotEmpty) {
        if (parsedSections.length < maxEditorialSections) {
          parsedSections.add(
            ArticleSection(heading: currentHeading!, paragraphs: cleaned),
          );
        } else {
          skippedTotal = true;
        }
      }
      currentHeading = null;
      currentParagraphs = <String>[];
    }

    final h2Pattern = RegExp(r'^==\s+([^=].*?)\s+==$');
    final subHeadingPattern = RegExp(r'^={3,}\s+.*?\s+={3,}$');

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      final h2 = h2Pattern.firstMatch(line);
      if (h2 != null) {
        flushSection();
        final heading = h2.group(1)!.trim();
        final lower = heading.toLowerCase();
        if (_skippedSections.contains(lower) || lower.startsWith('list of ')) {
          currentHeading = null;
          skippedTotal = true;
        } else {
          currentHeading = heading;
          currentParagraphs = <String>[];
        }
        continue;
      }

      if (subHeadingPattern.hasMatch(line)) {
        // Skip sub-headings inside the excerpt so paragraphs stay flowing.
        continue;
      }

      if (currentHeading == null && parsedSections.isEmpty && !skippedTotal) {
        leadBuffer.add(line);
      } else if (currentHeading != null) {
        currentParagraphs.add(line);
      }
    }
    flushSection();

    final leadParagraphs = leadBuffer.isNotEmpty
        ? leadBuffer
        : <String>[raw.split('\n').first.trim()];

    return WikipediaArticle(
      title: canonical,
      articleUrl: articleUrlFor(canonical),
      leadParagraphs: List<String>.unmodifiable(leadParagraphs),
      sections: List<ArticleSection>.unmodifiable(parsedSections),
      leadImageFileName: leadImageFileName,
      hasMoreSections: skippedTotal,
    );
  }

  Map<String, dynamic> _firstPage(String body, String requestedTitle) {
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(body) as Map<String, dynamic>;
    } on FormatException catch (error) {
      throw WikipediaUnavailable(
        'Wikipedia returned an unreadable response.',
        cause: error,
      );
    }

    final pages = (json['query'] as Map<String, dynamic>?)?['pages'];
    if (pages is! List || pages.isEmpty) {
      throw const WikipediaUnavailable('Wikipedia returned no article.');
    }

    final page = pages.first as Map<String, dynamic>;
    if (page['missing'] == true) {
      throw WikipediaUnavailable('No Wikipedia article for "$requestedTitle".');
    }
    return page;
  }

  static Future<String> _httpFetch(Uri url) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url);
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Wikipedia responded ${response.statusCode}',
          uri: url,
        );
      }
      return await response.transform(utf8.decoder).join();
    } finally {
      client.close();
    }
  }
}
