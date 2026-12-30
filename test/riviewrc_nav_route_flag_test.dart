// Tests for PR #9/#10 navGuided route status, exit lane-prep carpet,
// Curb Margin overlay, and the 5090_manifest.json Flag Moment export.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/demo_mode.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/vector_view_painter.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

void _fillDemoGeometry(UIState s) {
  const n = 33;
  s.pathX = List.generate(n, (i) => i * 3.0);
  s.pathY = List.generate(n, (_) => 0.0);
  s.pathZ = List.generate(n, (_) => 0.0);
  const laneOffsets = [-5.4, -1.8, 1.8, 5.4];
  s.laneLineX = List.generate(4, (_) => List.generate(n, (i) => i * 3.0));
  s.laneLineY = List.generate(
    4,
    (li) => List.generate(n, (_) => laneOffsets[li]),
  );
  s.laneLineProbs = [0.75, 0.98, 0.98, 0.7];
  s.roadEdgeX = List.generate(2, (_) => List.generate(n, (i) => i * 3.0));
  s.roadEdgeY = List.generate(2, (ei) => List.generate(n, (_) => ei == 0 ? -7.4 : 7.6));
}

void _paintOnce(FsdVectorViewPainter painter, Size size) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  painter.paint(canvas, size);
  recorder.endRecording().dispose();
}

