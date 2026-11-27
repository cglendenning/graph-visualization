import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/wikimedia_image.dart';
import '../models/wikimedia_media.dart';
import 'wikidata_service.dart';

typedef WikimediaImageFetcher = Future<String> Function(Uri url);
typedef WikimediaBinaryFetcher = Future<List<int>> Function(Uri url);

/// Resolves Wikimedia Commons images, audio clips, and video clips for a topic
/// while keeping every item's creator, file page, and open license verified.
class WikimediaImageService {
  WikimediaImageService({
    WikimediaImageFetcher? fetcher,
    WikimediaBinaryFetcher? binaryFetcher,
    bool? preferAppleCodecs,
  }) : _fetch = fetcher ?? _httpFetch,
       _binaryFetch = binaryFetcher ?? _httpBinaryFetch,
       _downloadImages = fetcher == null || binaryFetcher != null,
       _diskCacheEnabled = fetcher == null || binaryFetcher != null,
       _preferAppleCodecs = preferAppleCodecs ?? _isApplePlatform();

  final WikimediaImageFetcher _fetch;
  final WikimediaBinaryFetcher _binaryFetch;
  final bool _downloadImages;
  final bool _diskCacheEnabled;
  final bool _preferAppleCodecs;

  final Map<String, WikimediaImage?> _cache = <String, WikimediaImage?>{};
  final Map<String, ArticleMediaBundle> _bundleCache =
      <String, ArticleMediaBundle>{};
  Future<void>? _diskLoad;
  Future<void>? _bundleDiskLoad;

  static const Duration timeout = Duration(seconds: 12);
  static const String userAgent =
      'Perihelion/3.3 (https://github.com/cglendenning/graph-visualization)';

  /// Headers required by Wikimedia CDN for image, audio, and video requests.
  static const Map<String, String> mediaHeaders = {'User-Agent': userAgent};

  static const int maxGalleryImages = 5;
  static const int maxAudioClips = 3;
  static const int maxVideoClips = 2;

  /// Non-editorial assets (icons, badges, vector diagrams, stub symbols) that
  /// should not be treated as feature photography.
  static final RegExp _nonPhotoPattern = RegExp(
    r'\.(svg|tif|tiff|djvu|pdf|mid|midi|ogg|oga|ogv|webm|mp3|wav|flac)$|'
    r'(commons-logo|wikisource|wiktionary|wikiquote|wikibooks|wikinews|'
    r'speaker_icon|loudspeaker|ambox|question_book|nuvola|folder_hexagonal|'
    r'symbol_|red_pog|blue_pog|green_pog|locator_dot|crystal_clear|edit-clear|'
    r'padlock|disambig|stub|flag_of_|coat_of_arms|seal_of_|signature)',
    caseSensitive: false,
  );

  static bool _isApplePlatform() {
    try {
      return Platform.isIOS || Platform.isMacOS;
    } on Object {
      return false;
    }
  }

  /// Normalizes a raw Commons filename or Wikidata `Special:FilePath` URI into
  /// a canonical `File:...` title accepted by the Commons API.
  static String? normalizeFileName(String? raw) =>
      WikidataService.extractCommonsFileName(raw);

  static Uri endpointFor(String fileName) {
    final normalized = normalizeFileName(fileName) ??
        (fileName.startsWith('File:') ? fileName : 'File:$fileName');
    return Uri.https('commons.wikimedia.org', '/w/api.php', {
      'action': 'query',
      'format': 'json',
      'formatversion': '2',
      'titles': normalized,
      'prop': 'imageinfo',
      'iiprop': 'url|extmetadata|size',
      'iiurlwidth': '1200',
    });
  }

  static Uri mediaListEndpointFor(String articleTitle) {
    final encoded = Uri.encodeComponent(articleTitle.replaceAll(' ', '_'));
    return Uri.https(
      'en.wikipedia.org',
      '/api/rest_v1/page/media-list/$encoded',
    );
  }

