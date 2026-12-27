import '../../../foundation/time/time_series.dart';
import '../../../foundation/time/decimation.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:serial/serial.dart';

import '../../../core/format.dart';
import '../../../foundation/chart_axis.dart';
import '../../../state/chart_hover_store.dart';
import '../../../state/mission_store.dart';
import '../../../state/replay_controller.dart';
import '../../../state/telemetry_store.dart';
import '../../../state/vehicle_frames_provider.dart';
import '../../../theme/app_colors.dart';
import '../../components/waiting_for_data.dart';

/// One plotted series of a time-series chart.
class ChartSeries<T> {
  final String label;
  final Color color;
  final double Function(T sample) value;
  final bool dashed;

  const ChartSeries({
    required this.label,
    required this.color,
    required this.value,
    this.dashed = false,
  });

  bool hasSample(T sample) => true;

  double sampledValue(T sample) =>
      hasSample(sample) ? value(sample) : double.nan;
}

class SeriesSpec extends ChartSeries<TelemetryFrame> {
  final Set<TelemetryField> fields;

  const SeriesSpec({
    required super.label,
    required super.color,
    required super.value,
    super.dashed,
    this.fields = const {},
  });

  @override
  bool hasSample(TelemetryFrame sample) =>
      fields.isEmpty ||
      (fields.any(sample.sampled) && fields.every(sample.hasValue));
}

/// Configuration for [TimeSeriesChart] — every dashboard line chart (altitude,
/// velocity, acceleration, battery) is a thin instantiation of this
/// tile so they all behave identically.
class TimeSeriesConfig<T> {
  /// Unit shown in the legend.
  final String unit;

  final List<ChartSeries<T>> series;

  /// Rolling time window displayed (default: last minute).
  final Duration window;

  /// Fixed vertical axis; `null` → auto-scaled and snapped to round values.
  final double? yMin;
  final double? yMax;

  /// Whether to render the series legend (off when the host tile shows its
  /// own header, e.g. the hall sensor readout).
  final bool showLegend;

  /// Whether to render y-axis tick labels.
  final bool showLeftAxis;
  final bool showEndTimeLabel;
  final String Function(double)? leftAxisLabel;
  final String Function(double)? rightAxisLabel;
  final String Function(int series, double value)? seriesTooltipValue;

  const TimeSeriesConfig({
    required this.unit,
    required this.series,
    this.window = const Duration(minutes: 1),
    this.yMin,
    this.yMax,
    this.showLegend = true,
    this.showLeftAxis = true,
    this.showEndTimeLabel = true,
    this.leftAxisLabel,
    this.rightAxisLabel,
    this.seriesTooltipValue,
  });
}

/// Shared touch tooltip for every dashboard line chart (time-series +
/// channel health).
///
/// One card-styled box in the app palette (card background, hairline border,
/// mono type) instead of fl_chart's default dark box, which is unreadable
/// against the themes. Content is a muted time header plus one short
/// single-line row per touched series in its own color, so values never
/// wrap; multi-series rows pad into columns (labels left, values right)
/// in the mono font; [fitInsideHorizontally]/[fitInsideVertically] keep
/// the box on-screen near the edges.
///
/// [entries] must align 1:1 with the chart's `lineBarsData` — the touched
/// bar's index picks its row. Replay appends one invisible touch bar per
/// series after the visual bars (transparent series color); their entries
/// sit at the tail of [entries] in the same order.
/// Alpha for the dimmed replay-future duplicates (played + future share one
/// style per series, the future at this opacity).
///
/// Bar roles for touch (see [chartTouchData]): in a replay only the
/// invisible touch bars participate — one match per series, so hovers can
/// never twin or stick across the playhead. Live builds no touch bars and
/// touches its single opaque bar per series directly. Alpha is how touch
/// tells the roles apart: object identity does not survive fl_chart's
/// per-frame tween copies, but alpha (and RGB) lerp exactly, so
/// transparent stays transparent and dimmed stays dimmed.
const double previewBarAlpha = 0.25;

