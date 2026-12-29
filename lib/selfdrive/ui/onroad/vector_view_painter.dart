// Tesla FSD v13/v14-caliber 3D chase-cam vector visualization for RiViewRC.
//
// Features:
// - Mathematically consistent 3D pinhole chase-cam projection project(x, y, z)
// - Dock-cleared framing so the entire sculpted 2022 Rivian R1S (Gen 1) sits
//   prominently above the Quick-Control Dock & Demo scenarios bar
// - High-detail 3D-shaded 2022 Rivian R1S in Red Canyon metallic paint with
//   chunky AT tires, matte fender cladding, rear skid plate diffuser, split
//   tailgate, blacked-out D-pillars, panoramic glass roof, side mirrors,
//   full-width crimson LED lightbar with braking bloom + CHMSL, animated amber
//   turn-signal pulses, volumetric dual headlight cones, and grounded AO shadow
// - Sculpted 3D surrounding vehicles (sedan, SUV, pickup, semi) with dynamic
//   lateral side-panel visibility, metallic body shading, tinted greenhouse,
//   glowing taillights, headlight pools, and atmospheric depth fade
// - Atmospheric twilight horizon, satin-dark asphalt with motion cues, raised
//   3D curbs/shoulders/guardrails, confidence-scaled lane markings, scenario &
//   live intersection geometry (stop-bars, crosswalks, turn arrows, exit gores,
//   roundabout island), multi-layer volumetric path ribbon, and 3D BSM curtain

import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/selfdrive/ui/onroad/vehicle_sprites.dart';

/// Red Canyon (2022 Rivian R1S Gen 1 metallic burnt-orange-red) palette.
class RedCanyonPalette {
  static const deepShadow = Color(0xFF56130C);
  static const shadow = Color(0xFF6E1B11);
  static const midDark = Color(0xFFA62F19);
  static const mid = Color(0xFFC83E21);
  static const bright = Color(0xFFD94B27);
  static const specular = Color(0xFFF47C48);
  static const highlight = Color(0xFFFFA870);
  static const cladding = Color(0xFF1A1F27);
  static const claddingEdge = Color(0xFF2D3542);
  static const skidLight = Color(0xFFB4C0CE);
  static const skidMid = Color(0xFF7B8796);
  static const skidDark = Color(0xFF47515E);
}

/// Cohesive 3D pinhole chase-cam projection.
/// World axes (meters):
///   x = lateral (+ right, - left; ego centerline = 0)
///   y = elevation above road (+ up; road surface = 0)
///   z = forward distance ahead of R1S rear bumper (0 .. 110 m)
class ChaseCam3D {
  final Size size;
  final double horizonY;
  final double egoGroundY;
  final double camX;
  final double camY;
  final double camZ;
  final double pitchRad;

  late final double _cosP;
  late final double _sinP;
  late final double _tanP;
  late final double _focal;
  late final double _cx;

  ChaseCam3D({
    required this.size,
    required this.horizonY,
    required this.egoGroundY,
    this.camX = 0.0,
    this.camY = 4.15,
    this.camZ = -7.35,
    this.pitchRad = 0.195,
  }) {
    _cosP = cos(pitchRad);
    _sinP = sin(pitchRad);
    _tanP = tan(pitchRad);
    _cx = size.width * 0.5;

    // Solve exact focal length so (0, 0, 0) lands on egoGroundY and z->inf on horizonY
    final dy0 = -camY;
    final dz0 = -camZ;
    final ry0 = dy0 * _cosP + dz0 * _sinP;
    final rz0 = -dy0 * _sinP + dz0 * _cosP;
    final u0 = _tanP - (ry0 / rz0);
    _focal = (egoGroundY - horizonY) / max(0.05, u0);
  }

  /// Project 3D world point (x, y, z) to 2D canvas offset.
  Offset project(double x, double y, double z) {
    final dx = x - camX;
    final dy = y - camY;
    final dz = z - camZ;
    final ry = dy * _cosP + dz * _sinP;
    final rz = max(0.6, -dy * _sinP + dz * _cosP);
    final sx = _cx + (dx / rz) * _focal;
    final sy = horizonY + (_tanP - ry / rz) * _focal;
    return Offset(sx, sy);
  }

  /// Projected pixels-per-meter scale at forward distance z.
  double scaleAt(double z) {
    final dz = z - camZ;
    final rz = max(0.6, camY * _sinP + dz * _cosP);
    return _focal / rz;
  }

  /// Atmospheric depth visibility factor (1.0 near ego, fades smoothly toward horizon).
  double depthAlpha(double z) {
    if (z <= 28.0) return 1.0;
    return (1.0 - ((z - 28.0) / 82.0)).clamp(0.14, 1.0);
  }
}

enum _VehicleArchetype { sedan, suv, pickup, semi }

class _TrafficItem {
  final double z; // forward distance (m)
  final double x; // lateral offset (m, + right)
  final double vRel;
  final bool braking;
  final bool isLead;
  final _VehicleArchetype archetype;
  final Color bodyDark;
  final Color bodyMid;
  final Color bodyLight;

  const _TrafficItem({
    required this.z,
    required this.x,
    required this.vRel,
    required this.braking,
    required this.isLead,
    required this.archetype,
    required this.bodyDark,
    required this.bodyMid,
    required this.bodyLight,
  });
}

class FsdVectorViewPainter extends CustomPainter {
  final UIState state;
  final double animPhase; // 0..1 continuous animation loop
  final bool nightStealth;
  final double bottomClearance;

  /// Quick-Dock "Curb Margin" overlay (off by default).
  final bool showCurbMargin;

  /// Optional photorealistic sprite atlas. When null or not yet decoded the
  /// painter draws the procedural vector vehicles (headless tests stay sync).
  final VehicleSpriteAtlas? sprites;
  final int _version;

  FsdVectorViewPainter({
    required this.state,
    required this.animPhase,
    this.nightStealth = false,
    this.bottomClearance = 0.0,
    this.showCurbMargin = false,
    this.sprites,
  }) : _version = state.version;

  bool get _spritesReady => sprites?.isReady ?? false;

  /// Compute dock-cleared ground Y for the ego R1S rear bumper.
  double computeEgoGroundY(Size size) {
    final defaultY = nightStealth ? size.height * 0.76 : size.height * 0.73;
    final clearedY = size.height - bottomClearance - 18.0;
    final target = min(defaultY, clearedY);
    return target.clamp(size.height * 0.56, size.height * 0.78);
  }

  ChaseCam3D buildCamera(Size size) {
    final horizonY = size.height * 0.285;
    final egoGroundY = computeEgoGroundY(size);
    // Subtle chase-cam lateral sway following steering angle
    final camSway = (state.steeringAngleDeg / 45.0).clamp(-1.0, 1.0) * 0.22;
    return ChaseCam3D(
      size: size,
      horizonY: horizonY,
      egoGroundY: egoGroundY,
      camX: -camSway,
    );
  }

  /// Convenience projection helper (also used by unit tests).
  Offset projectPoint(Size size, double x, double y, double z) =>
      buildCamera(size).project(x, y, z);

  @override
  void paint(Canvas canvas, Size size) {
    final cam = buildCamera(size);

    _drawBackdrop(canvas, size, cam);
    _drawRoadSurfaceAndTexture(canvas, size, cam);
    _drawCurbsAndGuardrails(canvas, size, cam);
    _drawIntersectionGeometry(canvas, size, cam);
    _drawLaneLines(canvas, size, cam);
    if (showCurbMargin) {
      _drawCurbMarginOverlay(canvas, size, cam);
    }
    if (state.navGuided.showLanePrepCarpet) {
      _drawExitLanePrepCarpet(canvas, size, cam);
    }
    _drawPathRibbon(canvas, size, cam);
    _drawBlindspotRadarCurtain(canvas, size, cam);
    _drawTrafficVehicles(canvas, size, cam);
    _drawRivianR1S(canvas, size, cam);
  }

  // ---------------------------------------------------------------------------
  // 1. Atmospheric Twilight/Night Sky & Horizon Mist
  // ---------------------------------------------------------------------------

