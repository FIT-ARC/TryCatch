import 'dart:math' as math;

import '../../foundation/time/time_series.dart';

import 'package:serial/serial.dart'
    show TelemetryField, TelemetryFrame, Vehicle;

import '../../foundation/time/decimation.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../state/replay_controller.dart';
import '../../state/connector_provider.dart';
import '../../state/vehicle_frames_provider.dart';
import '../../state/telemetry_store.dart';
import '../../theme/app_colors.dart';
import '../components/tool_button.dart';
import './shared/camera_gestures.dart';
import './shared/map_tiles.dart';
import './shared/vehicle_data_tooltip.dart';
import './shared/tile_io.dart' show satelliteAttribution, streetAttribution;

/// Flight map: launch site, GPS track + live fix, dead-reckoning track + live
/// estimate. Tiles are fetched from Esri (internet required).
///
/// Performance notes (panning/zooming used to jank):
/// - The [FlutterMap] skeleton (tile layer + camera) lives in [_MapWidgetState],
///   which deliberately does NOT watch the telemetry store — telemetry ticks
///   (~12 Hz) therefore never rebuild the tile layer nor touch the camera.
///   Track/marker overlays are leaf [ConsumerWidget]s ([_TrackPolylines],
///   [_LiveMarkers]) that repaint on their own.
/// - Follow moves are driven by a [ref.listen] subscription (no rebuild) and
///   manual panning drops follow mode. Zoom keeps the followed vehicle centered.
/// - The 2D map stays north-up and anchors pinch zoom on the pointer/fingers;
///   see docs/architecture.md.
/// - The GPS track is stride-decimated ([gpsTrackPoints]) — a full 9000-frame
///   ring would otherwise force flutter_map to re-project 9000 points on
///   every pan/zoom frame.
/// - Tile layers render instantaneously (no per-tile fade-in animation).
class MapTile extends ConsumerStatefulWidget {
  const MapTile({super.key});

  @override
  ConsumerState<MapTile> createState() => _MapWidgetState();
}

class _MapWidgetState extends ConsumerState<MapTile> {
  final MapController _mapController = MapController();
  bool _follow = true;
  String? _followVehicleId;
  bool _satellite = true;
  bool _mapReady = false;
  LatLng? _followTarget;
  bool _followMoveScheduled = false;

  static final _streetTiles = buildStreetLayer();

  static final _satelliteTiles = buildSatelliteLayer();

  static const _scrollZoom = SnapScrollZoomOptions();

  // `disabled()` is not const, so these options stay `final`.
  static final _interactionOptions = InteractionOptions(
    // Ctrl+drag / Ctrl+click rotate regardless of `InteractiveFlag.rotate`.
    cursorKeyboardRotationOptions: CursorKeyboardRotationOptions.disabled(),
    flags: InteractiveFlag.none,
  );

  void _onMapReady() {
    _mapReady = true;
  }

  void _onCameraGesture(
    Offset previous,
    Offset current,
    double scale, {
    required bool isPinch,
  }) {
    if (!_mapReady) return;
    final camera = _mapController.camera;
    final zoom = camera.clampZoom(camera.zoom + math.log(scale) / math.ln2);
    if (_follow) {
      if (isPinch) {
        final target = _followTarget;
        if (target != null) {
          if (zoom != camera.zoom) _mapController.move(target, zoom);
          return;
        }
      } else {
        setState(() => _follow = false);
      }
    }
    final zoomCenter = camera.focusedZoomCenter(previous, zoom);
    final center = camera.unprojectAtZoom(
      camera.projectAtZoom(zoomCenter, zoom) + previous - current,
      zoom,
    );
    _mapController.move(center, zoom);
  }

