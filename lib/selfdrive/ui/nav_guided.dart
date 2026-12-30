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

/// Individual arrow direction inside a multi-lane turn-lane hint.
enum NavLaneArrow { left, slightLeft, straight, slightRight, right, uturn }

/// One lane in a Google Maps / navInstruction multi-lane guidance banner.
class NavLaneHint {
  final List<NavLaneArrow> directions;
  final bool active;

  const NavLaneHint({
    required this.directions,
    required this.active,
  });

  NavLaneArrow get primaryDirection =>
      directions.isNotEmpty ? directions.first : NavLaneArrow.straight;
}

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

  /// PR #9 route source stamp: "rivian_google_maps" | "mapbox_fallback" | "".
  String routeSource;

  /// PR #10 hold reason: "" / "none" | "blindspot" | "road_edge" |
  /// "speed_high" | "driver_override" | "stale_nav".
  String blockReason;

  /// PR #10 highway-exit lane prep active.
  bool lanePrepActive;

  /// Multi-lane turn/exit hints from navInstruction.lanes (left-to-right).
  List<NavLaneHint> lanes;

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
    this.routeSource = '',
    this.blockReason = '',
    this.lanePrepActive = false,
    this.lanes = const [],
  });

  /// Route source classification for the compact nav pill.
  NavRouteSource get routeSourceKind => parseRouteSource(routeSource);

  /// Normalized hold reason ('' when none / unknown).
  String get blockReasonKey => normalizeBlockReason(blockReason);

  /// True when a maneuver is being held for a known reason.
  bool get isBlocked => blockReasonKey.isNotEmpty;

  /// True when the exit target-lane carpet should be drawn.
  bool get showLanePrepCarpet =>
      lanePrepActive &&
      (maneuverKind == NavManeuverKind.exit ||
          maneuverKind == NavManeuverKind.none);

  /// True when the compact route-status pill has anything to show.
  bool get hasRouteStatus =>
      routeSourceKind != NavRouteSource.unknown ||
      isBlocked ||
      lanePrepActive;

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
    routeSource = '';
    blockReason = '';
    lanePrepActive = false;
    lanes = const [];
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
        routeSource: routeSource,
        blockReason: blockReason,
        lanePrepActive: lanePrepActive,
        lanes: List<NavLaneHint>.unmodifiable(lanes),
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

  /// Optional active engine tag (e.g. "Springbock-stock" / "Springbock-v3"),
  /// present only when the Jetson A/B slot telemetry publishes it.
  String activeModelTag;

  /// Optional Jetson SoC temperature (°C), Jetlink p95 latency (ms), and
  /// active TensorRT .plan SHA for silent health dot + 5090 manifest stamping.
  double tempC;
  double p95Ms;
  String planSha;

  JetlinkState({
    this.present = false,
    this.bigActive = false,
    this.modelName = '',
    this.fallbackActive = false,
    this.frameTimeMs = 0.0,
    this.drops = 0,
    this.transport = '',
    this.activeModelTag = '',
    this.tempC = 0.0,
    this.p95Ms = 0.0,
    this.planSha = '',
  });

  void clear() {
    present = false;
    bigActive = false;
    modelName = '';
    fallbackActive = false;
    frameTimeMs = 0.0;
    drops = 0;
    transport = '';
    activeModelTag = '';
    tempC = 0.0;
    p95Ms = 0.0;
    planSha = '';
  }

  /// Short .plan SHA (7 chars) when published, or ''.
  String get shortPlanSha {
    final s = planSha.trim();
    if (s.isEmpty) return '';
    return s.length > 7 ? s.substring(0, 7) : s;
  }

  /// Best active-model tag for Flag Moment export ('' when Jetlink absent).
  String get activeModelLabel {
    if (!present) return '';
    if (activeModelTag.isNotEmpty) return activeModelTag;
    if (fallbackActive && !bigActive) {
      return modelName.isNotEmpty ? modelName : 'Chronos';
    }
    return modelName.isNotEmpty ? modelName : 'Springbock';
  }

  JetlinkState copy() => JetlinkState(
        present: present,
        bigActive: bigActive,
        modelName: modelName,
        fallbackActive: fallbackActive,
        frameTimeMs: frameTimeMs,
        drops: drops,
        transport: transport,
        activeModelTag: activeModelTag,
        tempC: tempC,
        p95Ms: p95Ms,
        planSha: planSha,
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

NavLaneArrow? parseNavLaneArrow(dynamic raw) {
  if (raw is int) {
    return switch (raw) {
      1 => NavLaneArrow.left,
      2 => NavLaneArrow.slightLeft,
      3 => NavLaneArrow.straight,
      4 => NavLaneArrow.slightRight,
      5 => NavLaneArrow.right,
      6 => NavLaneArrow.uturn,
      _ => null,
    };
  }
  if (raw is String) {
    return switch (raw.trim().toLowerCase()) {
      'left' || 'sharp left' || 'sharp_left' => NavLaneArrow.left,
      'slight left' || 'slight_left' || 'slightleft' => NavLaneArrow.slightLeft,
      'straight' || 'none' => NavLaneArrow.straight,
      'slight right' || 'slight_right' || 'slightright' => NavLaneArrow.slightRight,
      'right' || 'sharp right' || 'sharp_right' => NavLaneArrow.right,
      'uturn' || 'u-turn' || 'u_turn' => NavLaneArrow.uturn,
      _ => null,
    };
  }
  return null;
}

/// Parse cereal navInstruction.lanes or opview_slim lanes list.
List<NavLaneHint> parseNavLaneHints(dynamic raw) {
  if (raw is! List) return const [];
  final out = <NavLaneHint>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final rawDirs = item['directions'] ?? item['indications'] ?? item['arrows'];
    final dirs = <NavLaneArrow>[];
    if (rawDirs is List) {
      for (final d in rawDirs) {
        final parsed = parseNavLaneArrow(d);
        if (parsed != null) dirs.add(parsed);
      }
    } else if (rawDirs != null) {
      final parsed = parseNavLaneArrow(rawDirs);
      if (parsed != null) dirs.add(parsed);
    }
    if (dirs.isEmpty) dirs.add(NavLaneArrow.straight);
    final active = _bool(item['active'] ?? item['valid'] ?? item['recommended']);
    out.add(NavLaneHint(directions: List.unmodifiable(dirs), active: active));
  }
  return List.unmodifiable(out);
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

  // PR #9 routeSource + PR #10 blockReason / lanePrepActive (camel or snake).
  final src = _firstKey(data, const ['routeSource', 'route_source']);
  target.routeSource = src is String ? src.trim() : '';
  target.blockReason =
      normalizeBlockReason(_firstKey(data, const ['blockReason', 'block_reason']));
  target.lanePrepActive = _bool(
    _firstKey(data, const ['lanePrepActive', 'lane_prep_active']),
  );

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
  final tag = data['activeModel'] ??
      data['activeModelTag'] ??
      data['activePlan'] ??
      data['modelTag'];
  target.activeModelTag = tag is String ? tag.trim() : '';
  target.tempC = _num(
    _firstKey(data, const ['tempC', 'temp_c', 'socTempC', 'jetsonTempC']),
  );
  target.p95Ms = _num(
    _firstKey(data, const ['p95Ms', 'p95_ms', 'frameTimeP95Ms']),
  );
  final sha = _firstKey(
    data,
    const ['planSha', 'plan_sha', 'modelSha', 'model_sha', 'sha'],
  );
  target.planSha = sha is String ? sha.trim() : '';
}

