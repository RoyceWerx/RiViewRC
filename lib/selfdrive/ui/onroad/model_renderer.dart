// model renderer — path, lane lines, road edges, lead indicators
// ported from openpilot selfdrive/ui/onroad/model_renderer.py
//
// CustomPainter that projects 3D model data to 2D screen space
// using the calibrated car-space transform matrix.
// no 3D engine — just matrix math and canvas paths.

import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/selfdrive/ui/onroad/intent_pill.dart';
import 'package:flutter/scheduler.dart';
import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/adaptive_ar.dart';
import 'package:opview/selfdrive/ui/onroad/ar_path_shader.dart';
import 'package:opview/selfdrive/ui/onroad/motion_interpolator.dart';
import 'package:opview/services/stereo_chimes.dart';

// -- constants (model_renderer.py:14-16) --

const clipMargin = 500.0;
const minDrawDistance = 10.0;
const maxDrawDistance = 100.0;

// path gradient colors (model_renderer.py:18-28)
const throttleColors = [
  Color.fromARGB(102, 13, 248, 122),
  Color.fromARGB(89, 114, 255, 92),
  Color.fromARGB(0, 114, 255, 92),
];
const noThrottleColors = [
  Color.fromARGB(102, 242, 242, 242),
  Color.fromARGB(89, 242, 242, 242),
  Color.fromARGB(0, 242, 242, 242),
];

// nav-guided turn-intent path tint (Tesla FSD-inspired blue hierarchy)
const navIntentColors = [
  Color.fromARGB(130, 47, 160, 255),
  Color.fromARGB(100, 80, 190, 255),
  Color.fromARGB(0, 80, 190, 255),
];

// lead indicator colors (model_renderer.py:308-309)
const _leadGlowColor = Color.fromARGB(255, 218, 202, 37);
const _leadChevronBase = Color.fromARGB(255, 201, 34, 49);

// -- data classes --

class LeadVehicle {
  List<Offset> glow;
  List<Offset> chevron;
  int fillAlpha;

  LeadVehicle() : glow = [], chevron = [], fillAlpha = 0;
}

// -- the painter --

/// Computed geometry & color parameters for the perspective-flat asphalt
/// slowdown / stop-line floor bar projected along the live AR path ribbon.
class AsphaltSlowdownBarSpec {
  final double distanceM;
  final double? targetSpeedMs; // null => STOP (stopped/slow lead)
  final bool tight;
  final double tightness; // 0..1 smooth blend from normal -> tight
  final bool chronosFallback;

  const AsphaltSlowdownBarSpec({
    required this.distanceM,
    required this.targetSpeedMs,
    required this.tight,
    required this.tightness,
    required this.chronosFallback,
  });

  /// Core bar color before alpha modulation (never strobes/flashes).
  Color get coreColor {
    final normal =
        chronosFallback ? const Color(0xFFF59E0B) : const Color(0xFF22D3EE);
    if (tightness <= 0.01) return normal;
    final warm = Color.lerp(
      const Color(0xFFF59E0B),
      const Color(0xFFFF5A36),
      tightness,
    )!;
    return Color.lerp(normal, warm, tightness)!;
  }

  double get strokeWidth => 2.5 + 0.5 * tightness;

  double coreAlpha({required bool nightStealth}) =>
      nightStealth ? 0.42 : 0.90;

  double skirtAlpha({required bool nightStealth}) =>
      nightStealth ? 0.07 : 0.16;

  String labelText({required bool isMetric}) {
    final ts = targetSpeedMs;
    if (ts == null || ts <= 0.4) return 'STOP';
    if (isMetric) return '${(ts * msToKph).round()} km/h';
    return '${(ts * msToMph).round()} mph';
  }
}


// -- Perspective-flat on-asphalt Turn-Lane AR Arrows (<= 400 m) --

class TurnLaneArrowSpec {
  final List<NavLaneHint> lanes;
  final double distanceM;
  final double distanceFade; // 0..1 smooth distance envelope
  final bool chronosFallback;

  const TurnLaneArrowSpec({
    required this.lanes,
    required this.distanceM,
    required this.distanceFade,
    required this.chronosFallback,
  });

  Color get activeColor =>
      chronosFallback ? const Color(0xFFF59E0B) : const Color(0xFF22D3EE);

  double activeAlpha({required bool nightStealth}) =>
      nightStealth ? 0.42 : 0.90;

  double inactiveAlpha({required bool nightStealth}) =>
      nightStealth ? 0.16 : 0.28;
}

/// Pure helper computing on-asphalt turn-lane AR arrows within 400 m of an
/// intersection or exit. Falls back to a clean 3-lane row from navGuided
/// maneuverDirection when navInstruction.lanes is empty.
TurnLaneArrowSpec? computeTurnLaneArrowSpec(UIState state) {
  final ng = state.navGuided;
  final d = ng.maneuverDistance;
  if (d <= 0.0 || d > 400.0) return null;

  List<NavLaneHint> lanes = ng.lanes;
  if (lanes.isEmpty) {
    final hasDir = ng.maneuverDirection != NavManeuverDirection.none;
    if (!ng.lanePrepActive && !(ng.enabled && hasDir)) return null;
    if (!hasDir) return null;
    if (ng.maneuverDirection == NavManeuverDirection.right) {
      lanes = const [
        NavLaneHint(directions: [NavLaneArrow.straight], active: false),
        NavLaneHint(directions: [NavLaneArrow.straight], active: false),
        NavLaneHint(directions: [NavLaneArrow.right], active: true),
      ];
    } else {
      lanes = const [
        NavLaneHint(directions: [NavLaneArrow.left], active: true),
        NavLaneHint(directions: [NavLaneArrow.straight], active: false),
        NavLaneHint(directions: [NavLaneArrow.straight], active: false),
      ];
    }
  }

  // Smooth fade-in from 400 -> 300 m, full visibility 25..300 m, fade-out < 18 m.
  final farFade = ((400.0 - d) / 100.0).clamp(0.25, 1.0);
  final nearFade = (d / 18.0).clamp(0.0, 1.0);
  final fade = (farFade * nearFade).clamp(0.0, 1.0);
  if (fade <= 0.02) return null;

  final chronos = state.jetlink.present &&
      state.jetlink.fallbackActive &&
      !state.jetlink.bigActive;

  return TurnLaneArrowSpec(
    lanes: lanes,
    distanceM: d,
    distanceFade: fade,
    chronosFallback: chronos,
  );
}

// -- Armed Launch in Drive at 0 mph / Brake Hold --

enum ArmedLaunchStatus { none, readyClear, holdVehicle, holdPedestrian }

class ArmedLaunchSpec {
  final ArmedLaunchStatus status;
  final bool chronosFallback;
  final double? obstacleDistanceM;

  const ArmedLaunchSpec({
    required this.status,
    required this.chronosFallback,
    this.obstacleDistanceM,
  });

  bool get isClear => status == ArmedLaunchStatus.readyClear;
  bool get isHeld =>
      status == ArmedLaunchStatus.holdVehicle ||
      status == ArmedLaunchStatus.holdPedestrian;

  Color get color {
    if (isHeld) return const Color(0xFFF59E0B);
    return chronosFallback
        ? const Color(0xFFF59E0B)
        : const Color(0xFF22D3EE);
  }

  double coreAlpha({required bool nightStealth}) =>
      nightStealth ? 0.42 : 0.88;
}

/// Pure Level-2 safety helper for Armed Launch in Drive at 0 mph / Brake Hold.
/// Suppresses teal launch chevron and shifts to amber hold whenever radarTracks,
/// leadOne, or fresh jetlinkDetections sees a pedestrian or vehicle ahead.
ArmedLaunchSpec? computeArmedLaunchSpec(UIState state) {
  final gear = state.gearShifter.toLowerCase();
  if (gear == 'park' || gear == 'reverse') return null;
  if (state.vEgo >= 0.35) return null;

  final hasRoute = state.activeDestination != null || state.navGuided.enabled;
  if (!hasRoute) return null;

  final chronos = state.jetlink.present &&
      state.jetlink.fallbackActive &&
      !state.jetlink.bigActive;

  // 1. Check fresh YOLO detections for pedestrian / cyclist / crossing vehicle in forward corridor.
  if (state.isYoloFresh()) {
    for (final o in state.yoloObjects) {
      if (o.conf < 0.35 || o.box.length < 4) continue;
      final cx = 0.5 * (o.box[0] + o.box[2]);
      final bottomY = o.box[3];
      final inCorridor = cx >= 0.24 && cx <= 0.76 && bottomY >= 0.46;
      if (!inCorridor) continue;
      if (o.cls == 6 || o.cls == 5) {
        return ArmedLaunchSpec(
          status: ArmedLaunchStatus.holdPedestrian,
          chronosFallback: chronos,
        );
      }
      if (o.cls >= 1 && o.cls <= 4 && bottomY >= 0.56) {
        return ArmedLaunchSpec(
          status: ArmedLaunchStatus.holdVehicle,
          chronosFallback: chronos,
        );
      }
    }
  }

  // 2. Check leadOne within 12 m ahead.
  final lead = state.leadOne;
  if (lead != null && leadIsPresent(lead)) {
    final d = (lead['dRel'] as num?)?.toDouble() ?? 999.0;
    final y = (lead['yRel'] as num?)?.toDouble() ?? 0.0;
    if (d > 0.0 && d < 12.0 && y.abs() < 2.5) {
      return ArmedLaunchSpec(
        status: ArmedLaunchStatus.holdVehicle,
        chronosFallback: chronos,
        obstacleDistanceM: d,
      );
    }
  }

  // 3. Check radarTracks / liveTracks within 12 m ahead in ego corridor.
  for (final tr in state.liveTracks) {
    final d = (tr['dRel'] as num?)?.toDouble() ?? 999.0;
    final y = (tr['yRel'] as num?)?.toDouble() ?? 999.0;
    if (d > 0.2 && d < 12.0 && y.abs() < 2.5) {
      return ArmedLaunchSpec(
        status: ArmedLaunchStatus.holdVehicle,
        chronosFallback: chronos,
        obstacleDistanceM: d,
      );
    }
  }

  return ArmedLaunchSpec(
    status: ArmedLaunchStatus.readyClear,
    chronosFallback: chronos,
  );
}

/// Median real Dec 29 R1S human turn-in onset: 31.7 m before the nav
/// `maneuverDistance == 0` reference (peak yaw ~8.9 m before it). The asphalt
/// slowdown floor bar is anchored on that turn-in onset instead of the
/// maneuver reference point. Visual projection anchor only — raw
/// `maneuverDistance` values and text readouts are never modified.
const double kSlowdownTurnInLeadM = 32.0;

/// Nearest ground distance the floor bar is ever projected at (in front of
/// the bumper, safely ahead of the camera so z > 0 always holds).
const double kSlowdownBarNearM = 5.0;

/// Farthest ground distance the floor bar is projected at.
const double kSlowdownBarFarM = 95.0;