  void _scheduleFollow(LatLng target) {
    _followTarget = target;
    if (_followMoveScheduled) return;
    _followMoveScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followMoveScheduled = false;
      // The user may have grabbed the map (clearing follow) between the
      // schedule and this frame — re-check before yanking the camera.
      final latest = _followTarget;
      if (!mounted || !_mapReady || !_follow || latest == null) return;
      try {
        // Read the current zoom in the callback so an intervening gesture
        // is not reverted.
        _mapController.move(latest, _mapController.camera.zoom);
      } catch (_) {
        // Map tore down / not ready yet — the next tick retries.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final site = ref.watch(effectiveLaunchSiteProvider);

    // Follow without rebuilding: telemetry ticks schedule a post-frame camera
    // move but never rebuild this widget, so the tile layer and the user's
    // pan/zoom gesture stay untouched at 10+ Hz.
    //
    // Never touch the controller during build: before the first FlutterMap
    // frame `move` throws ("widget rendered at least once"). The first
    // position is already covered by `initialCenter` below; follow updates
    // run post-frame once the map reports ready and swallow the not-ready
    // race — the next telemetry tick retries.
    final vehicles = ref.watch(activeConnectorProvider).mission.vehicles;
    final followVehicle = vehicles.firstWhere(
      (vehicle) =>
          vehicle.id == _followVehicleId &&
          vehicle.properties.contains(TelemetryField.gpsPosition),
      orElse: () => vehicles.firstWhere(
        (vehicle) => vehicle.properties.contains(TelemetryField.gpsPosition),
        orElse: () => vehicles.first,
      ),
    );
    final followFrame = followVehicle.id == vehicles.first.id
        ? telemetryStoreProvider.select((state) => state.latest)
        : vehicleFramesProvider(followVehicle.id)
              .select((frames) => frames.lastOrNull);
    ref.listen(followFrame, (_, next) {
      if (next == null) {
        _followTarget = null;
        return;
      }
      if (!_follow || !_mapReady || !next.gpsHasFix) return;
      _scheduleFollow(LatLng(next.latitude, next.longitude));
    });

    // Read the initial fix without subscribing the map skeleton to telemetry.
    final firstFix = ref.read(followFrame);
    final initialFix = (firstFix != null && firstFix.gpsHasFix)
        ? LatLng(firstFix.latitude, firstFix.longitude)
        : null;
    if (_follow) _followTarget ??= initialFix;
    final initialCenter =
        initialFix ??
        (site != null
            ? LatLng(site.latitude, site.longitude)
            : const LatLng(50.0755, 14.4378));

    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          children: [
            CameraGestureDetector(
              onUpdate: _onCameraGesture,
              wheelScale: (dy) =>
                  math.pow(2, -dy * _scrollZoom.zoomRate).toDouble(),
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: initialCenter,
                  initialZoom: 15,
                  minZoom: 3,
                  maxZoom: 19,
                  // Tile gaps (zoom steps, layer toggle, offline misses)
                  // paint nothing, so the background shows through: match it
                  // to the active layer or every gap flashes white.
                  backgroundColor: _satellite
                      ? satelliteMapBackground
                      : streetMapBackground,
                  interactionOptions: _interactionOptions,
                  onMapReady: _onMapReady,
                ),
                children: [
                  _satellite ? _satelliteTiles : _streetTiles,
                  const _TrackPolylines(),
                  // Static site marker: hoisted out of the telemetry-driven
                  // overlays so its Tooltip isn't rebuilt at telemetry rate.
                  if (site != null)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: LatLng(site.latitude, site.longitude),
                          width: 30,
                          height: 30,
                          child: Tooltip(
                            message: 'Launch site: ${site.name}',
                            child: Icon(
                              Icons.flag,
                              size: 22,
                              color: AppColors.pinkDeep,
                              shadows: const [
                                Shadow(
                                  color: AppColors.fixedWhite,
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  const _LiveMarkers(),
                ],
              ),
            ),
            // Controls: follow + satellite toggle.
            Positioned(
              right: 8,
              top: 8,
              child: Column(
                children: [
                  for (final vehicle in vehicles.where(
                    (v) => v.properties.contains(TelemetryField.gpsPosition),
                  ))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ToolFab(
                        icon: switch (vehicle.node.icon) {
                          'rocket' => Icons.rocket_launch_outlined,
                          'satellite' => Icons.satellite_alt_outlined,
                          _ => Icons.my_location,
                        },
                        tooltip: vehicles.length == 1
                            ? 'Follow rocket'
                            : 'Chase ${vehicle.node.name}',
                        active: _follow && followVehicle.id == vehicle.id,
                        onTap: () {
                          setState(() {
                            _follow =
                                !_follow || followVehicle.id != vehicle.id;
                            _followVehicleId = vehicle.id;
                          });
                          final frame = ref
                              .read(vehicleFramesProvider(vehicle.id))
                              .lastOrNull;
                          if (_follow && frame != null && frame.gpsHasFix) {
                            _scheduleFollow(
                              LatLng(frame.latitude, frame.longitude),
                            );
                          } else if (_follow) {
                            _followTarget = null;
                          }
                        },
                      ),
                    ),
                  ToolFab(
                    icon: _satellite ? Icons.map_outlined : Icons.satellite_alt,
                    tooltip: 'Toggle satellite',
                    active: _satellite,
                    onTap: () => setState(() => _satellite = !_satellite),
                  ),
                ],
              ),
            ),
            // Attribution.
            Positioned(
              right: 4,
              bottom: 2,
              child: Text(
                _satellite ? satelliteAttribution : streetAttribution,
                style: TextStyle(
                  fontSize: 9,
                  color: AppColors.fixedBlack.withValues(alpha: 0.45),
                ),
              ),
            ),
            if (constraints.maxHeight >= 170 && constraints.maxWidth >= 220)
              const _Legend(),
          ],
        );
      },
    );
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }
}

