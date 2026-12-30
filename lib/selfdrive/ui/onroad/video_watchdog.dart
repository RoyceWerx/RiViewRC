// Stale-Video AR Watchdog (Level 2 Safety)
//
// Monitors decoded WebRTC video frame progression. If live camera video stalls
// for > 600 ms while cereal telemetry is still flowing (or video drops),
// suppresses all live AR overlays and surfaces a quiet "Reconnecting…" pill so
// AR rails/brackets are NEVER projected onto a frozen road image.
//
// Requires >= 2 consecutive advancing frames to clear the stale state cleanly.

import 'package:flutter/foundation.dart';

/// Stall threshold before suppressing live AR overlays.
const int kVideoStaleThresholdMs = 600;

/// Consecutive advancing video frames required before restoring AR overlays.
const int kVideoResumeFramesRequired = 2;

class VideoStaleWatchdog extends ChangeNotifier {
  final DateTime Function() _clock;
  final int staleThresholdMs;
  final int resumeFramesRequired;

  VideoStaleWatchdog({
    DateTime Function()? clock,
    this.staleThresholdMs = kVideoStaleThresholdMs,
    this.resumeFramesRequired = kVideoResumeFramesRequired,
  }) : _clock = clock ?? DateTime.now;

  bool _videoStale = false;
  int? _lastFramesDecoded;
  DateTime? _lastFrameAdvanceAt;
  DateTime? _monitoringStartedAt;
  int _consecutiveFreshFrames = 0;

  /// True when live video is stalled > 600 ms and AR overlays MUST be suppressed.
  bool get videoStale => _videoStale;

  int? get lastFramesDecoded => _lastFramesDecoded;
  DateTime? get lastFrameAdvanceAt => _lastFrameAdvanceAt;
  int get consecutiveFreshFrames => _consecutiveFreshFrames;

  /// Report a direct video frame callback (e.g. renderer frame tick or test hook).
  void reportVideoFrameTick({DateTime? now}) {
    final ts = now ?? _clock();
    final nextCount = (_lastFramesDecoded ?? 0) + 1;
    reportDecodedFrameCount(nextCount, now: ts);
  }

  /// Report WebRTC inbound-rtp framesDecoded counter from getStats().
  void reportDecodedFrameCount(int framesDecoded, {DateTime? now}) {
    final ts = now ?? _clock();
    _monitoringStartedAt ??= ts;

    final prev = _lastFramesDecoded;
    if (prev == null) {
      _lastFramesDecoded = framesDecoded;
      if (framesDecoded > 0) {
        _lastFrameAdvanceAt = ts;
        _consecutiveFreshFrames = 1;
      }
      return;
    }

    if (framesDecoded > prev) {
      _lastFramesDecoded = framesDecoded;
      _lastFrameAdvanceAt = ts;
      _consecutiveFreshFrames++;
      if (_videoStale && _consecutiveFreshFrames >= resumeFramesRequired) {
        _setVideoStale(false);
      }
    } else {
      // Counter did not advance (or reset to smaller value on reconnect).
      if (framesDecoded < prev) {
        _lastFramesDecoded = framesDecoded;
      }
      _checkStall(ts);
    }
  }

  /// Evaluate watchdog state against current live camera & cereal flow.
  ///
  /// When [liveCameraActive] is false (Demo Mode, disconnected, or 3D Vector
  /// View), stale state is cleared so Demo Mode is never suppressed.
  void evaluate({
    required bool liveCameraActive,
    required bool hasCerealData,
    DateTime? now,
  }) {
    if (!liveCameraActive) {
      if (_videoStale) _setVideoStale(false);
      return;
    }

    final ts = now ?? _clock();
    _monitoringStartedAt ??= ts;

    // Only enforce stall when we have either already seen video frames or
    // cereal telemetry is actively flowing while video has failed to advance.
    if (_lastFrameAdvanceAt != null || hasCerealData) {
      _checkStall(ts);
    }
  }

  void _checkStall(DateTime now) {
    final ref = _lastFrameAdvanceAt ?? _monitoringStartedAt;
    if (ref == null) return;
    final elapsedMs = now.difference(ref).inMilliseconds;
    if (elapsedMs > staleThresholdMs) {
      _consecutiveFreshFrames = 0;
      if (!_videoStale) {
        _setVideoStale(true);
      }
    }
  }

  void _setVideoStale(bool value) {
    if (_videoStale == value) return;
    _videoStale = value;
    notifyListeners();
  }

  void reset() {
    _lastFramesDecoded = null;
    _lastFrameAdvanceAt = null;
    _monitoringStartedAt = null;
    _consecutiveFreshFrames = 0;
    _setVideoStale(false);
  }
}
