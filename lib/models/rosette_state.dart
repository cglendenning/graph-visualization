import 'rosette_layout.dart';
import 'wikidata_node.dart';

/// One rendered rosette: a center and its six seated satellites.
class RosetteState {
  const RosetteState({
    required this.center,
    required this.seats,
    required this.depth,
    required this.degree,
  });

  final WikidataNode center;

  /// Length six, indexed by seat. Entries are null when Wikidata had fewer
  /// usable statements than there are seats.
  final List<WikidataNeighbor?> seats;

  /// Jumps made since launch. Drives the sweep arc.
  final int depth;

  /// How many distinct properties join this item to others.
  final int degree;

  int? seatOf(String qid) {
    for (var i = 0; i < seats.length; i++) {
      if (seats[i]?.node.qid == qid) return i;
    }
    return null;
  }

  Iterable<WikidataNeighbor> get occupied =>
      seats.whereType<WikidataNeighbor>();

  Map<String, dynamic> toJson() => {
    'center': center.toJson(),
    'seats': seats.map((seat) => seat?.toJson()).toList(growable: false),
    'depth': depth,
    'degree': degree,
  };

  factory RosetteState.fromJson(Map<String, dynamic> json) {
    final rawSeats = json['seats'] as List<dynamic>? ?? const [];
    final seats = <WikidataNeighbor?>[
      for (final raw in rawSeats)
        raw is Map<dynamic, dynamic>
            ? WikidataNeighbor.fromJson(raw.cast<String, dynamic>())
            : null,
    ];
    while (seats.length < RosetteLayout.seatCount) {
      seats.add(null);
    }
    return RosetteState(
      center: WikidataNode.fromJson(
        (json['center'] as Map<dynamic, dynamic>).cast<String, dynamic>(),
      ),
      seats: List<WikidataNeighbor?>.unmodifiable(
        seats.take(RosetteLayout.seatCount),
      ),
      depth: json['depth'] as int? ?? 0,
      degree: json['degree'] as int? ?? 0,
    );
  }
}
