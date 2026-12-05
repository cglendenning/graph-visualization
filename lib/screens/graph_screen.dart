import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/node_category.dart';
import '../models/rosette_layout.dart';
import '../models/wikidata_node.dart';
import '../painters/edge_filament_painter.dart';
import '../painters/instrument_painter.dart';
import '../services/traversal_session.dart';
import '../services/wikidata_service.dart';
import '../services/wikipedia_service.dart';
import '../services/wikimedia_image_service.dart';
import '../services/traversal_archive.dart';
import '../theme/hud_palette.dart';
import '../widgets/hud_readout.dart';
import '../widgets/new_topic_sheet.dart';
import '../widgets/node_circle.dart';
import 'node_detail_screen.dart';
import 'trail_screen.dart';

/// A node resolved to a point on screen for one frame.
class _Placement {
  const _Placement({
    required this.node,
    required this.position,
    required this.radius,
    required this.opacity,
    required this.isCenter,
    required this.neighbor,
  });

  final WikidataNode node;
  final Offset position;
  final double radius;
  final double opacity;
  final bool isCenter;
  final WikidataNeighbor? neighbor;
}

class GraphScreen extends StatefulWidget {
  const GraphScreen({
    super.key,
    required this.wikidata,
    required this.wikipediaService,
    required this.wikimediaImageService,
  });

  final WikidataService wikidata;
  final WikipediaService wikipediaService;
  final WikimediaImageService wikimediaImageService;

  @override
  State<GraphScreen> createState() => _GraphScreenState();
}

