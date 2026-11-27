/// A lead-section extract fetched from Wikipedia at runtime.
///
/// The text is CC BY-SA 4.0 and is never bundled into the app or modified —
/// it is displayed verbatim alongside the attribution this license requires.
/// See [attribution] and [licenseUrl].
class WikipediaExtract {
  const WikipediaExtract({
    required this.title,
    required this.text,
    required this.articleUrl,
  });

  /// The canonical article title, after redirects have been followed.
  final String title;

  /// Plain-text lead section, verbatim.
  final String text;

  final Uri articleUrl;

  static final Uri licenseUrl =
      Uri.parse('https://creativecommons.org/licenses/by-sa/4.0/');

  static const String licenseName = 'CC BY-SA 4.0';

  /// The credit line shown under the text.
  ///
  /// Says "extract" explicitly: this is the article's opening section
  /// reproduced verbatim, not the whole article and not a rewrite of it.
  String get attribution => 'Extract from "$title" on Wikipedia';

  Map<String, dynamic> toJson() => {
    'title': title,
    'text': text,
    'articleUrl': articleUrl.toString(),
  };

  factory WikipediaExtract.fromJson(Map<String, dynamic> json) =>
      WikipediaExtract(
        title: json['title'] as String? ?? '',
        text: json['text'] as String? ?? '',
        articleUrl: Uri.parse(json['articleUrl'] as String),
      );
}

/// One narrative section parsed verbatim from a Wikipedia article.
class ArticleSection {
  const ArticleSection({
    required this.heading,
    required this.paragraphs,
  });

  final String heading;
  final List<String> paragraphs;

  Map<String, dynamic> toJson() => {
    'heading': heading,
    'paragraphs': paragraphs,
  };

  factory ArticleSection.fromJson(Map<String, dynamic> json) => ArticleSection(
    heading: json['heading'] as String? ?? '',
    paragraphs: [
      for (final p in json['paragraphs'] as List<dynamic>? ?? const [])
        if (p is String && p.trim().isNotEmpty) p,
    ],
  );
}

/// A multi-section editorial article fetched verbatim from English Wikipedia.
///
/// Displays the full lead plus the opening narrative sections (skipping
/// references, bibliographies, and see-also lists) so the center-node reader
/// feels like a substantive magazine story while preserving CC BY-SA 4.0
/// fidelity and attribution.
class WikipediaArticle {
  const WikipediaArticle({
    required this.title,
    required this.articleUrl,
    required this.leadParagraphs,
    required this.sections,
    this.leadImageFileName,
    this.hasMoreSections = false,
  });

  final String title;
  final Uri articleUrl;
  final List<String> leadParagraphs;
  final List<ArticleSection> sections;
  final String? leadImageFileName;
  final bool hasMoreSections;

  String get attribution => 'Extract from "$title" on Wikipedia';

  int get wordCount {
    var count = 0;
    for (final p in leadParagraphs) {
      count += p.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    }
    for (final s in sections) {
      for (final p in s.paragraphs) {
        count += p.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
      }
    }
    return count;
  }

  int get estimatedReadingMinutes => (wordCount / 210).ceil().clamp(1, 20);

  Map<String, dynamic> toJson() => {
    'title': title,
    'articleUrl': articleUrl.toString(),
    'leadParagraphs': leadParagraphs,
    'sections': sections.map((s) => s.toJson()).toList(growable: false),
    if (leadImageFileName != null) 'leadImageFileName': leadImageFileName,
    'hasMoreSections': hasMoreSections,
  };

  factory WikipediaArticle.fromJson(Map<String, dynamic> json) =>
      WikipediaArticle(
        title: json['title'] as String? ?? '',
        articleUrl: Uri.parse(json['articleUrl'] as String),
        leadParagraphs: [
          for (final p in json['leadParagraphs'] as List<dynamic>? ?? const [])
            if (p is String && p.trim().isNotEmpty) p,
        ],
        sections: [
          for (final s in json['sections'] as List<dynamic>? ?? const [])
            if (s is Map<dynamic, dynamic>)
              ArticleSection.fromJson(s.cast<String, dynamic>()),
        ],
        leadImageFileName: json['leadImageFileName'] as String?,
        hasMoreSections: json['hasMoreSections'] as bool? ?? false,
      );
}

/// Thrown when an extract cannot be retrieved.
///
/// [message] is written for the reader, not the log — it is shown on the
/// detail screen directly.
class WikipediaUnavailable implements Exception {
  const WikipediaUnavailable(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() =>
      'WikipediaUnavailable: $message${cause == null ? '' : ' ($cause)'}';
}
