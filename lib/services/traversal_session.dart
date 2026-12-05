import '../models/rosette_layout.dart';
import '../models/rosette_state.dart';
import '../models/wikidata_node.dart';
import 'trail_semantics.dart';
import 'traversal_archive.dart';
import 'wikidata_service.dart';

export '../models/rosette_state.dart';

/// One node's part in a transition between two rosettes.
class TransitionStep {
  const TransitionStep({
    required this.node,
    required this.from,
    required this.to,
    required this.neighbor,
  });

  final WikidataNode node;

  /// Seat index, [RosetteTransition.centerSeat] for the center, or null when
  /// the node is absent from that side of the transition.
  final int? from;
  final int? to;

  /// How the node relates to the center it is seated around.
  final WikidataNeighbor? neighbor;

  bool get isCenter =>
      from == RosetteTransition.centerSeat ||
      to == RosetteTransition.centerSeat;
}

/// Works out who moves where between two rosettes.
///
/// Computed once per transition rather than per frame. Seats are kept as
/// indices, not points, so the result survives a resize and the per-frame
/// work is reduced to interpolation.
class RosetteTransition {
  const RosetteTransition._();

  /// Stands in for a seat index when a node is the center.
  static const int centerSeat = -1;

  static List<TransitionStep> between(RosetteState? from, RosetteState? to) {
    final steps = <TransitionStep>[];
    final seen = <String>{};

    void add(WikidataNode node, WikidataNeighbor? neighbor) {
      if (!seen.add(node.qid)) return;
      steps.add(
        TransitionStep(
          node: node,
          from: seatIn(from, node.qid),
          to: seatIn(to, node.qid),
          neighbor: neighbor,
        ),
      );
    }

    for (final state in [to, from]) {
      if (state == null) continue;
      for (final n in state.occupied) {
        add(n.node, n);
      }
    }
    for (final state in [from, to]) {
      if (state != null) add(state.center, null);
    }

    // Centers paint last, so they sit above their own satellites.
    steps.sort((a, b) {
      if (a.isCenter == b.isCenter) return 0;
      return a.isCenter ? 1 : -1;
    });
    return List<TransitionStep>.unmodifiable(steps);
  }

  /// Where [qid] sits in [state]: a seat, the center, or nowhere.
  static int? seatIn(RosetteState? state, String qid) {
    if (state == null) return null;
    if (state.center.qid == qid) return centerSeat;
    return state.seatOf(qid);
  }
}

/// Holds the current position in Wikidata and the path taken to reach it.
///
/// The trail keeps whole rosettes, not just item ids. Every draw is random,
/// so rebuilding a previous screen from its id would return a different six
/// satellites — which is a new screen wearing an old center, not a way back.
/// Keeping the states makes stepping back exact, and free: no network at all.
///
/// Choosing a new topic creates another root while preserving everything
/// already explored on this device.
// ignore_for_file: prefer_initializing_formals
class TraversalSession {
  TraversalSession({
    required WikidataService service,
    TraversalArchiveStore? archiveStore,
  }) : _service = service,
       _archiveStore = archiveStore;

  final WikidataService _service;
  final TraversalArchiveStore? _archiveStore;
  final List<RosetteState> _history = <RosetteState>[];
  final List<String> _historyIds = <String>[];

  TraversalArchive _archive = TraversalArchive();
  bool _archiveLoaded = false;

  RosetteState? _rosette;

  RosetteState? get rosette => _rosette;

  String? get currentQid => _rosette?.center.qid;

  List<String> get history =>
      List<String>.unmodifiable(_history.map((r) => r.center.qid));

  int get depth => _history.length;

  bool get canGoBack => _history.isNotEmpty;

  String? get previousQid => _history.isEmpty ? null : _history.last.center.qid;

  String? get currentTrailId => _archive.currentId;

  List<TrailEntry> get trailRoots => List<TrailEntry>.unmodifiable([
    for (final id in _archive.roots)
      if (_archive.entries[id] case final entry) entry,
  ]);

  Map<String, TrailEntry> get trailEntries =>
      Map<String, TrailEntry>.unmodifiable(_archive.entries);

  TrailEntry? trailEntry(String id) => _archive.entries[id];

  /// Resumes the last exact rosette saved on this device, or creates the
  /// first root when the archive is empty.
  Future<void> resumeOrStart() async {
    await _ensureArchiveLoaded();
    final id = _archive.currentId;
    final entry = id == null ? null : _archive.entries[id];
    if (entry == null) {
      await start();
      return;
    }
    _rosette = entry.rosette;
    _restoreAncestors(entry);
  }

  /// How many random topics to try before settling for the best of them.
  ///
  /// Most articles fill all six seats first time. A stub about a village or
  /// a minor species may not, and landing on one is a poor way to open.
  ///
  /// Kept low because each attempt is a full rosette draw: four of them in
  /// sequence could take twenty-five seconds. The warmed pool covers the
  /// common case, so this is only the cold fallback.
  static const int startAttempts = 2;