/// Silent model/thermal health dot state for the existing Jetlink pill.
enum JetlinkHealthStatus {
  /// Emerald (#10B981): Springbock LoRA live (<30 ms, <70°C), YOLO healthy.
  springbockHealthy,

  /// Soft Amber (#F59E0B): jetlink-objdetd paused/degraded or high latency/temp
  /// while Springbock remains active at 20 Hz.
  objdetDegraded,

  /// Steel Blue (#60A5FA): Chronos 1.1 local fallback active.
  chronosFallback,
}

/// Classify the silent 6 dp Jetlink pill health dot from Jetlink + YOLO state.
JetlinkHealthStatus evaluateJetlinkHealth(
  JetlinkState jl, {
  String yoloStatus = '',
  double? tempC,
}) {
  if (jl.fallbackActive && !jl.bigActive) {
    return JetlinkHealthStatus.chronosFallback;
  }
  final st = yoloStatus.trim().toLowerCase();
  if (st == 'paused_budget' ||
      st == 'paused_thermal' ||
      st == 'no_frame' ||
      st == 'degraded') {
    return JetlinkHealthStatus.objdetDegraded;
  }
  final t = (tempC != null && tempC > 0) ? tempC : jl.tempC;
  if (t >= 70.0 || jl.frameTimeMs >= 30.0) {
    return JetlinkHealthStatus.objdetDegraded;
  }
  return JetlinkHealthStatus.springbockHealthy;
}

