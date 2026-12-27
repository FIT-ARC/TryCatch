import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ClipOp;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:serial/serial.dart';

import '../../core/mission_health.dart';
import '../../core/signal_topology.dart';
import '../../foundation/time/time_series.dart';
import '../../state/connector_provider.dart';
import '../../state/mission_store.dart';
import '../../state/replay_controller.dart';
import '../../theme/app_colors.dart';
import '../components/connector_gate.dart';
import '../components/app_card.dart';
import '../tiles/channel_health_tile.dart';

class MonitorScreen extends ConsumerStatefulWidget {
  const MonitorScreen({super.key});

  @override
  ConsumerState<MonitorScreen> createState() => _MonitorScreenState();
}

class _MonitorScreenState extends ConsumerState<MonitorScreen> {
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mission = ref.watch(activeConnectorProvider).mission;
    final replay = ref.watch(replayProvider);
    final TimeSeries<MissionPacket> packets;
    final int nowMs;
    if (replay.isActive) {
      packets = ListTimeSeries((packet) => packet.receivedAtMs, replay.packets);
      nowMs = replay.timelineStartMs + replay.positionMs;
    } else {
      ref.watch(missionStoreProvider);
      packets = ref.read(missionStoreProvider.notifier).receptions;
      nowMs = DateTime.now().millisecondsSinceEpoch;
    }
    final health = MissionHealth(packets, mission, nowMs);

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              children: [
                Expanded(
                  flex: 3,
                  child: AppCard(
                    title: 'Network visualization',
                    fillChild: true,
                    child: NetworkTopology(
                      mission: mission,
                      health: health,
                      nowMs: nowMs,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Expanded(
                  child: AppCard(
                    title: 'Channel health',
                    fillChild: true,
                    child: ChannelHealthTile(showDisconnected: true),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: AppCard(
              title: 'Data staleness',
              fillChild: true,
              child: _VehicleTables(
                mission: mission,
                health: health,
                nowMs: nowMs,
                replaying: replay.isActive,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

double _activityStrength(int nowMs, int? lastSeenMs) =>
    lastSeenMs == null ? 0 : (1 - (nowMs - lastSeenMs) / 2000).clamp(0.0, 1.0);

class NetworkTopology extends StatefulWidget {
  final Mission mission;
  final MissionHealth health;
  final int nowMs;

  final Map<HealthEdge, Widget> edgeCharts;

  const NetworkTopology({
    super.key,
    this.edgeCharts = const {},
    required this.mission,
    required this.health,
    required this.nowMs,
  });

  @override
  State<NetworkTopology> createState() => _NetworkTopologyState();
}

class _NetworkTopologyState extends State<NetworkTopology> {
  _TopologyLinks? _chartPainter;
  Size? _chartViewport;
  final _edgeActivity = ValueNotifier<Map<HealthEdge, EdgeHealth>>({});

  @override
  void didUpdateWidget(NetworkTopology oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mission != widget.mission ||
        oldWidget.edgeCharts != widget.edgeCharts) {
      _chartPainter = null;
    }
  }

  @override
  void dispose() {
    _edgeActivity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final NetworkTopology(:mission, :health, :edgeCharts, :nowMs) = widget;
    final nodes = {for (final node in mission.nodes) node.id: node};
    for (final id in {
      for (final edge in {...health.edges.keys, ...edgeCharts.keys}) ...[
        edge.from,
        edge.to,
      ],
    }) {
      nodes.putIfAbsent(
        id,
        () => (
          id: id,
          name: id,
          icon: 'antenna',
          sources: {
            for (final edge in {...health.edges.keys, ...edgeCharts.keys})
              if (edge.to == id) edge.from,
          },
        ),
      );
    }
    final paths = <HealthEdge>{
      if (edgeCharts.isEmpty) ...[
        for (final node in nodes.values)
          for (final source in node.sources) (from: source, to: node.id),
        ...health.edges.keys,
      ],
      ...edgeCharts.keys,
    };
    final columns = <List<String>>[
      [for (final vehicle in mission.vehicles) vehicle.id],
    ];
    final known = columns.first.toSet();
    final pending = {
      for (final id in nodes.keys)
        if (!known.contains(id) && id != Mission.receiverId) id,
    };
    while (pending.isNotEmpty) {
      final column = [
        for (final id in pending)
          if (nodes[id]!.sources.every(known.contains)) id,
      ];
      if (column.isEmpty) {
        columns.add(pending.toList());
        break;
      }
      columns.add(column);
      pending.removeAll(column);
      known.addAll(column);
    }
    columns.add([Mission.receiverId]);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        final _TopologyLinks links;
        if (edgeCharts.isEmpty) {
          links = _TopologyLinks(
            {
              for (final (x, column) in columns.indexed)
                for (final (y, node) in column.indexed)
                  node: Offset(
                    viewport.width * (0.12 + 0.76 * x / (columns.length - 1)),
                    viewport.height * (y + 1) / (column.length + 1),
                  ),
            },
            paths,
            health.edges,
            viewport,
            false,
          );
        } else {
          if (_chartPainter == null || _chartViewport != viewport) {
            final layout = layoutChartEdges(
              nodes.keys,
              edgeCharts.keys,
              viewport,
            );
            _chartPainter = _TopologyLinks(
              layout.positions,
              paths,
              const {},
              layout.size,
              true,
              activity: _edgeActivity,
            )..chartRects = layout.charts;
            _chartViewport = viewport;
          }
          links = _chartPainter!;
          final previous = _edgeActivity.value;
          if (links.paths.any(
            (edge) =>
                (previous[edge]?.packets ?? 0).clamp(0, 4) !=
                (health.edges[edge]?.packets ?? 0).clamp(0, 4),
          )) {
            _edgeActivity.value = health.edges;
          }
        }
        final graph = Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(child: CustomPaint(painter: links)),
            ),
            for (final entry in links.positions.entries)
              _positionNode(
                entry.value,
                nodes[entry.key]!,
                links,
                _activityStrength(nowMs, health.nodeActivity[entry.key]),
              ),
            for (final entry in links.chartRects.entries)
              Positioned.fromRect(
                key: ValueKey(entry.key),
                rect: entry.value,
                child: RepaintBoundary(child: edgeCharts[entry.key]!),
              ),
          ],
        );
        Widget surface = SizedBox.fromSize(size: links.size, child: graph);
        if (links.size.width > viewport.width) {
          surface = SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: surface,
          );
        }
        if (links.size.height > viewport.height) {
          surface = ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: SingleChildScrollView(child: surface),
          );
        }
        return surface;
      },
    );
  }

  Widget _positionNode(
    Offset center,
    NetworkNode node,
    _TopologyLinks links,
    double strength,
  ) {
    final above = links.captionAbove(node, center);
    return Positioned(
      left: center.dx - 48,
      top: center.dy - (above ? 36 : 16),
      width: 96,
      child: _NodeBadge(node: node, strength: strength, captionAbove: above),
    );
  }
}

class _NodeBadge extends StatelessWidget {
  final NetworkNode node;
  final double strength;