  /// Lands on a random topic drawn from the whole of Wikipedia, preferring
  /// one connected enough to fill every seat.
  Future<void> start() async {
    await _ensureArchiveLoaded();
    // A topic warmed while the user was reading is already vetted and drawn,
    // which turns "new topic" from several seconds into none.
    final warm = _service.takeWarmRandomQid();
    if (warm != null) {
      // The warmed path must enter the same durable root flow as a cold
      // random draw. Otherwise the screen appears, but never becomes part of
      // the permanent map.
      await _beginRoot(await _build(warm, arrivedFrom: null));
      return;
    }

    RosetteState? best;
    for (var attempt = 0; attempt < startAttempts; attempt++) {
      final candidate = await _build(
        await _service.mainstreamStartQid(),
        arrivedFrom: null,
      );
      if (candidate.occupied.length == RosetteLayout.seatCount) {
        best = candidate;
        break;
      }
      if (best == null || candidate.occupied.length > best.occupied.length) {
        best = candidate;
      }
    }
    await _beginRoot(best!);
  }

  /// Opens directly on [qid], clearing any trail behind it.
  ///
  /// Used when the reader names a topic, so they land on that topic rather
  /// than somewhere merely near it.
  Future<void> startAt(String qid) async {
    await _ensureArchiveLoaded();
    await _beginRoot(await _build(qid, arrivedFrom: null));
  }

  /// Re-centers on a satellite, keeping a way back to where the user was.
  Future<void> jumpTo(String qid) async {
    await _ensureArchiveLoaded();
    final leaving = _rosette;
    if (leaving == null) return;
    final seat = leaving.seatOf(qid);
    if (seat == null) {
      throw ArgumentError('$qid is not currently on screen');
    }

    // Tapping an ancestor already on the active chain (including the return
    // satellite seated opposite the direction of travel) steps back to that
    // exact saved screen rather than creating a duplicate loop on the map.
    for (var i = _history.length - 1; i >= 0; i--) {
      if (_history[i].center.qid == qid) {
        _rosette = _history[i];
        _history.removeRange(i, _history.length);
        if (i < _historyIds.length) {
          _archive.currentId = _historyIds[i];
          _historyIds.removeRange(i, _historyIds.length);
          await _saveArchive();
        }
        return;
      }
    }

    final parentId = _archive.currentId;
    final existing = parentId == null
        ? null
        : _archive.entries[parentId]?.children
              .map((id) => _archive.entries[id])
              .whereType<TrailEntry>()
              .where((entry) => entry.rosette.center.qid == qid)
              .firstOrNull;

    if (existing != null) {
      _history.add(leaving);
      if (parentId != null) _historyIds.add(parentId);
      _rosette = existing.rosette;
      _archive.currentId = existing.id;
      await _saveArchive();
      return;
    }

    final taken = leaving.seats[seat]!;
    final back = _returnLink(leaving, seat);
    final trail = _trailContextForTarget(
      taken.node,
      relationFromParent: taken.phrasing,
    );
    final next = await _build(
      qid,
      arrivedFrom: back,
      returnSeat: RosetteLayout.oppositeSeat(seat),
      trail: trail,
    );
    _history.add(leaving);
    if (parentId != null) _historyIds.add(parentId);
    final id = _freshId();
    final entry = TrailEntry(
      id: id,
      parentId: parentId,
      rosette: next,
      createdAt: DateTime.now().toUtc(),
    );
    _archive.entries[id] = entry;
    if (parentId == null) {
      _archive.roots.add(id);
    } else {
      _archive.entries[parentId]?.children.add(id);
    }
    _archive.currentId = id;
    _rosette = next;
    await _saveArchive();
  }

  /// Steps back one jump, restoring that screen exactly as it was.
  ///
  /// Async only to match the other navigation methods and the caller's
  /// loading path; it does no work and touches no network.
  Future<void> goBack() async {
    if (_history.isEmpty) return;
    _rosette = _history.removeLast();
    if (_historyIds.isNotEmpty) {
      _archive.currentId = _historyIds.removeLast();
      await _saveArchive();
    }
  }

  /// Jumps to a saved point in the exploration tree and rebuilds the
  /// immediate back path from its ancestors.
  Future<void> restore(String id) async {
    await _ensureArchiveLoaded();
    final entry = _archive.entries[id];
    if (entry == null) return;
    _rosette = entry.rosette;
    _restoreAncestors(entry);
    await _saveArchive();
  }

  /// The edge that leads back, phrased from the new center's point of view.
  WikidataNeighbor _returnLink(RosetteState leaving, int seat) {
    final taken = leaving.seats[seat]!;
    return WikidataNeighbor(
      node: leaving.center,
      relation: taken.relation,
      incoming: !taken.incoming,
    );
  }

