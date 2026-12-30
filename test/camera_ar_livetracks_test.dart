import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/motion_interpolator.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/system/webrtc/webrtcd_api.dart';

UIState _calibrated() {
  final s = UIState()
    ..isConnected = true
    ..enabled = true
    ..status = UIStatus.engaged
    ..vEgo = 25.0
    ..rpyCalib = [0.0, 0.02, 0.0]
    ..calStatus = 'calibrated'
    ..calibHeight = [1.22]
    ..deviceType = 'tici'
    ..sensor = 'os04c10';
  const n = 33;
  s.pathX = List.generate(n, (i) => i * 3.0);
  s.pathY = List.generate(n, (_) => 0.0);
  s.pathZ = List.generate(n, (_) => 0.0);
  const lanes = [-5.4, -1.8, 1.8, 5.4];
  s.laneLineX = List.generate(4, (_) => List.generate(n, (i) => i * 3.0));
  s.laneLineY =
      List.generate(4, (l) => List.generate(n, (_) => lanes[l]));
  s.laneLineZ = List.generate(4, (_) => List.generate(n, (_) => 1.22));
  s.laneLineProbs = [0.75, 0.98, 0.98, 0.7];
  const edges = [-7.4, 7.6];
  s.roadEdgeX = List.generate(2, (_) => List.generate(n, (i) => i * 3.0));
  s.roadEdgeY =
      List.generate(2, (e) => List.generate(n, (_) => edges[e]));
  s.roadEdgeZ = List.generate(2, (_) => List.generate(n, (_) => 1.22));
  s.roadEdgeStds = [0.35, 0.35];
  return s;
}

const _transform = [
  [1000.0, 0.0, 640.0],
  [0.0, 1000.0, 360.0],
  [0.0, 0.0, 1.0],
];

// Simple pinhole-like car-space transform: x forward, y right, z down.
final _cam = [
  [0.0, 900.0, 0.0],
  [0.0, 0.0, 900.0],
  [1.0, 0.0, 0.0],
];