LineTouchData chartTouchData({
  required List<(String label, Color color)> entries,
  required String unit,
  required String Function(double x) formatX,
  required String Function(double y) formatY,
  String Function(LineBarSpot spot)? formatSpot,
  // Replay only (`false` live): the visual bars (played + dimmed future)
  // sit out of touch and per-series invisible touch bars (transparent
  // series color, appended after the visual bars) carry it instead — one
  // touchable bar per series means a hover can never match twins, on
  // either side of the playhead. Live keeps `false`: a single opaque bar
  // per series, where twins are impossible and today's behavior is kept.
  bool touchBarsOnly = false,
  // Synced replay hover shares one [touchCallback] + manual indicators:
  // `false` hands touch rendering to the shared hover provider (the caller
  // passes `showingTooltipIndicators` + per-bar `showingIndicators`
  // computed from it) instead of fl_chart's per-chart built-in state, so
  // every replay chart shows the same instant. Defaults to `true` so live
  // charts keep their independent built-in touches untouched.
  bool handleBuiltInTouches = true,
  void Function(FlTouchEvent, LineTouchResponse?)? touchCallback,
}) {
  String valueOf(LineBarSpot spot) => formatSpot?.call(spot) ?? formatY(spot.y);
  final suffix = unit.isEmpty ? '' : ' $unit';
  // Bar-role detection is alpha-based on purpose: LineChart runs every
  // frame through an animation tween, so the painter sees lerped *copies*
  // and identical() never matches in production. Alpha survives the lerp
  // (transparent stays 0, dimmed stays 0.25, opaque stays 1); RGB does too,
  // so a touch bar keeps its series hue while invisible.
  bool isPreviewBar(Color? color) => (color?.a ?? 1) < 0.5;
  bool isTouchBar(Color? color) => (color?.a ?? 1) < 0.05;
  // Live never builds dimmed or transparent bars, so "every opaque bar"
  // is exactly "every bar" there — the live rule below is today's behavior
  // verbatim.
  bool participates(Color? color) =>
      touchBarsOnly ? isTouchBar(color) : !isPreviewBar(color);
  return LineTouchData(
    handleBuiltInTouches: handleBuiltInTouches,
    touchCallback: touchCallback,
    touchSpotThreshold: 12,
    getTouchedSpotIndicator: (bar, indexes) => [
      // fl_chart skips null entries, but the length must still match.
      for (final _ in indexes)
        if (!participates(bar.color))
          null
        else
          TouchedSpotIndicatorData(
            FlLine(color: AppColors.strongBorder, strokeWidth: 1),
            FlDotData(
              show: true,
              getDotPainter: (spot, percent, touchedBar, index) =>
                  FlDotCirclePainter(
                    radius: 3.5,
                    // Touch bars are transparent series color — re-opacify so
                    // the head keeps its series hue. No-op on opaque bars.
                    color: (touchedBar.color ?? AppColors.foreground)
                        .withValues(alpha: 1),
                    strokeWidth: 0,
                  ),
            ),
          ),
    ],
    touchTooltipData: LineTouchTooltipData(
      getTooltipColor: (_) => AppColors.card,
      tooltipBorder: BorderSide(color: AppColors.strongBorder),
      tooltipBorderRadius: BorderRadius.circular(AppDimens.radiusSmall),
      tooltipPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      tooltipMargin: 16,
      fitInsideHorizontally: true,
      fitInsideVertically: true,
      maxContentWidth: 240,
      getTooltipItems: (spots) {
        // Must stay 1:1 with [spots] — fl_chart throws when the lengths
        // differ. Preview rows are null (fl_chart skips nulls entirely: no
        // row, no spacing — unlike empty strings, which still take a line).
        // The time header folds into the first *visible* row (spots arrive
        // closest-first, so row 0 is not necessarily shown).
        //
        // Two-pass column layout: visible rows are collected first so labels
        // can be padded right (left-aligned) and values padded left
        // (right-aligned). The box is monospace with tabular figures, so
        // the padding yields real columns. Single-series tooltips are
        // unaffected (padding is a no-op when every row has the same width).
        final visible = <int>[];
        for (var i = 0; i < spots.length; i++) {
          final barIndex = spots[i].barIndex;
          if (barIndex < 0 ||
              barIndex >= entries.length ||
              !participates(spots[i].bar.color)) {
            continue;
          }
          visible.add(i);
        }
        var labelW = 0;
        var valueW = 0;
        for (final i in visible) {
          final label = entries[spots[i].barIndex].$1.toUpperCase();
          if (label.length > labelW) labelW = label.length;
          final v = valueOf(spots[i]);
          if (v.length > valueW) valueW = v.length;
        }
        final visibleSet = visible.toSet();
        final items = <LineTooltipItem?>[];
        var headerShown = false;
        for (var i = 0; i < spots.length; i++) {
          if (!visibleSet.contains(i)) {
            items.add(null);
            continue;
          }
          final barIndex = spots[i].barIndex;
          final label = entries[barIndex].$1.toUpperCase().padRight(labelW);
          final value = valueOf(spots[i]).padLeft(valueW);
          items.add(
            LineTooltipItem(
              '${!headerShown ? '${formatX(spots[i].x)}\n' : ''}'
              '$label  $value$suffix',
              AppText.mono.copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: entries[barIndex].$2,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              textAlign: TextAlign.left,
            ),
          );
          headerShown = true;
        }
        return items;
      },
    ),
  );
}