/// Visual anchor distance (m ahead of the camera) for the nav-guided asphalt
/// slowdown bar: `maneuverDistance - 32 m`, clamped to
/// [kSlowdownBarNearM, kSlowdownBarFarM]. Once `maneuverDistance <= 37 m`
/// (turn-in onset reached or passed) the bar rests at the 5 m near-bumper
/// threshold; the clamp is continuous, so there is no snap at the boundary.
double asphaltSlowdownNavAnchorM(double maneuverDistanceM) {
  if (!maneuverDistanceM.isFinite) return kSlowdownBarNearM;
  return (maneuverDistanceM - kSlowdownTurnInLeadM)
      .clamp(kSlowdownBarNearM, kSlowdownBarFarM)
      .toDouble();
}

/// Pure helper deciding when and where to project the asphalt slowdown /
/// stop-line floor bar onto the real road surface.
AsphaltSlowdownBarSpec? computeSlowdownBarSpec(UIState state) {
  final ng = state.navGuided;
  final chronos = state.jetlink.present &&
      state.jetlink.fallbackActive &&
      !state.jetlink.bigActive;

  double? navDist;
  // Unshifted nav anchor, used only to decide nav-vs-lead priority exactly as
  // before the -32 m visual shift (a closer braking lead still wins).
  double? navPriorityDist;
  double? navTargetMs;
  if (ng.active &&
      ng.targetSpeedMs > 0 &&
      state.vEgo > ng.targetSpeedMs + 0.9 &&
      ng.maneuverDistance > 0 &&
      ng.maneuverDistance <= 120.0) {
    // Anchor on the calibrated turn-in onset (maneuverDistance - 32 m).
    navDist = asphaltSlowdownNavAnchorM(ng.maneuverDistance);
    navPriorityDist = ng.maneuverDistance.clamp(5.0, 95.0);
    navTargetMs = ng.targetSpeedMs;
  }

  double? leadDist;
  double? leadTargetMs;
  double leadTtc = double.infinity;
  final l1 = state.leadOne;
  if (l1 != null && leadIsPresent(l1)) {
    final rawD = (l1['dRel'] as num?)?.toDouble() ?? 999.0;
    final fromRadar = l1.containsKey('present') || l1.containsKey('radar');
    final dCam = rawD + (fromRadar ? kRadarToCamera : 0.0);
    final vRel = (l1['vRel'] as num?)?.toDouble() ?? 0.0;
    if (dCam <= 65.0 &&
        state.vEgo > 2.5 &&
        (state.aEgo < -0.6 || vRel < -2.0)) {
      leadDist = (dCam - 2.5).clamp(4.0, 65.0);
      final leadAbsV = max(0.0, state.vEgo + vRel);
      leadTargetMs = leadAbsV < 1.5 ? null : leadAbsV;
      if (vRel < -0.1) leadTtc = dCam / (-vRel);
    }
  }

  if (navDist == null && leadDist == null) return null;

  final bool useLead =
      leadDist != null && (navPriorityDist == null || leadDist < navPriorityDist);
  final dist = useLead ? leadDist : navDist!;
  final targetMs = useLead ? leadTargetMs : navTargetMs;

  // Tight closing rate: aEgo < -1.8 m/s^2 or TTC < 2.2 s (smooth blend, no strobe)
  final decelTight = ((-state.aEgo - 1.2) / 1.2).clamp(0.0, 1.0);
  final ttcTight =
      leadTtc.isFinite ? ((3.2 - leadTtc) / 1.4).clamp(0.0, 1.0) : 0.0;
  final tightness = max(decelTight, ttcTight);
  final tight = state.aEgo < -1.8 || leadTtc < 2.2;

  return AsphaltSlowdownBarSpec(
    distanceM: dist,
    targetSpeedMs: targetMs,
    tight: tight,
    tightness: tightness,
    chronosFallback: chronos,
  );
}

class ModelRendererPainter extends CustomPainter {
  final UIState state;
  final List<List<double>> carSpaceTransform;
  final Rect contentRect;
  final int _version;

  /// 60 FPS smoothed scene. When null, raw [state] values are used.
  final VectorSceneSnapshot? snapshot;
  final bool nightStealth;

  /// AR: Minimal density hides adjacent-lane badges and chevrons.
  final bool arMinimal;

  /// Camera-First AR overlays (tracks, chevrons, curb glow, BSM edges...).
  final bool arEnabled;

  /// Per-frame Calm-Highway / Sharp-Intersection Adaptive AR multipliers.
  final AdaptiveArSnapshot adaptiveAr;
  final double bottomInset;

  /// Video frame size used for BoxFit.cover mapping of normalized YOLO boxes.
  final Size videoFrameSize;

  /// Level 2 safety: when live WebRTC video is stalled > 600 ms, suppress all
  /// live AR overlays so nothing is ever projected onto a frozen road frame.
  final bool videoStale;

  /// Enable Impeller GLSL FragmentProgram for the AR path ribbon when loaded.
  final bool useGpuPathShader;

  ModelRendererPainter({
    required this.state,
    required this.carSpaceTransform,
    required this.contentRect,
    this.snapshot,
    this.nightStealth = false,
    this.arMinimal = false,
    this.arEnabled = true,
    this.adaptiveAr = AdaptiveArSnapshot.full,
    this.bottomInset = 0,
    this.videoFrameSize = const Size(1920, 1080),
    this.videoStale = false,
    this.useGpuPathShader = true,
    super.repaint,
  }) : _version = state.version;

  // working data — rebuilt each paint
  late Rect _clipRegion;
  late double _pathOffsetZ;

  // reusable working lists — cleared and refilled each call to avoid allocations
  final _leftScreen = <Offset>[];
  final _rightScreen = <Offset>[];
  final _expColors = <Color>[];
  final _expStops = <double>[];

  @override
  void paint(Canvas canvas, Size size) {
    // Level 2 Safety: never project AR overlays onto a frozen/stale video frame.
    if (videoStale) return;
    if (state.pathX.isEmpty) return;
    if (state.rpyCalib.isEmpty) return;
    if (_isZeroTransform()) return;

    _clipRegion = contentRect.inflate(clipMargin);
    _pathOffsetZ = state.calibHeight.isNotEmpty ? state.calibHeight[0] : heightInit;

    // max draw distance from path end
    final pathX = state.pathX;
    var maxDist = pathX.last.clamp(minDrawDistance, maxDrawDistance);
    final maxIdx = _getPathLengthIdx(state.laneLineX[0], maxDist);

    // project lane lines
    final laneLinePolys = List.generate(4, (i) => _mapLineToPolygon(
      state.laneLineX[i], state.laneLineY[i], state.laneLineZ[i],
      0.025 * state.laneLineProbs[i].clamp(0.0, 1.0), 0.0, maxIdx, maxDist,
    ));

    // project road edges
    final roadEdgePolys = List.generate(2, (i) => _mapLineToPolygon(
      state.roadEdgeX[i], state.roadEdgeY[i], state.roadEdgeZ[i],
      0.025, 0.0, maxIdx, maxDist,
    ));

    // project path (shorten for lead vehicle)
    if (state.leadOne != null && leadIsPresent(state.leadOne)) {
      final leadD = (state.leadOne!['dRel'] as num).toDouble() * 2.0;
      maxDist = (leadD - min(leadD * 0.35, 10.0)).clamp(0.0, maxDist);
    }
    final pathMaxIdx = _getPathLengthIdx(pathX, maxDist);
    final pathPoly = _mapLineToPolygon(
      pathX, state.pathY, state.pathZ,
      0.9, _pathOffsetZ, pathMaxIdx, maxDist, allowInvert: false,
    );

    // draw everything
    _drawLaneLines(canvas, laneLinePolys);
    if (arEnabled) _drawLaneGlow(canvas);
    _drawRoadEdges(canvas, roadEdgePolys);
    if (arEnabled) _drawCurbProximityGlow(canvas);
    if (arEnabled) _drawLanePrepCarpet(canvas);
    final usedGpuRibbon = _drawPath(canvas, pathPoly, size);
    if (arEnabled) {
      if (!usedGpuRibbon) {
        _drawPathFeather(canvas, pathPoly);
        _drawSlowdownFloorBar(canvas);
        if (!arMinimal) _drawFlowingChevrons(canvas);
      } else {
        // GPU shader renders ribbon, flowing chevrons, and slowdown floor bar;
        // still draw the crisp speed-target label pill if slowdown is active.
        _drawSlowdownLabelOnly(canvas);
      }
      _drawTurnLaneArrows(canvas);
      _drawArmedLaunchChevron(canvas);
      _drawArTracks(canvas, size);
      _drawYoloBoxes(canvas, size);
      _drawBlindspotEdgeGlow(canvas, size);
      _drawStateAccent(canvas, size);
    } else {
      _drawLeadIndicators(canvas, pathX);
    }
  }

  // -- drawing --

  /// draw lane lines: white, alpha from probability
  void _drawLaneLines(Canvas canvas, List<List<Offset>> laneLines) {
    for (int i = 0; i < 4; i++) {
      if (laneLines[i].isEmpty) continue;
      final alpha = (state.laneLineProbs[i].clamp(0.0, 0.7) * 255).round();
      _drawPolygon(canvas, laneLines[i], Color.fromARGB(alpha, 255, 255, 255));
    }
  }

  /// draw road edges: red, alpha from 1-std
  void _drawRoadEdges(Canvas canvas, List<List<Offset>> roadEdges) {
    for (int i = 0; i < 2; i++) {
      if (roadEdges[i].isEmpty) continue;
      final alpha = ((1.0 - state.roadEdgeStds[i]).clamp(0.0, 1.0) * 255).round();
      _drawPolygon(canvas, roadEdges[i], Color.fromARGB(alpha, 255, 0, 0));
    }
  }

  Color _scalePathFillColor(Color c) {
    final a = clampStealthAlpha(
      c.a * adaptiveAr.pathFillScale,
      kStealthCapPathFill,
      nightStealth: nightStealth,
    );
    return c.withValues(alpha: a);
  }

