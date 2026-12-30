// 60 FPS critically-damped scene interpolation for the Camera-First AR view.
//
// openpilot telemetry arrives at ~20 Hz. This pure-Dart interpolator advances a
// critically-damped 2nd-order spring toward the latest telemetry every display
// frame, so vehicles, ego motion and road scroll glide at 60 FPS with no
// overshoot. It also normalizes multi-lane traffic (liveTracks / radarTracks
// points, future Jetson YOLO classes) with a graceful fallback to
// leadOne / leadTwo + demo traffic + blind-spot flanks.

import 'dart:math' as math;

import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

/// Critically-damped spring step (exact solution, stable for any dt).
/// Returns [position, velocity].
List<double> criticalDampStep(
  double x,
  double v,
  double target,
  double omega,
  double dt,
) {
  if (dt <= 0) return [x, v];
  final y = x - target;
  final b = v + omega * y;
  final e = math.exp(-omega * dt);
  final nx = target + (y + b * dt) * e;
  final nv = (v - omega * b * dt) * e;
  return [nx, nv];
}

class _Spring {
  double x;
  double v = 0;
  bool primed = false;
  _Spring(this.x);

  void step(double target, double omega, double dt) {
    if (!primed) {
      x = target;
      v = 0;
      primed = true;
      return;
    }
    final r = criticalDampStep(x, v, target, omega, dt);
    x = r[0];
    v = r[1];
  }
}

/// One surrounding vehicle, smoothed by stable track id.
class SmoothedTrack {
  final int id;
  double dRel;
  double yRel; // radar convention: + left
  double vRel;
  double aRel;
  double lateralVel; // m/s, + left
  double alpha; // 0..1 fade
  String label;
  double confidence;
  bool isLead;
  bool stationary;
  bool seen;
  bool fromYoloBox;
  List<double>? box; // normalized [x1,y1,x2,y2] when sourced from YOLO
  /// Spring-smoothed normalized [x1,y1,x2,y2] box when bumper-snapped to a
  /// live jetlinkDetections object (tau = 0.07 s). Null when radar-only.
  List<double>? snappedBox;
  int? snappedCls;

  final _Spring _d;
  final _Spring _y;
  final _Spring _v;
  double _prevY;
  double _latVelRaw = 0;

  SmoothedTrack({
    required this.id,
    required this.dRel,
    required this.yRel,
    required this.vRel,
    this.aRel = 0,
    this.label = 'CAR',
    this.confidence = 1.0,
    this.isLead = false,
    this.stationary = false,
    this.fromYoloBox = false,
    this.box,
  })  : _d = _Spring(dRel)..primed = true,
        _y = _Spring(yRel)..primed = true,
        _v = _Spring(vRel)..primed = true,
        _prevY = yRel,
        alpha = 0,
        lateralVel = 0,
        seen = true;

  double get alphaOut => alpha;
}

/// Immutable per-frame snapshot consumed by the AR painter.
class VectorSceneSnapshot {
  final double vEgo;
  final double aEgo;
  final double steeringAngleDeg;
  final double lateralG;
  final double brakeIntensity;
  final double pathCurvature;
  final double distanceTravelledM;
  final double timeS;
  final List<SmoothedTrack> tracks;
  final List<YoloObject> yoloObjects;
  final Set<int> matchedYoloIndices;
  /// Critically-damped 0..1 visibility for on-asphalt turn-lane AR arrows.
  final double turnLaneAlpha;
  /// Smooth 0..1 breathing pulse for the Armed Launch chevron at 0 mph.
  final double armedLaunchPulse;

  const VectorSceneSnapshot({
    required this.vEgo,
    required this.aEgo,
    required this.steeringAngleDeg,
    required this.lateralG,
    required this.brakeIntensity,
    required this.pathCurvature,
    required this.distanceTravelledM,
    required this.timeS,
    required this.tracks,
    this.yoloObjects = const [],
    this.matchedYoloIndices = const {},
    this.turnLaneAlpha = 1.0,
    this.armedLaunchPulse = 0.7,
  });
}

/// Target brake accent 0..1 from brake pedal, regen/braking decel and
/// nav-guided slowdown.
double brakeIntensityTarget(UIState s) {
  var b = 0.0;
  if (s.brakePressed) b = 1.0;
  if (s.aEgo < -0.3) {
    b = math.max(b, ((-s.aEgo - 0.3) / 2.7).clamp(0.0, 1.0));
  }
  if (s.navGuided.active && s.aEgo < -0.1) {
    b = math.max(b, 0.35);
  }
  return b.clamp(0.0, 1.0);
}