  final bool captionAbove;

  const _NodeBadge({
    required this.node,
    required this.strength,
    required this.captionAbove,
  });

  static String nameOf(NetworkNode node) =>
      node.id == Mission.receiverId ? 'Ground Station' : node.name;

  @override
  Widget build(BuildContext context) {
    final color = Color.lerp(
      AppColors.mutedForeground,
      AppColors.success,
      strength,
    )!;
    final icon = switch (node.icon) {
      'rocket' => Icons.rocket_launch_outlined,
      'satellite' => Icons.satellite_alt_outlined,
      _ => Icons.settings_input_antenna,
    };
    final name = nameOf(node);
    final caption = SizedBox(
      height: 20,
      child: Center(
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.microLabel,
          textAlign: TextAlign.center,
        ),
      ),
    );
    return Tooltip(
      message: name,
      child: Column(
        children: [
          if (captionAbove) caption,
          TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: color),
            duration: const Duration(milliseconds: 180),
            builder: (context, animatedColor, _) => Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: AppColors.card,
                shape: BoxShape.circle,
                border: Border.all(color: animatedColor!, width: 1.5),
              ),
              child: Icon(icon, size: 18, color: animatedColor),
            ),
          ),
          if (!captionAbove) caption,
        ],
      ),
    );
  }
}