  /// Build GPU fragment shader uniforms for the projected AR path ribbon.
  ArPathShaderUniforms? buildPathShaderUniforms(List<Offset> pathPoly, Size size) {
    if (pathPoly.length < 3) return null;
    double topY = double.infinity;
    double bottomY = double.negativeInfinity;
    double minBottomX = double.infinity;
    double maxBottomX = double.negativeInfinity;
    for (final p in pathPoly) {
      if (p.dy < topY) topY = p.dy;
      if (p.dy > bottomY) bottomY = p.dy;
    }
    final bottomBand = bottomY - (bottomY - topY) * 0.15;
    for (final p in pathPoly) {
      if (p.dy >= bottomBand) {
        if (p.dx < minBottomX) minBottomX = p.dx;
        if (p.dx > maxBottomX) maxBottomX = p.dx;
      }
    }
    final centerX = (minBottomX.isFinite && maxBottomX.isFinite)
        ? (minBottomX + maxBottomX) * 0.5
        : size.width * 0.5;
    final halfWidth = (minBottomX.isFinite && maxBottomX.isFinite)
        ? max(24.0, (maxBottomX - minBottomX) * 0.5)
        : size.width * 0.25;

    final Color baseColor;
    if (state.navGuided.showPathHighlight) {
      baseColor = const Color.fromARGB(130, 47, 160, 255);
    } else if (state.jetlink.present && state.jetlink.fallbackActive && !state.jetlink.bigActive) {
      baseColor = const Color.fromARGB(110, 245, 158, 11); // Chronos amber
    } else if (state.status == UIStatus.engaged) {
      baseColor = const Color.fromARGB(112, 34, 211, 238); // Springbock teal
    } else {
      baseColor = const Color.fromARGB(84, 148, 163, 184); // Slate disengaged
    }

    final slowSpec = computeSlowdownBarSpec(state);
    double slowdownY = 0.0;
    bool slowdownActive = false;
    double slowdownWarmth = 0.0;
    if (slowSpec != null) {
      final idx = _getPathLengthIdx(state.pathX, slowSpec.distanceM);
      final py = idx < state.pathY.length ? state.pathY[idx] : 0.0;
      final pz = idx < state.pathZ.length ? state.pathZ[idx] : 0.0;
      final pt = _mapToScreen(slowSpec.distanceM, py, pz + _pathOffsetZ);
      if (pt != null) {
        slowdownY = pt.dy;
        slowdownActive = true;
        slowdownWarmth = slowSpec.tightness;
      }
    }

    final distM = snapshot?.distanceTravelledM ?? 0.0;
    final scrollPhase = (distM / 6.0) % 1.0;
    final alphaScale = clampStealthAlpha(
      adaptiveAr.pathFillScale,
      kStealthCapPathFill / max(0.01, baseColor.a),
      nightStealth: nightStealth,
    );

    return ArPathShaderUniforms(
      resolution: size,
      color: baseColor,
      scrollPhase: scrollPhase,
      alphaScale: alphaScale.clamp(0.0, 1.0),
      nightStealth: nightStealth,
      slowdownY: slowdownY,
      slowdownActive: slowdownActive,
      slowdownWarmth: slowdownWarmth,
      topY: topY,
      bottomY: bottomY,
      centerX: centerX,
      halfWidth: halfWidth,
    );
  }

  /// Draw path ribbon. Uses Impeller GLSL FragmentProgram when loaded, and
  /// falls back seamlessly to the Canvas gradient painter otherwise.
  /// Returns true if the GPU shader painted the ribbon/chevrons/floor bar.
  bool _drawPath(Canvas canvas, List<Offset> pathPoly, Size size) {
    if (pathPoly.isEmpty) return false;

    if (arEnabled &&
        useGpuPathShader &&
        !state.experimentalMode &&
        ArPathShaderCache.isLoaded) {
      final uniforms = buildPathShaderUniforms(pathPoly, size);
      final shader = uniforms != null
          ? ArPathShaderCache.createShader(uniforms)
          : null;
      if (shader != null) {
        final clipPath = Path()..addPolygon(pathPoly, true);
        canvas.save();
        canvas.clipPath(clipPath);
        canvas.drawRect(contentRect, Paint()..shader = shader);
        canvas.restore();
        return true;
      }
    }

    // Canvas fallback: turn / exit intent blue tint over the planned path
    if (state.navGuided.showPathHighlight) {
      final scaled = [for (final c in navIntentColors) _scalePathFillColor(c)];
      _drawGradientPolygon(canvas, pathPoly, scaled, [0.0, 0.45, 1.0]);
      return false;
    }

    if (state.experimentalMode) {
      _drawExperimentalPath(canvas, pathPoly);
      return false;
    }

    final blend = state.throttleBlend.clamp(0.0, 1.0);
    final colors = [
      for (int i = 0; i < throttleColors.length; i++)
        _scalePathFillColor(
          Color.lerp(noThrottleColors[i], throttleColors[i], blend)!,
        ),
    ];
    _drawGradientPolygon(canvas, pathPoly, colors, [0.0, 0.5, 1.0]);
    return false;
  }

  /// Draw only the crisp speed-target label pill next to the GPU-shaded slowdown bar.
  void _drawSlowdownLabelOnly(Canvas canvas) {
    final spec = computeSlowdownBarSpec(state);
    if (spec == null) return;
    final idx = _getPathLengthIdx(state.pathX, spec.distanceM);
    final py = idx < state.pathY.length ? state.pathY[idx] : 0.0;
    final pz = idx < state.pathZ.length ? state.pathZ[idx] : 0.0;
    final rightPt = _mapToScreen(spec.distanceM, py - 1.05, pz + _pathOffsetZ);
    if (rightPt == null) return;
    final label = spec.labelText(isMetric: state.isMetric);
    final alpha = clampStealthAlpha(
      spec.coreAlpha(nightStealth: nightStealth),
      kStealthCapFloorBar,
      nightStealth: nightStealth,
    );
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: spec.coreColor.withValues(alpha: alpha),
          fontSize: 13,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(rightPt.dx + 8, rightPt.dy - tp.height / 2));
  }

  /// experimental mode: HSL acceleration gradient
  void _drawExperimentalPath(Canvas canvas, List<Offset> pathPoly) {
    if (pathPoly.length < 2) return;

    final maxLen = min(pathPoly.length ~/ 2, state.accelerationX.length);
    if (maxLen < 2) {
      _drawPolygon(canvas, pathPoly, const Color.fromARGB(30, 255, 255, 255));
      return;
    }

    _expColors.clear();
    _expStops.clear();

    for (int i = 0; i < maxLen; i++) {
      final trackY = pathPoly[i].dy;
      if (trackY < contentRect.top || trackY > contentRect.bottom) continue;

      final linGradPoint = 1.0 - (trackY - contentRect.top) / contentRect.height;
      final pathHue = (60 + state.accelerationX[i] * 35).clamp(0.0, 120.0);
      final saturation = (state.accelerationX[i].abs() * 1.5).clamp(0.0, 1.0);
      final lightness = _lerp(0.95, 0.62, saturation);
      final rawAlpha = _lerp(0.4, 0.0, ((linGradPoint - 0.375) / 0.375).clamp(0.0, 1.0));
      final alpha = clampStealthAlpha(
        rawAlpha * adaptiveAr.pathFillScale,
        kStealthCapPathFill,
        nightStealth: nightStealth,
      );

      _expColors.add(_hslaToColor(pathHue, saturation, lightness, alpha));
      _expStops.add(linGradPoint);
    }

    if (_expColors.length > 1) {
      _drawGradientPolygon(canvas, pathPoly, _expColors, _expStops);
    } else {
      _drawPolygon(canvas, pathPoly, const Color.fromARGB(30, 255, 255, 255));
    }
  }

  /// draw lead vehicle indicators
  void _drawLeadIndicators(Canvas canvas, List<double> pathX) {
    final leads = [state.leadOne, state.leadTwo];
    for (final lead in leads) {
      if (!leadIsPresent(lead)) continue;

      var dRel = (lead!['dRel'] as num).toDouble();
      // cereal radarState leads are in the radar frame
      if (lead.containsKey('present') || lead.containsKey('radar')) {
        dRel += kRadarToCamera;
      }
      final vRel = (lead['vRel'] as num).toDouble();
      final yRel = (lead['yRel'] as num).toDouble();
      final idx = _getPathLengthIdx(pathX, dRel);

      final z = (idx < state.pathZ.length) ? state.pathZ[idx] : 0.0;
      final point = _mapToScreen(dRel, -yRel, z + _pathOffsetZ);
      if (point == null) continue;

      final lv = _buildLeadVehicle(dRel, vRel, point);
      _drawLeadTriangles(canvas, lv);
    }
  }

  // -- projection --

  /// project a single 3D point to screen space
  Offset? _mapToScreen(double x, double y, double z) {
    final pt = matvec3(carSpaceTransform, [x, y, z]);
    if (pt[2].abs() < 1e-6) return null;

    final sx = pt[0] / pt[2];
    final sy = pt[1] / pt[2];
    if (!_clipRegion.contains(Offset(sx, sy))) return null;

    return Offset(sx, sy);
  }

  /// convert 3D line (xyz lists) to 2D polygon (left side + right side reversed)
  /// core projection: offset left/right, project, clip, concatenate
  List<Offset> _mapLineToPolygon(
    List<double> xList, List<double> yList, List<double> zList,
    double yOff, double zOff, int maxIdx, double maxDistance, {
    bool allowInvert = true,
  }) {
    final n = min(xList.length, min(yList.length, zList.length));
    if (n == 0) return [];

    _leftScreen.clear();
    _rightScreen.clear();

    final end = min(maxIdx + 1, n);
    for (int i = 0; i < end; i++) {
      if (xList[i] < 0) continue;
      _projectPair(xList[i], yList[i], zList[i], yOff, zOff, _leftScreen, _rightScreen);
    }

    // interpolate endpoint for smooth ending
    if (maxIdx > 0 && maxIdx < n - 1) {
      final x0 = xList[maxIdx], x1 = xList[maxIdx + 1];
      if (x1 != x0) {
        final t = (maxDistance - x0) / (x1 - x0);
        _projectPair(
          maxDistance,
          yList[maxIdx] + t * (yList[maxIdx + 1] - yList[maxIdx]),
          zList[maxIdx] + t * (zList[maxIdx + 1] - zList[maxIdx]),
          yOff, zOff, _leftScreen, _rightScreen,
        );
      }
    }

    if (_leftScreen.isEmpty) return [];

    // handle Y-inversion on hills: keep only monotonically decreasing Y
    if (!allowInvert && _leftScreen.length > 1) {
      final kept = <int>[0];
      var minY = _leftScreen[0].dy;
      for (int i = 1; i < _leftScreen.length; i++) {
        if (_leftScreen[i].dy <= minY) {
          minY = _leftScreen[i].dy;
          kept.add(i);
        }
      }
      if (kept.isEmpty) return [];
      final filteredLeft = kept.map((i) => _leftScreen[i]).toList();
      final filteredRight = kept.map((i) => _rightScreen[i]).toList();
      return [...filteredLeft, ...filteredRight.reversed];
    }

    return [..._leftScreen, ..._rightScreen.reversed];
  }

  // project a point with left/right offset, append to output lists if in clip region
  // matvec3 inlined to avoid allocating List<double> per call (~462 calls/frame)
  void _projectPair(double x, double y, double z,
      double yOff, double zOff, List<Offset> leftOut, List<Offset> rightOut) {
    final t = carSpaceTransform;
    final ly = y - yOff, ry = y + yOff, oz = z + zOff;

    // left point: t @ [x, ly, oz]
    final lw = t[2][0] * x + t[2][1] * ly + t[2][2] * oz;
    if (lw.abs() < 1e-6) return;
    final lsx = (t[0][0] * x + t[0][1] * ly + t[0][2] * oz) / lw;
    final lsy = (t[1][0] * x + t[1][1] * ly + t[1][2] * oz) / lw;

    // right point: t @ [x, ry, oz]
    final rw = t[2][0] * x + t[2][1] * ry + t[2][2] * oz;
    if (rw.abs() < 1e-6) return;
    final rsx = (t[0][0] * x + t[0][1] * ry + t[0][2] * oz) / rw;
    final rsy = (t[1][0] * x + t[1][1] * ry + t[1][2] * oz) / rw;

    if (!_clipRegion.contains(Offset(lsx, lsy))) return;
    if (!_clipRegion.contains(Offset(rsx, rsy))) return;

    leftOut.add(Offset(lsx, lsy));
    rightOut.add(Offset(rsx, rsy));
  }

  // -- lead vehicle geometry (model_renderer.py:234-256) --

  LeadVehicle _buildLeadVehicle(double dRel, double vRel, Offset point) {
    final lv = LeadVehicle();

    // fill alpha: closer = more opaque, closing speed increases it
    const speedBuff = 10.0, leadBuff = 40.0;
    var fillAlpha = 0.0;
    if (dRel < leadBuff) {
      fillAlpha = 255 * (1.0 - dRel / leadBuff);
      if (vRel < 0) fillAlpha += 255 * (-vRel / speedBuff);
      fillAlpha = fillAlpha.clamp(0.0, 255.0);
    }
    lv.fillAlpha = fillAlpha.round();

    // size: bigger when closer, scaled to match stock 1080p reference
    final scale = contentRect.height / 1080.0;
    final sz = ((25 * 30) / (dRel / 3 + 30)).clamp(15.0, 30.0) * 2.35 * scale;
    final x = point.dx.clamp(0.0, contentRect.width - sz / 2);
    final y = min(point.dy, contentRect.height - sz * 0.6);

    final gxo = sz / 5, gyo = sz / 10;

    lv.glow = [
      Offset(x + sz * 1.35 + gxo, y + sz + gyo),
      Offset(x, y - gyo),
      Offset(x - sz * 1.35 - gxo, y + sz + gyo),
    ];
    lv.chevron = [
      Offset(x + sz * 1.25, y + sz),
      Offset(x, y),
      Offset(x - sz * 1.25, y + sz),
    ];

    return lv;
  }

  // -- canvas helpers --

  /// draw a filled polygon with solid color
  void _drawPolygon(Canvas canvas, List<Offset> points, Color color) {
    if (points.length < 3) return;
    final path = ui.Path()..addPolygon(points, true);
    canvas.drawPath(path, Paint()..color = color);
  }

  /// draw polygon with vertical gradient
  void _drawGradientPolygon(Canvas canvas, List<Offset> points, List<Color> colors, List<double> stops) {
    if (points.length < 3) return;

    final path = ui.Path()..addPolygon(points, true);

    // find bounding box for gradient
    var minY = double.infinity, maxY = double.negativeInfinity;
    for (final p in points) {
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }

    final shader = ui.Gradient.linear(
      Offset(0, maxY),  // bottom (gradient start = 0.0)
      Offset(0, minY),  // top (gradient end = 1.0)
      colors,
      stops,
    );

    canvas.drawPath(path, Paint()..shader = shader);
  }

  /// draw lead glow + chevron triangles
  void _drawLeadTriangles(Canvas canvas, LeadVehicle lv) {
    if (lv.glow.length < 3 || lv.chevron.length < 3) return;

    // glow: yellow
    final glowPath = ui.Path()..addPolygon(lv.glow, true);
    canvas.drawPath(glowPath, Paint()..color = _leadGlowColor);

    // chevron: red with distance-based alpha
    final chevronPath = ui.Path()..addPolygon(lv.chevron, true);
    canvas.drawPath(chevronPath, Paint()..color = _leadChevronBase.withAlpha(lv.fillAlpha));
  }

  // -- utility --

  /// find the index where posX <= distance
  int _getPathLengthIdx(List<double> posX, double distance) {
    if (posX.isEmpty) return 0;
    int idx = 0;
    for (int i = 0; i < posX.length; i++) {
      if (posX[i] <= distance) idx = i;
    }
    return idx;
  }

  /// check if transform is all zeros (not yet calibrated)
  bool _isZeroTransform() {
    for (final row in carSpaceTransform) {
      for (final v in row) {
        if (v != 0.0) return false;
      }
    }
    return true;
  }

  /// HSL+alpha to Color (model_renderer.py:412-420)
  /// h in degrees (0-360), s/l in 0-1, a in 0-1
  Color _hslaToColor(double h, double s, double l, double a) {
    return HSLColor.fromAHSL(a, h, s, l).toColor();
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  @override
  bool shouldRepaint(ModelRendererPainter oldDelegate) =>
    oldDelegate._version != _version ||
    !identical(oldDelegate.snapshot, snapshot) ||
    oldDelegate.nightStealth != nightStealth ||
    oldDelegate.arMinimal != arMinimal ||
    oldDelegate.adaptiveAr != adaptiveAr ||
    oldDelegate.arEnabled != arEnabled ||
    oldDelegate.bottomInset != bottomInset ||
    !identical(oldDelegate.carSpaceTransform, carSpaceTransform);
}