final _recordedFramesProvider = Provider<TimeSeries<TelemetryFrame>>((ref) {
  final frames = ref.watch(replayProvider.select((state) => state.frames));
  return ListTimeSeries((frame) => frame.receivedAtMs, frames);
});

/// Live time-series line chart fed from [telemetryStoreProvider].
///
/// Live, the horizontal axis is *seconds in the past*: `-60` on the left,
/// `0` (now) on the right. "Now" is the wall clock during a live session and
/// the replay clock during a replay — so the chart keeps scrolling smoothly
/// even when no packets arrive.
///
/// During a replay the chart switches to whole-flight mode: the axis spans
/// the entire recording from 0 and counts up, with y bounds fixed to the
/// full flight so nothing rescales while the replay progresses.
class TimeSeriesChart extends ConsumerWidget {
  final TimeSeriesConfig<TelemetryFrame>? _frameConfig;
  final TimeSeriesConfig<PropertySample<num>>? _customConfig;
  final CustomSeriesId? _customId;

  const TimeSeriesChart({
    super.key,
    required TimeSeriesConfig<TelemetryFrame> config,
  }) : _frameConfig = config,
       _customConfig = null,
       _customId = null;

  const TimeSeriesChart.custom({
    super.key,
    required CustomSeriesId id,
    required TimeSeriesConfig<PropertySample<num>> config,
  }) : _frameConfig = null,
       _customConfig = config,
       _customId = id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final replay = ref.watch(replayRenderStateProvider);
    if (_customId case final id?) {
      if (!replay.isActive) ref.watch(missionStoreProvider);
      final recorded = replay.isActive
          ? ref.watch(replayCustomSeriesProvider(id))
          : null;
      final history =
          recorded ?? ref.read(missionStoreProvider.notifier).custom(id);
      return _TimeSeriesPlot(
        key: ValueKey(id),
        config: _customConfig!,
        history: history,
        recorded: recorded,
        replay: replay,
      );
    }
    final store = ref.watch(telemetryStoreProvider);
    return _TimeSeriesPlot(
      config: _frameConfig!,
      history: store.history,
      recorded: store.replaying && replay.isActive
          ? ref.watch(_recordedFramesProvider)
          : null,
      replay: replay,
    );
  }
}

typedef VehicleChartTrack = ({
  Vehicle vehicle,
  String label,
  Color color,
  bool dashed,
  String? customProperty,
  double Function(TelemetryFrame)? frameValue,
});

typedef _TrackSample = ({int timeMs, int track, double value});

/// Plots recorded samples from several vehicles on one flight clock.
class VehicleTimeSeriesChart extends ConsumerStatefulWidget {
  final List<VehicleChartTrack> tracks;
  final String unit;
  final bool showLegend;

  const VehicleTimeSeriesChart({
    super.key,
    required this.tracks,
    required this.unit,
    this.showLegend = true,
  });

  @override
  ConsumerState<VehicleTimeSeriesChart> createState() =>
      _VehicleTimeSeriesChartState();
}

class _VehicleTimeSeriesChartState
    extends ConsumerState<VehicleTimeSeriesChart> {
  late List<_TrackSeries> _series = _buildSeries();

  List<_TrackSeries> _buildSeries() => [
    for (final (index, track) in widget.tracks.indexed)
      _TrackSeries(index, track),
  ];

  @override
  void didUpdateWidget(VehicleTimeSeriesChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.tracks, widget.tracks)) _series = _buildSeries();
  }

  @override
  Widget build(BuildContext context) {
    final replay = ref.watch(replayRenderStateProvider);
    final history = ref.watch(
      _vehicleChartHistoryProvider((
        tracks: widget.tracks,
        replaying: replay.isActive,
      )),
    );
    return _TimeSeriesPlot(
      config: TimeSeriesConfig(
        unit: widget.unit,
        showLegend: widget.showLegend,
        series: _series,
      ),
      history: history,
      recorded: replay.isActive ? history : null,
      replay: replay,
    );
  }
}

