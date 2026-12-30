// Video-to-Telemetry Timestamp Lock + Pitch/Roll Homography
//
// Maintains a 250 ms ring buffer of modelV2 + livePose snapshots and computes
// a per-frame rotational homography H = K * R_delta(dPitch, dRoll, dYaw) * K^-1
// using the calibrated camera intrinsic matrix K.
//
// Guardrails:
//   - |dPitch|, |dRoll|, |dYaw| clamped to <= 0.14 rad (~8 deg) so bad or noisy
//     livePose packets can never distort the projection.
//   - Degrades cleanly to identity H = I whenever livePose is absent (zero
//     regression on older logs or Demo Mode).

import 'dart:math';

import 'package:opview/common/transformations.dart';

/// Ring buffer retention window in milliseconds.
const double kArRingBufferWindowMs = 250.0;

/// Estimated WebRTC H264 decode + display pipeline delay when exact RTP
/// presentation timestamps are unavailable from flutter_webrtc.
const double kDefaultWebRtcDecodeDelayMs = 65.0;

/// Hard safety clamp on rotational compensation (0.14 rad ≈ 8.02 deg).
const double kMaxHomographyDeltaRad = 0.14;

/// 3x3 identity matrix.
List<List<double>> identity3x3() => [
      [1.0, 0.0, 0.0],
      [0.0, 1.0, 0.0],
      [0.0, 0.0, 1.0],
    ];

/// Timestamped telemetry snapshot stored in [ArTelemetryRingBuffer].
class ArTelemetrySnapshot {
  final double timestampMs;
  final double pitchRad;
  final double rollRad;
  final double yawRad;
  final bool hasPose;
  final List<double> pathX;
  final List<double> pathY;
  final List<double> pathZ;
  final List<List<double>> laneLineX;
  final List<List<double>> laneLineY;
  final List<List<double>> laneLineZ;
  final List<List<double>> roadEdgeX;
  final List<List<double>> roadEdgeY;
  final List<List<double>> roadEdgeZ;

  const ArTelemetrySnapshot({
    required this.timestampMs,
    required this.pitchRad,
    required this.rollRad,
    required this.yawRad,
    required this.hasPose,
    required this.pathX,
    required this.pathY,
    required this.pathZ,
    this.laneLineX = const [],
    this.laneLineY = const [],
    this.laneLineZ = const [],
    this.roadEdgeX = const [],
    this.roadEdgeY = const [],
    this.roadEdgeZ = const [],
  });
}

/// 250 ms timestamp-ordered ring buffer supporting linear interpolation for
/// video-to-telemetry presentation alignment.
class ArTelemetryRingBuffer {
  final double windowMs;
  final int maxEntries;
  final List<ArTelemetrySnapshot> _entries = [];

  ArTelemetryRingBuffer({
    this.windowMs = kArRingBufferWindowMs,
    this.maxEntries = 32,
  });

  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;
  ArTelemetrySnapshot? get latest => _entries.isEmpty ? null : _entries.last;

  void push(ArTelemetrySnapshot snapshot) {
    // Handle monotonic clock reset (e.g. reconnect or new log replay).
    if (_entries.isNotEmpty && snapshot.timestampMs < _entries.last.timestampMs) {
      _entries.clear();
    }
    _entries.add(snapshot);

    final cutoff = snapshot.timestampMs - windowMs;
    while (_entries.length > 1 && _entries.first.timestampMs < cutoff) {
      _entries.removeAt(0);
    }
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
  }

  /// Look up or linearly interpolate the telemetry snapshot at [targetTimestampMs].
  ArTelemetrySnapshot? lookup(double targetTimestampMs) {
    if (_entries.isEmpty) return null;
    if (_entries.length == 1 || targetTimestampMs <= _entries.first.timestampMs) {
      return _entries.first;
    }
    if (targetTimestampMs >= _entries.last.timestampMs) {
      return _entries.last;
    }

    // Find bracketing pair [lo, hi]
    for (int i = 0; i < _entries.length - 1; i++) {
      final a = _entries[i];
      final b = _entries[i + 1];
      if (targetTimestampMs >= a.timestampMs &&
          targetTimestampMs <= b.timestampMs) {
        final span = b.timestampMs - a.timestampMs;
        if (span <= 1e-6) return b;
        final t = ((targetTimestampMs - a.timestampMs) / span).clamp(0.0, 1.0);
        return _lerpSnapshot(a, b, t, targetTimestampMs);
      }
    }
    return _entries.last;
  }

  void clear() => _entries.clear();

