// Calm-Highway / Sharp-Intersection Adaptive AR state machine.
//
// Smoothly fades non-critical AR chrome to a calm 25% glass state during
// steady straight highway cruising (>= 55 mph, >= 3.0 s hysteresis) and
// blooms *only* the relevant AR cue back to 1.0 over 220 ms the instant an
// intersection, exit, closing lead, blind-spot occupancy, or steering lag
// occurs. Strictly respects Night Stealth hard alpha ceilings and zero-blur.

import 'dart:math';

import 'package:flutter/animation.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

// -- Calm entry / wake thresholds (Tesla FSD Design Lead finalized spec) --

/// Minimum speed for Calm-Highway entry (~55 mph).
const double kAdaptiveCalmMinSpeedMs = 24.5;

/// Continuous calm hold duration before ramping into calm state.
const double kAdaptiveCalmHysteresisS = 3.0;

/// Slow ramp duration into Calm-Highway (0.0 -> 1.0, easeInOutCubic).
const double kAdaptiveCalmEnterRampS = 0.900;

/// Fast wake / targeted cue bloom duration (1.0 -> 0.0, easeOutCubic).
const double kAdaptiveCalmWakeRampS = 0.220;

/// Maneuver distance thresholds (Schmitt hysteresis: > 400 m to enter calm,
/// <= 250 m to immediately wake).
const double kAdaptiveCalmManeuverClearM = 400.0;
const double kAdaptiveWakeManeuverM = 250.0;

/// Lead TTC / closing thresholds.
const double kAdaptiveCalmLeadTtcS = 3.5;
const double kAdaptiveWakeLeadTtcS = 3.0;
const double kAdaptiveLeadClosingVRelMs = -1.5;

/// Steering lag thresholds (degrees).
const double kAdaptiveCalmSteerLagDeg = 10.0;
const double kAdaptiveWakeSteerLagDeg = 15.0;

/// Chrome opacity restore duration after any user tap.
const double kAdaptiveChromeTapWakeS = 4.0;

// -- Opacity scaling at arCalmFactor == 1.0 (Day/Normal) --

const double kCalmPathFillScale = 0.25;
const double kCalmPathEdgeRailScale = 0.45;
const double kCalmChevronScale = 0.25;
const double kCalmAdjacentBracketScale = 0.30;
const double kCalmLeadCradleScale = 0.55;
const double kCalmChromeOpacity = 0.42;

// -- Night Stealth hard alpha ceilings: min(adaptiveAlpha, stealthCap) --

const double kStealthCapPathFill = 0.08;
const double kStealthCapChevrons = 0.18;
const double kStealthCapFloorBar = 0.45;
const double kStealthCapBsmConflict = 0.60;

/// Clamp an AR alpha against a Night Stealth hard ceiling.
double clampStealthAlpha(
  double alpha,
  double stealthCap, {
  required bool nightStealth,
}) {
  final clamped = alpha.clamp(0.0, 1.0).toDouble();
  if (!nightStealth) return clamped;
  return min(clamped, stealthCap);
}

/// Immutable per-frame Adaptive AR opacity multipliers.
class AdaptiveArSnapshot {
  /// 0.0 = sharp/active, 1.0 = calm highway.
  final double arCalmFactor;

  /// Targeted per-cue bloom factors (0.0 = calm, 1.0 = full bloom).
  final double pathBloom;
  final double slowdownBarBloom;
  final double exitCarpetBloom;
  final double bsmBloom;
  final double leadBloom;

  /// Opacity for top-right mode pills & collapsed bottom Controls pill.
  /// Speed + MAX card is NEVER scaled by this (always 1.0).
  final double chromeOpacity;

  const AdaptiveArSnapshot({
    required this.arCalmFactor,
    required this.pathBloom,
    required this.slowdownBarBloom,
    required this.exitCarpetBloom,
    required this.bsmBloom,
    required this.leadBloom,
    required this.chromeOpacity,
  });

  /// Full-contrast AR (Adaptive AR disabled or fully sharp).
  static const AdaptiveArSnapshot full = AdaptiveArSnapshot(
    arCalmFactor: 0.0,
    pathBloom: 1.0,
    slowdownBarBloom: 1.0,
    exitCarpetBloom: 1.0,
    bsmBloom: 1.0,
    leadBloom: 1.0,
    chromeOpacity: 1.0,
  );