  static Uri batchImageInfoEndpointFor(List<String> fileNames) =>
      Uri.https('commons.wikimedia.org', '/w/api.php', {
        'action': 'query',
        'format': 'json',
        'formatversion': '2',
        'titles': fileNames.join('|'),
        'prop': 'imageinfo',
        'iiprop': 'url|extmetadata|size',
        'iiurlwidth': '1200',
      });

  static Uri batchVideoInfoEndpointFor(List<String> fileNames) =>
      Uri.https('commons.wikimedia.org', '/w/api.php', {
        'action': 'query',
        'format': 'json',
        'formatversion': '2',
        'titles': fileNames.join('|'),
        'prop': 'videoinfo',
        'viprop': 'url|size|derivatives|extmetadata|mime',
        'viurlwidth': '960',
      });

  Future<WikimediaImage?> imageFor(String? fileName) async {
    final normalized = normalizeFileName(fileName);
    if (normalized == null) return null;
    if (_diskCacheEnabled) await _ensureDiskLoaded();
    if (_cache.containsKey(normalized)) return _cache[normalized];

    try {
      final image = _parseSingleImage(
        await _fetch(endpointFor(normalized)),
        normalized,
      );
      if (image == null) {
        _cache[normalized] = null;
        return null;
      }
      final cachedImage = await _cacheImage(image);
      _cache[normalized] = cachedImage;
      if (_diskCacheEnabled) await _saveMetadata();
      return cachedImage;
    } on Object {
      // A missing or malformed Commons record should make the card disappear,
      // not make an otherwise useful information screen fail.
      _cache[normalized] = null;
      return null;
    }
  }

