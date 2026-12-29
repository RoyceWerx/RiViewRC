import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';

void main() {
  group('slowdown cue formatting', () {
    test('imperial mph — turn', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        maneuverKind: NavManeuverKind.turn,
        targetSpeedMs: 6.7056, // ~15 mph
      );
      expect(
        formatNavGuidedSlowdownCue(ng, isMetric: false),
        'Slowing for turn · 15 mph',
      );
    });

    test('imperial mph — exit', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        maneuverKind: NavManeuverKind.exit,
        targetSpeedMs: 17.8816, // ~40 mph
      );
      expect(
        formatNavGuidedSlowdownCue(ng, isMetric: false),
        'Slowing for exit · 40 mph',
      );
    });

    test('metric km/h — roundabout', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        maneuverKind: NavManeuverKind.roundabout,
        targetSpeedMs: 8.333, // ~30 km/h
      );
      expect(
        formatNavGuidedSlowdownCue(ng, isMetric: true),
        'Slowing for roundabout · 30 km/h',
      );
    });

    test('no target speed omits speed segment', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        maneuverKind: NavManeuverKind.turn,
        targetSpeedMs: 0.0,
      );
      expect(
        formatNavGuidedSlowdownCue(ng, isMetric: false),
        'Slowing for turn',
      );
    });
  });

  group('blinker-confirm cue formatting', () {
    test('left turn with distance (metric)', () {
      final ng = NavGuidedState(
        enabled: true,
        awaitingConfirm: true,
        maneuverKind: NavManeuverKind.turn,
        maneuverDirection: NavManeuverDirection.left,
        maneuverDistance: 120,
      );
      expect(
        formatNavGuidedBlinkerConfirmCue(ng, isMetric: true),
        'Signal ← to take turn · 120 m',
      );
    });

    test('right exit with distance (imperial)', () {
      final ng = NavGuidedState(
        enabled: true,
        awaitingConfirm: true,
        maneuverKind: NavManeuverKind.exit,
        maneuverDirection: NavManeuverDirection.right,
        maneuverDistance: 60, // ~197 ft → rounds to 200 ft
      );
      expect(
        formatNavGuidedBlinkerConfirmCue(ng, isMetric: false),
        'Signal → to take exit · 200 ft',
      );
    });

    test('no direction still prompts to signal', () {
      final ng = NavGuidedState(
        enabled: true,
        awaitingConfirm: true,
        maneuverKind: NavManeuverKind.turn,
        maneuverDirection: NavManeuverDirection.none,
        maneuverDistance: -1,
      );
      expect(
        formatNavGuidedBlinkerConfirmCue(ng, isMetric: true),
        'Signal to take turn',
      );
    });
  });

  group('Auto pre-action countdown formatting', () {
    test('turn right countdown', () {
      final ng = NavGuidedState(
        enabled: true,
        maneuverKind: NavManeuverKind.turn,
        maneuverDirection: NavManeuverDirection.right,
        preActionS: 1.7,
      );
      expect(formatNavGuidedPreActionCue(ng), '→ Turn right in 1.7s');
    });

    test('exit right countdown', () {
      final ng = NavGuidedState(
        enabled: true,
        maneuverKind: NavManeuverKind.exit,
        maneuverDirection: NavManeuverDirection.right,
        preActionS: 1.7,
      );
      expect(formatNavGuidedPreActionCue(ng), '→ Exit right in 1.7s');
    });

    test('left turn countdown', () {
      final ng = NavGuidedState(
        enabled: true,
        maneuverKind: NavManeuverKind.turn,
        maneuverDirection: NavManeuverDirection.left,
        preActionS: 0.9,
      );
      expect(formatNavGuidedPreActionCue(ng), '← Turn left in 0.9s');
    });

    test('ready fallback when countdown finished', () {
      final ng = NavGuidedState(
        enabled: true,
        aboutToFire: true,
        maneuverKind: NavManeuverKind.exit,
        maneuverDirection: NavManeuverDirection.left,
        preActionS: 0.0,
      );
      expect(formatNavGuidedPreActionCue(ng), 'Auto Exit left');
    });
  });

  group('HUD mode priority', () {
    test('blinkerConfirm beats slowdown and preAction', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        awaitingConfirm: true,
        preActionS: 1.5,
      );
      expect(navGuidedHudMode(ng), NavGuidedHudMode.blinkerConfirm);
    });

    test('preAction beats slowdown', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        preActionS: 1.2,
      );
      expect(navGuidedHudMode(ng), NavGuidedHudMode.preAction);
    });

    test('aboutToFire selects preAction without preActionS', () {
      final ng = NavGuidedState(
        enabled: true,
        active: true,
        aboutToFire: true,
      );
      expect(navGuidedHudMode(ng), NavGuidedHudMode.preAction);
    });

    test('active alone is slowdown', () {
      final ng = NavGuidedState(enabled: true, active: true);
      expect(navGuidedHudMode(ng), NavGuidedHudMode.slowdown);
    });

    test('disabled yields none even if active flags set', () {
      final ng = NavGuidedState(enabled: false, active: true, awaitingConfirm: true);
      expect(navGuidedHudMode(ng), NavGuidedHudMode.none);
    });
  });

  group('jetlink pill states', () {
    test('big active — Springbock · USB 3 · frame time', () {
      final jl = JetlinkState(
        present: true,
        bigActive: true,
        modelName: 'Springbock',
        transport: 'usb',
        frameTimeMs: 21.0,
      );
      expect(formatJetlinkStatusPill(jl), 'Springbock · USB 3 · 21 ms');
    });

    test('fallback active — Chronos fallback amber text', () {
      final jl = JetlinkState(
        present: true,
        bigActive: false,
        fallbackActive: true,
        modelName: 'Chronos',
      );
      expect(formatJetlinkStatusPill(jl), 'Chronos fallback');
    });

    test('absent — pill hidden', () {
      expect(formatJetlinkStatusPill(JetlinkState()), isNull);
    });

    test('present empty payload still shows Jetlink', () {
      final jl = JetlinkState(present: true);
      expect(formatJetlinkStatusPill(jl), 'Jetlink');
    });
  });

  group('path highlight gate', () {
    test('armed awaitingConfirm highlights path', () {
      expect(
        NavGuidedState(enabled: true, awaitingConfirm: true).showPathHighlight,
        true,
      );
    });

    test('preAction highlights path', () {
      expect(
        NavGuidedState(enabled: true, preActionS: 1.0).showPathHighlight,
        true,
      );
    });

    test('active highlights path', () {
      expect(
        NavGuidedState(enabled: true, active: true).showPathHighlight,
        true,
      );
    });

    test('idle does not highlight', () {
      expect(NavGuidedState(enabled: true).showPathHighlight, false);
      expect(NavGuidedState().showPathHighlight, false);
    });
  });
}
