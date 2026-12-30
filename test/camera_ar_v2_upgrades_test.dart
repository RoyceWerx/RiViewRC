// Comprehensive unit & widget tests for the 4 Camera-First AR v2 upgrades:
// 1. Silent Auto-Flagging + Park-Only 1-Tap Review Sheet
// 2. Perspective-Flat Asphalt Slowdown Floor Bar + 3 px Accel/Regen/Brake Micro-Bar
// 3. Pixel-Exact Bumper-Snapped & Class-Aware Radar + jetlinkDetections Fusion
// 4. Silent 6 dp Model/Thermal Health Dot inside existing Jetlink pill

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/demo_mode.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/onroad/hud_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_overlay.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/motion_interpolator.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

Directory _tmpDir(String prefix) =>
    Directory.systemTemp.createTempSync(prefix);

UIState _baseDrivingState() {
  final s = UIState()
    ..isConnected = true
    ..started = true
    ..enabled = true
    ..longActive = true
    ..status = UIStatus.engaged
    ..isMetric = false
    ..vEgo = 16.0
    ..vEgoCluster = 16.0
    ..vEgoClusterSeen = true
    ..gearShifter = 'drive'
    ..standstill = false;
  s.jetlink
    ..present = true
    ..bigActive = true
    ..fallbackActive = false
    ..modelName = 'Springbock'
    ..activeModelTag = 'Springbock-v3'
    ..frameTimeMs = 19.5
    ..p95Ms = 22.1
    ..planSha = '9a4f2c1be880'
    ..tempC = 58.0;
  return s;
}