class _TopologyLinks extends CustomPainter {
  final Map<String, Offset> positions;
  final Set<HealthEdge> paths;
  final Map<HealthEdge, EdgeHealth> stats;

  final Size size;

  final bool showCharts;
  final ValueNotifier<Map<HealthEdge, EdgeHealth>>? activity;
  Map<HealthEdge, Rect> chartRects = const {};

  _TopologyLinks(
    this.positions,
    this.paths,
    this.stats,
    this.size,
    this.showCharts, {
    this.activity,
  }) : super(repaint: activity);

  late final _nodeBounds = {
    for (final entry in positions.entries)
      entry.key: Rect.fromCenter(
        center: entry.value + const Offset(0, 7),
        width: 96,
        height: 48,
      ),
  };

  late final _routes = _buildRoutes();

  List<
    ({
      HealthEdge edge,
      List<Offset> points,
      List<Rect> obstacles,
      Offset arrowTip,
      Offset arrowDirection,
    })
  >
  _buildRoutes() {
    final routes =
        <
          ({
            HealthEdge edge,
            List<Offset> points,
            List<Rect> obstacles,
            Offset arrowTip,
            Offset arrowDirection,
          })
        >[];
    final bounds = (Offset.zero & size).deflate(3);
    final segments = <(Offset, Offset)>[];
    final incoming = <String, List<HealthEdge>>{};
    for (final edge in paths) {
      if (positions.containsKey(edge.from)) {
        incoming.putIfAbsent(edge.to, () => []).add(edge);
      }
    }
    for (final edges in incoming.values) {
      edges.sort(
        (a, b) => positions[a.from]!.dy.compareTo(positions[b.from]!.dy),
      );
    }
    for (final edge in paths) {
      final from = positions[edge.from];
      final to = positions[edge.to];
      if (from == null || to == null || (to - from).distance < 34) continue;
      final axis = to - from;
      final axisDirection = axis / axis.distance;
      final normal = Offset(-axisDirection.dy, axisDirection.dx);
      final reciprocal = paths.contains((from: edge.to, to: edge.from));
      final lane = reciprocal ? normal * 6 : Offset.zero;
      final obstacles = [
        for (final entry in _nodeBounds.entries)
          if (entry.key != edge.from && entry.key != edge.to)
            entry.value.inflate(8),
      ];
      final route = _routeEdge(
        from + lane,
        to + lane,
        normal,
        obstacles,
        bounds,
        segments,
      );
      final firstLeg = route[1] - route.first;
      final lastLeg = route.last - route[route.length - 2];
      route[0] += firstLeg / firstLeg.distance * 17;
      final direction = lastLeg / lastLeg.distance;
      final approaches = incoming[edge.to]!;
      final averageSource =
          approaches.fold(
            Offset.zero,
            (sum, approach) => sum + positions[approach.from]!,
          ) /
          approaches.length.toDouble();
      final separation = approaches.length == 1
          ? 0.0
          : (approaches.indexOf(edge) / (approaches.length - 1) - 0.5) *
                math.pi *
                0.85;
      final commonDirection = averageSource - to;
      final angle = approaches.length == 1 || commonDirection.distance < 1
          ? (-direction).direction
          : commonDirection.direction - separation;
      final portDirection = Offset.fromDirection(angle);
      final end = to + portDirection * 16;
      if (approaches.length > 1) {
        final approach = to + portDirection * 37;
        final previous = route[route.length - 2];
        final incomingDirection = (approach - previous).direction;
        final deviation = math
            .atan2(
              math.sin(incomingDirection - (-portDirection).direction),
              math.cos(incomingDirection - (-portDirection).direction),
            )
            .abs();
        if (deviation > 0.22) route.insert(route.length - 1, approach);
      }
      final arrowDirection =
          (end - route[route.length - 2]) /
          (end - route[route.length - 2]).distance;
      route[route.length - 1] = end - arrowDirection * 8;
      routes.add((
        edge: edge,
        points: route,
        obstacles: obstacles,
        arrowTip: end,
        arrowDirection: arrowDirection,
      ));
      for (var i = 1; i < route.length; i++) {
        segments.add((route[i - 1], route[i]));
      }
    }
    return routes;
  }