void main() {
  group('UIState liveTracks / brakePressed / YOLO', () {
    test('parses brakePressed from carState', () {
      final s = UIState();
      s.applyCarState({'vEgo': 10.0, 'brakePressed': true});
      expect(s.brakePressed, isTrue);
      s.applyCarState({'vEgo': 10.0, 'brakePressed': false});
      expect(s.brakePressed, isFalse);
      s.applyCarState({'vEgo': 10.0});
      expect(s.brakePressed, isFalse);
    });

    test('applyLiveTracks accepts list, tracks map and points map', () {
      final s = UIState();
      s.applyLiveTracks([
        {'trackId': 7, 'dRel': 20.0, 'yRel': 3.5}
      ]);
      expect(s.liveTracks.length, 1);
      s.applyLiveTracks({
        'tracks': [
          {'id': 8, 'dRel': 30.0}
        ]
      });
      expect(s.liveTracks.single['id'], 8);
      s.applyRadarTracks({
        'points': [
          {'trackId': 9, 'dRel': 12.0, 'yRel': -3.0, 'vRel': 1.0}
        ]
      });
      expect(s.liveTracks.single['trackId'], 9);
      s.applyLiveTracks(null);
      expect(s.liveTracks, isEmpty);
    });

    test('applyYoloObjects parses objs with int cls and normalized box', () {
      final s = UIState();
      s.applyYoloObjects({
        'objs': [
          {
            'id': 3,
            'cls': 6,
            'conf': 0.8,
            'box': [0.1, 0.2, 0.3, 0.6]
          },
          {'id': 4, 'cls': 2}, // no box -> skipped
        ]
      });
      expect(s.yoloObjects.length, 1);
      expect(s.yoloObjects.single.cls, 6);
      expect(yoloClassName(s.yoloObjects.single.cls), 'PED');
      expect(yoloClassName(3), 'TRUCK');
    });

    test('cereal adapter routes liveTracks, radarTracks, jetlinkDetections', () {
      final s = UIState();
      final a = CerealAdapter();
      a.apply(s, 
          '{"type":"liveTracks","data":[{"trackId":1,"dRel":15.0,"yRel":3.6,"cls":2}]}');
      expect(s.liveTracks.single['trackId'], 1);
      a.apply(s, 
          '{"type":"radarTracks","data":{"points":[{"trackId":5,"dRel":22.0,"yRel":0.1,"vRel":-1.0}]}}');
      expect(s.liveTracks.single['trackId'], 5);
      a.apply(s, 
          '{"type":"jetlinkDetections","data":{"objs":[{"id":5,"cls":4,"conf":0.9,"box":[0.4,0.4,0.6,0.7]}]}}');
      expect(s.yoloObjects.single.cls, 4);
      // Older streams without these messages leave state untouched.
      final before = s.liveTracks;
      a.apply(s, '{"type":"carState","data":{"vEgo":5.0}}');
      expect(identical(s.liveTracks, before), isTrue);
    });

    test('PR #11 wire contract: liveTracks list, radarTracks points, jetlinkDetections', () {
      final s = UIState();
      final a = CerealAdapter();
      // PR #11 emits type liveTracks with data as a bare List (up to 24 @ 10 Hz)
      a.apply(s,
          '{"type":"liveTracks","logMonoTime":1,"valid":true,"data":[{"trackId":21,"dRel":18.5,"yRel":3.6,"vRel":-1.2},{"trackId":22,"dRel":40.0,"yRel":-3.7,"vRel":0.4}]}');
      expect(s.liveTracks.length, 2);
      expect(s.liveTracks[0]['trackId'], 21);
      expect(s.liveTracks[1]['yRel'], -3.7);
      // Raw cereal radarTracks: data.points
      a.apply(s,
          '{"type":"radarTracks","data":{"errors":{"canError":false},"points":[{"trackId":31,"dRel":25.0,"yRel":0.2,"vRel":-0.3}]}}');
      expect(s.liveTracks.single['trackId'], 31);
      // radarTracks without points is ignored gracefully
      a.apply(s, '{"type":"radarTracks","data":{"errors":{}}}');
      expect(s.liveTracks.single['trackId'], 31);
      // jetlinkDetections envelope with int and string cls
      a.apply(s,
          '{"type":"jetlinkDetections","data":{"v":1,"ts_ms":123456,"hz":10.0,"status":"ok","det_ms":7.4,"objs":[{"id":31,"cls":2,"conf":0.91,"box":[0.40,0.42,0.55,0.70]},{"id":77,"cls":"pedestrian","conf":0.66,"box":[0.1,0.5,0.14,0.7]}]}}');
      expect(s.yoloObjects.length, 2);
      expect(s.yoloObjects[0].id, 31);
      expect(yoloClassName(s.yoloObjects[0].cls), 'SUV');
      expect(yoloClassName(s.yoloObjects[1].cls), 'PED');
      expect(s.yoloObjects[1].box, [0.1, 0.5, 0.14, 0.7]);
    });

    test('bridge subscribes radarTracks but no synthetic names', () {
      expect(bridgeServicesOut, contains('radarTracks'));
      expect(bridgeServicesOut, isNot(contains('liveTracks')));
      expect(bridgeServicesOut, isNot(contains('jetlinkDetections')));
    });
  });

  group('VectorSceneInterpolator', () {
    test('critically damped smoothing converges without overshoot', () {
      var x = 0.0, v = 0.0;
      var maxX = 0.0;
      for (var i = 0; i < 120; i++) {
        final r = criticalDampStep(x, v, 10.0, 12.0, 1 / 60);
        x = r[0];
        v = r[1];
        maxX = max(maxX, x);
      }
      expect(x, closeTo(10.0, 0.01));
      expect(maxX, lessThanOrEqualTo(10.0 + 1e-6));
    });

    test('liveTracks are keyed by trackId and fade in/out smoothly', () {
      final s = _calibrated();
      s.liveTracks = [
        {'trackId': 11, 'dRel': 30.0, 'yRel': 3.6, 'vRel': 1.0, 'cls': 3},
        {'trackId': 12, 'dRel': 45.0, 'yRel': -3.6, 'vRel': -2.0, 'label': 'suv'},
      ];
      final interp = VectorSceneInterpolator();
      var snap = interp.step(s, 0);
      expect(snap.tracks.map((t) => t.id).toSet(), {11, 12});
      final truck = snap.tracks.firstWhere((t) => t.id == 11);
      expect(truck.label, 'TRUCK');

      // Move track 11 closer; smoothed position glides, doesn't jump.
      s.liveTracks = [
        {'trackId': 11, 'dRel': 20.0, 'yRel': 3.6, 'vRel': 1.0, 'cls': 3},
      ];
      snap = interp.step(s, 1 / 60);
      final moved = snap.tracks.firstWhere((t) => t.id == 11);
      expect(moved.dRel, lessThan(30.0));
      expect(moved.dRel, greaterThan(20.0));
      final fading = snap.tracks.firstWhere((t) => t.id == 12);
      expect(fading.alpha, lessThan(1.0));
      expect(fading.alpha, greaterThan(0.0));

      for (var i = 0; i < 30; i++) {
        snap = interp.step(s, 1 / 60);
      }
      expect(snap.tracks.any((t) => t.id == 12), isFalse);
      expect(snap.tracks.firstWhere((t) => t.id == 11).dRel, closeTo(20.0, 0.2));
    });

    test('falls back to leadOne/leadTwo + blindspot when liveTracks empty', () {
      final s = _calibrated();
      s.leadOne = {'status': true, 'dRel': 30.0, 'yRel': 0.0, 'vRel': -1.0};
      s.leadTwo = {'status': true, 'dRel': 60.0, 'yRel': 3.5, 'vRel': 0.0};
      s.leftBlindspot = true;
      final interp = VectorSceneInterpolator();
      final snap = interp.step(s, 1 / 60);
      expect(snap.tracks.length, 3);
      expect(snap.tracks.where((t) => t.isLead).length, 1);
    });

    test('demo traffic fallback keeps stable ids', () {
      final s = _calibrated();
      s.trafficVehicles = [
        {'trackId': 201, 'type': 'sedan', 'dRel': 14.0, 'xOffset': -3.75},
      ];
      final snap = (VectorSceneInterpolator()..step(s, 0)).snapshot;
      final t = snap.tracks.single;
      expect(t.id, 201);
      expect(t.yRel, closeTo(3.75, 1e-9));
    });

    test('distanceTravelledM integrates vEgo continuously', () {
      final s = _calibrated()..vEgo = 20.0;
      final interp = VectorSceneInterpolator();
      interp.step(s, 0);
      for (var i = 0; i < 60; i++) {
        interp.step(s, 1 / 60);
      }
      expect(interp.distanceTravelledM, closeTo(20.0, 0.01));
    });

    test('brakeIntensity rises with brakePressed and negative aEgo', () {
      final s = _calibrated();
      expect(brakeIntensityTarget(s), 0.0);
      s.aEgo = -3.0;
      expect(brakeIntensityTarget(s), closeTo(1.0, 1e-9));
      s.aEgo = 0.0;
      s.brakePressed = true;
      expect(brakeIntensityTarget(s), 1.0);
      final interp = VectorSceneInterpolator();
      interp.step(s, 0);
      VectorSceneSnapshot snap = interp.snapshot;
      for (var i = 0; i < 60; i++) {
        snap = interp.step(s, 1 / 60);
      }
      expect(snap.brakeIntensity, greaterThan(0.95));
    });

    test('YOLO class id attaches to matching track', () {
      final s = _calibrated();
      s.liveTracks = [
        {'trackId': 5, 'dRel': 25.0, 'yRel': 0.0}
      ];
      s.applyYoloObjects({
        'objs': [
          {'id': 5, 'cls': 4, 'conf': 0.9, 'box': [0.4, 0.4, 0.6, 0.6]}
        ]
      });
      final snap = (VectorSceneInterpolator()..step(s, 0)).snapshot;
      expect(snap.tracks.single.label, 'SEMI');
    });
  });

  group('Camera-First AR ModelRenderer', () {
    Future<void> paintOnce(WidgetTester tester, UIState s,
        {VectorSceneSnapshot? snap,
        bool stealth = false,
        bool minimal = false}) async {
      await tester.pumpWidget(MaterialApp(
        home: CustomPaint(
          size: const Size(1280, 800),
          painter: ModelRendererPainter(
            state: s,
            carSpaceTransform: _cam,
            contentRect: const Rect.fromLTWH(30, 30, 1220, 740),
            snapshot: snap,
            nightStealth: stealth,
            arMinimal: minimal,
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
    }

    testWidgets('paints multi-lane liveTracks, lead cradle, chevrons',
        (tester) async {
      final s = _calibrated();
      s.jetlink.present = true;
      s.jetlink.bigActive = true;
      s.liveTracks = [
        {'trackId': 1, 'dRel': 32.0, 'yRel': 0.0, 'vRel': -0.5},
        {'trackId': 2, 'dRel': 18.0, 'yRel': 3.6, 'vRel': 2.0, 'cls': 1},
        {'trackId': 3, 'dRel': 26.0, 'yRel': -3.6, 'vRel': -2.5, 'cls': 3},
      ];
      s.leadOne = {'status': true, 'dRel': 32.0, 'yRel': 0.0, 'vRel': -0.5};
      final interp = VectorSceneInterpolator();
      var snap = interp.step(s, 0);
      for (var i = 0; i < 30; i++) {
        snap = interp.step(s, 1 / 60);
      }
      expect(snap.tracks.length, 3);
      await paintOnce(tester, s, snap: snap);
      await paintOnce(tester, s, snap: snap, minimal: true);
    });

    testWidgets('curb warning, BSM edge glow, lane-prep carpet, braking',
        (tester) async {
      final s = _calibrated();
      s.roadEdgeY = [
        List.generate(33, (_) => -1.2),
        List.generate(33, (_) => 7.6),
      ];
      s.leftBlindspot = true;
      s.leftBlinker = true;
      s.rightBlindspot = true;
      s.brakePressed = true;
      s.navGuided.enabled = true;
      s.navGuided.active = true;
      s.navGuided.maneuverKind = NavManeuverKind.exit;
      s.navGuided.maneuverDirection = NavManeuverDirection.right;
      s.navGuided.lanePrepActive = true;
      s.jetlink.present = true;
      s.jetlink.fallbackActive = true;
      await paintOnce(tester, s);
      s.navGuided.blockReason = 'blindspot';
      s.rightBlindspot = true;
      await paintOnce(tester, s);
    });

    testWidgets('Night Stealth paints without exceptions', (tester) async {
      final s = _calibrated();
      s.leftBlindspot = true;
      s.jetlink.present = true;
      s.jetlink.bigActive = true;
      s.leadOne = {'status': true, 'dRel': 20.0, 'yRel': 0.0, 'vRel': -3.0};
      await paintOnce(tester, s, stealth: true);
    });

    testWidgets('AR layer is isolated in a RepaintBoundary and density toggles',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final s = _calibrated();
      final ux = HudUxController(persistPreferences: false);
      addTearDown(() {
        ux.dispose();
        s.dispose();
      });
      await tester.pumpWidget(MaterialApp(
        home: AugmentedRoadView(uiState: s, uxController: ux),
      ));
      await tester.pump();
      expect(find.byKey(const Key('camera-ar-layer')), findsOneWidget);
      expect(
        tester.widget(find.byKey(const Key('camera-ar-layer'))),
        isA<RepaintBoundary>(),
      );
      expect(find.byKey(const Key('toggle-ar-density')), findsOneWidget);
      expect(find.text('AR: Full'), findsOneWidget);
      await tester.tap(find.byKey(const Key('toggle-ar-density')));
      await tester.pump();
      expect(ux.arMinimal, isTrue);
      expect(find.text('AR: Minimal'), findsOneWidget);
      expect(find.byKey(const Key('toggle-vector-view')), findsOneWidget);
    });
  });

  test('unused transform constant compiles', () {
    expect(_transform.length, 3);
  });
}
