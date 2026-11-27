import 'wikimedia_image.dart';

enum WikimediaClipKind { audio, video }

/// An open-licensed Wikimedia Commons audio or video clip resolved with a
/// cross-platform playable stream URL, poster frame, and attribution metadata.
class WikimediaMediaClip {
  const WikimediaMediaClip({
    required this.fileName,
    required this.kind,
    required this.streamUrl,
    required this.filePageUrl,
    required this.credit,
    required this.licenseName,
    required this.licenseUrl,
    this.fallbackUrl,
    this.posterUrl,
    this.caption,
    this.description,
    this.durationSeconds,
    this.width,
    this.height,
    this.audioType,
    this.mimeType,
  });

  final String fileName;
  final WikimediaClipKind kind;

  /// Best mobile-playable stream URL (e.g. MP3 for audio; QuickTime/MP4 or
  /// WebM transcode for video).
  final Uri streamUrl;

  /// Original Commons file URL when different from [streamUrl].
  final Uri? fallbackUrl;

  final Uri filePageUrl;
  final Uri? posterUrl;
  final String credit;
  final String licenseName;
  final Uri? licenseUrl;
  final String? caption;
  final String? description;
  final double? durationSeconds;
  final int? width;
  final int? height;

  /// Wikipedia media-list audio subtype: `spoken`, `pronunciation`, `generic`.
  final String? audioType;
  final String? mimeType;

  String get attribution => '$credit · $licenseName';

  /// Clean editorial label derived from caption, description, or file name.
  String get displayTitle {
    final cap = caption?.trim();
    if (cap != null && cap.isNotEmpty) return cap;
    final desc = description?.trim();
    if (desc != null && desc.isNotEmpty && desc.length <= 140) return desc;
    var name = fileName
        .replaceFirst(RegExp(r'^File:', caseSensitive: false), '')
        .replaceFirst(RegExp(r'\.[a-zA-Z0-9]+$'), '')
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (name.isEmpty) {
      return kind == WikimediaClipKind.audio ? 'Audio clip' : 'Video clip';
    }
    return name;
  }

  /// Short editorial badge explaining what kind of clip this is.
  String get badgeLabel {
    if (kind == WikimediaClipKind.video) return 'ARCHIVAL VIDEO';
    return switch (audioType) {
      'spoken' => 'SPOKEN ARTICLE',
      'pronunciation' => 'PRONUNCIATION',
      _ => 'AUDIO CLIP',
    };
  }

  String? get formattedDuration {
    final seconds = durationSeconds;
    if (seconds == null || seconds <= 0) return null;
    final total = seconds.round();
    final hours = total ~/ 3600;
    final mins = (total % 3600) ~/ 60;
    final secs = total % 60;
    final ss = secs.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:${mins.toString().padLeft(2, '0')}:$ss';
    }
    return '$mins:$ss';
  }

  double get aspectRatio {
    final w = width;
    final h = height;
    if (w != null && h != null && w > 0 && h > 0) {
      return (w / h).clamp(0.75, 2.2);
    }
    return 16 / 9;
  }

  Map<String, dynamic> toJson() => {
    'fileName': fileName,
    'kind': kind.name,
    'streamUrl': streamUrl.toString(),
    'filePageUrl': filePageUrl.toString(),
    'credit': credit,
    'licenseName': licenseName,
    if (licenseUrl != null) 'licenseUrl': licenseUrl.toString(),
    if (fallbackUrl != null) 'fallbackUrl': fallbackUrl.toString(),
    if (posterUrl != null) 'posterUrl': posterUrl.toString(),
    if (caption != null) 'caption': caption,
    if (description != null) 'description': description,
    if (durationSeconds != null) 'durationSeconds': durationSeconds,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (audioType != null) 'audioType': audioType,
    if (mimeType != null) 'mimeType': mimeType,
  };

  factory WikimediaMediaClip.fromJson(Map<String, dynamic> json) =>
      WikimediaMediaClip(
        fileName: json['fileName'] as String? ?? '',
        kind: json['kind'] == 'video'
            ? WikimediaClipKind.video
            : WikimediaClipKind.audio,
        streamUrl: Uri.parse(json['streamUrl'] as String),
        fallbackUrl: Uri.tryParse(json['fallbackUrl'] as String? ?? ''),
        filePageUrl: Uri.parse(json['filePageUrl'] as String),
        posterUrl: Uri.tryParse(json['posterUrl'] as String? ?? ''),
        credit: json['credit'] as String? ?? 'Public domain',
        licenseName: json['licenseName'] as String? ?? 'Unknown',
        licenseUrl: Uri.tryParse(json['licenseUrl'] as String? ?? ''),
        caption: json['caption'] as String?,
        description: json['description'] as String?,
        durationSeconds: (json['durationSeconds'] as num?)?.toDouble(),
        width: (json['width'] as num?)?.toInt(),
        height: (json['height'] as num?)?.toInt(),
        audioType: json['audioType'] as String?,
        mimeType: json['mimeType'] as String?,
      );
}

/// All verified open-source media available for one editorial topic screen.
class ArticleMediaBundle {
  const ArticleMediaBundle({
    this.heroImage,
    this.galleryImages = const [],
    this.audioClips = const [],
    this.videoClips = const [],
  });

  static const ArticleMediaBundle empty = ArticleMediaBundle();

  final WikimediaImage? heroImage;
  final List<WikimediaImage> galleryImages;
  final List<WikimediaMediaClip> audioClips;
  final List<WikimediaMediaClip> videoClips;

  bool get isEmpty =>
      heroImage == null &&
      galleryImages.isEmpty &&
      audioClips.isEmpty &&
      videoClips.isEmpty;

  bool get hasAudio => audioClips.isNotEmpty;
  bool get hasVideo => videoClips.isNotEmpty;

  int get totalMediaCount =>
      (heroImage == null ? 0 : 1) +
      galleryImages.length +
      audioClips.length +
      videoClips.length;

  Map<String, dynamic> toJson() => {
    if (heroImage != null) 'heroImage': heroImage!.toJson(),
    'galleryImages': galleryImages.map((i) => i.toJson()).toList(growable: false),
    'audioClips': audioClips.map((c) => c.toJson()).toList(growable: false),
    'videoClips': videoClips.map((c) => c.toJson()).toList(growable: false),
  };

  factory ArticleMediaBundle.fromJson(Map<String, dynamic> json) =>
      ArticleMediaBundle(
        heroImage: json['heroImage'] is Map<dynamic, dynamic>
            ? WikimediaImage.fromJson(
                (json['heroImage'] as Map<dynamic, dynamic>)
                    .cast<String, dynamic>(),
              )
            : null,
        galleryImages: [
          for (final item in json['galleryImages'] as List<dynamic>? ?? const [])
            if (item is Map<dynamic, dynamic>)
              WikimediaImage.fromJson(item.cast<String, dynamic>()),
        ],
        audioClips: [
          for (final item in json['audioClips'] as List<dynamic>? ?? const [])
            if (item is Map<dynamic, dynamic>)
              WikimediaMediaClip.fromJson(item.cast<String, dynamic>()),
        ],
        videoClips: [
          for (final item in json['videoClips'] as List<dynamic>? ?? const [])
            if (item is Map<dynamic, dynamic>)
              WikimediaMediaClip.fromJson(item.cast<String, dynamic>()),
        ],
      );
}