  bool captionAbove(NetworkNode node, Offset center) {
    final caption = TextPainter(
      text: TextSpan(text: _NodeBadge.nameOf(node), style: AppText.microLabel),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 96);
    Rect box(double dy) => Rect.fromCenter(
      center: center + Offset(0, dy),
      width: caption.width,
      height: caption.height,
    );
    final below = box(26);
    final above = box(-26);
    caption.dispose();

    bool crosses(Rect label) {
      for (final route in _routes) {
        if (route.obstacles.any(
          (rect) =>
              rect.contains(label.topLeft) && rect.contains(label.bottomRight),
        )) {
          continue;
        }
        final points = route.points;
        for (var i = 1; i < points.length; i++) {
          if (_intersects(label.inflate(1), points[i - 1], points[i])) {
            return true;
          }
        }
        if (_intersects(label.inflate(4), points.last, route.arrowTip)) {
          return true;
        }
      }
      return false;
    }

    return crosses(below) && !crosses(above);
  }

  static bool _intersects(Rect rect, Offset a, Offset b) {
    if (rect.contains(a) || rect.contains(b)) return true;
    final delta = b - a;
    bool crossesSide(
      double side,
      double start,
      double span,
      double otherStart,
      double otherSpan,
      double min,
      double max,
    ) {
      if (span == 0) return false;
      final t = (side - start) / span;
      final other = otherStart + t * otherSpan;
      return t >= 0 && t <= 1 && other >= min && other <= max;
    }

    return [rect.left, rect.right].any(
          (x) => crossesSide(
            x,
            a.dx,
            delta.dx,
            a.dy,
            delta.dy,
            rect.top,
            rect.bottom,
          ),
        ) ||
        [rect.top, rect.bottom].any(
          (y) => crossesSide(
            y,
            a.dy,
            delta.dy,
            a.dx,
            delta.dx,
            rect.left,
            rect.right,
          ),
        );
  }

  late final _chartRoutes = {
    for (final entry in chartRects.entries)
      entry.key: _routeChartLink(entry.key, entry.value),
  };

  ({List<Rect> obstacles, List<Offset> incoming, List<Offset> outgoing})
  _routeChartLink(HealthEdge edge, Rect chart) {
    final from = positions[edge.from]!;
    final to = positions[edge.to]!;
    final obstacles = [
      for (final entry in _nodeBounds.entries)
        if (entry.key != edge.from && entry.key != edge.to) entry.value,
      for (final entry in chartRects.entries)
        if (entry.key != edge) entry.value.inflate(4),
      chart.deflate(1),
    ];
    final forward = from.dx <= to.dx;
    final entry = Offset(forward ? chart.left : chart.right, chart.center.dy);
    final exit = Offset(forward ? chart.right : chart.left, chart.center.dy);
    return (
      obstacles: obstacles,
      incoming: routeChartSegment(from, entry, obstacles),
      outgoing: routeChartSegment(exit, to, obstacles),
    );
  }

