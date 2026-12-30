// Intent & Hold-Reason compact AR pill for RiViewRC.
//
// One pill under the speed readout, chosen by a strict 8-level priority:
//   P1 BSM hold > P2 road-edge hold > P3 speed-gate hold > P4 driver override /
//   stale nav > P5 blinker-confirm > P6 auto pre-action > P7 exit lane prep >
//   P8 pre-turn slowdown. When only the route source is known, the pill shows
//   just the 6 dp route-source dot.
//
// The pill keeps Key('blinker-confirm-pill') so existing widget tests and the
// compact layout contract stay valid.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

enum IntentPillTier {
  none,
  bsmHold,
  roadEdgeHold,
  speedGateHold,
  driverOverride,
  staleNav,
  armedLaunchHold,
  armedLaunchReady,
  blinkerConfirm,
  preAction,
  lanePrep,
  slowdown,
  routeSourceOnly,
}

/// -1 = left, +1 = right, 0 = unknown.
int _dirSide(NavManeuverDirection d) => switch (d) {
      NavManeuverDirection.left => -1,
      NavManeuverDirection.right => 1,
      NavManeuverDirection.none => 0,
    };

bool _maneuverUnderway(NavGuidedState ng) =>
    ng.enabled &&
    (ng.active ||
        ng.awaitingConfirm ||
        ng.aboutToFire ||
        ng.preActionS > 0.0 ||
        ng.lanePrepActive);

/// Side (-1 left / +1 right) of an active BSM conflict, or 0 when there is none.
/// Active conflict = blinker toward an occupied blind spot, blockReason
/// 'blindspot', or an active turn/exit toward an occupied blind spot.
int bsmActiveConflictSide(UIState s) {
  final ng = s.navGuided;
  final dir = _dirSide(ng.maneuverDirection);
  if (s.leftBlindspot && s.leftBlinker) return -1;
  if (s.rightBlindspot && s.rightBlinker) return 1;
  final towardOccupied =
      (dir < 0 && s.leftBlindspot) || (dir > 0 && s.rightBlindspot);
  if (ng.blockReasonKey == 'blindspot') {
    if (dir != 0) return dir;
    if (s.leftBlindspot && !s.rightBlindspot) return -1;
    if (s.rightBlindspot && !s.leftBlindspot) return 1;
    if (s.leftBlinker != s.rightBlinker) return s.leftBlinker ? -1 : 1;
    return 0;
  }
  if (towardOccupied && _maneuverUnderway(ng)) return dir;
  return 0;
}

bool bsmActiveConflict(UIState s) {
  final ng = s.navGuided;
  if (ng.blockReasonKey == 'blindspot') return true;
  if (s.leftBlindspot && s.leftBlinker) return true;
  if (s.rightBlindspot && s.rightBlinker) return true;
  final dir = _dirSide(ng.maneuverDirection);
  final towardOccupied =
      (dir < 0 && s.leftBlindspot) || (dir > 0 && s.rightBlindspot);
  return towardOccupied && _maneuverUnderway(ng);
}

class IntentPillModel {
  final IntentPillTier tier;
  final String label;

  /// -1 left, +1 right, 0 n/a. Used by BSM visuals.
  final int side;

  const IntentPillModel(this.tier, this.label, {this.side = 0});

  bool get visible => tier != IntentPillTier.none;

  /// P4 pills auto-hide after 2.0 s idle.
  bool get autoHides =>
      tier == IntentPillTier.driverOverride || tier == IntentPillTier.staleNav;

  @override
  bool operator ==(Object other) =>
      other is IntentPillModel &&
      other.tier == tier &&
      other.label == label &&
      other.side == side;

  @override
  int get hashCode => Object.hash(tier, label, side);
}

String _speedLabel(double ms, bool isMetric) {
  final v = (ms * (isMetric ? msToKph : msToMph)).round();
  return '$v ${isMetric ? 'km/h' : 'mph'}';
}

String _arrow(int side) => side < 0 ? '←' : (side > 0 ? '→' : '');

String _withDist(String base, double meters, bool isMetric) {
  final d = formatManeuverDistance(meters, isMetric: isMetric);
  return d.isEmpty ? base : '$base · $d';
}