// ---------------------------------------------------------------------------
// Camera-First 60 FPS AR overlays (projected with the same carSpaceTransform)
// ---------------------------------------------------------------------------

const _arTeal = Color(0xFF2DD4BF);
const _arAmber = Color(0xFFF5B942);
const _arCrimson = Color(0xFFFF3B4E);
const _arSlate = Color(0xFF8FB4D9);
const _arCyan = Color(0xFF3DDCFF);
const _r1sHalfWidthM = 1.0;

extension _CameraArOverlays on ModelRendererPainter {
  double get _groundZ =>
      state.calibHeight.isNotEmpty ? state.calibHeight[0] : heightInit;

  double get _timeS => snapshot?.timeS ?? 0.0;

  double get _scrollM => snapshot?.distanceTravelledM ?? 0.0;

  bool get _chronos =>
      state.jetlink.present &&
      state.jetlink.fallbackActive &&
      !state.jetlink.bigActive;

  /// Path / chevron / lead accent: teal for Springbock, amber for Chronos.
  Color get _runnerAccent => _chronos ? _arAmber : _arTeal;

  double get _brakeIntensity =>
      snapshot?.brakeIntensity ?? brakeIntensityTarget(state);

  double _pulse(double hz) => 0.5 + 0.5 * sin(_timeS * hz * 2 * pi);

  /// Project a car-space point; yRight is right-positive model frame.
  Offset? _ground(double xFwd, double yRight, {double lift = 0}) =>
      _mapToScreen(xFwd, yRight, _groundZ - lift);

  double _lineYAt(List<double> xs, List<double> ys, double x) {
    final n = min(xs.length, ys.length);
    if (n == 0) return double.nan;
    if (x <= xs[0]) return ys[0];
    for (var i = 1; i < n; i++) {
      if (xs[i] >= x) {
        final dx = xs[i] - xs[i - 1];
        final t = dx.abs() < 1e-6 ? 0.0 : (x - xs[i - 1]) / dx;
        return ys[i - 1] + (ys[i] - ys[i - 1]) * t;
      }
    }
    return ys[n - 1];
  }

  double _pathYAt(double x) {
    final y = _lineYAt(state.pathX, state.pathY, x);
    return y.isNaN ? 0.0 : y;
  }

  void _strokePolyline(Canvas canvas, List<Offset> pts, Paint paint) {
    if (pts.length < 2) return;
    final path = ui.Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    canvas.drawPath(path, paint);
  }

  List<Offset> _projectLine(List<double> xs, List<double> ys, List<double> zs,
      double maxX) {
    final pts = <Offset>[];
    final n = min(xs.length, ys.length);
    for (var k = 0; k < n; k++) {
      if (xs[k] < 0 || xs[k] > maxX) continue;
      final z = k < zs.length ? zs[k] : _groundZ;
      final p = _mapToScreen(xs[k], ys[k], z);
      if (p != null) pts.add(p);
    }
    return pts;
  }

