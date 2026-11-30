import 'node_category.dart';

/// One Wikidata item, as much of it as the rosette needs.
class WikidataNode {
  const WikidataNode({
    required this.qid,
    required this.label,
    required this.description,
    required this.category,
    this.imageFileName,
    this.articleTitle,
  });

  /// Wikidata item id, e.g. `Q1741`.
  final String qid;

  final String label;

  /// Wikidata's own one-line description. CC0, and the closest thing the
  /// live graph has to the hand-written taglines it replaced.
  final String description;

  final NodeCategory category;

  /// The Wikimedia Commons file named by Wikidata's P18 property, when one
  /// exists. The file itself is resolved separately so its per-file license
  /// metadata can travel with the image in the reader.
  final String? imageFileName;

  /// Canonical English Wikipedia article title when known from sitelinks.
  final String? articleTitle;

  /// The English Wikipedia article title, preferring the canonical sitelink
  /// title when present and falling back to [label].
  String get wikipediaTitle =>
      (articleTitle != null && articleTitle!.isNotEmpty)
          ? articleTitle!
          : label;

  Map<String, dynamic> toJson() => {
    'qid': qid,
    'label': label,
    'description': description,
    'category': category.id,
    if (imageFileName != null) 'imageFileName': imageFileName,
    if (articleTitle != null) 'articleTitle': articleTitle,
  };

  factory WikidataNode.fromJson(Map<String, dynamic> json) {
    final categoryName = json['category'] as String?;
    final category = _categoryOrConcept(categoryName);
    return WikidataNode(
      qid: json['qid'] as String,
      label: json['label'] as String,
      description: json['description'] as String? ?? '',
      category: category,
      imageFileName: json['imageFileName'] as String?,
      articleTitle: json['articleTitle'] as String?,
    );
  }

  static NodeCategory _categoryOrConcept(String? id) {
    for (final category in NodeCategory.values) {
      if (category.id == id || category.name == id) return category;
    }
    return NodeCategory.concept;
  }
}

/// A neighbor reached from the current center by one Wikidata statement.
class WikidataNeighbor {
  const WikidataNeighbor({
    required this.node,
    required this.relation,
    required this.incoming,
  });

  final WikidataNode node;

  /// The property label, e.g. "place of birth".
  final String relation;

  /// True when the statement lives on the neighbor and points at the
  /// center, which is how most of the interesting edges are stored.
  final bool incoming;

  /// Reads with the center as the subject.
  ///
  /// When [incoming] is true and [relation] already ends with "of" (e.g.
  /// "member of", "capital of"), invert to `has <noun>` instead of producing
  /// awkward duplicates like "member of of".
  String get phrasing {
    if (!incoming) return relation;
    final trimmed = relation.trim();
    if (trimmed.toLowerCase().endsWith(' of') && trimmed.length > 3) {
      return 'has ${trimmed.substring(0, trimmed.length - 3)}';
    }
    return '$trimmed of';
  }

  Map<String, dynamic> toJson() => {
    'node': node.toJson(),
    'relation': relation,
    'incoming': incoming,
  };

  factory WikidataNeighbor.fromJson(Map<String, dynamic> json) =>
      WikidataNeighbor(
        node: WikidataNode.fromJson(
          (json['node'] as Map<dynamic, dynamic>).cast<String, dynamic>(),
        ),
        relation: json['relation'] as String,
        incoming: json['incoming'] as bool? ?? false,
      );
}

/// A property that has at least one statement in the given direction.
class PropertyLink {
  const PropertyLink({required this.pid, required this.incoming});

  /// Property id without prefix, e.g. `P19`.
  final String pid;

  final bool incoming;

  @override
  bool operator ==(Object other) =>
      other is PropertyLink && other.pid == pid && other.incoming == incoming;

  @override
  int get hashCode => Object.hash(pid, incoming);
}

/// Thrown when Wikidata cannot be reached or returns nothing usable.
class WikidataUnavailable implements Exception {
  const WikidataUnavailable(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() =>
      'WikidataUnavailable: $message${cause == null ? '' : ' ($cause)'}';
}