class RawTrack {
  final int id;
  final double dRel, yRel, vRel, aRel;
  final String label;
  final double confidence;
  final bool isLead, stationary;
  RawTrack(this.id, this.dRel, this.yRel, this.vRel, this.aRel, this.label,
      this.confidence, this.isLead, this.stationary);
}

double? _num(dynamic v) => v is num ? v.toDouble() : null;

// -- stationary roadside clutter filter (adjacent-lane liveTracks/radarTracks) --
//
// Live R1S drives showed `radarTracks` delivering 8-21 points/frame, most of
// them stationary roadside objects (poles, guardrails, mailboxes) with
// vRel ~= -vEgo, 4-6 m to the side. Those must never become AR brackets.
const double kOwnLaneHalfWidthM = 1.5;
const double kAdjacentLaneMaxAbsYM = 6.0;
const double kAdjacentMinDRelM = 2.0;
const double kAdjacentMaxDRelM = 90.0;
const double kStationaryGroundSpeedMs = 1.5;
const double kClutterMinEgoSpeedMs = 3.0;

/// jetlinkDetections integer classes that are vehicles:
/// 1 sedan/car, 2 SUV, 3 pickup/truck, 4 semi, 5 motorcycle.
/// 0 = unknown and 6 = pedestrian do not count as an explicit vehicle match.
bool isJetlinkVehicleClass(int cls) => cls >= 1 && cls <= 5;

/// True when a jetlinkDetections object with the same id as [trackId] carries
/// an explicit vehicle class (same id association the interpolator uses for
/// class labels).
bool jetlinkVehicleMatchesTrack(UIState s, int trackId) {
  for (final o in s.yoloObjects) {
    if (o.id == trackId && isJetlinkVehicleClass(o.cls)) return true;
  }
  return false;
}

/// Stationary-clutter filter for one `liveTracks` / `radarTracks` point.
///
/// * Leads (`leadOne` / `leadTwo`, including stopped cars) are always kept.
/// * Own-lane tracks (`|yRel| <= 1.5 m`) are always kept.
/// * A track explicitly matched to a jetlinkDetections vehicle class is kept.
/// * Otherwise an adjacent-lane track is dropped when it is outside the real
///   adjacent lanes (`|yRel| > 6 m`, `dRel < 2 m` or `dRel > 90 m`), or when
///   it is stationary over ground (`|vEgo + vRel| < 1.5 m/s`) while the ego
///   car is moving (`vEgo > 3 m/s`). Oncoming traffic has `vEgo + vRel < -1.5`,
///   so it stays visible.
bool keepLiveTrack({
  required double dRel,
  required double yRel,
  required double vRel,
  required double vEgo,
  required bool isLead,
  required bool jetlinkVehicleMatch,
}) {
  if (isLead) return true;
  if (yRel.abs() <= kOwnLaneHalfWidthM) return true;
  if (jetlinkVehicleMatch) return true;
  if (yRel.abs() > kAdjacentLaneMaxAbsYM) return false;
  if (dRel < kAdjacentMinDRelM || dRel > kAdjacentMaxDRelM) return false;
  if (vEgo > kClutterMinEgoSpeedMs &&
      (vEgo + vRel).abs() < kStationaryGroundSpeedMs) {
    return false;
  }
  return true;
}


/// Lead present flag. Demo/synthetic leads use 'status'; the live cereal
/// radarState JSON (capnp to_dict) names the same flag 'present'.
bool leadIsPresent(Map<String, dynamic>? lead) {
  if (lead == null) return false;
  return lead['status'] == true || lead['present'] == true;
}

/// True for a lead that came from cereal radarState (radar frame), as opposed
/// to a demo/synthetic lead already expressed in the camera frame.
bool _leadFromRadar(Map<String, dynamic> lead) =>
    lead.containsKey('present') || lead.containsKey('radar');

double _leadDRel(Map<String, dynamic> lead) =>
    (_num(lead['dRel']) ?? 35.0) + (_leadFromRadar(lead) ? kRadarToCamera : 0.0);

