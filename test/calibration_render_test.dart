// Offline real-footage calibration renderer (not a regression test).
//
// Reads synced Dec 29 frame PNGs + telemetry JSON from
// /workspace/RiViewRC/calibration_out/frames and renders the real
// AugmentedRoadView (camera background + Camera-First AR painter) at the
// native 1344x760 road-camera size, so the projection is 1:1 with the frame.
//
// Run: CALIB_RENDER=1 flutter test test/calibration_render_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/adaptive_ar.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/video_watchdog.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/nav_destination.dart';

const _dir = '/workspace/RiViewRC/calibration_out/frames';

UIState _stateFrom(Map<String, dynamic> j) {
  final s = UIState();
  s.isConnected = true;
  s.started = true;
  s.isMetric = false;
  s.applyDeviceState({'deviceType': j['deviceType'] ?? j['initDeviceType']});
  s.applyRoadCameraState({'sensor': j['sensor']});
  final c = j['calib'] as Map<String, dynamic>;
  s.applyLiveCalibration({
    'rpyCalib': c['rpyCalib'],
    'wideFromDeviceEuler': c['wideFromDeviceEuler'],
    'calStatus': c['calStatus'],
    'height': c['height'],
  });
  s.applyRadarState(Map<String, dynamic>.from(j['radarState'] as Map));
  s.applyRadarTracks({'points': j['radarTracks']});
  final cs = Map<String, dynamic>.from(j['carState'] as Map);
  cs['vEgoCluster'] = cs['vEgo'];
  s.applyCarState(cs);
  final nav = j['navGuided'];
  if (nav is Map) {
    s.applyLongitudinalPlanSP({'navGuided': Map<String, dynamic>.from(nav)});
  }
  s.applyModelV2(Map<String, dynamic>.from(j['modelV2'] as Map));
  return s;
}