  /// Resolves a complete multi-modal media bundle (hero photo, inline gallery
  /// photos, audio clips, and video clips) for one Wikipedia article.
  Future<ArticleMediaBundle> mediaBundleFor({
    required String articleTitle,
    String? preferredHeroFileName,
    String? fallbackPageImageFileName,
  }) async {
    final cacheKey = articleTitle.trim();
    if (cacheKey.isEmpty) return ArticleMediaBundle.empty;
    if (_diskCacheEnabled) await _ensureBundleDiskLoaded();
    final cached = _bundleCache[cacheKey];
    if (cached != null) return cached;

    final heroPreference =
        normalizeFileName(fallbackPageImageFileName) ??
        normalizeFileName(preferredHeroFileName);
    final secondaryHero = normalizeFileName(preferredHeroFileName);

    final imageCandidates = <_MediaCandidate>[];
    final audioCandidates = <_MediaCandidate>[];
    final videoCandidates = <_MediaCandidate>[];

    // 1. Discover all embedded images, audio, and video on the Wikipedia page.
    try {
      final rawList = await _fetch(mediaListEndpointFor(cacheKey));
      _extractMediaListCandidates(
        rawList,
        imageCandidates: imageCandidates,
        audioCandidates: audioCandidates,
        videoCandidates: videoCandidates,
      );
    } on Object {
      // Fall back gracefully to Wikidata P18 / pageimage if media-list fails.
    }

    // 2. Build ordered, deduplicated image request list (hero first, then
    //    editorial gallery photos across the article).
    final orderedImageTitles = <String>[];
    final captionsByNorm = <String, String>{};
    final sectionByNorm = <String, int>{};

    void addImageTitle(String? rawTitle, {String? caption, int? sectionId}) {
      final norm = normalizeFileName(rawTitle);
      if (norm == null) return;
      final key = norm.toLowerCase();
      if (caption != null && caption.isNotEmpty) {
        captionsByNorm.putIfAbsent(key, () => caption);
      }
      if (sectionId != null) {
        sectionByNorm.putIfAbsent(key, () => sectionId);
      }
      if (!orderedImageTitles.any((t) => t.toLowerCase() == key)) {
        orderedImageTitles.add(norm);
      }
    }

    if (heroPreference != null && !_isNonPhoto(heroPreference)) {
      addImageTitle(heroPreference, sectionId: 0);
    }
    if (secondaryHero != null && !_isNonPhoto(secondaryHero)) {
      addImageTitle(secondaryHero, sectionId: 0);
    }

    for (final candidate in imageCandidates) {
      if (orderedImageTitles.length >= maxGalleryImages + 3) break;
      addImageTitle(
        candidate.fileName,
        caption: candidate.caption,
        sectionId: candidate.sectionId,
      );
    }

    // 3. Sort audio candidates so archival/music/voice & spoken-article clips
    //    surface ahead of tiny pronunciation clips.
    audioCandidates.sort((a, b) => _audioPriority(a).compareTo(_audioPriority(b)));
    final selectedAudio = audioCandidates.take(maxAudioClips).toList();
    final selectedVideo = videoCandidates.take(maxVideoClips).toList();

    // 4. Batch-resolve images and audio/video in parallel (at most 2 calls).
    final imagesFuture = orderedImageTitles.isEmpty
        ? Future.value(<WikimediaImage>[])
        : _resolveImageBatch(
            orderedImageTitles,
            captionsByNorm: captionsByNorm,
            sectionByNorm: sectionByNorm,
          );

    final avCandidates = [...selectedAudio, ...selectedVideo];
    final clipsFuture = avCandidates.isEmpty
        ? Future.value(<WikimediaMediaClip>[])
        : _resolveClipBatch(avCandidates);

    final resolvedImages = await imagesFuture;
    final resolvedClips = await clipsFuture;

    WikimediaImage? heroImage;
    final gallery = <WikimediaImage>[];
    if (resolvedImages.isNotEmpty) {
      heroImage = await _cacheImage(resolvedImages.first);
      gallery.addAll(resolvedImages.skip(1).take(maxGalleryImages));
    }

    final audioClips = resolvedClips
        .where((c) => c.kind == WikimediaClipKind.audio)
        .toList(growable: false);
    final videoClips = resolvedClips
        .where((c) => c.kind == WikimediaClipKind.video)
        .toList(growable: false);

    final bundle = ArticleMediaBundle(
      heroImage: heroImage,
      galleryImages: List<WikimediaImage>.unmodifiable(gallery),
      audioClips: List<WikimediaMediaClip>.unmodifiable(audioClips),
      videoClips: List<WikimediaMediaClip>.unmodifiable(videoClips),
    );

    _bundleCache[cacheKey] = bundle;
    if (_diskCacheEnabled && !bundle.isEmpty) {
      await _saveBundles();
    }
    return bundle;
  }

  static int _audioPriority(_MediaCandidate c) => switch (c.audioType) {
    'generic' => 0,
    'spoken' => 1,
    'pronunciation' => 2,
    _ => 0,
  };

  static bool _isNonPhoto(String fileName) => _nonPhotoPattern.hasMatch(fileName);

