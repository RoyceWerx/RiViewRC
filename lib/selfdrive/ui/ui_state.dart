// UI state — the single source of truth
// ported from openpilot selfdrive/ui/ui_state.py
//
// one ChangeNotifier, fed by telemetry parser.
// data-driven refresh: notifyListeners on modelV2 arrival.

import 'package:flutter/foundation.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/services/nav_destination.dart';
import 'package:opview/selfdrive/ui/onroad/ar_homography.dart';

// -- constants --

const uiBorderSize = 30;
const setSpeedNA = 255;
const kmToMile = 0.621371;
const msToKph = 3.6;
const msToMph = 2.23694;

// -- engagement status (matches ui_state.py UIStatus) --

enum UIStatus { disengaged, engaged, override_ }

// -- state --

class UIState extends ChangeNotifier {
  // engagement
  UIStatus status = UIStatus.disengaged;
  bool started = false;

  // carState
  // livePose (orientationNED & angularVelocityDevice for AR homography)
  double livePoseRollRad = 0.0;
  double livePosePitchRad = 0.0;
  double livePoseYawRad = 0.0;
  List<double> livePoseAngularVelDevice = [0.0, 0.0, 0.0];
  int livePoseLogMonoTimeNs = 0;
  bool hasLivePose = false;
  double _livePoseRefPitchRad = 0.0;
  double _livePoseRefRollRad = 0.0;
  double _livePoseRefYawRad = 0.0;
  bool _livePoseRefInitialized = false;

  // 250 ms timestamp-locked ring buffer for video-to-telemetry AR homography
  final ArTelemetryRingBuffer arTelemetryRing = ArTelemetryRingBuffer();
  double lastModelTimestampMs = 0.0;
  int _syntheticModelClockMs = 0;

  // gpsLocationExternal / gpsLocation (for Auto Dusk/Dawn Night Stealth)
  double? gpsLatitude;
  double? gpsLongitude;
  bool hasGpsFix = false;

  double vEgo = 0.0;
  double vEgoCluster = 0.0;
  double vCruiseCluster = 0.0;
  bool vEgoClusterSeen = false;
  double steeringAngleDeg = 0.0;
  double aEgo = 0.0;
  double lateralG = 0.0;
  bool leftBlindspot = false;
  bool rightBlindspot = false;
  bool leftBlinker = false;
  bool rightBlinker = false;
  bool brakePressed = false;
  String gearShifter = '';
  bool standstill = false;
  bool steeringPressed = false;
  bool longActive = false;
  bool latActive = false;
  bool latActiveSeen = false;
  double desiredSteerDeg = 0.0;
  bool desiredSteerDegSeen = false;

  /// True when lateral steering control is active (falls back to engaged).
  bool get isLatActive =>
      latActiveSeen ? latActive : (enabled || status == UIStatus.engaged);

  /// Absolute steering lag |desired - actual| in degrees (0 when unseen).
  double get steerLagDeg =>
      desiredSteerDegSeen ? (desiredSteerDeg - steeringAngleDeg).abs() : 0.0;

  /// Signed steering lag (desired - actual) in degrees (openpilot CCW + = left).
  double get steerLagSignedDeg =>
      desiredSteerDegSeen ? (desiredSteerDeg - steeringAngleDeg) : 0.0;

  // optional route identifier (for Flag Moment metadata)
  String routeName = '';

  // rolling Jetlink inference latency samples (ms) for telemetry sparkline
  final List<double> jetlinkLatencyHistory = [];
  static const int maxJetlinkHistory = 24;

  void recordJetlinkLatency(double ms) {
    if (ms <= 0) return;
    jetlinkLatencyHistory.add(ms);
    if (jetlinkLatencyHistory.length > maxJetlinkHistory) {
      jetlinkLatencyHistory.removeAt(0);
    }
  }

  // selfdriveState
  bool enabled = false;
  bool experimentalMode = false;
  String alertText1 = '';
  String alertText2 = '';
  int alertSize = 0;     // 0=none, 1=small, 2=mid, 3=full
  int alertStatus = 0;   // 0=normal, 1=userPrompt, 2=critical
  String openpilotState = '';