/// GPS + dead-reckoning track overlay. Rebuilds on telemetry data changes
/// only (see the version selector); the tile layer above is a sibling, so
/// track repaints never disturb loaded tiles or the camera gesture.
class _TrackPolylines extends ConsumerWidget {
  const _TrackPolylines();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Narrow version: packet/error/replay transitions that don't change the
    // visible track (e.g. CRC-error-only ticks) skip the rebuild — and with
    // it the polyline re-projection cost during pan/zoom.
    ref.watch(
      telemetryStoreProvider.select(
        (s) => (s.packetCount, s.deadReckoning, s.replaying),
      ),
    );
    final state = ref.read(telemetryStoreProvider);
    final replaying = state.replaying;
    final vehicles = ref.watch(activeConnectorProvider).mission.vehicles;
    final primaryColor = Color(vehicles.first.colorArgb);
    final gps = gpsTrackPoints(state);
    final tracks = [
      for (final vehicle in vehicles.skip(1))
        if (vehicle.properties.contains(TelemetryField.gpsPosition))
          _vehicleTrack(
            ref.watch(vehicleFramesProvider(vehicle.id)),
            Color(vehicle.colorArgb),
          ),
    ];
    return PolylineLayer(
      polylines: [
        // Dead reckoning: one dashed segment per GPS gap, each rooted
        // at the last known fix — never a single line from the pad.
        if (!replaying)
          for (final segment in deadReckoningSegments(state))
            if (segment.length > 1)
              Polyline(
                points: segment,
                strokeWidth: 2.5,
                color: AppColors.seriesDeadReckoning.withValues(alpha: 0.75),
                pattern: StrokePattern.dashed(segments: [6, 5]),
              ),
        // GPS track.
        if (gps.length > 1)
          Polyline(points: gps, strokeWidth: 3, color: primaryColor),
        for (final track in tracks)
          if (track.points.length > 1)
            Polyline(points: track.points, strokeWidth: 3, color: track.color),
      ],
    );
  }
}

