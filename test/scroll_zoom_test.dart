import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dead_reckoning/dead_reckoning.dart' show DeadReckoningPosition;
import 'package:serial/serial.dart' show FrameFlags, TelemetryFrame;
import 'package:trycatch/core/ring_buffer.dart';
import 'package:trycatch/state/replay_controller.dart';
import 'package:trycatch/state/telemetry_store.dart';
import 'package:trycatch/ui/tiles/map_tile.dart';
import 'package:trycatch/ui/tiles/rocket_3d_tile.dart' show zoomAfterWheel;
import 'package:trycatch/ui/tiles/shared/flight_3d_common.dart';
import 'package:trycatch/ui/tiles/shared/flight_3d_shell.dart';
import 'package:trycatch/ui/tiles/shared/trackpad_zoom.dart'
    show scrollZoomFactor;

class _EmptyStore extends TelemetryStore {
  @override
  TelemetryState build() => TelemetryState(
    history: RingBuffer<TelemetryFrame>(10),
    deadReckoningHistory: RingBuffer<DeadReckoningPosition>(10),
  );
}

/// Store with a live GPS fix that tests can advance, so follow-mode moves
/// fire through the same telemetry listener as the real app.
class _FollowStore extends TelemetryStore {
  final _history = RingBuffer<TelemetryFrame>(10);
  final _deadReckoning = RingBuffer<DeadReckoningPosition>(10);
  TelemetryFrame? _latest;
  int _revision = 0;

  @override
  TelemetryState build() {
    _push(50.0755, 14.4378);
    return _snapshot();
  }

  void _push(double latitude, double longitude) {
    final frame = TelemetryFrame(
      sequence: _revision + 1,
      receivedAtMs: (_revision + 1) * 1000,
      flags: FrameFlags.gpsFix,
      latitude: latitude,
      longitude: longitude,
    );
    _latest = frame;
    _history.push(frame);
  }

  TelemetryState _snapshot() => TelemetryState(
    history: _history,
    deadReckoningHistory: _deadReckoning,
    latest: _latest,
    revision: _revision,
  );

  void setFix(double latitude, double longitude) {
    _revision++;
    _push(latitude, longitude);
    state = _snapshot();
  }
}

Widget _mapApp({TelemetryStore Function()? store}) => ProviderScope(
  overrides: [
    telemetryStoreProvider.overrideWith(store ?? _EmptyStore.new),
    effectiveLaunchSiteProvider.overrideWith((ref) => null),
  ],
  child: const MaterialApp(
    home: Scaffold(body: SizedBox(width: 800, height: 600, child: MapTile())),
  ),
);

MapController _mapController(WidgetTester tester) =>
    tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;

