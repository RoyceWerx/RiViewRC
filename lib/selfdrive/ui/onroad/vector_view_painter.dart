// FSD-style 3D chase-cam vector visualization for RiViewRC.
//
// Renders a Tesla-FSD / Rivian-dark chase-cam 3D scene:
// - Matte dark perspective road (pure #000000 OLED black in Night Stealth)
// - Glowing live lane lines scaled by lane-line confidence (laneLineProbs)
// - Curved nav-guided path ribbon adapting to live/demo curvature
// - Lead + adjacent-lane vehicles in perspective
// - Left/right blind-spot edge glow
// - Chase-cam Rivian R1S silhouette with signature horizontal tail lightbar,
//   brake glow on decel, and animated amber turn blinkers

import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

class FsdVectorViewPainter extends CustomPainter {
  final UIState state;
  final double animPhase; // 0..1 continuous animation loop
  final bool nightStealth;
  final int _version;

  FsdVectorViewPainter({
    required this.state,
    required this.animPhase,
    this.nightStealth = false,
  }) : _version = state.version;

  // Chase-cam 3D projection:
  // xMeters: forward distance ahead of R1S rear bumper (0 .. 95m)
  // yMeters: lateral offset (+ right, - left) in meters
  Offset _project(Size size, double xMeters, double yMeters) {
    final horizonY = size.height * 0.34;
    final egoY = size.height * 0.84;
    final cx = size.width * 0.5;

    // Perspective depth factor: 0 at ego, approaches 1 at horizon
    final clampedX = xMeters.clamp(0.0, 100.0);
    const focal = 16.0;
    final invZ = focal / (clampedX + focal); // 1.0 at x=0, ~0.14 at x=100

    final screenY = horizonY + (egoY - horizonY) * invZ;
    // Lateral scale widens smoothly toward the bottom of the screen
    final pixelsPerMeterAtEgo = size.width * 0.088;
    final screenX = cx + yMeters * pixelsPerMeterAtEgo * invZ;
    return Offset(screenX, screenY);
  }

  double _scaleAt(double xMeters) {
    const focal = 16.0;
    return focal / (xMeters.clamp(0.0, 100.0) + focal);
  }

  @override
  void paint(Canvas canvas, Size size) {
    _drawBackdrop(canvas, size);
    _drawRoadSurface(canvas, size);
    _drawBlindspotGlow(canvas, size);
    _drawRoadEdges(canvas, size);
    _drawLaneLines(canvas, size);
    _drawPathRibbon(canvas, size);
    _drawTrafficVehicles(canvas, size);
    _drawRivianR1S(canvas, size);
  }