  /// Whether [qid] is already an ancestor on the active trail, meaning tapping
  /// it steps back instantly without touching the network.
  bool isAncestor(String qid) => _history.any((r) => r.center.qid == qid);

  /// Builds a per-satellite [TrailContext] map for background prefetching so
  /// every warmed satellite is already semantically biased by the chain that
  /// would reach it if tapped. Ancestors are omitted because tapping them
  /// restores a saved screen instantaneously with no network calls.
  Map<String, TrailContext> prefetchTrailsForCurrent() {
    final current = _rosette;
    if (current == null) return const {};
    return {
      for (final neighbor in current.occupied)
        if (!isAncestor(neighbor.node.qid))
          neighbor.node.qid: _trailContextForTarget(
            neighbor.node,
            relationFromParent: neighbor.phrasing,
          ),
    };
  }

  TrailContext _trailContextForTarget(
    WikidataNode target, {
    String? relationFromParent,
  }) {
    final steps = <TrailStep>[];
    final states = <RosetteState>[
      ..._history,
      ?_rosette,
    ];

    for (var i = 0; i < states.length; i++) {
      final center = states[i].center;
      String? incomingRel;
      if (i > 0) {
        final prev = states[i - 1];
        final prevSeat = prev.seatOf(center.qid);
        if (prevSeat != null) {
          incomingRel = prev.seats[prevSeat]?.phrasing;
        }
      }
      steps.add(
        TrailStep(
          qid: center.qid,
          label: center.label,
          category: center.category,
          description: center.description,
          relationFromParent: incomingRel,
        ),
      );
    }

    steps.add(
      TrailStep(
        qid: target.qid,
        label: target.label,
        category: target.category,
        description: target.description,
        relationFromParent: relationFromParent,
      ),
    );
    return TrailContext(steps);
  }

  Future<RosetteState> _build(
    String qid, {
    required WikidataNeighbor? arrivedFrom,
    int? returnSeat,
    TrailContext? trail,
  }) async {
    final center = await _service.node(qid);
    final effectiveTrail =
        trail ??
        TrailContext([
          TrailStep(
            qid: center.qid,
            label: center.label,
            category: center.category,
            description: center.description,
          ),
        ]);
    final drawn = await _service.sampleNeighbors(qid, trail: effectiveTrail);
    final properties = await _service.propertiesFor(qid);

    final seats = List<WikidataNeighbor?>.filled(RosetteLayout.seatCount, null);
    final queue = drawn
        .where((n) => n.node.qid != arrivedFrom?.node.qid)
        .toList(growable: true);

    var fillOrder = List<int>.generate(RosetteLayout.seatCount, (i) => i);

    // The way back is guaranteed a seat, opposite the direction of travel,
    // because a random draw will usually not surface it on its own.
    if (arrivedFrom != null && returnSeat != null) {
      seats[returnSeat] = arrivedFrom;
      fillOrder = RosetteLayout.seatsAfter(returnSeat);
    }

    for (final seat in fillOrder) {
      if (queue.isEmpty) break;
      if (seats[seat] != null) continue;
      seats[seat] = queue.removeAt(0);
    }

    return RosetteState(
      center: center,
      seats: List<WikidataNeighbor?>.unmodifiable(seats),
      depth: _history.length,
      degree: properties.length,
    );
  }

  Future<void> _beginRoot(RosetteState state) async {
    _history.clear();
    _historyIds.clear();
    _rosette = state;
    final id = _freshId();
    _archive.entries[id] = TrailEntry(
      id: id,
      parentId: null,
      rosette: state,
      createdAt: DateTime.now().toUtc(),
    );
    _archive.roots.add(id);
    _archive.currentId = id;
    await _saveArchive();
  }

  void _restoreAncestors(TrailEntry entry) {
    _history.clear();
    _historyIds.clear();
    final ancestors = <TrailEntry>[];
    var parentId = entry.parentId;
    while (parentId != null) {
      final parent = _archive.entries[parentId];
      if (parent == null) break;
      ancestors.add(parent);
      parentId = parent.parentId;
    }
    for (final ancestor in ancestors.reversed) {
      _history.add(ancestor.rosette);
      _historyIds.add(ancestor.id);
    }
    _archive.currentId = entry.id;
  }

  Future<void> _ensureArchiveLoaded() async {
    if (_archiveLoaded) return;
    _archiveLoaded = true;
    if (_archiveStore == null) return;
    _archive = await _archiveStore.load() ?? TraversalArchive();
  }

  Future<void> _saveArchive() async {
    final store = _archiveStore;
    if (store != null) await store.save(_archive);
  }

  String _freshId() {
    var id = DateTime.now().microsecondsSinceEpoch.toString();
    var suffix = 0;
    while (_archive.entries.containsKey(id)) {
      suffix++;
      id = '${DateTime.now().microsecondsSinceEpoch}-$suffix';
    }
    return id;
  }
}