void main() {
  group('1. Silent Auto-Flagging + Park-Only 1-Tap Review Sheet', () {
    test('auto-flags turn override, sharp decel, and Jetlink->Chronos fallback with 12s cooldown',
        () async {
      final dir = _tmpDir('riviewrc_auto_');
      final mirror = _tmpDir('riviewrc_mirror_');
      final ux = HudUxController(
        storageDir: dir,
        externalMirrorDir: mirror,
        persistPreferences: false,
      );
      addTearDown(ux.dispose);

      final s = _baseDrivingState();
      final t0 = DateTime.utc(2026, 12, 30, 1, 0, 0);

      // Prime Jetlink bigActive state
      expect(await ux.evaluateAutoFlag(uiState: s, now: t0), isNull);

      // Trigger 1: steering override during active roundabout
      s.navGuided
        ..enabled = true
        ..active = true
        ..maneuverKind = NavManeuverKind.roundabout
        ..maneuverDistance = 24.0
        ..routeSource = 'rivian_google_maps';
      s.steeringPressed = true;
      final m1 = await ux.evaluateAutoFlag(
        uiState: s,
        now: t0.add(const Duration(seconds: 1)),
      );
      expect(m1, isNotNull);
      expect(m1!.eventSource, kFlagEventAutoOverride);
      expect(m1.planSha, '9a4f2c1');
      expect(m1.jetlinkP95Ms, closeTo(22.1, 0.05));
      // Silent: zero driving-time quick-tag popup!
      expect(ux.flaggedMoments.activeQuickTagMoment, isNull);

      // Within 12s cooldown -> suppressed
      final m1Dup = await ux.evaluateAutoFlag(
        uiState: s,
        now: t0.add(const Duration(seconds: 8)),
      );
      expect(m1Dup, isNull);

      // After 12s cooldown -> fires again
      final m1Again = await ux.evaluateAutoFlag(
        uiState: s,
        now: t0.add(const Duration(seconds: 14)),
      );
      expect(m1Again, isNotNull);
      expect(m1Again!.eventSource, kFlagEventAutoOverride);

      // Trigger 2: sharp decel spike (aEgo < -2.6)
      s.steeringPressed = false;
      s.aEgo = -3.1;
      final m2 = await ux.evaluateAutoFlag(
        uiState: s,
        now: t0.add(const Duration(seconds: 15)),
      );
      expect(m2, isNotNull);
      expect(m2!.eventSource, kFlagEventAutoDecel);
      expect(ux.flaggedMoments.activeQuickTagMoment, isNull);

      // Trigger 3: Jetlink -> Chronos local fallback transition while engaged
      s.aEgo = 0.0;
      s.jetlink
        ..bigActive = false
        ..fallbackActive = true
        ..modelName = 'Chronos';
      final m3 = await ux.evaluateAutoFlag(
        uiState: s,
        now: t0.add(const Duration(seconds: 16)),
      );
      expect(m3, isNotNull);
      expect(m3!.eventSource, kFlagEventAutoFallback);
      expect(ux.flaggedMoments.unreviewedCount, 4);

      // External mirror JSON & 5090 manifest both updated automatically
      final mirrorJson = File('${mirror.path}/$kFlaggedMomentsFilename');
      final mirrorManifest = File('${mirror.path}/$kLoraManifestFilename');
      expect(mirrorJson.existsSync(), isTrue);
      expect(mirrorManifest.existsSync(), isTrue);
      final manifestDecoded =
          jsonDecode(mirrorManifest.readAsStringSync()) as Map<String, dynamic>;
      final moments = manifestDecoded['moments'] as List;
      expect(moments.length, 4);
      expect((moments.first as Map)['notes'], contains('plan_sha=9a4f2c1'));
      expect((moments.first as Map)['notes'], contains('jetlink_p95_ms=22.1'));
    });

    testWidgets('Park-only Review Sheet gates on Park, tags & discards to manifest, and auto-dismisses when vEgo > 0.5',
        (tester) async {
      final dir = _tmpDir('riviewrc_park_');
      final mirror = _tmpDir('riviewrc_park_mirror_');
      final ux = HudUxController(
        storageDir: dir,
        externalMirrorDir: mirror,
        persistPreferences: false,
      );
      addTearDown(ux.dispose);

      final s = _baseDrivingState();
      final m1 = await ux.flagCurrentMoment(
        uiState: s,
        source: 'live',
        eventSource: kFlagEventAutoOverride,
        silent: true,
      );
      final m2 = await ux.flagCurrentMoment(
        uiState: s,
        source: 'live',
        eventSource: kFlagEventAutoDecel,
        silent: true,
      );

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HudUxOverlay(
            uiState: s,
            uxController: ux,
            source: 'live',
          ),
        ),
      ));
      await tester.pump();

      // While driving (vEgo = 16 m/s, gear = drive): Review chip MUST be hidden
      expect(find.byKey(const Key('open-park-review')), findsNothing);
      expect(find.byKey(const Key('park-review-sheet')), findsNothing);

      // Shift into Park (vEgo = 0) -> Review (2) chip appears
      s.applyCarState({'vEgo': 0.0, 'gearShifter': 'park', 'standstill': true});
      s.notifyNow();
      await tester.pump();

      expect(find.byKey(const Key('open-park-review')), findsOneWidget);
      await tester.tap(find.byKey(const Key('open-park-review')));
      await tester.pump();
      expect(find.byKey(const Key('park-review-sheet')), findsOneWidget);

      // 1-tap tag "Wide Exit" on m1
      await tester.tap(find.byKey(Key('park-tag-wide-exit-${m1.id}')));
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      expect(ux.flaggedMoments.unreviewedCount, 1);

      // Verify manifest persisted with Wide Exit tag
      final manifest = jsonDecode(
        File('${mirror.path}/$kLoraManifestFilename').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(
        (manifest['moments'] as List).any((e) => (e as Map)['tag'] == 'Wide Exit'),
        isTrue,
      );

      // Hard safety rule: vehicle begins moving (vEgo > 0.5) -> immediate auto-dismiss!
      s.applyCarState({'vEgo': 1.2, 'gearShifter': 'drive', 'standstill': false});
      s.notifyNow();
      await tester.pump();
      expect(find.byKey(const Key('park-review-sheet')), findsNothing);

      // Return to Park and discard m2
      s.applyCarState({'vEgo': 0.0, 'gearShifter': 'park', 'standstill': true});
      s.notifyNow();
      await tester.pump();
      await tester.tap(find.byKey(const Key('open-park-review')));
      await tester.pump();
      await tester.tap(find.byKey(Key('park-tag-discard-${m2.id}')));
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump();
      expect(ux.flaggedMoments.unreviewedCount, 0);

      // Discarded moment is excluded from 5090_manifest.json
      final manifestAfter = jsonDecode(
        File('${mirror.path}/$kLoraManifestFilename').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect((manifestAfter['moments'] as List).length, 1);
    });
  });

  group('2. Asphalt Slowdown Floor Bar + 3 px Accel/Regen/Brake Micro-Bar', () {
    test('computeSlowdownBarSpec triggers for nav slowdown & lead braking, with Night Stealth caps', () {
      final s = _baseDrivingState()..vEgo = 18.0; // ~40 mph
      expect(computeSlowdownBarSpec(s), isNull);

      // Nav slowdown for roundabout at 42 m, target 12 mph (~5.36 m/s)
      s.navGuided
        ..enabled = true
        ..active = true
        ..maneuverKind = NavManeuverKind.roundabout
        ..maneuverDistance = 42.0
        ..targetSpeedMs = 5.36;
      final navSpec = computeSlowdownBarSpec(s);
      expect(navSpec, isNotNull);
      // Anchored on turn-in onset: 42 m - 32 m = 10 m (raw maneuverDistance untouched).
      expect(navSpec!.distanceM, closeTo(10.0, 0.01));
      expect(s.navGuided.maneuverDistance, closeTo(42.0, 0.01));
      expect(navSpec.labelText(isMetric: false), '12 mph');
      expect(navSpec.coreAlpha(nightStealth: true), lessThanOrEqualTo(0.45));
      expect(navSpec.skirtAlpha(nightStealth: true), lessThanOrEqualTo(0.08));
      expect(navSpec.tight, isFalse);

      // Tight closing decel (aEgo < -1.8) warms bar & widens core to 3.0 px
      s.aEgo = -2.4;
      final tightSpec = computeSlowdownBarSpec(s)!;
      expect(tightSpec.tight, isTrue);
      expect(tightSpec.strokeWidth, closeTo(3.0, 0.01));

      // Stopped lead closer than nav maneuver wins & shows STOP
      s.leadOne = {'present': true, 'dRel': 20.0, 'vRel': -18.0};
      final leadSpec = computeSlowdownBarSpec(s)!;
      expect(leadSpec.distanceM, lessThan(25.0));
      expect(leadSpec.labelText(isMetric: false), 'STOP');
    });

    testWidgets('HudRenderer renders 3 px Accel/Regen/Brake micro-bar without overflow',
        (tester) async {
      final s = _baseDrivingState()
        ..vEgo = 29.0
        ..vEgoCluster = 29.0
        ..aEgo = -1.8;

      for (final size in const [Size(1280, 800), Size(800, 480)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: HudRenderer(
              uiState: s,
              scale: size.height / 1080.0,
              nightStealth: false,
            ),
          ),
        ));
        await tester.pump();
        expect(find.byKey(const Key('accel-regen-micro-bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      tester.view.reset();
    });
  });

  group('3. Bumper-Snapped & Class-Aware Radar + jetlinkDetections Fusion', () {
    test('matches by ID and spatial projection, smoothly snaps box, and falls back when stale (>600 ms)', () {
      final s = _baseDrivingState()
        ..leadOne = {'present': true, 'dRel': 24.0, 'yRel': 0.0, 'vRel': -1.0, 'radarTrackId': 77}
        ..applyRadarTracks({
          'points': [
            {'trackId': 77, 'dRel': 24.0, 'yRel': 0.0, 'vRel': -1.0},
            {'trackId': 88, 'dRel': 18.0, 'yRel': 3.5, 'vRel': -2.0},
          ],
        });

      const t0Ms = 1700000000000;
      // YOLO tracker uses different IDs (501, 502) than radar (77, 88)!
      s.applyYoloObjects({
        'v': 1,
        'ts_ms': t0Ms,
        'hz': 20.0,
        'status': 'ok',
        'det_ms': 7.5,
        'objs': [
          {'id': 501, 'cls': 4, 'conf': 0.92, 'box': [0.42, 0.40, 0.58, 0.56]}, // semi lead
          {'id': 502, 'cls': 5, 'conf': 0.88, 'box': [0.18, 0.45, 0.26, 0.60]}, // adjacent moto
          {'id': 503, 'cls': 6, 'conf': 0.85, 'box': [0.75, 0.48, 0.80, 0.63]}, // ped only
        ],
      }, nowMs: t0Ms);

      final interp = VectorSceneInterpolator();
      (double, double)? project(double dRel, double yRel) {
        if (yRel.abs() < 1.0) return (0.50, 0.55); // maps to lead semi
        return (0.22, 0.59); // maps to adjacent moto
      }

      final snap = interp.step(
        s,
        0,
        projectToNormalizedCam: project,
        nowMs: t0Ms + 50,
      );
      final lead = snap.tracks.firstWhere((t) => t.id == 77);
      final adj = snap.tracks.firstWhere((t) => t.id == 88);
      expect(lead.snappedBox, isNotNull);
      expect(lead.snappedCls, 4);
      expect(lead.label, 'SEMI');
      expect(adj.snappedBox, isNotNull);
      expect(adj.snappedCls, 5);
      expect(adj.label, 'MOTO');
      // Only indices 0 & 1 matched; index 2 (pedestrian) stays unmatched for YOLO-only arc
      expect(snap.matchedYoloIndices, containsAll([0, 1]));
      expect(snap.matchedYoloIndices.contains(2), isFalse);

      // Stale (> 600 ms) -> falls back cleanly to calibrated radar-only
      final staleSnap = interp.step(
        s,
        1 / 60,
        projectToNormalizedCam: project,
        nowMs: t0Ms + 750,
      );
      final leadStale = staleSnap.tracks.firstWhere((t) => t.id == 77);
      expect(leadStale.snappedBox, isNull);
      expect(staleSnap.yoloObjects, isEmpty);
    });

    testWidgets('Demo Mode YOLO Fusion and Park Review toggles work cleanly', (tester) async {
      final dir = _tmpDir('riviewrc_demo_v2_');
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(home: DemoModeScreen(storageDir: dir)));
      await tester.pump();

      final yoloChip = find.byKey(const Key('demo-yolo-fusion'));
      expect(yoloChip, findsOneWidget);
      await tester.ensureVisible(yoloChip);
      await tester.tap(yoloChip);
      await tester.pump();
      expect(find.text('YOLO Fusion'), findsOneWidget);

      await tester.tap(yoloChip);
      await tester.pump();
      expect(find.text('YOLO Paused'), findsOneWidget);

      final parkChip = find.byKey(const Key('demo-park-review'));
      await tester.ensureVisible(parkChip);
      await tester.tap(parkChip);
      await tester.pump();
      expect(find.byKey(const Key('open-park-review')), findsOneWidget);
    });
  });

  group('4. Silent 6 dp Model/Thermal Health Dot', () {
    test('evaluateJetlinkHealth covers emerald, soft amber, and steel blue states', () {
      final jl = JetlinkState(
        present: true,
        bigActive: true,
        fallbackActive: false,
        frameTimeMs: 18.0,
        tempC: 55.0,
      );
      expect(
        evaluateJetlinkHealth(jl, yoloStatus: 'ok'),
        JetlinkHealthStatus.springbockHealthy,
      );
      expect(
        evaluateJetlinkHealth(jl, yoloStatus: 'paused_thermal'),
        JetlinkHealthStatus.objdetDegraded,
      );
      expect(
        evaluateJetlinkHealth(jl, yoloStatus: 'paused_budget'),
        JetlinkHealthStatus.objdetDegraded,
      );
      expect(
        evaluateJetlinkHealth(jl, yoloStatus: 'no_frame'),
        JetlinkHealthStatus.objdetDegraded,
      );
      jl.frameTimeMs = 34.0;
      expect(
        evaluateJetlinkHealth(jl, yoloStatus: 'ok'),
        JetlinkHealthStatus.objdetDegraded,
      );
      jl
        ..frameTimeMs = 0.0
        ..bigActive = false
        ..fallbackActive = true;
      expect(
        evaluateJetlinkHealth(jl, yoloStatus: 'ok'),
        JetlinkHealthStatus.chronosFallback,
      );
    });

    testWidgets('Jetlink health dot hides in Night Stealth unless Chronos fallback triggers',
        (tester) async {
      final s = _baseDrivingState();
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Daytime Springbock healthy -> emerald dot visible
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HudRenderer(uiState: s, scale: 1.0, nightStealth: false),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const Key('jetlink-health-dot')), findsOneWidget);

      // Night Stealth + Springbock healthy -> pill & dot hidden
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HudRenderer(uiState: s, scale: 1.0, nightStealth: true),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const Key('jetlink-health-dot')), findsNothing);

      // Night Stealth + Chronos fallback -> quiet pill + steel blue dot visible
      s.jetlink
        ..bigActive = false
        ..fallbackActive = true
        ..modelName = 'Chronos';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HudRenderer(uiState: s, scale: 1.0, nightStealth: true),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const Key('jetlink-health-dot')), findsOneWidget);
    });
  });
}