final _vehicleChartHistoryProvider = Provider.autoDispose
    .family<
      TimeSeries<_TrackSample>,
      ({List<VehicleChartTrack> tracks, bool replaying})
    >((ref, input) {
      final (tracks: tracks, replaying: replaying) = input;
      final samples = <_TrackSample>[];
      for (final (index, track) in tracks.indexed) {
        final vehicleId = track.vehicle.id;
        if (track.customProperty case final propertyId?) {
          final id = (vehicleId: vehicleId, propertyId: propertyId);
          if (!replaying) ref.watch(missionStoreProvider);
          final history = replaying
              ? ref.watch(replayCustomSeriesProvider(id))
              : ref.read(missionStoreProvider.notifier).custom(id);
          samples.addAll([
            for (final sample in history)
              (
                timeMs: sample.receivedAtMs,
                track: index,
                value: sample.value.toDouble(),
              ),
          ]);
        } else {
          final history = replaying
              ? ref.watch(replayVehicleFramesProvider(vehicleId))
              : ref.watch(vehicleFramesProvider(vehicleId));
          final valueOf = track.frameValue!;
          for (final frame in history) {
            final value = valueOf(frame);
            if (value.isFinite) {
              samples.add((
                timeMs: frame.receivedAtMs,
                track: index,
                value: value,
              ));
            }
          }
        }
      }
      samples.sort((a, b) => a.timeMs.compareTo(b.timeMs));
      return ListTimeSeries((sample) => sample.timeMs, samples);
    });

class _TrackSeries extends ChartSeries<_TrackSample> {
  final int index;

  _TrackSeries(this.index, VehicleChartTrack track)
    : super(
        label: track.label,
        color: track.color,
        dashed: track.dashed,
        value: (sample) => sample.value,
      );

  @override
  bool hasSample(_TrackSample sample) => sample.track == index;
}

/// Full-recording charts share the dashboard replay playhead and hover.
class RecordedTimeSeriesChart<T> extends ConsumerWidget {
  final TimeSeriesConfig<T> config;
  final TimeSeries<T> samples;

  const RecordedTimeSeriesChart({
    super.key,
    required this.config,
    required this.samples,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) => _TimeSeriesPlot(
    config: config,
    history: samples,
    recorded: samples,
    replay: ref.watch(replayRenderStateProvider),
  );
}

class _TimeSeriesPlot<T> extends ConsumerStatefulWidget {
  final TimeSeriesConfig<T> config;
  final TimeSeries<T> history;
  final TimeSeries<T>? recorded;
  final ReplayState replay;

  const _TimeSeriesPlot({
    super.key,
    required this.config,
    required this.history,
    required this.recorded,
    required this.replay,
  });

  @override
  ConsumerState<_TimeSeriesPlot<T>> createState() => _TimeSeriesPlotState<T>();
}

/// Replay buckets are immutable. Only the bucket containing the playhead
/// needs fresh extrema for its played and future halves.
class _ReplayChartBuckets<T> {
  final TimeSeries<T> source;
  final List<ChartSeries<T>> series;
  final int bucketMs;
  final buckets =
      <
        int,
        ({ListTimeSeries<T> raw, List<T> sampled, List<T?> lastBySeries})
      >{};

  _ReplayChartBuckets(this.source, this.series, this.bucketMs) {
    final grouped = <int, List<T>>{};
    for (final sample in source) {
      grouped.putIfAbsent(bucketOf(sample), () => []).add(sample);
    }
    final last = List<T?>.filled(series.length, null);
    for (final entry in grouped.entries) {
      final raw = ListTimeSeries(source.timestampOf, entry.value);
      for (final sample in raw) {
        for (var i = 0; i < series.length; i++) {
          if (series[i].hasSample(sample)) last[i] = sample;
        }
      }
      buckets[entry.key] = (
        raw: raw,
        sampled: sampleExtremes(raw),
        lastBySeries: List.of(last),
      );
    }
  }

  int bucketOf(T sample) => source.timestampOf(sample) ~/ bucketMs;

  List<T> sampleExtremes(TimeSeries<T> samples) => decimate(samples, bucketOf, [
    for (final spec in series) spec.sampledValue,
  ]);

