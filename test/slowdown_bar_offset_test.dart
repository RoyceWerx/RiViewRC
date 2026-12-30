import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

UIState _navSlowdownState(double maneuverDistance) {
  final s = UIState()
    ..isConnected = true
    ..started = true
    ..enabled = true
    ..longActive = true
    ..status = UIStatus.engaged
    ..isMetric = false
    ..vEgo = 18.0
    ..vEgoCluster = 18.0;
  s.navGuided
    ..enabled = true
    ..active = true
    ..maneuverKind = NavManeuverKind.roundabout
    ..maneuverDistance = maneuverDistance
    ..targetSpeedMs = 5.36;
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Asphalt slowdown bar -32 m turn-in reference shift', () {
    test('anchor helper shifts by 32 m and clamps at the 5 m near threshold',
        () {
      expect(kSlowdownTurnInLeadM, 32.0);
      expect(asphaltSlowdownNavAnchorM(120.0), closeTo(88.0, 1e-9));
      expect(asphaltSlowdownNavAnchorM(50.0), closeTo(18.0, 1e-9));
      expect(asphaltSlowdownNavAnchorM(37.0), closeTo(5.0, 1e-9));
      expect(asphaltSlowdownNavAnchorM(32.0), closeTo(5.0, 1e-9));
      expect(asphaltSlowdownNavAnchorM(15.0), closeTo(5.0, 1e-9));
      expect(asphaltSlowdownNavAnchorM(0.0), closeTo(5.0, 1e-9));
      // Far clamp preserved from the previous 95 m cap.
      expect(asphaltSlowdownNavAnchorM(200.0), closeTo(95.0, 1e-9));
      // Continuous and monotonic: no snap across the 32 m boundary.
      var prev = asphaltSlowdownNavAnchorM(0.0);
      for (var md = 0.0; md <= 130.0; md += 0.25) {
        final a = asphaltSlowdownNavAnchorM(md);
        expect(a, greaterThanOrEqualTo(kSlowdownBarNearM));
        expect(a, greaterThanOrEqualTo(prev - 1e-9));
        expect(a - prev, lessThanOrEqualTo(0.25 + 1e-9));
        prev = a;
      }
    });

    test(
        'nav slowdown bar spec uses shifted anchor; raw maneuverDistance unchanged',
        () {
      final expected = <double, double>{
        120.0: 88.0,
        50.0: 18.0,
        32.0: 5.0,
        15.0: 5.0,
      };
      expected.forEach((md, anchor) {
        final s = _navSlowdownState(md);
        final spec = computeSlowdownBarSpec(s);
        expect(spec, isNotNull, reason: 'md=$md');
        expect(spec!.distanceM, closeTo(anchor, 1e-9), reason: 'md=$md');
        expect(s.navGuided.maneuverDistance, md);
        expect(spec.labelText(isMetric: false), '12 mph');
      });

      // maneuverDistance == 0: maneuver reference reached -> no nav bar.
      final zero = _navSlowdownState(0.0);
      expect(computeSlowdownBarSpec(zero), isNull);

      // Beyond the 120 m activation window the bar stays hidden.
      final far = _navSlowdownState(121.0);
      expect(computeSlowdownBarSpec(far), isNull);
    });

    test('lead-braking bar keeps its own camera-relative anchor (not shifted)',
        () {
      final s = _navSlowdownState(0.0)..vEgo = 18.0;
      s.navGuided.active = false;
      s.leadOne = {'present': true, 'dRel': 20.0, 'vRel': -8.0};
      final spec = computeSlowdownBarSpec(s);
      expect(spec, isNotNull);
      // dRel 20 + radar->camera 1.52 - 2.5 bumper offset = 19.02 m.
      expect(spec!.distanceM, closeTo(19.02, 0.01));
    });
  });
}
