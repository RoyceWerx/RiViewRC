import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/onroad/motion_interpolator.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

void main() {
  group('mici os04c10 real-footage AR calibration', () {
    test('mici os04c10 narrow and wide intrinsics', () {
      final cam = deviceCameras[('mici', 'os04c10')]!;
      expect(cam.fcam.width, 1344);
      expect(cam.fcam.height, 760);
      expect(cam.fcam.focalLength, 1141.5);
      expect(cam.ecam.focalLength, 425.25);
    });

    test('overlay zoom matches unzoomed BoxFit.cover video', () {
      // Stock bigscreen zooms the road texture by 1.1 (wide 2.0). RiViewRC
      // draws the WebRTC frame with plain BoxFit.cover, so the overlay zoom
      // must stay 1.0. Dec 29 R1S fcamera frames: model lanes sit on the
      // painted lines at 1.0 and splay outside them at 1.1.
      expect(kRoadOverlayZoom, 1.0);
      expect(kWideOverlayZoom, 1.0);
    });

    test('BoxFit.cover scale is the larger axis ratio', () {
      // 1344x760 frame on a 1920x1200 tablet: height ratio wins, sides crop.
      const camW = 1344.0, camH = 760.0;
      const screenW = 1920.0, screenH = 1200.0;
      final scale = [screenW / camW, screenH / camH].reduce((a, b) => a > b ? a : b);
      expect(scale, closeTo(screenH / camH, 1e-9));
      // Native frame size is 1:1.
      final native = [1344 / camW, 760 / camH].reduce((a, b) => a > b ? a : b);
      expect(native, 1.0);
      expect(1141.5 * native * kRoadOverlayZoom, 1141.5);
    });

    test('radar-frame dRel is shifted into the camera frame', () {
      expect(kRadarToCamera, 1.52);

      final s = UIState();
      s.vEgo = 15.0;
      s.applyRadarTracks({
        'points': [
          {'trackId': 7, 'dRel': 20.0, 'yRel': 3.6, 'vRel': 0.5},
        ],
      });
      expect(s.liveTracksFromRadar, isTrue);
      final tracks = collectRawTracks(s);
      final t = tracks.firstWhere((e) => e.id == 7);
      expect(t.dRel, closeTo(21.52, 1e-6));
    });

    test('liveTracks already in camera frame are not shifted', () {
      final s = UIState();
      s.vEgo = 15.0;
      s.applyLiveTracks([
        {'trackId': 8, 'dRel': 20.0, 'yRel': 3.6, 'vRel': 0.5},
      ]);
      expect(s.liveTracksFromRadar, isFalse);
      final t = collectRawTracks(s).firstWhere((e) => e.id == 8);
      expect(t.dRel, closeTo(20.0, 1e-6));
    });

    test('cereal lead uses present and radar-frame distance', () {
      expect(leadIsPresent({'present': true}), isTrue);
      expect(leadIsPresent({'status': true}), isTrue);
      expect(leadIsPresent({'present': false, 'status': false}), isFalse);

      final s = UIState();
      s.vEgo = 0.0;
      s.applyRadarState({
        'leadOne': {
          'present': true,
          'radar': true,
          'dRel': 7.4,
          'yRel': -1.2,
          'vRel': 0.0,
        },
      });
      final lead = collectRawTracks(s).firstWhere((e) => e.isLead);
      expect(lead.dRel, closeTo(7.4 + kRadarToCamera, 1e-6));
    });

    test('demo lead with status stays in the camera frame', () {
      final s = UIState();
      s.applyRadarState({
        'leadOne': {'status': true, 'dRel': 30.0, 'yRel': 0.0, 'vRel': 0.0},
      });
      final lead = collectRawTracks(s).firstWhere((e) => e.isLead);
      expect(lead.dRel, closeTo(30.0, 1e-6));
    });
  });
}