/// Resolve the single compact pill for [s] (pure; P4 auto-hide handled by widget).
IntentPillModel resolveIntentPill(UIState s) {
  final ng = s.navGuided;
  final metric = s.isMetric;
  final dir = _dirSide(ng.maneuverDirection);
  final roundabout = ng.maneuverKind == NavManeuverKind.roundabout;

  // P1 BSM hold
  if (bsmActiveConflict(s)) {
    final side = bsmActiveConflictSide(s);
    final a = _arrow(side);
    return IntentPillModel(
      IntentPillTier.bsmHold,
      a.isEmpty ? 'Hold: BSM' : 'Hold: BSM $a',
      side: side,
    );
  }
  // P2 road edge
  if (ng.blockReasonKey == 'road_edge') {
    return const IntentPillModel(IntentPillTier.roadEdgeHold, 'Hold: Road Edge');
  }
  // P3 speed gate
  if (ng.blockReasonKey == 'speed_high') {
    final label = ng.targetSpeedMs > 0
        ? 'Slow to ${_speedLabel(ng.targetSpeedMs, metric)}'
        : 'Slow for Turn';
    return IntentPillModel(IntentPillTier.speedGateHold, label);
  }
  // P4 driver override / stale nav
  if (ng.blockReasonKey == 'driver_override') {
    return const IntentPillModel(IntentPillTier.driverOverride, 'Manual Control');
  }
  if (ng.blockReasonKey == 'stale_nav') {
    return const IntentPillModel(IntentPillTier.staleNav, 'Nav Re-syncing');
  }
  // Armed Launch at 0 mph in Drive (Level 2 explicit go-ahead cue)
  final launch = computeArmedLaunchSpec(s);
  if (launch != null) {
    if (launch.status == ArmedLaunchStatus.holdPedestrian) {
      return const IntentPillModel(
        IntentPillTier.armedLaunchHold,
        'Hold: Pedestrian Ahead',
      );
    }
    if (launch.status == ArmedLaunchStatus.holdVehicle) {
      return const IntentPillModel(
        IntentPillTier.armedLaunchHold,
        'Hold: Clear Ahead',
      );
    }
    return const IntentPillModel(
      IntentPillTier.armedLaunchReady,
      'Clear to go? Engage / Tap Resume',
    );
  }
  // P5 blinker confirm
  if (ng.enabled && ng.awaitingConfirm) {
    if (roundabout) {
      return const IntentPillModel(
          IntentPillTier.blinkerConfirm, 'Signal → · Roundabout',
          side: 1);
    }
    final a = _arrow(dir);
    final base = a.isEmpty ? 'Signal' : 'Signal $a';
    return IntentPillModel(
      IntentPillTier.blinkerConfirm,
      _withDist(base, ng.maneuverDistance, metric),
      side: dir,
    );
  }
  // P6 auto pre-action / firing
  if (ng.enabled && (ng.aboutToFire || ng.preActionS > 0)) {
    if (roundabout) {
      final label = ng.targetSpeedMs > 0
          ? 'Roundabout · ${_speedLabel(ng.targetSpeedMs, metric)}'
          : 'Roundabout';
      return IntentPillModel(IntentPillTier.preAction, label);
    }
    final verb = ng.maneuverKind == NavManeuverKind.exit ? 'Exiting' : 'Turning';
    final a = _arrow(dir);
    final secs = '${ng.preActionS.toStringAsFixed(1)}s';
    final label = a.isEmpty ? '$verb · $secs' : '$verb $a · $secs';
    return IntentPillModel(IntentPillTier.preAction, label, side: dir);
  }
  // P7 highway exit lane prep
  if (ng.lanePrepActive) {
    final sideWord = dir < 0 ? 'Left' : (dir > 0 ? 'Right' : '');
    final base = sideWord.isEmpty ? 'Prep Lane' : 'Prep $sideWord Lane';
    return IntentPillModel(
      IntentPillTier.lanePrep,
      _withDist(base, ng.maneuverDistance, metric),
      side: dir,
    );
  }
  // P8 pre-turn slowdown
  if (ng.enabled && ng.active && ng.targetSpeedMs > 0) {
    final sp = _speedLabel(ng.targetSpeedMs, metric);
    return IntentPillModel(
      IntentPillTier.slowdown,
      roundabout ? 'Roundabout · $sp' : 'Slowing · $sp',
    );
  }
  // Route source only: dot with no label.
  if (ng.routeSourceKind != NavRouteSource.unknown) {
    return const IntentPillModel(IntentPillTier.routeSourceOnly, '');
  }
  return const IntentPillModel(IntentPillTier.none, '');
}