/// Collect the surrounding-vehicle set for [s] with stable ids.
///
/// When [filteredOut] is given, ids of liveTracks points removed by the
/// stationary-clutter filter are added to it so the interpolator can drop
/// them immediately instead of fading them out as ghosts.
List<RawTrack> collectRawTracks(UIState s, {Set<int>? filteredOut}) {
  final out = <RawTrack>[];
  final leadIds = <int>{};
  for (final lead in [s.leadOne, s.leadTwo]) {
    final rid = lead?['radarTrackId'];
    if (rid is num && rid >= 0) leadIds.add(rid.toInt());
  }

  if (s.liveTracks.isNotEmpty) {
    var i = 0;
    for (final t in s.liveTracks) {
      var d = _num(t['dRel']);
      if (d == null) continue;
      if (s.liveTracksFromRadar) d += kRadarToCamera;
      final idRaw = t['trackId'] ?? t['id'];
      final id = idRaw is num ? idRaw.toInt() : 1000 + i;
      final y = _num(t['yRel']) ?? 0.0;
      final v = _num(t['vRel']) ?? 0.0;
      final a = _num(t['aRel']) ?? 0.0;
      final label = trackClassLabel(t);
      final conf = _num(t['confidence'] ?? t['conf']) ?? 1.0;
      final stationary = t['stationary'] == true;
      final isLead = leadIds.contains(id) ||
          _matchesLead(s.leadOne, d, y) ||
          t['lead'] == true;
      // Leads are protected from the clutter filter (leadTwo keeps its
      // existing adjacent-bracket styling, so it is not re-flagged isLead).
      final protectedLead = isLead ||
          leadIds.contains(id) ||
          _matchesLead(s.leadOne, d, y) ||
          _matchesLead(s.leadTwo, d, y);
      if (!keepLiveTrack(
        dRel: d,
        yRel: y,
        vRel: v,
        vEgo: s.vEgo,
        isLead: protectedLead,
        jetlinkVehicleMatch: jetlinkVehicleMatchesTrack(s, id),
      )) {
        filteredOut?.add(id);
        i++;
        continue;
      }
      out.add(RawTrack(id, d, y, v, a, label, conf, isLead, stationary));
      i++;
    }
    // Keep the radar leads visible even if the tracker list omitted them.
    final l1 = s.leadOne;
    if (l1 != null && leadIsPresent(l1) && !out.any((t) => t.isLead == true)) {
      out.add(_leadRaw(l1, -1, true));
    }
    final l2 = s.leadTwo;
    if (l2 != null && leadIsPresent(l2) && !_leadPresent(out, l2)) {
      out.add(_leadRaw(l2, -2, false));
    }
    return out;
  }

  // Fallback: leads + demo/adjacent traffic + blind-spot flanks.
  final l1 = s.leadOne;
  if (l1 != null && leadIsPresent(l1)) out.add(_leadRaw(l1, -1, true));
  final l2 = s.leadTwo;
  if (l2 != null && leadIsPresent(l2)) out.add(_leadRaw(l2, -2, false));

  for (var i = 0; i < s.trafficVehicles.length; i++) {
    final raw = s.trafficVehicles[i];
    final d = _num(raw['dRel']) ?? 30.0;
    final xOff = _num(raw['xOffset']);
    final y = xOff != null ? -xOff : (_num(raw['yRel']) ?? 3.7);
    final idRaw = raw['trackId'] ?? raw['id'];
    final id = idRaw is num ? idRaw.toInt() : -100 - i;
    out.add(RawTrack(id, d, y, _num(raw['vRel']) ?? 0.0, _num(raw['aRel']) ?? 0.0,
        trackClassLabel(raw), _num(raw['confidence'] ?? raw['conf']) ?? 1.0, false,
        raw['stationary'] == true));
  }

  if (s.trafficVehicles.isEmpty) {
    if (s.leftBlindspot) {
      out.add(RawTrack(-3, 4.0, 3.65, 1.5, 0, 'CAR', 1.0, false, false));
    }
    if (s.rightBlindspot) {
      out.add(RawTrack(-4, 4.5, -3.65, 1.2, 0, 'SUV', 1.0, false, false));
    }
  }
  return out;
}