  void _extractMediaListCandidates(
    String rawBody, {
    required List<_MediaCandidate> imageCandidates,
    required List<_MediaCandidate> audioCandidates,
    required List<_MediaCandidate> videoCandidates,
  }) {
    final decoded = jsonDecode(rawBody);
    if (decoded is! Map<String, dynamic>) return;
    final items = decoded['items'];
    if (items is! List) return;

    final seen = <String>{};
    for (final raw in items) {
      if (raw is! Map<String, dynamic>) continue;
      final type = raw['type'] as String?;
      final rawTitle = raw['title'] as String?;
      final norm = normalizeFileName(rawTitle);
      if (type == null || norm == null) continue;
      final key = norm.toLowerCase();
      if (!seen.add(key)) continue;

      final captionObj = raw['caption'];
      final caption = captionObj is Map<String, dynamic>
          ? _clean(captionObj['text'] as String?)
          : null;
      final sectionId = (raw['section_id'] as num?)?.toInt();

      if (type == 'image') {
        final showInGallery = raw['showInGallery'] as bool? ?? true;
        final isLead = raw['leadImage'] as bool? ?? false;
        if (!showInGallery && !isLead) continue;
        if (_isNonPhoto(norm)) continue;
        final candidate = _MediaCandidate(
          fileName: norm,
          kind: _CandidateKind.image,
          caption: caption,
          sectionId: sectionId,
        );
        if (isLead) {
          imageCandidates.insert(0, candidate);
        } else {
          imageCandidates.add(candidate);
        }
      } else if (type == 'audio') {
        audioCandidates.add(
          _MediaCandidate(
            fileName: norm,
            kind: _CandidateKind.audio,
            caption: caption,
            sectionId: sectionId,
            audioType: raw['audio_type'] as String?,
          ),
        );
      } else if (type == 'video') {
        videoCandidates.add(
          _MediaCandidate(
            fileName: norm,
            kind: _CandidateKind.video,
            caption: caption,
            sectionId: sectionId,
          ),
        );
      }
    }
  }

  Future<List<WikimediaImage>> _resolveImageBatch(
    List<String> orderedTitles, {
    required Map<String, String> captionsByNorm,
    required Map<String, int> sectionByNorm,
  }) async {
    try {
      final body = await _fetch(batchImageInfoEndpointFor(orderedTitles));
      final json = jsonDecode(body) as Map<String, dynamic>;
      final pages = (json['query'] as Map<String, dynamic>?)?['pages'];
      if (pages is! List) return const [];

      final byNorm = <String, WikimediaImage>{};
      for (final page in pages) {
        if (page is! Map<String, dynamic>) continue;
        final title = page['title'] as String? ?? '';
        final image = _parseImagePage(page, title);
        if (image == null) continue;
        // Skip tiny icons or banners that slipped past filename filtering.
        if ((image.width != null && image.width! < 180) ||
            (image.height != null && image.height! < 120)) {
          continue;
        }
        final key = (normalizeFileName(image.fileName) ?? image.fileName)
            .toLowerCase();
        byNorm[key] = image.copyWith(
          caption: captionsByNorm[key],
          sectionId: sectionByNorm[key],
        );
      }

      // Preserve requested order (hero first, then section order).
      final ordered = <WikimediaImage>[];
      for (final title in orderedTitles) {
        final match = byNorm[title.toLowerCase()];
        if (match != null) ordered.add(match);
      }
      // Also keep any redirected titles returned under a canonical Commons name.
      for (final img in byNorm.values) {
        if (!ordered.any((e) => e.fileName == img.fileName)) {
          ordered.add(img);
        }
      }
      return ordered;
    } on Object {
      return const [];
    }
  }

  Future<List<WikimediaMediaClip>> _resolveClipBatch(
    List<_MediaCandidate> candidates,
  ) async {
    try {
      final titles = candidates.map((c) => c.fileName).toList(growable: false);
      final body = await _fetch(batchVideoInfoEndpointFor(titles));
      final json = jsonDecode(body) as Map<String, dynamic>;
      final pages = (json['query'] as Map<String, dynamic>?)?['pages'];
      if (pages is! List) return const [];

      final candidateByKey = {
        for (final c in candidates) c.fileName.toLowerCase(): c,
      };
      final clips = <WikimediaMediaClip>[];

      for (final page in pages) {
        if (page is! Map<String, dynamic>) continue;
        if (page['missing'] == true) continue;
        final title = page['title'] as String? ?? '';
        final normTitle = normalizeFileName(title) ?? title;
        final candidate = candidateByKey[normTitle.toLowerCase()];
        final clip = _parseClipPage(page, normTitle, candidate);
        if (clip != null) clips.add(clip);
      }
      return clips;
    } on Object {
      return const [];
    }
  }