  void _drawBackdrop(Canvas canvas, Size size, ChaseCam3D cam) {
    if (nightStealth) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0xFF000000),
      );
      return;
    }

    final hy = cam.horizonY;
    final hFrac = (hy / max(1.0, size.height)).clamp(0.15, 0.45);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.5, 0),
          Offset(size.width * 0.5, size.height),
          const [
            Color(0xFF050911),
            Color(0xFF0B1626),
            Color(0xFF09121F),
            Color(0xFF050911),
          ],
          [0.0, hFrac, min(0.95, hFrac + 0.14), 1.0],
        ),
    );

    // Subtle twilight horizon mist glow
    canvas.drawRect(
      Rect.fromLTWH(0, hy - 34, size.width, 76),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, hy - 34),
          Offset(0, hy + 42),
          const [
            Color(0x001C3B5E),
            Color(0x402C608C),
            Color(0x241B4063),
            Color(0x00050911),
          ],
          const [0.0, 0.44, 0.68, 1.0],
        ),
    );

    // Soft central atmospheric bloom behind vanishing point
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(size.width * 0.5, hy),
        width: size.width * 0.62,
        height: 44,
      ),
      Paint()
        ..color = const Color(0x263DDCFF)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26),
    );

    // Subtle distant twilight ridge silhouette grounding the vanishing point
    final ridge = Path()..moveTo(0, hy);
    final w = size.width;
    ridge
      ..quadraticBezierTo(w * 0.12, hy - 14, w * 0.25, hy - 5)
      ..quadraticBezierTo(w * 0.37, hy - 11, w * 0.50, hy - 2)
      ..quadraticBezierTo(w * 0.64, hy - 12, w * 0.78, hy - 6)
      ..quadraticBezierTo(w * 0.90, hy - 15, w, hy - 3)
      ..lineTo(w, hy + 2)
      ..lineTo(0, hy + 2)
      ..close();
    canvas.drawPath(
      ridge,
      Paint()..color = const Color(0x1819314A),
    );

    // Crisp horizon seam hairline
    canvas.drawLine(
      Offset(0, hy),
      Offset(size.width, hy),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, hy),
          Offset(size.width, hy),
          const [
            Color(0x003DDCFF),
            Color(0x4268B6EE),
            Color(0x003DDCFF),
          ],
          const [0.0, 0.5, 1.0],
        )
        ..strokeWidth = 1.0,
    );
  }

  // ---------------------------------------------------------------------------
  // 2. Satin-Dark Asphalt Road Surface & Perspective Motion Cues
  // ---------------------------------------------------------------------------

  void _drawRoadSurfaceAndTexture(Canvas canvas, Size size, ChaseCam3D cam) {
    final roadPath = Path();
    const steps = 26;
    const zMin = -4.0;
    const zMax = 104.0;

    for (int i = 0; i <= steps; i++) {
      final z = zMin + (zMax - zMin) * (i / steps);
      final leftX = _sampleRoadEdge(0, max(0.0, z), -5.9) - 0.65;
      final p = cam.project(leftX, 0.0, z);
      if (i == 0) {
        roadPath.moveTo(p.dx, p.dy);
      } else {
        roadPath.lineTo(p.dx, p.dy);
      }
    }
    for (int i = steps; i >= 0; i--) {
      final z = zMin + (zMax - zMin) * (i / steps);
      final rightX = _sampleRoadEdge(1, max(0.0, z), 5.9) + 0.65;
      final p = cam.project(rightX, 0.0, z);
      roadPath.lineTo(p.dx, p.dy);
    }
    roadPath.close();

    if (nightStealth) {
      canvas.drawPath(roadPath, Paint()..color = const Color(0xFF05070B));
      return;
    }

    // Main satin-dark asphalt fill
    canvas.drawPath(
      roadPath,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.5, cam.horizonY),
          Offset(size.width * 0.5, size.height),
          const [
            Color(0xFF0B1320),
            Color(0xFF101927),
            Color(0xFF131D2C),
            Color(0xFF0C131E),
          ],
          const [0.0, 0.25, 0.68, 1.0],
        ),
    );

    // Subtle specular sheen along ego travel lane (wear tracks / satin asphalt)
    final centerSheen = Path();
    for (int i = 0; i <= steps; i++) {
      final z = zMin + (zMax - zMin) * (i / steps);
      final cx = _samplePathX(max(0.0, z));
      final p = cam.project(cx - 1.55, 0.005, z);
      if (i == 0) {
        centerSheen.moveTo(p.dx, p.dy);
      } else {
        centerSheen.lineTo(p.dx, p.dy);
      }
    }
    for (int i = steps; i >= 0; i--) {
      final z = zMin + (zMax - zMin) * (i / steps);
      final cx = _samplePathX(max(0.0, z));
      final p = cam.project(cx + 1.55, 0.005, z);
      centerSheen.lineTo(p.dx, p.dy);
    }
    centerSheen.close();
    canvas.drawPath(
      centerSheen,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.5, cam.horizonY),
          Offset(size.width * 0.5, size.height),
          const [
            Color(0x001E2E45),
            Color(0x28273B57),
            Color(0x181C2C42),
          ],
          const [0.0, 0.55, 1.0],
        ),
    );

    // Soft feathered longitudinal sheen bands on the adjacent travel lanes
    for (final laneOff in [-3.7, 3.7]) {
      final band = Path();
      for (int i = 0; i <= steps; i++) {
        final z = zMin + (zMax - zMin) * (i / steps);
        final cx = _samplePathX(max(0.0, z)) + laneOff;
        final p = cam.project(cx - 1.35, 0.004, z);
        if (i == 0) {
          band.moveTo(p.dx, p.dy);
        } else {
          band.lineTo(p.dx, p.dy);
        }
      }
      for (int i = steps; i >= 0; i--) {
        final z = zMin + (zMax - zMin) * (i / steps);
        final cx = _samplePathX(max(0.0, z)) + laneOff;
        band.lineTo(cam.project(cx + 1.35, 0.004, z).dx,
            cam.project(cx + 1.35, 0.004, z).dy);
      }
      band.close();
      canvas.drawPath(
        band,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(size.width * 0.5, cam.horizonY),
            Offset(size.width * 0.5, size.height),
            const [Color(0x001A2940), Color(0x1A22344E), Color(0x10202F46)],
            const [0.0, 0.55, 1.0],
          )
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }

    // Subtle speed-scrolling longitudinal asphalt micro-streaks (tire-wear /
    // aggregate texture flowing toward the camera; no stark transverse lines).
    final speedFactor = (state.vEgo / 18.0).clamp(0.25, 2.2);
    const streakLen = 3.2;
    const streakGap = 5.6;
    final period = streakLen + streakGap;
    final scroll = (animPhase * period * 4.0 * speedFactor) % period;
    const streakOffsets = [-5.1, -4.3, -2.6, -1.1, 0.9, 2.4, 4.1, 5.0];
    for (int k = 0; k < streakOffsets.length; k++) {
      final phaseOff = (k * 2.37) % period;
      for (double z = -3.0 + ((scroll + phaseOff) % period) - period;
          z < 78.0;
          z += period) {
        final zA = max(-3.5, z);
        final zB = z + streakLen;
        if (zB <= zA) continue;
        final cx = _samplePathX(max(0.0, z)) * 0.8 + streakOffsets[k];
        final pA = cam.project(cx, 0.008, zA);
        final pB = cam.project(cx + 0.03, 0.008, zB);
        final fade = cam.depthAlpha(max(0.0, zB));
        final near = ((zB + 3.0) / 30.0).clamp(0.0, 1.0);
        final alpha = (0.075 * fade * (1.0 - near * 0.55)).clamp(0.0, 0.08);
        if (alpha < 0.006) continue;
        canvas.drawLine(
          pA,
          pB,
          Paint()
            ..color = const Color(0xFF8FB2DC).withValues(alpha: alpha)
            ..strokeWidth = max(0.8, cam.scaleAt(max(0.0, zA)) * 0.035)
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 3. Raised 3D Curbs, Shoulders & Highway Guardrails
  // ---------------------------------------------------------------------------

  void _drawCurbsAndGuardrails(Canvas canvas, Size size, ChaseCam3D cam) {
    final isHighway = _isHighwayScenario();
    const steps = 22;
    const zStart = -3.0;
    const zEnd = 96.0;

    for (int side = 0; side < 2; side++) {
      final sign = side == 0 ? -1.0 : 1.0;
      final fallbackX = sign * 5.9;
      final curbHeight = isHighway ? 0.24 : 0.18;
      final curbWidth = isHighway ? 0.55 : 0.42;

      // Extruded 3D curb vertical face + top bevel
      final sideFace = Path();
      final topFace = Path();
      final innerTopPts = <Offset>[];
      final outerTopPts = <Offset>[];
      final innerBotPts = <Offset>[];

      for (int i = 0; i <= steps; i++) {
        final z = zStart + (zEnd - zStart) * (i / steps);
        final ex = _sampleRoadEdge(side, max(0.0, z), fallbackX);
        innerBotPts.add(cam.project(ex, 0.0, z));
        innerTopPts.add(cam.project(ex, curbHeight, z));
        outerTopPts.add(cam.project(ex + sign * curbWidth, curbHeight, z));
      }

      if (!nightStealth) {
        sideFace.moveTo(innerBotPts.first.dx, innerBotPts.first.dy);
        for (final p in innerBotPts.skip(1)) {
          sideFace.lineTo(p.dx, p.dy);
        }
        for (final p in innerTopPts.reversed) {
          sideFace.lineTo(p.dx, p.dy);
        }
        sideFace.close();
        canvas.drawPath(
          sideFace,
          Paint()
            ..color = isHighway
                ? const Color(0xFF1D2A3C)
                : const Color(0xFF182434),
        );

        topFace.moveTo(innerTopPts.first.dx, innerTopPts.first.dy);
        for (final p in innerTopPts.skip(1)) {
          topFace.lineTo(p.dx, p.dy);
        }
        for (final p in outerTopPts.reversed) {
          topFace.lineTo(p.dx, p.dy);
        }
        topFace.close();
        canvas.drawPath(
          topFace,
          Paint()
            ..shader = ui.Gradient.linear(
              Offset(size.width * 0.5, cam.horizonY),
              Offset(size.width * 0.5, size.height),
              const [
                Color(0x304A688A),
                Color(0x802E435D),
                Color(0xA023344A),
              ],
              const [0.0, 0.45, 1.0],
            ),
        );
      }

      // Crisp road-edge luminous rim
      final rimPath = Path()
        ..moveTo(innerTopPts.first.dx, innerTopPts.first.dy);
      for (final p in innerTopPts.skip(1)) {
        rimPath.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        rimPath,
        Paint()
          ..color = nightStealth
              ? const Color(0x38506880)
              : const Color(0x90698FB8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = nightStealth ? 1.2 : 1.8
          ..strokeCap = StrokeCap.round,
      );

      // Subtle highway guardrail rail & scrolling posts
      if (isHighway && !nightStealth) {
        final railPath = Path();
        for (int i = 0; i <= steps; i++) {
          final z = zStart + (zEnd - zStart) * (i / steps);
          final ex = _sampleRoadEdge(side, max(0.0, z), fallbackX) + sign * 0.65;
          final p = cam.project(ex, 0.72, z);
          if (i == 0) {
            railPath.moveTo(p.dx, p.dy);
          } else {
            railPath.lineTo(p.dx, p.dy);
          }
        }
        canvas.drawPath(
          railPath,
          Paint()
            ..color = const Color(0x456082A8)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );

        final speedFactor = (state.vEgo / 20.0).clamp(0.4, 2.2);
        const postSpacing = 14.0;
        final scroll = (animPhase * postSpacing * 3.0 * speedFactor) % postSpacing;
        for (double z = 2.0 + (postSpacing - scroll); z < 76.0; z += postSpacing) {
          final ex = _sampleRoadEdge(side, z, fallbackX) + sign * 0.65;
          final pBot = cam.project(ex, 0.18, z);
          final pTop = cam.project(ex, 0.78, z);
          final a = (0.38 * cam.depthAlpha(z)).clamp(0.0, 0.45);
          canvas.drawLine(
            pBot,
            pTop,
            Paint()
              ..color = const Color(0xFF7D9EC2).withValues(alpha: a)
              ..strokeWidth = max(1.0, cam.scaleAt(z) * 0.06),
          );
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 4. Scenario & Live Nav-Guided Intersection Geometry
  // ---------------------------------------------------------------------------

  void _drawIntersectionGeometry(Canvas canvas, Size size, ChaseCam3D cam) {
    final ng = state.navGuided;
    final sc = state.activeScenario;

    final isExit = sc == 'highwayExit' ||
        (ng.enabled && ng.maneuverKind == NavManeuverKind.exit);
    final isRoundabout = sc == 'roundabout' ||
        (ng.enabled && ng.maneuverKind == NavManeuverKind.roundabout);
    final isTurn = sc == 'turnSlowdown' ||
        sc == 'blinkerConfirm' ||
        sc == 'autoCountdown' ||
        (ng.enabled && ng.maneuverKind == NavManeuverKind.turn);

    if (isExit) {
      _drawExitGoreChevrons(canvas, cam);
    } else if (isRoundabout) {
      _drawRoundaboutGeometry(canvas, cam);
    } else if (isTurn) {
      final rawDist = ng.maneuverDistance > 0 ? ng.maneuverDistance : 46.0;
      final zBar = rawDist.clamp(22.0, 74.0);
      final isRight = ng.maneuverDirection != NavManeuverDirection.left;
      _drawIntersectionStopAndCrosswalk(canvas, cam, zBar, isRight);
    }
  }

  void _drawIntersectionStopAndCrosswalk(
    Canvas canvas,
    ChaseCam3D cam,
    double zBar,
    bool isRight,
  ) {
    final cx = _samplePathX(zBar);
    final barAlpha = nightStealth ? 0.35 : 0.72;

    // Thick white 3D stop bar across ego lane
    final stopQuad = _quadOnRoad(cam, cx - 1.75, cx + 1.75, zBar - 0.65, zBar);
    canvas.drawPath(
      stopQuad,
      Paint()..color = Colors.white.withValues(alpha: barAlpha),
    );

    // Crosswalk zebra stripes just past the stop bar
    final zWalk0 = zBar + 2.2;
    final zWalk1 = zBar + 5.4;
    for (int i = -3; i <= 3; i++) {
      final x0 = cx + i * 1.15 - 0.32;
      final x1 = cx + i * 1.15 + 0.32;
      final stripe = _quadOnRoad(cam, x0, x1, zWalk0, zWalk1);
      canvas.drawPath(
        stripe,
        Paint()..color = Colors.white.withValues(alpha: barAlpha * 0.65),
      );
    }

    // Painted pavement turn arrow ahead of the R1S
    final zArrow = max(12.0, zBar - 14.0);
    final ax = _samplePathX(zArrow);
    final dir = isRight ? 1.0 : -1.0;
    final arrowAlpha = nightStealth ? 0.32 : 0.58;
    final arrowPaint = Paint()
      ..color = const Color(0xFFE6F4FF).withValues(alpha: arrowAlpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = max(2.0, cam.scaleAt(zArrow) * 0.16)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final pBase = cam.project(ax, 0.02, zArrow - 3.0);
    final pStem = cam.project(ax, 0.02, zArrow + 1.2);
    final pTip = cam.project(ax + dir * 1.05, 0.02, zArrow + 2.4);
    final pWing1 = cam.project(ax + dir * 0.45, 0.02, zArrow + 2.75);
    final pWing2 = cam.project(ax + dir * 0.55, 0.02, zArrow + 1.65);

    final stemPath = Path()
      ..moveTo(pBase.dx, pBase.dy)
      ..lineTo(pStem.dx, pStem.dy)
      ..lineTo(pTip.dx, pTip.dy);
    canvas.drawPath(stemPath, arrowPaint);

    final headPath = Path()
      ..moveTo(pWing1.dx, pWing1.dy)
      ..lineTo(pTip.dx, pTip.dy)
      ..lineTo(pWing2.dx, pWing2.dy);
    canvas.drawPath(headPath, arrowPaint);
  }

  void _drawExitGoreChevrons(Canvas canvas, ChaseCam3D cam) {
    final alpha = nightStealth ? 0.32 : 0.65;
    // Triangular exit gore hatched chevrons between main right lane and exit ramp
    const zStart = 28.0;
    const zEnd = 78.0;
    final leftLine = Path();
    final rightLine = Path();

    for (int i = 0; i <= 10; i++) {
      final t = i / 10.0;
      final z = zStart + (zEnd - zStart) * t;
      final mainEdge = _sampleLaneX(2, z, 1.85);
      final goreW = 0.25 + t * 2.6;
      final pL = cam.project(mainEdge, 0.02, z);
      final pR = cam.project(mainEdge + goreW, 0.02, z);
      if (i == 0) {
        leftLine.moveTo(pL.dx, pL.dy);
        rightLine.moveTo(pR.dx, pR.dy);
      } else {
        leftLine.lineTo(pL.dx, pL.dy);
        rightLine.lineTo(pR.dx, pR.dy);
      }
      if (i > 0 && i < 10) {
        final pMid = cam.project(mainEdge + goreW * 0.5, 0.02, z - 2.2);
        canvas.drawLine(
          pL,
          pMid,
          Paint()
            ..color = Colors.white.withValues(alpha: alpha * 0.72)
            ..strokeWidth = max(1.2, cam.scaleAt(z) * 0.11),
        );
        canvas.drawLine(
          pMid,
          pR,
          Paint()
            ..color = Colors.white.withValues(alpha: alpha * 0.72)
            ..strokeWidth = max(1.2, cam.scaleAt(z) * 0.11),
        );
      }
    }

    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    canvas.drawPath(leftLine, borderPaint);
    canvas.drawPath(rightLine, borderPaint);
  }

  void _drawRoundaboutGeometry(Canvas canvas, ChaseCam3D cam) {
    // Raised 3D roundabout center island ring ahead & slightly left
    const centerZ = 42.0;
    const centerX = -4.6;
    const rOuter = 6.4;
    const rInner = 5.5;
    const segs = 28;

    final outerRing = Path();
    final innerRing = Path();
    for (int i = 0; i <= segs; i++) {
      final a = (i / segs) * pi * 2;
      final ox = centerX + cos(a) * rOuter;
      final oz = centerZ + sin(a) * rOuter;
      final ix = centerX + cos(a) * rInner;
      final iz = centerZ + sin(a) * rInner;
      final pO = cam.project(ox, 0.20, oz);
      final pI = cam.project(ix, 0.28, iz);
      if (i == 0) {
        outerRing.moveTo(pO.dx, pO.dy);
        innerRing.moveTo(pI.dx, pI.dy);
      } else {
        outerRing.lineTo(pO.dx, pO.dy);
        innerRing.lineTo(pI.dx, pI.dy);
      }
    }
    outerRing.close();
    innerRing.close();

    if (!nightStealth) {
      canvas.drawPath(outerRing, Paint()..color = const Color(0xFF1A283A));
      canvas.drawPath(innerRing, Paint()..color = const Color(0xFF111D2B));
    }
    canvas.drawPath(
      outerRing,
      Paint()
        ..color = nightStealth
            ? const Color(0x5570A8D8)
            : const Color(0xAA8BB8E2)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    // Yield line dashes ahead of roundabout entry
    for (int i = -1; i <= 1; i++) {
      final q = _quadOnRoad(cam, i * 1.1 - 0.3, i * 1.1 + 0.3, 21.5, 22.5);
      canvas.drawPath(
        q,
        Paint()..color = Colors.white.withValues(alpha: nightStealth ? 0.35 : 0.72),
      );
    }
  }

  Path _quadOnRoad(ChaseCam3D cam, double x0, double x1, double z0, double z1) {
    final p0 = cam.project(x0, 0.02, z0);
    final p1 = cam.project(x1, 0.02, z0);
    final p2 = cam.project(x1, 0.02, z1);
    final p3 = cam.project(x0, 0.02, z1);
    return Path()
      ..moveTo(p0.dx, p0.dy)
      ..lineTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..lineTo(p3.dx, p3.dy)
      ..close();
  }

  // ---------------------------------------------------------------------------
  // 5. Confidence-Scaled Crisp Lane Markings
  // ---------------------------------------------------------------------------

  void _drawLaneLines(Canvas canvas, Size size, ChaseCam3D cam) {
    final speedFactor = (state.vEgo / 18.0).clamp(0.25, 2.2);

    for (int idx = 0; idx < 4; idx++) {
      final xs = state.laneLineX[idx];
      final ys = state.laneLineY[idx];
      final prob = state.laneLineProbs[idx].clamp(0.0, 1.0);
      if (xs.isEmpty || ys.isEmpty || prob < 0.08) continue;

      final isInner = idx == 1 || idx == 2;
      final isSolid = !isInner; // outer boundaries solid, ego lane markers dashed
      final bsmAlertSide =
          (idx == 1 && state.leftBlindspot) || (idx == 2 && state.rightBlindspot);
      final bsmPulse = 0.70 + 0.30 * sin(animPhase * pi * 6.0);
      final baseAlpha = (0.20 + prob * 0.76) * (nightStealth ? 0.70 : 1.0);
      final lineColor = bsmAlertSide
          ? const Color(0xFFFF6E40).withValues(alpha: (0.85 * bsmPulse).clamp(0.4, 1.0))
          : isInner
              ? (prob > 0.75
                  ? const Color(0xFFEAF6FF).withValues(alpha: baseAlpha)
                  : const Color(0xFFA8C6E4).withValues(alpha: baseAlpha))
              : const Color(0xFF7B9AB8).withValues(alpha: baseAlpha * 0.78);

      if (isSolid) {
        final path = Path();
        bool started = false;
        final n = min(xs.length, ys.length);
        for (int i = 0; i < n; i++) {
          final z = xs[i];
          if (z < -1.0 || z > 96.0) continue;
          final p = cam.project(ys[i], 0.02, z);
          if (!started) {
            path.moveTo(p.dx, p.dy);
            started = true;
          } else {
            path.lineTo(p.dx, p.dy);
          }
        }
        if (started) {
          canvas.drawPath(
            path,
            Paint()
              ..color = lineColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6 + prob * 1.4
              ..strokeCap = StrokeCap.round,
          );
        }
      } else {
        // Scrolling 3D-foreshortened dashed lane markings
        const cycle = 9.5;
        const dashLen = 3.6;
        final scroll = (animPhase * cycle * 3.0 * speedFactor) % cycle;

        for (double z0 = -2.0 + (cycle - scroll); z0 < 92.0; z0 += cycle) {
          final z1 = min(94.0, z0 + dashLen);
          if (z1 <= 0.0) continue;
          final za = max(0.0, z0);
          final xa = _sampleLaneX(idx, za, idx == 1 ? -1.85 : 1.85);
          final xb = _sampleLaneX(idx, z1, idx == 1 ? -1.85 : 1.85);
          final halfW = 0.075 + prob * 0.035;
          final depthA = cam.depthAlpha(za);

          final p0 = cam.project(xa - halfW, 0.02, za);
          final p1 = cam.project(xa + halfW, 0.02, za);
          final p2 = cam.project(xb + halfW, 0.02, z1);
          final p3 = cam.project(xb - halfW, 0.02, z1);
          final quad = Path()
            ..moveTo(p0.dx, p0.dy)
            ..lineTo(p1.dx, p1.dy)
            ..lineTo(p2.dx, p2.dy)
            ..lineTo(p3.dx, p3.dy)
            ..close();

          if (!nightStealth && (bsmAlertSide || (prob > 0.65 && za < 48.0))) {
            canvas.drawPath(
              quad,
              Paint()
                ..color = (bsmAlertSide
                        ? const Color(0xFFFF4D2E)
                        : const Color(0xFF3DDCFF))
                    .withValues(
                        alpha: (bsmAlertSide ? 0.45 * bsmPulse : 0.22 * prob) *
                            depthA)
                ..maskFilter =
                    MaskFilter.blur(BlurStyle.normal, bsmAlertSide ? 8 : 5),
            );
          }
          canvas.drawPath(
            quad,
            Paint()..color = lineColor.withValues(alpha: baseAlpha * depthA),
          );
        }
      }
    }
  }


  // ---------------------------------------------------------------------------
  // 5b. Highway-Exit Target-Lane Carpet (nav-guided lane prep)
  // ---------------------------------------------------------------------------

  /// Side of the exit target lane: -1 left, +1 right (defaults right).
  double get exitPrepSide =>
      state.navGuided.maneuverDirection == NavManeuverDirection.left ? -1.0 : 1.0;

  /// True when the exit flank is blocked by blind-spot traffic.
  bool get exitPrepBlocked {
    final ng = state.navGuided;
    if (ng.blockReasonKey == 'blindspot') return true;
    if (ng.blockReasonKey.isNotEmpty) return false;
    return exitPrepSide < 0 ? state.leftBlindspot : state.rightBlindspot;
  }

  void _drawExitLanePrepCarpet(Canvas canvas, Size size, ChaseCam3D cam) {
    final side = exitPrepSide;
    final blocked = exitPrepBlocked;
    final innerIdx = side < 0 ? 1 : 2;
    final outerIdx = side < 0 ? 0 : 3;
    final innerFallback = side * 1.8;
    final outerFallback = side * 5.4;

    const zStart = 1.0;
    const zEnd = 78.0;
    const steps = 30;

    // Keep the carpet inside the lane markings with a small inset.
    double innerAt(double z) {
      final a = _sampleLaneX(innerIdx, z, innerFallback);
      final b = _sampleLaneX(outerIdx, z, outerFallback);
      return a + (b - a) * 0.10;
    }

    double outerAt(double z) {
      final a = _sampleLaneX(innerIdx, z, innerFallback);
      final b = _sampleLaneX(outerIdx, z, outerFallback);
      return b - (b - a) * 0.10;
    }

    final inner = <Offset>[];
    final outer = <Offset>[];
    for (int i = 0; i <= steps; i++) {
      final z = zStart + (zEnd - zStart) * (i / steps);
      inner.add(cam.project(innerAt(z), 0.015, z));
      outer.add(cam.project(outerAt(z), 0.015, z));
    }
    final carpet = Path()..moveTo(inner.first.dx, inner.first.dy);
    for (final p in inner.skip(1)) {
      carpet.lineTo(p.dx, p.dy);
    }
    for (final p in outer.reversed) {
      carpet.lineTo(p.dx, p.dy);
    }
    carpet.close();

    final pulse = 0.5 + 0.5 * sin(animPhase * pi * 4.0);
    final Color base;
    final Color accent;
    double alpha;
    if (blocked) {
      // Smoothly shift toward pulsing amber-red.
      base = Color.lerp(
          const Color(0xFFFFB020), const Color(0xFFFF3B30), pulse)!;
      accent = const Color(0xFFFFD2A6);
      alpha = 0.20 + 0.16 * pulse;
    } else {
      base = const Color(0xFF2EC4B6);
      accent = const Color(0xFF9FF3EA);
      alpha = 0.20;
    }
    if (nightStealth) alpha *= 0.45;

    final nearPt = cam.project(0, 0.015, zStart);
    final farPt = cam.project(0, 0.015, zEnd);
    canvas.drawPath(
      carpet,
      Paint()
        ..shader = ui.Gradient.linear(
          nearPt,
          farPt,
          [
            base.withValues(alpha: alpha),
            base.withValues(alpha: alpha * 0.55),
            base.withValues(alpha: 0.0),
          ],
          const [0.0, 0.6, 1.0],
        ),
    );

    // Soft edge rails along the target lane.
    for (final edge in [inner, outer]) {
      final rail = Path()..moveTo(edge.first.dx, edge.first.dy);
      for (final p in edge.skip(1)) {
        rail.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        rail,
        Paint()
          ..color = base.withValues(alpha: (alpha * 2.2).clamp(0.0, 0.7))
          ..style = PaintingStyle.stroke
          ..strokeWidth = nightStealth ? 1.2 : 2.0
          ..strokeCap = StrokeCap.round,
      );
    }

    // Animated forward-flowing chevrons (slow breathing when blocked).
    final flow = blocked ? animPhase * 0.35 : animPhase;
    const chevrons = 7;
    for (int i = 0; i < chevrons; i++) {
      final t = ((i / chevrons) + flow * 1.0) % 1.0;
      final z0 = zStart + t * (zEnd - zStart - 6.0);
      final z1 = z0 + 4.2;
      final c0 = (innerAt(z0) + outerAt(z0)) * 0.5;
      final halfW = (outerAt(z0) - innerAt(z0)).abs() * 0.30;
      final tip = cam.project(c0, 0.02, z1);
      final l = cam.project(c0 - halfW, 0.02, z0);
      final r = cam.project(c0 + halfW, 0.02, z0);
      final fade = (1.0 - t).clamp(0.0, 1.0) * cam.depthAlpha(z0);
      final chevAlpha =
          ((blocked ? 0.42 + 0.30 * pulse : 0.50) * fade) *
              (nightStealth ? 0.45 : 1.0);
      final chev = Path()
        ..moveTo(l.dx, l.dy)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(r.dx, r.dy);
      canvas.drawPath(
        chev,
        Paint()
          ..color = accent.withValues(alpha: chevAlpha.clamp(0.0, 1.0))
          ..style = PaintingStyle.stroke
          ..strokeWidth = max(1.0, cam.scaleAt(z0) * 0.07)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 5c. Optional Road-Edge (Curb) Clearance Margin Overlay
  // ---------------------------------------------------------------------------

  /// Half-width of the 2022 R1S body (m), used for curb clearance.
  static const double r1sHalfWidthM = 1.01;

  /// Lateral clearance (m) from the R1S body side to road edge [edgeIdx] at z.
  double curbClearanceAt(int edgeIdx, double z) {
    final fallback = edgeIdx == 0 ? -7.4 : 7.6;
    final edge = _sampleRoadEdge(edgeIdx, z, fallback);
    // Ego body centre follows the planned path laterally.
    final centre = _samplePathX(z);
    return (edge - centre).abs() - r1sHalfWidthM;
  }

  Color _clearanceColor(double clearance) {
    if (clearance < 0.35) return const Color(0xFFFF5A4E);
    if (clearance < 0.80) return const Color(0xFFFFB020);
    return const Color(0xFF3DDC97);
  }

  void _drawCurbMarginOverlay(Canvas canvas, Size size, ChaseCam3D cam) {
    const zStart = 0.5;
    const zEnd = 42.0;
    const steps = 24;
    final dim = nightStealth ? 0.42 : 1.0;

    for (int edgeIdx = 0; edgeIdx < 2; edgeIdx++) {
      final xs = state.roadEdgeX[edgeIdx];
      if (xs.isEmpty) continue;
      final sign = edgeIdx == 0 ? -1.0 : 1.0;

      for (int i = 0; i < steps; i++) {
        final z0 = zStart + (zEnd - zStart) * (i / steps);
        final z1 = zStart + (zEnd - zStart) * ((i + 1) / steps);
        final c0 = curbClearanceAt(edgeIdx, z0);
        final c1 = curbClearanceAt(edgeIdx, z1);
        final e0 = _sampleRoadEdge(edgeIdx, z0, sign * 7.4);
        final e1 = _sampleRoadEdge(edgeIdx, z1, sign * 7.6);
        final b0 = _samplePathX(z0) + sign * r1sHalfWidthM;
        final b1 = _samplePathX(z1) + sign * r1sHalfWidthM;

        final p0 = cam.project(b0, 0.012, z0);
        final p1 = cam.project(b1, 0.012, z1);
        final p2 = cam.project(e1, 0.012, z1);
        final p3 = cam.project(e0, 0.012, z0);
        final band = Path()
          ..moveTo(p0.dx, p0.dy)
          ..lineTo(p1.dx, p1.dy)
          ..lineTo(p2.dx, p2.dy)
          ..lineTo(p3.dx, p3.dy)
          ..close();
        final col = _clearanceColor(min(c0, c1));
        final fade = (1.0 - i / steps) * 0.8 + 0.2;
        canvas.drawPath(
          band,
          Paint()..color = col.withValues(alpha: 0.16 * fade * dim),
        );
        // Crisp road-edge line on the curb side.
        canvas.drawLine(
          p3,
          p2,
          Paint()
            ..color = col.withValues(alpha: 0.62 * fade * dim)
            ..strokeWidth = max(1.0, cam.scaleAt(z0) * 0.05)
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 6. Multi-Layer Volumetric Tesla-Blue / Electric-Cyan Nav Path Ribbon
  // ---------------------------------------------------------------------------

  void _drawPathRibbon(Canvas canvas, Size size, ChaseCam3D cam) {
    final xs = state.pathX;
    final ys = state.pathY;
    final n = min(xs.length, ys.length);
    if (n < 2) return;

    final ng = state.navGuided;
    final isConfirmOrPre = ng.enabled && (ng.awaitingConfirm || ng.preActionS > 0);
    final isSlowdown = ng.showPathHighlight && !isConfirmOrPre;

    // Color theme shifts smoothly with nav-guided intent
    final Color auraColor;
    final Color coreNear;
    final Color coreMid;
    final Color coreFar;
    final Color railColor;

    if (isConfirmOrPre) {
      auraColor = const Color(0x5A3DDCFF);
      coreNear = const Color(0xD422D3EE);
      coreMid = const Color(0xA438BDF8);
      coreFar = const Color(0x000EA5E9);
      railColor = const Color(0xF08EF4FF);
    } else if (isSlowdown) {
      auraColor = const Color(0x562F80ED);
      coreNear = const Color(0xD02F80ED);
      coreMid = const Color(0x9E3DDCFF);
      coreFar = const Color(0x001D4ED8);
      railColor = const Color(0xEA7BDFFF);
    } else if (state.status == UIStatus.engaged) {
      auraColor = const Color(0x4C2E8BFF);
      coreNear = const Color(0xCA2E8BFF);
      coreMid = const Color(0x9038BDF8);
      coreFar = const Color(0x001D4ED8);
      railColor = const Color(0xE074DAFF);
    } else {
      auraColor = const Color(0x2A7088A0);
      coreNear = const Color(0x708CA3B8);
      coreMid = const Color(0x40687F96);
      coreFar = const Color(0x00485C70);
      railColor = const Color(0x90A8BDD2);
    }

    const ribbonHalfW = 0.94;
    const auraHalfW = 1.62;
    final leftCore = <Offset>[];
    final rightCore = <Offset>[];
    final leftAura = <Offset>[];
    final rightAura = <Offset>[];
    final centerSpine = <Offset>[];

    for (int i = 0; i < n; i++) {
      final z = xs[i];
      if (z < 3.6 || z > 88.0) continue;
      final cx = ys[i];
      final taper = (1.0 - (z / 135.0)).clamp(0.55, 1.0);
      final hw = ribbonHalfW * taper;
      final ahw = auraHalfW * taper;
      leftCore.add(cam.project(cx - hw, 0.03, z));
      rightCore.add(cam.project(cx + hw, 0.03, z));
      leftAura.add(cam.project(cx - ahw, 0.02, z));
      rightAura.add(cam.project(cx + ahw, 0.02, z));
      centerSpine.add(cam.project(cx, 0.04, z));
    }

    if (leftCore.length < 2) return;

    // Layer 1: Wide soft volumetric floor aura
    if (!nightStealth) {
      final auraPath = _smoothClosedBand(leftAura, rightAura);
      canvas.drawPath(
        auraPath,
        Paint()
          ..color = auraColor
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 20),
      );
    }

    // Layer 2: Translucent volumetric gradient core with animated forward energy wave
    final corePath = _smoothClosedBand(leftCore, rightCore);
    final nearY = leftCore.first.dy;
    final farY = leftCore.last.dy;
    final speedFactor = (state.vEgo / 16.0).clamp(0.35, 2.0);
    final waveStop = ((animPhase * 1.5 * speedFactor) % 1.0).clamp(0.08, 0.88);
    final waveColor = Color.lerp(coreNear, const Color(0xD8A8F5FF), 0.36)!;

    canvas.drawPath(
      corePath,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.5, nearY),
          Offset(size.width * 0.5, farY),
          [coreNear, waveColor, coreMid, coreFar],
          [0.0, waveStop * 0.72, max(waveStop * 0.72 + 0.08, 0.58), 1.0],
        ),
    );

    // Layer 2B: Subtle luminous center spine
    if (!nightStealth && centerSpine.length >= 2) {
      canvas.drawPath(
        _smoothPolyline(centerSpine),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(size.width * 0.5, nearY),
            Offset(size.width * 0.5, farY),
            [
              const Color(0x55B8F4FF),
              const Color(0x2838BDF8),
              Colors.transparent,
            ],
            const [0.0, 0.55, 1.0],
          )
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
    }

    // Layer 3: Crisp luminous edge rails (smooth spline)
    final leftRail = _smoothPolyline(leftCore);
    final rightRail = _smoothPolyline(rightCore);
    final railPaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(size.width * 0.5, nearY),
        Offset(size.width * 0.5, farY),
        [railColor, railColor.withValues(alpha: 0.48), Colors.transparent],
        const [0.0, 0.65, 1.0],
      )
      ..style = PaintingStyle.stroke
      ..strokeWidth = nightStealth ? 2.0 : 2.8
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(leftRail, railPaint);
    canvas.drawPath(rightRail, railPaint);

    // Layer 3B: Pre-turn/exit slowdown lateral decel ribs along ribbon edges
    if (isSlowdown && !nightStealth) {
      final decelPulse = 0.55 + 0.45 * sin(animPhase * pi * 4.0);
      for (int r = 0; r < 4; r++) {
        final z = 14.0 + r * 11.0;
        final cx = _samplePathX(z);
        final taper = (1.0 - (z / 135.0)).clamp(0.55, 1.0);
        final hw = ribbonHalfW * taper;
        final tick = 0.34 * taper;
        final depthA = cam.depthAlpha(z) * decelPulse;
        final tickPaint = Paint()
          ..color = const Color(0xFFFFB74D).withValues(alpha: 0.52 * depthA)
          ..strokeWidth = max(1.6, cam.scaleAt(z) * 0.05)
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
          cam.project(cx - hw - tick, 0.04, z),
          cam.project(cx - hw, 0.04, z),
          tickPaint,
        );
        canvas.drawLine(
          cam.project(cx + hw, 0.04, z),
          cam.project(cx + hw + tick, 0.04, z),
          tickPaint,
        );
      }
    }

    // Layer 3C: Directional intent preview arc when signaling or awaiting blinker-confirm
    final dirSign = (state.leftBlinker ||
            (isConfirmOrPre && ng.maneuverDirection == NavManeuverDirection.left))
        ? -1.0
        : (state.rightBlinker ||
                (isConfirmOrPre &&
                    ng.maneuverDirection == NavManeuverDirection.right))
            ? 1.0
            : 0.0;
    if (dirSign != 0.0) {
      final arcPulse = 0.55 + 0.45 * sin(animPhase * pi * 6.0);
      final arcPts = <Offset>[];
      for (int i = 0; i <= 8; i++) {
        final t = i / 8.0;
        final z = 12.0 + t * 24.0;
        final cx = _samplePathX(z) + dirSign * (0.85 + pow(t, 1.55) * 2.8);
        arcPts.add(cam.project(cx, 0.05, z));
      }
      final arcPath = _smoothPolyline(arcPts);
      if (!nightStealth) {
        canvas.drawPath(
          arcPath,
          Paint()
            ..color = const Color(0xFF3DDCFF).withValues(alpha: 0.36 * arcPulse)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7.0
            ..strokeCap = StrokeCap.round
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
        );
      }
      canvas.drawPath(
        arcPath,
        Paint()
          ..color = const Color(0xFFA8F6FF).withValues(
              alpha: (nightStealth ? 0.48 : 0.82) * arcPulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
    }

    // Layer 4: Dual-pass animated 3D-foreshortened flowing chevrons along the ribbon
    const chevronCount = 6;
    for (int c = 0; c < chevronCount; c++) {
      final phase = (animPhase * 2.0 * speedFactor + c / chevronCount) % 1.0;
      final zTip = 7.0 + phase * 62.0;
      final zBase = zTip - 2.6;
      if (zBase < 4.5) continue;
      final cxTip = _samplePathX(zTip);
      final cxBase = _samplePathX(zBase);
      final halfSpan = 0.58 * (1.0 - zTip / 130.0).clamp(0.45, 1.0);

      final pL = cam.project(cxBase - halfSpan, 0.05, zBase);
      final pM = cam.project(cxTip, 0.05, zTip);
      final pR = cam.project(cxBase + halfSpan, 0.05, zBase);

      final fade = sin(phase * pi).clamp(0.0, 1.0) * cam.depthAlpha(zTip);
      final chev = Path()
        ..moveTo(pL.dx, pL.dy)
        ..lineTo(pM.dx, pM.dy)
        ..lineTo(pR.dx, pR.dy);
      final baseW = max(1.5, cam.scaleAt(zTip) * 0.046);
      if (!nightStealth) {
        canvas.drawPath(
          chev,
          Paint()
            ..color = const Color(0xFF3DDCFF).withValues(alpha: 0.42 * fade)
            ..style = PaintingStyle.stroke
            ..strokeWidth = baseW * 2.6
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
        );
      }
      canvas.drawPath(
        chev,
        Paint()
          ..color = const Color(0xFFEAF8FF).withValues(alpha: 0.78 * fade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = baseW
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 7. 3D Blind-Spot Radar Curtain
  // ---------------------------------------------------------------------------

  void _drawBlindspotRadarCurtain(Canvas canvas, Size size, ChaseCam3D cam) {
    if (!state.leftBlindspot && !state.rightBlindspot) return;

    final pulse = 0.68 + 0.32 * sin(animPhase * pi * 6.0);
    void drawFlank(double sideSign) {
      // Curved 3D energy curtain hugging R1S left/right flank from z = -1.5 to 11m
      final outer = <Offset>[];
      final inner = <Offset>[];
      const steps = 10;
      for (int i = 0; i <= steps; i++) {
        final t = i / steps;
        final z = -1.2 + t * 13.0;
        final bulge = sin(t * pi) * 0.65;
        final xIn = sideSign * (1.35 + bulge * 0.25);
        final xOut = sideSign * (2.35 + bulge);
        inner.add(cam.project(xIn, 0.04, z));
        outer.add(cam.project(xOut, 0.55 * sin(t * pi) + 0.08, z));
      }

      final curtain = Path()..moveTo(inner.first.dx, inner.first.dy);
      for (final p in inner.skip(1)) {
        curtain.lineTo(p.dx, p.dy);
      }
      for (final p in outer.reversed) {
        curtain.lineTo(p.dx, p.dy);
      }
      curtain.close();

      canvas.drawPath(
        curtain,
        Paint()
          ..color = const Color(0xFFFF4D2E).withValues(alpha: 0.34 * pulse)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
      );
      canvas.drawPath(
        curtain,
        Paint()
          ..shader = ui.Gradient.linear(
            inner[steps ~/ 2],
            outer[steps ~/ 2],
            [
              const Color(0xFFFF9F2E).withValues(alpha: 0.68 * pulse),
              const Color(0xFFFF3828).withValues(alpha: 0.35 * pulse),
              Colors.transparent,
            ],
            const [0.0, 0.55, 1.0],
          ),
      );

      // Crisp glowing inner energy arc
      final arcPath = Path()..moveTo(inner.first.dx, inner.first.dy);
      for (final p in inner.skip(1)) {
        arcPath.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        arcPath,
        Paint()
          ..color = const Color(0xFFFFB74D).withValues(alpha: 0.92 * pulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.8
          ..strokeCap = StrokeCap.round,
      );
    }

    if (state.leftBlindspot) drawFlank(-1.0);
    if (state.rightBlindspot) drawFlank(1.0);
  }

  // ---------------------------------------------------------------------------
  // 8. Sculpted 3D Surrounding Vehicles (Lead + Multi-Lane Traffic)
  // ---------------------------------------------------------------------------

  void _drawTrafficVehicles(Canvas canvas, Size size, ChaseCam3D cam) {
    final items = <_TrafficItem>[];

    // Map live/demo leadOne and leadTwo
    final lead1 = state.leadOne;
    if (lead1 != null && lead1['status'] == true) {
      final dRel = ((lead1['dRel'] as num?)?.toDouble() ?? 35.0).clamp(7.0, 96.0);
      final yRel = -((lead1['yRel'] as num?)?.toDouble() ?? 0.0);
      final vRel = (lead1['vRel'] as num?)?.toDouble() ?? 0.0;
      items.add(_TrafficItem(
        z: dRel,
        x: yRel + _samplePathX(dRel),
        vRel: vRel,
        braking: vRel < -1.2 || (state.aEgo < -0.9 && dRel < 32.0),
        isLead: true,
        archetype: _archetypeFromName(lead1['type'] as String? ?? 'suv'),
        bodyDark: const Color(0xFF394658),
        bodyMid: const Color(0xFF5C6E86),
        bodyLight: const Color(0xFF94A8C0),
      ));
    }

    final lead2 = state.leadTwo;
    if (lead2 != null && lead2['status'] == true) {
      final dRel = ((lead2['dRel'] as num?)?.toDouble() ?? 58.0).clamp(10.0, 96.0);
      final yRel = -((lead2['yRel'] as num?)?.toDouble() ?? 0.0);
      final vRel = (lead2['vRel'] as num?)?.toDouble() ?? 0.0;
      items.add(_TrafficItem(
        z: dRel,
        x: yRel + _samplePathX(dRel),
        vRel: vRel,
        braking: vRel < -1.5,
        isLead: false,
        archetype: _archetypeFromName(lead2['type'] as String? ?? 'sedan'),
        bodyDark: const Color(0xFF2B3544),
        bodyMid: const Color(0xFF475569),
        bodyLight: const Color(0xFF7B8CA3),
      ));
    }

    // Rich multi-lane adjacent traffic (Demo Mode or live tracker feeds)
    for (final raw in state.trafficVehicles) {
      final dRel = ((raw['dRel'] as num?)?.toDouble() ?? 30.0).clamp(5.5, 96.0);
      final xOff = (raw['xOffset'] as num?)?.toDouble() ??
          -((raw['yRel'] as num?)?.toDouble() ?? 3.7);
      final vRel = (raw['vRel'] as num?)?.toDouble() ?? 0.0;
      final braking = (raw['braking'] as bool?) ?? (vRel < -1.4);
      final tone = raw['tone'] as String? ?? 'graphite';
      final palette = _trafficPalette(tone);
      items.add(_TrafficItem(
        z: dRel,
        x: xOff + _samplePathX(dRel) * 0.65,
        vRel: vRel,
        braking: braking,
        isLead: false,
        archetype: _archetypeFromName(raw['type'] as String? ?? 'sedan'),
        bodyDark: palette.$1,
        bodyMid: palette.$2,
        bodyLight: palette.$3,
      ));
    }

    // Fallback blind-spot visual vehicle if live BSM triggers without trafficVehicles
    if (state.trafficVehicles.isEmpty) {
      if (state.leftBlindspot) {
        items.add(const _TrafficItem(
          z: 9.5,
          x: -3.65,
          vRel: 1.5,
          braking: false,
          isLead: false,
          archetype: _VehicleArchetype.sedan,
          bodyDark: Color(0xFF2F3B4C),
          bodyMid: Color(0xFF4E6078),
          bodyLight: Color(0xFF8398B2),
        ));
      }
      if (state.rightBlindspot) {
        items.add(const _TrafficItem(
          z: 10.2,
          x: 3.65,
          vRel: 1.2,
          braking: false,
          isLead: false,
          archetype: _VehicleArchetype.suv,
          bodyDark: Color(0xFF333D4B),
          bodyMid: Color(0xFF536275),
          bodyLight: Color(0xFF8A9CB0),
        ));
      }
    }

    // True painter's order: draw farthest vehicles first
    items.sort((a, b) => b.z.compareTo(a.z));

    for (final v in items) {
      _drawVehicle3D(canvas, cam, v);
    }
  }

  void _drawVehicle3D(Canvas canvas, ChaseCam3D cam, _TrafficItem v) {
    final depthA = cam.depthAlpha(v.z) * (nightStealth ? 0.65 : 1.0);
    if (depthA < 0.08) return;

    // Dimensions by archetype (meters)
    final double halfW;
    final double len;
    final double beltY;
    final double roofY;
    final double roofInsetX;
    final double rearSlopeZ;

    switch (v.archetype) {
      case _VehicleArchetype.sedan:
        halfW = 0.92;
        len = 4.65;
        beltY = 0.88;
        roofY = 1.42;
        roofInsetX = 0.20;
        rearSlopeZ = 0.95;
      case _VehicleArchetype.suv:
        halfW = 0.98;
        len = 4.85;
        beltY = 1.08;
        roofY = 1.76;
        roofInsetX = 0.14;
        rearSlopeZ = 0.35;
      case _VehicleArchetype.pickup:
        halfW = 1.02;
        len = 5.65;
        beltY = 1.18;
        roofY = 1.90;
        roofInsetX = 0.15;
        rearSlopeZ = 1.75; // open pickup bed behind cab
      case _VehicleArchetype.semi:
        halfW = 1.24;
        len = 11.5;
        beltY = 1.55;
        roofY = 3.65;
        roofInsetX = 0.04;
        rearSlopeZ = 0.08;
    }

    final z0 = v.z; // rear bumper
    final z1 = v.z + len; // front bumper
    final xL = v.x - halfW;
    final xR = v.x + halfW;
    final isSemi = v.archetype == _VehicleArchetype.semi;
    final pxScale = cam.scaleAt(z0);

    // 1. Subtle forward headlight pool on asphalt
    if (!nightStealth && z1 < 85.0) {
      final hlPath = _quadOnRoad(cam, xL - 0.55, xR + 0.55, z1, min(105.0, z1 + 11.0));
      canvas.drawPath(
        hlPath,
        Paint()
          ..color = const Color(0xFFFFF4DC).withValues(alpha: 0.12 * depthA)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
      );
    }

    // 1B. Subtle brake-light asphalt reflection bounce behind braking traffic
    if (!nightStealth && v.braking && z0 < 65.0) {
      final bounce = _quadOnRoad(cam, xL - 0.25, xR + 0.25, max(2.0, z0 - 2.6), z0);
      canvas.drawPath(
        bounce,
        Paint()
          ..color = const Color(0xFFFF2828).withValues(alpha: 0.24 * depthA)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      );
    }

    // 2. Grounded dual-layer AO contact shadow
    final shadowPath = _quadOnRoad(
      cam,
      xL - 0.22,
      xR + 0.22,
      z0 - 0.28,
      z1 + 0.22,
    );
    canvas.drawPath(
      shadowPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.58 * depthA)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    final shadowCore = _quadOnRoad(cam, xL - 0.04, xR + 0.04, z0 - 0.04, z1);
    canvas.drawPath(
      shadowCore,
      Paint()..color = Colors.black.withValues(alpha: 0.72 * depthA),
    );

    // 2B. Photorealistic sprite path (falls through to procedural when absent)
    if (_spritesReady && _drawTrafficSprite(canvas, cam, v, halfW, depthA)) {
      _drawLeadLockArc(canvas, cam, v, halfW, depthA);
      return;
    }

    // 3. Rear tires (dual-wheel axle look on semis)
    final tireW = isSemi ? 0.42 : 0.26;
    for (final tx in [xL + tireW * 0.5, xR - tireW * 0.5]) {
      final pBL = cam.project(tx - tireW * 0.5, 0.0, z0 + 0.15);
      final pBR = cam.project(tx + tireW * 0.5, 0.0, z0 + 0.15);
      final pTR = cam.project(tx + tireW * 0.5, isSemi ? 0.55 : 0.42, z0 + 0.15);
      final pTL = cam.project(tx - tireW * 0.5, isSemi ? 0.55 : 0.42, z0 + 0.15);
      canvas.drawPath(
        _roundedPoly([pBL, pBR, pTR, pTL], max(1.0, pxScale * 0.05)),
        Paint()..color = const Color(0xFF0A0D12).withValues(alpha: depthA),
      );
    }

    // 4. Dynamic visible side panel (shifts cleanly with lateral offset from camera)
    final relX = v.x - cam.camX;
    if (relX.abs() > 0.30) {
      final sideX = relX < 0 ? xR : xL;
      final roofSideX = relX < 0 ? (xR - roofInsetX) : (xL + roofInsetX);

      // Lower metallic body side flank
      final s0 = cam.project(sideX, 0.26, z0);
      final s1 = cam.project(sideX, 0.26, z1);
      final s2 = cam.project(sideX, beltY, z1);
      final s3 = cam.project(sideX, beltY, z0);
      canvas.drawPath(
        Path()
          ..moveTo(s0.dx, s0.dy)
          ..lineTo(s1.dx, s1.dy)
          ..lineTo(s2.dx, s2.dy)
          ..lineTo(s3.dx, s3.dy)
          ..close(),
        Paint()
          ..shader = ui.Gradient.linear(
            s3,
            s0,
            [
              v.bodyMid.withValues(alpha: 0.92 * depthA),
              v.bodyDark.withValues(alpha: 0.96 * depthA),
            ],
          ),
      );

      // Side greenhouse glass (upper cabin) or upper trailer flank
      final g0 = cam.project(sideX, beltY, z0 + rearSlopeZ);
      final g1 = cam.project(sideX, beltY, z1 - (isSemi ? 0.2 : 0.95));
      final g2 = cam.project(roofSideX, roofY, z1 - (isSemi ? 0.2 : 1.35));
      final g3 = cam.project(roofSideX, roofY, z0 + rearSlopeZ + (isSemi ? 0.0 : 0.35));
      canvas.drawPath(
        Path()
          ..moveTo(g0.dx, g0.dy)
          ..lineTo(g1.dx, g1.dy)
          ..lineTo(g2.dx, g2.dy)
          ..lineTo(g3.dx, g3.dy)
          ..close(),
        Paint()
          ..color = (isSemi ? v.bodyDark : const Color(0xFF101B2B))
              .withValues(alpha: 0.92 * depthA),
      );
    }

    // 5. Roof panel with subtle twilight sky sheen
    final r0 = cam.project(xL + roofInsetX, roofY, z0 + rearSlopeZ + 0.25);
    final r1 = cam.project(xR - roofInsetX, roofY, z0 + rearSlopeZ + 0.25);
    final r2 = cam.project(xR - roofInsetX, roofY, z1 - (isSemi ? 0.25 : 1.15));
    final r3 = cam.project(xL + roofInsetX, roofY, z1 - (isSemi ? 0.25 : 1.15));
    final roofPoly = isSemi
        ? (Path()
          ..moveTo(r0.dx, r0.dy)
          ..lineTo(r1.dx, r1.dy)
          ..lineTo(r2.dx, r2.dy)
          ..lineTo(r3.dx, r3.dy)
          ..close())
        : _roundedPoly([r0, r1, r2, r3], max(1.2, pxScale * 0.14));
    canvas.drawPath(
      roofPoly,
      Paint()
        ..shader = ui.Gradient.linear(
          r0,
          r2,
          [
            v.bodyLight.withValues(alpha: 0.90 * depthA),
            v.bodyMid.withValues(alpha: 0.84 * depthA),
          ],
        ),
    );

    // 6. Sculpted rear lower body fascia (rounded shoulders on passenger vehicles)
    final b0 = cam.project(xL, 0.26, z0);
    final b1 = cam.project(xR, 0.26, z0);
    final b2 = cam.project(xR, beltY, z0);
    final b3 = cam.project(xL, beltY, z0);
    final rearBody = isSemi
        ? (Path()
          ..moveTo(b0.dx, b0.dy)
          ..lineTo(b1.dx, b1.dy)
          ..lineTo(b2.dx, b2.dy)
          ..lineTo(b3.dx, b3.dy)
          ..close())
        : _roundedPoly([b0, b1, b2, b3], max(1.5, pxScale * 0.16));
    canvas.drawPath(
      rearBody,
      Paint()
        ..shader = ui.Gradient.linear(
          b3,
          b0,
          [
            v.bodyLight.withValues(alpha: 0.95 * depthA),
            v.bodyMid.withValues(alpha: 0.96 * depthA),
            v.bodyDark.withValues(alpha: 0.98 * depthA),
          ],
          const [0.0, 0.45, 1.0],
        ),
    );

    // 7. Rear greenhouse / tinted rear glass (or semi trailer doors + DOT bumper)
    if (!isSemi) {
      final w0 = cam.project(xL + 0.08, beltY, z0 + rearSlopeZ * 0.15);
      final w1 = cam.project(xR - 0.08, beltY, z0 + rearSlopeZ * 0.15);
      final w2 = cam.project(xR - roofInsetX - 0.04, roofY - 0.04, z0 + rearSlopeZ + 0.22);
      final w3 = cam.project(xL + roofInsetX + 0.04, roofY - 0.04, z0 + rearSlopeZ + 0.22);
      final glassPath = _roundedPoly([w0, w1, w2, w3], max(1.2, pxScale * 0.11));
      canvas.drawPath(
        glassPath,
        Paint()
          ..shader = ui.Gradient.linear(
            w3,
            w0,
            [
              const Color(0xFF233B57).withValues(alpha: 0.92 * depthA),
              const Color(0xFF0A111C).withValues(alpha: 0.96 * depthA),
            ],
          ),
      );
      // Subtle diagonal sky-reflection highlight on traffic rear glass
      if (!nightStealth && pxScale > 6.0) {
        final sA = Offset.lerp(w3, w0, 0.35)!;
        final sB = Offset.lerp(w3, w2, 0.55)!;
        canvas.drawLine(
          sA,
          sB,
          Paint()
            ..color = const Color(0xFF9AD2FF).withValues(alpha: 0.20 * depthA)
            ..strokeWidth = max(1.0, pxScale * 0.045)
            ..strokeCap = StrokeCap.round,
        );
      }
    } else {
      // Semi trailer upper box + center door seam + ICC bumper + top clearance lights
      final u0 = cam.project(xL, beltY, z0);
      final u1 = cam.project(xR, beltY, z0);
      final u2 = cam.project(xR, roofY, z0);
      final u3 = cam.project(xL, roofY, z0);
      canvas.drawPath(
        Path()
          ..moveTo(u0.dx, u0.dy)
          ..lineTo(u1.dx, u1.dy)
          ..lineTo(u2.dx, u2.dy)
          ..lineTo(u3.dx, u3.dy)
          ..close(),
        Paint()
          ..shader = ui.Gradient.linear(
            u3,
            u0,
            [
              v.bodyLight.withValues(alpha: 0.90 * depthA),
              v.bodyMid.withValues(alpha: 0.95 * depthA),
            ],
          ),
      );
      // Vertical trailer door split seam
      canvas.drawLine(
        cam.project(v.x, 0.95, z0 - 0.01),
        cam.project(v.x, roofY - 0.06, z0 - 0.01),
        Paint()
          ..color = const Color(0xFF1A222D).withValues(alpha: 0.65 * depthA)
          ..strokeWidth = max(1.0, pxScale * 0.04),
      );
      // DOT red/white conspicuity strip along lower trailer sill
      canvas.drawLine(
        cam.project(xL + 0.08, 0.92, z0 - 0.01),
        cam.project(xR - 0.08, 0.92, z0 - 0.01),
        Paint()
          ..color = const Color(0xFFFF5A4E).withValues(alpha: 0.72 * depthA)
          ..strokeWidth = max(1.4, pxScale * 0.06),
      );
      // 3 amber top trailer clearance marker lights
      for (final mx in [-0.28, 0.0, 0.28]) {
        canvas.drawCircle(
          cam.project(v.x + mx, roofY - 0.09, z0 - 0.01),
          max(1.2, pxScale * 0.045),
          Paint()..color = const Color(0xFFFFB020).withValues(alpha: 0.85 * depthA),
        );
      }
    }

    // 8. Recessed dark taillight housings + dual glowing LED taillights (+ brake bloom & CHMSL)
    final tailY = isSemi ? 0.78 : beltY - 0.14;
    final tailGlow = v.braking ? 1.0 : 0.75;
    for (final side in [-1.0, 1.0]) {
      final tx0 = v.x + side * (halfW - 0.08);
      final tx1 = v.x + side * (halfW - 0.38);
      final p0 = cam.project(tx0, tailY, z0 - 0.01);
      final p1 = cam.project(tx1, tailY, z0 - 0.01);
      final strokeW = max(2.2, pxScale * 0.11);

      // Dark recessed lens housing
      canvas.drawLine(
        p0,
        p1,
        Paint()
          ..color = const Color(0xFF14080A).withValues(alpha: 0.85 * depthA)
          ..strokeWidth = strokeW * 1.55
          ..strokeCap = StrokeCap.round,
      );
      // Outer crimson glow
      canvas.drawLine(
        p0,
        p1,
        Paint()
          ..color = const Color(0xFFFF2828)
              .withValues(alpha: (v.braking ? 0.84 : 0.44) * depthA)
          ..strokeWidth = strokeW * (v.braking ? 3.0 : 2.0)
          ..strokeCap = StrokeCap.round
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, v.braking ? 9 : 4),
      );
      // Crisp LED core
      canvas.drawLine(
        p0,
        p1,
        Paint()
          ..color = (v.braking
                  ? const Color(0xFFFF6860)
                  : const Color(0xFFE53935))
              .withValues(alpha: tailGlow * depthA)
          ..strokeWidth = strokeW
          ..strokeCap = StrokeCap.round,
      );
    }

    if (v.braking && !isSemi) {
      final c0 = cam.project(v.x - 0.22, roofY - 0.06, z0 + rearSlopeZ + 0.15);
      final c1 = cam.project(v.x + 0.22, roofY - 0.06, z0 + rearSlopeZ + 0.15);
      canvas.drawLine(
        c0,
        c1,
        Paint()
          ..color = const Color(0xFFFF4040).withValues(alpha: 0.92 * depthA)
          ..strokeWidth = max(1.8, pxScale * 0.06)
          ..strokeCap = StrokeCap.round,
      );
    }

    _drawLeadLockArc(canvas, cam, v, halfW, depthA);
  }

  /// Draws a photorealistic traffic sprite anchored at the rear-bumper ground
  /// point. Returns false if the sprite for this archetype is unavailable.
  bool _drawTrafficSprite(Canvas canvas, ChaseCam3D cam, _TrafficItem v,
      double halfW, double depthA) {
    final kind = switch (v.archetype) {
      _VehicleArchetype.sedan => VehicleSpriteKind.sedan,
      _VehicleArchetype.suv => VehicleSpriteKind.suv,
      _VehicleArchetype.pickup => VehicleSpriteKind.pickup,
      _VehicleArchetype.semi => VehicleSpriteKind.semi,
    };
    final img = sprites?[kind];
    if (img == null) return false;

    // Sprite width in metres: body spans ~97% of the cutout (semi ~93%).
    final bodyFrac = v.archetype == _VehicleArchetype.semi ? 0.925 : 0.968;
    final widthM = (halfW * 2.0) / bodyFrac;
    final ppm = cam.scaleAt(v.z);
    final spriteW = widthM * ppm;
    final spriteH = spriteW * img.height / img.width;
    if (spriteW < 1.5) return true; // too small to matter, but handled

    final ground = cam.project(v.x, 0.0, v.z);
    const contactFrac = 0.986; // tyre contact patch within the cutout
    final dst = Rect.fromLTWH(
      ground.dx - spriteW * 0.5,
      ground.dy - spriteH * contactFrac + spriteH * 0.012,
      spriteW,
      spriteH,
    );
    final src = Rect.fromLTWH(
        0, 0, img.width.toDouble(), img.height.toDouble());

    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..isAntiAlias = true;
    if (nightStealth) {
      // Low-glare dark tint for Night Stealth.
      paint.colorFilter = ColorFilter.mode(
        Color.fromRGBO(120, 124, 134, depthA.clamp(0.0, 1.0)),
        BlendMode.modulate,
      );
    } else {
      paint.color = Colors.white.withValues(alpha: depthA.clamp(0.0, 1.0));
    }
    canvas.drawImageRect(img, src, dst, paint);

    // Live brake-light glow layered over the sprite's own tail lamps.
    if (v.braking && !nightStealth) {
      final (lampY, lampX) = switch (v.archetype) {
        _VehicleArchetype.sedan => (0.50, 0.27),
        _VehicleArchetype.suv => (0.565, 0.25),
        _VehicleArchetype.pickup => (0.575, 0.235),
        _VehicleArchetype.semi => (0.955, 0.43),
      };
      final cy = dst.top + dst.height * lampY;
      final radius = max(2.0, spriteW * 0.075);
      for (final side in [-1.0, 1.0]) {
        final c = Offset(dst.center.dx + side * spriteW * lampX, cy);
        canvas.drawCircle(
          c,
          radius * 1.9,
          Paint()
            ..color = const Color(0xFFFF2020).withValues(alpha: 0.55 * depthA)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.9),
        );
        canvas.drawCircle(
          c,
          radius * 0.55,
          Paint()
            ..color = const Color(0xFFFF8A80).withValues(alpha: 0.85 * depthA)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.25),
        );
      }
    }
    return true;
  }

  void _drawLeadLockArc(Canvas canvas, ChaseCam3D cam, _TrafficItem v,
      double halfW, double depthA) {
    if (v.isLead && !nightStealth) {
      final lockColor = v.braking
          ? const Color(0xFFFF6B4A)
          : const Color(0xFF3DDCFF);
      final lockPulse = 0.72 + 0.28 * sin(animPhase * pi * 4.0);
      final arcPts = <Offset>[];
      const arcSegs = 8;
      for (int i = 0; i <= arcSegs; i++) {
        final t = (i / arcSegs) * 2.0 - 1.0; // -1..1
        final ax = v.x + t * (halfW + 0.32);
        final az = v.z - 0.48 + (t * t) * 0.38;
        arcPts.add(cam.project(ax, 0.03, az));
      }
      final arcPath = _smoothPolyline(arcPts);
      canvas.drawPath(
        arcPath,
        Paint()
          ..color = lockColor.withValues(alpha: 0.38 * depthA * lockPulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6.0
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
      canvas.drawPath(
        arcPath,
        Paint()
          ..color = lockColor.withValues(alpha: 0.85 * depthA * lockPulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 9. High-Detail 3D-Shaded 2022 Rivian R1S (Gen 1) in Red Canyon
  // ---------------------------------------------------------------------------

  void _drawRivianR1S(Canvas canvas, Size size, ChaseCam3D cam) {
    // Physical vehicle dynamics (heading yaw, body roll, brake pitch-dive, road heave)
    final yawRad = (state.steeringAngleDeg / 36.0).clamp(-1.0, 1.0) * 0.11;
    final rollRad = (state.lateralG / 0.55).clamp(-1.0, 1.0) * 0.038;
    final isBraking = state.aEgo < -0.35 ||
        (state.navGuided.enabled && state.navGuided.active);
    final pitchRad = isBraking
        ? (state.aEgo.clamp(-2.5, 0.0) / 2.5) * 0.026
        : 0.0;
    final speedNorm = (state.vEgo / 28.0).clamp(0.0, 1.0);
    final suspHeave = sin(animPhase * pi * 4.0) * 0.008 * speedNorm;

    // Precompute trig once per frame for 60 fps vertex transforms
    final cosR = cos(rollRad);
    final sinR = sin(rollRad);
    final cosP = cos(pitchRad);
    final sinP = sin(pitchRad);
    final cosY = cos(yawRad);
    final sinY = sin(yawRad);
    final pxNear = cam.scaleAt(0.0);

    final leftTurn = state.leftBlinker ||
        (state.navGuided.showPathHighlight &&
            state.navGuided.maneuverDirection == NavManeuverDirection.left);
    final rightTurn = state.rightBlinker ||
        (state.navGuided.showPathHighlight &&
            state.navGuided.maneuverDirection == NavManeuverDirection.right);
    final blinkOn = sin(animPhase * pi * 10.0) > 0.0;

    // Transform local R1S coordinates (lx, ly, lz) -> world -> 2D screen Offset
    // Pivot around center of rear axle / CG (0, 0.48, 1.75)
    Offset p3(double lx, double ly, double lz, {bool grounded = false}) {
      final px = lx;
      final py = (ly + (grounded ? 0.0 : suspHeave)) - 0.48;
      final pz = lz - 1.75;

      // Roll around Z
      final rx = px * cosR - py * sinR;
      final ry1 = px * sinR + py * cosR;

      // Pitch around X (nose dive on braking)
      final ry = ry1 * cosP - pz * sinP;
      final rz1 = ry1 * sinP + pz * cosP;

      // Yaw around Y
      final wx = rx * cosY + rz1 * sinY;
      final wz = -rx * sinY + rz1 * cosY + 1.75;
      final wy = grounded ? ly : max(0.0, ry + 0.48);

      return cam.project(wx, wy, wz);
    }

    Path poly(List<(double, double, double)> pts, {bool grounded = false}) {
      final path = Path();
      for (int i = 0; i < pts.length; i++) {
        final o = p3(pts[i].$1, pts[i].$2, pts[i].$3, grounded: grounded);
        if (i == 0) {
          path.moveTo(o.dx, o.dy);
        } else {
          path.lineTo(o.dx, o.dy);
        }
      }
      path.close();
      return path;
    }

    Path rPoly(
      List<(double, double, double)> pts,
      double cornerRadiusM, {
      bool grounded = false,
    }) {
      final projected = [
        for (final pt in pts) p3(pt.$1, pt.$2, pt.$3, grounded: grounded),
      ];
      return _roundedPoly(projected, max(2.0, pxNear * cornerRadiusM));
    }

    // --- 9A. Volumetric Dual Forward Headlight Beam Cones onto Asphalt ---
    if (!nightStealth) {
      for (final side in [-1.0, 1.0]) {
        final hx = side * 0.72;
        final beam = poly([
          (hx - 0.16, 0.02, 5.05),
          (hx + 0.16, 0.02, 5.05),
          (hx + side * 2.35 + 1.25, 0.02, 32.0),
          (hx + side * 0.45 - 1.25, 0.02, 32.0),
        ], grounded: true);
        final pNear = p3(hx, 0.02, 5.1, grounded: true);
        final pFar = p3(hx + side * 1.4, 0.02, 32.0, grounded: true);
        canvas.drawPath(
          beam,
          Paint()
            ..shader = ui.Gradient.linear(
              pNear,
              pFar,
              const [
                Color(0x46FFF6E4),
                Color(0x20E6F2FF),
                Color(0x00A8C8F0),
              ],
              const [0.0, 0.42, 1.0],
            )
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
        );
      }
    }

    // --- 9B. Crimson Taillight & Amber Turn-Signal Reflection Bounce on Asphalt ---
    final rearBounce = poly([
      (-1.32, 0.02, 0.08),
      (1.32, 0.02, 0.08),
      (1.64, 0.02, -3.2),
      (-1.64, 0.02, -3.2),
    ], grounded: true);
    canvas.drawPath(
      rearBounce,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(0.0, 0.02, 0.05, grounded: true),
          p3(0.0, 0.02, -3.2, grounded: true),
          [
            Color(isBraking ? 0x6AFF2020 : 0x34E62424),
            Colors.transparent,
          ],
        )
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, isBraking ? 15 : 9),
    );

    if (blinkOn && (leftTurn || rightTurn) && !nightStealth) {
      final tSide = leftTurn ? -1.0 : 1.0;
      final amberBounce = poly([
        (tSide * 0.52, 0.02, 0.12),
        (tSide * 1.18, 0.02, 0.12),
        (tSide * 1.38, 0.02, -1.35),
        (tSide * 0.56, 0.02, -1.35),
      ], grounded: true);
      canvas.drawPath(
        amberBounce,
        Paint()
          ..shader = ui.Gradient.linear(
            p3(tSide * 0.85, 0.02, 0.08, grounded: true),
            p3(tSide * 1.05, 0.02, -1.35, grounded: true),
            const [Color(0x32FF9500), Color(0x00FF9500)],
          )
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
      );
    }

    // --- 9C. Grounded 3D Ambient-Occlusion Contact Shadow ---
    final aoOuter = rPoly([
      (-1.26, 0.01, -0.22),
      (1.26, 0.01, -0.22),
      (1.24, 0.01, 5.25),
      (-1.24, 0.01, 5.25),
    ], 0.14, grounded: true);
    canvas.drawPath(
      aoOuter,
      Paint()
        ..color = const Color(0xCC000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
    final aoCore = rPoly([
      (-1.08, 0.01, 0.02),
      (1.08, 0.01, 0.02),
      (1.06, 0.01, 4.95),
      (-1.06, 0.01, 4.95),
    ], 0.10, grounded: true);
    canvas.drawPath(aoCore, Paint()..color = const Color(0xEC000000));

    // --- 9C2. Photorealistic Red Canyon R1S sprite + live LED lighting ---
    final r1sSprite = _spritesReady ? sprites?.r1s : null;
    if (r1sSprite != null) {
      _drawRivianR1SSprite(
        canvas,
        cam,
        r1sSprite,
        pxNear: pxNear,
        yawRad: yawRad,
        rollRad: rollRad,
        pitchRad: pitchRad,
        suspHeave: suspHeave,
        isBraking: isBraking,
        leftTurn: leftTurn,
        rightTurn: rightTurn,
        blinkOn: blinkOn,
      );
      return;
    }

    // --- 9D. Chunky All-Terrain Tires & Wheel Wells ---
    for (final side in [-1.0, 1.0]) {
      final outerX = side * 1.04;
      final innerX = side * 0.68;
      // Rear AT tire block (rounded tire shoulders)
      final rearTire = rPoly([
        (min(outerX, innerX), 0.0, 0.28),
        (max(outerX, innerX), 0.0, 0.28),
        (max(outerX, innerX), 0.56, 0.28),
        (min(outerX, innerX), 0.56, 0.28),
      ], 0.06, grounded: true);
      canvas.drawPath(
        rearTire,
        Paint()
          ..shader = ui.Gradient.linear(
            p3(side * 0.86, 0.56, 0.28, grounded: true),
            p3(side * 0.86, 0.0, 0.28, grounded: true),
            const [Color(0xFF212832), Color(0xFF0A0D12)],
          ),
      );
      // Subtle AT tire tread ribs
      for (int r = 1; r <= 3; r++) {
        final ry = r * 0.12;
        canvas.drawLine(
          p3(min(outerX, innerX) + 0.04, ry, 0.27, grounded: true),
          p3(max(outerX, innerX) - 0.04, ry, 0.27, grounded: true),
          Paint()
            ..color = const Color(0xFF2D3642)
            ..strokeWidth = 1.2,
        );
      }
      // Matte dark charcoal fender cladding arch over rear wheel
      final arch = rPoly([
        (side * 1.07, 0.34, 0.08),
        (side * 0.99, 0.34, 0.08),
        (side * 0.99, 0.65, 0.12),
        (side * 1.07, 0.65, 0.12),
      ], 0.04);
      canvas.drawPath(arch, Paint()..color = RedCanyonPalette.cladding);
    }

    // --- 9E. Visible Side Flank (Dynamic with Heading Yaw) ---
    if (yawRad.abs() > 0.008) {
      final sideSign = yawRad > 0 ? -1.0 : 1.0;
      final sx = sideSign * 1.03;
      final roofSx = sideSign * 0.84;

      // Lower charcoal rocker cladding
      canvas.drawPath(
        poly([
          (sx, 0.28, 0.15),
          (sx, 0.28, 4.90),
          (sx, 0.44, 4.90),
          (sx, 0.44, 0.15),
        ]),
        Paint()..color = RedCanyonPalette.cladding,
      );

      // Red Canyon metallic side body panel
      canvas.drawPath(
        poly([
          (sx, 0.44, 0.12),
          (sx, 0.44, 4.92),
          (sx, 1.20, 4.82),
          (sx, 1.20, 0.10),
        ]),
        Paint()
          ..shader = ui.Gradient.linear(
            p3(sx, 1.20, 2.2),
            p3(sx, 0.44, 2.2),
            const [
              RedCanyonPalette.specular,
              RedCanyonPalette.mid,
              RedCanyonPalette.shadow,
            ],
            const [0.0, 0.45, 1.0],
          ),
      );

      // Tinted side greenhouse glass + blacked-out pillars
      canvas.drawPath(
        poly([
          (sx, 1.20, 0.24),
          (sx, 1.20, 3.65),
          (roofSx, 1.84, 3.25),
          (roofSx, 1.84, 0.36),
        ]),
        Paint()
          ..shader = ui.Gradient.linear(
            p3(roofSx, 1.84, 1.8),
            p3(sx, 1.20, 1.8),
            const [Color(0xFF1F354F), Color(0xFF0B131E)],
          ),
      );

      // Signature Gen-1 Rivian satin-silver floating-roof accent trim along side roofline
      canvas.drawLine(
        p3(roofSx, 1.83, 0.34),
        p3(roofSx, 1.83, 3.22),
        Paint()
          ..color = const Color(0xFFD0DCE8)
          ..strokeWidth = max(1.6, pxNear * 0.024)
          ..strokeCap = StrokeCap.round,
      );
    }

    // --- 9F. Sculpted Front Hood, Flush Roof Rails & Panoramic Glass Roof ---
    final hood = rPoly([
      (-0.92, 1.22, 3.70),
      (0.92, 1.22, 3.70),
      (0.88, 1.15, 5.02),
      (-0.88, 1.15, 5.02),
    ], 0.10);
    canvas.drawPath(
      hood,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(0.0, 1.22, 3.7),
          p3(0.0, 1.15, 5.02),
          const [RedCanyonPalette.bright, RedCanyonPalette.midDark],
        ),
    );

    // Outer Red Canyon rounded roof perimeter frame
    final roofFrame = rPoly([
      (-0.86, 1.85, 0.26),
      (0.86, 1.85, 0.26),
      (0.82, 1.84, 3.38),
      (-0.82, 1.84, 3.38),
    ], 0.14);
    canvas.drawPath(
      roofFrame,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(-0.86, 1.85, 1.8),
          p3(0.86, 1.85, 1.8),
          const [
            RedCanyonPalette.shadow,
            RedCanyonPalette.specular,
            RedCanyonPalette.highlight,
            RedCanyonPalette.mid,
            RedCanyonPalette.shadow,
          ],
          const [0.0, 0.22, 0.50, 0.78, 1.0],
        ),
    );

    // Signature Gen-1 R1S satin-silver outer roof-edge trim accents
    for (final side in [-1.0, 1.0]) {
      canvas.drawLine(
        p3(side * 0.85, 1.855, 0.30),
        p3(side * 0.81, 1.845, 3.30),
        Paint()
          ..color = const Color(0xB8D8E4F0)
          ..strokeWidth = max(1.5, pxNear * 0.022)
          ..strokeCap = StrokeCap.round,
      );
      // Flush dark satin longitudinal roof rail channels
      canvas.drawLine(
        p3(side * 0.76, 1.862, 0.42),
        p3(side * 0.73, 1.852, 3.16),
        Paint()
          ..color = const Color(0xFF141A22)
          ..strokeWidth = max(2.0, pxNear * 0.032)
          ..strokeCap = StrokeCap.round,
      );
    }

    // Glossy dark-tinted Panoramic Glass Roof with diagonal twilight sky reflection
    final panoGlass = rPoly([
      (-0.70, 1.865, 0.42),
      (0.70, 1.865, 0.42),
      (0.67, 1.855, 3.16),
      (-0.67, 1.855, 3.16),
    ], 0.11);
    canvas.drawPath(
      panoGlass,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(-0.70, 1.86, 3.1),
          p3(0.70, 1.86, 0.4),
          const [
            Color(0xFF223C5C),
            Color(0xFF0E1928),
            Color(0xFF2D4F74),
            Color(0xFF09101A),
          ],
          const [0.0, 0.38, 0.62, 1.0],
        ),
    );
    // Crisp specular sky-sheen streak across panoramic roof
    final roofSheen = poly([
      (-0.60, 1.87, 1.25),
      (-0.18, 1.87, 1.25),
      (0.28, 1.86, 2.75),
      (-0.10, 1.86, 2.75),
    ]);
    canvas.drawPath(
      roofSheen,
      Paint()..color = const Color(0x2E9AD2FF),
    );

    // --- 9G. Left & Right Sculpted Side Mirrors (+ Stalks & Amber Repeater LEDs) ---
    for (final side in [-1.0, 1.0]) {
      final mxIn = side * 0.96;
      final mxOut = side * 1.23;
      // Dark mirror stalk
      canvas.drawLine(
        p3(side * 0.90, 1.21, 3.24),
        p3(mxIn, 1.24, 3.20),
        Paint()
          ..color = RedCanyonPalette.cladding
          ..strokeWidth = max(2.2, pxNear * 0.045)
          ..strokeCap = StrokeCap.round,
      );
      final mirrorPod = rPoly([
        (mxIn, 1.18, 3.22),
        (mxOut, 1.20, 3.16),
        (mxOut, 1.34, 3.16),
        (mxIn, 1.32, 3.22),
      ], 0.05);
      canvas.drawPath(
        mirrorPod,
        Paint()
          ..shader = ui.Gradient.linear(
            p3(mxOut, 1.34, 3.16),
            p3(mxOut, 1.18, 3.16),
            const [RedCanyonPalette.specular, RedCanyonPalette.shadow],
          ),
      );
      // Mirror turn-signal amber repeater
      final activeSide = (side < 0 && leftTurn) || (side > 0 && rightTurn);
      if (blinkOn && activeSide) {
        final mA = p3(side * 1.05, 1.26, 3.15);
        final mB = p3(side * 1.21, 1.26, 3.15);
        canvas.drawLine(
          mA,
          mB,
          Paint()
            ..color = const Color(0xFFFFB020)
            ..strokeWidth = 5.5
            ..strokeCap = StrokeCap.round
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
        );
        canvas.drawLine(
          mA,
          mB,
          Paint()
            ..color = const Color(0xFFFFE082)
            ..strokeWidth = 2.4
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    // --- 9H. Rear Bumper Valance, Lower Reflectors & Silver/Gunmetal Skid Plate ---
    final lowerValance = rPoly([
      (-1.02, 0.28, 0.04),
      (1.02, 0.28, 0.04),
      (1.04, 0.51, 0.02),
      (-1.04, 0.51, 0.02),
    ], 0.09);
    canvas.drawPath(
      lowerValance,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(0.0, 0.51, 0.02),
          p3(0.0, 0.28, 0.04),
          const [RedCanyonPalette.claddingEdge, RedCanyonPalette.cladding],
        ),
    );

    // Lower bumper crimson safety reflectors flanking skid plate
    for (final side in [-1.0, 1.0]) {
      canvas.drawLine(
        p3(side * 0.78, 0.41, 0.015),
        p3(side * 0.94, 0.41, 0.015),
        Paint()
          ..color = const Color(0xCCDC2626)
          ..strokeWidth = max(2.0, pxNear * 0.032)
          ..strokeCap = StrokeCap.round,
      );
    }

    // Sculpted silver/gunmetal rear skid plate diffuser
    final skidPlate = rPoly([
      (-0.66, 0.26, 0.02),
      (0.66, 0.26, 0.02),
      (0.74, 0.44, 0.01),
      (-0.74, 0.44, 0.01),
    ], 0.06);
    canvas.drawPath(
      skidPlate,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(-0.74, 0.44, 0.01),
          p3(0.74, 0.26, 0.02),
          const [
            RedCanyonPalette.skidDark,
            RedCanyonPalette.skidLight,
            RedCanyonPalette.skidMid,
            RedCanyonPalette.skidDark,
          ],
          const [0.0, 0.35, 0.72, 1.0],
        ),
    );
    // Subtle diffuser fins
    for (final fx in [-0.36, 0.0, 0.36]) {
      canvas.drawLine(
        p3(fx, 0.27, 0.01),
        p3(fx, 0.42, 0.0),
        Paint()
          ..color = const Color(0x661A2028)
          ..strokeWidth = 1.4,
      );
    }

    // --- 9I. Red Canyon Metallic Rounded-Shoulder Split Tailgate ---
    final rearTailgate = rPoly([
      (-1.04, 0.50, 0.02),
      (1.04, 0.50, 0.02),
      (1.01, 1.22, 0.06),
      (-1.01, 1.22, 0.06),
    ], 0.14);
    canvas.drawPath(
      rearTailgate,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(-1.04, 1.22, 0.06),
          p3(1.04, 0.50, 0.02),
          const [
            RedCanyonPalette.shadow,
            RedCanyonPalette.mid,
            RedCanyonPalette.bright,
            RedCanyonPalette.specular,
            RedCanyonPalette.mid,
            RedCanyonPalette.shadow,
          ],
          const [0.0, 0.18, 0.38, 0.52, 0.78, 1.0],
        ),
    );

    // Sculpted upper-shoulder metallic clearcoat bevel highlight (below lightbar)
    final shoulderBevel = rPoly([
      (-0.98, 0.96, 0.04),
      (0.98, 0.96, 0.04),
      (1.00, 1.21, 0.06),
      (-1.00, 1.21, 0.06),
    ], 0.08);
    canvas.drawPath(
      shoulderBevel,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(0.0, 1.21, 0.06),
          p3(0.0, 0.96, 0.04),
          const [
            Color(0x64FFB480),
            Color(0x2EF47C48),
            Color(0x006E1B11),
          ],
          const [0.0, 0.45, 1.0],
        ),
    );

    // Subtle cool twilight clearcoat rim along lower tailgate crease
    canvas.drawLine(
      p3(-0.95, 0.52, 0.02),
      p3(0.95, 0.52, 0.02),
      Paint()
        ..color = const Color(0x38FFA870)
        ..strokeWidth = 1.2,
    );

    // Split tailgate horizontal seam + license plate recess + minimalist Rivian compass mark
    canvas.drawLine(
      p3(-0.96, 0.76, 0.02),
      p3(0.96, 0.76, 0.02),
      Paint()
        ..color = RedCanyonPalette.deepShadow.withValues(alpha: 0.72)
        ..strokeWidth = 1.4,
    );
    // Minimalist dark-chrome Rivian compass diamond emblem centered below lightbar
    final emblem = poly([
      (0.0, 0.94, 0.025),
      (0.055, 0.885, 0.025),
      (0.0, 0.83, 0.025),
      (-0.055, 0.885, 0.025),
    ]);
    canvas.drawPath(
      emblem,
      Paint()
        ..color = const Color(0xB8E2E8F0)
        ..style = PaintingStyle.stroke
        ..strokeWidth = max(1.2, pxNear * 0.018),
    );

    final plateRecess = rPoly([
      (-0.26, 0.56, 0.02),
      (0.26, 0.56, 0.02),
      (0.29, 0.74, 0.02),
      (-0.29, 0.74, 0.02),
    ], 0.04);
    canvas.drawPath(
      plateRecess,
      Paint()..color = RedCanyonPalette.deepShadow.withValues(alpha: 0.55),
    );
    final plate = rPoly([
      (-0.18, 0.59, 0.015),
      (0.18, 0.59, 0.015),
      (0.18, 0.71, 0.015),
      (-0.18, 0.71, 0.015),
    ], 0.025);
    canvas.drawPath(plate, Paint()..color = const Color(0xFFD6DCE4));

    // --- 9J. Upper Greenhouse, Blacked-Out D-Pillars & Wrap-Around Rear Glass ---
    final greenhouseOuter = rPoly([
      (-1.00, 1.22, 0.06),
      (1.00, 1.22, 0.06),
      (0.86, 1.85, 0.26),
      (-0.86, 1.85, 0.26),
    ], 0.12);
    canvas.drawPath(
      greenhouseOuter,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(0.0, 1.85, 0.26),
          p3(0.0, 1.22, 0.06),
          const [Color(0xFF1A2431), Color(0xFF0A0E14)],
        ),
    );

    // Sculpted Red Canyon body-colored roof spoiler lip with cool clearcoat rim
    final spoilerLip = rPoly([
      (-0.86, 1.79, 0.22),
      (0.86, 1.79, 0.22),
      (0.85, 1.86, 0.26),
      (-0.85, 1.86, 0.26),
    ], 0.06);
    canvas.drawPath(
      spoilerLip,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(-0.85, 1.85, 0.25),
          p3(0.85, 1.85, 0.25),
          const [
            RedCanyonPalette.shadow,
            RedCanyonPalette.specular,
            RedCanyonPalette.shadow,
          ],
          const [0.0, 0.5, 1.0],
        ),
    );

    // Wrap-around dark tinted rear window
    final rearGlass = rPoly([
      (-0.85, 1.25, 0.07),
      (0.85, 1.25, 0.07),
      (0.75, 1.77, 0.22),
      (-0.75, 1.77, 0.22),
    ], 0.09);
    canvas.drawPath(
      rearGlass,
      Paint()
        ..shader = ui.Gradient.linear(
          p3(-0.75, 1.77, 0.22),
          p3(0.75, 1.25, 0.07),
          const [
            Color(0xFF253E5C),
            Color(0xFF101C2C),
            Color(0xFF080E17),
          ],
          const [0.0, 0.45, 1.0],
        ),
    );
    // Crisp sky-reflection specular band on rear glass
    final glassSheen = poly([
      (-0.68, 1.54, 0.15),
      (0.22, 1.74, 0.21),
      (0.46, 1.74, 0.21),
      (-0.46, 1.48, 0.13),
    ]);
    canvas.drawPath(
      glassSheen,
      Paint()..color = const Color(0x2C9AD2FF),
    );
    // Rear wiper blade tucked cleanly at base of rear glass
    canvas.drawLine(
      p3(-0.02, 1.27, 0.07),
      p3(0.36, 1.29, 0.075),
      Paint()
        ..color = const Color(0xFF18202A)
        ..strokeWidth = max(1.8, pxNear * 0.024)
        ..strokeCap = StrokeCap.round,
    );

    // --- 9K. CHMSL (Center High-Mount Stop Light) ---
    final chmslL = p3(-0.24, 1.815, 0.21);
    final chmslR = p3(0.24, 1.815, 0.21);
    if (isBraking) {
      canvas.drawLine(
        chmslL,
        chmslR,
        Paint()
          ..color = const Color(0xD4FF2424)
          ..strokeWidth = 9.5
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      );
      canvas.drawLine(
        chmslL,
        chmslR,
        Paint()
          ..color = const Color(0xFFFF8880)
          ..strokeWidth = 3.4
          ..strokeCap = StrokeCap.round,
      );
    } else {
      canvas.drawLine(
        chmslL,
        chmslR,
        Paint()
          ..color = const Color(0x668A2020)
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round,
      );
    }

    // --- 9L. Iconic Gen-1 Rivian Gloss-Black Lightbar Housing + 3-Pass Crimson Blade ---
    final lbHousing = rPoly([
      (-1.01, 1.06, 0.04),
      (1.01, 1.06, 0.04),
      (1.01, 1.16, 0.045),
      (-1.01, 1.16, 0.045),
    ], 0.04);
    canvas.drawPath(lbHousing, Paint()..color = const Color(0xE80A0D12));

    final lbL = p3(-0.99, 1.11, 0.03);
    final lbR = p3(0.99, 1.11, 0.03);
    final lbThick = max(4.2, pxNear * 0.066);

    // Pass 1: Wide atmospheric crimson bloom
    canvas.drawLine(
      lbL,
      lbR,
      Paint()
        ..color = isBraking
            ? const Color(0xE0FF1E1E)
            : const Color(0x8CFF2626)
        ..strokeWidth = lbThick * (isBraking ? 4.4 : 2.7)
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, isBraking ? 18 : 10),
    );
    // Pass 2: Tight intense crimson LED halo
    canvas.drawLine(
      lbL,
      lbR,
      Paint()
        ..color = isBraking
            ? const Color(0xFFFF3B30)
            : const Color(0xFFE62828)
        ..strokeWidth = lbThick * (isBraking ? 1.55 : 1.25)
        ..strokeCap = StrokeCap.round,
    );
    // Pass 3: Razor-sharp incandescent crimson-white core blade
    canvas.drawLine(
      lbL,
      lbR,
      Paint()
        ..color = isBraking
            ? const Color(0xFFFFC2BA)
            : const Color(0xFFFF8278)
        ..strokeWidth = max(1.8, lbThick * 0.45)
        ..strokeCap = StrokeCap.round,
    );

    // --- 9M. Animated Amber Turn-Signal Pulses on Lightbar Outer Edges ---
    if (blinkOn && (leftTurn || rightTurn)) {
      void drawAmberSegment(double x0, double x1) {
        final a0 = p3(x0, 1.11, 0.02);
        final a1 = p3(x1, 1.11, 0.02);
        canvas.drawLine(
          a0,
          a1,
          Paint()
            ..color = const Color(0xF0FFA800)
            ..strokeWidth = lbThick * 3.6
            ..strokeCap = StrokeCap.round
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
        );
        canvas.drawLine(
          a0,
          a1,
          Paint()
            ..color = const Color(0xFFFFD666)
            ..strokeWidth = lbThick * 1.25
            ..strokeCap = StrokeCap.round,
        );
      }

      if (leftTurn) drawAmberSegment(-0.99, -0.64);
      if (rightTurn) drawAmberSegment(0.64, 0.99);
    }
  }

  // Measured normalized coordinates on assets/vehicles/r1s_red_canyon.png
  // (y_frac, x_left_frac, x_right_frac).
  static const double _r1sLightbarY = 0.641;
  static const double _r1sLightbarXL = 0.062;
  static const double _r1sLightbarXR = 0.940;
  static const double _r1sChmslY = 0.034;
  static const double _r1sMirrorY = 0.165;
  static const double _r1sMirrorLX = 0.112;
  static const double _r1sMirrorRX = 0.888;
  static const double _r1sContactY = 0.986;

  /// Photorealistic studio-rendered 2022 Rivian R1S (Gen 1, Red Canyon) sprite
  /// with live dynamic LED lighting layered on the measured lightbar, CHMSL
  /// and mirror coordinates.
  void _drawRivianR1SSprite(
    Canvas canvas,
    ChaseCam3D cam,
    ui.Image img, {
    required double pxNear,
    required double yawRad,
    required double rollRad,
    required double pitchRad,
    required double suspHeave,
    required bool isBraking,
    required bool leftTurn,
    required bool rightTurn,
    required bool blinkOn,
  }) {
    // Full sprite width in metres (body + mirrors span ~97% of the cutout).
    const spriteWidthM = 2.16;
    final spriteW = spriteWidthM * pxNear;
    final spriteH = spriteW * img.height / img.width;
    final ground = cam.project(0.0, 0.0, 0.0);
    final heavePx = suspHeave * pxNear;
    // Brake dive: tiny downward squash of the body.
    final dive = pitchRad.abs() * 0.6;

    canvas.save();
    canvas.translate(ground.dx, ground.dy - heavePx);
    // Subtle steering yaw + body roll into turns.
    canvas.rotate(rollRad - yawRad * 0.28);
    canvas.translate(yawRad * spriteW * 0.06, 0.0);

    final dst = Rect.fromLTWH(
      -spriteW * 0.5,
      -spriteH * _r1sContactY,
      spriteW,
      spriteH * (1.0 - dive),
    );
    final src =
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    final paint = Paint()
      ..filterQuality = FilterQuality.high
      ..isAntiAlias = true;
    if (nightStealth) {
      // Clean low-glare dark tint: keeps the Red Canyon hue readable without
      // bright reflections on the windshield at night.
      paint.colorFilter = const ColorFilter.mode(
        Color(0xFF8C7A74),
        BlendMode.modulate,
      );
    }
    canvas.drawImageRect(img, src, dst, paint);

    Offset sp(double xf, double yf) => Offset(
          dst.left + xf * dst.width,
          dst.top + yf * dst.height,
        );

    final glare = nightStealth ? 0.55 : 1.0;
    final lbL = sp(_r1sLightbarXL, _r1sLightbarY);
    final lbR = sp(_r1sLightbarXR, _r1sLightbarY);
    final lbThick = max(3.0, dst.height * 0.020);

    // Pass 1: wide atmospheric crimson bloom
    canvas.drawLine(
      lbL,
      lbR,
      Paint()
        ..color = (isBraking
                ? const Color(0xD8FF1E1E)
                : const Color(0x70FF2626))
            .withValues(alpha: (isBraking ? 0.85 : 0.44) * glare)
        ..strokeWidth = lbThick * (isBraking ? 4.2 : 2.4)
        ..strokeCap = StrokeCap.round
        ..blendMode = BlendMode.plus
        ..maskFilter =
            MaskFilter.blur(BlurStyle.normal, isBraking ? 16 : 9),
    );
    // Pass 2: tight intense crimson LED halo
    canvas.drawLine(
      lbL,
      lbR,
      Paint()
        ..color = (isBraking
                ? const Color(0xFFFF3B30)
                : const Color(0xD8E62828))
            .withValues(alpha: (isBraking ? 0.95 : 0.80) * glare)
        ..strokeWidth = lbThick * (isBraking ? 1.35 : 0.95)
        ..strokeCap = StrokeCap.round
        ..blendMode = BlendMode.plus,
    );
    // Pass 3: razor-sharp incandescent crimson-white core blade
    canvas.drawLine(
      lbL,
      lbR,
      Paint()
        ..color = (isBraking
                ? const Color(0xFFFFC2BA)
                : const Color(0xE0FF8278))
            .withValues(alpha: (isBraking ? 0.95 : 0.78) * glare)
        ..strokeWidth = max(1.4, lbThick * 0.42)
        ..strokeCap = StrokeCap.round
        ..blendMode = BlendMode.plus,
    );

    // CHMSL glow at the top of the rear glass / roof spoiler
    final chmsl = sp(0.5, _r1sChmslY);
    final chmslHalf = dst.width * 0.022;
    if (isBraking) {
      canvas.drawLine(
        chmsl.translate(-chmslHalf, 0),
        chmsl.translate(chmslHalf, 0),
        Paint()
          ..color = const Color(0xFFFF2424).withValues(alpha: 0.80 * glare)
          ..strokeWidth = max(4.0, dst.height * 0.030)
          ..strokeCap = StrokeCap.round
          ..blendMode = BlendMode.plus
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );
      canvas.drawLine(
        chmsl.translate(-chmslHalf * 0.8, 0),
        chmsl.translate(chmslHalf * 0.8, 0),
        Paint()
          ..color = const Color(0xFFFF9A90).withValues(alpha: 0.9 * glare)
          ..strokeWidth = max(1.6, dst.height * 0.010)
          ..strokeCap = StrokeCap.round
          ..blendMode = BlendMode.plus,
      );
    }

    // Animated amber turn-signal glow on lightbar outer corners + mirrors
    if (blinkOn && (leftTurn || rightTurn)) {
      void amber(Offset a, Offset b, double w) {
        canvas.drawLine(
          a,
          b,
          Paint()
            ..color = const Color(0xFFFFA800).withValues(alpha: 0.85 * glare)
            ..strokeWidth = w * 2.6
            ..strokeCap = StrokeCap.round
            ..blendMode = BlendMode.plus
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, w * 1.1),
        );
        canvas.drawLine(
          a,
          b,
          Paint()
            ..color = const Color(0xFFFFD666).withValues(alpha: 0.95 * glare)
            ..strokeWidth = w
            ..strokeCap = StrokeCap.round
            ..blendMode = BlendMode.plus,
        );
      }

      final corner = dst.width * 0.15;
      if (leftTurn) {
        amber(lbL, lbL.translate(corner, 0), lbThick);
        final m = sp(_r1sMirrorLX, _r1sMirrorY);
        amber(m.translate(-dst.width * 0.020, 0.0),
            m.translate(dst.width * 0.020, 0.0), lbThick * 0.52);
      }
      if (rightTurn) {
        amber(lbR.translate(-corner, 0), lbR, lbThick);
        final m = sp(_r1sMirrorRX, _r1sMirrorY);
        amber(m.translate(-dst.width * 0.020, 0.0),
            m.translate(dst.width * 0.020, 0.0), lbThick * 0.52);
      }
    }

    canvas.restore();
  }

  // ---------------------------------------------------------------------------
  // Smooth Curve & Rounded-Corner 3D Geometry Helpers
  // ---------------------------------------------------------------------------

  Path _roundedPoly(List<Offset> pts, double radius) {
    final n = pts.length;
    if (n < 3) return Path();
    final path = Path();
    for (int i = 0; i < n; i++) {
      final prev = pts[(i - 1 + n) % n];
      final curr = pts[i];
      final next = pts[(i + 1) % n];
      final v1 = prev - curr;
      final v2 = next - curr;
      final len1 = v1.distance;
      final len2 = v2.distance;
      if (len1 < 0.5 || len2 < 0.5) {
        if (i == 0) {
          path.moveTo(curr.dx, curr.dy);
        } else {
          path.lineTo(curr.dx, curr.dy);
        }
        continue;
      }
      final r = min(radius, min(len1, len2) * 0.35);
      final pStart = curr + (v1 / len1) * r;
      final pEnd = curr + (v2 / len2) * r;
      if (i == 0) {
        path.moveTo(pStart.dx, pStart.dy);
      } else {
        path.lineTo(pStart.dx, pStart.dy);
      }
      path.quadraticBezierTo(curr.dx, curr.dy, pEnd.dx, pEnd.dy);
    }
    path.close();
    return path;
  }

  Path _smoothPolyline(List<Offset> pts) {
    final path = Path();
    if (pts.isEmpty) return path;
    path.moveTo(pts.first.dx, pts.first.dy);
    if (pts.length == 2) {
      path.lineTo(pts[1].dx, pts[1].dy);
      return path;
    }
    for (int i = 1; i < pts.length - 1; i++) {
      final mid = Offset(
        (pts[i].dx + pts[i + 1].dx) * 0.5,
        (pts[i].dy + pts[i + 1].dy) * 0.5,
      );
      path.quadraticBezierTo(pts[i].dx, pts[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(pts.last.dx, pts.last.dy);
    return path;
  }

  Path _smoothClosedBand(List<Offset> left, List<Offset> right) {
    final path = Path();
    if (left.length < 2 || right.length < 2) return path;
    path.moveTo(left.first.dx, left.first.dy);
    for (int i = 1; i < left.length - 1; i++) {
      final mid = Offset(
        (left[i].dx + left[i + 1].dx) * 0.5,
        (left[i].dy + left[i + 1].dy) * 0.5,
      );
      path.quadraticBezierTo(left[i].dx, left[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(left.last.dx, left.last.dy);
    path.lineTo(right.last.dx, right.last.dy);
    for (int i = right.length - 2; i >= 1; i--) {
      final mid = Offset(
        (right[i].dx + right[i - 1].dx) * 0.5,
        (right[i].dy + right[i - 1].dy) * 0.5,
      );
      path.quadraticBezierTo(right[i].dx, right[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(right.first.dx, right.first.dy);
    path.close();
    return path;
  }

  // ---------------------------------------------------------------------------
  // Sampling & Palette Helpers
  // ---------------------------------------------------------------------------

  bool _isHighwayScenario() {
    final sc = state.activeScenario;
    if (sc == 'highwayCruise' || sc == 'highwayExit') return true;
    if (sc == 'turnSlowdown' ||
        sc == 'blinkerConfirm' ||
        sc == 'autoCountdown' ||
        sc == 'roundabout') {
      return false;
    }
    return state.vEgo > 22.0; // > ~50 mph live highway cruise
  }

  double _samplePathX(double z) {
    final xs = state.pathX;
    final ys = state.pathY;
    final n = min(xs.length, ys.length);
    if (n == 0) return 0.0;
    for (int i = 0; i < n; i++) {
      if (xs[i] >= z) {
        if (i == 0) return ys[0];
        final denom = max(0.001, xs[i] - xs[i - 1]);
        final t = ((z - xs[i - 1]) / denom).clamp(0.0, 1.0);
        return ui.lerpDouble(ys[i - 1], ys[i], t)!;
      }
    }
    return ys[n - 1];
  }

  double _sampleLaneX(int idx, double z, double fallback) {
    final xs = state.laneLineX[idx];
    final ys = state.laneLineY[idx];
    final n = min(xs.length, ys.length);
    if (n == 0) return fallback;
    for (int i = 0; i < n; i++) {
      if (xs[i] >= z) {
        if (i == 0) return ys[0];
        final denom = max(0.001, xs[i] - xs[i - 1]);
        final t = ((z - xs[i - 1]) / denom).clamp(0.0, 1.0);
        return ui.lerpDouble(ys[i - 1], ys[i], t)!;
      }
    }
    return ys[n - 1];
  }

  double _sampleRoadEdge(int edgeIdx, double z, double fallback) {
    final xs = state.roadEdgeX[edgeIdx];
    final ys = state.roadEdgeY[edgeIdx];
    final n = min(xs.length, ys.length);
    if (n == 0) return fallback;
    for (int i = 0; i < n; i++) {
      if (xs[i] >= z) {
        if (i == 0) return ys[0];
        final denom = max(0.001, xs[i] - xs[i - 1]);
        final t = ((z - xs[i - 1]) / denom).clamp(0.0, 1.0);
        return ui.lerpDouble(ys[i - 1], ys[i], t)!;
      }
    }
    return ys[n - 1];
  }

  _VehicleArchetype _archetypeFromName(String name) => switch (name) {
        'suv' => _VehicleArchetype.suv,
        'pickup' => _VehicleArchetype.pickup,
        'semi' => _VehicleArchetype.semi,
        _ => _VehicleArchetype.sedan,
      };

  (Color, Color, Color) _trafficPalette(String tone) => switch (tone) {
        'silver' => (
            const Color(0xFF475569),
            const Color(0xFF7C8FA6),
            const Color(0xFFB8C7D9),
          ),
        'slate' => (
            const Color(0xFF28374D),
            const Color(0xFF435A7A),
            const Color(0xFF7290B5),
          ),
        'midnight' => (
            const Color(0xFF1E2634),
            const Color(0xFF344156),
            const Color(0xFF5D6E88),
          ),
        'pearl' => (
            const Color(0xFF586575),
            const Color(0xFF8C9BAE),
            const Color(0xFFC8D4E2),
          ),
        _ => (
            const Color(0xFF303A48),
            const Color(0xFF505E73),
            const Color(0xFF8697AE),
          ),
      };

  @override
  bool shouldRepaint(FsdVectorViewPainter old) =>
      old._version != _version ||
      old.animPhase != animPhase ||
      old.nightStealth != nightStealth ||
      old.bottomClearance != bottomClearance ||
      old.showCurbMargin != showCurbMargin ||
      (old.sprites?.isReady ?? false) != _spritesReady;
}
