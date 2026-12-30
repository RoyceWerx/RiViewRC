// Interactive Demo Mode — offline playground for the real RiViewRC HUD.
//
// Renders AugmentedRoadView (HudRenderer, AlertRenderer, ModelRendererPainter)
// over a synthetic night-highway canvas. No comma connection is required.
// Speeds are imperial so the scenario labels match Royce's mph cues.
// Blinker distance uses the real formatter: 85 m displays as feet when imperial.

import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'dart:io';

import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/onroad/adaptive_ar.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/nav_destination.dart';
import 'package:opview/services/stereo_chimes.dart';
import 'package:opview/services/tough_spots.dart';

enum DemoScenario {
  highwayCruise,
  turnSlowdown,
  blinkerConfirm,
  autoCountdown,
  highwayExit,
  roundabout,
  parkRoute,
  armedLaunch,
}

extension DemoScenarioLabel on DemoScenario {
  String get label => switch (this) {
        DemoScenario.highwayCruise => 'Highway Cruise',
        DemoScenario.turnSlowdown => 'Turn Slowdown',
        DemoScenario.blinkerConfirm => 'Blinker-Confirm',
        DemoScenario.autoCountdown => 'Auto 1.7s Countdown',
        DemoScenario.highwayExit => 'Highway Exit',
        DemoScenario.roundabout => 'Roundabout',
        DemoScenario.parkRoute => 'Park Route',
        DemoScenario.armedLaunch => 'Armed Launch',
      };
}

class DemoModeScreen extends StatefulWidget {
  /// Optional storage directory for Flag Moment JSON bookmarks (used in tests).
  final Directory? storageDir;

  const DemoModeScreen({super.key, this.storageDir});

  @override
  State<DemoModeScreen> createState() => _DemoModeScreenState();
}

