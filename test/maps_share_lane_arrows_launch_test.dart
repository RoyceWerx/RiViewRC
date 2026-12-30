import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_overlay.dart';
import 'package:opview/selfdrive/ui/onroad/intent_pill.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/nav_destination_bar.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/nav_destination.dart';
import 'package:opview/services/tough_spots.dart';

void main() {
  group('Google Maps Share Target & setNavDestination contract', () {
    test('parses maps.google.com ?q=lat,lon(Name) and emits exact JSON schema', () async {
      final dest = await parseGoogleMapsInput(
        'https://maps.google.com/?q=39.8283,-86.1581(Monument+Circle)',
      );
      expect(dest, isNotNull);
      expect(dest!.lat, closeTo(39.8283, 1e-4));
      expect(dest.lon, closeTo(-86.1581, 1e-4));
      expect(dest.name, 'Monument Circle');

      final json = dest.toSetNavDestinationJson();
      expect(json['type'], 'setNavDestination');
      expect(json['lat'], closeTo(39.8283, 1e-4));
      expect(json['lon'], closeTo(-86.1581, 1e-4));
      expect(json['name'], 'Monument Circle');
      expect(json.containsKey('address'), isTrue);
      expect(json['waypoints'], isA<List>());
      expect((json['waypoints'] as List), isEmpty);
    });

    test('parses multi-stop /maps/dir URL with intermediate waypoints', () async {
      final dest = await parseGoogleMapsInput(
        'https://www.google.com/maps/dir/39.7684,-86.1581/39.8100,-86.1400/39.9784,-86.1180/@39.85,-86.13,12z',
      );
      expect(dest, isNotNull);
      expect(dest!.lat, closeTo(39.9784, 1e-4));
      expect(dest.lon, closeTo(-86.1180, 1e-4));
      expect(dest.waypoints.length, 1);
      expect(dest.waypoints.first.lat, closeTo(39.81, 1e-4));
      expect(dest.waypoints.first.lon, closeTo(-86.14, 1e-4));

      final encoded = jsonDecode(dest.toSetNavDestinationString()) as Map<String, dynamic>;
      expect(encoded['type'], 'setNavDestination');
      expect((encoded['waypoints'] as List).length, 1);
    });

    test('parses geo: URI and resolves maps.app.goo.gl short link via hook', () async {
      final geo = await parseGoogleMapsInput('geo:39.8283,-86.1581?q=Indy+Home');
      expect(geo, isNotNull);
      expect(geo!.lat, closeTo(39.8283, 1e-4));
      expect(geo.lon, closeTo(-86.1581, 1e-4));
      expect(geo.name, 'Indy Home');

      final short = await parseGoogleMapsInput(
        'Check this out https://maps.app.goo.gl/abc123',
        resolveRedirect: (uri) async =>
            'https://www.google.com/maps/place/Carmel+Roundabout/@39.9784,-86.1180,16z',
      );
      expect(short, isNotNull);
      expect(short!.name, 'Carmel Roundabout');
      expect(short.lat, closeTo(39.9784, 1e-4));
      expect(short.lon, closeTo(-86.1180, 1e-4));
    });
  });

  group('r1s_tough_spots.json parser & Haversine route matcher', () {
    test('handles empty or malformed JSON gracefully', () {
      expect(ToughSpotStore.parseJson(''), isEmpty);
      expect(ToughSpotStore.parseJson('[]'), isEmpty);
      expect(ToughSpotStore.parseJson('{not a list}'), isEmpty);
    });

    test('matches tough spots near destination or along route corridor', () {
      final spots = ToughSpotStore.parseJson(jsonEncode([
        {
          'lat': 39.9784,
          'lon': -86.1180,
          'radius_m': 200.0,
          'severity': 'high',
          'label': 'US-31 Roundabout Apex',
          'overrides': 4,
          'rack_lag_events': 3,
        },
        {
          'lat': 34.0522,
          'lon': -118.2437,
          'radius_m': 150.0,
          'severity': 'low',
          'label': 'Far Away Spot',
          'overrides': 1,
          'rack_lag_events': 0,
        },
      ]));
      expect(spots.length, 2);

      const dest = NavDestination(
        lat: 39.9788,
        lon: -86.1182,
        name: 'Carmel Loop',
      );
      final hits = findToughSpotsForRoute(spots, destination: dest);
      expect(hits.length, 1);
      expect(hits.first.label, 'US-31 Roundabout Apex');
      expect(hits.first.overrides, 4);
      expect(hits.first.rackLagEvents, 3);
    });
  });

  group('Perspective-flat On-Asphalt Turn-Lane AR Arrows (<= 400 m)', () {
    test('activates within 400 m with explicit navInstruction.lanes and hides > 400 m', () {
      final state = UIState();
      state.applyNavInstruction({
        'maneuverDistance': 450.0,
        'maneuverModifier': 'right',
        'lanes': [
          {'directions': ['straight'], 'active': false},
          {'directions': ['right'], 'active': true},
        ],
      });
      expect(computeTurnLaneArrowSpec(state), isNull);

      state.navGuided.maneuverDistance = 240.0;
      final spec = computeTurnLaneArrowSpec(state);
      expect(spec, isNotNull);
      expect(spec!.lanes.length, 2);
      expect(spec.lanes[1].active, isTrue);
      expect(spec.activeColor, const Color(0xFF22D3EE));
      expect(spec.activeAlpha(nightStealth: true), lessThanOrEqualTo(0.45));
    });

    test('synthesizes 3-lane fallback when lanes array is empty & warms on Chronos', () {
      final state = UIState();
      state.navGuided
        ..enabled = true
        ..maneuverDirection = NavManeuverDirection.left
        ..maneuverDistance = 180.0;
      state.jetlink
        ..present = true
        ..fallbackActive = true
        ..bigActive = false;

      final spec = computeTurnLaneArrowSpec(state);
      expect(spec, isNotNull);
      expect(spec!.lanes.length, 3);
      expect(spec.lanes.first.active, isTrue);
      expect(spec.lanes.first.primaryDirection, NavLaneArrow.left);
      expect(spec.activeColor, const Color(0xFFF59E0B));
    });
  });

  group('Armed Launch in Drive at 0 mph (Level 2 safety)', () {
    test('shows readyClear in Drive at 0 mph with route, suppressed in Park or moving', () {
      final state = UIState()
        ..gearShifter = 'drive'
        ..vEgo = 0.0
        ..activeDestination = const NavDestination(
          lat: 39.9784,
          lon: -86.1180,
          name: 'US-31 Loop',
        );

      final clear = computeArmedLaunchSpec(state);
      expect(clear, isNotNull);
      expect(clear!.status, ArmedLaunchStatus.readyClear);
      final pill = resolveIntentPill(state);
      expect(pill.tier, IntentPillTier.armedLaunchReady);
      expect(pill.label, 'Clear to go? Engage / Tap Resume');

      // Moving suppresses Armed Launch
      state.vEgo = 1.2;
      expect(computeArmedLaunchSpec(state), isNull);

      // Park suppresses Armed Launch
      state.vEgo = 0.0;
      state.gearShifter = 'park';
      expect(computeArmedLaunchSpec(state), isNull);
    });

    test('immediately shifts to amber hold on pedestrian YOLO or radar lead < 12 m', () {
      final state = UIState()
        ..gearShifter = 'drive'
        ..vEgo = 0.0
        ..activeDestination = const NavDestination(
          lat: 39.9784,
          lon: -86.1180,
          name: 'US-31 Loop',
        );

      // Pedestrian ahead in forward corridor
      state.applyYoloObjects({
        'status': 'ok',
        'objs': [
          {'id': 1, 'cls': 6, 'conf': 0.85, 'box': [0.45, 0.45, 0.55, 0.72]},
        ],
      });
      final pedSpec = computeArmedLaunchSpec(state);
      expect(pedSpec, isNotNull);
      expect(pedSpec!.status, ArmedLaunchStatus.holdPedestrian);
      expect(pedSpec.color, const Color(0xFFF59E0B));
      expect(resolveIntentPill(state).label, 'Hold: Pedestrian Ahead');

      // Clear YOLO, add leadOne within 12 m
      state.yoloObjects = const [];
      state.leadOne = {'status': true, 'dRel': 6.5, 'yRel': 0.2, 'vRel': 0.0};
      final carSpec = computeArmedLaunchSpec(state);
      expect(carSpec, isNotNull);
      expect(carSpec!.status, ArmedLaunchStatus.holdVehicle);
      expect(resolveIntentPill(state).label, 'Hold: Clear Ahead');
    });
  });

  group('Park Route Preview Card & Park-Only Destination Search auto-dismiss', () {
    testWidgets('shows Park Route Card with Tough Spot badge and auto-dismisses at vEgo > 0.5 m/s',
        (tester) async {
      final state = UIState()
        ..isConnected = true
        ..gearShifter = 'park'
        ..vEgo = 0.0
        ..activeDestination = const NavDestination(
          lat: 39.9784,
          lon: -86.1180,
          name: 'US-31 Roundabout Loop',
          etaMinutes: 14,
          firstManeuver: 'Right onto US-31 N',
        );
      final ux = HudUxController(persistPreferences: false);
      const spots = [
        ToughSpot(
          lat: 39.9784,
          lon: -86.1180,
          radiusM: 250.0,
          severity: 'high',
          label: 'US-31 Roundabout Apex',
          overrides: 4,
          rackLagEvents: 3,
        ),
      ];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1280,
            height: 720,
            child: HudUxOverlay(
              uiState: state,
              uxController: ux,
              source: 'demo',
              toughSpots: spots,
            ),
          ),
        ),
      ));

      expect(find.byKey(const Key('park-route-card')), findsOneWidget);
      expect(find.text('Route Ready · Shift to Drive to Engage'), findsOneWidget);
      expect(find.textContaining('US-31 Roundabout Apex'), findsOneWidget);

      // Open Park-only Destination Search Bar
      await tester.tap(find.byKey(const Key('toggle-nav-destination')));
      await tester.pump();
      expect(find.byKey(const Key('nav-destination-bar')), findsOneWidget);

      // Hard Level 2 safety rule: vEgo > 0.5 m/s immediately dismisses BOTH!
      state.vEgo = 0.8;
      state.notifyListeners();
      await tester.pump();
      expect(find.byKey(const Key('nav-destination-bar')), findsNothing);
      expect(find.byKey(const Key('park-route-card')), findsNothing);

      ux.dispose();
      state.dispose();
    });

    testWidgets('NavDestinationBar parses pasted coordinates and calls onSubmitDestination',
        (tester) async {
      final state = UIState()
        ..gearShifter = 'park'
        ..vEgo = 0.0;
      NavDestination? submitted;
      var closed = false;

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: NavDestinationBar(
              uiState: state,
              onSubmitDestination: (d) async => submitted = d,
              onClose: () => closed = true,
            ),
          ),
        ),
      ));

      await tester.enterText(
        find.byKey(const Key('nav-destination-input')),
        'https://maps.google.com/?q=39.8283,-86.1581(Test+Pin)',
      );
      await tester.tap(find.byKey(const Key('nav-destination-send')));
      await tester.pumpAndSettle();

      expect(submitted, isNotNull);
      expect(submitted!.name, 'Test Pin');
      expect(submitted!.lat, closeTo(39.8283, 1e-4));
      expect(closed, isTrue);
      state.dispose();
    });
  });
}