  /// Fully calm highway glass state (for tests / preview renders).
  static const AdaptiveArSnapshot calm = AdaptiveArSnapshot(
    arCalmFactor: 1.0,
    pathBloom: 0.0,
    slowdownBarBloom: 0.0,
    exitCarpetBloom: 0.0,
    bsmBloom: 0.0,
    leadBloom: 0.0,
    chromeOpacity: kCalmChromeOpacity,
  );

  double _scaleFor(double calmFloor, double cueBloom) {
    final effectiveCalm = (arCalmFactor * (1.0 - cueBloom)).clamp(0.0, 1.0);
    return 1.0 + (calmFloor - 1.0) * effectiveCalm;
  }

  /// Path ribbon fill multiplier: 1.0 -> 0.25 at calm.
  double get pathFillScale => _scaleFor(kCalmPathFillScale, pathBloom);

  /// Path edge rail multiplier: 1.0 -> 0.45 at calm.
  double get pathEdgeRailScale => _scaleFor(kCalmPathEdgeRailScale, pathBloom);

  /// Flowing chevron multiplier: 1.0 -> 0.25 at calm.
  double get chevronScale => _scaleFor(kCalmChevronScale, pathBloom);

  /// Adjacent L-bracket multiplier: 1.0 -> 0.30 at calm.
  double get adjacentBracketScale =>
      _scaleFor(kCalmAdjacentBracketScale, bsmBloom);

  /// Lead U-cradle multiplier: 1.0 -> 0.55 at calm (never disappears).
  double get leadCradleScale => _scaleFor(kCalmLeadCradleScale, leadBloom);

  /// Asphalt slowdown floor bar multiplier (blooms to 1.0 on maneuver/TTC).
  double get slowdownBarScale => _scaleFor(0.35, slowdownBarBloom);

  /// Exit lane-prep carpet multiplier (blooms to 1.0 on exit/lane prep).
  double get exitCarpetScale => _scaleFor(0.35, exitCarpetBloom);

  /// BSM edge arc multiplier (blooms to 1.0 on BSM occupancy).
  double get bsmArcScale => _scaleFor(0.45, bsmBloom);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AdaptiveArSnapshot &&
        (other.arCalmFactor - arCalmFactor).abs() < 1e-4 &&
        (other.pathBloom - pathBloom).abs() < 1e-4 &&
        (other.slowdownBarBloom - slowdownBarBloom).abs() < 1e-4 &&
        (other.exitCarpetBloom - exitCarpetBloom).abs() < 1e-4 &&
        (other.bsmBloom - bsmBloom).abs() < 1e-4 &&
        (other.leadBloom - leadBloom).abs() < 1e-4 &&
        (other.chromeOpacity - chromeOpacity).abs() < 1e-4;
  }

  @override
  int get hashCode => Object.hash(
        (arCalmFactor * 1000).round(),
        (pathBloom * 1000).round(),
        (slowdownBarBloom * 1000).round(),
        (exitCarpetBloom * 1000).round(),
        (bsmBloom * 1000).round(),
        (leadBloom * 1000).round(),
        (chromeOpacity * 1000).round(),
      );
}

/// Evaluates live [UIState] at 60 FPS with hysteresis and curved ramps.
class AdaptiveArController {
  /// Raw linear ramp progress in [0.0, 1.0] (0 = sharp, 1 = calm).
  double _calmLinear = 0.0;
  bool _enteringCalm = false;

  /// Continuous time all calm-entry conditions have held.
  double _calmHoldS = 0.0;

  /// Whether we are currently latched in the calm regime.
  bool _inCalmRegime = false;

  /// Per-cue linear bloom progress in [0.0, 1.0].
  double _pathBloomLin = 1.0;
  double _slowdownBloomLin = 1.0;
  double _exitCarpetBloomLin = 1.0;
  double _bsmBloomLin = 1.0;
  double _leadBloomLin = 1.0;

  /// Remaining seconds of full-opacity chrome after a user tap.
  double _chromeTapWakeS = 0.0;

  AdaptiveArSnapshot _snapshot = AdaptiveArSnapshot.full;
  AdaptiveArSnapshot get snapshot => _snapshot;

  double get calmHoldSeconds => _calmHoldS;
  bool get inCalmRegime => _inCalmRegime;

  /// Call on any HUD tap to restore top-right pills & collapsed Controls pill
  /// to full 1.0 opacity for 4.0 seconds.
  void notifyUserInteraction() {
    _chromeTapWakeS = kAdaptiveChromeTapWakeS;
  }

