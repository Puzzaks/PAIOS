import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Lightweight frame-timing monitor that detects UI jank (>16.7ms) and severe
/// jank (>50ms) with zero overhead when disabled.
class FrameJankMonitor {
  FrameJankMonitor({
    required this.onLog,
    required this.isBackgrounded,
    required this.describeContext,
  });

  final void Function(String type, String message) onLog;
  final bool Function() isBackgrounded;
  final String Function() describeContext;

  static const double jankThresholdMs = 16.7;
  static const double severeJankThresholdMs = 50.0;
  static const int _recentWindowSize = 120;
  static const Duration _logCooldown = Duration(milliseconds: 500);

  bool _enabled = false;
  bool get enabled => _enabled;

  int totalFrames = 0;
  int jankFrames = 0;
  int severeJankFrames = 0;
  double worstFrameMs = 0.0;

  final ListQueue<double> _recentTotalMs = ListQueue<double>(_recentWindowSize);
  DateTime? _lastLogAt;

  /// Computes the 95th percentile total frame duration (ms) over the rolling
  /// window of up to 120 recent frames, or `0.0` if no frames have been seen.
  double get p95FrameMs {
    if (_recentTotalMs.isEmpty) return 0.0;
    final sorted = _recentTotalMs.toList()..sort();
    final index =
        ((sorted.length * 0.95).ceil() - 1).clamp(0, sorted.length - 1);
    return sorted[index];
  }

  /// Enables or disables frame-timing monitoring.
  ///
  /// When disabled, the scheduler callback is removed (zero per-frame overhead)
  /// and all rolling counters are reset.
  void setEnabled(bool enabled) {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (enabled) {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } else {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      totalFrames = 0;
      jankFrames = 0;
      severeJankFrames = 0;
      worstFrameMs = 0.0;
      _recentTotalMs.clear();
      _lastLogAt = null;
    }
  }

  void dispose() {
    setEnabled(false);
  }

  /// Processes scheduler frame timings, updates rolling window counters, and
  /// rate-limits jank log emissions via `_logCooldown`.
  void _onTimings(List<FrameTiming> timings) {
    if (!_enabled || isBackgrounded()) return;

    int batchJankCount = 0;
    double batchWorstTotalMs = 0.0;
    double batchBuildMs = 0.0;
    double batchRasterMs = 0.0;

    for (final FrameTiming t in timings) {
      final buildMs = t.buildDuration.inMicroseconds / 1000.0;
      final rasterMs = t.rasterDuration.inMicroseconds / 1000.0;
      final totalMs = t.totalSpan.inMicroseconds / 1000.0;

      totalFrames++;
      if (_recentTotalMs.length >= _recentWindowSize) {
        _recentTotalMs.removeFirst();
      }
      _recentTotalMs.addLast(totalMs);
      if (totalMs > worstFrameMs) {
        worstFrameMs = totalMs;
      }

      if (totalMs > jankThresholdMs) {
        jankFrames++;
        batchJankCount++;
        if (totalMs > severeJankThresholdMs) {
          severeJankFrames++;
        }
        if (totalMs > batchWorstTotalMs) {
          batchWorstTotalMs = totalMs;
          batchBuildMs = buildMs;
          batchRasterMs = rasterMs;
        }
      }
    }

    if (batchJankCount == 0) return;

    final now = DateTime.now();
    if (_lastLogAt != null && now.difference(_lastLogAt!) < _logCooldown) {
      return;
    }
    _lastLogAt = now;

    final level =
        batchWorstTotalMs > severeJankThresholdMs ? 'warning' : 'debug';
    final msg =
        'Frame jank: ${batchWorstTotalMs.toStringAsFixed(1)}ms '
        '(build ${batchBuildMs.toStringAsFixed(1)}ms, '
        'raster ${batchRasterMs.toStringAsFixed(1)}ms, '
        'dropped $batchJankCount) [${describeContext()}]';
    debugPrint('[PaiosJank] $msg');
    onLog(level, msg);
  }
}