  // controlsState
  double vCruiseDEPRECATED = 0.0;

  // modelV2 — raw lists from cereal
  List<double> pathX = [];
  List<double> pathY = [];
  List<double> pathZ = [];
  List<List<double>> laneLineX = [[], [], [], []];
  List<List<double>> laneLineY = [[], [], [], []];
  List<List<double>> laneLineZ = [[], [], [], []];
  List<double> laneLineProbs = [0, 0, 0, 0];
  List<List<double>> roadEdgeX = [[], []];
  List<List<double>> roadEdgeY = [[], []];
  List<List<double>> roadEdgeZ = [[], []];
  List<double> roadEdgeStds = [0, 0];
  List<double> accelerationX = [];

  // liveCalibration
  List<double> rpyCalib = [];
  List<double> wideFromDeviceEuler = [];
  String calStatus = '';
  List<double> calibHeight = [];

  // radarState
  Map<String, dynamic>? leadOne;
  Map<String, dynamic>? leadTwo;
  List<Map<String, dynamic>> trafficVehicles = [];

  // Multi-lane surrounding vehicles (optional `liveTracks` message, or the
  // `radarTracks` cereal service's `points`). Empty => fallback to leads.
  List<Map<String, dynamic>> liveTracks = const [];

  /// True when [liveTracks] came from the radarTracks cereal service, whose
  /// dRel is in the radar frame (needs kRadarToCamera).
  bool liveTracksFromRadar = false;

  // Future Jetson YOLO sidecar detections (`jetlinkDetections`, or `objs`
  // embedded in a liveTracks message). Normalized road-cam boxes.
  List<YoloObject> yoloObjects = const [];
  String yoloStatus = '';
  double yoloDetMs = 0.0;
  double yoloHz = 0.0;
  int yoloPayloadTsMs = 0;
  int yoloReceivedAtMs = 0;
  double yoloTempC = 0.0;
  String activeScenario = '';

  /// True when YOLO detections arrived within [maxAgeMs] (default 600 ms).
  bool isYoloFresh({int? nowMs, int maxAgeMs = 600}) {
    if (yoloObjects.isEmpty || yoloReceivedAtMs <= 0) return false;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (now - yoloReceivedAtMs) <= maxAgeMs;
  }

  /// Jetlink p95 latency in ms (explicit telemetry p95, else computed from
  /// rolling latency samples, else current frameTimeMs).
  double get jetlinkP95Ms {
    if (jetlink.p95Ms > 0) return jetlink.p95Ms;
    if (jetlinkLatencyHistory.isNotEmpty) {
      final sorted = [...jetlinkLatencyHistory]..sort();
      final idx = ((sorted.length - 1) * 0.95).ceil().clamp(0, sorted.length - 1);
      return sorted[idx];
    }
    return jetlink.frameTimeMs;
  }

  // longitudinalPlan
  bool allowThrottle = true;

  // throttle blend — smooth fade between throttle/no-throttle path colors
  // first-order filter: tau=0.25s, updated at modelV2 rate (~20Hz)
  double throttleBlend = 1.0; // 1.0 = full throttle colors, 0.0 = no-throttle

  // deviceState / roadCameraState — for camera intrinsics lookup
  String deviceType = '';
  String sensor = '';

  // is_metric. RiViewRC defaults to mph (Royce's US R1S); the comma's own
  // IsMetric setting overrides this when opviewParams arrives.
  bool isMetric = false;

  // active camera: 'road' or 'wideRoad' (switches on experimental mode)
  String streamType = 'road';

  // nav-guided + jetlink (optional opview_slim objects from openpilotRC)
  // defaults keep stock EVPilot / upstream streams visually identical
  final NavGuidedState navGuided = NavGuidedState();

  /// Active user-submitted or Google-Maps-shared destination (Park Preview & Armed Launch).
  NavDestination? activeDestination;

  void setActiveDestination(NavDestination? dest) {
    activeDestination = dest;
    notifyListeners();
  }

  void clearActiveDestination() {
    if (activeDestination == null) return;
    activeDestination = null;
    notifyListeners();
  }
  final JetlinkState jetlink = JetlinkState();

  // connection state — drives "Connecting..." overlay + screen wake lock
  bool isConnected = false;

