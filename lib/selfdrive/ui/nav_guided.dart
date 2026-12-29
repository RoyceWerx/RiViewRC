// Nav-guided + Jetlink HUD helpers for RiView
//
// Formats FSD-style cues from openpilotRC opview_slim telemetry.
// Field shapes match longitudinalPlanSP.navGuided and optional jetlink objects;
// parsing stays defensive so stock EVPilot streams without these keys look identical.

import 'package:opview/selfdrive/ui/ui_state.dart';

/// Maneuver kind for HUD wording (turn / exit / roundabout).
enum NavManeuverKind { none, turn, exit, roundabout }

/// Direction for blinker-confirm and Auto pre-action cues.
enum NavManeuverDirection { none, left, right }

/// Parsed nav-guided state from opview_slim (defaults = feature idle / absent).
class NavGuidedState {
  bool enabled;
  bool active;
  double targetSpeedMs; // m/s — prefer targetSpeed, else vTarget
  NavManeuverKind maneuverKind;
  NavManeuverDirection maneuverDirection;
  double maneuverDistance; // m
  bool awaitingConfirm;
  double preActionS; // seconds remaining; 0 = idle
  double turnAngleDeg;
  bool geometryValid;
  bool aboutToFire;

  NavGuidedState({
    this.enabled = false,
    this.active = false,
    this.targetSpeedMs = 0.0,
    this.maneuverKind = NavManeuverKind.none,
    this.maneuverDirection = NavManeuverDirection.none,
    this.maneuverDistance = 0.0,
    this.awaitingConfirm = false,
    this.preActionS = 0.0,
    this.turnAngleDeg = 0.0,
    this.geometryValid = false,
    this.aboutToFire = false,
  });

  /// True when the planned path should get a turn-intent tint.
  bool get showPathHighlight =>
      enabled && (active || awaitingConfirm || preActionS > 0.0 || aboutToFire);

  /// Reset to stock defaults (no nav-guided cues).
  void clear() {
    enabled = false;
    active = false;
    targetSpeedMs = 0.0;
    maneuverKind = NavManeuverKind.none;
    maneuverDirection = NavManeuverDirection.none;
    maneuverDistance = 0.0;
    awaitingConfirm = false;
    preActionS = 0.0;
    turnAngleDeg = 0.0;
    geometryValid = false;
    aboutToFire = false;
  }

  NavGuidedState copy() => NavGuidedState(
        enabled: enabled,
        active: active,
        targetSpeedMs: targetSpeedMs,
        maneuverKind: maneuverKind,
        maneuverDirection: maneuverDirection,
        maneuverDistance: maneuverDistance,
        awaitingConfirm: awaitingConfirm,
        preActionS: preActionS,
        turnAngleDeg: turnAngleDeg,
        geometryValid: geometryValid,
        aboutToFire: aboutToFire,
      );
}

/// Optional Jetlink / Springbock status from opview_slim.
class JetlinkState {
  /// True once any jetlink object has been received (pill may show).
  bool present;
  bool bigActive;
  String modelName;
  bool fallbackActive;
  double frameTimeMs;
  int drops;
  String transport;

  JetlinkState({
    this.present = false,
    this.bigActive = false,
    this.modelName = '',
    this.fallbackActive = false,
    this.frameTimeMs = 0.0,
    this.drops = 0,
    this.transport = '',
  });

  void clear() {
    present = false;
    bigActive = false;
    modelName = '';
    fallbackActive = false;
    frameTimeMs = 0.0;
    drops = 0;
    transport = '';
  }

  JetlinkState copy() => JetlinkState(
        present: present,
        bigActive: bigActive,
        modelName: modelName,
        fallbackActive: fallbackActive,
        frameTimeMs: frameTimeMs,
        drops: drops,
        transport: transport,
      );
}

// -- parsing --

