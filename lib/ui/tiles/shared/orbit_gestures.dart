import 'package:material_ui/material_ui.dart';

import 'camera_gestures.dart';
import 'trackpad_zoom.dart' show scrollZoomFactor;

/// Maps camera gestures to orbit, zoom and double-tap reset in the 3D views.
class OrbitGestureDetector extends StatelessWidget {
  final ValueChanged<Offset> onOrbit;
  final ValueChanged<double> onZoom;
  final VoidCallback? onDoubleTap;
  final Widget child;

  const OrbitGestureDetector({
    super.key,
    required this.onOrbit,
    required this.onZoom,
    this.onDoubleTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => CameraGestureDetector(
    onUpdate: (previous, current, scale, {required isPinch}) {
      if (current != previous) onOrbit(current - previous);
      if (scale != 1.0) onZoom(scale);
    },
    wheelScale: scrollZoomFactor,
    anchorWheelAtPointer: false,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTap: onDoubleTap,
      child: child,
    ),
  );
}