  /// Force directly into Calm-Highway state (used by Demo Mode preview).
  void forceCalmForDemo() {
    _calmHoldS = kAdaptiveCalmHysteresisS;
    _inCalmRegime = true;
    _enteringCalm = true;
    _calmLinear = 1.0;
    _pathBloomLin = 0.0;
    _slowdownBloomLin = 0.0;
    _exitCarpetBloomLin = 0.0;
    _bsmBloomLin = 0.0;
    _leadBloomLin = 0.0;
    _chromeTapWakeS = 0.0;
    _snapshot = AdaptiveArSnapshot.calm;
  }

  /// Reset to full-contrast sharp AR.
  void reset() {
    _calmHoldS = 0.0;
    _inCalmRegime = false;
    _enteringCalm = false;
    _calmLinear = 0.0;
    _pathBloomLin = 1.0;
    _slowdownBloomLin = 1.0;
    _exitCarpetBloomLin = 1.0;
    _bsmBloomLin = 1.0;
    _leadBloomLin = 1.0;
    _chromeTapWakeS = 0.0;
    _snapshot = AdaptiveArSnapshot.full;
  }

  /// Extract lead TTC (seconds) and vRel (m/s) from [UIState.leadOne].
  static (bool present, double ttc, double vRel) _leadMetrics(UIState state) {
    final lead = state.leadOne;
    if (lead == null) return (false, double.infinity, 0.0);
    final status = lead['status'];
    if (status is bool && !status) return (false, double.infinity, 0.0);
    final dRel = (lead['dRel'] as num?)?.toDouble();
    final vRel = (lead['vRel'] as num?)?.toDouble() ?? 0.0;
    if (dRel == null || dRel <= 0) return (false, double.infinity, 0.0);
    final ttc = vRel < -0.05 ? dRel / (-vRel) : double.infinity;
    return (true, ttc, vRel);
  }

  /// Check if ALL 5 calm-entry conditions hold on this frame.
  static bool isCalmConditionMet(UIState state) {
    final engaged = state.enabled || state.status == UIStatus.engaged;
    if (!engaged || state.vEgo < kAdaptiveCalmMinSpeedMs) return false;

    final ng = state.navGuided;
    if (ng.active || ng.awaitingConfirm || ng.lanePrepActive || ng.isBlocked) {
      return false;
    }
    if (ng.maneuverDistance > 0 &&
        ng.maneuverDistance <= kAdaptiveCalmManeuverClearM) {
      return false;
    }

    final (leadPresent, ttc, vRel) = _leadMetrics(state);
    if (leadPresent &&
        (ttc <= kAdaptiveCalmLeadTtcS || vRel <= kAdaptiveLeadClosingVRelMs)) {
      return false;
    }

    if (state.leftBlindspot ||
        state.rightBlindspot ||
        state.leftBlinker ||
        state.rightBlinker) {
      return false;
    }

    if (state.steerLagDeg >= kAdaptiveCalmSteerLagDeg) return false;

    return true;
  }