NavManeuverKind parseManeuverKind(dynamic raw) {
  if (raw is int) {
    switch (raw) {
      case 1:
        return NavManeuverKind.turn;
      case 2:
        return NavManeuverKind.exit;
      case 3:
        return NavManeuverKind.roundabout;
      default:
        return NavManeuverKind.none;
    }
  }
  if (raw is String) {
    switch (raw.trim().toLowerCase()) {
      case 'turn':
        return NavManeuverKind.turn;
      case 'exit':
      case 'off ramp':
      case 'offramp':
      case 'fork':
        return NavManeuverKind.exit;
      case 'roundabout':
      case 'roundabout turn':
        return NavManeuverKind.roundabout;
      default:
        return NavManeuverKind.none;
    }
  }
  return NavManeuverKind.none;
}

NavManeuverDirection parseManeuverDirection(dynamic raw) {
  if (raw is int) {
    if (raw < 0) return NavManeuverDirection.left;
    if (raw > 0) return NavManeuverDirection.right;
    return NavManeuverDirection.none;
  }
  if (raw is num) {
    final v = raw.toDouble();
    if (v < 0) return NavManeuverDirection.left;
    if (v > 0) return NavManeuverDirection.right;
    return NavManeuverDirection.none;
  }
  if (raw is String) {
    switch (raw.trim().toLowerCase()) {
      case 'left':
      case 'slight left':
      case 'sharp left':
      case 'uturn':
        return NavManeuverDirection.left;
      case 'right':
      case 'slight right':
      case 'sharp right':
        return NavManeuverDirection.right;
      default:
        return NavManeuverDirection.none;
    }
  }
  return NavManeuverDirection.none;
}

double _num(dynamic v, [double fallback = 0.0]) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v) ?? fallback;
  return fallback;
}

bool _bool(dynamic v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
  }
  return fallback;
}