  static ArTelemetrySnapshot _lerpSnapshot(
    ArTelemetrySnapshot a,
    ArTelemetrySnapshot b,
    double t,
    double targetTs,
  ) {
    return ArTelemetrySnapshot(
      timestampMs: targetTs,
      pitchRad: a.pitchRad + (b.pitchRad - a.pitchRad) * t,
      rollRad: a.rollRad + (b.rollRad - a.rollRad) * t,
      yawRad: a.yawRad + (b.yawRad - a.yawRad) * t,
      hasPose: a.hasPose && b.hasPose,
      pathX: _lerpList(a.pathX, b.pathX, t),
      pathY: _lerpList(a.pathY, b.pathY, t),
      pathZ: _lerpList(a.pathZ, b.pathZ, t),
      laneLineX: t < 0.5 ? a.laneLineX : b.laneLineX,
      laneLineY: t < 0.5 ? a.laneLineY : b.laneLineY,
      laneLineZ: t < 0.5 ? a.laneLineZ : b.laneLineZ,
      roadEdgeX: t < 0.5 ? a.roadEdgeX : b.roadEdgeX,
      roadEdgeY: t < 0.5 ? a.roadEdgeY : b.roadEdgeY,
      roadEdgeZ: t < 0.5 ? a.roadEdgeZ : b.roadEdgeZ,
    );
  }

  static List<double> _lerpList(List<double> a, List<double> b, double t) {
    final len = min(a.length, b.length);
    if (len == 0) return t < 0.5 ? a : b;
    return List<double>.generate(
      len,
      (i) => a[i] + (b[i] - a[i]) * t,
      growable: false,
    );
  }
}

/// Build the calibrated 3x3 screen-space camera intrinsic matrix K.
///
/// For mici narrow road camera (1344x760), f = 1141.5; wide ecam f = 425.25;
/// scaled by BoxFit.cover videoScale into Flutter Canvas coordinates.
List<List<double>> buildScreenIntrinsicMatrix({
  required double focalScaled,
  required double cx,
  required double cy,
}) {
  return [
    [focalScaled, 0.0, cx],
    [0.0, focalScaled, cy],
    [0.0, 0.0, 1.0],
  ];
}

/// Analytical inverse of an upper-triangular pinhole intrinsic matrix
/// K = [[f, 0, cx], [0, f, cy], [0, 0, 1]].
List<List<double>> invertIntrinsicMatrix(List<List<double>> k) {
  final fx = k[0][0];
  final fy = k[1][1];
  if (fx.abs() < 1e-9 || fy.abs() < 1e-9) return identity3x3();
  final cx = k[0][2];
  final cy = k[1][2];
  return [
    [1.0 / fx, 0.0, -cx / fx],
    [0.0, 1.0 / fy, -cy / fy],
    [0.0, 0.0, 1.0],
  ];
}

/// Compute per-frame rotational homography H = K * R_delta * K^-1 in camera
/// image coordinates (X right, Y down, Z forward).
///
/// Sign convention:
///   - Positive [deltaPitchRad] rotates the view downward around camera X so a
///     center-horizon point shifts vertically by +f * tan(deltaPitchRad).
///   - Positive [deltaYawRad] shifts horizontally around camera Y.
///   - Positive [deltaRollRad] rotates in-plane around camera Z.
///
/// All deltas are clamped to +/- [maxDeltaRad] (default 0.14 rad ≈ 8 deg).
List<List<double>> computeRotationalHomography({
  required List<List<double>> intrinsicK,
  required double deltaPitchRad,
  required double deltaRollRad,
  double deltaYawRad = 0.0,
  double maxDeltaRad = kMaxHomographyDeltaRad,
}) {
  if (!deltaPitchRad.isFinite ||
      !deltaRollRad.isFinite ||
      !deltaYawRad.isFinite) {
    return identity3x3();
  }

  final dp = deltaPitchRad.clamp(-maxDeltaRad, maxDeltaRad);
  final dr = deltaRollRad.clamp(-maxDeltaRad, maxDeltaRad);
  final dy = deltaYawRad.clamp(-maxDeltaRad, maxDeltaRad);

  if (dp.abs() < 1e-7 && dr.abs() < 1e-7 && dy.abs() < 1e-7) {
    return identity3x3();
  }

  // Camera frame: X right, Y down, Z forward.
  // Rx(dp): maps (0, 0, 1) -> (0, sin(dp), cos(dp)) => sy = cy + f * tan(dp)
  final cp = cos(dp), sp = sin(dp);
  final rx = [
    [1.0, 0.0, 0.0],
    [0.0, cp, sp],
    [0.0, -sp, cp],
  ];

  // Ry(dy): horizontal yaw around Y-down axis
  final cy = cos(dy), sy = sin(dy);
  final ry = [
    [cy, 0.0, sy],
    [0.0, 1.0, 0.0],
    [-sy, 0.0, cy],
  ];

  // Rz(dr): in-plane roll around Z-forward axis
  final cr = cos(dr), sr = sin(dr);
  final rz = [
    [cr, -sr, 0.0],
    [sr, cr, 0.0],
    [0.0, 0.0, 1.0],
  ];

  final rDelta = matmul3x3(rz, matmul3x3(ry, rx));
  final kInv = invertIntrinsicMatrix(intrinsicK);
  return matmul3x3(intrinsicK, matmul3x3(rDelta, kInv));
}

/// Apply rotational homography H to an existing 3x3 car-space projection
/// matrix: T_stabilized = H * T_base.
List<List<double>> applyHomographyToTransform(
  List<List<double>> baseTransform,
  List<List<double>> homography,
) {
  return matmul3x3(homography, baseTransform);
}
