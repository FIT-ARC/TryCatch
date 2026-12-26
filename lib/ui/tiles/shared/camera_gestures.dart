import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        PointerScrollEvent,
        PointerSignalEvent,
        PointerCancelEvent,
        PointerDeviceKind,
        PointerDownEvent,
        PointerMoveEvent,
        PointerPanZoomEndEvent,
        PointerPanZoomStartEvent,
        PointerPanZoomUpdateEvent,
        PointerUpEvent,
        computeHitSlop,
        kPrimaryButton;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:material_ui/material_ui.dart';

/// Reports a camera gesture as a scale and a pair of local focal positions.
class CameraGestureDetector extends StatefulWidget {
  final void Function(
    Offset previous,
    Offset current,
    double scale, {
    required bool isPinch,
  })
  onUpdate;
  final double Function(double) wheelScale;
  final bool anchorWheelAtPointer;
  final Widget child;

  const CameraGestureDetector({
    super.key,
    required this.onUpdate,
    required this.wheelScale,
    this.anchorWheelAtPointer = true,
    required this.child,
  });

  @override
  State<CameraGestureDetector> createState() => _CameraGestureDetectorState();
}

typedef _TrackedPointer = ({Offset position, PointerDeviceKind kind});

class _CameraGestureDetectorState extends State<CameraGestureDetector> {
  final Map<int, _TrackedPointer> _pointers = {};
  Offset? _anchorFocal;
  double _anchorSpan = 0;
  bool _active = false;
  bool _touchPinching = false;
  final Set<int> _movedPointers = {};
  bool _waitingForTouchPair = false;
  int? _singleMovingContact;
  int? _flushCallbackId;
  Offset? _cursor;
  Offset? _trackpadAnchor;
  int? _trackpadPointer;
  Offset _pendingTrackpadPan = Offset.zero;
  bool _trackpadPanning = false;
  bool _trackpadPinching = false;
  double _trackpadScale = 1.0;
  Offset _trackpadFramePan = Offset.zero;
  ({Offset previous, Offset current, double scale, bool isPinch})? _pending;

