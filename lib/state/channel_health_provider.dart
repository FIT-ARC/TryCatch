import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../foundation/store.dart';
import '../foundation/time/rate_series.dart';
import '../foundation/time/time_series.dart';
import './telemetry_provider.dart';

/// App-lifetime link-rate history, fed from the worker's link-stats stream.
///
/// One shared [RateSeries] survives widget remounts (edit-mode toggle
/// unmounts tile State; streams deliver once, so per-State trackers lost
/// history). State is a version counter; data lives on the notifier.
class ChannelHealthNotifier extends SessionStore<int> {
  final _unknown = RingTimeSeries<({int atMs, int bytes})>(
    240,
    (sample) => sample.atMs,
  );
  int _previousGarbageBytes = 0;
  int _previousTotalBytes = 0;

  int unidentifiedBytesAt(int nowMs) => _unknown
      .slice(nowMs - 2000, nowMs)
      .fold(0, (total, sample) => total + sample.bytes);

  final RateSeries _series = RateSeries();
  late final RateSeriesView series = RateSeriesView(_series);

  @override
  int build() {
    ref.listen(linkStatsStreamProvider, (_, next) {
      next.whenData((stats) {
        final reset =
            stats.totalBytes < _previousTotalBytes ||
            stats.garbageBytes < _previousGarbageBytes;
        final delta = stats.garbageBytes - (reset ? 0 : _previousGarbageBytes);
        if (delta > 0) _unknown.push((atMs: stats.timestampMs, bytes: delta));
        _previousGarbageBytes = stats.garbageBytes;
        _previousTotalBytes = stats.totalBytes;
        _series.addSnapshot(stats);
        state++;
      });
    });
    return 0;
  }

  @override
  void clear() {
    _series.clear();
    _unknown.clear();
    state++;
  }
}

final channelHealthProvider = NotifierProvider<ChannelHealthNotifier, int>(
  ChannelHealthNotifier.new,
);