RawTrack _leadRaw(Map<String, dynamic> lead, int fallbackId, bool isLead) {
  final rid = lead['radarTrackId'];
  final id = (rid is num && rid >= 0) ? rid.toInt() : fallbackId;
  return RawTrack(
    id,
    _leadDRel(lead),
    _num(lead['yRel']) ?? 0.0,
    _num(lead['vRel']) ?? 0.0,
    _num(lead['aRel']) ?? 0.0,
    trackClassLabel(lead, fallback: isLead ? 'SUV' : 'CAR'),
    _num(lead['modelProb']) ?? 1.0,
    isLead,
    false,
  );
}

/// True when [lead] is already represented in [out] (by radar track id or by
/// a nearby position).
bool _leadPresent(List<RawTrack> out, Map<String, dynamic> lead) {
  final rid = lead['radarTrackId'];
  final id = (rid is num && rid >= 0) ? rid.toInt() : null;
  for (final t in out) {
    if (id != null && t.id == id) return true;
    if (_matchesLead(lead, t.dRel, t.yRel)) return true;
  }
  return false;
}

bool _matchesLead(Map<String, dynamic>? lead, double d, double y) {
  if (lead == null || !leadIsPresent(lead)) return false;
  final ld = lead['dRel'] == null ? null : _leadDRel(lead);
  final ly = _num(lead['yRel']) ?? 0.0;
  if (ld == null) return false;
  return (ld - d).abs() < 2.5 && (ly - y).abs() < 1.2;
}

/// Class label from a track map: string type/label/class/archetype, or int cls.
String trackClassLabel(Map<String, dynamic> t, {String fallback = 'CAR'}) {
  final cls = t['cls'];
  if (cls is num) return yoloClassName(cls.toInt());
  for (final key in ['label', 'class', 'type', 'archetype']) {
    final v = t[key];
    if (v is String && v.trim().isNotEmpty) return normalizeClassName(v);
    if (v is num) return yoloClassName(v.toInt());
  }
  if (cls is String && cls.trim().isNotEmpty) return normalizeClassName(cls);
  return fallback;
}

String normalizeClassName(String s) {
  switch (s.trim().toLowerCase()) {
    case 'sedan':
    case 'car':
      return 'CAR';
    case 'suv':
      return 'SUV';
    case 'pickup':
    case 'truck':
      return 'TRUCK';
    case 'semi':
      return 'SEMI';
    case 'motorcycle':
    case 'motorbike':
      return 'MOTO';
    case 'pedestrian':
    case 'person':
      return 'PED';
    case 'unknown':
      return 'CAR';
    default:
      return s.trim().toUpperCase();
  }
}

/// Jetson YOLO sidecar integer class map.
String yoloClassName(int cls) => switch (cls) {
      1 => 'CAR',
      2 => 'SUV',
      3 => 'TRUCK',
      4 => 'SEMI',
      5 => 'MOTO',
      6 => 'PED',
      _ => 'CAR',
    };

/// Match a radar [track] to the best unused [YoloObject] (conf >= 0.35):
/// 1. Exact track id match (o.id == track.id).
/// 2. Spatial projection match in normalized [0..1] road-camera coords (u, v):
///    horizontal span [x1 - tol, x2 + tol] contains u and bottom edge y2
///    is closest to v (within 0.18).
/// Returns the matched index in [yoloObjects], or -1 if unmatched.
int matchYoloObjectForTrack({
  required int trackId,
  required (double, double)? projectedUv,
  required List<YoloObject> yoloObjects,
  required Set<int> usedIndices,
  double minConf = 0.35,
}) {
  // 1. Exact ID match
  for (var i = 0; i < yoloObjects.length; i++) {
    if (usedIndices.contains(i)) continue;
    final o = yoloObjects[i];
    if (o.conf < minConf) continue;
    if (o.id == trackId) return i;
  }

  // 2. Spatial projection match
  if (projectedUv == null) return -1;
  final (u, v) = projectedUv;
  var bestIdx = -1;
  var bestScore = double.infinity;

  for (var i = 0; i < yoloObjects.length; i++) {
    if (usedIndices.contains(i)) continue;
    final o = yoloObjects[i];
    if (o.conf < minConf || o.box.length < 4) continue;
    final x1 = math.min(o.box[0], o.box[2]);
    final x2 = math.max(o.box[0], o.box[2]);
    final y2 = math.max(o.box[1], o.box[3]);
    final boxW = (x2 - x1).abs();
    final tol = 0.04 + boxW * 0.20;
    if (u < x1 - tol || u > x2 + tol) continue;
    final dy = (y2 - v).abs();
    if (dy > 0.18) continue;
    final cx = (x1 + x2) * 0.5;
    final score = dy + 0.55 * (cx - u).abs() - 0.04 * o.conf;
    if (score < bestScore) {
      bestScore = score;
      bestIdx = i;
    }
  }
  return bestIdx;
}