  void _queue(Offset previous, Offset current, double scale, bool isPinch) {
    final pending = _pending;
    _pending = pending == null
        ? (previous: previous, current: current, scale: scale, isPinch: isPinch)
        : (
            previous: pending.previous,
            current: current + (pending.current - previous) * scale,
            scale: pending.scale * scale,
            isPinch: pending.isPinch || isPinch,
          );
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final scale = widget.wheelScale(event.scrollDelta.dy);
      if (!scale.isFinite || scale <= 0 || scale == 1) return;
      final anchor = widget.anchorWheelAtPointer
          ? event.localPosition
          : Offset.zero;
      _queue(anchor, anchor, scale, true);
      _scheduleFlush();
    });
  }

  void _queueTrackpadPan() {
    final anchor = _trackpadAnchor;
    if (anchor != null && _trackpadFramePan != Offset.zero) {
      _queue(anchor, anchor + _trackpadFramePan, 1, false);
    }
    _trackpadFramePan = Offset.zero;
  }

  ({Offset focal, double span})? _pointerStats() {
    if (_pointers.isEmpty) return null;
    var focal = Offset.zero;
    for (final pointer in _pointers.values) {
      focal += pointer.position;
    }
    focal /= _pointers.length.toDouble();
    var span = 0.0;
    for (final pointer in _pointers.values) {
      span += (pointer.position - focal).distance;
    }
    span /= _pointers.length.toDouble();
    return (focal: focal, span: span);
  }

  void _rebaseline() {
    _singleMovingContact = null;
    final stats = _pointerStats();
    _anchorFocal = stats?.focal;
    _anchorSpan = stats?.span ?? 0;
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons & kPrimaryButton == 0) {
      return;
    }
    if (_pointers.isNotEmpty) {
      _flush();
      if (_pending != null) _scheduleFlush();
    }
    _pointers[event.pointer] = (
      position: event.localPosition,
      kind: event.kind,
    );
    _rebaseline();
  }

  void _onPointerMove(PointerMoveEvent event) {
    final pointer = _pointers[event.pointer];
    if (pointer == null) return;
    _pointers[event.pointer] = (
      position: event.localPosition,
      kind: pointer.kind,
    );
    _movedPointers.add(event.pointer);
    _scheduleFlush();
  }

  void _onPointerUp(PointerUpEvent event) {
    final pointer = _pointers[event.pointer];
    if (pointer == null) return;
    _pointers[event.pointer] = (
      position: event.localPosition,
      kind: pointer.kind,
    );
    _removePointer(event.pointer);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _removePointer(event.pointer);
  }

  void _removePointer(int pointer) {
    if (!_pointers.containsKey(pointer)) return;
    _flush();
    _pointers.remove(pointer);
    if (_pending != null) _scheduleFlush();
    if (_pointers.isEmpty) {
      _active = false;
      _touchPinching = false;
      _anchorFocal = null;
      _anchorSpan = 0;
      return;
    }
    _rebaseline();
  }

  void _scheduleFlush() {
    if (_flushCallbackId != null) return;
    _flushCallbackId = SchedulerBinding.instance.scheduleFrameCallback(
      _onFrame,
    );
  }

  void _onFrame(Duration _) {
    _flushCallbackId = null;
    // Give staggered contacts one frame to pair. A sustained stream from
    // one contact can then update at frame rate while the other stays still.
    final movingContact = _pointers.length == 2 && _movedPointers.length == 1
        ? _movedPointers.single
        : null;
    if (movingContact != null &&
        movingContact != _singleMovingContact &&
        !_waitingForTouchPair) {
      _waitingForTouchPair = true;
      _scheduleFlush();
    } else {
      if (_movedPointers.isNotEmpty) _singleMovingContact = movingContact;
      _flush();
    }
    _queueTrackpadPan();
    final pending = _pending;
    _pending = null;
    if (pending != null) {
      widget.onUpdate(
        pending.previous,
        pending.current,
        pending.scale,
        isPinch: pending.isPinch,
      );
    }
  }

  void _cancelFlush() {
    final id = _flushCallbackId;
    if (id == null) return;
    _flushCallbackId = null;
    SchedulerBinding.instance.cancelFrameCallbackWithId(id);
  }

  void _flush() {
    _movedPointers.clear();
    _waitingForTouchPair = false;
    final stats = _pointerStats();
    final anchorFocal = _anchorFocal;
    if (stats == null || anchorFocal == null) return;
    if (!_active) {
      final kind = _pointers.values.first.kind;
      final translation = (stats.focal - anchorFocal).distance;
      final spanChange = (stats.span - _anchorSpan).abs();
      if (translation <= computeHitSlop(kind, null) && spanChange <= 2) {
        return;
      }
      _active = true;
    }
    var scale = 1.0;
    if (_anchorSpan > 1e-6 && stats.span > 1e-6) {
      // Very close fingers provide a noisy scale reference.
      final factor =
          stats.span.clamp(16, double.infinity) /
          _anchorSpan.clamp(16, double.infinity);
      if (factor.isFinite && (factor - 1.0).abs() > 1e-4) scale = factor;
    }
    if (scale != 1.0) _touchPinching = true;
    _anchorFocal = stats.focal;
    _anchorSpan = stats.span;
    if (stats.focal != anchorFocal || scale != 1.0) {
      _queue(anchorFocal, stats.focal, scale, _touchPinching);
    }
  }

  void _onTrackpadStart(PointerPanZoomStartEvent event) {
    _queueTrackpadPan();
    _trackpadPointer = event.pointer;
    _trackpadAnchor = _cursor ?? event.localPosition;
    _pendingTrackpadPan = Offset.zero;
    _trackpadPanning = false;
    _trackpadPinching = false;
    _trackpadScale = 1.0;
  }

  void _onTrackpadUpdate(PointerPanZoomUpdateEvent event) {
    if (event.pointer != _trackpadPointer) return;
    final scale = event.scale;
    if (!scale.isFinite || scale <= 0) return;
    final anchor = _trackpadAnchor!;
    final factor = scale / _trackpadScale;
    // Pinches can carry incidental translation, including on the first update.
    if (factor.isFinite && (factor - 1.0).abs() > 1e-4) {
      _trackpadPinching = true;
      _trackpadScale = scale;
      _trackpadFramePan = Offset.zero;
      _queue(anchor, anchor, factor, true);
      _scheduleFlush();
    }
    if (_trackpadPinching) return;

    _pendingTrackpadPan += event.localPanDelta;
    if (!_trackpadPanning && _pendingTrackpadPan.distance < 8) return;
    _trackpadPanning = true;
    final pan = _pendingTrackpadPan;
    _pendingTrackpadPan = Offset.zero;
    if (pan != Offset.zero) {
      _trackpadFramePan += pan;
      _scheduleFlush();
    }
  }

  void _onTrackpadEnd(PointerPanZoomEndEvent event) {
    if (event.pointer == _trackpadPointer) _trackpadPointer = null;
  }

  @override
  void dispose() {
    _cancelFlush();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (event) => _cursor = event.localPosition,
      onHover: (event) => _cursor = event.localPosition,
      onExit: (_) => _cursor = null,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: _onPointerSignal,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        onPointerPanZoomStart: _onTrackpadStart,
        onPointerPanZoomUpdate: _onTrackpadUpdate,
        onPointerPanZoomEnd: _onTrackpadEnd,
        child: widget.child,
      ),
    );
  }
}
