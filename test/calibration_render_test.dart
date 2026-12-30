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
}