  (List<T>, List<T>, int) at(int clock) {
    final played = <T>[];
    final future = <T>[];
    List<T?> last = const [];
    var hasFuture = false;
    final splitBucket = clock ~/ bucketMs;
    for (final entry in buckets.entries) {
      final bucket = entry.value;
      if (entry.key < splitBucket) {
        played.addAll(bucket.sampled);
        last = bucket.lastBySeries;
      } else if (entry.key > splitBucket) {
        hasFuture = true;
        future.addAll(bucket.sampled);
      } else {
        final (before, after) = bucket.raw.splitAt(clock);
        hasFuture = after.isNotEmpty;
        played.addAll(
          sampleExtremes(ListTimeSeries(source.timestampOf, before)),
        );
        future.addAll(
          sampleExtremes(ListTimeSeries(source.timestampOf, after)),
        );
        final previous = last;
        last = [
          for (var i = 0; i < series.length; i++)
            before.reversed.where(series[i].hasSample).firstOrNull ??
                (previous.isEmpty ? null : previous[i]),
        ];
      }
    }
    final carry = !hasFuture
        ? <T>[]
        : (last.whereType<T>().toSet().toList()..sort(
            (a, b) => source.timestampOf(a).compareTo(source.timestampOf(b)),
          ));
    return (played, [...carry, ...future], carry.length);
  }
}

class _TimeSeriesPlotState<T> extends ConsumerState<_TimeSeriesPlot<T>> {
  static const int _maxPoints = 400;

  /// Drives the smooth scroll of the time axis between packet arrivals.
  Timer? _ticker;