  // rolling status log shown on the connecting overlay (newest last)
  final List<String> connectionLog = [];
  static const _maxLogLines = 8;

  void addConnectionStatus(String msg) {
    connectionLog.add(msg);
    if (connectionLog.length > _maxLogLines) connectionLog.removeAt(0);
  }

  /// monotonic version counter — incremented on each notify.
  /// used by painters to detect state changes in shouldRepaint.
  int version = 0;

  /// notify listeners and bump version
  void _notify() {
    version++;
    notifyListeners();
  }

  /// force immediate notify (for connection state changes)
  void notifyNow() {
    _notify();
  }

  // -- apply methods: one per cereal service --

  void applyCarState(Map<String, dynamic> data) {
    vEgo = (data['vEgo'] as num?)?.toDouble() ?? 0.0;
    vEgoCluster = (data['vEgoCluster'] as num?)?.toDouble() ?? 0.0;
    vCruiseCluster = (data['vCruiseCluster'] as num?)?.toDouble() ?? 0.0;
    if (!vEgoClusterSeen && vEgoCluster != 0.0) vEgoClusterSeen = true;
    steeringAngleDeg = (data['steeringAngleDeg'] as num?)?.toDouble() ?? steeringAngleDeg;
    aEgo = (data['aEgo'] as num?)?.toDouble() ?? aEgo;
    if (data.containsKey('aEgoLat') && data['aEgoLat'] is num) {
      lateralG = ((data['aEgoLat'] as num).toDouble()) / 9.80665;
    } else if (data.containsKey('steeringAngleDeg')) {
      // Estimate lateral G for R1S (3.45m wheelbase, ~14.5:1 steering ratio)
      final steerRad = steeringAngleDeg * 3.141592653589793 / 180.0;
      final wheelRad = steerRad / 14.5;
      final aLat = (vEgo * vEgo * wheelRad) / 3.45;
      lateralG = (aLat / 9.80665).clamp(-1.2, 1.2);
    }
    if (data.containsKey('leftBlindspot')) {
      leftBlindspot = data['leftBlindspot'] as bool? ?? false;
    }
    if (data.containsKey('rightBlindspot')) {
      rightBlindspot = data['rightBlindspot'] as bool? ?? false;
    }
    if (data.containsKey('leftBlinker')) {
      leftBlinker = data['leftBlinker'] as bool? ?? false;
    }
    if (data.containsKey('rightBlinker')) {
      rightBlinker = data['rightBlinker'] as bool? ?? false;
    }
    if (data.containsKey('brakePressed')) {
      brakePressed = parseBoolParam(data['brakePressed']) ?? false;
    }
    if (data.containsKey('gearShifter')) {
      final g = data['gearShifter'];
      if (g is String) {
        gearShifter = g.trim().toLowerCase();
      } else if (g is num) {
        gearShifter = switch (g.toInt()) {
          1 => 'park',
          2 => 'drive',
          3 => 'neutral',
          4 => 'reverse',
          _ => '',
        };
      }
    }
    if (data.containsKey('standstill')) {
      standstill = parseBoolParam(data['standstill']) ?? false;
    }
    if (data.containsKey('steeringPressed')) {
      steeringPressed = parseBoolParam(data['steeringPressed']) ?? false;
    }
    // no notify — picked up on next modelV2
  }

  void applyCarControl(Map<String, dynamic> data) {
    if (data.containsKey('longActive')) {
      longActive = parseBoolParam(data['longActive']) ?? longActive;
    }
    if (data.containsKey('latActive')) {
      final v = parseBoolParam(data['latActive']);
      if (v != null) {
        latActive = v;
        latActiveSeen = true;
      }
    }
    final actuators = data['actuators'];
    if (actuators is Map && actuators['steeringAngleDeg'] is num) {
      desiredSteerDeg = (actuators['steeringAngleDeg'] as num).toDouble();
      desiredSteerDegSeen = true;
    } else if (data['desiredSteerDeg'] is num) {
      desiredSteerDeg = (data['desiredSteerDeg'] as num).toDouble();
      desiredSteerDegSeen = true;
    }
    // no notify — picked up on next modelV2
  }