  void _paintChartLink(Canvas canvas, HealthEdge edge, Paint paint) {
    final (:obstacles, :incoming, :outgoing) = _chartRoutes[edge]!;
    void draw(List<Offset> points, {double trim = 0}) {
      while (points.length > 2) {
        final length = (points.last - points[points.length - 2]).distance;
        if (length >= trim) break;
        trim -= length;
        points.removeLast();
      }
      if (points.length < 2) return;
      final direction = points.last - points[points.length - 2];
      if (direction.distance == 0) return;
      final unit = direction / direction.distance;
      final tip = points.last - unit * trim.clamp(0.0, direction.distance);
      for (var i = 1; i < points.length - 1; i++) {
        canvas.drawLine(points[i - 1], points[i], paint);
      }
      canvas.drawLine(points[points.length - 2], tip, paint);
      final normal = Offset(-unit.dy, unit.dx);
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(
            tip.dx - unit.dx * 8 + normal.dx * 4,
            tip.dy - unit.dy * 8 + normal.dy * 4,
          )
          ..lineTo(
            tip.dx - unit.dx * 8 - normal.dx * 4,
            tip.dy - unit.dy * 8 - normal.dy * 4,
          )
          ..close(),
        paint,
      );
    }

    canvas.save();
    for (final obstacle in obstacles) {
      canvas.clipRect(obstacle, clipOp: ClipOp.difference);
    }
    draw(incoming);
    draw([...outgoing], trim: 16);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final occupied = [..._nodeBounds.values];
    final labels = <({Rect box, TextPainter text})>[];
    final bounds = (Offset.zero & size).deflate(3);
    for (final link in _routes) {
      final route = link.points;
      final end = link.arrowTip;
      final arrowDirection = link.arrowDirection;
      final arrowNormal = Offset(-arrowDirection.dy, arrowDirection.dx);
      final metrics = (activity?.value ?? stats)[link.edge];
      final rate = metrics?.packetsPerSecond ?? 0;
      final signal = metrics?.rssi;
      final intensity = (rate / 2).clamp(0.0, 1.0);
      final color = Color.lerp(
        AppColors.mutedForeground.withValues(alpha: 0.44),
        AppColors.success,
        intensity,
      )!;
      final paint = Paint()
        ..color = color
        ..strokeWidth = 1.4;
      if (chartRects.containsKey(link.edge)) {
        _paintChartLink(canvas, link.edge, paint);
        continue;
      }
      canvas.save();
      for (final obstacle in link.obstacles) {
        canvas.clipRect(obstacle, clipOp: ClipOp.difference);
      }
      for (var i = 1; i < route.length; i++) {
        canvas.drawLine(route[i - 1], route[i], paint);
      }
      final arrow = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(
          end.dx - arrowDirection.dx * 8 + arrowNormal.dx * 4,
          end.dy - arrowDirection.dy * 8 + arrowNormal.dy * 4,
        )
        ..lineTo(
          end.dx - arrowDirection.dx * 8 - arrowNormal.dx * 4,
          end.dy - arrowDirection.dy * 8 - arrowNormal.dy * 4,
        )
        ..close();
      canvas.drawPath(arrow, paint);
      canvas.restore();

      if (showCharts) continue;
      final label = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text:
              '${rate.toStringAsFixed(1)} pkt/s · ${signal == null ? '?' : '${signal.round()} dBm'}',
          style: AppText.mono.copyWith(
            fontSize: 9,
            color: AppColors.foreground,
          ),
        ),
      )..layout();
      final candidates = [
        for (final i in [
          route.length ~/ 2,
          if (route.length > 2) ...[1, route.length - 1],
        ])
          for (final fraction in [0.5, 0.38, 0.62, 0.26, 0.74])
            Rect.fromCenter(
              center: Offset.lerp(route[i - 1], route[i], fraction)!,
              width: label.width + 8,
              height: label.height + 4,
            ),
      ];
      final placement = candidates
          .where(
            (candidate) =>
                bounds.contains(candidate.topLeft) &&
                bounds.contains(candidate.bottomRight) &&
                !occupied.any(candidate.overlaps),
          )
          .firstOrNull;
      if (placement != null) {
        occupied.add(placement);
        labels.add((box: placement, text: label));
      } else {
        label.dispose();
      }
    }
    for (final label in labels) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(label.box, const Radius.circular(3)),
        Paint()..color = AppColors.card.withValues(alpha: 1),
      );
      label.text.paint(
        canvas,
        label.box.center - Offset(label.text.width / 2, label.text.height / 2),
      );
      label.text.dispose();
    }
  }

  List<Offset> _routeEdge(
    Offset from,
    Offset to,
    Offset normal,
    List<Rect> obstacles,
    Rect bounds,
    List<(Offset, Offset)> segments,
  ) {
    bool clear(Offset a, Offset b) {
      final steps = ((b - a).distance / 3).ceil();
      for (var i = 0; i <= steps; i++) {
        final point = Offset.lerp(a, b, i / steps)!;
        if (obstacles.any((obstacle) => obstacle.contains(point))) return false;
      }
      return true;
    }

    bool overlaps(Offset a, Offset b) {
      final axis = b - a;
      if (axis.distance < 1) return false;
      final unit = axis / axis.distance;
      double across(Offset point) =>
          ((point.dx - a.dx) * unit.dy - (point.dy - a.dy) * unit.dx).abs();
      double along(Offset point) =>
          (point.dx - a.dx) * unit.dx + (point.dy - a.dy) * unit.dy;
      return segments.any((segment) {
        if (across(segment.$1) > 7 || across(segment.$2) > 7) return false;
        final x = along(segment.$1);
        final y = along(segment.$2);
        final start = x < y ? x : y;
        final end = x > y ? x : y;
        return start < axis.distance - 12 && end > 12;
      });
    }

    if (clear(from, to) && !overlaps(from, to)) return [from, to];
    for (final distance in [36.0, 52.0, 72.0, 100.0, 140.0, 200.0]) {
      for (final offset in [normal * -distance, normal * distance]) {
        final first = Offset.lerp(from, to, 0.18)! + offset;
        final second = Offset.lerp(from, to, 0.82)! + offset;
        if (bounds.contains(first) &&
            bounds.contains(second) &&
            clear(from, first) &&
            clear(first, second) &&
            !overlaps(first, second) &&
            clear(second, to)) {
          return [from, first, second, to];
        }
      }
    }
    return [from, to];
  }

  @override
  bool shouldRepaint(covariant _TopologyLinks oldDelegate) => true;
}