class VectorSceneInterpolator {
  static const double omega = 12.0;
  static const double fadeSeconds = 0.35;
  static const double wrapM = 100000.0;

  final _vEgo = _Spring(0);
  final _aEgo = _Spring(0);
  final _steer = _Spring(0);
  final _latG = _Spring(0);
  final _brake = _Spring(0);
  final _turnLaneAlpha = _Spring(0);
  final _curv = _Spring(0);

  final Map<int, SmoothedTrack> _tracks = {};
  double distanceTravelledM = 0;
  double timeS = 0;
  VectorSceneSnapshot? _last;

  static const double boxSnapTauS = 0.07;

  VectorSceneSnapshot get snapshot => _last ?? _build(const [], const {});

  VectorSceneSnapshot step(
    UIState s,
    double dtSeconds, {
    (double, double)? Function(double dRel, double yRel)? projectToNormalizedCam,
    int? nowMs,
  }) {
    var dt = dtSeconds;
    if (!dt.isFinite || dt < 0) dt = 0;
    if (dt > 0.1) dt = 0.1;
    timeS += dt;

    _vEgo.step(s.vEgo, omega, dt);
    _aEgo.step(s.aEgo, omega, dt);
    _steer.step(s.steeringAngleDeg, omega, dt);
    _latG.step(s.lateralG, omega, dt);
    _brake.step(brakeIntensityTarget(s), omega, dt);
    final ng = s.navGuided;
    final wantTurnLanes = ng.maneuverDistance > 0 &&
        ng.maneuverDistance <= 400.0 &&
        (ng.lanes.isNotEmpty ||
            ng.lanePrepActive ||
            (ng.enabled && ng.maneuverDirection != NavManeuverDirection.none));
    _turnLaneAlpha.step(wantTurnLanes ? 1.0 : 0.0, 9.0, dt);
    _curv.step(_pathCurvature(s), omega * 0.8, dt);

    distanceTravelledM += math.max(0.0, _vEgo.x) * dt;
    if (distanceTravelledM > wrapM) distanceTravelledM -= wrapM;

    final filteredOut = <int>{};
    final raw = collectRawTracks(s, filteredOut: filteredOut);
    for (final t in _tracks.values) {
      t.seen = false;
    }
    for (final r in raw) {
      final existing = _tracks[r.id];
      if (existing == null) {
        _tracks[r.id] = SmoothedTrack(
          id: r.id,
          dRel: r.dRel,
          yRel: r.yRel,
          vRel: r.vRel,
          aRel: r.aRel,
          label: r.label,
          confidence: r.confidence,
          isLead: r.isLead,
          stationary: r.stationary,
        );
        continue;
      }
      final t = existing;
      t.seen = true;
      // Re-acquire after a full fade: snap instead of gliding from old spot.
      if (t.alpha <= 0.001) {
        t._d.primed = false;
        t._y.primed = false;
        t._v.primed = false;
        t._prevY = r.yRel;
      }
      t._d.step(r.dRel, omega, dt);
      t._y.step(r.yRel, omega, dt);
      t._v.step(r.vRel, omega, dt);
      t.dRel = t._d.x;
      if (dt > 0) {
        final inst = (t._y.x - t._prevY) / dt;
        t._latVelRaw += (inst - t._latVelRaw) * (1 - math.exp(-dt / 0.25));
      }
      t._prevY = t._y.x;
      t.yRel = t._y.x;
      t.vRel = t._v.x;
      t.aRel = r.aRel;
      t.lateralVel = t._latVelRaw.clamp(-4.0, 4.0);
      t.label = r.label;
      t.confidence = r.confidence;
      t.isLead = r.isLead;
      t.stationary = r.stationary;
    }

    // Associate fresh jetlinkDetections (<= 600 ms) by ID first, then by
    // normalized screen-space projection proximity, with tau = 0.07 s smoothing.
    final yoloFresh = s.isYoloFresh(nowMs: nowMs);
    final activeYolo = yoloFresh ? s.yoloObjects : const <YoloObject>[];
    final usedYolo = <int>{};

    if (activeYolo.isNotEmpty) {
      // Match leads first, then closest tracks.
      final seenTracks = _tracks.values.where((t) => t.seen).toList()
        ..sort((a, b) {
          if (a.isLead != b.isLead) return a.isLead ? -1 : 1;
          return a.dRel.compareTo(b.dRel);
        });
      final lerpAlpha =
          dt <= 0 ? 1.0 : (1.0 - math.exp(-dt / boxSnapTauS)).clamp(0.0, 1.0);

      for (final t in seenTracks) {
        final uv = projectToNormalizedCam?.call(t.dRel, t.yRel);
        final idx = matchYoloObjectForTrack(
          trackId: t.id,
          projectedUv: uv,
          yoloObjects: activeYolo,
          usedIndices: usedYolo,
        );
        if (idx >= 0) {
          usedYolo.add(idx);
          final o = activeYolo[idx];
          t.snappedCls = o.cls;
          t.label = yoloClassName(o.cls);
          final prev = t.snappedBox;
          if (prev == null || prev.length < 4 || lerpAlpha >= 0.999) {
            t.snappedBox = List<double>.from(o.box);
          } else {
            t.snappedBox = [
              prev[0] + (o.box[0] - prev[0]) * lerpAlpha,
              prev[1] + (o.box[1] - prev[1]) * lerpAlpha,
              prev[2] + (o.box[2] - prev[2]) * lerpAlpha,
              prev[3] + (o.box[3] - prev[3]) * lerpAlpha,
            ];
          }
        } else {
          t.snappedBox = null;
          t.snappedCls = null;
        }
      }
    } else {
      for (final t in _tracks.values) {
        t.snappedBox = null;
        t.snappedCls = null;
      }
    }

    // Clutter removed by the filter disappears at once (no fade-out ghost).
    for (final id in filteredOut) {
      final t = _tracks[id];
      if (t != null && !t.seen) _tracks.remove(id);
    }

    final fadeStep = dt / fadeSeconds;
    final remove = <int>[];
    _tracks.forEach((id, t) {
      if (t.seen) {
        // dt == 0 is the initial prime step: show immediately.
        t.alpha = dt == 0 ? 1.0 : math.min(1.0, t.alpha + fadeStep);
      } else {
        t.alpha -= fadeStep;
        if (t.alpha <= 0) remove.add(id);
      }
    });
    for (final id in remove) {
      _tracks.remove(id);
    }

    _last = _build(activeYolo, usedYolo);
    return _last!;
  }