  /// Advance state machine by [dt] seconds.
  AdaptiveArSnapshot step(
    UIState state,
    double dt, {
    bool enabled = true,
  }) {
    if (!enabled) {
      _snapshot = AdaptiveArSnapshot.full;
      return _snapshot;
    }
    final stepDt = dt.isFinite && dt > 0 ? dt : 0.0;

    if (_chromeTapWakeS > 0 && stepDt > 0) {
      _chromeTapWakeS = max(0.0, _chromeTapWakeS - stepDt);
    }

    final engaged = state.enabled || state.status == UIStatus.engaged;
    final ng = state.navGuided;
    final (leadPresent, ttc, vRel) = _leadMetrics(state);
    final steerLag = state.steerLagDeg;

    // Individual wake triggers (targeted cue blooms).
    final maneuverNear =
        ng.maneuverDistance > 0 && ng.maneuverDistance <= kAdaptiveWakeManeuverM;
    final leadWake = leadPresent &&
        (ttc < kAdaptiveWakeLeadTtcS || vRel <= kAdaptiveLeadClosingVRelMs);
    final bsmWake = state.leftBlindspot || state.rightBlindspot;
    final blinkerWake = state.leftBlinker || state.rightBlinker;
    final steerLagWake = steerLag >= kAdaptiveWakeSteerLagDeg;
    final navEventWake =
        ng.active || ng.awaitingConfirm || ng.lanePrepActive || ng.isBlocked;

    final anyWake = !engaged ||
        state.vEgo < kAdaptiveCalmMinSpeedMs ||
        maneuverNear ||
        navEventWake ||
        leadWake ||
        bsmWake ||
        blinkerWake ||
        steerLagWake;

    final calmMet = isCalmConditionMet(state);

    if (anyWake) {
      _calmHoldS = 0.0;
      _inCalmRegime = false;
    } else if (calmMet) {
      _calmHoldS += stepDt;
      if (_calmHoldS >= kAdaptiveCalmHysteresisS) {
        _inCalmRegime = true;
      }
    } else {
      // Inside Schmitt deadband (e.g. 250 m < dist <= 400 m, 3.0 <= TTC <= 3.5,
      // 10° <= lag < 15°): do not accumulate new calm entry time, but do not
      // jolt out if already calm.
      if (!_inCalmRegime) {
        _calmHoldS = 0.0;
      }
    }

    // Ramp arCalmFactor: 900 ms easeInOutCubic in, 220 ms easeOutCubic out.
    if (_inCalmRegime) {
      _enteringCalm = true;
      if (stepDt > 0) {
        _calmLinear =
            (_calmLinear + stepDt / kAdaptiveCalmEnterRampS).clamp(0.0, 1.0);
      }
    } else {
      _enteringCalm = false;
      if (stepDt > 0) {
        _calmLinear =
            (_calmLinear - stepDt / kAdaptiveCalmWakeRampS).clamp(0.0, 1.0);
      }
    }

    final double arCalmFactor;
    if (_enteringCalm) {
      arCalmFactor = Curves.easeInOutCubic.transform(_calmLinear);
    } else {
      // Waking from 1.0 -> 0.0 with easeOutCubic: as progress goes 0 -> 1,
      // factor drops fast at start and settles smoothly at 0.0.
      final wakeProgress = (1.0 - _calmLinear).clamp(0.0, 1.0);
      arCalmFactor = 1.0 - Curves.easeOutCubic.transform(wakeProgress);
    }

    // Targeted per-cue bloom channels (220 ms wake, 900 ms calm settle).
    final wantPath = !engaged ||
        state.vEgo < kAdaptiveCalmMinSpeedMs ||
        maneuverNear ||
        navEventWake ||
        blinkerWake ||
        steerLagWake;
    final wantSlowdown = maneuverNear || ng.active || leadWake;
    final wantExitCarpet =
        ng.lanePrepActive || (maneuverNear && ng.showLanePrepCarpet);
    final wantBsm = bsmWake || (blinkerWake && bsmWake);
    final wantLead = leadWake;

    _pathBloomLin = _stepCue(_pathBloomLin, wantPath, stepDt);
    _slowdownBloomLin = _stepCue(_slowdownBloomLin, wantSlowdown, stepDt);
    _exitCarpetBloomLin = _stepCue(_exitCarpetBloomLin, wantExitCarpet, stepDt);
    _bsmBloomLin = _stepCue(_bsmBloomLin, wantBsm, stepDt);
    _leadBloomLin = _stepCue(_leadBloomLin, wantLead, stepDt);

    final baseChrome =
        1.0 + (kCalmChromeOpacity - 1.0) * arCalmFactor;
    final chromeOpacity = _chromeTapWakeS > 0 ? 1.0 : baseChrome;

    _snapshot = AdaptiveArSnapshot(
      arCalmFactor: arCalmFactor,
      pathBloom: Curves.easeOutCubic.transform(_pathBloomLin),
      slowdownBarBloom: Curves.easeOutCubic.transform(_slowdownBloomLin),
      exitCarpetBloom: Curves.easeOutCubic.transform(_exitCarpetBloomLin),
      bsmBloom: Curves.easeOutCubic.transform(_bsmBloomLin),
      leadBloom: Curves.easeOutCubic.transform(_leadBloomLin),
      chromeOpacity: chromeOpacity,
    );
    return _snapshot;
  }

  static double _stepCue(double current, bool active, double dt) {
    if (dt <= 0) return current;
    if (active) {
      return (current + dt / kAdaptiveCalmWakeRampS).clamp(0.0, 1.0);
    }
    return (current - dt / kAdaptiveCalmEnterRampS).clamp(0.0, 1.0);
  }
}