  /// Whole-flight y-bounds cache, keyed by the replay series identity
  /// (the list is fixed for the whole replay, so this computes once).
  Iterable<T>? _boundsSource;
  (double, double)? _boundsCache;
  _ReplayChartBuckets<T>? _replayBuckets;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// Min/max of every series across the entire recording.
  (double, double) _fullFlightBounds(Iterable<T> frames) {
    if (!identical(frames, _boundsSource)) {
      var lo = double.infinity;
      var hi = double.negativeInfinity;
      for (final frame in frames) {
        for (final spec in widget.config.series) {
          final v = spec.sampledValue(frame);
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
      }
      _boundsSource = frames;
      _boundsCache = (lo.isFinite ? lo : 0.0, hi.isFinite ? hi : 1.0);
    }
    return _boundsCache!;
  }

  @override
  Widget build(BuildContext context) {
    final replay = widget.replay;
    final history = widget.history;
    final recorded = widget.recorded;
    final fullFlight = recorded != null && recorded.length >= 2;
    final timestampOf = history.timestampOf;
    final nowMs = recorded != null
        ? replay.timelineStartMs + replay.positionMs
        : DateTime.now().millisecondsSinceEpoch;
    final originMs = fullFlight ? replay.timelineStartMs : nowMs;
    final windowMs = fullFlight
        ? math.max(
            1,
            replay.durationMs ?? timestampOf(recorded.last) - originMs,
          )
        : widget.config.window.inMilliseconds;
    final windowStart = nowMs - windowMs;

    // Window filter + decimation. Points are bucketed by *absolute* packet
    // time, so the sampled set is stable while the window slides — the line
    // no longer flickers once data reaches the left edge.
    // In replay the whole flight is shown: samples up to the replay clock at
    // full opacity, the not-yet-played remainder dimmed.
    //
    // Buckets keep every series' min/max frame, not just the first packet:
    // a single-packet transient (e.g. a large negative pyro spike) IS its
    // bucket extreme, so it survives even a whole-flight 400-bucket window
    // where first-sample decimation would silently drop it.
    final bucketMs = math.max(1, windowMs ~/ _maxPoints);
    int bucketOf(T sample) => timestampOf(sample) ~/ bucketMs;
    final seriesValues = [for (final s in widget.config.series) s.sampledValue];
    final List<T> playedSamples;
    final List<T> futureSamples;
    final int carryCount;
    if (fullFlight) {
      var cached = _replayBuckets;
      if (cached == null ||
          !identical(cached.source, recorded) ||
          cached.bucketMs != bucketMs ||
          !identical(cached.series, widget.config.series)) {
        cached = _replayBuckets = _ReplayChartBuckets(
          recorded,
          widget.config.series,
          bucketMs,
        );
      }
      (playedSamples, futureSamples, carryCount) = cached.at(nowMs);
    } else {
      _replayBuckets = null;
      futureSamples = const [];
      carryCount = 0;
      final windowed = <T>[];
      final len = history.length;
      for (var i = 0; i < len; i++) {
        final frame = history.oldest(i);
        final t = timestampOf(frame);
        if (t < windowStart || t > nowMs) continue;
        windowed.add(frame);
      }
      playedSamples = decimate(
        ListTimeSeries(timestampOf, windowed),
        bucketOf,
        seriesValues,
      );
    }
    final samples = fullFlight
        ? [...playedSamples, ...futureSamples.skip(carryCount)]
        : playedSamples;

    List<FlSpot> spotsFor(List<T> frames, ChartSeries<T> spec) => [
      for (final frame in frames)
        if (spec.hasSample(frame))
          FlSpot((timestampOf(frame) - originMs) / 1000, spec.value(frame)),
    ];

    // Auto y-range snapped to round values so gridlines and ticks stay clean
    // (e.g. velocity hovering at 0 gets a -0.5..0.5 axis, not -0.37..0.41).
    // During a replay the bounds come from the whole recording, so the axis
    // never rescales while the flight plays back.
    var rawMin = widget.config.yMin ?? double.infinity;
    var rawMax = widget.config.yMax ?? double.negativeInfinity;
    if (widget.config.yMin == null || widget.config.yMax == null) {
      if (fullFlight) {
        final (lo, hi) = _fullFlightBounds(recorded);
        if (widget.config.yMin == null) rawMin = lo;
        if (widget.config.yMax == null) rawMax = hi;
      } else {
        for (final frame in samples) {
          for (final spec in widget.config.series) {
            final v = spec.sampledValue(frame);
            if (widget.config.yMin == null && v < rawMin) rawMin = v;
            if (widget.config.yMax == null && v > rawMax) rawMax = v;
          }
        }
      }
      if (rawMin == double.infinity) rawMin = 0;
      if (rawMax == double.negativeInfinity) rawMax = 1;
      // Include zero baseline when it is close to the data range.
      if (rawMin > 0 && rawMin < (rawMax - rawMin) * 0.5) rawMin = 0;
      if (rawMax < 0 && -rawMax < (rawMax - rawMin).abs() * 0.5) rawMax = 0;
    }
    // Flat data (e.g. hall raw sitting at its pad value) would collapse the
    // axis to zero height and a zero grid interval — open it around the value.
    if ((rawMax - rawMin).abs() < 1e-9) {
      final v = (rawMin + rawMax) / 2;
      final pad = math.max(v.abs() * 0.05, 1.0);
      rawMin = v - pad;
      rawMax = v + pad;
    }
    final yStep = AxisSteps.niceStep(((rawMax - rawMin).abs()) / 3);
    final minY = widget.config.yMin ?? (rawMin / yStep).floorToDouble() * yStep;
    final maxY = widget.config.yMax ?? (rawMax / yStep).ceilToDouble() * yStep;
    final ySpan = maxY - minY;
    final yInterval = ySpan <= 0
        ? yStep
        : ySpan / ((ySpan / yStep).round().clamp(2, 6));

    // Tooltip legend kept 1:1 with [lineBars] (replay duplicates included)
    // so the touched bar index always resolves its row.
    final lineBars = <LineChartBarData>[];
    final legend = <(String, Color)>[];
    for (var i = 0; i < widget.config.series.length; i++) {
      final spec = widget.config.series[i];
      lineBars.add(
        LineChartBarData(
          spots: spotsFor(playedSamples, spec),
          color: spec.color,
          barWidth: 1.6,
          // Raw data — no smoothing/filtering.
          isCurved: false,
          dotData: const FlDotData(show: false),
          dashArray: spec.dashed ? [5, 4] : null,
          // Subtle area fill under single-series charts (played part only).
          belowBarData: widget.config.series.length == 1
              ? BarAreaData(
                  show: true,
                  color: spec.color.withValues(alpha: 0.08),
                )
              : BarAreaData(show: false),
        ),
      );
      legend.add((spec.label, spec.color));
      if (fullFlight) {
        lineBars.add(
          LineChartBarData(
            spots: spotsFor(futureSamples, spec),
            color: spec.color.withValues(alpha: previewBarAlpha),
            barWidth: 1.6,
            isCurved: false,
            dotData: const FlDotData(show: false),
            dashArray: spec.dashed ? [5, 4] : null,
            belowBarData: BarAreaData(show: false),
          ),
        );
        legend.add((spec.label, spec.color));
      }
    }
    if (fullFlight) {
      // One invisible touch bar per series over the unified whole-flight
      // samples (no junction duplicate): the only bars touch participates
      // in during a replay, so a hover matches exactly one spot per series
      // on either side of the playhead — never twins, never sticking.
      // Transparent series color: invisible, yet carrying the series hue
      // (re-opacified for the touch dot) through fl_chart's tween copies.
      for (var i = 0; i < widget.config.series.length; i++) {
        final spec = widget.config.series[i];
        lineBars.add(
          LineChartBarData(
            spots: spotsFor(samples, spec),
            color: spec.color.withValues(alpha: 0),
            barWidth: 1.6,
            isCurved: false,
            dotData: const FlDotData(show: false),
            belowBarData: BarAreaData(show: false),
          ),
        );
        legend.add((spec.label, spec.color));
      }
    }

    final xInterval = _timeInterval(windowMs / 1000);
    // Left/right edge of the axis in packet-time: the rolling window live,
    // the whole 0..duration flight during a replay.
    final axisStartMs = fullFlight ? originMs : windowStart;
    final axisEndMs = fullFlight ? originMs + windowMs : nowMs;
    final minX = (axisStartMs - originMs) / 1000;
    final maxX = (axisEndMs - originMs) / 1000;
    // Replay playhead in axis units (seconds from launch), clamped into
    // the axis so the line stays visible at 0 / the very end.
    final playheadX = fullFlight
        ? ((nowMs - originMs) / 1000).clamp(minX, maxX).toDouble()
        : null;

    // Synced replay hover: one shared seconds-since-launch x across every
    // whole-flight chart. fl_chart's built-in touch state is per-chart, so
    // replay drives tooltips manually from the provider instead: this chart
    // publishes its touched x on hover and renders the shared x as its own
    // tooltip + markers, lighting up the same instant everywhere. Live
    // keeps independent built-in touches and never reads the provider.
    final hoverX = fullFlight ? ref.watch(chartHoverProvider) : null;
    void onReplayTouch(FlTouchEvent event, LineTouchResponse? response) {
      final spots = response?.lineBarSpots;
      if (!event.isInterestedForInteractions ||
          spots == null ||
          spots.isEmpty) {
        ref.read(chartHoverProvider.notifier).clear();
        return;
      }
      for (final spot in spots) {
        if ((spot.bar.color?.a ?? 1) < 0.05) {
          ref.read(chartHoverProvider.notifier).hover(spot.x);
          return;
        }
      }
      ref.read(chartHoverProvider.notifier).clear();
    }

    final hoverSpots = <LineBarSpot>[];
    final hoverPad = (maxX - minX) * 0.02;
    if (hoverX != null &&
        hoverX >= minX - hoverPad &&
        hoverX <= maxX + hoverPad) {
      final touchStart = lineBars.length - widget.config.series.length;
      for (var i = 0; i < widget.config.series.length; i++) {
        final barIndex = touchStart + i;
        final bar = lineBars[barIndex];
        final hoverIdx = nearestIndexForX([
          for (final spot in bar.spots) spot.x,
        ], hoverX);
        if (hoverIdx >= 0) {
          hoverSpots.add(LineBarSpot(bar, barIndex, bar.spots[hoverIdx]));
          lineBars[barIndex] = bar.copyWith(showingIndicators: [hoverIdx]);
        }
      }
    }
    final hoverTooltips = hoverSpots.isEmpty
        ? const <ShowingTooltipIndicators>[]
        : [ShowingTooltipIndicators(hoverSpots)];

    return LayoutBuilder(
      builder: (context, constraints) {
        // Short tiles give the plot priority: the legend collapses away
        // below ~120 px so the line keeps room to breathe.
        final showLegend =
            widget.config.showLegend && constraints.maxHeight >= 120;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Legend.
            if (showLegend)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    for (final spec in widget.config.series)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 12,
                              height: 2.5,
                              decoration: BoxDecoration(
                                color: spec.color,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              spec.label.toUpperCase(),
                              style: AppText.microLabel.copyWith(
                                fontSize: 9,
                                letterSpacing: 0.8,
                                color: AppColors.mutedForeground,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  LineChart(
                    LineChartData(
                      minX: minX,
                      maxX: maxX,
                      minY: minY,
                      maxY: maxY,
                      extraLinesData: playheadX == null
                          ? const ExtraLinesData()
                          : ExtraLinesData(
                              verticalLines: [
                                VerticalLine(
                                  x: playheadX,
                                  color: AppColors.mutedForeground,
                                  strokeWidth: 1.2,
                                  dashArray: [5, 4],
                                ),
                              ],
                            ),
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: true,
                        verticalInterval: xInterval,
                        horizontalInterval: yInterval,
                        getDrawingHorizontalLine: (value) => FlLine(
                          color: value == 0
                              ? AppColors.strongBorder
                              : AppColors.border,
                          strokeWidth: 1,
                        ),
                        getDrawingVerticalLine: (value) => FlLine(
                          color: value == 0
                              ? AppColors.strongBorder
                              : AppColors.border,
                          strokeWidth: 1,
                        ),
                      ),
                      borderData: FlBorderData(
                        show: true,
                        border: Border(
                          left: BorderSide(color: AppColors.border),
                          bottom: BorderSide(color: AppColors.border),
                        ),
                      ),
                      titlesData: FlTitlesData(
                        topTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        rightTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: widget.config.rightAxisLabel != null,
                            reservedSize: widget.config.rightAxisLabel == null
                                ? 0
                                : 34,
                            interval: yInterval,
                            getTitlesWidget: (value, meta) => SideTitleWidget(
                              meta: meta,
                              space: 3,
                              child: Text(
                                widget.config.rightAxisLabel?.call(value) ?? '',
                                style: AppText.mono.copyWith(
                                  fontSize: 9.5,
                                  color: AppColors.faint,
                                ),
                              ),
                            ),
                          ),
                        ),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: widget.config.showLeftAxis,
                            reservedSize: widget.config.showLeftAxis
                                ? (widget.config.leftAxisLabel == null
                                      ? 42
                                      : 32)
                                : 0,
                            interval: yInterval,
                            getTitlesWidget: (value, meta) => SideTitleWidget(
                              meta: meta,
                              child: Text(
                                widget.config.leftAxisLabel?.call(value) ??
                                    _formatValue(value),
                                style: AppText.mono.copyWith(
                                  fontSize: 9.5,
                                  color: AppColors.faint,
                                ),
                              ),
                            ),
                          ),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 18,
                            interval: xInterval,
                            maxIncluded: widget.config.showEndTimeLabel,
                            getTitlesWidget: (value, meta) => SideTitleWidget(
                              meta: meta,
                              child: Text(
                                fullFlight
                                    ? formatAxisMinSec(value)
                                    : '${value.toStringAsFixed(0)}s',
                                style: AppText.mono.copyWith(
                                  fontSize: 9.5,
                                  color: AppColors.faint,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      lineTouchData: chartTouchData(
                        entries: legend,
                        unit: widget.config.unit,
                        formatX: (x) => fullFlight
                            ? formatAxisMinSec(x)
                            : '${x.toStringAsFixed(0)}s',
                        formatY: _formatValue,
                        formatSpot: widget.config.seriesTooltipValue == null
                            ? null
                            : (spot) => widget.config.seriesTooltipValue!(
                                spot.barIndex % widget.config.series.length,
                                spot.y,
                              ),
                        touchBarsOnly: fullFlight,
                        handleBuiltInTouches: !fullFlight,
                        touchCallback: fullFlight ? onReplayTouch : null,
                      ),
                      lineBarsData: lineBars,
                      showingTooltipIndicators: hoverTooltips,
                    ),
                    duration: Duration.zero,
                  ),
                  if (samples.isEmpty) const Center(child: WaitingForData()),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Buckets [frames] by [bucketOf], keeping each bucket's per-series
  /// min/max frames (union, time-ordered) instead of a single sample, so
  /// single-packet transients survive aggressive whole-flight decimation.
  /// Frames carry identity equality, so the set union only dedupes the same
  /// packet picked as several series' extreme.
  ///
  /// Top-level (and public) so unit tests can pin the spike-preserving
  /// behaviour without pumping the widget.
  double _timeInterval(double seconds) {
    if (seconds <= 15) return 5;
    if (seconds <= 30) return 10;
    if (seconds <= 60) return 15;
    if (seconds <= 150) return 30;
    // Whole-flight replay: clock-friendly M:SS steps (whole minutes) so
    // ticks stay round on long flights.
    return replayXInterval(seconds);
  }

  String _formatValue(double v) {
    if (v.abs() >= 1000) return v.toStringAsFixed(0);
    if (v.abs() >= 100) return v.toStringAsFixed(1);
    if (v.abs() >= 10) return v.toStringAsFixed(1);
    return v.toStringAsFixed(2);
  }
}