class _PillStyle {
  final Color border;
  final Color top;
  final Color bottom;
  final double borderWidth;
  final double pulseHz; // 0 = no pulse
  final bool glowPulse;
  const _PillStyle(this.border, this.top, this.bottom,
      {this.borderWidth = 2.0, this.pulseHz = 0, this.glowPulse = false});
}

_PillStyle _styleFor(IntentPillTier t, bool chronos) {
  switch (t) {
    case IntentPillTier.bsmHold:
      return const _PillStyle(
          Color(0xFFFF453A), Color(0xE8471512), Color(0xE82B0B09),
          borderWidth: 2.2, pulseHz: 2.6);
    case IntentPillTier.armedLaunchHold:
    case IntentPillTier.roadEdgeHold:
    case IntentPillTier.speedGateHold:
      return const _PillStyle(
          Color(0xFFF59E0B), Color(0xE8452A08), Color(0xE8291804));
    case IntentPillTier.driverOverride:
    case IntentPillTier.staleNav:
      return const _PillStyle(
          Color(0xFF64748B), Color(0xD9182230), Color(0xD90F172A));
    case IntentPillTier.blinkerConfirm:
      return const _PillStyle(
          Color(0xFF38BDF8), Color(0xE8123656), Color(0xE80A1F36),
          pulseHz: 1.2, glowPulse: true);
    case IntentPillTier.preAction:
      return chronos
          ? const _PillStyle(
              Color(0xFFF59E0B), Color(0xE80D3B46), Color(0xE808232B))
          : const _PillStyle(
              Color(0xFF22D3EE), Color(0xE80D3B46), Color(0xE808232B));
    case IntentPillTier.lanePrep:
      return const _PillStyle(
          Color(0xFF2DD4BF), Color(0xDC0E2E36), Color(0xDC091D24),
          borderWidth: 1.6);
    case IntentPillTier.armedLaunchReady:
      return _PillStyle(
        chronos ? const Color(0xFFF59E0B) : const Color(0xFF22D3EE),
        const Color(0xEB091A22),
        const Color(0xEB061118),
        borderWidth: 1.2,
        pulseHz: 1.15,
      );
    case IntentPillTier.slowdown:
      return const _PillStyle(
          Color(0xB322D3EE), Color(0xD40E2738), Color(0xD4091926));
    case IntentPillTier.routeSourceOnly:
    case IntentPillTier.none:
      return const _PillStyle(
          Color(0x557AC8FF), Color(0xD90B1220), Color(0xD90B1220),
          borderWidth: 1.4);
  }
}

/// Compact intent pill. Place it centered under the speed readout.
class IntentPill extends StatefulWidget {
  final UIState uiState;
  final double scale;
  final bool nightStealth;

  /// Injectable clock for tests.
  final Duration autoHideAfter;

  const IntentPill({
    super.key,
    required this.uiState,
    required this.scale,
    this.nightStealth = false,
    this.autoHideAfter = const Duration(milliseconds: 2000),
  });

  @override
  State<IntentPill> createState() => _IntentPillState();
}