  // -- lane glow --
  void _drawLaneGlow(Canvas canvas) {
    if (nightStealth) return;
    for (var i = 0; i < 4; i++) {
      final prob = state.laneLineProbs[i].clamp(0.0, 1.0);
      if (prob < 0.3) continue;
      final pts = _projectLine(
          state.laneLineX[i], state.laneLineY[i], state.laneLineZ[i], 70);
      _strokePolyline(
        canvas,
        pts,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 7
          ..color = Colors.white.withValues(alpha: 0.10 * prob)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4)
          ..isAntiAlias = true,
      );
    }
  }


  // -- Perspective-flat On-Asphalt Turn-Lane AR Arrows (<= 400 m) --
  void _drawTurnLaneArrows(Canvas canvas) {
    final spec = computeTurnLaneArrowSpec(state);
    if (spec == null) return;
    final dampedAlpha = snapshot?.turnLaneAlpha ?? 1.0;
    final envAlpha = (spec.distanceFade * dampedAlpha * adaptiveAr.exitCarpetScale)
        .clamp(0.0, 1.0);
    if (envAlpha <= 0.02) return;

    final lanes = spec.lanes;
    final count = lanes.length;
    if (count == 0) return;

    const xBase = 18.0;
    const xTip = 25.5;
    const xMid = 22.0;
    const laneWidth = 3.3;
    final centerY = _pathYAt(xMid);
    final halfSpan = (count - 1) * 0.5;

    for (var i = 0; i < count; i++) {
      final hint = lanes[i];
      final yCenter = centerY + (i - halfSpan) * laneWidth;
      final isActive = hint.active;
      final baseColor = isActive ? spec.activeColor : _arSlate;
      final rawAlpha = isActive
          ? spec.activeAlpha(nightStealth: nightStealth)
          : spec.inactiveAlpha(nightStealth: nightStealth);
      final alpha = clampStealthAlpha(
        rawAlpha * envAlpha,
        0.45,
        nightStealth: nightStealth,
      );
      if (alpha <= 0.02) continue;

      // Subtle perspective-flat asphalt pad under active lane arrow
      if (isActive) {
        final p1 = _ground(xBase - 0.6, yCenter - 1.15);
        final p2 = _ground(xBase - 0.6, yCenter + 1.15);
        final p3 = _ground(xTip + 0.8, yCenter + 1.15);
        final p4 = _ground(xTip + 0.8, yCenter - 1.15);
        if (p1 != null && p2 != null && p3 != null && p4 != null) {
          final pad = ui.Path()..addPolygon([p1, p2, p3, p4], true);
          canvas.drawPath(
            pad,
            Paint()
              ..color = baseColor.withValues(
                alpha: clampStealthAlpha(
                  (nightStealth ? 0.10 : 0.18) * envAlpha,
                  0.18,
                  nightStealth: nightStealth,
                ),
              ),
          );
        }
      }

      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isActive ? 3.2 : 2.1
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = baseColor.withValues(alpha: alpha);

      for (final dir in hint.directions) {
        _drawSingleAsphaltLaneArrow(canvas, dir, yCenter, xBase, xMid, xTip, strokePaint);
      }
    }
  }

  void _drawSingleAsphaltLaneArrow(
    Canvas canvas,
    NavLaneArrow dir,
    double yCenter,
    double xBase,
    double xMid,
    double xTip,
    Paint paint,
  ) {
    final stemStart = _ground(xBase, yCenter);
    if (stemStart == null) return;

    switch (dir) {
      case NavLaneArrow.straight:
        final tip = _ground(xTip, yCenter);
        final hl = _ground(xTip - 2.0, yCenter - 0.72);
        final hr = _ground(xTip - 2.0, yCenter + 0.72);
        if (tip == null || hl == null || hr == null) return;
        canvas.drawLine(stemStart, tip, paint);
        canvas.drawPath(
          ui.Path()
            ..moveTo(hl.dx, hl.dy)
            ..lineTo(tip.dx, tip.dy)
            ..lineTo(hr.dx, hr.dy),
          paint,
        );
      case NavLaneArrow.left:
      case NavLaneArrow.slightLeft:
        final bend = _ground(xMid, yCenter);
        final shift = dir == NavLaneArrow.left ? -1.15 : -0.78;
        final tipX = dir == NavLaneArrow.left ? xMid + 1.4 : xTip - 0.4;
        final tip = _ground(tipX, yCenter + shift);
        final h1 = _ground(tipX + 0.9, yCenter + shift + 0.55);
        final h2 = _ground(tipX - 1.1, yCenter + shift + 0.55);
        if (bend == null || tip == null || h1 == null || h2 == null) return;
        canvas.drawPath(
          ui.Path()
            ..moveTo(stemStart.dx, stemStart.dy)
            ..lineTo(bend.dx, bend.dy)
            ..lineTo(tip.dx, tip.dy),
          paint,
        );
        canvas.drawPath(
          ui.Path()
            ..moveTo(h1.dx, h1.dy)
            ..lineTo(tip.dx, tip.dy)
            ..lineTo(h2.dx, h2.dy),
          paint,
        );
      case NavLaneArrow.right:
      case NavLaneArrow.slightRight:
        final bend = _ground(xMid, yCenter);
        final shift = dir == NavLaneArrow.right ? 1.15 : 0.78;
        final tipX = dir == NavLaneArrow.right ? xMid + 1.4 : xTip - 0.4;
        final tip = _ground(tipX, yCenter + shift);
        final h1 = _ground(tipX + 0.9, yCenter + shift - 0.55);
        final h2 = _ground(tipX - 1.1, yCenter + shift - 0.55);
        if (bend == null || tip == null || h1 == null || h2 == null) return;
        canvas.drawPath(
          ui.Path()
            ..moveTo(stemStart.dx, stemStart.dy)
            ..lineTo(bend.dx, bend.dy)
            ..lineTo(tip.dx, tip.dy),
          paint,
        );
        canvas.drawPath(
          ui.Path()
            ..moveTo(h1.dx, h1.dy)
            ..lineTo(tip.dx, tip.dy)
            ..lineTo(h2.dx, h2.dy),
          paint,
        );
      case NavLaneArrow.uturn:
        final top = _ground(xTip - 1.2, yCenter);
        final across = _ground(xTip - 1.2, yCenter - 0.95);
        final ret = _ground(xBase + 1.5, yCenter - 0.95);
        if (top == null || across == null || ret == null) return;
        canvas.drawPath(
          ui.Path()
            ..moveTo(stemStart.dx, stemStart.dy)
            ..lineTo(top.dx, top.dy)
            ..lineTo(across.dx, across.dy)
            ..lineTo(ret.dx, ret.dy),
          paint,
        );
    }
  }

  // -- Armed Launch Ready-to-Launch Chevron at 0 mph in Drive --
  void _drawArmedLaunchChevron(Canvas canvas) {
    final spec = computeArmedLaunchSpec(state);
    if (spec == null) return;

    final pulse = snapshot?.armedLaunchPulse ?? _pulse(1.15);
    final baseAlpha = clampStealthAlpha(
      spec.coreAlpha(nightStealth: nightStealth) * (0.58 + 0.42 * pulse),
      0.45,
      nightStealth: nightStealth,
    );

    if (spec.isHeld) {
      // Level 2 Safety: suppress teal launch chevron and draw calm amber hold bar.
      const xHold = 4.8;
      final yc = _pathYAt(xHold);
      final left = _ground(xHold, yc - 0.95);
      final right = _ground(xHold, yc + 0.95);
      if (left == null || right == null) return;
      canvas.drawLine(
        left,
        right,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round
          ..color = spec.color.withValues(alpha: baseAlpha),
      );
      return;
    }

    // Clear path: project 2 subtle stacked perspective-flat chevrons at 4.8 m & 6.6 m.
    for (var i = 0; i < 2; i++) {
      final xBack = 4.8 + i * 1.65;
      final xTip = xBack + 1.15;
      final yc = _pathYAt(xTip);
      final halfW = 0.82 - i * 0.08;
      final l = _ground(xBack, yc - halfW);
      final tip = _ground(xTip, yc);
      final r = _ground(xBack, yc + halfW);
      if (l == null || tip == null || r == null) continue;
      final layerAlpha = clampStealthAlpha(
        baseAlpha * (i == 0 ? 0.72 : 1.0),
        0.45,
        nightStealth: nightStealth,
      );
      final chevronPath = ui.Path()
        ..moveTo(l.dx, l.dy)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(r.dx, r.dy);
      if (!nightStealth) {
        canvas.drawPath(
          chevronPath,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7.5
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = spec.color.withValues(alpha: layerAlpha * 0.24)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
        );
      }
      canvas.drawPath(
        chevronPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = spec.color.withValues(alpha: layerAlpha),
      );
    }
  }

  // -- curb proximity --
  /// Minimum clearance (m) between the R1S flank and each road edge over the
  /// near field. Returns [left, right]; infinity when unknown.
  List<double> curbClearances() {
    final out = [double.infinity, double.infinity];
    for (var e = 0; e < 2; e++) {
      final xs = state.roadEdgeX[e], ys = state.roadEdgeY[e];
      if (xs.isEmpty || ys.isEmpty) continue;
      if (state.roadEdgeStds.length > e && state.roadEdgeStds[e] > 0.8) continue;
      var best = double.infinity;
      for (var x = 2.0; x <= 22.0; x += 2.0) {
        final y = _lineYAt(xs, ys, x);
        if (y.isNaN) continue;
        best = min(best, y.abs() - _r1sHalfWidthM);
      }
      out[e] = best;
    }
    return out;
  }

  void _drawCurbProximityGlow(Canvas canvas) {
    final clear = curbClearances();
    final blocked = state.navGuided.blockReasonKey == 'road_edge';
    for (var e = 0; e < 2; e++) {
      final c = clear[e];
      if (c >= 0.45 && !blocked) continue;
      final severity =
          blocked ? 1.0 : ((0.45 - c) / 0.45).clamp(0.0, 1.0).toDouble();
      final color = Color.lerp(_arAmber, _arCrimson, severity)!;
      final pulse = nightStealth ? 0.7 : 0.55 + 0.45 * _pulse(1.6);
      final pts = _projectLine(
          state.roadEdgeX[e], state.roadEdgeY[e], state.roadEdgeZ[e], 40);
      if (!nightStealth) {
        _strokePolyline(
          canvas,
          pts,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 14
            ..strokeCap = StrokeCap.round
            ..color = color.withValues(alpha: 0.28 * pulse)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }
      _strokePolyline(
        canvas,
        pts,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: nightStealth ? 0.55 : 0.9 * pulse),
      );
    }
  }

  // -- lane prep carpet --
  void _drawLanePrepCarpet(Canvas canvas) {
    final ng = state.navGuided;
    final inWindow = ng.enabled &&
        (ng.active ||
            ng.lanePrepActive ||
            ng.preActionS > 0.05 ||
            ng.aboutToFire ||
            ng.awaitingConfirm) &&
        ng.maneuverDirection != NavManeuverDirection.none;
    if (!inWindow) return;
    final right = ng.maneuverDirection == NavManeuverDirection.right;
    final blockedSide = right ? state.rightBlindspot : state.leftBlindspot;
    final blocked = blockedSide || ng.blockReasonKey == 'blindspot';
    final base = blocked ? Color.lerp(_arAmber, _arCrimson, 0.6)! : _arCyan;
    final pulse = blocked && !nightStealth ? 0.6 + 0.4 * _pulse(1.8) : 1.0;

    final inner = right ? 2 : 1;
    final outer = right ? 3 : 0;
    double? sideY(int idx, double x) {
      final y = _lineYAt(state.laneLineX[idx], state.laneLineY[idx], x);
      return y.isNaN ? null : y;
    }

    final aPts = <Offset>[];
    final bPts = <Offset>[];
    for (var x = 6.0; x <= 55.0; x += 2.5) {
      final pc = _pathYAt(x);
      final yi = sideY(inner, x) ?? (pc + (right ? 1.8 : -1.8));
      final yo = sideY(outer, x) ?? (pc + (right ? 5.4 : -5.4));
      final a = _ground(x, yi + (right ? 0.25 : -0.25));
      final b = _ground(x, yo + (right ? -0.25 : 0.25));
      if (a == null || b == null) continue;
      aPts.add(a);
      bPts.add(b);
    }
    if (aPts.length < 2) return;
    final poly = ui.Path()..addPolygon([...aPts, ...bPts.reversed], true);
    final alpha = (nightStealth ? 0.16 : 0.30 * pulse) * adaptiveAr.exitCarpetScale;
    canvas.drawPath(
      poly,
      Paint()
        ..shader = ui.Gradient.linear(
          aPts.first,
          aPts.last,
          [base.withValues(alpha: alpha), base.withValues(alpha: 0.0)],
        ),
    );
    if (!arMinimal) {
      const spacing = 6.0;
      final phase = _scrollM % spacing;
      for (var x = 8.0 + (spacing - phase); x < 52.0; x += spacing) {
        final pc = _pathYAt(x);
        final yi = sideY(inner, x) ?? (pc + (right ? 1.8 : -1.8));
        final yo = sideY(outer, x) ?? (pc + (right ? 5.4 : -5.4));
        final a = _ground(x, yi);
        final b = _ground(x, yo);
        if (a == null || b == null) continue;
        final fade = (1.0 - (x - 6) / 50).clamp(0.0, 1.0);
        canvas.drawLine(
          a,
          b,
          Paint()
            ..strokeWidth = 2
            ..color = base.withValues(
                alpha: (nightStealth ? 0.25 : 0.55) * fade * pulse * adaptiveAr.exitCarpetScale),
        );
      }
    }
  }

  // -- path feather + chevrons --
  void _drawPathFeather(Canvas canvas, List<Offset> pathPoly) {
    if (pathPoly.length < 3 || nightStealth) return;
    final railScale = adaptiveAr.pathEdgeRailScale;
    final path = ui.Path()..addPolygon(pathPoly, true);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..color = _runnerAccent.withValues(alpha: 0.16 * railScale)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = _runnerAccent.withValues(alpha: 0.45 * railScale),
    );
  }

  void _drawFlowingChevrons(Canvas canvas) {
    final accent = nightStealth ? const Color(0xFFB8C4CE) : _runnerAccent;
    const spacing = 7.0;
    final phase = _scrollM % spacing;
    for (var k = 0; k < 12; k++) {
      final x = 7.0 + k * spacing + (spacing - phase);
      if (x < 6 || x > 60) continue;
      final yc = _pathYAt(x);
      final yAhead = _pathYAt(x + 2.0);
      final tip = _ground(x + 1.6, yc + (yAhead - yc) * 0.8);
      final l = _ground(x - 0.6, yc - 0.75);
      final r = _ground(x - 0.6, yc + 0.75);
      if (tip == null || l == null || r == null) continue;
      final fade = (1.0 - (x - 6) / 56).clamp(0.0, 1.0);
      final p = ui.Path()
        ..moveTo(l.dx, l.dy)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(r.dx, r.dy);
      canvas.drawPath(
        p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..color = accent.withValues(
            alpha: clampStealthAlpha(
              (nightStealth ? kStealthCapChevrons : 0.75) *
                  fade *
                  adaptiveAr.chevronScale,
              kStealthCapChevrons,
              nightStealth: nightStealth,
            ),
          ),
      );
    }
  }

  // -- tracks --
  List<SmoothedTrack> _tracksForPaint() {
    final snap = snapshot;
    if (snap != null) return snap.tracks;
    final tmp = VectorSceneInterpolator()..step(state, 1.0);
    return tmp.snapshot.tracks;
  }

  Size get _effectiveVideoFrameSize =>
      state.deviceType == 'mici' ? const Size(1344, 760) : videoFrameSize;

  Rect _yoloBoxToScreenRect(List<double> box, Size size) {
    final vf = _effectiveVideoFrameSize;
    final vw = vf.width, vh = vf.height;
    final cover = max(size.width / vw, size.height / vh);
    final offX = (size.width - vw * cover) / 2;
    final offY = (size.height - vh * cover) / 2;
    final x1 = offX + box[0] * vw * cover;
    final y1 = offY + box[1] * vh * cover;
    final x2 = offX + box[2] * vw * cover;
    final y2 = offY + box[3] * vh * cover;
    return Rect.fromLTRB(min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2));
  }

  /// Perspective-flat transverse slowdown / stop-line floor bar painted on the
  /// real asphalt at the projected target-speed / braking distance.
  void _drawSlowdownFloorBar(Canvas canvas) {
    final spec = computeSlowdownBarSpec(state);
    if (spec == null) return;

    final dBar = spec.distanceM;
    final yCenter = _pathYAt(dBar);
    const halfW = 0.95;
    final pL = _ground(dBar, yCenter - halfW);
    final pR = _ground(dBar, yCenter + halfW);
    if (pL == null || pR == null) return;

    final dBack = max(2.0, dBar - 1.5);
    final yBack = _pathYAt(dBack);
    final bL = _ground(dBack, yBack - halfW);
    final bR = _ground(dBack, yBack + halfW);

    final coreColor = spec.coreColor;
    final barScale = adaptiveAr.slowdownBarScale;
    final coreA = clampStealthAlpha(
      spec.coreAlpha(nightStealth: nightStealth) * barScale,
      kStealthCapFloorBar,
      nightStealth: nightStealth,
    );
    final skirtA = clampStealthAlpha(
      spec.skirtAlpha(nightStealth: nightStealth) * barScale,
      kStealthCapFloorBar,
      nightStealth: nightStealth,
    );

    // 1.5 m perspective-flat gradient skirt fading behind the line
    if (bL != null && bR != null) {
      final skirtPath = ui.Path()
        ..moveTo(pL.dx, pL.dy)
        ..lineTo(pR.dx, pR.dy)
        ..lineTo(bR.dx, bR.dy)
        ..lineTo(bL.dx, bL.dy)
        ..close();
      final midFront = Offset((pL.dx + pR.dx) * 0.5, (pL.dy + pR.dy) * 0.5);
      final midBack = Offset((bL.dx + bR.dx) * 0.5, (bL.dy + bR.dy) * 0.5);
      canvas.drawPath(
        skirtPath,
        Paint()
          ..shader = ui.Gradient.linear(
            midFront,
            midBack,
            [
              coreColor.withValues(alpha: skirtA),
              coreColor.withValues(alpha: 0.0),
            ],
          ),
      );
    }

    // Subtle soft glow ONLY when not in Night Stealth (zero bloom at night)
    if (!nightStealth) {
      canvas.drawLine(
        pL,
        pR,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = spec.strokeWidth + 4.5
          ..strokeCap = StrokeCap.round
          ..color = coreColor.withValues(alpha: 0.22 * barScale)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
    }

    // Crisp transverse floor bar core (2.5 px normal, 3.0 px tight)
    canvas.drawLine(
      pL,
      pR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = spec.strokeWidth
        ..strokeCap = StrokeCap.round
        ..color = coreColor.withValues(alpha: coreA),
    );

    // Target speed label right-aligned on outer edge — omit if bar < 40 px wide
    final barWidthPx = (pR.dx - pL.dx).abs();
    if (barWidthPx >= 40.0) {
      final scale = (contentRect.height / 1080.0).clamp(0.65, 1.4).toDouble();
      final label = spec.labelText(isMetric: state.isMetric);
      final textAlpha = nightStealth ? 0.52 : 0.80;
      final rightPt = pR.dx >= pL.dx ? pR : pL;
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: textAlpha),
            fontSize: 12.0 * scale,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
            shadows: nightStealth
                ? null
                : const [
                    Shadow(color: Color(0xCC000000), blurRadius: 1.0, offset: Offset(0, 1)),
                    Shadow(color: Color(0xCC000000), blurRadius: 1.0, offset: Offset(1, 0)),
                  ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final tx = min(rightPt.dx + 6.0 * scale, contentRect.right - tp.width - 4.0);
      final ty = rightPt.dy - tp.height * 0.5;
      tp.paint(canvas, Offset(tx, ty));
    }
  }

  void _drawArTracks(Canvas canvas, Size size) {
    final tracks = [..._tracksForPaint()]
      ..sort((a, b) => b.dRel.compareTo(a.dRel));
    final badgeRects = <Rect>[];
    for (final t in tracks) {
      if (t.alpha <= 0.02) continue;
      if (t.dRel < 1.0 || t.dRel > 120) continue;
      if (t.isLead) {
        _drawLeadCradle(canvas, size, t, badgeRects);
      } else {
        _drawAdjacentBrackets(canvas, size, t, badgeRects);
      }
    }
  }

  Color _leadColor(SmoothedTrack t) {
    final closing = t.vRel < 0 ? -t.vRel : 0.0;
    final ttc = closing > 0.1 ? t.dRel / closing : double.infinity;
    if (ttc < 2.8 || t.vRel < -2.0) return _arCrimson;
    return _runnerAccent;
  }

  static const Color _vulnerableAmber = Color(0xFFFFB020);

  void _drawLeadCradle(
      Canvas canvas, Size size, SmoothedTrack t, List<Rect> badges) {
    final yR = -t.yRel;
    final isVulnerable =
        t.snappedCls == 5 || t.snappedCls == 6 || t.label == 'MOTO' || t.label == 'PED';
    final color = isVulnerable ? _vulnerableAmber : _leadColor(t);
    final a = t.alpha;
    final nightCap = isVulnerable ? 0.70 : 0.55;
    final coreAlpha =
        (nightStealth ? nightCap : 0.95) * a * adaptiveAr.leadCradleScale;
    final isHeavy = t.snappedCls == 3 ||
        t.snappedCls == 4 ||
        t.label == 'SEMI' ||
        t.label == 'TRUCK';

    final sb = t.snappedBox;
    if (sb != null && sb.length >= 4) {
      // Pixel-exact YOLO bumper-snapped U-cradle hugging y2 across [x1..x2]
      final rect = _yoloBoxToScreenRect(sb, size);
      final left = rect.left;
      final right = rect.right;
      final y2 = rect.bottom;
      final w = (right - left).clamp(16.0, size.width * 0.85);
      final dip = (w * 0.08).clamp(4.0, 14.0);
      final hook = (w * 0.10).clamp(5.0, 16.0);
      final pts = <Offset>[];
      pts.add(Offset(left, y2 - hook));
      for (var i = 0; i <= 16; i++) {
        final u = i / 16.0;
        final x = left + w * u;
        final curve = sin(pi * u);
        pts.add(Offset(x, y2 + dip * curve));
      }
      pts.add(Offset(right, y2 - hook));

      if (!nightStealth) {
        _strokePolyline(
          canvas,
          pts,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = isHeavy ? 10.0 : 8.5
            ..strokeCap = StrokeCap.round
            ..color = color.withValues(alpha: 0.28 * a)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
        );
      }
      _strokePolyline(
        canvas,
        pts,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isHeavy ? 3.4 : 3.0
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: coreAlpha),
      );
      final anchor = Offset(rect.center.dx, rect.top);
      _drawBadge(
        canvas,
        anchor,
        t,
        color,
        a,
        badges,
        compact: t.dRel >= 45.0,
      );
      return;
    }

    // Calibrated radar-only fallback U-cradle
    final pts = <Offset>[];
    final halfW = isHeavy ? 1.25 : 1.05;
    for (var i = 0; i <= 16; i++) {
      final th = pi * i / 16;
      final lateral = yR + halfW * cos(th);
      final fwd = t.dRel - 0.8 * sin(th);
      final p = _ground(fwd, lateral);
      if (p != null) pts.add(p);
    }
    if (pts.length >= 2) {
      if (!nightStealth) {
        _strokePolyline(
          canvas,
          pts,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 9
            ..strokeCap = StrokeCap.round
            ..color = color.withValues(alpha: 0.30 * a)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
        );
      }
      _strokePolyline(
        canvas,
        pts,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isHeavy ? 3.4 : 3.0
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: coreAlpha),
      );
    }
    final anchor = _ground(t.dRel, yR, lift: 1.7);
    if (anchor != null) {
      _drawBadge(
        canvas,
        anchor,
        t,
        color,
        a,
        badges,
        compact: t.dRel >= 45.0,
      );
    }
  }

  void _drawVulnerableArc(Canvas canvas, Rect rect, double alpha) {
    final a = (nightStealth ? 0.70 : 0.95) * alpha;
    final w = (rect.width).clamp(14.0, 260.0);
    final dip = (w * 0.14).clamp(4.0, 12.0);
    final pts = <Offset>[];
    for (var i = 0; i <= 12; i++) {
      final u = i / 12.0;
      pts.add(Offset(rect.left + w * u, rect.bottom + dip * sin(pi * u)));
    }
    _strokePolyline(
      canvas,
      pts,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = _vulnerableAmber.withValues(alpha: a),
    );
  }

  void _drawAdjacentBrackets(
      Canvas canvas, Size size, SmoothedTrack t, List<Rect> badges) {
    final yR = -t.yRel;
    final closing = t.vRel < -1.5;
    final isVulnerable =
        t.snappedCls == 5 || t.snappedCls == 6 || t.label == 'MOTO' || t.label == 'PED';
    final isHeavy = t.snappedCls == 3 ||
        t.snappedCls == 4 ||
        t.label == 'SEMI' ||
        t.label == 'TRUCK';
    final color = isVulnerable
        ? _vulnerableAmber
        : (closing ? (t.vRel < -3.0 ? _arCrimson : _arAmber) : _arSlate);
    final a =
        t.alpha * (t.dRel > 80 ? 0.6 : 1.0) * adaptiveAr.adjacentBracketScale;
    final nightCap = isVulnerable ? 0.70 : 0.35;

    final sb = t.snappedBox;
    if (sb != null && sb.length >= 4) {
      final rect = _yoloBoxToScreenRect(sb, size);
      if (isVulnerable) {
        _drawVulnerableArc(canvas, rect, a);
      } else {
        final leg = (rect.width * 0.30).clamp(5.0, 28.0).toDouble();
        final vLeg = (rect.height * 0.28).clamp(5.0, 26.0).toDouble();
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = isHeavy ? 2.6 : 2.2
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: (nightStealth ? nightCap : 0.9) * a);
        canvas.drawPath(
          ui.Path()
            ..moveTo(rect.left, rect.bottom - vLeg)
            ..lineTo(rect.left, rect.bottom)
            ..lineTo(rect.left + leg, rect.bottom),
          paint,
        );
        canvas.drawPath(
          ui.Path()
            ..moveTo(rect.right, rect.bottom - vLeg)
            ..lineTo(rect.right, rect.bottom)
            ..lineTo(rect.right - leg, rect.bottom),
          paint,
        );
      }
      final distant = t.dRel > 60;
      if (arMinimal && !closing && !isVulnerable) return;
      _drawBadge(
        canvas,
        Offset(rect.center.dx, rect.top),
        t,
        color,
        a,
        badges,
        compact: distant || !isVulnerable,
      );
      return;
    }

    final halfW = isHeavy ? 1.2 : 0.95;
    final hM = t.label == 'PED' ? 1.7 : 1.5;
    final tilt = (t.lateralVel * 0.08).clamp(-0.25, 0.25).toDouble();

    Offset? corner(double lat, double lift) =>
        _ground(t.dRel, yR + lat, lift: lift);
    final bl = corner(-halfW, 0.05);
    final br = corner(halfW, 0.05);
    final tl = corner(-halfW, hM);
    final tr = corner(halfW, hM);
    if (bl == null || br == null || tl == null || tr == null) return;

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isHeavy ? 2.6 : 2.2
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: (nightStealth ? nightCap : 0.9) * a);
    final wPx = (br.dx - bl.dx).abs();
    final leg = (wPx * 0.32).clamp(4.0, 26.0).toDouble();
    final vLeg = ((bl.dy - tl.dy).abs() * 0.35).clamp(4.0, 26.0).toDouble();

    canvas.save();
    if (tilt.abs() > 0.005) {
      final c = Offset((bl.dx + br.dx) / 2, (bl.dy + br.dy) / 2);
      canvas.translate(c.dx, c.dy);
      canvas.rotate(-tilt * 0.3);
      canvas.translate(-c.dx, -c.dy);
    }
    canvas.drawPath(
      ui.Path()
        ..moveTo(bl.dx, bl.dy - vLeg)
        ..lineTo(bl.dx, bl.dy)
        ..lineTo(bl.dx + leg, bl.dy),
      paint,
    );
    canvas.drawPath(
      ui.Path()
        ..moveTo(br.dx, br.dy - vLeg)
        ..lineTo(br.dx, br.dy)
        ..lineTo(br.dx - leg, br.dy),
      paint,
    );
    canvas.restore();

    final ring = <Offset>[];
    for (var i = 0; i <= 20; i++) {
      final th = 2 * pi * i / 20;
      final p = _ground(t.dRel + 1.6 * sin(th), yR + (halfW + 0.25) * cos(th));
      if (p != null) ring.add(p);
    }
    if (ring.length > 6) {
      _strokePolyline(
        canvas,
        ring,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = color.withValues(alpha: (nightStealth ? 0.3 : 0.5) * a),
      );
    }

    final distant = t.dRel > 60;
    if (arMinimal && !closing) return;
    final top = Offset((tl.dx + tr.dx) / 2, min(tl.dy, tr.dy));
    _drawBadge(canvas, top, t, color, a, badges, compact: distant);
  }

  String _distanceText(double dRel) {
    if (state.isMetric) return '${dRel.round()} m';
    return '${(dRel * 3.28084).round()} ft';
  }

  String _relSpeedText(double vRel) {
    final v = state.isMetric ? vRel * msToKph : vRel * msToMph;
    final r = v.round();
    final unit = state.isMetric ? 'km/h' : 'mph';
    return '${r > 0 ? '+' : ''}$r $unit';
  }

  void _drawBadge(
    Canvas canvas,
    Offset anchor,
    SmoothedTrack t,
    Color color,
    double alpha,
    List<Rect> placed, {
    required bool compact,
  }) {
    final parts = <String>[];
    if (!compact) parts.add(t.label);
    parts.add(_distanceText(t.dRel));
    if (t.vRel.abs() > 0.5) parts.add(_relSpeedText(t.vRel));
    final text = parts.join(' · ');
    final scale = (contentRect.height / 1080.0).clamp(0.6, 1.4).toDouble();
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: Colors.white
              .withValues(alpha: (nightStealth ? 0.75 : 0.95) * alpha),
          fontSize: (compact ? 13 : 15) * scale,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final padH = 7.0 * scale, padV = 3.0 * scale;
    final w = tp.width + padH * 2, h = tp.height + padV * 2;
    var rect =
        Rect.fromLTWH(anchor.dx - w / 2, anchor.dy - h - 6 * scale, w, h);
    final dx = rect.left < contentRect.left
        ? contentRect.left - rect.left
        : (rect.right > contentRect.right
            ? contentRect.right - rect.right
            : 0.0);
    rect = rect.shift(Offset(dx, 0));
    for (var tries = 0; tries < 4; tries++) {
      final hit = placed.any((r) => r.inflate(2).overlaps(rect));
      if (!hit) break;
      rect = rect.shift(Offset(0, -(h + 3)));
    }
    placed.add(rect);
    final rr = RRect.fromRectAndRadius(rect, Radius.circular(h / 2));
    canvas.drawRRect(
      rr,
      Paint()
        ..color = const Color(0xFF05080C)
            .withValues(alpha: (nightStealth ? 0.55 : 0.62) * alpha),
    );
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = color.withValues(alpha: 0.85 * alpha),
    );
    tp.paint(canvas, Offset(rect.left + padH, rect.top + padV));
  }

  // -- unmatched YOLO-only detections (normalized road-cam coords, BoxFit.cover) --
  // Never draws 4-sided boxes: vulnerable users (moto/ped) get a crisp 2.2 px
  // Warm Amber under-foot/tire arc; vehicles get subtle bottom L-brackets only.
  void _drawYoloBoxes(Canvas canvas, Size size) {
    final objs = snapshot != null
        ? snapshot!.yoloObjects
        : (state.isYoloFresh() ? state.yoloObjects : const <YoloObject>[]);
    if (objs.isEmpty) return;
    final matchedIndices = snapshot?.matchedYoloIndices ?? const <int>{};
    final trackIds = _tracksForPaint().map((t) => t.id).toSet();
    for (var i = 0; i < objs.length; i++) {
      if (matchedIndices.contains(i)) continue;
      final o = objs[i];
      if (o.conf < 0.35) continue;
      if (trackIds.contains(o.id)) continue;
      final rect = _yoloBoxToScreenRect(o.box, size);
      final isVulnerable = o.cls == 5 || o.cls == 6;
      if (isVulnerable) {
        _drawVulnerableArc(canvas, rect, 1.0);
        continue;
      }
      final isHeavy = o.cls == 3 || o.cls == 4;
      final leg = (rect.width * 0.28).clamp(4.0, 24.0).toDouble();
      final vLeg = (rect.height * 0.24).clamp(4.0, 22.0).toDouble();
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isHeavy ? 2.6 : 2.2
        ..strokeCap = StrokeCap.round
        ..color = _arSlate.withValues(alpha: nightStealth ? 0.35 : 0.85);
      canvas.drawPath(
        ui.Path()
          ..moveTo(rect.left, rect.bottom - vLeg)
          ..lineTo(rect.left, rect.bottom)
          ..lineTo(rect.left + leg, rect.bottom),
        paint,
      );
      canvas.drawPath(
        ui.Path()
          ..moveTo(rect.right, rect.bottom - vLeg)
          ..lineTo(rect.right, rect.bottom)
          ..lineTo(rect.right - leg, rect.bottom),
        paint,
      );
    }
  }

  // -- Rivian BSM edge cues --
  // Passive occupied: feathered curved arc on that vertical edge (42 dp wide,
  // 22%..82% of screen height, amber 34% at the edge -> 0 inward; 22% in Night
  // Stealth) plus a crisp 3 dp inner amber bar along the middle 30%.
  // Active conflict (blinker toward the occupied side, blockReason blindspot,
  // or an active turn/exit toward it): 64 dp crimson-amber arc pulsing at
  // 3.0 Hz (60% in Night Stealth) and the projected lane line on that side
  // solidifies to crimson.
  void _drawBlindspotEdgeGlow(Canvas canvas, Size size) {
    final scale = (contentRect.height / 1080.0).clamp(0.5, 2.0).toDouble();
    final conflict = bsmActiveConflict(state);
    final conflictSide = bsmActiveConflictSide(state);
    final ngBlocked = state.navGuided.blockReasonKey == 'blindspot';

    void side(bool left) {
      final occupied = left ? state.leftBlindspot : state.rightBlindspot;
      final sideSign = left ? -1 : 1;
      final active = conflict &&
          (occupied || ngBlocked) &&
          (conflictSide == 0 || conflictSide == sideSign ||
              (left ? state.leftBlinker : state.rightBlinker));
      if (!occupied && !active) return;

      final top = size.height * 0.22;
      final bottom = size.height * 0.82;
      final edgeX = left ? 0.0 : size.width;
      final dir = left ? 1.0 : -1.0;
      final w = (active ? 64.0 : 42.0) * scale;

      // Curved arc: quadratic bowing inward at mid-height.
      final path = ui.Path()
        ..moveTo(edgeX, top)
        ..quadraticBezierTo(edgeX + dir * w * 1.35, (top + bottom) / 2, edgeX, bottom)
        ..lineTo(edgeX, top)
        ..close();

      final pulse = active ? 0.62 + 0.38 * _pulse(3.0) : 1.0;
      final List<Color> colors;
      final List<double> stops;
      final bsmScale = adaptiveAr.bsmArcScale;
      if (active) {
        final core = clampStealthAlpha(
          (nightStealth ? kStealthCapBsmConflict : 0.72) * pulse * bsmScale,
          kStealthCapBsmConflict,
          nightStealth: nightStealth,
        );
        final mid = clampStealthAlpha(
          0.38 * pulse * bsmScale,
          kStealthCapBsmConflict,
          nightStealth: nightStealth,
        );
        colors = [
          const Color(0xFFFF3B30).withValues(alpha: core),
          const Color(0xFFF59E0B).withValues(alpha: mid),
          const Color(0xFFF59E0B).withValues(alpha: 0),
        ];
        stops = const [0.0, 0.45, 1.0];
      } else {
        final edge = clampStealthAlpha(
          (nightStealth ? 0.22 : 0.34) * bsmScale,
          kStealthCapBsmConflict,
          nightStealth: nightStealth,
        );
        colors = [
          const Color(0xFFF59E0B).withValues(alpha: edge),
          const Color(0xFFF59E0B).withValues(alpha: 0),
        ];
        stops = const [0.0, 1.0];
      }
      canvas.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(edgeX, 0),
            Offset(edgeX + dir * w, 0),
            colors,
            stops,
          )
          ..isAntiAlias = true,
      );

      // Crisp inner edge bar along the middle 30% of the screen edge.
      final barW = 3.0 * scale;
      final barTop = size.height * 0.35;
      final barBottom = size.height * 0.65;
      final barRect = left
          ? Rect.fromLTRB(0, barTop, barW, barBottom)
          : Rect.fromLTRB(size.width - barW, barTop, size.width, barBottom);
      final barColor = active
          ? const Color(0xFFFF3B30).withValues(
              alpha: clampStealthAlpha(
                (nightStealth ? kStealthCapBsmConflict : 0.95) * pulse * bsmScale,
                kStealthCapBsmConflict,
                nightStealth: nightStealth,
              ),
            )
          : const Color(0xFFF59E0B).withValues(
              alpha: clampStealthAlpha(
                (nightStealth ? kStealthCapBsmConflict : 0.92) * bsmScale,
                kStealthCapBsmConflict,
                nightStealth: nightStealth,
              ),
            );
      canvas.drawRRect(
        RRect.fromRectAndRadius(barRect, Radius.circular(barW / 2)),
        Paint()..color = barColor,
      );

      if (active) _drawBsmLaneLine(canvas, left);
    }

    side(true);
    side(false);
  }

  /// Solidify the projected ego lane line on the conflict side to crimson.
  void _drawBsmLaneLine(Canvas canvas, bool left) {
    final idx = left ? 1 : 2;
    if (idx >= state.laneLineX.length) return;
    final pts = _projectLine(
        state.laneLineX[idx], state.laneLineY[idx], state.laneLineZ[idx], 80);
    if (pts.length < 2) return;
    if (!nightStealth) {
      _strokePolyline(
        canvas,
        pts,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 10
          ..color = const Color(0xFFFF3B30).withValues(alpha: 0.45)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5)
          ..isAntiAlias = true,
      );
    }
    _strokePolyline(
      canvas,
      pts,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 3.5
        ..color = const Color(0xFFFF3B30).withValues(
          alpha: clampStealthAlpha(
            (nightStealth ? kStealthCapBsmConflict : 0.98) * adaptiveAr.bsmArcScale,
            kStealthCapBsmConflict,
            nightStealth: nightStealth,
          ),
        )
        ..isAntiAlias = true,
    );
  }

  // -- bottom state accent: regen/brake + runner --
  void _drawStateAccent(Canvas canvas, Size size) {
    final b = _brakeIntensity;
    final runner = state.jetlink.present;
    if (b < 0.03 && !runner) return;
    final y = size.height - 6 - bottomInset;
    final w = size.width * 0.28;
    final rect = Rect.fromLTWH((size.width - w) / 2, y, w, 3.5);
    final runnerColor = _chronos ? _arAmber : _arTeal;
    final color = b > 0.05
        ? Color.lerp(runnerColor, _arCrimson, b.clamp(0.0, 1.0).toDouble())!
        : runnerColor;
    final alpha =
        nightStealth ? 0.28 : (0.35 + 0.5 * b).clamp(0.0, 0.85).toDouble();
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(2)),
      Paint()
        ..shader = ui.Gradient.linear(
          rect.centerLeft,
          rect.centerRight,
          [
            color.withValues(alpha: 0),
            color.withValues(alpha: alpha),
            color.withValues(alpha: 0)
          ],
          const [0, 0.5, 1],
        ),
    );
  }
}