  void applySelfdriveState(Map<String, dynamic> data) {
    enabled = data['enabled'] as bool? ?? false;
    experimentalMode = data['experimentalMode'] as bool? ?? false;
    alertText1 = data['alertText1'] as String? ?? '';
    alertText2 = data['alertText2'] as String? ?? '';
    alertSize = _alertSizeFromString(data['alertSize']);
    alertStatus = _alertStatusFromString(data['alertStatus']);
    openpilotState = data['state'] as String? ?? '';

    // update engagement status
    started = true;
    if (openpilotState == 'preEnabled' || openpilotState == 'overriding') {
      status = UIStatus.override_;
    } else {
      status = enabled ? UIStatus.engaged : UIStatus.disengaged;
    }
    // no notify — picked up on next modelV2
  }

  void applyControlsState(Map<String, dynamic> data) {
    vCruiseDEPRECATED = (data['vCruiseDEPRECATED'] as num?)?.toDouble() ?? 0.0;
    if (data['desiredSteerDeg'] is num) {
      desiredSteerDeg = (data['desiredSteerDeg'] as num).toDouble();
      desiredSteerDegSeen = true;
    } else {
      final latState = data['lateralControlState'];
      if (latState is Map) {
        final angleState = latState['angleState'];
        if (angleState is Map && angleState['steeringAngleDesiredDeg'] is num) {
          desiredSteerDeg =
              (angleState['steeringAngleDesiredDeg'] as num).toDouble();
          desiredSteerDegSeen = true;
        }
      }
    }
    // no notify — picked up on next modelV2
  }

  void applyModelV2(Map<String, dynamic> data) {
    _fillDoubles(pathX, data['position']?['x']);
    _fillDoubles(pathY, data['position']?['y']);
    _fillDoubles(pathZ, data['position']?['z']);

    final lanes = data['laneLines'] as List? ?? [];
    for (int i = 0; i < 4 && i < lanes.length; i++) {
      _fillDoubles(laneLineX[i], lanes[i]['x']);
      _fillDoubles(laneLineY[i], lanes[i]['y']);
      _fillDoubles(laneLineZ[i], lanes[i]['z']);
    }
    _fillDoublesFixed(laneLineProbs, data['laneLineProbs'], 4);

    final edges = data['roadEdges'] as List? ?? [];
    for (int i = 0; i < 2 && i < edges.length; i++) {
      _fillDoubles(roadEdgeX[i], edges[i]['x']);
      _fillDoubles(roadEdgeY[i], edges[i]['y']);
      _fillDoubles(roadEdgeZ[i], edges[i]['z']);
    }
    _fillDoublesFixed(roadEdgeStds, data['roadEdgeStds'], 2);
    _fillDoubles(accelerationX, data['acceleration']?['x']);

    // smooth throttle blend: first-order filter (tau=0.25s at ~20Hz → k≈0.167)
    const k = 0.167; // dt / (tau + dt) = 0.05 / (0.25 + 0.05)
    final target = allowThrottle ? 1.0 : 0.0;
    throttleBlend = throttleBlend + k * (target - throttleBlend);

    // Record timestamped snapshot in 250 ms AR homography ring buffer
    final rawMono = data['logMonoTime'] ?? data['timestampEof'];
    double tsMs;
    if (rawMono is num && rawMono > 0) {
      // Cereal logMonoTime / timestampEof are nanoseconds; convert to ms.
      tsMs = rawMono > 1e12 ? rawMono.toDouble() / 1e6 : rawMono.toDouble();
    } else {
      _syntheticModelClockMs += 50; // ~20 Hz nominal modelV2 cadence
      tsMs = _syntheticModelClockMs.toDouble();
    }
    lastModelTimestampMs = tsMs;
    arTelemetryRing.push(ArTelemetrySnapshot(
      timestampMs: tsMs,
      pitchRad: livePosePitchRad,
      rollRad: livePoseRollRad,
      yawRad: livePoseYawRad,
      hasPose: hasLivePose,
      pathX: List<double>.of(pathX),
      pathY: List<double>.of(pathY),
      pathZ: List<double>.of(pathZ),
      laneLineX: [for (final l in laneLineX) List<double>.of(l)],
      laneLineY: [for (final l in laneLineY) List<double>.of(l)],
      laneLineZ: [for (final l in laneLineZ) List<double>.of(l)],
      roadEdgeX: [for (final e in roadEdgeX) List<double>.of(e)],
      roadEdgeY: [for (final e in roadEdgeY) List<double>.of(e)],
      roadEdgeZ: [for (final e in roadEdgeZ) List<double>.of(e)],
    ));

    _notify();  // data-driven: render on modelV2 arrival
  }