class _IntentPillState extends State<IntentPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  Timer? _hideTimer;
  IntentPillModel _shown = const IntentPillModel(IntentPillTier.none, '');
  bool _hiddenByIdle = false;

  static bool get _inWidgetTest => WidgetsBinding.instance.runtimeType
      .toString()
      .contains('TestWidgetsFlutterBinding');

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
    );
    _sync();
  }

  @override
  void didUpdateWidget(covariant IntentPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final next = resolveIntentPill(widget.uiState);
    if (next != _shown) {
      _shown = next;
      _hiddenByIdle = false;
      _hideTimer?.cancel();
      _hideTimer = null;
      if (next.autoHides) {
        _hideTimer = Timer(widget.autoHideAfter, () {
          if (mounted) setState(() => _hiddenByIdle = true);
        });
      }
    }
    final style = _styleFor(next.tier, false);
    final wantsPulse = style.pulseHz > 0 && !_inWidgetTest;
    if (wantsPulse && !_pulse.isAnimating) {
      _pulse.repeat();
    } else if (!wantsPulse && _pulse.isAnimating) {
      _pulse.stop();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = _shown;
    final hide = !model.visible || (model.autoHides && _hiddenByIdle);
    final scale = widget.scale;
    final child = hide
        ? const SizedBox.shrink(key: ValueKey('intent-pill-hidden'))
        : _buildPill(model, scale);
    return AnimatedSwitcher(
      key: const Key('blinker-confirm-pill'),
      duration: const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: child,
    );
  }

  Widget _buildPill(IntentPillModel model, double scale) {
    final jl = widget.uiState.jetlink;
    final chronos = jl.present && jl.fallbackActive && !jl.bigActive;
    final style = _styleFor(model.tier, chronos);
    final night = widget.nightStealth;
    final src = widget.uiState.navGuided.routeSourceKind;

    Color bg(Color c) => night ? c.withValues(alpha: 0xB8 / 255.0) : c;

    return AnimatedBuilder(
      key: ValueKey('intent-pill-${model.tier.name}-${model.label}-$src'),
      animation: _pulse,
      builder: (context, _) {
        final t = _pulse.value * 5.0; // seconds within the 5 s loop
        final wave = style.pulseHz > 0
            ? 0.5 + 0.5 * math.sin(t * style.pulseHz * 2 * math.pi)
            : 1.0;
        var borderAlpha = style.border.a;
        if (style.pulseHz > 0 && !style.glowPulse) {
          borderAlpha *= 0.72 + 0.28 * wave; // subtle border pulse
        }
        if (night && borderAlpha > 0.65) borderAlpha = 0.65;
        final glowAlpha = night
            ? 0.0
            : (style.glowPulse ? 0.18 + 0.22 * wave : 0.24);

        final row = <Widget>[];
        if (src != NavRouteSource.unknown) {
          final rivian = src == NavRouteSource.rivianMaps;
          final dot = rivian ? const Color(0xFF10B981) : const Color(0xFFF59E0B);
          row.add(Container(
            key: Key(rivian ? 'route-source-rivian-maps' : 'route-source-mapbox'),
            width: 6 * scale,
            height: 6 * scale,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dot,
              boxShadow: (rivian && !night)
                  ? [
                      BoxShadow(
                        color: dot.withValues(alpha: 0.6),
                        blurRadius: 4 * scale,
                      ),
                    ]
                  : null,
            ),
          ));
          if (model.label.isNotEmpty) row.add(SizedBox(width: 10 * scale));
        }
        if (model.label.isNotEmpty) {
          row.add(Flexible(
            child: Text(
              model.label,
              key: const Key('intent-pill-label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 30 * scale,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
                letterSpacing: 0.2,
                height: 1.1,
              ),
            ),
          ));
        }

        return Container(
          constraints: BoxConstraints(maxWidth: 640 * scale),
          padding: EdgeInsets.symmetric(
            horizontal: 30 * scale,
            vertical: 14 * scale,
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [bg(style.top), bg(style.bottom)],
            ),
            borderRadius: BorderRadius.circular(24 * scale),
            border: Border.all(
              color: style.border.withValues(alpha: borderAlpha),
              width: style.borderWidth * scale,
            ),
            boxShadow: night
                ? null
                : [
                    BoxShadow(
                      color: style.border.withValues(alpha: glowAlpha),
                      blurRadius: 20 * scale,
                      offset: Offset(0, 6 * scale),
                    ),
                    BoxShadow(
                      color: const Color(0x88000000),
                      blurRadius: 14 * scale,
                      offset: Offset(0, 4 * scale),
                    ),
                  ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: row,
          ),
        );
      },
    );
  }
}