/// 60 FPS camera AR layer: owns the interpolator and a frame ticker, isolated
/// in a [RepaintBoundary] so video frames and AR repaints stay independent.
class CameraArModelLayer extends StatefulWidget {
  final UIState state;
  final List<List<double>> carSpaceTransform;
  final Rect contentRect;
  final bool nightStealth;
  final bool arMinimal;
  final bool adaptiveArEnabled;
  final ChimeMode chimeMode;
  final AdaptiveArController? adaptiveArController;
  final StereoChimeEngine? stereoChimeEngine;
  final ValueNotifier<double>? chromeOpacityNotifier;
  final double bottomInset;
  final bool videoStale;

  const CameraArModelLayer({
    super.key,
    required this.state,
    required this.carSpaceTransform,
    required this.contentRect,
    this.nightStealth = false,
    this.arMinimal = false,
    this.adaptiveArEnabled = true,
    this.chimeMode = ChimeMode.stereo,
    this.adaptiveArController,
    this.stereoChimeEngine,
    this.chromeOpacityNotifier,
    this.bottomInset = 0,
    this.videoStale = false,
  });

  @override
  State<CameraArModelLayer> createState() => _CameraArModelLayerState();
}

class _CameraArModelLayerState extends State<CameraArModelLayer>
    with SingleTickerProviderStateMixin {
  final VectorSceneInterpolator _interp = VectorSceneInterpolator();
  late final AdaptiveArController _ownAdaptiveAr;
  late final StereoChimeEngine _ownChimeEngine;
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  Ticker? _ticker;
  Duration _last = Duration.zero;
  VectorSceneSnapshot? _snapshot;
  AdaptiveArSnapshot _arSnapshot = AdaptiveArSnapshot.full;

  AdaptiveArController get _adaptiveAr =>
      widget.adaptiveArController ?? _ownAdaptiveAr;
  StereoChimeEngine get _chimeEngine =>
      widget.stereoChimeEngine ?? _ownChimeEngine;

  static bool get _inWidgetTest => WidgetsBinding.instance.runtimeType
      .toString()
      .contains('TestWidgetsFlutterBinding');

  /// Project radar-frame (dRel, yRel) to normalized [0..1] road-camera (u, v)
  /// so jetlinkDetections boxes can be spatially matched to radar tracks even
  /// when tracker IDs differ.
  (double, double)? _projectToNormalizedCam(double dRel, double yRel) {
    final m = widget.carSpaceTransform;
    if (m.length < 3) return null;
    final z = widget.state.calibHeight.isNotEmpty
        ? widget.state.calibHeight[0]
        : heightInit;
    final yCar = -yRel;
    final pz = m[2][0] * dRel + m[2][1] * yCar + m[2][2] * z;
    if (pz <= 1e-4) return null;
    final sx = (m[0][0] * dRel + m[0][1] * yCar + m[0][2] * z) / pz;
    final sy = (m[1][0] * dRel + m[1][1] * yCar + m[1][2] * z) / pz;

    final fullW = widget.contentRect.right + widget.contentRect.left;
    final fullH = widget.contentRect.bottom + widget.contentRect.top;
    if (fullW <= 1 || fullH <= 1) return null;
    final vf = widget.state.deviceType == 'mici'
        ? const Size(1344, 760)
        : const Size(1920, 1080);
    final cover = max(fullW / vf.width, fullH / vf.height);
    final offX = (fullW - vf.width * cover) / 2;
    final offY = (fullH - vf.height * cover) / 2;
    final u = (sx - offX) / (vf.width * cover);
    final v = (sy - offY) / (vf.height * cover);
    if (!u.isFinite || !v.isFinite) return null;
    return (u, v);
  }

  @override
  void initState() {
    super.initState();
    _ownAdaptiveAr = AdaptiveArController();
    _ownChimeEngine = StereoChimeEngine();
    if (!_inWidgetTest) {
      ArPathShaderCache.preload().then((loaded) {
        if (loaded && mounted) _frame.value++;
      });
    }
    _snapshot = _interp.step(
      widget.state,
      0,
      projectToNormalizedCam: _projectToNormalizedCam,
    );
    _arSnapshot = _adaptiveAr.step(
      widget.state,
      0,
      enabled: widget.adaptiveArEnabled,
    );
    _syncChromeOpacity();
    // A perpetual ticker would keep pumpAndSettle from ever settling in widget
    // tests; there, UIState notifications drive interpolation instead.
    if (!_inWidgetTest) {
      _ticker = createTicker(_onTick)..start();
    }
  }

  void _syncChromeOpacity() {
    final notifier = widget.chromeOpacityNotifier;
    if (notifier != null &&
        (notifier.value - _arSnapshot.chromeOpacity).abs() > 0.01) {
      notifier.value = _arSnapshot.chromeOpacity;
    }
  }

  void _onTick(Duration elapsed) {
    var dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (dt <= 0 || dt > 0.25) dt = 1 / 60;
    _snapshot = _interp.step(
      widget.state,
      dt,
      projectToNormalizedCam: _projectToNormalizedCam,
    );
    _arSnapshot = _adaptiveAr.step(
      widget.state,
      dt,
      enabled: widget.adaptiveArEnabled,
    );
    _syncChromeOpacity();
    _chimeEngine.evaluate(
      widget.state,
      dt: dt,
      mode: widget.chimeMode,
      nightStealth: widget.nightStealth,
    );
    _frame.value++;
  }

  @override
  void didUpdateWidget(CameraArModelLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_ticker == null) {
      _snapshot = _interp.step(
        widget.state,
        1 / 60,
        projectToNormalizedCam: _projectToNormalizedCam,
      );
      _arSnapshot = _adaptiveAr.step(
        widget.state,
        1 / 60,
        enabled: widget.adaptiveArEnabled,
      );
      _syncChromeOpacity();
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: const Key('camera-ar-layer'),
      child: CustomPaint(
        size: Size.infinite,
        painter: ModelRendererPainter(
          state: widget.state,
          carSpaceTransform: widget.carSpaceTransform,
          contentRect: widget.contentRect,
          snapshot: _snapshot,
          nightStealth: widget.nightStealth,
          arMinimal: widget.arMinimal,
          adaptiveAr: _arSnapshot,
          bottomInset: widget.bottomInset,
          videoStale: widget.videoStale,
          repaint: _frame,
        ),
      ),
    );
  }
}

