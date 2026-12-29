import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

String _msg(String type, Map<String, dynamic> data) =>
    jsonEncode({'type': type, 'data': data});

void main() {
  late UIState state;
  late CerealAdapter adapter;

  setUp(() {
    state = UIState();
    adapter = CerealAdapter();
  });

  tearDown(() {
    state.dispose();
    adapter.reset();
  });

  group('navGuided parsing via longitudinalPlanSP', () {
    test('full payload populates all fields', () {
      adapter.apply(state, _msg('longitudinalPlanSP', {
        'navGuided': {
          'enabled': true,
          'active': true,
          'targetSpeed': 6.7,
          'vTarget': 5.0,
          'maneuverKind': 1,
          'maneuverDirection': 1,
          'maneuverDistance': 85.5,
          'awaitingConfirm': false,
          'preActionS': 0.0,
          'turnAngleDeg': 92.0,
          'geometryValid': true,
          'aboutToFire': false,
        },
      }));

      final ng = state.navGuided;
      expect(ng.enabled, true);
      expect(ng.active, true);
      expect(ng.targetSpeedMs, closeTo(6.7, 0.001)); // targetSpeed wins over vTarget
      expect(ng.maneuverKind, NavManeuverKind.turn);
      expect(ng.maneuverDirection, NavManeuverDirection.right);
      expect(ng.maneuverDistance, closeTo(85.5, 0.001));
      expect(ng.awaitingConfirm, false);
      expect(ng.preActionS, 0.0);
      expect(ng.turnAngleDeg, closeTo(92.0, 0.001));
      expect(ng.geometryValid, true);
      expect(ng.showPathHighlight, true);
    });

    test('partial payload defaults missing keys cleanly', () {
      adapter.apply(state, _msg('longitudinalPlanSP', {
        'navGuided': {
          'enabled': true,
          'active': true,
          'vTarget': 8.0,
          // no targetSpeed, no maneuverKind, no direction, etc.
        },
      }));

      final ng = state.navGuided;
      expect(ng.enabled, true);
      expect(ng.active, true);
      expect(ng.targetSpeedMs, closeTo(8.0, 0.001));
      expect(ng.maneuverKind, NavManeuverKind.none);
      expect(ng.maneuverDirection, NavManeuverDirection.none);
      expect(ng.awaitingConfirm, false);
      expect(ng.preActionS, 0.0);
      expect(ng.geometryValid, false);
    });

    test('absent navGuided leaves stock defaults (backward compatible)', () {
      adapter.apply(state, _msg('longitudinalPlanSP', {
        'speedLimit': {'assist': {'state': 'inactive'}},
      }));

      expect(state.navGuided.enabled, false);
      expect(state.navGuided.active, false);
      expect(state.navGuided.showPathHighlight, false);
      expect(navGuidedHudMode(state.navGuided), NavGuidedHudMode.none);
    });

    test('standalone navGuided type is accepted', () {
      adapter.apply(state, _msg('navGuided', {
        'enabled': true,
        'awaitingConfirm': true,
        'maneuverKind': 'exit',
        'maneuverDirection': 'left',
        'maneuverDistance': 40,
      }));

      expect(state.navGuided.enabled, true);
      expect(state.navGuided.awaitingConfirm, true);
      expect(state.navGuided.maneuverKind, NavManeuverKind.exit);
      expect(state.navGuided.maneuverDirection, NavManeuverDirection.left);
    });

    test('string and int maneuver encodings both parse', () {
      applyNavGuidedMap(state.navGuided, {
        'enabled': true,
        'maneuverKind': 'roundabout',
        'maneuverDirection': -1,
      });
      expect(state.navGuided.maneuverKind, NavManeuverKind.roundabout);
      expect(state.navGuided.maneuverDirection, NavManeuverDirection.left);

      applyNavGuidedMap(state.navGuided, {
        'enabled': true,
        'maneuverKind': 2,
        'maneuverDirection': 'right',
      });
      expect(state.navGuided.maneuverKind, NavManeuverKind.exit);
      expect(state.navGuided.maneuverDirection, NavManeuverDirection.right);
    });

    test('concatenated JSON with modelV2 still works', () {
      final chunk = '${_msg('longitudinalPlanSP', {
        'navGuided': {'enabled': true, 'active': true, 'targetSpeed': 5.0},
      })}${_msg('modelV2', {
        'position': {'x': [1.0], 'y': [0.0], 'z': [0.0]},
      })}';
      final updated = adapter.apply(state, chunk);
      expect(updated, true);
      expect(state.navGuided.active, true);
      expect(state.pathX, [1.0]);
      expect(state.version, 1);
    });
  });

  group('jetlink parsing', () {
    test('full payload — big model active', () {
      adapter.apply(state, _msg('jetlink', {
        'bigActive': true,
        'modelName': 'Springbock',
        'fallbackActive': false,
        'frameTimeMs': 21.4,
        'drops': 0,
        'transport': 'usb',
      }));

      final jl = state.jetlink;
      expect(jl.present, true);
      expect(jl.bigActive, true);
      expect(jl.modelName, 'Springbock');
      expect(jl.fallbackActive, false);
      expect(jl.frameTimeMs, closeTo(21.4, 0.001));
      expect(jl.drops, 0);
      expect(jl.transport, 'usb');
      expect(
        formatJetlinkStatusPill(jl),
        'Springbock · USB 3 · 21 ms',
      );
    });

    test('partial payload defaults cleanly', () {
      adapter.apply(state, _msg('jetlink', {
        'fallbackActive': true,
        'modelName': 'Chronos',
      }));

      expect(state.jetlink.present, true);
      expect(state.jetlink.bigActive, false);
      expect(state.jetlink.fallbackActive, true);
      expect(state.jetlink.frameTimeMs, 0.0);
      expect(state.jetlink.drops, 0);
      expect(state.jetlink.transport, '');
      expect(formatJetlinkStatusPill(state.jetlink), 'Chronos fallback');
    });

    test('absent jetlink keeps pill hidden (backward compatible)', () {
      adapter.apply(state, _msg('carState', {'vEgo': 10.0}));
      expect(state.jetlink.present, false);
      expect(formatJetlinkStatusPill(state.jetlink), isNull);
    });
  });

  group('stock stream without optional objects', () {
    test('carState + modelV2 identical defaults', () {
      adapter.apply(state, _msg('carState', {'vEgo': 12.0}));
      adapter.apply(state, _msg('modelV2', {
        'position': {'x': [0.0, 3.0], 'y': [0.0, 0.1], 'z': [0.0, 0.0]},
      }));

      expect(state.vEgo, 12.0);
      expect(state.navGuided.enabled, false);
      expect(state.navGuided.active, false);
      expect(state.jetlink.present, false);
      expect(state.navGuided.showPathHighlight, false);
      expect(formatJetlinkStatusPill(state.jetlink), isNull);
      expect(navGuidedHudMode(state.navGuided), NavGuidedHudMode.none);
    });
  });
}