/// Live position markers (GPS fix + dead reckoning estimate). Same rebuild
/// [_TrackPolylines].
class _LiveMarkers extends ConsumerWidget {
  const _LiveMarkers();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(
      telemetryStoreProvider.select(
        (s) => (s.packetCount, s.deadReckoning, s.replaying),
      ),
    );
    final state = ref.read(telemetryStoreProvider);
    final vehicles = ref.watch(activeConnectorProvider).mission.vehicles;
    final secondary = [
      for (final vehicle in vehicles.skip(1))
        if (vehicle.properties.contains(TelemetryField.gpsPosition))
          (
            vehicle: vehicle,
            latest: ref.watch(vehicleFramesProvider(vehicle.id)).lastOrNull,
          ),
    ];
    final latest = state.latest;
    final gpsPoint = (latest != null && latest.gpsHasFix)
        ? LatLng(latest.latitude, latest.longitude)
        : null;
    // Dead reckoning is a live-only gap filler — never shown during replay.
    final showEstimate =
        latest != null &&
        !state.replaying &&
        (!latest.gpsHasFix ||
            DateTime.now().millisecondsSinceEpoch - latest.receivedAtMs >
                TelemetryStore.deadReckoningStaleMs);
    final deadReckoning = showEstimate ? state.deadReckoning : null;
    final deadReckoningPoint = deadReckoning == null
        ? null
        : LatLng(deadReckoning.latitude, deadReckoning.longitude);
    if (gpsPoint == null && deadReckoningPoint == null && secondary.isEmpty) {
      return const MarkerLayer(markers: []);
    }
    return MarkerLayer(
      markers: [
        if (deadReckoningPoint != null)
          Marker(
            point: deadReckoningPoint,
            width: 16,
            height: 16,
            child: VehicleDataTooltip(
              vehicle: vehicles.first,
              fields: const {TelemetryField.gpsPosition},
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppColors.seriesDeadReckoning,
                    width: 2.5,
                  ),
                ),
              ),
            ),
          ),
        if (gpsPoint != null) _gpsMarker(gpsPoint, vehicles.first),
        for (final track in secondary)
          if (track.latest case final frame? when frame.gpsHasFix)
            _gpsMarker(LatLng(frame.latitude, frame.longitude), track.vehicle),
      ],
    );
  }
}

Marker _gpsMarker(LatLng point, Vehicle vehicle) => Marker(
  point: point,
  width: 16,
  height: 16,
  child: VehicleDataTooltip(
    vehicle: vehicle,
    fields: const {TelemetryField.gpsPosition},
    child: Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Color(vehicle.colorArgb),
        border: Border.all(color: AppColors.fixedWhite, width: 2),
        boxShadow: [
          BoxShadow(
            color: AppColors.fixedBlack.withValues(alpha: 0.3),
            blurRadius: 4,
          ),
        ],
      ),
    ),
  ),
);

({List<LatLng> points, Color color}) _vehicleTrack(
  TimeSeries<TelemetryFrame> frames,
  Color color,
) {
  final fixes = frames
      .where(
        (frame) => frame.gpsHasFix && frame.sampled(TelemetryField.gpsPosition),
      )
      .toList(growable: false);
  return (
    color: color,
    points: [
      for (final index in strideStableIndices(fixes.length, 400))
        LatLng(fixes[index].latitude, fixes[index].longitude),
    ],
  );
}

/// GPS track points for [state], stride-decimated to at most [maxPoints].
///
/// The ring holds up to 9000 frames; projecting all of them on every
/// pan/zoom frame is what made the map jank on long flights. Stride sampling
/// keeps the track shape (endpoints always included) while bounding the
/// per-frame projection cost. Two cheap O(n) passes, no per-frame churn for
/// skipped points (no [LatLng] allocation for them).
List<LatLng> gpsTrackPoints(TelemetryState state, {int maxPoints = 1500}) {
  final fixes = state.history
      .where((f) => f.gpsHasFix && f.sampled(TelemetryField.gpsPosition))
      .toList(growable: false);
  return [
    for (final frame in decimate<TelemetryFrame>(
      ListTimeSeries<TelemetryFrame>((f) => f.receivedAtMs, fixes),
      (f) => f.receivedAtMs,
      const [],
      maxPoints: maxPoints,
      mode: Decimation.strideStable,
    ))
      LatLng(frame.latitude, frame.longitude),
  ];
}