void main() {
  final enabled = Platform.environment['CALIB_RENDER'] == '1';
  testWidgets('render calibration frames', (tester) async {
    if (!enabled) return;
    final fontLoader = FontLoader('Roboto');
    final fontData = File('assets/fonts/Roboto.ttf').readAsBytesSync();
    fontLoader.addFont(Future.value(ByteData.sublistView(fontData)));
    await fontLoader.load();

    final suffix = Platform.environment['CALIB_SUFFIX'] ?? '';
    final names = Directory(_dir)
        .listSync()
        .map((e) => e.path)
        .where((p) => p.endsWith('.json'))
        .map((p) => p.substring(_dir.length + 1, p.length - 5))
        .toList()
      ..sort();

    for (final name in names) {
      final j = json.decode(File('$_dir/$name.json').readAsStringSync())
          as Map<String, dynamic>;
      final bytes = File('$_dir/$name.png').readAsBytesSync();
      final codec = await tester.runAsync(() => ui.instantiateImageCodec(bytes));
      final frame = (await tester.runAsync(() => codec!.getNextFrame()))!.image;

      tester.view.physicalSize = const Size(1344, 760);
      tester.view.devicePixelRatio = 1.0;
      final state = _stateFrom(j);
      final ux = HudUxController(persistPreferences: false);
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: RepaintBoundary(
          key: key,
          child: AugmentedRoadView(
            uiState: state,
            uxController: ux,
            background: RawImage(image: frame, fit: BoxFit.cover),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      final boundary =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await tester.runAsync(() => boundary.toImage(pixelRatio: 1.0));
      final png = await tester.runAsync(
          () => img!.toByteData(format: ui.ImageByteFormat.png));
      File('/workspace/RiViewRC/calibration_out/render_$name$suffix.png')
          .writeAsBytesSync(png!.buffer.asUint8List());
      ux.dispose();
      await tester.pumpWidget(const SizedBox());
    }
    tester.view.reset();
  });

  testWidgets('render v2 slowdown + YOLO bumper-snap calibration frame',
      (tester) async {
    if (Platform.environment['CALIB_V2_RENDER'] != '1') return;
    final fontLoader = FontLoader('Roboto');
    final fontData = File('assets/fonts/Roboto.ttf').readAsBytesSync();
    fontLoader.addFont(Future.value(ByteData.sublistView(fontData)));
    await fontLoader.load();

    final j = json.decode(File('$_dir/seg7_f1010.json').readAsStringSync())
        as Map<String, dynamic>;
    final bytes = File('$_dir/seg7_f1010.png').readAsBytesSync();
    final codec = await tester.runAsync(() => ui.instantiateImageCodec(bytes));
    final frame = (await tester.runAsync(() => codec!.getNextFrame()))!.image;

    tester.view.physicalSize = const Size(1344, 760);
    tester.view.devicePixelRatio = 1.0;

    final state = _stateFrom(j);
    state.enabled = true;
    state.longActive = true;
    state.status = UIStatus.engaged;
    state.vEgo = 8.9; // ~20 mph approaching 12 mph roundabout slowdown
    state.vEgoCluster = 8.9;
    state.aEgo = -1.35; // Rivian emerald regen micro-bar
    state.applyJetlink({
      'bigActive': true,
      'fallbackActive': false,
      'modelName': 'Springbock',
      'frameTimeMs': 18.4,
      'p95Ms': 21.2,
      'planSha': '9a4f2c1b',
      'tempC': 58.0,
      'transport': 'usb',
    });
    state.applyNavGuided({
      'enabled': true,
      'active': true,
      'maneuverKind': 'roundabout',
      'maneuverDirection': 'right',
      'maneuverDistance': 12.5,
      'targetSpeed': 5.36, // 12 mph
      'routeSource': 'rivian_google_maps',
    });
    // Pixel-exact YOLO box for the real white F-150 pickup in seg7_f1010.png
    state.applyYoloObjects({
      'v': 1,
      'ts_ms': DateTime.now().millisecondsSinceEpoch,
      'hz': 20.0,
      'status': 'ok',
      'det_ms': 8.1,
      'objs': [
        {
          'id': 501,
          'cls': 3, // pickup/truck
          'conf': 0.94,
          'box': [0.525, 0.270, 0.652, 0.422],
        },
      ],
    });
    state.notifyNow();

    final ux = HudUxController(persistPreferences: false)
      ..toggleTelemetryStrip(); // keep top-right Jetlink pill visible
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: RepaintBoundary(
        key: key,
        child: AugmentedRoadView(
          uiState: state,
          uxController: ux,
          background: RawImage(image: frame, fit: BoxFit.cover),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await tester.runAsync(() => boundary.toImage(pixelRatio: 1.0));
    final png = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.png));
    File('/workspace/RiViewRC/calibration_out/cal_v2_slowdown_yolo.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
    ux.dispose();
    await tester.pumpWidget(const SizedBox());
    tester.view.reset();
  });

  testWidgets('render v3 adaptive AR calm vs sharp bloom comparison frame',
      (tester) async {
    if (Platform.environment['CALIB_V3_RENDER'] != '1') return;
    final fontLoader = FontLoader('Roboto');
    final fontData = File('assets/fonts/Roboto.ttf').readAsBytesSync();
    fontLoader.addFont(Future.value(ByteData.sublistView(fontData)));
    await fontLoader.load();

    final j = json.decode(File('$_dir/seg7_f1010.json').readAsStringSync())
        as Map<String, dynamic>;
    final bytes = File('$_dir/seg7_f1010.png').readAsBytesSync();
    final codec = await tester.runAsync(() => ui.instantiateImageCodec(bytes));
    final frame = (await tester.runAsync(() => codec!.getNextFrame()))!.image;

    // Render side-by-side 2688x760 split: Left = Calm-Highway 25% Glass,
    // Right = Sharp-Intersection + BSM Conflict Bloom (100% contrast).
    tester.view.physicalSize = const Size(1344, 760);
    tester.view.devicePixelRatio = 1.0;

    Future<ui.Image> renderPanel({required bool calm}) async {
      final s = _stateFrom(j);
      s.enabled = true;
      s.status = UIStatus.engaged;
      s.vEgo = calm ? 29.06 : 16.5; // 65 mph calm vs 37 mph approaching turn
      s.vEgoCluster = s.vEgo;
      s.vCruiseCluster = 29.06;
      s.vEgoClusterSeen = true;
      s.jetlink.present = true;
      s.jetlink.bigActive = true;
      s.jetlink.frameTimeMs = 20.4;
      s.jetlink.p95Ms = 22.1;
      s.jetlink.modelName = 'Springbock';
      if (calm) {
        s.navGuided.clear();
        s.leftBlindspot = false;
        s.rightBlindspot = false;
      } else {
        s.navGuided.enabled = true;
        s.navGuided.active = true;
        s.navGuided.maneuverKind = NavManeuverKind.turn;
        s.navGuided.maneuverDirection = NavManeuverDirection.right;
        s.navGuided.maneuverDistance = 85.0;
        s.navGuided.targetSpeedMs = 6.7;
        s.rightBlindspot = true;
        s.rightBlinker = true;
      }
      s.notifyNow();

      final ux = HudUxController(persistPreferences: false);
      final adaptive = AdaptiveArController();
      if (calm) {
        adaptive.forceCalmForDemo();
      }
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: RepaintBoundary(
          key: key,
          child: AugmentedRoadView(
            uiState: s,
            uxController: ux,
            adaptiveArController: adaptive,
            background: RawImage(image: frame, fit: BoxFit.cover),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      final boundary =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final img = await tester.runAsync(() => boundary.toImage(pixelRatio: 1.0));
      ux.dispose();
      await tester.pumpWidget(const SizedBox());
      return img!;
    }

    final calmImg = await renderPanel(calm: true);
    final sharpImg = await renderPanel(calm: false);

    // Composite top-over-bottom (1344 x 1540) with crisp labels so both panels
    // are full native 1344x760 resolution.
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1344, 1540),
      Paint()..color = const Color(0xFF0A0F16),
    );
    canvas.drawImage(calmImg, const Offset(0, 0), Paint());
    canvas.drawImage(sharpImg, const Offset(0, 780), Paint());
    canvas.drawRect(
      const Rect.fromLTWH(0, 760, 1344, 20),
      Paint()..color = const Color(0xFF1E293B),
    );

    void drawTag(String text, double y, Color accent) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: 'Roboto',
            color: accent,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bg = RRect.fromRectAndRadius(
        Rect.fromLTWH(16, y, tp.width + 24, tp.height + 12),
        const Radius.circular(8),
      );
      canvas.drawRRect(bg, Paint()..color = const Color(0xCC060A10));
      tp.paint(canvas, Offset(28, y + 6));
    }

    drawTag('TOP: Calm-Highway 25% Glass (65 mph, arCalmFactor = 1.0)', 14, const Color(0xFF2DD4BF));
    drawTag('BOTTOM: Sharp-Intersection + BSM Conflict Bloom (220 ms -> 1.0)', 794, const Color(0xFFFF6E40));

    final pic = recorder.endRecording();
    final outImg = await tester.runAsync(() => pic.toImage(1344, 1540));
    final png = await tester.runAsync(
      () => outImg!.toByteData(format: ui.ImageByteFormat.png),
    );
    File('/workspace/RiViewRC/calibration_out/cal_v3_adaptive_ar.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
    tester.view.reset();
  });

  testWidgets('render v4 homography-stabilized AR + stale-video watchdog verification frame',
      (tester) async {
    if (Platform.environment['CALIB_V4_RENDER'] != '1') return;
    final fontLoader = FontLoader('Roboto');
    final fontData = File('assets/fonts/Roboto.ttf').readAsBytesSync();
    fontLoader.addFont(Future.value(ByteData.sublistView(fontData)));
    await fontLoader.load();

    final j = json.decode(File('$_dir/seg7_f1010.json').readAsStringSync())
        as Map<String, dynamic>;
    final bytes = File('$_dir/seg7_f1010.png').readAsBytesSync();
    final codec = await tester.runAsync(() => ui.instantiateImageCodec(bytes));
    final frame = (await tester.runAsync(() => codec!.getNextFrame()))!.image;

    // Render 2-up verification image:
    // Top: livePose homography-stabilized AR on Dec 29 real R1S footage
    // Bottom: Stale-Video AR Watchdog active (> 600 ms stall) suppressing AR + Reconnecting… pill
    tester.view.physicalSize = const Size(1344, 1520);
    tester.view.devicePixelRatio = 1.0;

    final stateLive = _stateFrom(j);
    // Feed baseline + regen nose-dive livePose so homography stabilization is active
    stateLive.applyLivePose({
      'orientationNED': {'value': [0.004, 0.012, 0.0]},
      'angularVelocityDevice': {'value': [0.0, 0.02, 0.0]},
      'logMonoTime': 1000000000,
    });
    stateLive.applyModelV2(Map<String, dynamic>.from(j['modelV2'] as Map));
    stateLive.applyLivePose({
      'orientationNED': {'value': [0.006, 0.024, 0.0]},
      'angularVelocityDevice': {'value': [0.0, 0.04, 0.0]},
      'logMonoTime': 1050000000,
    });

    final stateStale = _stateFrom(j);
    final uxLive = HudUxController(persistPreferences: false);
    final uxStale = HudUxController(persistPreferences: false);
    var clock = DateTime.utc(2026, 12, 30, 18, 0, 0);
    final wdStale = VideoStaleWatchdog(clock: () => clock);
    wdStale.reportDecodedFrameCount(120, now: clock);
    clock = clock.add(const Duration(milliseconds: 750));
    wdStale.reportDecodedFrameCount(120, now: clock);

    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: RepaintBoundary(
        key: key,
        child: Column(
          children: [
            SizedBox(
              width: 1344,
              height: 760,
              child: AugmentedRoadView(
                uiState: stateLive,
                uxController: uxLive,
                uxSource: 'live',
                background: RawImage(image: frame, fit: BoxFit.cover),
              ),
            ),
            SizedBox(
              width: 1344,
              height: 760,
              child: AugmentedRoadView(
                uiState: stateStale,
                uxController: uxStale,
                uxSource: 'live',
                videoWatchdog: wdStale,
                background: RawImage(image: frame, fit: BoxFit.cover),
              ),
            ),
          ],
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));

    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await tester.runAsync(() => boundary.toImage(pixelRatio: 1.0));
    final png = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.png));
    File('/workspace/RiViewRC/calibration_out/cal_v4_homography_watchdog.png')
        .writeAsBytesSync(png!.buffer.asUint8List());

    uxLive.dispose();
    uxStale.dispose();
    wdStale.dispose();
    await tester.pumpWidget(const SizedBox());
    tester.view.reset();
  });

  testWidgets('render v5 turn-lane arrows + armed launch calibration frame',
      (tester) async {
    if (Platform.environment['CALIB_V5_RENDER'] != '1') return;
    final fontLoader = FontLoader('Roboto');
    final fontData = File('assets/fonts/Roboto.ttf').readAsBytesSync();
    fontLoader.addFont(Future.value(ByteData.sublistView(fontData)));
    await fontLoader.load();

    Future<ui.Image> loadImg(String name) async {
      final bytes = File('$_dir/$name.png').readAsBytesSync();
      final codec = await tester.runAsync(() => ui.instantiateImageCodec(bytes));
      return (await tester.runAsync(() => codec!.getNextFrame()))!.image;
    }

    final jTop = json.decode(File('$_dir/seg7_f1010.json').readAsStringSync())
        as Map<String, dynamic>;
    final jBot = json.decode(File('$_dir/seg5_f920.json').readAsStringSync())
        as Map<String, dynamic>;
    final frameTop = await loadImg('seg7_f1010');
    final frameBot = await loadImg('seg5_f920');

    // Top: Perspective-flat On-Asphalt Turn-Lane AR Arrows (<= 400 m)
    final stateTop = _stateFrom(jTop);
    stateTop.enabled = true;
    stateTop.longActive = true;
    stateTop.status = UIStatus.engaged;
    stateTop.vEgo = 17.8; // ~40 mph
    stateTop.vEgoCluster = 17.8;
    stateTop.gearShifter = 'drive';
    stateTop.applyJetlink({
      'bigActive': true,
      'fallbackActive': false,
      'modelName': 'Springbock',
      'frameTimeMs': 17.8,
      'transport': 'usb',
    });
    stateTop.applyNavGuided({
      'enabled': true,
      'active': true,
      'lanePrepActive': true,
      'maneuverKind': 'exit',
      'maneuverDirection': 'right',
      'maneuverDistance': 210.0,
      'targetSpeed': 15.6,
      'routeSource': 'rivian_google_maps',
      'lanes': [
        {'directions': ['straight'], 'active': false},
        {'directions': ['straight'], 'active': false},
        {'directions': ['right'], 'active': true},
      ],
    });

    // Bottom: Armed Launch Ready-to-Launch chevron at 0 mph in Drive
    final stateBot = _stateFrom(jBot);
    stateBot.enabled = false;
    stateBot.status = UIStatus.disengaged;
    stateBot.gearShifter = 'drive';
    stateBot.vEgo = 0.0;
    stateBot.vEgoCluster = 0.0;
    stateBot.leadOne = null;
    stateBot.liveTracks = const [];
    stateBot.yoloObjects = const [];
    stateBot.applyJetlink({
      'bigActive': true,
      'fallbackActive': false,
      'modelName': 'Springbock',
      'frameTimeMs': 16.5,
      'transport': 'usb',
    });
    stateBot.activeDestination = const NavDestination(
      lat: 39.9784,
      lon: -86.1180,
      name: 'US-31 Roundabout Loop',
      etaMinutes: 14,
      firstManeuver: 'Right onto US-31 N in 400 ft',
    );

    tester.view.physicalSize = const Size(1344, 1520);
    tester.view.devicePixelRatio = 1.0;

    final uxTop = HudUxController(persistPreferences: false);
    final uxBot = HudUxController(persistPreferences: false);
    final key = GlobalKey();

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: RepaintBoundary(
        key: key,
        child: Column(
          children: [
            SizedBox(
              width: 1344,
              height: 760,
              child: AugmentedRoadView(
                uiState: stateTop,
                uxController: uxTop,
                background: RawImage(image: frameTop, fit: BoxFit.cover),
              ),
            ),
            SizedBox(
              width: 1344,
              height: 760,
              child: AugmentedRoadView(
                uiState: stateBot,
                uxController: uxBot,
                background: RawImage(image: frameBot, fit: BoxFit.cover),
              ),
            ),
          ],
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 120));

    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final img = await tester.runAsync(() => boundary.toImage(pixelRatio: 1.0));
    final png = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.png));
    File('/workspace/RiViewRC/calibration_out/cal_v5_lanes_launch.png')
        .writeAsBytesSync(png!.buffer.asUint8List());

    uxTop.dispose();
    uxBot.dispose();
    stateTop.dispose();
    stateBot.dispose();
    await tester.pumpWidget(const SizedBox());
    tester.view.reset();
  });
}
