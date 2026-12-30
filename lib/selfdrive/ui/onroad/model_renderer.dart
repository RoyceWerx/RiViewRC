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
import 'package:opview/selfdrive/ui/onroad/motion_interpolator.dart';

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
  final double bottomInset;

  /// Video frame size used for BoxFit.cover mapping of normalized YOLO boxes.
  final Size videoFrameSize;

  ModelRendererPainter({
    required this.state,
    required this.carSpaceTransform,
    required this.contentRect,
    this.snapshot,
    this.nightStealth = false,
    this.arMinimal = false,
    this.arEnabled = true,
    this.bottomInset = 0,
    this.videoFrameSize = const Size(1920, 1080),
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
    _drawPath(canvas, pathPoly);
    if (arEnabled) {
      _drawPathFeather(canvas, pathPoly);
      if (!arMinimal) _drawFlowingChevrons(canvas);
      _drawArTracks(canvas);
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

  /// draw path: gradient from bottom to top
  void _drawPath(Canvas canvas, List<Offset> pathPoly) {
    if (pathPoly.isEmpty) return;

    // turn / exit intent: subtle blue tint over the planned path
    if (state.navGuided.showPathHighlight) {
      _drawGradientPolygon(canvas, pathPoly, navIntentColors, [0.0, 0.45, 1.0]);
      return;
    }

    if (state.experimentalMode) {
      _drawExperimentalPath(canvas, pathPoly);
      return;
    }

    final blend = state.throttleBlend.clamp(0.0, 1.0);
    final colors = [
      for (int i = 0; i < throttleColors.length; i++)
        Color.lerp(noThrottleColors[i], throttleColors[i], blend)!,
    ];
    _drawGradientPolygon(canvas, pathPoly, colors, [0.0, 0.5, 1.0]);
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
      final alpha = _lerp(0.4, 0.0, ((linGradPoint - 0.375) / 0.375).clamp(0.0, 1.0));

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
    final alpha = nightStealth ? 0.16 : 0.30 * pulse;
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
                alpha: (nightStealth ? 0.25 : 0.55) * fade * pulse),
        );
      }
    }
  }

  // -- path feather + chevrons --
  void _drawPathFeather(Canvas canvas, List<Offset> pathPoly) {
    if (pathPoly.length < 3 || nightStealth) return;
    final path = ui.Path()..addPolygon(pathPoly, true);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..color = _runnerAccent.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = _runnerAccent.withValues(alpha: 0.45),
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
          ..color =
              accent.withValues(alpha: (nightStealth ? 0.35 : 0.75) * fade),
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

  void _drawArTracks(Canvas canvas) {
    final tracks = [..._tracksForPaint()]
      ..sort((a, b) => b.dRel.compareTo(a.dRel));
    final badgeRects = <Rect>[];
    for (final t in tracks) {
      if (t.alpha <= 0.02) continue;
      if (t.dRel < 1.0 || t.dRel > 120) continue;
      if (t.isLead) {
        _drawLeadCradle(canvas, t, badgeRects);
      } else {
        _drawAdjacentBrackets(canvas, t, badgeRects);
      }
    }
  }

  Color _leadColor(SmoothedTrack t) {
    final closing = t.vRel < 0 ? -t.vRel : 0.0;
    final ttc = closing > 0.1 ? t.dRel / closing : double.infinity;
    if (ttc < 2.8 || t.vRel < -2.0) return _arCrimson;
    return _runnerAccent;
  }

  void _drawLeadCradle(Canvas canvas, SmoothedTrack t, List<Rect> badges) {
    final yR = -t.yRel;
    final color = _leadColor(t);
    final a = t.alpha;
    final pts = <Offset>[];
    const halfW = 1.05;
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
          ..strokeWidth = 3.0
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: (nightStealth ? 0.7 : 0.95) * a),
      );
    }
    final anchor = _ground(t.dRel, yR, lift: 1.7);
    if (anchor != null) {
      _drawBadge(canvas, anchor, t, color, a, badges, compact: false);
    }
  }

  void _drawAdjacentBrackets(Canvas canvas, SmoothedTrack t, List<Rect> badges) {
    final yR = -t.yRel;
    final closing = t.vRel < -1.5;
    final color = closing ? (t.vRel < -3.0 ? _arCrimson : _arAmber) : _arSlate;
    final a = t.alpha * (t.dRel > 80 ? 0.6 : 1.0);
    final halfW = t.label == 'SEMI' || t.label == 'TRUCK' ? 1.2 : 0.95;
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
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: (nightStealth ? 0.6 : 0.9) * a);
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

  // -- future YOLO boxes (normalized road-cam coords, BoxFit.cover mapped) --
  void _drawYoloBoxes(Canvas canvas, Size size) {
    final objs = snapshot?.yoloObjects ?? state.yoloObjects;
    if (objs.isEmpty) return;
    final vw = videoFrameSize.width, vh = videoFrameSize.height;
    final cover = max(size.width / vw, size.height / vh);
    final offX = (size.width - vw * cover) / 2,
        offY = (size.height - vh * cover) / 2;
    final trackIds = _tracksForPaint().map((t) => t.id).toSet();
    for (final o in objs) {
      if (o.conf < 0.35) continue;
      if (trackIds.contains(o.id)) continue;
      final x1 = offX + o.box[0] * vw * cover;
      final y1 = offY + o.box[1] * vh * cover;
      final x2 = offX + o.box[2] * vw * cover;
      final y2 = offY + o.box[3] * vh * cover;
      final rect = Rect.fromLTRB(
          min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2));
      final color = o.cls == 6 ? _arAmber : _arSlate;
      final leg = (rect.width * 0.3).clamp(4.0, 24.0).toDouble();
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = color.withValues(alpha: nightStealth ? 0.6 : 0.9);
      canvas.drawPath(
          ui.Path()
            ..moveTo(rect.left, rect.bottom - leg)
            ..lineTo(rect.left, rect.bottom)
            ..lineTo(rect.left + leg, rect.bottom),
          paint);
      canvas.drawPath(
          ui.Path()
            ..moveTo(rect.right, rect.bottom - leg)
            ..lineTo(rect.right, rect.bottom)
            ..lineTo(rect.right - leg, rect.bottom),
          paint);
      final tp = TextPainter(
        text: TextSpan(
            text: yoloClassName(o.cls),
            style: TextStyle(
                color: Colors.white.withValues(alpha: 0.9),
                fontSize: 13,
                fontWeight: FontWeight.w600)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
          canvas, Offset(rect.center.dx - tp.width / 2, rect.top - tp.height - 3));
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
      if (active) {
        final core = (nightStealth ? 0.60 : 0.72) * pulse;
        colors = [
          const Color(0xFFFF3B30).withValues(alpha: core),
          const Color(0xFFF59E0B).withValues(alpha: 0.38 * pulse),
          const Color(0xFFF59E0B).withValues(alpha: 0),
        ];
        stops = const [0.0, 0.45, 1.0];
      } else {
        final edge = nightStealth ? 0.22 : 0.34;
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
          ? const Color(0xFFFF3B30).withValues(alpha: (nightStealth ? 0.70 : 0.95) * pulse)
          : const Color(0xFFF59E0B).withValues(alpha: nightStealth ? 0.60 : 0.92);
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
        ..color = const Color(0xFFFF3B30).withValues(alpha: nightStealth ? 0.75 : 0.98)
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
  final double bottomInset;

  const CameraArModelLayer({
    super.key,
    required this.state,
    required this.carSpaceTransform,
    required this.contentRect,
    this.nightStealth = false,
    this.arMinimal = false,
    this.bottomInset = 0,
  });

  @override
  State<CameraArModelLayer> createState() => _CameraArModelLayerState();
}

class _CameraArModelLayerState extends State<CameraArModelLayer>
    with SingleTickerProviderStateMixin {
  final VectorSceneInterpolator _interp = VectorSceneInterpolator();
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  Ticker? _ticker;
  Duration _last = Duration.zero;
  VectorSceneSnapshot? _snapshot;

  static bool get _inWidgetTest => WidgetsBinding.instance.runtimeType
      .toString()
      .contains('TestWidgetsFlutterBinding');

  @override
  void initState() {
    super.initState();
    _snapshot = _interp.step(widget.state, 0);
    // A perpetual ticker would keep pumpAndSettle from ever settling in widget
    // tests; there, UIState notifications drive interpolation instead.
    if (!_inWidgetTest) {
      _ticker = createTicker(_onTick)..start();
    }
  }

  void _onTick(Duration elapsed) {
    var dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (dt <= 0 || dt > 0.25) dt = 1 / 60;
    _snapshot = _interp.step(widget.state, dt);
    _frame.value++;
  }

  @override
  void didUpdateWidget(CameraArModelLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_ticker == null) {
      _snapshot = _interp.step(widget.state, 1 / 60);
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
          bottomInset: widget.bottomInset,
          repaint: _frame,
        ),
      ),
    );
  }
}