  /// Parse openpilot livePose (orientationNED, angularVelocityDevice, logMonoTime).
  void applyLivePose(Map<String, dynamic> data) {
    List<dynamic>? oriList;
    final ori = data['orientationNED'];
    if (ori is Map && ori['value'] is List) {
      oriList = ori['value'] as List;
    } else if (ori is List) {
      oriList = ori;
    }
    if (oriList != null && oriList.length >= 3) {
      final r = (oriList[0] as num?)?.toDouble();
      final p = (oriList[1] as num?)?.toDouble();
      final y = (oriList[2] as num?)?.toDouble();
      if (r != null && p != null && y != null && r.isFinite && p.isFinite && y.isFinite) {
        livePoseRollRad = r;
        livePosePitchRad = p;
        livePoseYawRad = y;
        hasLivePose = true;
        if (!_livePoseRefInitialized) {
          _livePoseRefRollRad = r;
          _livePoseRefPitchRad = p;
          _livePoseRefYawRad = y;
          _livePoseRefInitialized = true;
        } else {
          // Slow road-grade baseline EMA (tau ~2.5 s at 20 Hz -> alpha 0.02)
          // so sustained hills settle while rapid bumps/regen pitch are compensated.
          const alpha = 0.02;
          _livePoseRefRollRad += alpha * (r - _livePoseRefRollRad);
          _livePoseRefPitchRad += alpha * (p - _livePoseRefPitchRad);
          _livePoseRefYawRad += alpha * (y - _livePoseRefYawRad);
        }
      }
    }

    final ang = data['angularVelocityDevice'];
    List<dynamic>? angList;
    if (ang is Map && ang['value'] is List) {
      angList = ang['value'] as List;
    } else if (ang is List) {
      angList = ang;
    }
    if (angList != null && angList.length >= 3) {
      for (int i = 0; i < 3; i++) {
        final v = (angList[i] as num?)?.toDouble();
        if (v != null && v.isFinite) livePoseAngularVelDevice[i] = v;
      }
    }

    if (data['logMonoTime'] is num) {
      livePoseLogMonoTimeNs = (data['logMonoTime'] as num).toInt();
    }
  }

  /// Parse gpsLocationExternal / gpsLocation for local sunset/sunrise Auto Stealth.
  void applyGpsLocation(Map<String, dynamic> data) {
    final lat = (data['latitude'] as num?)?.toDouble();
    final lon = (data['longitude'] as num?)?.toDouble();
    final fix = data['hasFix'] as bool? ?? true;
    if (lat != null && lon != null && lat.isFinite && lon.isFinite && (lat != 0.0 || lon != 0.0)) {
      gpsLatitude = lat;
      gpsLongitude = lon;
      hasGpsFix = fix;
    }
  }