/// Dead reckoning track split into one segment per GPS gap. Points within a
/// gap arrive at 1 Hz, so a >3 s jump starts a new gap; each segment is
/// rooted at the last known GPS fix so the dashed line grows out of where
/// the fix was lost instead of trailing back to the pad (or bridging two
/// unrelated gaps with a straight line).
///
/// Single O(history + dead reckoning) pass: both buffers are chronological,
/// so one forward walk tracks the newest fix at or before each dead
/// reckoning point. (The previous implementation re-scanned the whole
/// history newest-first per segment — quadratic on gap-heavy flights, on
/// every telemetry tick.)
List<List<LatLng>> deadReckoningSegments(TelemetryState state) {
  final history = state.history;
  final deadReckoning = state.deadReckoningHistory;
  final segments = <List<LatLng>>[];
  if (deadReckoning.isEmpty) return segments;

  var h = 0;
  final hLen = history.length;
  LatLng? lastFix;
  List<LatLng>? current;
  var prevMs = -1;

  for (var i = 0; i < deadReckoning.length; i++) {
    final p = deadReckoning.oldest(i);
    while (h < hLen) {
      final f = history.oldest(h);
      if (f.receivedAtMs > p.atMs) break;
      if (f.gpsHasFix) lastFix = LatLng(f.latitude, f.longitude);
      h++;
    }
    if (prevMs >= 0 && p.atMs - prevMs > 3000) {
      if (current != null) segments.add(current);
      current = null;
    }
    // Anchor at segment start; a fix arriving mid-gap can't move it because
    // the segment is already open.
    final anchor = lastFix;
    current ??= anchor == null ? <LatLng>[] : <LatLng>[anchor];
    current.add(LatLng(p.latitude, p.longitude));
    prevMs = p.atMs;
  }
  if (current != null) segments.add(current);
  return [
    for (final s in segments)
      if (s.length > 1) s,
  ];
}

/// Track-key overlay. Only depends on the replay flag (which flips rarely),
// so it subscribes to that alone and never repaints on telemetry ticks.
class _Legend extends ConsumerWidget {
  const _Legend();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final replaying = ref.watch(
      telemetryStoreProvider.select((s) => s.replaying),
    );
    final vehicles = ref.watch(activeConnectorProvider).mission.vehicles;
    return Positioned(
      left: 8,
      bottom: 8,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.card.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(AppDimens.radiusSmall),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final vehicle in vehicles)
              if (vehicle.properties.contains(TelemetryField.gpsPosition))
                _LegendRow(
                  color: Color(vehicle.colorArgb),
                  label: vehicles.length == 1 ? 'GPS' : vehicle.node.name,
                  solid: true,
                ),
            if (!replaying) ...[
              const SizedBox(height: 3),
              _LegendRow(
                color: AppColors.seriesDeadReckoning,
                label: 'Dead reckoning',
                solid: false,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LegendRow extends StatelessWidget {
  final Color color;
  final String label;
  final bool solid;

  const _LegendRow({
    required this.color,
    required this.label,
    required this.solid,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 3,
          decoration: BoxDecoration(
            color: solid ? color : null,
            border: solid
                ? null
                : Border(
                    top: BorderSide(
                      color: color,
                      width: 2,
                      strokeAlign: BorderSide.strokeAlignInside,
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label.toUpperCase(),
          style: AppText.microLabel.copyWith(
            fontSize: 8.5,
            letterSpacing: 1,
            color: AppColors.mutedForeground,
          ),
        ),
      ],
    );
  }
}