class _GraphScreenState extends State<GraphScreen>
    with SingleTickerProviderStateMixin {
  static const Duration _transition = Duration(milliseconds: 560);
  static const double _centerRadius = 64;
  static const double _satelliteRadius = 30;
  static const double _satelliteBlockWidth = 108;

  late final TraversalSession _session;
  late final AnimationController _controller;

  RosetteState? _from;
  RosetteState? _to;

  /// The current transition, worked out whenever the rosettes change rather
  /// than on every frame.
  List<TransitionStep> _plan = const [];

  bool _busy = true;

  /// Set while relocating. Non-null replaces the canvas with a progress
  /// panel, because a dimmed copy of the previous rosette reads as a stall.
  String? _working;
  String? _error;
  bool _hintVisible = true;

  @override
  void initState() {
    super.initState();
    _session = TraversalSession(
      service: widget.wikidata,
      archiveStore: LocalTraversalArchiveStore(),
    );
    _controller = AnimationController(vsync: this, duration: _transition)
      ..addStatusListener(_onStatus);
    widget.wikidata.cacheRevision.addListener(_onCacheChanged);
    _load(() => _session.resumeOrStart());
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _from != null) {
      setState(() {
        _from = null;
        _planTransition();
      });
    }
  }

  void _planTransition() => _plan = RosetteTransition.between(_from, _to);

  void _onCacheChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.wikidata.cacheRevision.removeListener(_onCacheChanged);
    _controller.dispose();
    super.dispose();
  }

  bool get _inFlight => _controller.isAnimating;

  /// Runs one navigation step, holding the outgoing rosette on screen until
  /// the new one has arrived so the canvas never blanks out mid-jump.
  Future<void> _load(Future<void> Function() step, {String? working}) async {
    setState(() {
      _busy = true;
      _working = working;
      _error = null;
    });
    try {
      final outgoing = _to;
      await step();
      if (!mounted) return;
      setState(() {
        _from = working == null ? outgoing : null;
        _to = _session.rosette;
        _busy = false;
        _working = null;
        _planTransition();
      });
      _controller.forward(from: 0);

      // Draw the next rosette for each forward satellite while the reader is
      // looking at this one, biased by the chain that would reach it.
      final arrived = _session.rosette;
      if (arrived != null) {
        final trails = _session.prefetchTrailsForCurrent();
        widget.wikidata
          ..cancelPendingPrefetch()
          ..prefetch(trails.keys, trails: trails)
          ..prefetchRandomTopics();
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _working = null;
        _error = error is WikidataUnavailable
            ? error.message
            : 'Could not reach Wikidata. Check your connection.';
      });
    }
  }

  void _recenterOn(String qid) {
    if (_inFlight || _busy) return;
    HapticFeedback.lightImpact();
    _hintVisible = false;
    _load(() => _session.jumpTo(qid));
  }

  void _stepBack() {
    if (_inFlight || _busy || !_session.canGoBack) return;
    HapticFeedback.lightImpact();
    _load(() => _session.goBack());
  }

  void _reroll() {
    if (_inFlight || _busy) return;
    HapticFeedback.lightImpact();
    unawaited(_newTopic());
  }

  Future<void> _newTopic() async {
    if (_inFlight || _busy) return;
    final choice = await NewTopicSheet.show(
      context,
      randomReady: widget.wikidata.hasWarmRandomTopic,
    );
    if (choice == null || !mounted) return;

    switch (choice) {
      case RandomTopic():
        await _load(() => _session.start(), working: 'FINDING A NEW TOPIC');
      case NamedTopic(:final phrase):
        await _load(() async {
          final qid = await widget.wikidata.findTopic(phrase);
          if (qid == null) {
            throw WikidataUnavailable(
              'Nothing on Wikipedia matches "$phrase".',
            );
          }
          await _session.startAt(qid);
        }, working: 'FINDING ${phrase.toUpperCase()}');
    }
  }

  Future<void> _openDetail() async {
    final current = _to;
    if (_inFlight || _busy || current == null) return;
    final targetQid = await Navigator.of(context).push<String?>(
      NodeDetailScreen.route(
        node: current.center,
        degree: current.degree,
        neighbors: current.occupied.toList(growable: false),
        wikidataService: widget.wikidata,
        wikipediaService: widget.wikipediaService,
        wikimediaImageService: widget.wikimediaImageService,
      ),
    );
    if (!mounted || targetQid == null) return;
    _recenterOn(targetQid);
  }

  Future<void> _openTrail() async {
    if (_inFlight || _busy) return;
    final id = await Navigator.of(context).push<String?>(
      TrailScreen.route(
        roots: _session.trailRoots,
        entries: _session.trailEntries,
        currentId: _session.currentTrailId,
      ),
    );
    if (!mounted || id == null || id == _session.currentTrailId) return;
    await _load(() => _session.restore(id));
  }

  double _arriveOpacity(double t) =>
      Curves.easeOut.transform(((t - 0.38) / 0.62).clamp(0.0, 1.0));

  double _departOpacity(double t) =>
      1.0 - Curves.easeIn.transform((t / 0.42).clamp(0.0, 1.0));

  List<_Placement> _placements(Offset center, double orbit, double t) {
    Offset at(int seat) => seat == RosetteTransition.centerSeat
        ? center
        : RosetteLayout.positionForSeat(seat, center, orbit);
    double radius(int seat) =>
        seat == RosetteTransition.centerSeat ? _centerRadius : _satelliteRadius;

    final placements = <_Placement>[];
    for (final step in _plan) {
      final a = step.from;
      final b = step.to;
      if (a != null && b != null) {
        placements.add(
          _Placement(
            node: step.node,
            position: Offset.lerp(at(a), at(b), t)!,
            radius: _lerp(radius(a), radius(b), t),
            opacity: 1,
            isCenter: (t < 0.5 ? a : b) == RosetteTransition.centerSeat,
            neighbor: step.neighbor,
          ),
        );
      } else if (b != null) {
        placements.add(
          _Placement(
            node: step.node,
            position: at(b),
            radius: radius(b),
            opacity: _arriveOpacity(t),
            isCenter: b == RosetteTransition.centerSeat,
            neighbor: step.neighbor,
          ),
        );
      } else if (a != null) {
        placements.add(
          _Placement(
            node: step.node,
            position: at(a),
            radius: radius(a),
            opacity: _departOpacity(t),
            isCenter: a == RosetteTransition.centerSeat,
            neighbor: step.neighbor,
          ),
        );
      }
    }
    return placements;
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;

  List<EdgeFilament> _filaments(
    RosetteState state,
    Map<String, _Placement> byId,
    double opacity,
  ) {
    final hub = byId[state.center.qid];
    if (hub == null || opacity <= 0.01) return const [];
    return [
      for (final n in state.occupied)
        if (byId[n.node.qid] case final target?)
          EdgeFilament(
            hub: hub.position,
            hubRadius: hub.radius,
            target: target.position,
            targetRadius: target.radius,
            hue: n.node.category.color,
            // Live statements carry no strength, so every filament is drawn
            // the same. Nothing here should imply a ranking that Wikidata
            // does not actually provide.
            weight: 0.62,
            opacity: opacity * target.opacity,
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final current = _to;
    final hue = current?.center.category.color ?? HudPalette.aqua;

    return Scaffold(
      backgroundColor: HudPalette.voidBlack,
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: HudPalette.field(hue)),
        child: SafeArea(
          child: Column(
            children: [
              _TopBar(
                canGoBack: _session.canGoBack && !_busy,
                onBack: _stepBack,
                onTrail: _busy ? null : _openTrail,
                trailCount: _session.trailEntries.length,
                onReroll: _busy ? null : _reroll,
                topicReady: widget.wikidata.hasWarmRandomTopic,
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if (_error != null) {
                      return _Failure(message: _error!, onRetry: _reroll);
                    }
                    if (_working != null) {
                      return _Working(label: _working!);
                    }
                    if (current == null) {
                      return const _Booting();
                    }
                    final size = constraints.biggest;
                    final center = Offset(size.width / 2, size.height * 0.47);
                    final orbit = min(
                      size.width / 2 - _satelliteRadius - 22,
                      size.height * 0.40,
                    );
                    return AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) => _buildCanvas(center, orbit),
                    );
                  },
                ),
              ),
              _Footer(
                depth: _session.depth,
                degree: current?.degree ?? 0,
                category: current?.center.category ?? NodeCategory.concept,
                busy: _busy,
                hintVisible: _hintVisible && _session.depth == 0 && !_busy,
                bottomInset: media.padding.bottom,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCanvas(Offset center, double orbit) {
    final t = Curves.easeInOutCubic.transform(_controller.value);
    final placements = _placements(center, orbit, t);
    final byId = {for (final p in placements) p.node.qid: p};

    final incoming = _to == null
        ? <EdgeFilament>[]
        : _filaments(_to!, byId, _arriveOpacity(t));
    final outgoing = _from == null
        ? <EdgeFilament>[]
        : _filaments(_from!, byId, _departOpacity(t));

    final toHub = _to == null ? null : byId[_to!.center.qid];

    return IgnorePointer(
      ignoring: _inFlight || _busy,
      child: Opacity(
        opacity: _busy ? 0.45 : 1,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (toHub != null)
              Positioned.fill(
                child: CustomPaint(
                  painter: InstrumentPainter(
                    center: toHub.position,
                    orbitRadius: orbit,
                    centerRadius: toHub.radius,
                    degree: _to!.degree,
                    maxDegree: 140,
                    depth: _session.depth,
                    hue: _to!.center.category.color,
                    opacity: _arriveOpacity(t),
                  ),
                ),
              ),
            Positioned.fill(
              child: CustomPaint(
                painter: EdgeFilamentPainter([...outgoing, ...incoming]),
              ),
            ),
            for (final p in placements) _buildNode(p),
          ],
        ),
      ),
    );
  }

  Widget _buildNode(_Placement p) {
    if (p.isCenter) {
      return Positioned(
        left: p.position.dx - p.radius,
        top: p.position.dy - p.radius,
        child: Opacity(
          opacity: p.opacity,
          child: GestureDetector(
            onTap: _openDetail,
            child: NodeCircle(
              radius: p.radius,
              hue: p.node.category.color,
              frosted: true,
              child: _CenterLabel(name: p.node.label),
            ),
          ),
        ),
      );
    }

    return Positioned(
      left: p.position.dx - _satelliteBlockWidth / 2,
      top: p.position.dy - p.radius,
      width: _satelliteBlockWidth,
      child: Opacity(
        opacity: p.opacity,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _recenterOn(p.node.qid),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ReadyMark(
                ready:
                    _session.isAncestor(p.node.qid) ||
                    widget.wikidata.hasReadyDraw(p.node.qid),
                child: NodeCircle(
                  radius: p.radius,
                  hue: p.node.category.color,
                  emphasis: 0.85,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                p.node.label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: HudPalette.satelliteName,
              ),
              if (p.neighbor != null) ...[
                const SizedBox(height: 3),
                Text(
                  p.neighbor!.phrasing.toUpperCase(),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: HudPalette.relation,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CenterLabel extends StatelessWidget {
  const _CenterLabel({required this.name});

  final String name;

  double get _fontSize {
    if (name.length <= 12) return 18;
    if (name.length <= 20) return 16;
    if (name.length <= 30) return 14;
    return 12;
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      name,
      textAlign: TextAlign.center,
      maxLines: 4,
      overflow: TextOverflow.ellipsis,
      style: HudPalette.nodeName.copyWith(fontSize: _fontSize),
    );
  }
}

class _Booting extends StatelessWidget {
  const _Booting();

  @override
  Widget build(BuildContext context) =>
      Center(child: Text('FINDING A TOPIC', style: HudPalette.telemetry));
}

/// Shown while relocating: a moving bar and what is being looked for.
class _Working extends StatefulWidget {
  const _Working({required this.label});

  final String label;

  @override
  State<_Working> createState() => _WorkingState();
}

class _WorkingState extends State<_Working>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 44),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.label,
              textAlign: TextAlign.center,
              style: HudPalette.telemetry.copyWith(
                color: HudPalette.aqua,
                letterSpacing: 2.2,
              ),
            ),
            const SizedBox(height: 18),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                height: 2,
                width: 200,
                child: Stack(
                  children: [
                    Container(color: HudPalette.aqua.withValues(alpha: 0.12)),
                    AnimatedBuilder(
                      animation: _sweep,
                      builder: (context, _) => Align(
                        alignment: Alignment(_sweep.value * 4 - 2, 0),
                        child: Container(
                          width: 64,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                HudPalette.aqua.withValues(alpha: 0),
                                HudPalette.aqua.withValues(alpha: 0.9),
                                HudPalette.aqua.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'READING WIKIDATA',
              style: HudPalette.telemetry.copyWith(
                fontSize: 8.5,
                color: HudPalette.aquaDim,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Failure extends StatelessWidget {
  const _Failure({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 14,
                height: 1.55,
                color: Color(0xFF7E97A4),
              ),
            ),
            const SizedBox(height: 18),
            GestureDetector(
              onTap: onRetry,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: HudPalette.aqua.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(
                  'TRY ANOTHER TOPIC',
                  style: HudPalette.telemetry.copyWith(color: HudPalette.aqua),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.canGoBack,
    required this.onBack,
    required this.onTrail,
    required this.trailCount,
    required this.onReroll,
    required this.topicReady,
  });

  final bool canGoBack;
  final VoidCallback onBack;
  final VoidCallback? onTrail;
  final int trailCount;
  final VoidCallback? onReroll;

  /// Whether a topic is already drawn and waiting behind "new topic".
  final bool topicReady;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 46,
      child: Row(
        // Stretch, so each control is as tall as the bar and comfortably
        // tappable rather than a hairline of text.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (canGoBack)
            _BarButton(
              onTap: onBack,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.chevron_left, size: 18, color: HudPalette.aquaDim),
                  SizedBox(width: 2),
                  Text('BACK', style: HudPalette.telemetry),
                ],
              ),
            ),
          const Spacer(),
          _BarButton(
            onTap: onTrail,
            child: Text(
              'TRAIL ${trailCount.toString().padLeft(2, '0')}',
              style: HudPalette.telemetry.copyWith(
                color: onTrail == null
                    ? HudPalette.aquaDim.withValues(alpha: 0.4)
                    : HudPalette.aquaDim,
              ),
            ),
          ),
          _BarButton(
            onTap: onReroll,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (topicReady) ...[
                  const _ReadyDot(),
                  const SizedBox(width: 6),
                ],
                Text(
                  'NEW TOPIC',
                  style: HudPalette.telemetry.copyWith(
                    color: onReroll == null
                        ? HudPalette.aquaDim.withValues(alpha: 0.4)
                        : HudPalette.aquaDim,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A hairline dot meaning "already drawn, this will be instant".
///
/// Deliberately tiny and unlabelled: it is reassurance for anyone who looks
/// for it, not a thing to read on every screen.
class _ReadyDot extends StatelessWidget {
  const _ReadyDot();

  @override
  Widget build(BuildContext context) => Container(
    width: 4,
    height: 4,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: HudPalette.aqua.withValues(alpha: 0.85),
      boxShadow: [
        BoxShadow(color: HudPalette.aqua.withValues(alpha: 0.6), blurRadius: 4),
      ],
    ),
  );
}

/// Places the readiness dot at the top of a satellite, on its ring.
class _ReadyMark extends StatelessWidget {
  const _ReadyMark({required this.ready, required this.child});

  final bool ready;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!ready) return child;
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.topCenter,
      children: [
        child,
        const Positioned(top: -3, child: _ReadyDot()),
      ],
    );
  }
}

/// A control in the top bar.
///
/// Fills the bar's full height on purpose: laid out by its label alone, a
/// line of 10px telemetry type gives a hit area about ten pixels tall, which
/// reads to the user as a button that does not work.
class _BarButton extends StatelessWidget {
  const _BarButton({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Center(widthFactor: 1, child: child),
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({
    required this.depth,
    required this.degree,
    required this.category,
    required this.busy,
    required this.hintVisible,
    required this.bottomInset,
  });

  final int depth;
  final int degree;
  final NodeCategory category;
  final bool busy;
  final bool hintVisible;
  final double bottomInset;

  String get _hint => busy
      ? 'DRAWING FROM WIKIDATA'
      : 'TAP A SATELLITE TO TRAVEL  ·  TAP THE CENTRE FOR DETAIL';

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset > 0 ? 8 : 22, top: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HudReadout(
            depth: depth,
            degree: degree,
            categoryLabel: category.label,
            hue: category.color,
          ),
          SizedBox(
            height: 22,
            child: AnimatedOpacity(
              opacity: busy || hintVisible ? 1 : 0,
              duration: const Duration(milliseconds: 300),
              child: Padding(
                padding: const EdgeInsets.only(top: 9),
                child: Text(
                  _hint,
                  textAlign: TextAlign.center,
                  style: HudPalette.telemetry.copyWith(
                    fontSize: 8.5,
                    color: busy ? HudPalette.aqua : HudPalette.aquaDim,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