  WikimediaMediaClip? _parseClipPage(
    Map<String, dynamic> page,
    String requestedFileName,
    _MediaCandidate? candidate,
  ) {
    final info = (page['videoinfo'] as List<dynamic>?)?.firstOrNull;
    if (info is! Map<String, dynamic>) return null;

    final metadata = (info['extmetadata'] as Map<String, dynamic>?) ?? {};
    String? meta(String key) =>
        (metadata[key] as Map<String, dynamic>?)?['value'] as String?;

    final filePageUrl = Uri.tryParse((info['descriptionurl'] as String?) ?? '');
    final license = _verifiedLicense(metadata);
    if (filePageUrl == null ||
        filePageUrl.scheme != 'https' ||
        filePageUrl.host != 'commons.wikimedia.org' ||
        license == null) {
      return null;
    }

    final rawUrl = Uri.tryParse((info['url'] as String?) ?? '');
    final width = (info['width'] as num?)?.toInt();
    final height = (info['height'] as num?)?.toInt();
    final duration = (info['duration'] as num?)?.toDouble();

    final isVideo =
        candidate?.kind == _CandidateKind.video ||
        (candidate == null && width != null && width > 0 && height != null && height > 0);
    final kind = isVideo ? WikimediaClipKind.video : WikimediaClipKind.audio;

    final derivatives = (info['derivatives'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList(growable: false);

    final chosen = _pickPlayableStream(
      kind: kind,
      derivatives: derivatives,
      originalUrl: rawUrl,
      originalMime: info['mime'] as String?,
    );
    if (chosen == null) return null;

    final rawThumb = info['thumburl'] as String?;
    Uri? posterUrl;
    if (isVideo && rawThumb != null && !rawThumb.contains('fileicon-')) {
      final parsedThumb = Uri.tryParse(rawThumb);
      if (parsedThumb != null && parsedThumb.scheme == 'https') {
        posterUrl = parsedThumb;
      }
    }

    return WikimediaMediaClip(
      fileName: (page['title'] as String?) ?? requestedFileName,
      kind: kind,
      streamUrl: chosen.$1,
      fallbackUrl: rawUrl != null && rawUrl != chosen.$1 ? rawUrl : null,
      filePageUrl: filePageUrl,
      posterUrl: posterUrl,
      credit: license.credit,
      licenseName: license.licenseName,
      licenseUrl: license.licenseUrl,
      caption: candidate?.caption,
      description: _clean(meta('ImageDescription')),
      durationSeconds: duration,
      width: width,
      height: height,
      audioType: candidate?.audioType,
      mimeType: chosen.$2,
    );
  }

  (Uri, String?)? _pickPlayableStream({
    required WikimediaClipKind kind,
    required List<Map<String, dynamic>> derivatives,
    required Uri? originalUrl,
    required String? originalMime,
  }) {
    final candidates = <(int score, Uri uri, String? mime)>[];

    void consider(String? rawSrc, String? mime, {int? height}) {
      if (rawSrc == null || rawSrc.isEmpty) return;
      final normalizedSrc = rawSrc.startsWith('//') ? 'https:$rawSrc' : rawSrc;
      final uri = Uri.tryParse(normalizedSrc);
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return;
      final lowerMime = (mime ?? '').toLowerCase();
      final lowerPath = uri.path.toLowerCase();

      if (kind == WikimediaClipKind.audio) {
        if (lowerMime.contains('audio/mpeg') || lowerPath.endsWith('.mp3')) {
          candidates.add((100, uri, 'audio/mpeg'));
        } else if (lowerMime.contains('audio/mp4') ||
            lowerPath.endsWith('.m4a') ||
            lowerPath.endsWith('.aac')) {
          candidates.add((95, uri, 'audio/mp4'));
        } else if (lowerMime.contains('audio/wav') ||
            lowerPath.endsWith('.wav')) {
          candidates.add((80, uri, 'audio/wav'));
        } else if (!_preferAppleCodecs &&
            (lowerMime.contains('ogg') ||
                lowerMime.contains('opus') ||
                lowerPath.endsWith('.ogg') ||
                lowerPath.endsWith('.oga'))) {
          candidates.add((50, uri, mime));
        }
      } else {
        // Skip DASH manifests that iOS AVPlayer cannot play natively.
        if (lowerMime.contains('dash+xml') || lowerPath.endsWith('.mpd')) {
          return;
        }
        final resBonus = ((height ?? 360) <= 480 ? 10 : 5);
        if (lowerMime.contains('video/mp4') || lowerPath.endsWith('.mp4')) {
          candidates.add((100 + resBonus, uri, 'video/mp4'));
        } else if (lowerMime.contains('mpegurl') ||
            lowerPath.endsWith('.m3u8')) {
          candidates.add((95, uri, 'application/x-mpegURL'));
        } else if (_preferAppleCodecs) {
          if (lowerMime.contains('video/quicktime') ||
              lowerPath.endsWith('.mov')) {
            candidates.add((90 + resBonus, uri, 'video/quicktime'));
          }
        } else {
          if (lowerMime.contains('video/webm') || lowerPath.endsWith('.webm')) {
            candidates.add((92 + resBonus, uri, 'video/webm'));
          } else if (lowerMime.contains('video/quicktime') ||
              lowerPath.endsWith('.mov')) {
            candidates.add((85 + resBonus, uri, 'video/quicktime'));
          }
        }
      }
    }

    for (final d in derivatives) {
      consider(
        d['src'] as String?,
        d['type'] as String?,
        height: (d['height'] as num?)?.toInt(),
      );
    }
    if (originalUrl != null) {
      consider(originalUrl.toString(), originalMime);
    }

    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => b.$1.compareTo(a.$1));
    return (candidates.first.$2, candidates.first.$3);
  }

  Future<void> _ensureDiskLoaded() async {
    final running = _diskLoad;
    if (running != null) {
      await running;
      return;
    }
    final load = _loadMetadata();
    _diskLoad = load;
    await load;
  }

  Future<void> _ensureBundleDiskLoaded() async {
    final running = _bundleDiskLoad;
    if (running != null) {
      await running;
      return;
    }
    final load = _loadBundles();
    _bundleDiskLoad = load;
    await load;
  }

  Future<void> _loadMetadata() async {
    try {
      final file = await _metadataFile;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        if (entry.value is! Map<dynamic, dynamic>) continue;
        final image = WikimediaImage.fromJson(
          (entry.value as Map<dynamic, dynamic>).cast<String, dynamic>(),
        );
        _cache[entry.key] = image.copyWith(localPath: await _existingPath(image));
      }
    } on Object {
      // A stale metadata cache should never hide the reader.
    }
  }