class _VehicleTables extends StatelessWidget {
  final Mission mission;
  final MissionHealth health;
  final int nowMs;
  final bool replaying;

  const _VehicleTables({
    required this.mission,
    required this.health,
    required this.nowMs,
    required this.replaying,
  });

  @override
  Widget build(BuildContext context) {
    final labels = <Object, String>{
      for (final field in TelemetryField.values)
        field: telemetryFieldLabel(field),
      for (final vehicle in mission.vehicles)
        for (final property in vehicle.customProperties)
          property.id: property.name,
    };
    return ListView(
      children: [
        for (final vehicle in mission.vehicles) ...[
          Text(vehicle.node.name, style: AppText.microLabel),
          const SizedBox(height: 4),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisExtent: 26,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: labels.length,
            itemBuilder: (context, index) {
              final property = labels.entries.elementAt(index);
              return _cell(vehicle, property.key, property.value);
            },
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _cell(Vehicle vehicle, Object property, String label) {
    final supported = property is TelemetryField
        ? vehicle.properties.contains(property)
        : vehicle.customProperties.any((candidate) => candidate.id == property);
    final id = (vehicleId: vehicle.id, property: property);
    final timestamp = health.updatedAt[id];
    final age = timestamp == null ? null : nowMs - timestamp;
    final current = age != null && age >= 0 && age <= currentDataAgeMs;
    final color = !supported
        ? AppColors.mutedForeground
        : current
        ? AppColors.success
        : age == null
        ? AppColors.warning
        : Color.lerp(
            AppColors.warning,
            AppColors.destructive,
            ((age - currentDataAgeMs) / 28000).clamp(0.0, 1.0),
          )!;
    return Tooltip(
      message: !supported
          ? 'Unavailable'
          : replaying && age != null && !current
          ? 'Stale'
          : dataStalenessLabel(age),
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: color),
        duration: const Duration(milliseconds: 180),
        builder: (context, animatedColor, _) => Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: animatedColor!.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: animatedColor.withValues(alpha: 0.35)),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.microLabel.copyWith(color: animatedColor),
          ),
        ),
      ),
    );
  }
}
