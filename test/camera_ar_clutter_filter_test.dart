import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/motion_interpolator.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

UIState _state({double vEgo = 25.0}) => UIState()
  ..isConnected = true
  ..enabled = true
  ..vEgo = vEgo;

Set<int> _ids(UIState s) =>
    collectRawTracks(s).map((t) => t.id).toSet();

Map<String, dynamic> _pt(int id, double d, double y, double v) =>
    {'trackId': id, 'dRel': d, 'yRel': y, 'vRel': v};

void main() {
  group('stationary roadside clutter filter (collectRawTracks)', () {
    test('stationary roadside radar points are filtered out', () {
      final s = _state(vEgo: 25.0);
      s.liveTracks = [
        _pt(1, 20.0, 4.5, -25.0), // pole, left roadside
        _pt(2, 35.0, -5.2, -24.6), // guardrail post, right
        _pt(3, 12.0, 5.8, -25.3), // mailbox
        _pt(4, 30.0, 3.6, 1.0), // moving adjacent car
      ];
      expect(_ids(s), {4});
    });

    test('moving adjacent-lane cars stay visible', () {
      final s = _state(vEgo: 25.0);
      s.liveTracks = [
        _pt(10, 18.0, 3.6, 3.0), // passing on the left
        _pt(11, 40.0, -3.7, -2.0), // slower car on the right
        _pt(12, 60.0, 3.7, 0.0), // same-speed car
        _pt(13, 25.0, -6.0, 1.5), // lateral boundary inclusive
        _pt(14, 2.0, 3.6, 0.5), // near boundary inclusive
        _pt(15, 90.0, -3.6, -0.5), // far boundary inclusive
      ];
      expect(_ids(s), {10, 11, 12, 13, 14, 15});
    });

    test('oncoming adjacent-lane traffic stays visible', () {
      final s = _state(vEgo: 20.0);
      s.liveTracks = [
        _pt(20, 50.0, 3.8, -40.0), // oncoming ~20 m/s
        _pt(21, 70.0, -4.0, -22.0), // oncoming slow
      ];
      expect(_ids(s), {20, 21});
    });

    test('out-of-bounds adjacent-lane points are filtered out', () {
      final s = _state(vEgo: 25.0);
      s.liveTracks = [
        _pt(30, 30.0, 6.5, 0.0), // too far left
        _pt(31, 30.0, -7.2, 1.0), // too far right
        _pt(32, 1.5, 3.6, 0.0), // too close
        _pt(33, 95.0, -3.6, 0.0), // too far ahead
        _pt(34, 30.0, 3.6, 0.0), // valid
      ];
      expect(_ids(s), {34});
      // Spatial caps also apply at low ego speed.
      s.vEgo = 1.0;
      expect(_ids(s), {34});
    });

    test('stopped cars in own lane and leadOne/leadTwo stay visible', () {
      final s = _state(vEgo: 15.0);
      s.leadOne = {
        'status': true,
        'radarTrackId': 40,
        'dRel': 12.0,
        'yRel': 0.1,
        'vRel': -15.0,
      };
      s.leadTwo = {
        'status': true,
        'radarTrackId': 41,
        'dRel': 28.0,
        'yRel': 3.4, // adjacent-lane leadTwo, stopped
        'vRel': -15.0,
      };
      s.liveTracks = [
        _pt(40, 12.0, 0.1, -15.0), // stopped leadOne
        _pt(41, 28.0, 3.4, -15.0), // stopped leadTwo in adjacent lane
        _pt(42, 45.0, -1.2, -15.0), // stopped own-lane car
        _pt(43, 22.0, 4.8, -15.0), // stationary roadside clutter
      ];
      final ids = _ids(s);
      expect(ids, containsAll([40, 41, 42]));
      expect(ids, isNot(contains(43)));
      final lead = collectRawTracks(s).firstWhere((t) => t.id == 40);
      expect(lead.isLead, isTrue);
    });

    test('leadOne/leadTwo omitted from liveTracks are still kept', () {
      final s = _state(vEgo: 10.0);
      s.leadOne = {
        'status': true,
        'dRel': 15.0,
        'yRel': 0.0,
        'vRel': -10.0,
      };
      s.leadTwo = {
        'status': true,
        'dRel': 33.0,
        'yRel': 0.3,
        'vRel': -10.0,
      };
      s.liveTracks = [_pt(50, 25.0, 4.5, -10.0)]; // clutter only
      final tracks = collectRawTracks(s);
      expect(tracks.any((t) => t.id == -1 && t.isLead), isTrue);
      expect(tracks.any((t) => t.id == -2), isTrue);
      expect(tracks.any((t) => t.id == 50), isFalse);
    });

    test('leadTwo already present in liveTracks is not duplicated', () {
      final s = _state(vEgo: 20.0);
      s.leadTwo = {
        'status': true,
        'radarTrackId': 60,
        'dRel': 40.0,
        'yRel': 0.2,
        'vRel': -1.0,
      };
      s.liveTracks = [_pt(60, 40.0, 0.2, -1.0)];
      expect(collectRawTracks(s).length, 1);
    });

    test('stationary adjacent track matched to jetlink vehicle class stays',
        () {
      final s = _state(vEgo: 22.0);
      s.liveTracks = [
        _pt(70, 25.0, 3.8, -22.0), // parked car beside road, SUV detection
        _pt(71, 30.0, -3.8, -22.0), // clutter, unknown detection
        _pt(72, 35.0, 4.0, -22.0), // clutter, pedestrian detection
        _pt(73, 40.0, -4.2, -22.0), // parked pickup, string class
      ];
      s.applyYoloObjects({
        'objs': [
          {'id': 70, 'cls': 2, 'conf': 0.9, 'box': [0.1, 0.4, 0.2, 0.6]},
          {'id': 71, 'cls': 0, 'conf': 0.9, 'box': [0.7, 0.4, 0.8, 0.6]},
          {'id': 72, 'cls': 6, 'conf': 0.9, 'box': [0.2, 0.4, 0.25, 0.6]},
          {
            'id': 73,
            'cls': 'pickup',
            'conf': 0.8,
            'box': [0.75, 0.4, 0.85, 0.6]
          },
        ]
      });
      expect(_ids(s), {70, 73});
    });

    test('jetlink vehicle match also bypasses spatial caps', () {
      final s = _state(vEgo: 22.0);
      s.liveTracks = [_pt(80, 95.0, 6.4, -22.0)];
      expect(_ids(s), isEmpty);
      s.applyYoloObjects({
        'objs': [
          {'id': 80, 'cls': 'semi', 'conf': 0.7, 'box': [0.4, 0.3, 0.5, 0.5]}
        ]
      });
      expect(_ids(s), {80});
    });

    test('low ego speed keeps adjacent-lane cars stopped at a light', () {
      final s = _state(vEgo: 2.0);
      s.liveTracks = [
        _pt(90, 10.0, 3.6, -2.0),
        _pt(91, 14.0, -3.6, -1.9),
      ];
      expect(_ids(s), {90, 91});
      s.vEgo = 3.0; // boundary: stationary check only when vEgo > 3.0
      s.liveTracks = [_pt(90, 10.0, 3.6, -3.0)];
      expect(_ids(s), {90});
    });

    test('radarTracks points path is filtered the same way', () {
      final s = _state(vEgo: 25.0);
      s.applyRadarTracks({
        'points': [
          _pt(100, 20.0, 4.5, -25.0),
          _pt(101, 20.0, -3.6, 2.0),
        ]
      });
      expect(_ids(s), {101});
    });

    test('demo traffic fallback is not affected by the filter', () {
      final s = _state(vEgo: 30.0);
      s.trafficVehicles = [
        {'trackId': 201, 'type': 'sedan', 'dRel': 14.0, 'xOffset': -3.75, 'vRel': 3.2},
        // Stationary-looking demo vehicle still renders (demo is authored).
        {'trackId': 202, 'type': 'pickup', 'dRel': 27.0, 'xOffset': 3.85, 'vRel': -30.0},
      ];
      expect(_ids(s), containsAll([201, 202]));
    });
  });

  group('stationary roadside clutter filter (interpolator)', () {
    test('filtered clutter never appears and never fades out as a ghost', () {
      final s = _state(vEgo: 25.0);
      s.liveTracks = [
        _pt(1, 20.0, 4.5, 2.0), // moving adjacent car
        _pt(2, 30.0, -4.5, -25.0), // clutter from the start
      ];
      final interp = VectorSceneInterpolator();
      var snap = interp.step(s, 0);
      expect(snap.tracks.map((t) => t.id).toSet(), {1});

      // Track 1 stops relative to the ground (becomes clutter-like).
      s.liveTracks = [
        _pt(1, 20.0, 4.5, -25.0),
        _pt(2, 30.0, -4.5, -25.0),
      ];
      snap = interp.step(s, 1 / 60);
      expect(snap.tracks.any((t) => t.id == 1), isFalse);
      expect(snap.tracks, isEmpty);
    });

    test('a track that simply disappears still fades out smoothly', () {
      final s = _state(vEgo: 25.0);
      s.liveTracks = [_pt(5, 20.0, 3.6, 1.0)];
      final interp = VectorSceneInterpolator();
      interp.step(s, 0);
      s.liveTracks = [_pt(6, 50.0, 0.0, 0.0)];
      final snap = interp.step(s, 1 / 60);
      final fading = snap.tracks.firstWhere((t) => t.id == 5);
      expect(fading.alpha, lessThan(1.0));
      expect(fading.alpha, greaterThan(0.0));
    });
  });
}
