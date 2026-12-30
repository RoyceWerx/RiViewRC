import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/demo_mode.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/onroad/hud_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/vector_view_painter.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

Future<void> _loadRoboto() async {
  final loader = FontLoader('Roboto');
  final data = File('assets/fonts/Roboto.ttf').readAsBytesSync();
  loader.addFont(Future.value(ByteData.sublistView(data)));
  await loader.load();
}

void main() {
  setUpAll(_loadRoboto);

  group('Feature 1: FlaggedMomentStore JSON persistence & tagging', () {
    test('saves structured JSON with all metadata fields and reloads cleanly',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('riviewrc_flags_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final store = FlaggedMomentStore(
        storageDir: tmpDir,
        enablePrefsBackup: false,
      );
      addTearDown(store.dispose);

      final fixedTime = DateTime.utc(2026, 12, 29, 8, 30, 0);
      final m = await store.flagMoment(
        source: 'live',
        route: '2026-12-29--08-15-00',
        scenario: '',
        speedMph: 34.6,
        modelRunner: 'Springbock',
        jetlinkLatencyMs: 25.4,
        steeringAngleDeg: -14.2,
        lateralG: 0.22,
        triggerMode: 'Blinker-Confirm',
        maneuverCue: 'Slowing for turn · 15 mph',
        now: fixedTime,
      );

      expect(m.tag, 'Unlabeled');
      expect(store.count, 1);
      expect(store.activeQuickTagMoment?.id, m.id);

      final jsonFile = File('${tmpDir.path}/$kFlaggedMomentsFilename');
      expect(await jsonFile.exists(), isTrue);

      final raw = jsonDecode(await jsonFile.readAsString()) as Map<String, dynamic>;
      expect(raw['version'], 1);
      expect(raw['count'], 1);
      final first = (raw['moments'] as List).first as Map<String, dynamic>;
      expect(first['id'], m.id);
      expect(first['timestampIso'], fixedTime.toIso8601String());
      expect(first['epochMs'], fixedTime.millisecondsSinceEpoch);
      expect(first['tag'], 'Unlabeled');
      expect(first['source'], 'live');
      expect(first['route'], '2026-12-29--08-15-00');
      expect(first['speedMph'], 34.6);
      expect(first['modelRunner'], 'Springbock');
      expect(first['jetlinkLatencyMs'], 25.4);
      expect(first['steeringAngleDeg'], -14.2);
      expect(first['lateralG'], 0.22);
      expect(first['triggerMode'], 'Blinker-Confirm');
      expect(first['maneuverCue'], 'Slowing for turn · 15 mph');

      // Quick-tag update persists to JSON
      await store.updateTag(m.id, 'Corner Cut');
      expect(store.moments.first.tag, 'Corner Cut');
      expect(store.activeQuickTagMoment, isNull);

      // Reload into a fresh store instance
      final reloaded = FlaggedMomentStore(
        storageDir: tmpDir,
        enablePrefsBackup: false,
      );
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.count, 1);
      expect(reloaded.moments.first.tag, 'Corner Cut');
      expect(reloaded.moments.first.route, '2026-12-29--08-15-00');

      // Delete persists
      await reloaded.deleteMoment(m.id);
      expect(reloaded.count, 0);
    });
  });

  group('Telemetry parsing in UIState', () {
    test('parses steering, lateralG, blindspots, blinkers, and Jetlink history',
        () {
      final st = UIState();
      addTearDown(st.dispose);

      st.applyCarState({
        'vEgo': 20.0,
        'steeringAngleDeg': 12.5,
        'aEgo': -1.4,
        'aEgoLat': 2.45,
        'leftBlindspot': true,
        'rightBlindspot': false,
        'leftBlinker': false,
        'rightBlinker': true,
      });

      expect(st.steeringAngleDeg, 12.5);
      expect(st.aEgo, -1.4);
      expect(st.lateralG, closeTo(2.45 / 9.80665, 0.001));
      expect(st.leftBlindspot, isTrue);
      expect(st.rightBlindspot, isFalse);
      expect(st.rightBlinker, isTrue);

      st.applyJetlink({
        'bigActive': true,
        'modelName': 'Springbock',
        'transport': 'usb',
        'frameTimeMs': 25.4,
      });
      expect(st.jetlinkLatencyHistory, [25.4]);
    });
  });

  group('All 5 UX upgrades in Demo Mode widget tree', () {
    testWidgets(
        'Flag Moment button, quick-tag chips, and slide-over drawer work end-to-end',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      final tmpDir = Directory.systemTemp.createTempSync('riviewrc_demo_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(home: DemoModeScreen(storageDir: tmpDir)),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('flag-moment-button')));
      await tester.pump();

      expect(find.byKey(const Key('flag-moment-count')), findsOneWidget);
      expect(find.byKey(const Key('flag-quick-tag-bar')), findsOneWidget);
      expect(find.byKey(const Key('quick-tag-Corner Cut')), findsOneWidget);
      expect(find.byKey(const Key('quick-tag-Hesitation')), findsOneWidget);
      expect(find.byKey(const Key('quick-tag-Great Turn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('quick-tag-Great Turn')));
      await tester.pump();
      expect(find.byKey(const Key('flag-quick-tag-bar')), findsNothing);

      await tester.tap(find.byKey(const Key('open-flagged-drawer')));
      await tester.pump();
      expect(find.byKey(const Key('flagged-moments-drawer')), findsOneWidget);
      expect(find.text('Great Turn'), findsWidgets);
      expect(find.textContaining(kFlaggedMomentsFilename), findsOneWidget);

      await tester.tap(find.byKey(const Key('close-flagged-drawer')));
      await tester.pump();
      expect(find.byKey(const Key('flagged-moments-drawer')), findsNothing);
    });

    testWidgets('3D Vector View toggle switches cleanly in Demo Mode',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const MaterialApp(home: DemoModeScreen()));
      await tester.pump();

      expect(find.byKey(const Key('fsd-vector-view')), findsNothing);

      await tester.tap(find.byKey(const Key('toggle-vector-view')));
      await tester.pump();
      expect(find.byKey(const Key('fsd-vector-view')), findsOneWidget);
      expect(find.text('3D Vector'), findsOneWidget);

      // Exercise 3D painter across highway exit (lead + blindspot + exit shift)
      await tester.tap(find.byKey(const Key('scenario-highwayExit')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('fsd-vector-view')), findsOneWidget);

      // Toggle back to Camera/Night-Highway backdrop
      await tester.tap(find.byKey(const Key('toggle-vector-view')));
      await tester.pump();
      expect(find.byKey(const Key('fsd-vector-view')), findsNothing);
    });

    testWidgets(
        'Quick-Control Dock toggles Blinker-Confirm/Auto, Personality, SLA +5, and Chimes',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const MaterialApp(home: DemoModeScreen()));
      await tester.pump();

      // Expand dock (allow AnimatedSize to finish expanding)
      await tester.tap(find.byKey(const Key('toggle-quick-dock')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));

      expect(find.byKey(const Key('dock-trigger-mode')), findsOneWidget);
      expect(find.text('Blinker-Confirm'), findsWidgets);
      // Strictly Level 2: never "Hands-free"
      expect(find.textContaining('Hands-free'), findsNothing);

      // Switch to blinkerConfirm scenario, then flip dock to Auto
      await tester.tap(find.byKey(const Key('scenario-blinkerConfirm')));
      await tester.pump();
      expect(find.textContaining('Signal → ·'), findsOneWidget);

      await tester.tap(find.byKey(const Key('dock-trigger-mode')));
      await tester.pump();
      expect(find.text('Auto'), findsOneWidget);
      expect(find.textContaining('Turning → ·'), findsOneWidget);

      // Cycle Personality: Standard -> Aggressive -> Chill -> Standard
      expect(find.text('Standard'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-personality')));
      await tester.pump();
      expect(find.text('Aggressive'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-personality')));
      await tester.pump();
      expect(find.text('Chill'), findsOneWidget);

      // Speed Limit Assist (+5) toggle
      expect(find.text('+5 mph'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-speed-limit')));
      await tester.pump();
      expect(find.text('Off'), findsOneWidget);

      // Chimes 3-state cycle: Stereo -> Safety Only -> Muted
      expect(find.text('Stereo'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-chimes')));
      await tester.pump();
      expect(find.text('Safety Only'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-chimes')));
      await tester.pump();
      expect(find.text('Muted'), findsOneWidget);
    });

    testWidgets(
        'Telemetry Strip collapses and highlights amber immediately on Chronos fallback',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const MaterialApp(home: DemoModeScreen()));
      await tester.pump();

      expect(find.byKey(const Key('telemetry-strip')), findsOneWidget);
      expect(find.textContaining('Springbock · USB 3'), findsOneWidget);
      expect(find.byKey(const Key('telemetry-steer-text')), findsOneWidget);
      expect(find.byKey(const Key('telemetry-latg-text')), findsOneWidget);

      // Trigger Chronos fallback and verify amber highlight + warning icon
      await tester.tap(find.byKey(const Key('jetlink-toggle')));
      await tester.pump();

      expect(find.descendant(of: find.byKey(const Key('telemetry-strip')), matching: find.textContaining('Chronos')), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);

      final strip = tester.widget<Container>(
        find.byKey(const Key('telemetry-strip')),
      );
      final deco = strip.decoration as BoxDecoration;
      expect((deco.border as Border).top.color, HudColors.jetlinkAmber);

      // Collapse and re-expand
      await tester.tap(find.byKey(const Key('toggle-telemetry-strip')));
      await tester.pump();
      expect(find.byKey(const Key('telemetry-strip')), findsNothing);

      await tester.tap(find.byKey(const Key('toggle-telemetry-strip')));
      await tester.pump();
      expect(find.byKey(const Key('telemetry-strip')), findsOneWidget);
    });

    testWidgets(
        'Night Stealth strips extra chrome, uses pure OLED black, keeps speed + turn cues, and exits cleanly',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const MaterialApp(home: DemoModeScreen()));
      await tester.pump();

      // Switch to Turn Slowdown so a turn cue is active
      await tester.tap(find.byKey(const Key('scenario-turnSlowdown')));
      await tester.pump();
      expect(find.text('Slowing · 15 mph'), findsOneWidget);

      // Enter Night Stealth
      await tester.tap(find.byKey(const Key('toggle-night-stealth')));
      await tester.pump();

      // Pure OLED black backdrop present
      final backdrop = tester.widget<ColoredBox>(
        find.byKey(const Key('night-stealth-backdrop')),
      );
      expect(backdrop.color, const Color(0xFF000000));

      // Extra chrome hidden
      expect(find.byKey(const Key('telemetry-strip')), findsNothing);
      expect(find.byKey(const Key('quick-control-dock')), findsNothing);
      expect(find.byKey(const Key('flag-moment-button')), findsNothing);
      expect(find.byKey(const Key('demo-bar-toggle')), findsNothing);
      expect(find.text('MAX'), findsNothing);

      // Speed + turn cue stay razor sharp
      expect(find.text('mph'), findsOneWidget);
      expect(find.text('Slowing · 15 mph'), findsOneWidget);

      // Subtle exit target restores full HUD
      expect(find.byKey(const Key('exit-night-stealth')), findsOneWidget);
      await tester.tap(find.byKey(const Key('exit-night-stealth')));
      await tester.pump();

      expect(find.byKey(const Key('telemetry-strip')), findsOneWidget);
      expect(find.byKey(const Key('flag-moment-button')), findsOneWidget);
      expect(find.text('MAX'), findsOneWidget);
    });

    testWidgets('Live AugmentedRoadView mounts UX overlay when connected',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      final st = UIState()
        ..isConnected = true
        ..isMetric = false
        ..enabled = true
        ..status = UIStatus.engaged
        ..vEgo = 30.0;
      final ux = HudUxController(persistPreferences: false);
      addTearDown(() {
        ux.dispose();
        st.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: AugmentedRoadView(
            uiState: st,
            uxController: ux,
            uxSource: 'live',
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('flag-moment-button')), findsOneWidget);
      expect(find.byKey(const Key('toggle-vector-view')), findsOneWidget);
      expect(find.byKey(const Key('telemetry-strip')), findsOneWidget);
      expect(find.byKey(const Key('quick-control-dock')), findsOneWidget);
    });
  });

  group('FSD v14 3D Vector View & Red Canyon R1S framing', () {
    test('ChaseCam3D projects 3D world consistently and clears bottom dock', () {
      const tabletSize = Size(1280, 800);
      final st = UIState()
        ..vEgo = 31.3
        ..steeringAngleDeg = 0.0;
      addTearDown(st.dispose);

      // With Demo bar + Quick-Control Dock open (~220px clearance)
      final painter = FsdVectorViewPainter(
        state: st,
        animPhase: 0.25,
        bottomClearance: 220.0,
      );

      final egoGroundY = painter.computeEgoGroundY(tabletSize);
      // Ego R1S ground must sit cleanly above the dock top edge (800 - 220 = 580)
      expect(egoGroundY, lessThan(tabletSize.height - 220.0));

      final pNear = painter.projectPoint(tabletSize, 0.0, 0.0, 0.0);
      final pFar = painter.projectPoint(tabletSize, 0.0, 0.0, 60.0);
      final pRoof = painter.projectPoint(tabletSize, 0.0, 1.87, 0.0);
      final pLeft = painter.projectPoint(tabletSize, -1.04, 0.0, 0.0);
      final pRight = painter.projectPoint(tabletSize, 1.04, 0.0, 0.0);

      // Farther points converge upward toward horizon
      expect(pFar.dy, lessThan(pNear.dy));
      // Higher elevation projects above road surface
      expect(pRoof.dy, lessThan(pNear.dy));
      // Left/right symmetry at zero steering
      expect(pLeft.dx, lessThan(pNear.dx));
      expect(pRight.dx, greaterThan(pNear.dx));
      expect((pNear.dx - pLeft.dx), closeTo(pRight.dx - pNear.dx, 0.5));
      // Red Canyon metallic palette sanity
      expect(RedCanyonPalette.bright, const Color(0xFFD94B27));
    });

    testWidgets('3D Vector View renders Red Canyon R1S & multi-lane traffic across all 6 scenarios',
        (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      final tmpDir = Directory.systemTemp.createTempSync('riviewrc_fsd_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(home: DemoModeScreen(storageDir: tmpDir)),
      );
      await tester.pump();

      // Switch to 3D Vector View
      await tester.tap(find.byKey(const Key('toggle-vector-view')));
      await tester.pump();
      expect(find.byKey(const Key('fsd-vector-view')), findsOneWidget);

      // Cycle through all 6 scenarios cleanly in 3D Vector View
      for (final sc in DemoScenario.values) {
        final chip = find.byKey(Key('scenario-${sc.name}'));
        await tester.tap(chip);
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const Key('fsd-vector-view')), findsOneWidget);
      }

      // Toggle Night Stealth on and off in 3D Vector View
      await tester.tap(find.byKey(const Key('toggle-night-stealth')));
      await tester.pump();
      expect(find.byKey(const Key('fsd-vector-view')), findsOneWidget);
      expect(find.byKey(const Key('exit-night-stealth')), findsOneWidget);

      await tester.tap(find.byKey(const Key('exit-night-stealth')));
      await tester.pump();
      expect(find.byKey(const Key('quick-control-dock')), findsOneWidget);
    });

    test('FsdVectorViewPainter paints sculpted R1S, BSM lane glow, braking, blinkers, and all traffic archetypes cleanly', () {
      const canvasSize = Size(1280, 800);
      final st = UIState()
        ..vEgo = 31.3
        ..aEgo = -1.6
        ..steeringAngleDeg = 18.0
        ..lateralG = 0.24
        ..leftBlindspot = true
        ..rightBlindspot = true
        ..leftBlinker = true
        ..rightBlinker = false
        ..status = UIStatus.engaged
        ..activeScenario = 'highwayExit'
        ..pathX = [0.0, 10.0, 25.0, 45.0, 70.0]
        ..pathY = [0.0, 0.2, 0.9, 2.2, 4.0]
        ..leadOne = {
          'status': true,
          'dRel': 26.0,
          'yRel': 0.0,
          'vRel': -2.2,
          'type': 'suv',
        }
        ..trafficVehicles = [
          {'dRel': 18.0, 'xOffset': -3.6, 'vRel': 0.5, 'type': 'sedan', 'tone': 'silver'},
          {'dRel': 34.0, 'xOffset': 3.7, 'vRel': -1.8, 'type': 'pickup', 'tone': 'slate'},
          {'dRel': 52.0, 'xOffset': 3.8, 'vRel': -0.4, 'type': 'semi', 'tone': 'white'},
        ];
      addTearDown(st.dispose);

      for (final stealth in [false, true]) {
        final recorder = PictureRecorder();
        final canvas = Canvas(recorder);
        final painter = FsdVectorViewPainter(
          state: st,
          animPhase: 0.05, // blinkOn = true
          nightStealth: stealth,
          bottomClearance: 180.0,
        );
        painter.paint(canvas, canvasSize);
        final picture = recorder.endRecording();
        picture.dispose();
      }
    });
  });

  testWidgets('ConnectStandbyOverlay shows Red Canyon hero and toggles Diagnostics drawer',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final state = UIState()
      ..isConnected = false
      ..connectionLog.addAll(['WiFi connected, searching...', 'found comma-da79b770 at 192.168.50.13']);

    var demoTapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: AugmentedRoadView(
          uiState: state,
          onDemoPressed: () => demoTapped = true,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('connect-standby-overlay')), findsOneWidget);
    expect(find.text('2022 R1S · RED CANYON'), findsOneWidget);
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.text('comma four'), findsOneWidget);
    expect(find.byKey(const Key('connect-diagnostics-panel')), findsNothing);

    await tester.tap(find.byKey(const Key('toggle-connect-diagnostics')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('connect-diagnostics-panel')), findsOneWidget);
    expect(find.textContaining('found comma-da79b770'), findsOneWidget);

    await tester.tap(find.byKey(const Key('try-interactive-demo')));
    await tester.pump();
    expect(demoTapped, isTrue);
  });

  testWidgets('Compact blinker-confirm pill stays bounded and does not span full screen width',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: DemoModeScreen()),
    );
    await tester.pump();

    await tester.tap(find.text('Blinker-Confirm'));
    await tester.pump();

    final pillFinder = find.byKey(const Key('blinker-confirm-pill'));
    expect(pillFinder, findsOneWidget);
    final pillWidth = tester.getSize(pillFinder).width;
    expect(pillWidth, lessThan(800));
  });
}
