/// A Wikimedia Commons image together with the credit information needed to
/// display it responsibly in the app.
class WikimediaImage {
  const WikimediaImage({
    required this.fileName,
    required this.imageUrl,
    required this.filePageUrl,
    required this.credit,
    required this.licenseName,
    required this.licenseUrl,
    this.description,
    this.caption,
    this.width,
    this.height,
    this.sectionId,
    this.localPath,
  });

  final String fileName;
  final Uri imageUrl;
  final Uri filePageUrl;
  final String credit;
  final String licenseName;
  final Uri? licenseUrl;
  final String? description;

  /// Editorial caption from the Wikipedia article when present; falls back
  /// gracefully to [description] in the UI.
  final String? caption;
  final int? width;
  final int? height;
  final int? sectionId;
  final String? localPath;

  String get attribution => '$credit · $licenseName';

  /// Best human-readable caption for editorial display.
  String? get editorialCaption {
    final cap = caption?.trim();
    if (cap != null && cap.isNotEmpty) return cap;
    final desc = description?.trim();
    if (desc != null && desc.isNotEmpty) return desc;
    return null;
  }

  double? get aspectRatio {
    final w = width;
    final h = height;
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    return w / h;
  }

  WikimediaImage copyWith({
    String? localPath,
    String? caption,
    int? sectionId,
  }) => WikimediaImage(
    fileName: fileName,
    imageUrl: imageUrl,
    filePageUrl: filePageUrl,
    credit: credit,
    licenseName: licenseName,
    licenseUrl: licenseUrl,
    description: description,
    caption: caption ?? this.caption,
    width: width,
    height: height,
    sectionId: sectionId ?? this.sectionId,
    localPath: localPath ?? this.localPath,
  );

  Map<String, dynamic> toJson() => {
    'fileName': fileName,
    'imageUrl': imageUrl.toString(),
    'filePageUrl': filePageUrl.toString(),
    'credit': credit,
    'licenseName': licenseName,
    if (licenseUrl != null) 'licenseUrl': licenseUrl.toString(),
    if (description != null) 'description': description,
    if (caption != null) 'caption': caption,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (sectionId != null) 'sectionId': sectionId,
  };

  factory WikimediaImage.fromJson(Map<String, dynamic> json) => WikimediaImage(
    fileName: json['fileName'] as String? ?? '',
    imageUrl: Uri.parse(json['imageUrl'] as String),
    filePageUrl: Uri.parse(json['filePageUrl'] as String),
    credit: json['credit'] as String? ?? 'Public domain',
    licenseName: json['licenseName'] as String? ?? 'Unknown',
    licenseUrl: Uri.tryParse(json['licenseUrl'] as String? ?? ''),
    description: json['description'] as String?,
    caption: json['caption'] as String?,
    width: (json['width'] as num?)?.toInt(),
    height: (json['height'] as num?)?.toInt(),
    sectionId: (json['sectionId'] as num?)?.toInt(),
  );
}
