import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../services/traversal_archive.dart';
import '../theme/hud_palette.dart';

/// A pannable, branch-aware map of every exact rosette saved on this device.
class TrailScreen extends StatelessWidget {
  const TrailScreen({
    super.key,
    required this.roots,
    required this.entries,
    required this.currentId,
  });

  final List<TrailEntry> roots;
  final Map<String, TrailEntry> entries;
  final String? currentId;

  static Route<String?> route({
    required List<TrailEntry> roots,
    required Map<String, TrailEntry> entries,
    required String? currentId,
  }) => CupertinoPageRoute<String?>(
    builder: (_) => TrailScreen(roots: roots, entries: entries, currentId: currentId),
  );

  @override
  Widget build(BuildContext context) {
    final layout = _TrailLayout.build(roots, entries);
    return Scaffold(
      backgroundColor: HudPalette.voidBlack,
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: HudPalette.field(HudPalette.aqua)),
        child: SafeArea(
          child: Column(
            children: [
              _TrailBar(onClose: () => Navigator.of(context).pop()),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('YOUR KNOWLEDGE MAP', style: HudPalette.nodeName.copyWith(fontSize: 24)),
                          const SizedBox(height: 6),
                          Text(
                            '${entries.length} exact screens · ${roots.length} ${roots.length == 1 ? 'root' : 'roots'} · tap any node to return',
                            style: HudPalette.relation.copyWith(color: HudPalette.aqua),
                          ),
                        ],
                      ),
                    ),
                    const _MapLegend(),
                  ],
                ),
              ),
              Expanded(
                child: entries.isEmpty
                    ? const _EmptyTrail()
                    : InteractiveViewer(
                        constrained: false,
                        minScale: 0.48,
                        maxScale: 2.4,
                        boundaryMargin: const EdgeInsets.all(180),
                        child: SizedBox(
                          width: layout.size.width,
                          height: layout.size.height,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: CustomPaint(
                                  painter: _TrailEdgesPainter(
                                    entries: entries,
                                    positions: layout.positions,
                                  ),
                                ),
                              ),
                              for (final node in layout.nodes)
                                Positioned(
                                  left: node.position.dx,
                                  top: node.position.dy,
                                  child: _TrailMapCard(
                                    entry: node.entry,
                                    current: node.entry.id == currentId,
                                    onTap: () => Navigator.of(context).pop(node.entry.id),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
                child: Text('PINCH TO ZOOM · DRAG TO EXPLORE · EVERY BRANCH STAYS', style: HudPalette.telemetry.copyWith(color: HudPalette.aquaDim)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrailLayout {
  _TrailLayout({required this.nodes, required this.positions, required this.size});

  final List<_TrailMapNode> nodes;
  final Map<String, Offset> positions;
  final Size size;

  static _TrailLayout build(List<TrailEntry> roots, Map<String, TrailEntry> entries) {
    final nodes = <_TrailMapNode>[];
    final positions = <String, Offset>{};
    var leaf = 0;
    var maxDepth = 0;

    double place(TrailEntry entry, int depth) {
      maxDepth = depth > maxDepth ? depth : maxDepth;
      final children = [
        for (final id in entry.children) ?entries[id],
      ];
      final childY = [for (final child in children) place(child, depth + 1)];
      final y = childY.isEmpty
          ? 54.0 + (leaf++ * 112)
          : childY.reduce((a, b) => a + b) / childY.length;
      final position = Offset(28 + depth * 190, y - 45);
      positions[entry.id] = Offset(position.dx + 78, y);
      nodes.add(_TrailMapNode(entry: entry, position: position));
      return y;
    }

    for (final root in roots) {
      if (entries.containsKey(root.id)) place(root, 0);
    }
    final height = (leaf * 112 + 54).clamp(160, 16000).toDouble();
    final width = (28 + (maxDepth + 1) * 190 + 20).clamp(360, 16000).toDouble();
    return _TrailLayout(nodes: nodes, positions: positions, size: Size(width, height));
  }
}

class _TrailMapNode {
  const _TrailMapNode({required this.entry, required this.position});

  final TrailEntry entry;
  final Offset position;
}

class _TrailEdgesPainter extends CustomPainter {
  const _TrailEdgesPainter({required this.entries, required this.positions});

  final Map<String, TrailEntry> entries;
  final Map<String, Offset> positions;

  @override
  void paint(Canvas canvas, Size size) {
    for (final entry in entries.values) {
      final from = positions[entry.id];
      if (from == null) continue;
      for (final childId in entry.children) {
        final child = entries[childId];
        final to = positions[childId];
        if (child == null || to == null) continue;
        final bend = (from.dx + to.dx) / 2;
        final path = Path()
          ..moveTo(from.dx, from.dy)
          ..cubicTo(bend, from.dy, bend, to.dy, to.dx, to.dy);
        final paint = Paint()
          ..color = child.rosette.center.category.color.withValues(alpha: 0.42)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
        canvas.drawPath(path, paint);
        paint.maskFilter = null;
        paint.color = child.rosette.center.category.color.withValues(alpha: 0.3);
        paint.strokeWidth = 0.8;
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TrailEdgesPainter oldDelegate) => false;
}

class _TrailMapCard extends StatelessWidget {
  const _TrailMapCard({required this.entry, required this.current, required this.onTap});

  final TrailEntry entry;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hue = entry.rosette.center.category.color;
    final satellites = entry.rosette.occupied.map((neighbor) => neighbor.node.label).join(' · ');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 156,
        height: 90,
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 9),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: HudPalette.deepField.withValues(alpha: current ? 0.96 : 0.88),
          border: Border.all(color: hue.withValues(alpha: current ? 0.85 : 0.34), width: current ? 1.5 : 1),
          boxShadow: [BoxShadow(color: hue.withValues(alpha: current ? 0.2 : 0.07), blurRadius: current ? 20 : 10)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: hue, boxShadow: [BoxShadow(color: hue, blurRadius: 7)]),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    entry.rosette.center.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: HudPalette.nodeName.copyWith(fontSize: 14),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text('${entry.rosette.center.qid} · ${entry.rosette.occupied.length} satellites', style: HudPalette.relation.copyWith(color: hue)),
            const SizedBox(height: 5),
            Text(
              satellites.isEmpty ? 'No satellites saved' : satellites,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: HudPalette.relation.copyWith(fontSize: 9, color: HudPalette.ice.withValues(alpha: 0.65)),
            ),
          ],
        ),
      ),
    );
  }
}

class _MapLegend extends StatelessWidget {
  const _MapLegend();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(CupertinoIcons.circle_fill, size: 8, color: HudPalette.aqua),
      const SizedBox(width: 5),
      Text('SCREEN', style: HudPalette.telemetry.copyWith(color: HudPalette.aquaDim)),
    ],
  );
}

class _TrailBar extends StatelessWidget {
  const _TrailBar({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 46,
    child: Align(
      alignment: Alignment.centerLeft,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onClose,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.chevron_left, size: 16, color: HudPalette.aquaDim),
              SizedBox(width: 5),
              Text('GRAPH', style: HudPalette.telemetry),
            ],
          ),
        ),
      ),
    ),
  );
}

class _EmptyTrail extends StatelessWidget {
  const _EmptyTrail();

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      'YOUR KNOWLEDGE MAP WILL APPEAR HERE',
      textAlign: TextAlign.center,
      style: HudPalette.telemetry.copyWith(color: HudPalette.aquaDim),
    ),
  );
}