class _DemoModeScreenState extends State<DemoModeScreen>
    with SingleTickerProviderStateMixin {
  late final UIState _state;
  late final HudUxController _uxController;
  late final AdaptiveArController _adaptiveAr;
  late final StereoChimeEngine _chimeEngine;
  late final AnimationController _clock;
  DemoScenario _scenario = DemoScenario.highwayCruise;
  bool _barOpen = true;
  bool _chronosFallback = false;
  bool _blinkerFlicked = false;
  // Demo previews for PR #9 route source + PR #10 lane prep / hold reasons.
  int _routeSourceIdx = 0; // 0 Rivian Maps, 1 Mapbox fallback, 2 hidden
  bool _exitLanePrep = false;
  bool _bsmBlocksExit = false;
  int _blockReasonIdx = 0; // cycles non-exit hold reasons
  int _yoloFusionMode = 0; // 0 Off, 1 YOLO Fusion live, 2 YOLO Paused thermal
  bool _parkReviewDemo = false;
  bool _calmHighwayDemo = false;
  bool _steerLagDemo = false;
  int _launchObstacleMode = 0; // 0 Clear, 1 Pedestrian Ahead, 2 Vehicle Ahead
  static const List<ToughSpot> _demoToughSpots = [
    ToughSpot(
      lat: 39.9784,
      lon: -86.1180,
      radiusM: 250.0,
      severity: 'high',
      label: 'US-31 Roundabout Apex',
      overrides: 4,
      rackLagEvents: 3,
    ),
  ];
  double _scenarioT = 0;
  int _latencyTick = 0;
  Duration _lastElapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _state = UIState();
    _adaptiveAr = AdaptiveArController();
    _chimeEngine = StereoChimeEngine();
    _uxController = HudUxController(
      storageDir: widget.storageDir,
      persistPreferences: widget.storageDir == null,
    )..addListener(_onUxChanged);
    _uxController.init();
    _clock = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    )..addListener(_onTick);
    _clock.repeat();
    // Seed initial Jetlink latency history so sparkline renders immediately
    for (final v in const [20.0, 21.0, 22.0, 20.5, 21.0, 21.5, 21.0]) {
      _state.recordJetlinkLatency(v);
    }
    _applyScenario();
  }

  void _onUxChanged() {
    if (!mounted) return;
    setState(() {});
    _applyScenario();
  }

  @override
  void dispose() {
    _clock.dispose();
    _uxController.removeListener(_onUxChanged);
    _uxController.dispose();
    _state.dispose();
    super.dispose();
  }

  void _onTick() {
    final elapsed = _clock.lastElapsedDuration ?? Duration.zero;
    var dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;
    if (dt < 0 || dt > 0.25) dt = 1 / 60;
    _scenarioT += dt;
    _applyScenario();
  }

  void _select(DemoScenario scenario) {
    setState(() {
      _scenario = scenario;
      _scenarioT = 0;
      _blinkerFlicked = false;
      if (scenario != DemoScenario.highwayCruise) _calmHighwayDemo = false;
      if (scenario != DemoScenario.roundabout) _steerLagDemo = false;
    });
    _applyScenario();
  }

  void _toggleCalmHighwayDemo() {
    setState(() {
      _calmHighwayDemo = !_calmHighwayDemo;
      if (_calmHighwayDemo) {
        _scenario = DemoScenario.highwayCruise;
        _steerLagDemo = false;
        _exitLanePrep = false;
        _bsmBlocksExit = false;
        _blockReasonIdx = 0;
        _adaptiveAr.forceCalmForDemo();
      } else {
        _adaptiveAr.reset();
      }
    });
    _applyScenario();
  }

  void _toggleSteerLagDemo() {
    setState(() {
      _steerLagDemo = !_steerLagDemo;
      if (_steerLagDemo) {
        _calmHighwayDemo = false;
        _scenario = DemoScenario.roundabout;
      }
    });
    _applyScenario();
  }

  void _previewChime(StereoChimeCue cue, StereoChimeSide side) {
    _chimeEngine.preview(
      cue,
      side,
      mode: _uxController.chimeMode,
      nightStealth: _uxController.nightStealthEnabled,
    );
  }

  void _flickBlinker() {
    if (_scenario != DemoScenario.blinkerConfirm || _blinkerFlicked) return;
    setState(() => _blinkerFlicked = true);
    _applyScenario();
  }

  void _cycleRouteSource() {
    setState(() => _routeSourceIdx = (_routeSourceIdx + 1) % 3);
    _applyScenario();
  }

  void _toggleExitLanePrep() {
    setState(() {
      _exitLanePrep = !_exitLanePrep;
      if (!_exitLanePrep) _bsmBlocksExit = false;
    });
    _applyScenario();
  }

  void _toggleBsmBlocksExit() {
    setState(() {
      _bsmBlocksExit = !_bsmBlocksExit;
      if (_bsmBlocksExit) _exitLanePrep = true;
    });
    _applyScenario();
  }

  void _cycleBlockReason() {
    setState(() => _blockReasonIdx = (_blockReasonIdx + 1) % 4);
    _applyScenario();
  }

  void _toggleJetlink() {
    setState(() => _chronosFallback = !_chronosFallback);
    _applyScenario();
  }

  void _cycleYoloFusion() {
    setState(() => _yoloFusionMode = (_yoloFusionMode + 1) % 3);
    _applyScenario();
  }

  void _cycleLaunchObstacle() {
    setState(() => _launchObstacleMode = (_launchObstacleMode + 1) % 3);
    _applyScenario();
  }

  void _toggleParkReviewDemo() {
    setState(() => _parkReviewDemo = !_parkReviewDemo);
    _uxController.setDemoParkOverride(_parkReviewDemo);
    if (_parkReviewDemo && _uxController.flaggedMoments.unreviewedCount == 0) {
      final now = DateTime.now().toUtc();
      _uxController.flaggedMoments.flagMoment(
        source: 'demo',
        scenario: 'Roundabout',
        speedMph: 14.2,
        modelRunner: 'Springbock',
        jetlinkLatencyMs: 20.8,
        jetlinkP95Ms: 22.4,
        planSha: '9a4f2c1',
        steeringAngleDeg: 38.0,
        lateralG: 0.34,
        triggerMode: 'Auto',
        maneuverCue: 'Roundabout · 12 mph',
        routeSource: 'rivian_google_maps',
        blockReason: 'driver_override',
        maneuverType: 'roundabout',
        maneuverDistanceM: 18.0,
        activeModel: 'Springbock-v3',
        eventSource: kFlagEventAutoOverride,
        silent: true,
        now: now.subtract(const Duration(minutes: 2)),
      );
      _uxController.flaggedMoments.flagMoment(
        source: 'demo',
        scenario: 'Turn Slowdown',
        speedMph: 26.5,
        modelRunner: 'Springbock',
        jetlinkLatencyMs: 21.3,
        jetlinkP95Ms: 22.4,
        planSha: '9a4f2c1',
        steeringAngleDeg: 6.0,
        lateralG: 0.08,
        triggerMode: 'Auto',
        maneuverCue: 'Right turn · 15 mph',
        routeSource: 'rivian_google_maps',
        maneuverType: 'turn',
        maneuverDistanceM: 32.0,
        activeModel: 'Springbock-v3',
        eventSource: kFlagEventAutoDecel,
        silent: true,
        now: now.subtract(const Duration(minutes: 1)),
      );
      _uxController.flaggedMoments.flagMoment(
        source: 'demo',
        scenario: 'Highway Exit',
        speedMph: 58.0,
        modelRunner: 'Chronos',
        jetlinkLatencyMs: 0.0,
        jetlinkP95Ms: 22.4,
        planSha: 'chronos11',
        steeringAngleDeg: -4.2,
        lateralG: -0.05,
        triggerMode: 'Blinker-Confirm',
        maneuverCue: 'Exit right',
        routeSource: 'mapbox_fallback',
        maneuverType: 'exit',
        maneuverDistanceM: 140.0,
        activeModel: 'Chronos 1.1',
        eventSource: kFlagEventAutoFallback,
        silent: true,
        now: now.subtract(const Duration(seconds: 25)),
      );
    }
    _applyScenario();
  }

  double _mphToMs(double mph) => mph / msToMph;

  /// Cruise cluster speed is stored in km/h.
  double _mphToKph(double mph) => mph / kmToMile;

  void _applyScenario() {
    final s = _state;
    s.isConnected = true;
    s.isMetric = false;
    s.enabled = true;
    s.started = true;
    s.status = UIStatus.engaged;
    s.experimentalMode = false;
    s.allowThrottle = true;
    s.throttleBlend = 1.0;
    s.alertSize = 0;
    s.alertText1 = '';
    s.alertText2 = '';
    s.deviceType = 'tici';
    s.sensor = 'os04c10';
    s.streamType = 'road';
    s.rpyCalib = [0.0, 0.02, 0.0];
    s.wideFromDeviceEuler = [0.0, 0.0, 0.0];
    s.calStatus = 'calibrated';
    s.calibHeight = [1.22];
    s.leadOne = null;
    s.leadTwo = null;
    s.trafficVehicles = [];
    s.activeScenario = _scenario.name;
    s.leftBlindspot = false;
    s.rightBlindspot = false;
    s.leftBlinker = false;
    s.rightBlinker = false;
    s.aEgo = 0.0;
    s.brakePressed = false;
    s.liveTracks = const [];

    s.navGuided.clear();
    s.navGuided.enabled = true;

    var speedMph = 70.0;
    var cruiseMph = 70.0;
    var curve = 0.0; // lateral curvature of the planned path
    var curveStart = 0.0; // fraction of path before the curve begins
    var exitShift = 0.0; // meters of rightward lane change

    switch (_scenario) {
      case DemoScenario.highwayCruise:
        speedMph = 70;
        cruiseMph = 70;
        s.navGuided.enabled = false;
        s.leadOne = {
          'status': true,
          'dRel': 36.0,
          'yRel': 0.0,
          'vRel': 0.0,
          'type': 'suv',
        };
        final passD = 12.0 + ((_scenarioT * 6.5) % 48.0);
        s.leftBlindspot = _calmHighwayDemo ? false : passD < 17.5;
        if (_calmHighwayDemo) {
          speedMph = 65;
          cruiseMph = 65;
          s.leadOne = {
            'status': true,
            'dRel': 55.0,
            'yRel': 0.0,
            'vRel': 0.0,
            'type': 'suv',
          };
        }
        s.trafficVehicles = [
          {
            'trackId': 201, // passing car, left lane
            'type': 'sedan',
            'dRel': passD,
            'xOffset': -3.75,
            'vRel': 3.2,
            'tone': 'silver',
          },
          {
            'trackId': 202, // adjacent-lane pickup, right lane
            'type': 'pickup',
            'dRel': 27.0 + sin(_scenarioT * 0.45) * 3.0,
            'xOffset': 3.85,
            'vRel': -0.4,
            'tone': 'slate',
          },
          {
            'trackId': 203,
            'type': 'semi',
            'dRel': 64.0,
            'xOffset': 3.95,
            'vRel': -0.8,
            'tone': 'pearl',
          },
        ];
      case DemoScenario.turnSlowdown:
        // 42 -> 15 mph over ~6 s, then hold and loop gently
        final u = (_scenarioT / 6.0).clamp(0.0, 1.0);
        final eased = Curves.easeInOut.transform(u);
        speedMph = 42 + (15 - 42) * eased;
        cruiseMph = 45;
        curve = 0.55;
        s.aEgo = -1.4;
        s.brakePressed = false;
        s.rightBlinker = true;
        s.leadOne = {
          'status': true,
          'dRel': 25.0,
          'yRel': -0.8,
          'vRel': -2.5,
          'type': 'sedan',
        };
        s.trafficVehicles = [
          {
            'type': 'suv',
            'dRel': 31.0,
            'xOffset': -3.65,
            'vRel': -1.8,
            'braking': true,
            'tone': 'midnight',
          },
        ];
        s.navGuided.active = true;
        s.navGuided.maneuverKind = NavManeuverKind.turn;
        s.navGuided.maneuverDirection = NavManeuverDirection.right;
        s.navGuided.maneuverDistance = 42.0;
        s.navGuided.targetSpeedMs = _mphToMs(15);
      case DemoScenario.blinkerConfirm:
        speedMph = 32;
        cruiseMph = 35;
        curve = _blinkerFlicked ? 0.7 : 0.15;
        s.aEgo = _blinkerFlicked ? -1.1 : -0.3;
        s.rightBlinker = _blinkerFlicked;
        s.leadOne = {
          'status': true,
          'dRel': 34.0,
          'yRel': 0.0,
          'vRel': -0.6,
          'type': 'sedan',
        };
        s.trafficVehicles = [
          {
            'type': 'pickup',
            'dRel': 22.0,
            'xOffset': -3.7,
            'vRel': 0.4,
            'tone': 'graphite',
          },
        ];
        s.navGuided.maneuverKind = NavManeuverKind.turn;
        s.navGuided.maneuverDirection = NavManeuverDirection.right;
        s.navGuided.maneuverDistance = 85;
        s.navGuided.targetSpeedMs = _mphToMs(15);
        if (_uxController.triggerMode == NavTriggerMode.auto && !_blinkerFlicked) {
          final cycle = _scenarioT % 3.2;
          final remain = (1.7 - cycle).clamp(0.0, 1.7);
          s.navGuided.preActionS = remain;
          s.navGuided.aboutToFire = remain <= 0.05;
        } else if (_blinkerFlicked) {
          s.navGuided.active = true;
          s.navGuided.awaitingConfirm = false;
        } else {
          s.navGuided.awaitingConfirm = true;
        }
      case DemoScenario.autoCountdown:
        speedMph = 28;
        cruiseMph = 35;
        curve = 0.65;
        s.aEgo = -0.9;
        s.rightBlinker = true;
        s.leadOne = {
          'status': true,
          'dRel': 29.0,
          'yRel': -0.4,
          'vRel': -1.4,
          'type': 'suv',
        };
        s.trafficVehicles = [
          {
            'type': 'sedan',
            'dRel': 19.0,
            'xOffset': -3.65,
            'vRel': 0.5,
            'tone': 'silver',
          },
        ];
        // 1.7s -> 0.0s, hold briefly, then loop
        final cycle = _scenarioT % 3.2;
        final remain = (1.7 - cycle).clamp(0.0, 1.7);
        s.navGuided.maneuverKind = NavManeuverKind.turn;
        s.navGuided.maneuverDirection = NavManeuverDirection.right;
        s.navGuided.maneuverDistance = 44.0;
        s.navGuided.preActionS = remain;
        s.navGuided.aboutToFire = remain <= 0.05;
        s.navGuided.targetSpeedMs = _mphToMs(15);
      case DemoScenario.highwayExit:
        final u = (_scenarioT / 5.0).clamp(0.0, 1.0);
        speedMph = 65 + (40 - 65) * Curves.easeInOut.transform(u);
        cruiseMph = 70;
        exitShift = 3.4;
        curve = 0.25;
        s.aEgo = -1.2;
        s.rightBlinker = true;
        s.leftBlindspot = true;
        s.leadOne = {
          'status': true,
          'dRel': 42.0,
          'yRel': 0.2,
          'vRel': -1.5,
          'type': 'suv',
        };
        final mergeU = ((_scenarioT % 8.0) / 8.0);
        s.trafficVehicles = [
          {
            'trackId': 301, // merging car from the right adjacent lane
            'type': 'suv',
            'dRel': 18.0 + mergeU * 10.0,
            'xOffset': 3.8 - mergeU * 1.6,
            'vRel': -0.6,
            'tone': 'silver',
          },
          {
            'trackId': 302,
            'type': 'sedan',
            'dRel': 11.0,
            'xOffset': -3.7,
            'vRel': 1.8,
            'tone': 'slate',
          },
          {
            'type': 'semi',
            'dRel': 48.0,
            'xOffset': -3.85,
            'vRel': -0.4,
            'tone': 'pearl',
          },
        ];
        s.navGuided.active = true;
        s.navGuided.maneuverKind = NavManeuverKind.exit;
        s.navGuided.maneuverDirection = NavManeuverDirection.right;
        s.navGuided.maneuverDistance = 240.0;
        s.navGuided.lanePrepActive = true;
        s.navGuided.lanes = const [
          NavLaneHint(directions: [NavLaneArrow.straight], active: false),
          NavLaneHint(directions: [NavLaneArrow.straight], active: false),
          NavLaneHint(directions: [NavLaneArrow.right], active: true),
        ];
        s.navGuided.targetSpeedMs = _mphToMs(40);
      case DemoScenario.roundabout:
        speedMph = 22;
        cruiseMph = 30;
        // late turn window: path stays straight, then bends
        curve = 0.9;
        curveStart = 0.55;
        s.aEgo = -1.0;
        s.rightBlinker = true;
        s.trafficVehicles = [
          {
            'type': 'suv',
            'dRel': 34.0,
            'xOffset': -3.2 + sin(_scenarioT * 0.9) * 1.6,
            'vRel': -0.6,
            'tone': 'silver',
          },
        ];
        s.navGuided.active = true;
        s.navGuided.maneuverKind = NavManeuverKind.roundabout;
        s.navGuided.maneuverDirection = NavManeuverDirection.right;
        s.navGuided.maneuverDistance = 120.0;
        s.navGuided.targetSpeedMs = _mphToMs(13);
      case DemoScenario.parkRoute:
        speedMph = 0;
        cruiseMph = 45;
        s.gearShifter = 'park';
        s.aEgo = 0.0;
        s.activeDestination ??= const NavDestination(
          lat: 39.9784,
          lon: -86.1180,
          name: 'US-31 Roundabout Loop',
          address: 'Carmel, IN',
          etaMinutes: 14,
          firstManeuver: 'Right onto US-31 N in 400 ft',
        );
      case DemoScenario.armedLaunch:
        speedMph = 0;
        cruiseMph = 45;
        s.gearShifter = 'drive';
        s.aEgo = 0.0;
        s.activeDestination ??= const NavDestination(
          lat: 39.9784,
          lon: -86.1180,
          name: 'US-31 Roundabout Loop',
          address: 'Carmel, IN',
          etaMinutes: 14,
          firstManeuver: 'Proceed straight into intersection',
        );
        if (_launchObstacleMode == 1) {
          s.applyYoloObjects({
            'status': 'ok',
            'det_ms': 14.2,
            'hz': 20.0,
            'objs': [
              {'id': 91, 'cls': 6, 'conf': 0.88, 'box': [0.46, 0.48, 0.54, 0.72]},
            ],
          });
        } else if (_launchObstacleMode == 2) {
          s.leadOne = {
            'status': true,
            'dRel': 7.5,
            'yRel': 0.1,
            'vRel': 0.0,
            'type': 'suv',
          };
        }
    }

    // Reflect Speed Limit Assist (+5) pill interactively on cruise speed
    final effectiveCruiseMph =
        _uxController.speedLimitAssistPlus5 ? cruiseMph : max(15.0, cruiseMph - 5.0);

    s.vEgo = _mphToMs(speedMph);
    s.vEgoCluster = s.vEgo;
    s.vEgoClusterSeen = true;
    s.vCruiseCluster = _mphToKph(effectiveCruiseMph);

    // Populate live steering angle & lateral-G for telemetry strip + 3D R1S yaw
    final personalityGain = switch (_uxController.personality) {
      DrivingPersonality.chill => 0.85,
      DrivingPersonality.standard => 1.0,
      DrivingPersonality.aggressive => 1.18,
    };
    final wave = sin(_scenarioT * 1.3) * 1.2;
    s.steeringAngleDeg = (curve * 28.0 + exitShift * 2.1 + wave) * personalityGain;
    s.latActive = true;
    s.latActiveSeen = true;
    s.desiredSteerDeg =
        _steerLagDemo ? s.steeringAngleDeg + 20.0 : s.steeringAngleDeg;
    s.desiredSteerDegSeen = true;
    s.lateralG = ((curve * 0.24 + exitShift * 0.025) * personalityGain).clamp(-0.6, 0.6);

    _applyNavPreview(s);
    _fillGeometry(s, curve: curve, curveStart: curveStart, exitShift: exitShift);
    _applyJetlink(s);
    s.notifyNow();
  }

  /// Overlay demo route source, exit lane prep and hold reasons.
  void _applyNavPreview(UIState s) {
    final ng = s.navGuided;
    ng.routeSource = switch (_routeSourceIdx) {
      0 => 'rivian_google_maps',
      1 => 'mapbox_fallback',
      _ => '',
    };
    ng.lanePrepActive = false;
    ng.blockReason = '';

    final exitContext = _scenario == DemoScenario.highwayExit || _exitLanePrep;
    if (_exitLanePrep || _bsmBlocksExit) {
      ng.enabled = true;
      ng.lanePrepActive = true;
      if (ng.maneuverKind == NavManeuverKind.none) {
        ng.maneuverKind = NavManeuverKind.exit;
        ng.maneuverDirection = NavManeuverDirection.right;
        ng.maneuverDistance = 420.0;
      }
    }
    if (_bsmBlocksExit && exitContext) {
      ng.blockReason = 'blindspot';
      if (ng.maneuverDirection == NavManeuverDirection.left) {
        s.leftBlindspot = true;
      } else {
        s.rightBlindspot = true;
      }
    } else if (_blockReasonIdx > 0) {
      ng.enabled = true;
      ng.blockReason = const ['', 'road_edge', 'speed_high', 'stale_nav']
          [_blockReasonIdx];
    }
  }

  void _applyJetlink(UIState s) {
    s.jetlink.present = true;
    s.gearShifter = _parkReviewDemo ? 'park' : 'drive';
    s.standstill = _parkReviewDemo;
    if (_parkReviewDemo) {
      s.vEgo = 0.0;
      s.vEgoCluster = 0.0;
      s.aEgo = 0.0;
    }
    if (_chronosFallback) {
      s.jetlink.bigActive = false;
      s.jetlink.fallbackActive = true;
      s.jetlink.modelName = 'Chronos';
      s.jetlink.transport = '';
      s.jetlink.frameTimeMs = 0;
      s.jetlink.planSha = 'chronos11';
      s.jetlink.tempC = 54.0;
    } else {
      s.jetlink.bigActive = true;
      s.jetlink.fallbackActive = false;
      s.jetlink.modelName = 'Springbock';
      s.jetlink.transport = 'usb';
      s.jetlink.frameTimeMs = 21;
      s.jetlink.planSha = '9a4f2c1b';
      s.jetlink.tempC = _yoloFusionMode == 2 ? 74.2 : 58.0;
      _latencyTick++;
      if (_latencyTick % 12 == 0) {
        s.recordJetlinkLatency(21.0 + sin(_scenarioT * 2.2) * 1.8);
      }
    }

    if (_yoloFusionMode == 1) {
      s.applyYoloObjects({
        'v': 1,
        'ts_ms': DateTime.now().millisecondsSinceEpoch,
        'hz': 20.0,
        'status': 'ok',
        'det_ms': 8.4,
        'objs': [
          // Lead SUV matching leadOne
          {'id': -1, 'cls': 2, 'conf': 0.94, 'box': [0.43, 0.44, 0.57, 0.57]},
          // Adjacent left semi
          {'id': -100, 'cls': 4, 'conf': 0.91, 'box': [0.18, 0.36, 0.36, 0.61]},
          // Right-shoulder vulnerable motorcycle / pedestrian highlight
          {'id': 9001, 'cls': 5, 'conf': 0.86, 'box': [0.68, 0.49, 0.74, 0.62]},
        ],
      });
    } else if (_yoloFusionMode == 2) {
      s.applyYoloObjects({
        'v': 1,
        'ts_ms': DateTime.now().millisecondsSinceEpoch,
        'hz': 0.0,
        'status': 'paused_thermal',
        'det_ms': 0.0,
        'temp_c': 74.2,
        'objs': [],
      });
    } else {
      s.yoloStatus = '';
      s.yoloObjects = const [];
      s.yoloReceivedAtMs = 0;
    }
  }

  void _fillGeometry(
    UIState s, {
    required double curve,
    required double curveStart,
    required double exitShift,
  }) {
    const n = 33;
    double yAt(double x, double offset) {
      final f = (x / 96.0).clamp(0.0, 1.0);
      final cf = curveStart <= 0
          ? f
          : ((f - curveStart) / (1 - curveStart)).clamp(0.0, 1.0);
      final bend = curve * cf * cf * 18.0;
      final shift = exitShift * Curves.easeInOut.transform(((f - 0.25) / 0.55).clamp(0.0, 1.0));
      return offset + bend + shift;
    }

    s.pathX = List.generate(n, (i) => i * 3.0);
    s.pathY = List.generate(n, (i) => yAt(i * 3.0, 0));
    s.pathZ = List.generate(n, (i) => 0.0);

    const laneOffsets = [-5.4, -1.8, 1.8, 5.4];
    s.laneLineX = List.generate(4, (_) => List.generate(n, (i) => i * 3.0));
    s.laneLineY = List.generate(
      4,
      (li) => List.generate(n, (i) => yAt(i * 3.0, laneOffsets[li])),
    );
    s.laneLineZ = List.generate(4, (_) => List.generate(n, (_) => 1.22));
    s.laneLineProbs = [0.75, 0.98, 0.98, 0.7];

    const edgeOffsets = [-7.4, 7.6];
    s.roadEdgeX = List.generate(2, (_) => List.generate(n, (i) => i * 3.0));
    s.roadEdgeY = List.generate(
      2,
      (ei) => List.generate(n, (i) => yAt(i * 3.0, edgeOffsets[ei])),
    );
    s.roadEdgeZ = List.generate(2, (_) => List.generate(n, (_) => 1.22));
    s.roadEdgeStds = [0.35, 0.35];
    s.accelerationX = List.generate(n, (_) => 0.0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          ListenableBuilder(
            listenable: _state,
            builder: (context, _) => AugmentedRoadView(
              uiState: _state,
              uxController: _uxController,
              uxSource: 'demo',
              scenarioLabel: _scenario.label,
              toughSpots: _demoToughSpots,
              uxBottomInset: _barOpen ? 184 : 56,
              vectorAnimPhase: _clock.value,
              adaptiveArController: _adaptiveAr,
              stereoChimeEngine: _chimeEngine,
              background: AnimatedBuilder(
                animation: _clock,
                builder: (context, _) => CustomPaint(
                  painter: NightHighwayPainter(
                    t: _clock.value,
                    exitLane: _scenario == DemoScenario.highwayExit,
                    roundabout: _scenario == DemoScenario.roundabout,
                  ),
                ),
              ),
            ),
          ),
          if (!_uxController.nightStealthEnabled)
            SafeArea(
              child: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 18, top: 14),
                  child: _GlassButton(
                    key: const Key('exit-demo'),
                    onTap: () => Navigator.of(context).maybePop(),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.close_rounded, color: Colors.white, size: 18),
                        SizedBox(width: 6),
                        Text('Exit Demo',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 14)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!_uxController.nightStealthEnabled)
            Align(
              alignment: Alignment.bottomCenter,
              child: _ScenarioBar(
                open: _barOpen,
                scenario: _scenario,
                chronosFallback: _chronosFallback,
                blinkerFlicked: _blinkerFlicked,
                routeSourceIdx: _routeSourceIdx,
                exitLanePrep: _exitLanePrep,
                bsmBlocksExit: _bsmBlocksExit,
                blockReasonIdx: _blockReasonIdx,
                onRouteSource: _cycleRouteSource,
                onExitLanePrep: _toggleExitLanePrep,
                onBsmBlocksExit: _toggleBsmBlocksExit,
                onBlockReason: _cycleBlockReason,
                onToggle: () => setState(() => _barOpen = !_barOpen),
                yoloFusionMode: _yoloFusionMode,
                parkReviewDemo: _parkReviewDemo,
                onYoloFusion: _cycleYoloFusion,
                onParkReviewDemo: _toggleParkReviewDemo,
                launchObstacleMode: _launchObstacleMode,
                onLaunchObstacle: _cycleLaunchObstacle,
                calmHighwayDemo: _calmHighwayDemo,
                steerLagDemo: _steerLagDemo,
                onCalmHighwayDemo: _toggleCalmHighwayDemo,
                onSteerLagDemo: _toggleSteerLagDemo,
                onPreviewChime: _previewChime,
                onSelect: _select,
                onJetlink: _toggleJetlink,
                onFlickBlinker: _flickBlinker,
              ),
            ),
        ],
      ),
    );
  }
}

