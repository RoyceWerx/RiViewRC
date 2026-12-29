import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/vector_view_painter.dart';
import 'package:opview/selfdrive/ui/onroad/vehicle_sprites.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

Future<ui.Image> _render(FsdVectorViewPainter painter, Size size) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  painter.paint(canvas, size);
  final picture = recorder.endRecording();
  final image = await picture.toImage(size.width.toInt(), size.height.toInt());
  picture.dispose();
  return image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('VehicleSpriteAtlas decodes all 5 photorealistic vehicle sprites', () async {
    final atlas = VehicleSpriteAtlas.instance;
    expect(atlas.isReady, isFalse);
    await atlas.ensureLoaded();
    expect(atlas.failed, isFalse);
    expect(atlas.isReady, isTrue);
    for (final kind in VehicleSpriteKind.values) {
      final img = atlas[kind];
      expect(img, isNotNull, reason: '$kind missing');
      expect(img!.width, greaterThan(100));
      expect(img.height, greaterThan(100));
    }
    // R1S cutout is portrait-ish and taller than the sedan rear view.
    expect(atlas.r1s!.height, greaterThanOrEqualTo(atlas.r1s!.width));
  });

  test('sprite-backed FsdVectorViewPainter paints R1S + traffic in day and Night Stealth', () async {
    final atlas = VehicleSpriteAtlas.instance;
    await atlas.ensureLoaded();
    const size = Size(1280, 800);
    final st = UIState()
      ..vEgo = 29.0
      ..aEgo = -1.8
      ..steeringAngleDeg = -14.0
      ..leftBlinker = true
      ..status = UIStatus.engaged
      ..activeScenario = 'highwayCruise'
      ..leadOne = {
        'status': true,
        'dRel': 24.0,
        'yRel': 0.0,
        'vRel': -2.0,
        'type': 'suv',
      }
      ..trafficVehicles = [
        {'dRel': 16.0, 'xOffset': -3.6, 'vRel': 0.5, 'type': 'sedan'},
        {'dRel': 32.0, 'xOffset': 3.7, 'vRel': -1.8, 'type': 'pickup'},
        {'dRel': 50.0, 'xOffset': 3.8, 'vRel': -0.4, 'type': 'semi'},
      ];
    addTearDown(st.dispose);

    for (final stealth in [false, true]) {
      final procedural = await _render(
        FsdVectorViewPainter(state: st, animPhase: 0.05, nightStealth: stealth),
        size,
      );
      final sprite = await _render(
        FsdVectorViewPainter(
          state: st,
          animPhase: 0.05,
          nightStealth: stealth,
          sprites: atlas,
        ),
        size,
      );
      final a = await procedural.toByteData(format: ui.ImageByteFormat.rawRgba);
      final b = await sprite.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(a, isNotNull);
      expect(b, isNotNull);
      var diff = 0;
      final ab = a!.buffer.asUint8List();
      final bb = b!.buffer.asUint8List();
      for (int i = 0; i < ab.length; i += 4) {
        if (ab[i] != bb[i] || ab[i + 1] != bb[i + 1] || ab[i + 2] != bb[i + 2]) {
          diff++;
        }
      }
      expect(diff, greaterThan(2000),
          reason: 'sprite path should visibly differ from procedural fallback');

      final outDir = Platform.environment['RIVIEW_PREVIEW_DIR'];
      if (outDir != null) {
        final png = await sprite.toByteData(format: ui.ImageByteFormat.png);
        File('$outDir/preview_sprite_${stealth ? 'stealth' : 'day'}.png')
            .writeAsBytesSync(png!.buffer.asUint8List());
      }
      procedural.dispose();
      sprite.dispose();
    }
  });
}