  /// Compute timestamp-locked rotational homography-stabilized projection matrix.
  ///
  /// Degrades cleanly to [baseTransform] (H = I) whenever livePose is absent.
  List<List<double>> computeStabilizedTransform(
    List<List<double>> baseTransform, {
    required double focalScaled,
    required double screenW,
    required double screenH,
    double? videoPresentationMs,
  }) {
    if (!hasLivePose) return baseTransform;

    final targetTs = videoPresentationMs ??
        (lastModelTimestampMs > kDefaultWebRtcDecodeDelayMs
            ? lastModelTimestampMs - kDefaultWebRtcDecodeDelayMs
            : lastModelTimestampMs);
    final snap = arTelemetryRing.lookup(targetTs);
    final double dPitch;
    final double dRoll;
    final double dYaw;
    if (snap != null && snap.hasPose) {
      // Compensate pitch/roll delta between live pose and timestamp-locked frame pose,
      // blended with rapid bump/regen pitch relative to road-grade baseline.
      dPitch = (livePosePitchRad - snap.pitchRad) +
          (snap.pitchRad - _livePoseRefPitchRad) * 0.5;
      dRoll = (livePoseRollRad - snap.rollRad) +
          (snap.rollRad - _livePoseRefRollRad) * 0.5;
      dYaw = (livePoseYawRad - snap.yawRad);
    } else {
      dPitch = livePosePitchRad - _livePoseRefPitchRad;
      dRoll = livePoseRollRad - _livePoseRefRollRad;
      dYaw = 0.0;
    }

    final k = buildScreenIntrinsicMatrix(
      focalScaled: focalScaled,
      cx: screenW / 2.0,
      cy: screenH / 2.0,
    );
    final h = computeRotationalHomography(
      intrinsicK: k,
      deltaPitchRad: dPitch,
      deltaRollRad: dRoll,
      deltaYawRad: dYaw,
    );
    return applyHomographyToTransform(baseTransform, h);
  }

  void applyLiveCalibration(Map<String, dynamic> data) {
    _fillDoubles(rpyCalib, data['rpyCalib']);
    _fillDoubles(wideFromDeviceEuler, data['wideFromDeviceEuler']);
    calStatus = data['calStatus'] as String? ?? '';
    _fillDoubles(calibHeight, data['height']);
    // no notify — picked up on next modelV2
  }

  void applyRadarState(Map<String, dynamic> data) {
    leadOne = data['leadOne'] as Map<String, dynamic>?;
    leadTwo = data['leadTwo'] as Map<String, dynamic>?;
    // no notify — picked up on next modelV2
  }

  /// Optional multi-lane tracks. Accepts a List of track maps, or a map with
  /// a `tracks` / `points` list. Also picks up embedded YOLO `objs`.
  void applyLiveTracks(dynamic payload) {
    liveTracksFromRadar = false;
    List? list;
    if (payload is List) {
      list = payload;
    } else if (payload is Map) {
      final t = payload['tracks'] ?? payload['points'];
      if (t is List) list = t;
      if (payload['objs'] is List) applyYoloObjects(payload);
    }
    if (list == null) {
      liveTracks = const [];
      return;
    }
    liveTracks = [
      for (final e in list)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
    // no notify — picked up on next modelV2
  }

  /// `radarTracks` cereal service: Car.RadarData { points: [RadarPoint] }.
  void applyRadarTracks(dynamic payload) {
    if (payload is Map && payload['points'] is List) {
      applyLiveTracks(payload['points']);
      liveTracksFromRadar = true;
    }
  }

  /// Future Jetson YOLO sidecar: `{v, ts_ms, hz, status, det_ms, objs: [{id, cls, conf, box: [x1,y1,x2,y2]}]}`
  /// (normalized 0..1 road-cam coords). Also accepts a bare list.
  void applyYoloObjects(dynamic payload, {int? nowMs}) {
    List? list;
    if (payload is List) {
      list = payload;
      yoloStatus = list.isNotEmpty ? 'ok' : '';
    } else if (payload is Map) {
      final st = payload['status'];
      if (st is String) yoloStatus = st.trim().toLowerCase();
      final det = payload['det_ms'] ?? payload['detMs'];
      if (det is num) yoloDetMs = det.toDouble();
      final hz = payload['hz'];
      if (hz is num) yoloHz = hz.toDouble();
      final ts = payload['ts_ms'] ?? payload['tsMs'];
      if (ts is num) yoloPayloadTsMs = ts.toInt();
      final tc = payload['temp_c'] ?? payload['tempC'];
      if (tc is num) yoloTempC = tc.toDouble();
      final o = payload['objs'] ?? payload['objects'] ?? payload['detections'];
      if (o is List) list = o;
    }
    if (list == null) {
      yoloObjects = const [];
      yoloReceivedAtMs = 0;
      return;
    }
    final out = <YoloObject>[];
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      if (e is! Map) continue;
      final obj = YoloObject.tryParse(Map<String, dynamic>.from(e), i);
      if (obj != null) out.add(obj);
    }
    yoloObjects = out;
    yoloReceivedAtMs = out.isNotEmpty
        ? (nowMs ?? DateTime.now().millisecondsSinceEpoch)
        : 0;
    // no notify — picked up on next modelV2
  }

