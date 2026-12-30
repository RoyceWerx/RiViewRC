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
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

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
}
