import 'dart:math' as math;
import 'dart:ui';

import 'package:serial/serial.dart' show Mission;

import 'mission_health.dart';

/// Charts occupy the gaps between node columns. Long links use separate
/// lanes so adjacent links can stay on the main route through the network.
({Size size, Map<String, Offset> positions, Map<HealthEdge, Rect> charts})
layoutChartEdges(
  Iterable<String> nodes,
  Iterable<HealthEdge> edges,
  Size viewport,
) {
  final ranks = <String, int>{};
  final remaining = nodes.toSet()..remove(Mission.receiverId);
  var rank = 0;
  while (remaining.isNotEmpty) {
    final ready = remaining
        .where(
          (node) => !edges.any(
            (edge) => edge.to == node && remaining.contains(edge.from),
          ),
        )
        .toList();
    // A feedback cycle still needs distinct columns to leave room for its charts.
    if (ready.isEmpty) ready.add(remaining.first);
    for (final node in ready) {
      ranks[node] = rank;
    }
    remaining.removeAll(ready);
    rank++;
  }
  ranks[Mission.receiverId] = rank;

  final spans = [
    for (final edge in edges)
      (
        edge: edge,
        left: math.min(ranks[edge.from]!, ranks[edge.to]!),
        right: math.max(ranks[edge.from]!, ranks[edge.to]!),
      ),
  ]..sort((a, b) => (a.right - a.left).compareTo(b.right - b.left));
  final lanes = <int, List<(int, int)>>{};
  final placements = <HealthEdge, (int, int)>{};
  for (final span in spans) {
    final (left, right) = span.left == span.right
        ? (math.min(span.left, rank - 1), math.min(span.right, rank - 1) + 1)
        : (span.left, span.right);
    var index = 0;
    while (true) {
      final lane = index.isEven ? -(index ~/ 2) : (index + 1) ~/ 2;
      final intervals = lanes.putIfAbsent(lane, () => []);
      if (!intervals.any((other) => left < other.$2 && other.$1 < right)) {
        intervals.add((left, right));
        placements[span.edge] = ((left + right - 1) ~/ 2, lane);
        break;
      }
      index++;
    }
  }

  const margin = 54.0;
  const chartHeight = 156.0;
  const laneHeight = 180.0;
  final width = math.max(viewport.width, margin * 2 + rank * 330);
  final columnWidth = (width - margin * 2) / rank;
  final chartWidth = math.min(366.0, columnWidth - 80);
  final minLane = lanes.keys.reduce(math.min);
  final maxLane = lanes.keys.reduce(math.max);
  final height = math.max(
    viewport.height,
    (maxLane - minLane) * laneHeight + chartHeight + 64,
  );
  final originY = (height - (maxLane + minLane) * laneHeight) / 2;

  final columns = <int, List<String>>{};
  for (final entry in ranks.entries) {
    columns.putIfAbsent(entry.value, () => []).add(entry.key);
  }
  return (
    size: Size(width, height),
    positions: {
      for (final column in columns.entries)
        for (final (index, node) in column.value.indexed)
          node: Offset(
            margin + column.key * columnWidth,
            originY + (index - (column.value.length - 1) / 2) * 78,
          ),
    },
    charts: {
      for (final entry in placements.entries)
        entry.key: Rect.fromCenter(
          center: Offset(
            margin + (entry.value.$1 + 0.5) * columnWidth,
            originY + entry.value.$2 * laneHeight,
          ),
          width: chartWidth,
          height: chartHeight,
        ),
    },
  );
}

List<Offset> routeChartSegment(Offset from, Offset to, List<Rect> obstacles) {
  // Route along the clear corridors between chart and node rectangles.
  final xs = {
    from.dx,
    to.dx,
    for (final box in obstacles) ...[box.left, box.right],
  }.toList()..sort();
  final ys = {
    from.dy,
    to.dy,
    for (final box in obstacles) ...[box.top, box.bottom],
  }.toList()..sort();
  final grid = [
    for (final y in ys)
      for (final x in xs) Offset(x, y),
  ];
  bool inside(Offset p, Rect r) =>
      p.dx > r.left && p.dx < r.right && p.dy > r.top && p.dy < r.bottom;
  final start = grid.indexOf(from);
  final end = grid.indexOf(to);
  final previous = <int, int>{};
  final distances = <int, double>{start: 0};
  final pending = <int>{start};
  while (pending.isNotEmpty) {
    final index = pending.reduce(
      (a, b) => distances[a]! <= distances[b]! ? a : b,
    );
    pending.remove(index);
    if (index == end) {
      final path = [to];
      var cursor = end;
      while (cursor != start) {
        cursor = previous[cursor]!;
        path.add(grid[cursor]);
      }
      return path.reversed.toList();
    }
    final point = grid[index];
    for (final next in [
      if (index % xs.length > 0) index - 1,
      if (index % xs.length < xs.length - 1) index + 1,
      if (index >= xs.length) index - xs.length,
      if (index + xs.length < grid.length) index + xs.length,
    ]) {
      final target = grid[next];
      final middle = Offset.lerp(point, target, 0.5)!;
      if (obstacles.any((r) => inside(target, r) || inside(middle, r))) {
        continue;
      }
      final last = previous[index];
      final bend =
          last != null &&
          (grid[last].dx == point.dx) != (point.dx == target.dx);
      final distance =
          distances[index]! + (point - target).distance + (bend ? 8 : 0);
      if (distance >= (distances[next] ?? double.infinity)) continue;
      distances[next] = distance;
      previous[next] = index;
      pending.add(next);
    }
  }
  return [from, to];
}