  VectorSceneSnapshot _build(List<YoloObject> objs, Set<int> matchedIndices) {
    final tracks = _tracks.values.where((t) => t.alpha > 0.01).toList()
      ..sort((a, b) => b.dRel.compareTo(a.dRel));
    return VectorSceneSnapshot(
      vEgo: _vEgo.x,
      aEgo: _aEgo.x,
      steeringAngleDeg: _steer.x,
      lateralG: _latG.x,
      brakeIntensity: _brake.x.clamp(0.0, 1.0),
      pathCurvature: _curv.x,
      distanceTravelledM: distanceTravelledM,
      timeS: timeS,
      tracks: tracks,
      yoloObjects: objs,
      matchedYoloIndices: Set<int>.unmodifiable(matchedIndices),
    );
  }

  static double _pathCurvature(UIState s) {
    final xs = s.pathX, ys = s.pathY;
    final n = math.min(xs.length, ys.length);
    if (n < 3) return 0;
    // heading change between ~8 m and ~30 m ahead over distance
    int idxAt(double d) {
      var idx = 0;
      for (var i = 0; i < n; i++) {
        if (xs[i] <= d) idx = i;
      }
      return idx;
    }

    final i0 = idxAt(6), i1 = idxAt(18), i2 = idxAt(32);
    if (i1 <= i0 || i2 <= i1) return 0;
    final h1 = math.atan2(ys[i1] - ys[i0], xs[i1] - xs[i0]);
    final h2 = math.atan2(ys[i2] - ys[i1], xs[i2] - xs[i1]);
    var dh = h2 - h1;
    while (dh > math.pi) {
      dh -= 2 * math.pi;
    }
    while (dh < -math.pi) {
      dh += 2 * math.pi;
    }
    final ds = math.max(1.0, xs[i2] - xs[i0]);
    return dh / ds;
  }
}