  void _drawBackdrop(Canvas canvas, Size size) {
    if (nightStealth) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0xFF000000),
      );
      return;
    }

    final horizonY = size.height * 0.34;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.5, 0),
          Offset(size.width * 0.5, size.height),
          const [
            Color(0xFF04070D),
            Color(0xFF0A111D),
            Color(0xFF070C15),
            Color(0xFF05080F),
          ],
          const [0.0, 0.34, 0.68, 1.0],
        ),
    );

    // Subtle Rivian-cyan horizon mist
    canvas.drawRect(
      Rect.fromLTWH(0, horizonY - 26, size.width, 64),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, horizonY - 26),
          Offset(0, horizonY + 38),
          const [
            Color(0x001D4E6E),
            Color(0x2A2AC4E0),
            Color(0x000A111D),
          ],
          const [0.0, 0.5, 1.0],
        ),
    );
  }

  void _drawRoadSurface(Canvas canvas, Size size) {
    if (nightStealth) return;

    // Perspective road deck following left/right outer road edges (fallback +-7.5m)
    final leftPts = <Offset>[];
    final rightPts = <Offset>[];
    for (int i = 0; i <= 18; i++) {
      final x = i * 5.0;
      final ly = _sampleRoadEdge(0, x, -7.4);
      final ry = _sampleRoadEdge(1, x, 7.4);
      leftPts.add(_project(size, x, ly));
      rightPts.add(_project(size, x, ry));
    }

    final deck = Path()..moveTo(leftPts.first.dx, leftPts.first.dy);
    for (final p in leftPts.skip(1)) {
      deck.lineTo(p.dx, p.dy);
    }
    for (final p in rightPts.reversed) {
      deck.lineTo(p.dx, p.dy);
    }
    deck.close();

    canvas.drawPath(
      deck,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.5, size.height * 0.34),
          Offset(size.width * 0.5, size.height * 0.9),
          const [Color(0xFF0C1320), Color(0xFF121B2B), Color(0xFF0B111C)],
          const [0.0, 0.55, 1.0],
        ),
    );

    // Subtle longitudinal motion ticks scaled by vehicle speed
    final speedFactor = (state.vEgo / 25.0).clamp(0.15, 1.6);
    final phaseShift = (animPhase * 4.0 * speedFactor) % 1.0;
    final tickPaint = Paint()
      ..color = const Color(0x18FFFFFF)
      ..strokeWidth = 1.2;

    for (int k = 0; k < 10; k++) {
      final x = (k + (1.0 - phaseShift)) * 9.0;
      if (x < 2.0 || x > 88.0) continue;
      final l = _project(size, x, _sampleRoadEdge(0, x, -6.2) * 0.78);
      final r = _project(size, x, _sampleRoadEdge(1, x, 6.2) * 0.78);
      canvas.drawLine(l, r, tickPaint);
    }
  }

  void _drawBlindspotGlow(Canvas canvas, Size size) {
    if (!state.leftBlindspot && !state.rightBlindspot) return;

    final pulse = 0.72 + 0.28 * sin(animPhase * 2 * pi * 3);

    void drawSide(bool isLeft) {
      final edgeX = isLeft ? 0.0 : size.width;
      final centerY = size.height * 0.72;
      final radius = size.width * 0.24;
      final rect = Rect.fromCircle(center: Offset(edgeX, centerY), radius: radius);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(edgeX, centerY),
            radius,
            [
              Color.fromRGBO(255, 68, 56, 0.62 * pulse),
              Color.fromRGBO(255, 140, 42, 0.24 * pulse),
              const Color(0x00FF4438),
            ],
            const [0.0, 0.45, 1.0],
          ),
      );

      // Sleek inner blind-spot warning arc beside the R1S lane
      final laneY = isLeft ? -2.35 : 2.35;
      final arcPath = Path();
      for (int i = 0; i <= 8; i++) {
        final x = 1.0 + i * 2.2;
        final p = _project(size, x, laneY);
        if (i == 0) {
          arcPath.moveTo(p.dx, p.dy);
        } else {
          arcPath.lineTo(p.dx, p.dy);
        }
      }
      canvas.drawPath(
        arcPath,
        Paint()
          ..color = Color.fromRGBO(255, 76, 60, 0.85 * pulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5.0
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
      );
    }

    if (state.leftBlindspot) drawSide(true);
    if (state.rightBlindspot) drawSide(false);
  }

  void _drawRoadEdges(Canvas canvas, Size size) {
    if (nightStealth) return;
    for (int ei = 0; ei < 2; ei++) {
      final xs = state.roadEdgeX[ei];
      final ys = state.roadEdgeY[ei];
      if (xs.length < 2 || ys.length < 2) continue;
      final n = min(xs.length, ys.length);
      final std = state.roadEdgeStds[ei];
      final alpha = (1.0 - std).clamp(0.18, 0.55);

      final path = Path();
      for (int i = 0; i < n; i++) {
        final p = _project(size, xs[i], ys[i]);
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Color.fromRGBO(110, 145, 185, alpha * 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }
  }

  void _drawLaneLines(Canvas canvas, Size size) {
    for (int li = 0; li < 4; li++) {
      final xs = state.laneLineX[li];
      final ys = state.laneLineY[li];
      if (xs.length < 2 || ys.length < 2) continue;
      final prob = state.laneLineProbs[li].clamp(0.0, 1.0);
      if (prob < 0.08) continue;

      final isEgoLane = li == 1 || li == 2;
      final n = min(xs.length, ys.length);
      final path = Path();
      for (int i = 0; i < n; i++) {
        final p = _project(size, xs[i], ys[i]);
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }

      final baseAlpha = nightStealth
          ? (isEgoLane ? prob * 0.55 : prob * 0.22)
          : (isEgoLane ? prob * 0.92 : prob * 0.48);

      final lineColor = isEgoLane
          ? Color.fromRGBO(152, 226, 255, baseAlpha)
          : Color.fromRGBO(160, 185, 212, baseAlpha);

      // Soft confidence glow on ego lane lines
      if (isEgoLane && prob > 0.45) {
        canvas.drawPath(
          path,
          Paint()
            ..color = Color.fromRGBO(61, 220, 255, baseAlpha * 0.35)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7.0 * prob
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
        );
      }

      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = isEgoLane ? (1.8 + 1.8 * prob) : 1.4
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  void _drawPathRibbon(Canvas canvas, Size size) {
    final xs = state.pathX;
    final ys = state.pathY;
    if (xs.length < 2 || ys.length < 2) return;
    final n = min(xs.length, ys.length);

    final navHighlight = state.navGuided.showPathHighlight;
    final engaged = state.enabled && state.status == UIStatus.engaged;

    // Build tapered 3D ribbon polygon
    final leftPts = <Offset>[];
    final rightPts = <Offset>[];
    final centerPts = <Offset>[];

    for (int i = 0; i < n; i++) {
      final x = xs[i];
      if (x < 0.5) continue;
      final y = ys[i];
      final halfW = navHighlight ? 0.92 : 0.82;
      leftPts.add(_project(size, x, y - halfW));
      rightPts.add(_project(size, x, y + halfW));
      centerPts.add(_project(size, x, y));
    }
    if (leftPts.length < 2) return;

    final ribbon = Path()..moveTo(leftPts.first.dx, leftPts.first.dy);
    for (final p in leftPts.skip(1)) {
      ribbon.lineTo(p.dx, p.dy);
    }
    for (final p in rightPts.reversed) {
      ribbon.lineTo(p.dx, p.dy);
    }
    ribbon.close();

    final Color nearColor;
    final Color farColor;
    final Color spineColor;
    if (navHighlight) {
      nearColor = nightStealth
          ? const Color(0xBB3DDCFF)
          : const Color(0xCC3DDCFF);
      farColor = const Color(0x182F80ED);
      spineColor = const Color(0xFF7CEBFF);
    } else if (engaged) {
      nearColor = nightStealth
          ? const Color(0x992EC4B6)
          : const Color(0xBB2EC4B6);
      farColor = const Color(0x14167F40);
      spineColor = const Color(0xFF6EF5E3);
    } else {
      nearColor = const Color(0x779AA5B1);
      farColor = const Color(0x109AA5B1);
      spineColor = const Color(0xAAB8C4D0);
    }

    canvas.drawPath(
      ribbon,
      Paint()
        ..shader = ui.Gradient.linear(
          centerPts.first,
          centerPts.last,
          [nearColor, farColor],
        ),
    );

    // Glowing center spline
    final spine = Path()..moveTo(centerPts.first.dx, centerPts.first.dy);
    for (final p in centerPts.skip(1)) {
      spine.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      spine,
      Paint()
        ..color = spineColor.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.0
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawPath(
      spine,
      Paint()
        ..color = spineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );

    // Animated forward flow chevrons along nav-guided path
    if (navHighlight && centerPts.length >= 6) {
      final chevPaint = Paint()
        ..color = const Color(0xD8FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final shift = (animPhase * 3.0) % 1.0;
      for (int c = 0; c < 4; c++) {
        final frac = ((c / 4.0) + shift * 0.25).clamp(0.08, 0.85);
        final idx = (frac * (centerPts.length - 2)).floor();
        final p = centerPts[idx];
        final pNext = centerPts[idx + 1];
        final halfSpan = (rightPts[idx].dx - leftPts[idx].dx).abs() * 0.22;
        final dir = pNext - p;
        final len = dir.distance;
        if (len < 1.0 || halfSpan < 3.0) continue;
        final ux = dir.dx / len;
        final uy = dir.dy / len;
        final nx = -uy;
        final ny = ux;
        final tip = Offset(p.dx + ux * halfSpan * 0.7, p.dy + uy * halfSpan * 0.7);
        final leftWing = Offset(
          p.dx - ux * halfSpan * 0.35 - nx * halfSpan,
          p.dy - uy * halfSpan * 0.35 - ny * halfSpan,
        );
        final rightWing = Offset(
          p.dx - ux * halfSpan * 0.35 + nx * halfSpan,
          p.dy - uy * halfSpan * 0.35 + ny * halfSpan,
        );
        final chev = Path()
          ..moveTo(leftWing.dx, leftWing.dy)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo(rightWing.dx, rightWing.dy);
        canvas.drawPath(chev, chevPaint);
      }
    }
  }

  void _drawTrafficVehicles(Canvas canvas, Size size) {
    // 1. Lead vehicles from radarState
    void drawLead(Map<String, dynamic>? lead, {required bool primary}) {
      if (lead == null) return;
      final status = lead['status'] as bool? ?? false;
      if (!status) return;
      final dRel = (lead['dRel'] as num?)?.toDouble() ?? 0.0;
      if (dRel <= 2.0 || dRel > 95.0) return;
      // In openpilot radarState, yRel is positive left; our screen yMeters is positive right.
      final yRel = -((lead['yRel'] as num?)?.toDouble() ?? 0.0);
      _drawVehicleBox(
        canvas,
        size,
        xMeters: dRel,
        yMeters: yRel,
        highlight: primary,
        alert: false,
      );
    }

    drawLead(state.leadTwo, primary: false);
    drawLead(state.leadOne, primary: true);

    // 2. Adjacent-lane vehicle silhouettes when blindspot is active
    if (state.leftBlindspot) {
      _drawVehicleBox(
        canvas,
        size,
        xMeters: 7.5,
        yMeters: -3.6,
        highlight: false,
        alert: true,
      );
    }
    if (state.rightBlindspot) {
      _drawVehicleBox(
        canvas,
        size,
        xMeters: 8.5,
        yMeters: 3.6,
        highlight: false,
        alert: true,
      );
    }
  }

  void _drawVehicleBox(
    Canvas canvas,
    Size size, {
    required double xMeters,
    required double yMeters,
    required bool highlight,
    required bool alert,
  }) {
    final base = _project(size, xMeters, yMeters);
    final s = _scaleAt(xMeters);
    final w = size.width * 0.145 * s;
    final h = w * 0.62;
    final bodyRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(base.dx, base.dy - h * 0.48), width: w, height: h),
      Radius.circular(max(3.0, w * 0.14)),
    );

    // Ground shadow
    canvas.drawOval(
      Rect.fromCenter(center: Offset(base.dx, base.dy), width: w * 1.15, height: max(4.0, h * 0.25)),
      Paint()..color = const Color(0x88000000),
    );

    final fillColor = alert
        ? const Color(0xFF4A181C)
        : (nightStealth ? const Color(0xFF161D28) : const Color(0xFF283447));
    final strokeColor = alert
        ? const Color(0xFFFF5A4E)
        : (highlight ? const Color(0xFF3DDCFF) : const Color(0x88A0B6D0));

    canvas.drawRRect(bodyRect, Paint()..color = fillColor);
    canvas.drawRRect(
      bodyRect,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlight || alert ? 1.8 : 1.1,
    );

    // Subtle cabin glass
    final glassRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(base.dx, base.dy - h * 0.64),
        width: w * 0.72,
        height: h * 0.28,
      ),
      Radius.circular(max(2.0, w * 0.08)),
    );
    canvas.drawRRect(glassRect, Paint()..color = const Color(0xFF0C121C));

    // Tail lights
    final tlY = base.dy - h * 0.36;
    final tlW = w * 0.18;
    final tlH = max(2.0, h * 0.11);
    final tlPaint = Paint()..color = const Color(0xFFE53935);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(base.dx - w * 0.31, tlY), width: tlW, height: tlH),
        const Radius.circular(2),
      ),
      tlPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(base.dx + w * 0.31, tlY), width: tlW, height: tlH),
        const Radius.circular(2),
      ),
      tlPaint,
    );
  }

  /// Chase-cam Rivian R1S silhouette at bottom-center with signature lightbar,
  /// brake glow on decel, and animated amber turn blinkers.
  void _drawRivianR1S(Canvas canvas, Size size) {
    final cx = size.width * 0.5;
    final bottomY = size.height * 0.90;
    final carW = (size.width * 0.14).clamp(116.0, 210.0);
    final carH = carW * 0.64;

    final isBraking = state.aEgo < -0.55 ||
        (state.navGuided.enabled && state.navGuided.active);
    final blinkOn = (animPhase * 4.0) % 1.0 < 0.55;
    final leftTurn = state.leftBlinker ||
        (state.navGuided.showPathHighlight &&
            state.navGuided.maneuverDirection == NavManeuverDirection.left);
    final rightTurn = state.rightBlinker ||
        (state.navGuided.showPathHighlight &&
            state.navGuided.maneuverDirection == NavManeuverDirection.right);

    // Subtle steering yaw lean
    final yawRad = (state.steeringAngleDeg / 180.0).clamp(-0.08, 0.08);
    canvas.save();
    canvas.translate(cx, bottomY - carH * 0.45);
    canvas.rotate(yawRad);
    canvas.translate(-cx, -(bottomY - carH * 0.45));

    // Ground shadow + Rivian teal underglow when engaged
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(cx, bottomY + carH * 0.03),
        width: carW * 1.24,
        height: carH * 0.24,
      ),
      Paint()
        ..color = state.status == UIStatus.engaged && !nightStealth
            ? const Color(0x382EC4B6)
            : const Color(0x99000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );

    // Rear tires (left + right)
    final tireW = carW * 0.16;
    final tireH = carH * 0.24;
    final tirePaint = Paint()..color = const Color(0xFF0A0D12);
    for (final side in [-1.0, 1.0]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(cx + side * carW * 0.37, bottomY - tireH * 0.35),
            width: tireW,
            height: tireH,
          ),
          const Radius.circular(6),
        ),
        tirePaint,
      );
    }

    // Lower SUV body (boxy Rivian R1S stance)
    final lowerRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        cx - carW * 0.50,
        bottomY - carH * 0.62,
        carW,
        carH * 0.52,
      ),
      Radius.circular(carW * 0.09),
    );
    canvas.drawRRect(
      lowerRect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(cx, bottomY - carH * 0.62),
          Offset(cx, bottomY - carH * 0.10),
          nightStealth
              ? const [Color(0xFF1A222D), Color(0xFF0E131A)]
              : const [Color(0xFF2D394A), Color(0xFF1A2331)],
        ),
    );

    // Upper greenhouse (upright R1S cabin + roof rails)
    final cabinPath = Path()
      ..moveTo(cx - carW * 0.44, bottomY - carH * 0.58)
      ..lineTo(cx - carW * 0.38, bottomY - carH * 0.98)
      ..quadraticBezierTo(cx, bottomY - carH * 1.03, cx + carW * 0.38, bottomY - carH * 0.98)
      ..lineTo(cx + carW * 0.44, bottomY - carH * 0.58)
      ..close();
    canvas.drawPath(
      cabinPath,
      Paint()
        ..color = nightStealth ? const Color(0xFF141A24) : const Color(0xFF232E3D),
    );

    // Rear glass window
    final glassPath = Path()
      ..moveTo(cx - carW * 0.37, bottomY - carH * 0.61)
      ..lineTo(cx - carW * 0.33, bottomY - carH * 0.91)
      ..lineTo(cx + carW * 0.33, bottomY - carH * 0.91)
      ..lineTo(cx + carW * 0.37, bottomY - carH * 0.61)
      ..close();
    canvas.drawPath(glassPath, Paint()..color = const Color(0xFF090E16));

    // Subtle crisp SUV contour
    canvas.drawRRect(
      lowerRect,
      Paint()
        ..color = const Color(0x55A8C7E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    // Rivian signature full-width horizontal LED tail lightbar
    final barY = bottomY - carH * 0.48;
    final barRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(cx, barY),
        width: carW * 0.90,
        height: max(3.5, carH * 0.065),
      ),
      const Radius.circular(4),
    );
    canvas.drawRRect(
      barRect,
      Paint()
        ..color = isBraking
            ? const Color(0xCCFF2424)
            : const Color(0x70FF2A2A)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, isBraking ? 14 : 6),
    );
    canvas.drawRRect(
      barRect,
      Paint()
        ..color = isBraking
            ? const Color(0xFFFF4040)
            : const Color(0xFFE03030),
    );

    // Animated amber turn blinkers (outer ends of the lightbar)
    if (blinkOn && (leftTurn || rightTurn)) {
      final blinkerPaint = Paint()
        ..color = const Color(0xFFFFB020)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9);
      final blinkerCore = Paint()..color = const Color(0xFFFFD166);
      if (leftTurn) {
        final r = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(cx - carW * 0.38, barY),
            width: carW * 0.16,
            height: max(5.0, carH * 0.095),
          ),
          const Radius.circular(4),
        );
        canvas.drawRRect(r, blinkerPaint);
        canvas.drawRRect(r, blinkerCore);
      }
      if (rightTurn) {
        final r = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(cx + carW * 0.38, barY),
            width: carW * 0.16,
            height: max(5.0, carH * 0.095),
          ),
          const Radius.circular(4),
        );
        canvas.drawRRect(r, blinkerPaint);
        canvas.drawRRect(r, blinkerCore);
      }
    }

    canvas.restore();
  }

  double _sampleRoadEdge(int edgeIdx, double x, double fallback) {
    final xs = state.roadEdgeX[edgeIdx];
    final ys = state.roadEdgeY[edgeIdx];
    if (xs.isEmpty || ys.isEmpty) return fallback;
    final n = min(xs.length, ys.length);
    for (int i = 0; i < n; i++) {
      if (xs[i] >= x) return ys[i];
    }
    return ys[n - 1];
  }

  @override
  bool shouldRepaint(FsdVectorViewPainter old) =>
      old._version != _version ||
      old.animPhase != animPhase ||
      old.nightStealth != nightStealth;
}