int _int(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.round();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

/// Apply a raw JSON map into [target]. Missing/partial keys keep defaults.
void applyNavGuidedMap(NavGuidedState target, Map<String, dynamic>? data) {
  if (data == null) {
    target.clear();
    return;
  }

  target.enabled = _bool(data['enabled']);
  target.active = _bool(data['active']);
  target.awaitingConfirm = _bool(data['awaitingConfirm']);
  target.aboutToFire = _bool(data['aboutToFire']);
  target.geometryValid = _bool(data['geometryValid']);
  target.preActionS = _num(data['preActionS']);
  target.turnAngleDeg = _num(data['turnAngleDeg']);
  target.maneuverDistance = _num(data['maneuverDistance']);
  target.maneuverKind = parseManeuverKind(data['maneuverKind']);
  target.maneuverDirection = parseManeuverDirection(data['maneuverDirection']);

  // Prefer targetSpeed; fall back to vTarget (both m/s).
  if (data.containsKey('targetSpeed')) {
    target.targetSpeedMs = _num(data['targetSpeed']);
  } else if (data.containsKey('vTarget')) {
    target.targetSpeedMs = _num(data['vTarget']);
  } else {
    target.targetSpeedMs = 0.0;
  }
}

/// Apply a raw jetlink JSON map. Sets [present] when [data] is non-null.
void applyJetlinkMap(JetlinkState target, Map<String, dynamic>? data) {
  if (data == null) {
    target.clear();
    return;
  }

  target.present = true;
  target.bigActive = _bool(data['bigActive']);
  target.fallbackActive = _bool(data['fallbackActive']);
  target.modelName = (data['modelName'] as String?)?.trim() ?? '';
  target.frameTimeMs = _num(data['frameTimeMs']);
  target.drops = _int(data['drops']);
  target.transport = (data['transport'] as String?)?.trim() ?? '';
}

// -- HUD formatting --

String maneuverKindLabel(NavManeuverKind kind) {
  switch (kind) {
    case NavManeuverKind.turn:
      return 'turn';
    case NavManeuverKind.exit:
      return 'exit';
    case NavManeuverKind.roundabout:
      return 'roundabout';
    case NavManeuverKind.none:
      return 'turn';
  }
}

String _capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Blue slowdown badge, e.g. `Slowing for turn · 15 mph`.
String formatNavGuidedSlowdownCue(NavGuidedState ng, {required bool isMetric}) {
  final kind = maneuverKindLabel(ng.maneuverKind);
  if (ng.targetSpeedMs > 0.5) {
    final conv = isMetric ? msToKph : msToMph;
    final unit = isMetric ? 'km/h' : 'mph';
    final speed = (ng.targetSpeedMs * conv).round();
    return 'Slowing for $kind · $speed $unit';
  }
  return 'Slowing for $kind';
}

/// Distance label for blinker-confirm (metric metres / imperial feet-or-miles).
String formatManeuverDistance(double meters, {required bool isMetric}) {
  if (meters < 0) return '';
  if (isMetric) {
    if (meters < 1000) {
      final rounded = (meters / 10).round() * 10;
      return '$rounded m';
    }
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }
  const meterToFoot = 3.28084;
  const meterToMile = 0.000621371;
  if (meters < 300) {
    final feet = (meters * meterToFoot / 50).round() * 50;
    return '$feet ft';
  }
  return '${(meters * meterToMile).toStringAsFixed(1)} mi';
}

/// Blinker-confirm banner, e.g. `Signal ← to take turn · 120 m`.
String formatNavGuidedBlinkerConfirmCue(NavGuidedState ng, {required bool isMetric}) {
  final kind = maneuverKindLabel(ng.maneuverKind);
  final arrow = switch (ng.maneuverDirection) {
    NavManeuverDirection.left => '←',
    NavManeuverDirection.right => '→',
    NavManeuverDirection.none => '',
  };
  final dist = formatManeuverDistance(ng.maneuverDistance, isMetric: isMetric);
  final base = arrow.isEmpty
      ? 'Signal to take $kind'
      : 'Signal $arrow to take $kind';
  return dist.isEmpty ? base : '$base · $dist';
}

/// Auto pre-action countdown, e.g. `→ Turn right in 1.7s`.
String formatNavGuidedPreActionCue(NavGuidedState ng) {
  final kind = _capitalize(maneuverKindLabel(ng.maneuverKind));
  final side = switch (ng.maneuverDirection) {
    NavManeuverDirection.left => 'left',
    NavManeuverDirection.right => 'right',
    NavManeuverDirection.none => '',
  };
  final arrow = switch (ng.maneuverDirection) {
    NavManeuverDirection.left => '←',
    NavManeuverDirection.right => '→',
    NavManeuverDirection.none => '',
  };

  if (ng.preActionS > 0.05) {
    final label = side.isEmpty ? kind : '$kind $side';
    final prefix = arrow.isEmpty ? label : '$arrow $label';
    return '$prefix in ${ng.preActionS.toStringAsFixed(1)}s';
  }

  if (side.isEmpty) return 'Auto $kind ready';
  return 'Auto $kind $side';
}

String _transportLabel(String transport) {
  final t = transport.trim().toLowerCase();
  if (t.isEmpty) return '';
  if (t == 'usb' || t == 'usb3' || t == 'usb 3') return 'USB 3';
  return transport.trim();
}

/// Jetlink status pill text, or null when the pill should be hidden.
String? formatJetlinkStatusPill(JetlinkState jl) {
  if (!jl.present) return null;

  if (jl.fallbackActive && !jl.bigActive) {
    final name = jl.modelName.isNotEmpty ? jl.modelName : 'Chronos';
    return '$name fallback';
  }

  if (jl.bigActive || jl.modelName.isNotEmpty || jl.transport.isNotEmpty) {
    final name = jl.modelName.isNotEmpty ? jl.modelName : 'Springbock';
    final parts = <String>[name];
    final transport = _transportLabel(jl.transport);
    if (transport.isNotEmpty) parts.add(transport);
    if (jl.frameTimeMs > 0) {
      parts.add('${jl.frameTimeMs.round()} ms');
    }
    return parts.join(' · ');
  }

  // Present but empty — still show a minimal idle pill so drivers know Jetlink is linked.
  return 'Jetlink';
}

/// Which nav-guided HUD layer to show (priority: blinker > countdown > slowdown).
enum NavGuidedHudMode { none, blinkerConfirm, preAction, slowdown }

NavGuidedHudMode navGuidedHudMode(NavGuidedState ng) {
  if (!ng.enabled) return NavGuidedHudMode.none;
  if (ng.awaitingConfirm) return NavGuidedHudMode.blinkerConfirm;
  if (ng.preActionS > 0.05 || ng.aboutToFire) return NavGuidedHudMode.preAction;
  if (ng.active) return NavGuidedHudMode.slowdown;
  return NavGuidedHudMode.none;
}