/// Orbit/zoom regression tests: the map, the shared flight-3D shell (used
/// by the 3D Flight, 3D Flight Satellite and Onboard camera tiles) and the
/// rocket orientation view respond to mouse wheel, touch, touchpad and
/// trackpad pan/pinch input.
void main() {
  testWidgets('map tile zooms on wheel scroll anchored at the cursor', (
    tester,
  ) async {
    await tester.pumpWidget(_mapApp());
    await tester.pump();
    expect(tester.takeException(), isNull);
    final controller = _mapController(tester);
    expect(controller.camera.zoom, 15.0);

    final center = tester.getCenter(find.byType(MapTile));
    final cursor = center + const Offset(160, -100);
    final localCursor = cursor - tester.getTopLeft(find.byType(FlutterMap));
    final anchorBefore = controller.camera.offsetToCrs(localCursor);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: cursor, scrollDelta: const Offset(0, -120)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(controller.camera.zoom, greaterThan(15.0));
    final anchorAfter = controller.camera.offsetToCrs(localCursor);
    expect(anchorAfter.latitude, closeTo(anchorBefore.latitude, 1e-9));
    expect(anchorAfter.longitude, closeTo(anchorBefore.longitude, 1e-9));

    await tester.sendEventToBinding(
      PointerScrollEvent(position: cursor, scrollDelta: const Offset(0, 120)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(controller.camera.zoom, 15.0);
  });

  testWidgets('map tile stays north-up on ctrl drag and ctrl click', (
    tester,
  ) async {
    await tester.pumpWidget(_mapApp());
    await tester.pump();
    final controller = _mapController(tester);
    final center = tester.getCenter(find.byType(MapTile));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.dragFrom(center + const Offset(-100, 0), const Offset(0, 80));
    await tester.pump();
    expect(controller.camera.rotation, 0.0);
    await tester.tapAt(center + const Offset(80, 40));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(tester.takeException(), isNull);
    expect(controller.camera.rotation, 0.0);
  });

  testWidgets('map tile pans on trackpad swipe and zooms once on pinch', (
    tester,
  ) async {
    await tester.pumpWidget(_mapApp());
    await tester.pump();
    expect(tester.takeException(), isNull);
    final controller = _mapController(tester);
    final center = tester.getCenter(find.byType(MapTile));

    // Two-finger swipe up with scale exactly 1 pans the map, it does not
    // zoom it. `pan` must accumulate like real trackpad events.
    final beforePan = controller.camera.center;
    await tester.sendEventToBinding(PointerPanZoomStartEvent(position: center));
    for (var i = 1; i <= 10; i++) {
      await tester.sendEventToBinding(
        PointerPanZoomUpdateEvent(
          position: center,
          pan: Offset(0, -10.0 * i),
          panDelta: const Offset(0, -10),
          scale: 1.0,
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.sendEventToBinding(PointerPanZoomEndEvent(position: center));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(controller.camera.zoom, 15.0);
    expect(controller.camera.center, isNot(beforePan));

    // Off-center pinch keeps the map location at the gesture anchor.
    final focal = center + const Offset(180, -120);
    final localFocal = focal - tester.getTopLeft(find.byType(FlutterMap));
    final anchorBefore = controller.camera.offsetToCrs(localFocal);
    await tester.sendEventToBinding(PointerPanZoomStartEvent(position: focal));
    for (var i = 1; i <= 10; i++) {
      await tester.sendEventToBinding(
        PointerPanZoomUpdateEvent(position: focal, scale: 1.0 + i * 0.05),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.sendEventToBinding(PointerPanZoomEndEvent(position: focal));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      controller.camera.zoom,
      closeTo(15.0 + math.log(1.5) / math.ln2, 1e-6),
    );
    final anchorAfter = controller.camera.offsetToCrs(localFocal);
    expect(anchorAfter.latitude, closeTo(anchorBefore.latitude, 1e-6));
    expect(anchorAfter.longitude, closeTo(anchorBefore.longitude, 1e-6));
  });

  testWidgets(
    'map tile touch pinch keeps the off-center focal point anchored',
    (tester) async {
      await tester.pumpWidget(_mapApp());
      await tester.pump();
      final controller = _mapController(tester);
      final center = tester.getCenter(find.byType(MapTile));
      final focal = center + const Offset(-150, 100);
      final localFocal = focal - tester.getTopLeft(find.byType(FlutterMap));
      final anchorBefore = controller.camera.offsetToCrs(localFocal);

      final a = await tester.startGesture(
        focal - const Offset(50, 0),
        pointer: 1,
      );
      final b = await tester.startGesture(
        focal + const Offset(50, 0),
        pointer: 2,
      );
      await tester.pump();
      const pan = Offset(4, -3);
      for (var i = 1; i <= 10; i++) {
        await a.moveBy(pan - const Offset(20, 0));
        await b.moveBy(pan + const Offset(20, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final zoom = 15 + math.log(1 + i * 0.4) / math.ln2;
        expect(controller.camera.zoom, closeTo(zoom, 1e-6));
        final anchor = controller.camera.offsetToCrs(
          localFocal + pan * i.toDouble(),
        );
        expect(anchor.latitude, closeTo(anchorBefore.latitude, 1e-6));
        expect(anchor.longitude, closeTo(anchorBefore.longitude, 1e-6));
      }
      await a.up();
      await b.up();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(controller.camera.zoom, greaterThan(15.5));
      final anchorAfter = controller.camera.offsetToCrs(localFocal + pan * 10);
      expect(anchorAfter.latitude, closeTo(anchorBefore.latitude, 1e-6));
      expect(anchorAfter.longitude, closeTo(anchorBefore.longitude, 1e-6));
    },
  );

  testWidgets('map wheel zoom keeps following until the user pans', (
    tester,
  ) async {
    final store = _FollowStore();
    await tester.pumpWidget(_mapApp(store: () => store));
    await tester.pump();
    final controller = _mapController(tester);
    final center = tester.getCenter(find.byType(MapTile));
    final target = controller.camera.center;
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: center + const Offset(220, -140),
        scrollDelta: const Offset(0, -120),
      ),
    );
    await tester.pump();
    final zoomed = controller.camera.zoom;
    expect(zoomed, greaterThan(15));
    expect(controller.camera.center, target);

    store.setFix(50.0760, 14.4385);
    await tester.pump();
    expect(controller.camera.center.latitude, closeTo(50.0760, 1e-6));
    expect(controller.camera.zoom, zoomed);

    await tester.dragFrom(center, const Offset(45, 0));
    await tester.pump();
    final panned = controller.camera.center;
    expect(panned.longitude, isNot(closeTo(14.4385, 1e-6)));
    store.setFix(50.0770, 14.4395);
    await tester.pump();
    expect(controller.camera.center, panned);
  });

  testWidgets('map touch panning keeps zoom stable across pointer changes', (
    tester,
  ) async {
    await tester.pumpWidget(_mapApp());
    await tester.pump();
    final controller = _mapController(tester);
    final viewport = find.byType(FlutterMap);
    final focal = tester.getCenter(viewport);
    final localFocal = focal - tester.getTopLeft(viewport);
    final anchor = controller.camera.offsetToCrs(localFocal);
    final a = await tester.startGesture(
      focal - const Offset(45, 0),
      pointer: 1,
    );
    final b = await tester.startGesture(
      focal + const Offset(45, 0),
      pointer: 2,
    );
    const step = Offset(24, 10);
    for (var i = 1; i <= 4; i++) {
      await a.moveBy(step);
      await b.moveBy(step);
      await tester.pump();
      expect(controller.camera.zoom, 15);
      final moved = controller.camera.offsetToCrs(
        localFocal + step * i.toDouble(),
      );
      expect(moved.latitude, closeTo(anchor.latitude, 1e-6));
      expect(moved.longitude, closeTo(anchor.longitude, 1e-6));
    }
    final beforeLift = controller.camera.center;
    await b.up();
    await tester.pump();
    expect(controller.camera.center, beforeLift);
    await a.moveBy(step);
    await tester.pump();
    expect(controller.camera.zoom, 15);
    final moved = controller.camera.offsetToCrs(localFocal + step * 5);
    expect(moved.latitude, closeTo(anchor.latitude, 1e-6));
    expect(moved.longitude, closeTo(anchor.longitude, 1e-6));
    await a.up();
  });

  testWidgets(
    'unlocked trackpad pinch anchors at cursor despite a different event origin',
    (tester) async {
      final store = _FollowStore();
      await tester.pumpWidget(_mapApp(store: () => store));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      final controller = _mapController(tester);
      final center = tester.getCenter(find.byType(MapTile));
      await tester.tap(find.byTooltip('Follow rocket'));
      await tester.pump();

      final focal = center + const Offset(160, -100);
      final localFocal = focal - tester.getTopLeft(find.byType(FlutterMap));
      final anchorBefore = controller.camera.offsetToCrs(localFocal);
      // The cursor and the trackpad event origin can differ.
      await tester.sendEventToBinding(
        PointerHoverEvent(kind: PointerDeviceKind.mouse, position: focal),
      );
      final origin =
          tester.getBottomRight(find.byType(FlutterMap)) - const Offset(30, 30);
      await tester.sendEventToBinding(
        PointerPanZoomStartEvent(position: origin),
      );
      for (var i = 1; i <= 10; i++) {
        await tester.sendEventToBinding(
          PointerPanZoomUpdateEvent(
            position: origin,
            pan: Offset(-8.0 * i, -4.0 * i),
            panDelta: const Offset(-8, -4),
            scale: 1.0 + i * 0.05,
          ),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.sendEventToBinding(PointerPanZoomEndEvent(position: origin));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final zoomed = 15.0 + math.log(1.5) / math.ln2;
      expect(controller.camera.zoom, closeTo(zoomed, 1e-6));
      final anchorAfter = controller.camera.offsetToCrs(localFocal);
      expect(anchorAfter.latitude, closeTo(anchorBefore.latitude, 1e-6));
      expect(anchorAfter.longitude, closeTo(anchorBefore.longitude, 1e-6));
      final centerAfterZoom = controller.camera.center;
      store.setFix(50.0760, 14.4385);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        controller.camera.center.latitude,
        closeTo(centerAfterZoom.latitude, 1e-9),
      );
      expect(
        controller.camera.center.longitude,
        closeTo(centerAfterZoom.longitude, 1e-9),
      );
      expect(controller.camera.zoom, closeTo(zoomed, 1e-9));

      await tester.tap(find.byTooltip('Follow rocket'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(controller.camera.zoom, closeTo(zoomed, 1e-9));
      expect(controller.camera.center.latitude, closeTo(50.0760, 1e-6));
      expect(controller.camera.center.longitude, closeTo(14.4385, 1e-6));
    },
  );

  testWidgets('map pinch stays locked while staggered touch events arrive', (
    tester,
  ) async {
    final store = _FollowStore();
    await tester.pumpWidget(_mapApp(store: () => store));
    await tester.pump();
    final controller = _mapController(tester);
    final target = controller.camera.center;
    final focal =
        tester.getCenter(find.byType(MapTile)) + const Offset(-150, 100);
    final a = await tester.startGesture(
      focal - const Offset(50, 0),
      pointer: 1,
    );
    final b = await tester.startGesture(
      focal + const Offset(50, 0),
      pointer: 2,
    );
    for (var i = 1; i <= 5; i++) {
      final before = controller.camera.zoom;
      await a.moveBy(const Offset(-3, 0));
      await tester.pump();
      expect(controller.camera.zoom, before);
      await b.moveBy(const Offset(3, 0));
      await tester.pump();
      expect(
        controller.camera.zoom,
        closeTo(15 + math.log(1 + i * .06) / math.ln2, 1e-6),
      );
      expect(controller.camera.center, target);
    }
    await b.up();
    await a.moveBy(const Offset(20, 0));
    await tester.pump();
    await a.up();
    final zoomed = controller.camera.zoom;
    store.setFix(50.0760, 14.4385);
    await tester.pump();
    expect(controller.camera.center.latitude, closeTo(50.0760, 1e-6));
    expect(controller.camera.zoom, zoomed);
  });

  testWidgets('touch pinch keeps updating when one contact stays still', (
    tester,
  ) async {
    await tester.pumpWidget(_mapApp());
    await tester.pump();
    final controller = _mapController(tester);
    final center = tester.getCenter(find.byType(MapTile));
    final a = await tester.startGesture(
      center - const Offset(50, 0),
      pointer: 1,
    );
    final b = await tester.startGesture(
      center + const Offset(50, 0),
      pointer: 2,
    );
    await b.moveBy(const Offset(10, 0));
    await tester.pump();
    expect(controller.camera.zoom, 15);
    await tester.pump();
    for (var i = 2; i <= 5; i++) {
      await b.moveBy(const Offset(10, 0));
      await tester.pump();
      expect(
        controller.camera.zoom,
        closeTo(15 + math.log(1 + i / 10) / math.ln2, 1e-6),
      );
    }
    await a.up();
    await b.up();
    await tester.pump();
  });

  testWidgets('map trackpad pinch stays locked on the vehicle', (tester) async {
    final store = _FollowStore();
    await tester.pumpWidget(_mapApp(store: () => store));
    await tester.pump();
    final controller = _mapController(tester);
    final target = controller.camera.center;
    final focal =
        tester.getCenter(find.byType(MapTile)) + const Offset(160, -100);
    await tester.sendEventToBinding(PointerPanZoomStartEvent(position: focal));
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(position: focal, scale: 1.5),
    );
    await tester.sendEventToBinding(PointerPanZoomEndEvent(position: focal));
    await tester.pump();
    expect(controller.camera.center, target);
    expect(
      controller.camera.zoom,
      closeTo(15 + math.log(1.5) / math.ln2, 1e-6),
    );
    final zoomed = controller.camera.zoom;
    store.setFix(50.0760, 14.4385);
    await tester.pump();
    expect(controller.camera.center.latitude, closeTo(50.0760, 1e-6));
    expect(controller.camera.zoom, zoomed);
  });

  testWidgets('flight-3d shell batches a wheel burst into one update', (
    tester,
  ) async {
    final factors = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Flight3dShell(
            painter: _DummyPainter(),
            mode: FlightCameraMode.chase,
            onMode: (_) {},
            onZoomBy: factors.add,
            onResetZoom: () {},
            onOrbit: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    final center = tester.getCenter(find.byType(Flight3dShell));
    for (var i = 0; i < 8; i++) {
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center + Offset(i.toDouble(), 0),
          scrollDelta: const Offset(0, -120),
        ),
      );
    }
    expect(factors, isEmpty);
    await tester.pump();
    expect(factors.single, closeTo(math.pow(1.1, 8), 1e-9));
  });

  testWidgets('flight-3d shell resets zoom on double tap', (tester) async {
    var resets = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Flight3dShell(
            painter: _DummyPainter(),
            mode: FlightCameraMode.chase,
            onMode: (_) {},
            onZoomBy: (_) {},
            onResetZoom: () => resets++,
            onOrbit: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    final center = tester.getCenter(find.byType(Flight3dShell));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(resets, 1);
  });

  testWidgets('flight-3d shell orbits on trackpad pan and zooms on pinch', (
    tester,
  ) async {
    final factors = <double>[];
    final orbits = <Offset>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Flight3dShell(
            painter: _DummyPainter(),
            mode: FlightCameraMode.chase,
            onMode: (_) {},
            onZoomBy: factors.add,
            onResetZoom: () {},
            onOrbit: orbits.add,
          ),
        ),
      ),
    );
    await tester.pump();

    final center = tester.getCenter(find.byType(Flight3dShell));
    await tester.sendEventToBinding(PointerPanZoomStartEvent(position: center));
    for (var i = 0; i < 5; i++) {
      final pan = Offset(10.0 * (i + 1), 0);
      await tester.sendEventToBinding(
        PointerPanZoomUpdateEvent(
          position: center,
          pan: pan,
          panDelta: const Offset(10, 0),
          scale: 1.0,
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.sendEventToBinding(PointerPanZoomEndEvent(position: center));
    await tester.pump();
    expect(tester.takeException(), isNull);
    // Two-finger pan orbits like a drag and never zooms.
    expect(factors, isEmpty);
    expect(orbits, isNotEmpty);
    expect(orbits.fold(Offset.zero, (sum, d) => sum + d).dx, closeTo(50, 1e-9));

    orbits.clear();
    await tester.sendEventToBinding(PointerPanZoomStartEvent(position: center));
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(
        position: center,
        pan: const Offset(-24, -12),
        panDelta: const Offset(-24, -12),
        scale: 1.2,
      ),
    );
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(
        position: center,
        pan: const Offset(-60, -30),
        panDelta: const Offset(-36, -18),
        scale: 1.5,
      ),
    );
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(
        position: center,
        pan: const Offset(-68, -34),
        panDelta: const Offset(-8, -4),
        scale: 1.5,
      ),
    );
    await tester.sendEventToBinding(PointerPanZoomEndEvent(position: center));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(orbits, isEmpty);
    expect(factors.single, closeTo(1.5, 1e-9));
  });

  testWidgets('flight shell preserves the signed mouse drag delta', (
    tester,
  ) async {
    final orbits = <Offset>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Flight3dShell(
            painter: _DummyPainter(),
            mode: FlightCameraMode.chase,
            onMode: (_) {},
            onZoomBy: (_) {},
            onResetZoom: () {},
            onOrbit: orbits.add,
          ),
        ),
      ),
    );
    final center = tester.getCenter(find.byType(Flight3dShell));
    final drag = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    const delta = Offset(26, -18);
    await drag.moveBy(delta);
    await tester.pump();
    await drag.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(orbits.fold(Offset.zero, (sum, offset) => sum + offset), delta);
  });

  testWidgets('flight-3d shell pans and pinches with touch fingers', (
    tester,
  ) async {
    final factors = <double>[];
    final orbits = <Offset>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Flight3dShell(
            painter: _DummyPainter(),
            mode: FlightCameraMode.chase,
            onMode: (_) {},
            onZoomBy: factors.add,
            onResetZoom: () {},
            onOrbit: orbits.add,
          ),
        ),
      ),
    );
    await tester.pump();
    final center = tester.getCenter(find.byType(Flight3dShell));

    // One-finger drag orbits.
    final drag = await tester.startGesture(
      center,
      kind: PointerDeviceKind.touch,
      pointer: 1,
    );
    for (var i = 0; i < 5; i++) {
      await drag.moveBy(const Offset(12, 4));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(factors, isEmpty);
    expect(orbits, isNotEmpty);
    expect(
      orbits.fold(Offset.zero, (sum, d) => sum + d),
      offsetMoreOrLessEquals(const Offset(60, 20), epsilon: 1e-9),
    );

    orbits.clear();
    // Two-finger parallel pan orbits, no zoom.
    final panA = await tester.startGesture(
      center - const Offset(40, 0),
      kind: PointerDeviceKind.touch,
      pointer: 2,
    );
    final panB = await tester.startGesture(
      center + const Offset(40, 0),
      kind: PointerDeviceKind.touch,
      pointer: 3,
    );
    for (var i = 0; i < 5; i++) {
      await panA.moveBy(const Offset(10, 0));
      await panB.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await panA.up();
    await panB.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(factors, isEmpty);
    expect(
      orbits.fold(Offset.zero, (sum, d) => sum + d),
      offsetMoreOrLessEquals(const Offset(50, 0), epsilon: 1e-9),
    );

    orbits.clear();
    // Two-finger pinch zooms out (fingers move together).
    final pinchA = await tester.startGesture(
      center - const Offset(80, 0),
      kind: PointerDeviceKind.touch,
      pointer: 4,
    );
    final pinchB = await tester.startGesture(
      center + const Offset(80, 0),
      kind: PointerDeviceKind.touch,
      pointer: 5,
    );
    for (var i = 0; i < 5; i++) {
      await pinchA.moveBy(const Offset(10, 0));
      await pinchB.moveBy(const Offset(-10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await pinchA.up();
    await pinchB.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    // Symmetric pinch has no net focal movement to orbit.
    expect(orbits, isEmpty);
    expect(factors, isNotEmpty);
    expect(factors.every((f) => f < 1.0), isTrue);
    expect(
      factors.fold(1.0, (product, f) => product * f),
      closeTo(0.375, 1e-9),
    );
  });

  testWidgets('flight-3d shell telescopes skewed two-finger pan', (
    tester,
  ) async {
    final factors = <double>[];
    final orbits = <Offset>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Flight3dShell(
            painter: _DummyPainter(),
            mode: FlightCameraMode.chase,
            onMode: (_) {},
            onZoomBy: factors.add,
            onResetZoom: () {},
            onOrbit: orbits.add,
          ),
        ),
      ),
    );
    await tester.pump();
    final center = tester.getCenter(find.byType(Flight3dShell));

    final a = await tester.startGesture(
      center - const Offset(40, 0),
      kind: PointerDeviceKind.touch,
      pointer: 1,
    );
    final b = await tester.startGesture(
      center + const Offset(40, 0),
      kind: PointerDeviceKind.touch,
      pointer: 2,
    );
    await tester.pump();
    // The leading finger moves four steps before the trailing finger catches
    // up: both fingers still translate the same +40 px overall.
    for (var i = 0; i < 4; i++) {
      await a.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 4; i++) {
      await b.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    // Incremental factors telescope to no net zoom while the focal
    // translation still accumulates the full pan.
    expect(factors.fold(1.0, (product, f) => product * f), closeTo(1.0, 1e-6));
    expect(
      orbits.fold(Offset.zero, (sum, d) => sum + d),
      offsetMoreOrLessEquals(const Offset(40, 0), epsilon: 1e-6),
    );
  });

  test('wheel/trackpad factor: one notch is x1.1, zero is neutral', () {
    expect(scrollZoomFactor(-120), closeTo(1.1, 1e-9));
    expect(scrollZoomFactor(120), closeTo(1 / 1.1, 1e-9));
    expect(scrollZoomFactor(0), 1.0);
  });

  test('rocket wheel-zoom step zooms in on scroll-up, clamps both ends', () {
    expect(zoomAfterWheel(1.0, -120), greaterThan(1.0));
    expect(zoomAfterWheel(1.0, 120), lessThan(1.0));
    expect(zoomAfterWheel(3.0, -120), 3.0);
    expect(zoomAfterWheel(0.5, 120), 0.5);
  });
}

class _DummyPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {}
  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