// -- PR #9 / PR #10 route source + hold reason --

/// Where the active nav route came from.
enum NavRouteSource { unknown, rivianMaps, mapbox }

NavRouteSource parseRouteSource(dynamic raw) {
  if (raw is! String) return NavRouteSource.unknown;
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return NavRouteSource.unknown;
  if (s == 'rivian_google_maps' ||
      s == 'rivian' ||
      s == 'rivian_maps' ||
      s == 'google_maps') {
    return NavRouteSource.rivianMaps;
  }
  if (s == 'mapbox_fallback' || s == 'mapbox') return NavRouteSource.mapbox;
  return NavRouteSource.unknown;
}

/// Short pill label for the route source, or '' when unknown.
String routeSourceLabel(NavRouteSource src) => switch (src) {
      NavRouteSource.rivianMaps => 'Rivian Maps',
      NavRouteSource.mapbox => 'Mapbox',
      NavRouteSource.unknown => '',
    };

const List<String> kNavBlockReasons = [
  'blindspot',
  'road_edge',
  'speed_high',
  'driver_override',
  'stale_nav',
];

/// Normalize blockReason (string or int enum) to a known key, '' for none.
String normalizeBlockReason(dynamic raw) {
  if (raw == null) return '';
  if (raw is num) {
    final i = raw.toInt();
    // 0 = none, then kNavBlockReasons order (proposal ordering).
    if (i <= 0 || i > kNavBlockReasons.length) return '';
    return kNavBlockReasons[i - 1];
  }
  if (raw is! String) return '';
  var s = raw.trim().toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
  if (s.isEmpty || s == 'none' || s == '0') return '';
  switch (s) {
    case 'bsm':
    case 'blind_spot':
    case 'blindspot_occupied':
      s = 'blindspot';
    case 'roadedge':
    case 'road_edge_blocked':
      s = 'road_edge';
    case 'speed':
    case 'too_fast':
      s = 'speed_high';
    case 'override':
    case 'driver':
      s = 'driver_override';
    case 'stale':
    case 'nav_stale':
      s = 'stale_nav';
  }
  return kNavBlockReasons.contains(s) ? s : '';
}

/// Single-line hold tag for the nav pill, '' when not blocked.
String formatNavBlockReasonTag(NavGuidedState ng) {
  switch (ng.blockReasonKey) {
    case 'blindspot':
      return 'Waiting · Blind Spot';
    case 'road_edge':
      return 'Waiting · Road Edge';
    case 'speed_high':
      return 'Slow to turn';
    case 'driver_override':
      return 'Paused · Driver';
    case 'stale_nav':
      return 'Waiting · Nav Stale';
    default:
      return '';
  }
}

/// Lane-prep tag, e.g. `Prep right lane` ('' when lane prep inactive).
String formatLanePrepTag(NavGuidedState ng) {
  if (!ng.lanePrepActive) return '';
  final side = switch (ng.maneuverDirection) {
    NavManeuverDirection.left => ' left',
    NavManeuverDirection.right => ' right',
    NavManeuverDirection.none => '',
  };
  return 'Prep$side lane';
}

/// Maneuver type string for Flag Moment export.
String maneuverKindExportName(NavManeuverKind kind) => switch (kind) {
      NavManeuverKind.turn => 'turn',
      NavManeuverKind.exit => 'exit',
      NavManeuverKind.roundabout => 'roundabout',
      NavManeuverKind.none => '',
    };

dynamic _firstKey(Map<String, dynamic> data, List<String> keys) {
  for (final k in keys) {
    if (data.containsKey(k)) return data[k];
  }
  return null;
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