  Future<void> _saveMetadata() async {
    try {
      final file = await _metadataFile;
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({
          for (final entry in _cache.entries)
            if (entry.value != null) entry.key: entry.value!.toJson(),
        }),
        flush: true,
      );
      await temporary.rename(file.path);
    } on Object {
      // The live URL remains a valid fallback if disk storage is unavailable.
    }
  }

  Future<void> _loadBundles() async {
    try {
      final file = await _bundleFile;
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        if (entry.value is! Map<dynamic, dynamic>) continue;
        final bundle = ArticleMediaBundle.fromJson(
          (entry.value as Map<dynamic, dynamic>).cast<String, dynamic>(),
        );
        final hero = bundle.heroImage;
        if (hero != null) {
          final path = await _existingPath(hero);
          _bundleCache[entry.key] = ArticleMediaBundle(
            heroImage: hero.copyWith(localPath: path),
            galleryImages: bundle.galleryImages,
            audioClips: bundle.audioClips,
            videoClips: bundle.videoClips,
          );
        } else {
          _bundleCache[entry.key] = bundle;
        }
      }
    } on Object {
      // A stale bundle cache is equivalent to a cold cache.
    }
  }

  Future<void> _saveBundles() async {
    try {
      final file = await _bundleFile;
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({
          for (final entry in _bundleCache.entries)
            if (!entry.value.isEmpty) entry.key: entry.value.toJson(),
        }),
        flush: true,
      );
      await temporary.rename(file.path);
    } on Object {
      // Network-backed media remains available if disk storage fails.
    }
  }

  Future<WikimediaImage> _cacheImage(WikimediaImage image) async {
    if (!_downloadImages) return image;
    try {
      final file = await _imageFile(image.fileName);
      if (await file.exists()) return image.copyWith(localPath: file.path);
      final bytes = await _binaryFetch(image.imageUrl);
      await file.writeAsBytes(bytes, flush: true);
      return image.copyWith(localPath: file.path);
    } on Object {
      return image;
    }
  }

  Future<String?> _existingPath(WikimediaImage image) async {
    try {
      final file = await _imageFile(image.fileName);
      return await file.exists() ? file.path : null;
    } on Object {
      return null;
    }
  }

  Future<File> _imageFile(String fileName) async {
    final directory = await getApplicationDocumentsDirectory();
    final images = Directory('${directory.path}/perihelion-wikimedia-images');
    await images.create(recursive: true);
    final key = base64UrlEncode(utf8.encode(fileName));
    return File('${images.path}/$key.image');
  }

  Future<File> get _metadataFile async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/perihelion-wikimedia-images.json');
  }

  Future<File> get _bundleFile async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/perihelion-article-media-bundles.json');
  }

  WikimediaImage? _parseSingleImage(String body, String requestedFileName) {
    final json = jsonDecode(body) as Map<String, dynamic>;
    final pages = (json['query'] as Map<String, dynamic>?)?['pages'];
    if (pages is! List || pages.isEmpty) return null;
    final page = pages.first;
    if (page is! Map<String, dynamic>) return null;
    return _parseImagePage(page, requestedFileName);
  }

  WikimediaImage? _parseImagePage(
    Map<String, dynamic> page,
    String requestedFileName,
  ) {
    if (page['missing'] == true) return null;
    final info = (page['imageinfo'] as List<dynamic>?)?.firstOrNull;
    if (info is! Map<String, dynamic>) return null;

    final metadata = (info['extmetadata'] as Map<String, dynamic>?) ?? {};
    String? value(String key) =>
        (metadata[key] as Map<String, dynamic>?)?['value'] as String?;

    final imageUrl = Uri.tryParse(
      (info['thumburl'] as String?) ?? (info['url'] as String?) ?? '',
    );
    final filePageUrl = Uri.tryParse((info['descriptionurl'] as String?) ?? '');
    final license = _verifiedLicense(metadata);
    if (imageUrl == null ||
        filePageUrl == null ||
        imageUrl.scheme != 'https' ||
        imageUrl.host.isEmpty ||
        filePageUrl.scheme != 'https' ||
        filePageUrl.host != 'commons.wikimedia.org' ||
        license == null) {
      return null;
    }

    return WikimediaImage(
      fileName: (page['title'] as String?) ?? requestedFileName,
      imageUrl: imageUrl,
      filePageUrl: filePageUrl,
      credit: license.credit,
      licenseName: license.licenseName,
      licenseUrl: license.licenseUrl,
      description: _clean(value('ImageDescription')),
      width: (info['thumbwidth'] as num?)?.toInt() ??
          (info['width'] as num?)?.toInt(),
      height: (info['thumbheight'] as num?)?.toInt() ??
          (info['height'] as num?)?.toInt(),
    );
  }

  /// Strictly verifies that a Wikimedia Commons file carries an open,
  /// commercially usable, display-safe license and required attribution.
  ///
  /// Rejects non-free/fair-use files, NonCommercial (`NC`), NoDerivatives
  /// (`ND`), GFDL-only files, and attributed licenses missing credit or a
  /// license URL.
  static _VerifiedLicense? _verifiedLicense(Map<String, dynamic> metadata) {
    String? meta(String key) =>
        (metadata[key] as Map<String, dynamic>?)?['value'] as String?;

    final nonFree = _clean(meta('NonFree'))?.toLowerCase();
    if (nonFree == 'true' || nonFree == '1' || nonFree == 'yes') return null;

    final licenseName = _clean(meta('LicenseShortName'));
    if (licenseName == null) return null;

    final usageTerms = _clean(meta('UsageTerms')) ?? '';
    final combined = '$licenseName $usageTerms'.toLowerCase();

    // Reject fair-use, non-free, NC, ND, and all-rights-reserved terms.
    if (RegExp(
      r'fair\s*use|non[- ]?free|all rights reserved|copyrighted\s*$|'
      r'\bnc\b|-nc\b|non[- ]?commercial|\bnd\b|-nd\b|no[- ]?deriv',
    ).hasMatch(combined)) {
      return null;
    }

    final lower = licenseName.toLowerCase();
    final isPublicDomain =
        lower.contains('public domain') ||
        lower == 'pd' ||
        lower.startsWith('pd-') ||
        lower.startsWith('pd ') ||
        lower.contains('cc0') ||
        lower.contains('no restrictions');

    final isAllowedOpenLicense =
        isPublicDomain ||
        RegExp(
          r'^(cc[- ]?by([- ]?sa)?(\s|$|-)|fal(\s|$)|free art|mit(\s|$)|bsd|apache)',
        ).hasMatch(lower);

    if (!isAllowedOpenLicense) return null;

    final rawLicenseUrl = _clean(meta('LicenseUrl'));
    final licenseUrl = rawLicenseUrl == null
        ? null
        : Uri.tryParse(rawLicenseUrl);
    if (!isPublicDomain &&
        (licenseUrl == null ||
            (licenseUrl.scheme != 'https' && licenseUrl.scheme != 'http'))) {
      return null;
    }

    // Prefer author-specified Attribution when provided, then Artist, then Credit.
    final credit =
        _clean(meta('Attribution')) ??
        _clean(meta('Artist')) ??
        _clean(meta('Credit'));
    if (credit == null && !isPublicDomain) return null;

    return _VerifiedLicense(
      credit: credit ?? 'Public domain',
      licenseName: licenseName,
      licenseUrl: licenseUrl,
    );
  }

  static String? _clean(String? value) {
    if (value == null) return null;
    final text = value
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return text.isEmpty ? null : text;
  }

  static Future<String> _httpFetch(Uri url) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url);
      request.headers
        ..set(HttpHeaders.userAgentHeader, userAgent)
        ..set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Wikimedia responded ${response.statusCode}',
          uri: url,
        );
      }
      return await response.transform(utf8.decoder).join();
    } finally {
      client.close();
    }
  }

  static Future<List<int>> _httpBinaryFetch(Uri url) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url);
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Commons image responded ${response.statusCode}',
          uri: url,
        );
      }
      return await response.fold<List<int>>(
        <int>[],
        (bytes, chunk) => bytes..addAll(chunk),
      );
    } finally {
      client.close();
    }
  }
}

class _VerifiedLicense {
  const _VerifiedLicense({
    required this.credit,
    required this.licenseName,
    required this.licenseUrl,
  });

  final String credit;
  final String licenseName;
  final Uri? licenseUrl;
}

enum _CandidateKind { image, audio, video }

class _MediaCandidate {
  const _MediaCandidate({
    required this.fileName,
    required this.kind,
    this.caption,
    this.sectionId,
    this.audioType,
  });

  final String fileName;
  final _CandidateKind kind;
  final String? caption;
  final int? sectionId;
  final String? audioType;
}