Future<Directory> _tmp(String prefix) async {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

Future<void> _loadRoboto() async {
  final loader = FontLoader('Roboto');
  final data = File('assets/fonts/Roboto.ttf').readAsBytesSync();
  loader.addFont(Future.value(ByteData.sublistView(data)));
  await loader.load();
}

void main() {
  setUpAll(_loadRoboto);
  group('navGuided routeSource / blockReason / lanePrepActive parsing', () {
    test('parses PR #9 routeSource values', () {
      final ng = NavGuidedState();
      applyNavGuidedMap(ng, {'enabled': true, 'routeSource': 'rivian_google_maps'});
      expect(ng.routeSourceKind, NavRouteSource.rivianMaps);
      expect(routeSourceLabel(ng.routeSourceKind), 'Rivian Maps');

      applyNavGuidedMap(ng, {'enabled': true, 'routeSource': 'mapbox_fallback'});
      expect(ng.routeSourceKind, NavRouteSource.mapbox);
      expect(routeSourceLabel(ng.routeSourceKind), 'Mapbox');

      applyNavGuidedMap(ng, {'enabled': true, 'routeSource': ''});
      expect(ng.routeSourceKind, NavRouteSource.unknown);
      expect(ng.hasRouteStatus, false);
    });

    test('parses PR #10 blockReason + lanePrepActive (camel and snake case)', () {
      final ng = NavGuidedState();
      applyNavGuidedMap(ng, {
        'enabled': true,
        'blockReason': 'blindspot',
        'lanePrepActive': true,
        'maneuverKind': 2,
        'maneuverDirection': 1,
      });
      expect(ng.blockReasonKey, 'blindspot');
      expect(ng.isBlocked, true);
      expect(ng.lanePrepActive, true);
      expect(ng.showLanePrepCarpet, true);
      expect(formatNavBlockReasonTag(ng), 'Waiting · Blind Spot');

      applyNavGuidedMap(ng, {
        'route_source': 'mapbox_fallback',
        'block_reason': 'road_edge',
        'lane_prep_active': 1,
      });
      expect(ng.routeSourceKind, NavRouteSource.mapbox);
      expect(formatNavBlockReasonTag(ng), 'Waiting · Road Edge');
      expect(ng.lanePrepActive, true);
    });

    test('hold-reason tags and none/unknown handling', () {
      final ng = NavGuidedState();
      for (final entry in {
        'speed_high': 'Slow to turn',
        'driver_override': 'Paused · Driver',
        'stale_nav': 'Waiting · Nav Stale',
        'none': '',
        'bogus': '',
      }.entries) {
        applyNavGuidedMap(ng, {'blockReason': entry.key});
        expect(formatNavBlockReasonTag(ng), entry.value, reason: entry.key);
      }
      applyNavGuidedMap(ng, {'blockReason': 'none'});
      expect(ng.isBlocked, false);
    });

    test('lane prep tag names the side; clear resets new fields', () {
      final ng = NavGuidedState()
        ..lanePrepActive = true
        ..maneuverDirection = NavManeuverDirection.right;
      expect(formatLanePrepTag(ng), 'Prep right lane');
      ng.maneuverDirection = NavManeuverDirection.left;
      expect(formatLanePrepTag(ng), 'Prep left lane');
      ng
        ..routeSource = 'rivian_google_maps'
        ..blockReason = 'blindspot';
      final c = ng.copy();
      expect(c.routeSource, 'rivian_google_maps');
      expect(c.blockReason, 'blindspot');
      expect(c.lanePrepActive, true);
      ng.clear();
      expect(ng.routeSource, '');
      expect(ng.blockReason, '');
      expect(ng.lanePrepActive, false);
    });

    test('longitudinalPlanSP nested navGuided carries routeSource', () {
      final s = UIState();
      s.applyLongitudinalPlanSP({
        'navGuided': {
          'enabled': true,
          'routeSource': 'rivian_google_maps',
          'blockReason': 'blindspot',
          'lanePrepActive': true,
        },
      });
      expect(s.navGuided.routeSourceKind, NavRouteSource.rivianMaps);
      expect(s.navGuided.blockReasonKey, 'blindspot');
      expect(s.navGuided.lanePrepActive, true);
    });

    test('jetlink active model tag captured when present', () {
      final jl = JetlinkState();
      expect(jl.activeModelLabel, '');
      applyJetlinkMap(jl, {'bigActive': true, 'modelName': 'Springbock'});
      expect(jl.activeModelLabel, 'Springbock');
      applyJetlinkMap(jl, {
        'bigActive': true,
        'modelName': 'Springbock',
        'activeModel': 'Springbock-v3',
      });
      expect(jl.activeModelLabel, 'Springbock-v3');
      applyJetlinkMap(jl, {'fallbackActive': true, 'bigActive': false});
      expect(jl.activeModelLabel, 'Chronos');
    });
  });

  group('HUD route status pill', () {
    testWidgets('demo shows Rivian Maps, Mapbox fallback, and hold tags',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final dir = await _tmp('riviewrc_route_');

      await tester.pumpWidget(MaterialApp(home: DemoModeScreen(storageDir: dir)));
      await tester.pump();

      // Default demo route source: Rivian Maps (teal dot + label).
      expect(find.byKey(const Key('route-source-rivian-maps')), findsOneWidget);
      expect(find.text('Rivian Maps'), findsNothing);

      await tester.tap(find.byKey(const Key('demo-route-source')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byKey(const Key('route-source-mapbox')), findsOneWidget);
      expect(find.text('Mapbox'), findsNothing);
      expect(find.byKey(const Key('route-source-rivian-maps')), findsNothing);

      await tester.tap(find.byKey(const Key('demo-route-source')));
      await tester.pump();
      expect(find.byKey(const Key('blinker-confirm-pill')), findsNothing);

      await tester.tap(find.byKey(const Key('demo-block-reason')));
      await tester.pump();
      expect(find.descendant(of: find.byKey(const Key('blinker-confirm-pill')), matching: find.text('Hold: Road Edge')), findsOneWidget);
      await tester.tap(find.byKey(const Key('demo-block-reason')));
      await tester.pump();
      expect(find.descendant(of: find.byKey(const Key('blinker-confirm-pill')), matching: find.textContaining('Slow ')), findsOneWidget);

      // Status rides inside the blinker-confirm pill.
      await tester.tap(find.byKey(const Key('demo-block-reason')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('demo-block-reason')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('demo-route-source')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.tap(find.byKey(const Key('scenario-blinkerConfirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      expect(find.byKey(const Key('blinker-confirm-pill')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('blinker-confirm-pill')),
          matching: find.byKey(const Key('route-source-rivian-maps')),
        ),
        findsOneWidget,
      );

      // ...and inside the slowdown pill.
      await tester.tap(find.byKey(const Key('scenario-highwayExit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Slowing · 40 mph'), findsOneWidget);
      expect(find.byKey(const Key('route-source-rivian-maps')), findsOneWidget);
    });

    testWidgets('exit lane prep + BSM-blocked exit preview in demo',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final dir = await _tmp('riviewrc_prep_');

      await tester.pumpWidget(MaterialApp(home: DemoModeScreen(storageDir: dir)));
      await tester.pump();
      await tester.tap(find.byKey(const Key('toggle-vector-view')));
      await tester.pump();

      await tester.tap(find.byKey(const Key('demo-exit-lane-prep')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Prep Right Lane'), findsOneWidget);
      expect(find.byKey(const Key('fsd-vector-view')), findsOneWidget);

      await tester.tap(find.byKey(const Key('demo-bsm-blocked-exit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.textContaining('Hold: BSM'), findsOneWidget);
      expect(find.textContaining('Prep Right Lane'), findsNothing);

      await tester.tap(find.byKey(const Key('demo-bsm-blocked-exit')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('demo-exit-lane-prep')));
      await tester.pump();
      expect(find.textContaining('Prep Right Lane'), findsNothing);
    });
  });

  group('3D painter overlays', () {
    test('exit lane-prep carpet paints clear, BSM-blocked, and Night Stealth',
        () {
      const size = Size(1280, 800);
      final s = UIState()..vEgo = 29.0;
      _fillDemoGeometry(s);
      s.navGuided
        ..enabled = true
        ..lanePrepActive = true
        ..maneuverKind = NavManeuverKind.exit
        ..maneuverDirection = NavManeuverDirection.right;

      final clear = FsdVectorViewPainter(state: s, animPhase: 0.3);
      expect(clear.exitPrepSide, 1.0);
      expect(clear.exitPrepBlocked, false);
      _paintOnce(clear, size);

      s.navGuided.blockReason = 'blindspot';
      final blocked = FsdVectorViewPainter(state: s, animPhase: 0.6);
      expect(blocked.exitPrepBlocked, true);
      _paintOnce(blocked, size);
      _paintOnce(
        FsdVectorViewPainter(state: s, animPhase: 0.6, nightStealth: true),
        size,
      );

      s.navGuided
        ..blockReason = ''
        ..maneuverDirection = NavManeuverDirection.left;
      final left = FsdVectorViewPainter(state: s, animPhase: 0.1);
      expect(left.exitPrepSide, -1.0);
      _paintOnce(left, size);
    });

    test('curb margin overlay paints and reports R1S body clearance', () {
      const size = Size(1280, 800);
      final s = UIState()..vEgo = 12.0;
      _fillDemoGeometry(s);
      final p = FsdVectorViewPainter(
        state: s,
        animPhase: 0.2,
        showCurbMargin: true,
      );
      expect(p.curbClearanceAt(0, 10.0), closeTo(7.4 - 1.01, 1e-6));
      expect(p.curbClearanceAt(1, 10.0), closeTo(7.6 - 1.01, 1e-6));
      _paintOnce(p, size);
      _paintOnce(
        FsdVectorViewPainter(
          state: s,
          animPhase: 0.2,
          showCurbMargin: true,
          nightStealth: true,
        ),
        size,
      );
    });

    test('curb margin defaults off and turns off entering Night Stealth', () {
      final ux = HudUxController(persistPreferences: false);
      addTearDown(ux.dispose);
      expect(ux.curbMarginEnabled, false);
      ux.toggleCurbMargin();
      expect(ux.curbMarginEnabled, true);
      ux.setNightStealth(true);
      expect(ux.curbMarginEnabled, false);
    });

    testWidgets('Quick Dock Curb Margin pill toggles the overlay',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final dir = await _tmp('riviewrc_curb_');
      await tester.pumpWidget(MaterialApp(home: DemoModeScreen(storageDir: dir)));
      await tester.pump();
      await tester.tap(find.byKey(const Key('toggle-vector-view')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('toggle-quick-dock')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      final pill = find.byKey(const Key('dock-curb-margin'));
      expect(pill, findsOneWidget);
      expect(find.descendant(of: pill, matching: find.text('Hidden')), findsOneWidget);
      await tester.tap(pill);
      await tester.pump();
      expect(find.descendant(of: pill, matching: find.text('On')), findsOneWidget);
    });
  });

  group('Flag Moment → 5090_manifest.json', () {
    test('quick tags include the LoRA v4 scenario tags', () {
      expect(
        kFlagMomentQuickTags,
        containsAll(['Corner Cut', 'Wide Exit', 'Late Decel', 'Clean Turn']),
      );
    });

    test('flag captures nav context and exports exact manifest schema',
        () async {
      final dir = await _tmp('riviewrc_manifest_');
      final ux = HudUxController(storageDir: dir, persistPreferences: false);
      addTearDown(ux.dispose);
      final s = UIState()
        ..isMetric = false
        ..vEgo = 20.0
        ..vEgoCluster = 20.0
        ..vEgoClusterSeen = true
        ..routeName = '2026-12-29--10-00-00';
      s.jetlink
        ..present = true
        ..bigActive = true
        ..modelName = 'Springbock'
        ..activeModelTag = 'Springbock-v3';
      s.navGuided
        ..enabled = true
        ..active = true
        ..routeSource = 'rivian_google_maps'
        ..blockReason = 'blindspot'
        ..lanePrepActive = true
        ..maneuverKind = NavManeuverKind.exit
        ..maneuverDirection = NavManeuverDirection.right
        ..maneuverDistance = 312.44;

      final t = DateTime.utc(2026, 12, 29, 15, 30, 0);
      final m = await ux.flagCurrentMoment(
        uiState: s,
        source: 'live',
        scenario: '',
        now: t,
      );
      expect(m.routeSource, 'rivian_google_maps');
      expect(m.blockReason, 'blindspot');
      expect(m.lanePrepActive, true);
      expect(m.maneuverType, 'exit');
      expect(m.activeModel, 'Springbock-v3');
      await ux.flaggedMoments.updateTag(m.id, 'Wide Exit');

      // Reload from disk keeps the new fields.
      final reloaded = FlaggedMomentStore(
        storageDir: dir,
        enablePrefsBackup: false,
      );
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.moments.single.routeSource, 'rivian_google_maps');
      expect(reloaded.moments.single.maneuverDistanceM, closeTo(312.4, 1e-9));

      final path = await ux.flaggedMoments.exportLoraManifest(
        now: DateTime.utc(2026, 12, 29, 16, 0, 0),
      );
      expect(path, '${dir.path}/5090_manifest.json');
      final decoded =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      expect(decoded.keys.toList(), ['version', 'exported_at', 'device', 'moments']);
      expect(decoded['version'], 1);
      expect(decoded['exported_at'], '2026-12-29T16:00:00.000Z');
      expect(decoded['device'], 'RiViewRC');
      final entry = (decoded['moments'] as List).single as Map<String, dynamic>;
      expect(entry.keys.toList(), [
        'timestamp_utc',
        'tag',
        'route_source',
        'active_model',
        'maneuver_type',
        'maneuver_distance_m',
        'block_reason',
        'speed_mph',
        'notes',
      ]);
      expect(entry['timestamp_utc'], '2026-12-29T15:30:00.000Z');
      expect(entry['tag'], 'Wide Exit');
      expect(entry['route_source'], 'rivian_google_maps');
      expect(entry['active_model'], 'Springbock-v3');
      expect(entry['maneuver_type'], 'exit');
      expect(entry['maneuver_distance_m'], 312.4);
      expect(entry['block_reason'], 'blindspot');
      expect(entry['speed_mph'], closeTo(44.7, 0.1));
      expect(entry['notes'], contains('route=2026-12-29--10-00-00'));
      expect(entry['notes'], contains('lane_prep=true'));
      expect(entry['notes'], contains('epoch_ms=${t.millisecondsSinceEpoch}'));
    });

    testWidgets('drawer Export button writes 5090_manifest.json', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final dir = await _tmp('riviewrc_export_');
      await tester.pumpWidget(MaterialApp(home: DemoModeScreen(storageDir: dir)));
      await tester.pump();

      await tester.tap(find.byKey(const Key('flag-moment-button')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('quick-tag-Late Decel')));
      await tester.tap(find.byKey(const Key('quick-tag-Late Decel')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('open-flagged-drawer')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('export-5090-manifest')));
      await tester.pump();

      final file = File('${dir.path}/5090_manifest.json');
      expect(file.existsSync(), true);
      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final entry = (decoded['moments'] as List).single as Map<String, dynamic>;
      expect(entry['tag'], 'Late Decel');
      expect(entry['route_source'], 'rivian_google_maps');
      expect(find.byKey(const Key('export-5090-manifest-status')), findsOneWidget);
    });
  });
}