  void applyLongitudinalPlan(Map<String, dynamic> data) {
    allowThrottle = data['allowThrottle'] as bool? ?? true;
    if (data.containsKey('longActive')) {
      longActive = parseBoolParam(data['longActive']) ?? longActive;
    }
    // no notify — picked up on next modelV2
  }

  /// sunnypilot longitudinalPlanSP — may carry nested `navGuided` for RiView.
  void applyLongitudinalPlanSP(Map<String, dynamic> data) {
    final raw = data['navGuided'];
    if (raw is Map<String, dynamic>) {
      applyNavGuidedMap(navGuided, raw);
    } else if (raw is Map) {
      applyNavGuidedMap(navGuided, Map<String, dynamic>.from(raw));
    } else if (!data.containsKey('navGuided')) {
      // message without navGuided key — leave prior state (partial SP updates)
    } else {
      // explicit null / wrong type → clear
      applyNavGuidedMap(navGuided, null);
    }
    // no notify — picked up on next modelV2
  }

  /// Standalone `{type: "navGuided", data: {...}}` (or nested map).
  void applyNavGuided(Map<String, dynamic>? data) {
    applyNavGuidedMap(navGuided, data);
    // no notify — picked up on next modelV2
  }

  /// Cereal navInstruction service (Rivian/Google Maps/Mapbox lanes & maneuver).
  void applyNavInstruction(Map<String, dynamic>? data) {
    if (data == null) return;
    if (data.containsKey('lanes')) {
      navGuided.lanes = parseNavLaneHints(data['lanes']);
    }
    final dist = (data['maneuverDistance'] as num?)?.toDouble();
    if (dist != null && dist.isFinite && dist >= 0) {
      if (navGuided.maneuverDistance <= 0 || !navGuided.active) {
        navGuided.maneuverDistance = dist;
      }
    }
    if (navGuided.maneuverDirection == NavManeuverDirection.none &&
        data['maneuverModifier'] != null) {
      navGuided.maneuverDirection =
          parseManeuverDirection(data['maneuverModifier']);
    }
    if (navGuided.maneuverKind == NavManeuverKind.none &&
        data['maneuverType'] != null) {
      navGuided.maneuverKind = parseManeuverKind(data['maneuverType']);
    }
    final dest = activeDestination;
    if (dest != null) {
      final timeRem = (data['timeRemaining'] as num?)?.toDouble();
      final primary = (data['maneuverPrimaryText'] as String?)?.trim();
      final etaMin =
          (timeRem != null && timeRem > 0) ? (timeRem / 60.0).ceil() : null;
      if (etaMin != null || (primary != null && primary.isNotEmpty)) {
        activeDestination = dest.copyWith(
          etaMinutes: etaMin ?? dest.etaMinutes,
          firstManeuver:
              (primary != null && primary.isNotEmpty) ? primary : dest.firstManeuver,
        );
      }
    }
  }

  /// Optional Jetlink / Springbock status from opview_slim.
  void applyJetlink(Map<String, dynamic>? data) {
    applyJetlinkMap(jetlink, data);
    if (jetlink.present && jetlink.frameTimeMs > 0) {
      recordJetlinkLatency(jetlink.frameTimeMs);
    }
    // no notify — picked up on next modelV2
  }

  void applyDeviceState(Map<String, dynamic> data) {
    deviceType = data['deviceType'] as String? ?? '';
    started = data['started'] as bool? ?? started;
    final route = data['route'] as String?;
    if (route != null && route.isNotEmpty) {
      routeName = route;
    }
    // no notify — picked up on next modelV2
  }

  void applyRoadCameraState(Map<String, dynamic> data) {
    sensor = data['sensor'] as String? ?? '';
    // no notify — picked up on next modelV2
  }

  /// Synthetic opview_slim `opviewParams` message (sent ~1 Hz when the comma
  /// has OpviewEnabled). Carries the comma's `IsMetric` setting.
  void applyOpviewParams(Map<String, dynamic> data) {
    final metric = parseBoolParam(data['IsMetric']);
    if (metric != null) {
      isMetric = metric;
    }
    // no notify — picked up on next modelV2
  }