class _ScenarioBar extends StatelessWidget {
  final bool open;
  final DemoScenario scenario;
  final bool chronosFallback;
  final bool blinkerFlicked;
  final int routeSourceIdx;
  final bool exitLanePrep;
  final bool bsmBlocksExit;
  final int blockReasonIdx;
  final VoidCallback onToggle;
  final ValueChanged<DemoScenario> onSelect;
  final VoidCallback onJetlink;
  final VoidCallback onFlickBlinker;
  final VoidCallback onRouteSource;
  final VoidCallback onExitLanePrep;
  final VoidCallback onBsmBlocksExit;
  final VoidCallback onBlockReason;
  final int yoloFusionMode;
  final bool parkReviewDemo;
  final VoidCallback onYoloFusion;
  final VoidCallback onParkReviewDemo;
  final int launchObstacleMode;
  final VoidCallback onLaunchObstacle;
  final bool calmHighwayDemo;
  final bool steerLagDemo;
  final VoidCallback onCalmHighwayDemo;
  final VoidCallback onSteerLagDemo;
  final void Function(StereoChimeCue cue, StereoChimeSide side) onPreviewChime;

  const _ScenarioBar({
    required this.open,
    required this.scenario,
    required this.chronosFallback,
    required this.blinkerFlicked,
    required this.routeSourceIdx,
    required this.exitLanePrep,
    required this.bsmBlocksExit,
    required this.blockReasonIdx,
    required this.onToggle,
    required this.onSelect,
    required this.onJetlink,
    required this.onFlickBlinker,
    required this.onRouteSource,
    required this.onExitLanePrep,
    required this.onBsmBlocksExit,
    required this.onBlockReason,
    required this.yoloFusionMode,
    required this.parkReviewDemo,
    required this.onYoloFusion,
    required this.onParkReviewDemo,
    required this.launchObstacleMode,
    required this.onLaunchObstacle,
    required this.calmHighwayDemo,
    required this.steerLagDemo,
    required this.onCalmHighwayDemo,
    required this.onSteerLagDemo,
    required this.onPreviewChime,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xEB101928), Color(0xEE070C14)],
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x4D7AC8FF), width: 1.0),
            boxShadow: const [
              BoxShadow(
                color: Color(0x88000000),
                blurRadius: 20,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  key: const Key('demo-bar-toggle'),
                  onTap: onToggle,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        open ? Icons.expand_more : Icons.expand_less,
                        color: const Color(0xFF3DDCFF),
                        size: 20,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        open ? 'Demo scenarios' : 'Show demo scenarios',
                        style: const TextStyle(
                          color: Color(0xFFD6F6FF),
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Text(
                        'DEMO',
                        style: TextStyle(
                          color: Color(0xFFD4AF6A),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                if (open) ...[
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final sc in DemoScenario.values) ...[
                          _Chip(
                            key: Key('scenario-${sc.name}'),
                            label: sc.label,
                            selected: scenario == sc,
                            onTap: () => onSelect(sc),
                          ),
                          const SizedBox(width: 8),
                        ],
                        _Chip(
                          key: const Key('jetlink-toggle'),
                          label: chronosFallback
                              ? 'Jetlink: Chronos fallback'
                              : 'Jetlink: Springbock',
                          selected: true,
                          accent: chronosFallback
                              ? const Color(0xFFE8A838)
                              : const Color(0xFF2EC4B6),
                          onTap: onJetlink,
                        ),
                        if (scenario == DemoScenario.blinkerConfirm) ...[
                          const SizedBox(width: 8),
                          _Chip(
                            key: const Key('flick-blinker'),
                            label: blinkerFlicked
                                ? 'Blinker flicked ✓'
                                : 'Flick blinker →',
                            selected: blinkerFlicked,
                            accent: const Color(0xFF4FA3FF),
                            onTap: onFlickBlinker,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _Chip(
                          key: const Key('demo-route-source'),
                          label: switch (routeSourceIdx) {
                            0 => 'Route: Rivian Maps',
                            1 => 'Route: Mapbox fallback',
                            _ => 'Route: none',
                          },
                          selected: routeSourceIdx != 2,
                          accent: routeSourceIdx == 1
                              ? const Color(0xFFE8A838)
                              : const Color(0xFF2EC4B6),
                          onTap: onRouteSource,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-exit-lane-prep'),
                          label: 'Exit lane prep',
                          selected: exitLanePrep,
                          accent: const Color(0xFF2EC4B6),
                          onTap: onExitLanePrep,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-bsm-blocked-exit'),
                          label: 'BSM blocks exit',
                          selected: bsmBlocksExit,
                          accent: const Color(0xFFFF6E40),
                          onTap: onBsmBlocksExit,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-block-reason'),
                          label: switch (blockReasonIdx) {
                            1 => 'Hold: Road Edge',
                            2 => 'Hold: Speed High',
                            3 => 'Hold: Nav Stale',
                            _ => 'Hold: none',
                          },
                          selected: blockReasonIdx != 0,
                          accent: const Color(0xFFFFC46B),
                          onTap: onBlockReason,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-yolo-fusion'),
                          label: switch (yoloFusionMode) {
                            1 => 'YOLO Fusion',
                            2 => 'YOLO Paused',
                            _ => 'YOLO: Off',
                          },
                          selected: yoloFusionMode != 0,
                          accent: yoloFusionMode == 2
                              ? const Color(0xFFF59E0B)
                              : const Color(0xFF22D3EE),
                          onTap: onYoloFusion,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-park-review'),
                          label: parkReviewDemo ? 'Park Review ✓' : 'Park Review',
                          selected: parkReviewDemo,
                          accent: const Color(0xFF10B981),
                          onTap: onParkReviewDemo,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-calm-ar'),
                          label: calmHighwayDemo ? 'Calm 25% ✓' : 'Calm 25%',
                          selected: calmHighwayDemo,
                          accent: const Color(0xFF2DD4BF),
                          onTap: onCalmHighwayDemo,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-steer-lag'),
                          label: steerLagDemo ? 'Steer Lag +20° ✓' : 'Steer Lag +20°',
                          selected: steerLagDemo,
                          accent: const Color(0xFFF59E0B),
                          onTap: onSteerLagDemo,
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-chime-signal'),
                          label: '♪ Signal →',
                          selected: false,
                          accent: const Color(0xFF80D8A6),
                          onTap: () => onPreviewChime(
                            StereoChimeCue.blinkerConfirm,
                            StereoChimeSide.right,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-chime-steer-lag'),
                          label: '♪ Steer Lag ←',
                          selected: false,
                          accent: const Color(0xFFE8A838),
                          onTap: () => onPreviewChime(
                            StereoChimeCue.steerLag,
                            StereoChimeSide.left,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _Chip(
                          key: const Key('demo-chime-bsm'),
                          label: '♪ BSM ←',
                          selected: false,
                          accent: const Color(0xFFFF3B30),
                          onTap: () => onPreviewChime(
                            StereoChimeCue.bsmConflict,
                            StereoChimeSide.left,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color accent;

  const _Chip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.accent = const Color(0xFF3DDCFF),
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? accent.withValues(alpha: 0.22) : const Color(0x331C2838),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? accent : const Color(0x44FFFFFF),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : const Color(0xCCFFFFFF),
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassButton extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;

  const _GlassButton({super.key, required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xD8121C2C), Color(0xD8080E18)],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0x44FFFFFF), width: 1.0),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 12,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Clean dark synthetic night highway behind the real model overlay.
class NightHighwayPainter extends CustomPainter {
  final double t;
  final bool exitLane;
  final bool roundabout;

  NightHighwayPainter({
    required this.t,
    required this.exitLane,
    required this.roundabout,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final sky = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(0, size.height),
        const [Color(0xFF05070C), Color(0xFF0A1220), Color(0xFF101820)],
        const [0.0, 0.48, 1.0],
      );
    canvas.drawRect(Offset.zero & size, sky);

    // stars
    final star = Paint()..color = const Color(0x88D6E6FF);
    final rng = Random(7);
    for (var i = 0; i < 70; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height * 0.42;
      canvas.drawCircle(Offset(x, y), rng.nextDouble() * 1.3 + 0.3, star);
    }

    final horizon = size.height * 0.46;
    final vp = Offset(size.width * 0.5, horizon);

    // distant glow
    canvas.drawCircle(
      vp,
      size.width * 0.18,
      Paint()
        ..shader = ui.Gradient.radial(
          vp,
          size.width * 0.18,
          const [Color(0x332F80ED), Color(0x000A0E17)],
        ),
    );

    // road
    final road = Path()
      ..moveTo(size.width * 0.08, size.height)
      ..lineTo(size.width * 0.42, horizon)
      ..lineTo(size.width * 0.58, horizon)
      ..lineTo(size.width * 0.92, size.height)
      ..close();
    canvas.drawPath(road, Paint()..color = const Color(0xFF141A22));

    // shoulders
    final shoulder = Paint()
      ..color = const Color(0xFFD4AF6A).withValues(alpha: 0.55)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(size.width * 0.08, size.height), Offset(size.width * 0.42, horizon), shoulder);
    canvas.drawLine(Offset(size.width * 0.92, size.height), Offset(size.width * 0.58, horizon), shoulder);

    if (exitLane) {
      final exit = Path()
        ..moveTo(size.width * 0.62, size.height)
        ..lineTo(size.width * 0.55, horizon + size.height * 0.08)
        ..lineTo(size.width * 0.98, size.height * 0.78)
        ..lineTo(size.width * 1.05, size.height)
        ..close();
      canvas.drawPath(exit, Paint()..color = const Color(0xFF1A2430));
    }

    if (roundabout) {
      final c = Offset(size.width * 0.62, horizon + size.height * 0.16);
      canvas.drawOval(
        Rect.fromCenter(center: c, width: size.width * 0.16, height: size.height * 0.07),
        Paint()
          ..color = const Color(0xFF2A3340)
          ..style = PaintingStyle.fill,
      );
      canvas.drawOval(
        Rect.fromCenter(center: c, width: size.width * 0.16, height: size.height * 0.07),
        Paint()
          ..color = const Color(0x66D4AF6A)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    // moving lane dashes
    final dash = Paint()
      ..color = const Color(0xCCE8EEF6)
      ..strokeCap = StrokeCap.round;
    for (final lane in [-0.33, 0.33]) {
      for (var i = 0; i < 14; i++) {
        final phase = (i / 14 + t) % 1.0;
        final depth = pow(phase, 1.7).toDouble();
        final y = horizon + (size.height - horizon) * depth;
        final halfRoad = ui.lerpDouble(size.width * 0.08, size.width * 0.42, depth)!;
        final x = vp.dx + lane * halfRoad * 2;
        final len = ui.lerpDouble(4, 28, depth)!;
        dash.strokeWidth = ui.lerpDouble(1.2, 5, depth)!;
        canvas.drawLine(Offset(x, y), Offset(x, y + len), dash);
      }
    }
  }

  @override
  bool shouldRepaint(NightHighwayPainter old) =>
      old.t != t || old.exitLane != exitLane || old.roundabout != roundabout;
}