  /// Accept bool, 0/1, or "0"/"1"/"true"/"false" param encodings.
  static bool? parseBoolParam(dynamic v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.trim().toLowerCase();
      if (s == '1' || s == 'true') return true;
      if (s == '0' || s == 'false') return false;
    }
    return null;
  }

  // -- derived values --

  /// display speed in current unit (km/h or mph)
  double get displaySpeed {
    final v = vEgoClusterSeen ? vEgoCluster : vEgo;
    final conv = isMetric ? msToKph : msToMph;
    final s = v * conv;
    return s > 0 ? s : 0;
  }

  /// raw cruise speed in kph (before unit conversion)
  double get _rawSetSpeed => vCruiseCluster != 0.0 ? vCruiseCluster : vCruiseDEPRECATED;

  /// is cruise actively set
  bool get isCruiseSet => _rawSetSpeed > 0 && _rawSetSpeed < setSpeedNA;

  /// cruise set speed in current unit
  double get setSpeed {
    final s = _rawSetSpeed;
    if (!isCruiseSet) return s;
    return isMetric ? s : s * kmToMile;
  }

  /// is cruise available (not -1)
  bool get isCruiseAvailable => _rawSetSpeed != -1;

  // -- helpers --

  /// Clear [target] and refill from [source] — reuses the existing list.
  void _fillDoubles(List<double> target, dynamic source) {
    target.clear();
    if (source is List) {
      for (final e in source) {
        target.add((e as num?)?.toDouble() ?? 0.0);
      }
    }
  }

  /// Clear [target] and refill from [source], ensuring exactly [n] elements.
  void _fillDoublesFixed(List<double> target, dynamic source, int n) {
    target.clear();
    if (source is List) {
      for (int i = 0; i < n && i < source.length; i++) {
        target.add((source[i] as num?)?.toDouble() ?? 0.0);
      }
    }
    while (target.length < n) {
      target.add(0.0);
    }
  }

  int _alertSizeFromString(dynamic v) {
    if (v is int) return v;
    if (v is String) {
      switch (v) {
        case 'none': return 0;
        case 'small': return 1;
        case 'mid': return 2;
        case 'full': return 3;
      }
    }
    return 0;
  }

  int _alertStatusFromString(dynamic v) {
    if (v is int) return v;
    if (v is String) {
      switch (v) {
        case 'normal': return 0;
        case 'userPrompt': return 1;
        case 'critical': return 2;
      }
    }
    return 0;
  }

}

/// One detection from the optional Jetson YOLO sidecar.
class YoloObject {
  final int id;
  final int cls;
  final double conf;

  /// Normalized [x1, y1, x2, y2] in road-camera coordinates (0..1).
  final List<double> box;

  const YoloObject({
    required this.id,
    required this.cls,
    required this.conf,
    required this.box,
  });

  static YoloObject? tryParse(Map<String, dynamic> m, int index) {
    final rawBox = m['box'] ?? m['bbox'];
    if (rawBox is! List || rawBox.length < 4) return null;
    final box = <double>[];
    for (var i = 0; i < 4; i++) {
      final v = rawBox[i];
      if (v is! num) return null;
      box.add(v.toDouble());
    }
    final idRaw = m['id'] ?? m['trackId'];
    final clsRaw = m['cls'] ?? m['class'] ?? m['label'];
    var cls = 0;
    if (clsRaw is num) {
      cls = clsRaw.toInt();
    } else if (clsRaw is String) {
      cls = switch (clsRaw.trim().toLowerCase()) {
        'sedan' || 'car' => 1,
        'suv' => 2,
        'pickup' || 'truck' => 3,
        'semi' => 4,
        'motorcycle' => 5,
        'pedestrian' || 'person' => 6,
        _ => 0,
      };
    }
    final confRaw = m['conf'] ?? m['confidence'];
    return YoloObject(
      id: idRaw is num ? idRaw.toInt() : 5000 + index,
      cls: cls,
      conf: confRaw is num ? confRaw.toDouble() : 1.0,
      box: box,
    );
  }
}
