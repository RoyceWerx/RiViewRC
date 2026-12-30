// Intent & Hold-Reason compact AR pill + Rivian BSM cues.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/alert_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/intent_pill.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

import 'golden/mock_ui_state.dart';

UIState _base() {
  final s = createMockUIState();
  s.isMetric = false;
  s.navGuided.enabled = true;
  return s;
}

Future<void> _pumpPill(WidgetTester tester, UIState s,
    {bool night = false, Size size = const Size(1920, 1080)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Stack(children: [
        AlertRenderer(uiState: s, scale: size.height / 1080.0, nightStealth: night),
      ]),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
}

void main() {
  group('8-level priority + labels', () {
    test('P1 BSM hold beats everything, with side arrow', () {
      final s = _base()
        ..leftBlindspot = true
        ..leftBlinker = true;
      s.navGuided
        ..blockReason = 'road_edge'
        ..awaitingConfirm = true
        ..active = true
        ..targetSpeedMs = 6.7;
      final m = resolveIntentPill(s);
      expect(m.tier, IntentPillTier.bsmHold);
      expect(m.label, 'Hold: BSM ←');

      final r = _base()..navGuided.blockReason = 'blindspot';
      r.navGuided.maneuverDirection = NavManeuverDirection.right;
      expect(resolveIntentPill(r).label, 'Hold: BSM →');
    });

    test('P1 active turn toward occupied blind spot', () {
      final s = _base()..rightBlindspot = true;
      s.navGuided
        ..active = true
        ..maneuverKind = NavManeuverKind.exit
        ..maneuverDirection = NavManeuverDirection.right
        ..targetSpeedMs = 10;
      expect(resolveIntentPill(s).label, 'Hold: BSM →');
    });

    test('P2 road edge', () {
      final s = _base();
      s.navGuided
        ..blockReason = 'road_edge'
        ..awaitingConfirm = true;
      final m = resolveIntentPill(s);
      expect(m.tier, IntentPillTier.roadEdgeHold);
      expect(m.label, 'Hold: Road Edge');
    });

    test('P3 speed gate uses target speed, falls back to Slow for Turn', () {
      final s = _base();
      s.navGuided
        ..blockReason = 'speed_high'
        ..targetSpeedMs = 8.9408; // 20 mph
      expect(resolveIntentPill(s).label, 'Slow to 20 mph');
      s.isMetric = true;
      expect(resolveIntentPill(s).label, 'Slow to 32 km/h');
      s.navGuided.targetSpeedMs = 0;
      expect(resolveIntentPill(s).tier, IntentPillTier.speedGateHold);
      expect(resolveIntentPill(s).label, 'Slow for Turn');
    });

    test('P4 driver override / stale nav', () {
      final s = _base()..navGuided.blockReason = 'driver_override';
      s.navGuided.awaitingConfirm = true;
      expect(resolveIntentPill(s).label, 'Manual Control');
      expect(resolveIntentPill(s).autoHides, true);
      s.navGuided.blockReason = 'stale_nav';
      expect(resolveIntentPill(s).label, 'Nav Re-syncing');
      expect(resolveIntentPill(s).autoHides, true);
    });

    test('P5 blinker confirm', () {
      final s = _base();
      s.navGuided
        ..awaitingConfirm = true
        ..maneuverDirection = NavManeuverDirection.left
        ..maneuverKind = NavManeuverKind.turn
        ..maneuverDistance = 120
        ..preActionS = 1.5;
      expect(resolveIntentPill(s).label, 'Signal ← · 400 ft');
      s.isMetric = true;
      expect(resolveIntentPill(s).label, 'Signal ← · 120 m');
      s.isMetric = false;
      s.navGuided.maneuverKind = NavManeuverKind.roundabout;
      expect(resolveIntentPill(s).label, 'Signal → · Roundabout');
    });

    test('P6 pre-action / firing', () {
      final s = _base();
      s.navGuided
        ..preActionS = 1.7
        ..maneuverKind = NavManeuverKind.turn
        ..maneuverDirection = NavManeuverDirection.right
        ..lanePrepActive = true;
      expect(resolveIntentPill(s).label, 'Turning → · 1.7s');
      s.navGuided
        ..maneuverKind = NavManeuverKind.exit
        ..preActionS = 0
        ..aboutToFire = true;
      expect(resolveIntentPill(s).label, 'Exiting → · 0.0s');
      s.navGuided
        ..maneuverKind = NavManeuverKind.roundabout
        ..targetSpeedMs = 5.8115; // 13 mph
      expect(resolveIntentPill(s).label, 'Roundabout · 13 mph');
    });

    test('P7 lane prep beats P8 slowdown', () {
      final s = _base();
      s.navGuided
        ..lanePrepActive = true
        ..maneuverKind = NavManeuverKind.exit
        ..maneuverDirection = NavManeuverDirection.right
        ..maneuverDistance = 482.8 // ~0.3 mi
        ..active = true
        ..targetSpeedMs = 17.9;
      final m = resolveIntentPill(s);
      expect(m.tier, IntentPillTier.lanePrep);
      expect(m.label, 'Prep Right Lane · 0.3 mi');
      s.navGuided.maneuverDirection = NavManeuverDirection.left;
      s.isMetric = true;
      expect(resolveIntentPill(s).label, 'Prep Left Lane · 480 m');
    });

    test('P8 slowdown', () {
      final s = _base();
      s.navGuided
        ..active = true
        ..maneuverKind = NavManeuverKind.turn
        ..targetSpeedMs = 6.7056; // 15 mph
      expect(resolveIntentPill(s).label, 'Slowing · 15 mph');
      s.navGuided.maneuverKind = NavManeuverKind.roundabout;
      expect(resolveIntentPill(s).label, 'Roundabout · 15 mph');
    });

    test('route source alone shows dot-only pill; nothing -> hidden', () {
      final s = _base()..navGuided.routeSource = 'rivian_google_maps';
      expect(resolveIntentPill(s).tier, IntentPillTier.routeSourceOnly);
      s.navGuided.routeSource = '';
      expect(resolveIntentPill(s).visible, false);
    });
  });

  group('pill widget', () {
    testWidgets('keeps blinker-confirm-pill key, single line, route dot 6 dp',
        (tester) async {
      addTearDown(tester.view.reset);
      final s = _base()..navGuided.routeSource = 'rivian_google_maps';
      s.navGuided
        ..awaitingConfirm = true
        ..maneuverDirection = NavManeuverDirection.right
        ..maneuverDistance = 85;
      await _pumpPill(tester, s);
      expect(find.byKey(const Key('blinker-confirm-pill')), findsOneWidget);
      final dot = find.byKey(const Key('route-source-rivian-maps'));
      expect(dot, findsOneWidget);
      expect(tester.getSize(dot), const Size(6, 6));
      expect(find.text('Rivian Maps'), findsNothing);
      final label = tester.widget<Text>(find.byKey(const Key('intent-pill-label')));
      expect(label.maxLines, 1);
      expect(label.overflow, TextOverflow.ellipsis);
      expect(label.style!.fontFeatures, contains(const ui.FontFeature.tabularFigures()));
      // 10 dp gap between dot and label.
      final gap = tester.getTopLeft(find.byKey(const Key('intent-pill-label'))).dx -
          tester.getTopRight(dot).dx;
      expect(gap, closeTo(10, 0.5));
    });

    testWidgets('mapbox dot has no glow', (tester) async {
      addTearDown(tester.view.reset);
      final s = _base()..navGuided.routeSource = 'mapbox_fallback';
      await _pumpPill(tester, s);
      final c = tester.widget<Container>(find.byKey(const Key('route-source-mapbox')));
      expect((c.decoration as BoxDecoration).boxShadow, isNull);
      expect((c.decoration as BoxDecoration).color, const Color(0xFFF59E0B));
    });

    testWidgets('suppressed under full-screen stock alert', (tester) async {
      addTearDown(tester.view.reset);
      final s = _base();
      s.navGuided.awaitingConfirm = true;
      s.alertSize = 3;
      s.alertText1 = 'DISENGAGE';
      await _pumpPill(tester, s);
      expect(find.byKey(const Key('blinker-confirm-pill')), findsNothing);
    });

    testWidgets('P4 auto-hides after 2.0 s idle', (tester) async {
      addTearDown(tester.view.reset);
      final s = _base()..navGuided.blockReason = 'driver_override';
      await _pumpPill(tester, s);
      expect(find.text('Manual Control'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2100));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Manual Control'), findsNothing);
    });

    testWidgets('Night Stealth: no pill shadow bloom, border alpha <= 65%',
        (tester) async {
      addTearDown(tester.view.reset);
      final s = _base();
      s.navGuided
        ..awaitingConfirm = true
        ..maneuverDirection = NavManeuverDirection.right;
      s.navGuided.routeSource = 'rivian_google_maps';
      await _pumpPill(tester, s, night: true);
      final containers = tester.widgetList<Container>(find.descendant(
        of: find.byKey(const Key('blinker-confirm-pill')),
        matching: find.byType(Container),
      ));
      final pill = containers.firstWhere(
          (c) => (c.decoration as BoxDecoration?)?.border != null &&
              (c.decoration as BoxDecoration).gradient != null);
      final deco = pill.decoration as BoxDecoration;
      expect(deco.boxShadow, isNull);
      expect(deco.border!.top.color.a, lessThanOrEqualTo(0.65 + 1e-6));
      for (final c in (deco.gradient as LinearGradient).colors) {
        expect(c.a, lessThanOrEqualTo(0xB8 / 255.0 + 1e-6));
      }
      final dot = tester.widget<Container>(find.byKey(const Key('route-source-rivian-maps')));
      expect((dot.decoration as BoxDecoration).boxShadow, isNull);
    });

    testWidgets('pill stays within 640 dp and does not overflow on tablets',
        (tester) async {
      addTearDown(tester.view.reset);
      for (final size in const [Size(1920, 1200), Size(1280, 800), Size(1366, 1024)]) {
        final s = _base()..navGuided.routeSource = 'rivian_google_maps';
        s.navGuided
          ..lanePrepActive = true
          ..maneuverDirection = NavManeuverDirection.right
          ..maneuverDistance = 1609;
        await _pumpPill(tester, s, size: size);
        expect(tester.takeException(), isNull);
        final w = tester.getSize(find.byKey(const Key('blinker-confirm-pill'))).width;
        expect(w, lessThanOrEqualTo(640 * size.height / 1080.0 + 0.5));
      }
    });
  });

  group('Rivian BSM visuals', () {
    Future<ui.Image> paint(UIState s, {bool night = false}) async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const size = Size(1280, 800);
      final painter = ModelRendererPainter(
        state: s,
        carSpaceTransform: const [
          [1, 0, 0],
          [0, 1, 0],
          [0, 0, 1],
        ],
        contentRect: Offset.zero & size,
        nightStealth: night,
      );
      painter.paint(canvas, size);
      return recorder.endRecording().toImage(1280, 800);
    }

    Future<List<int>> px(ui.Image img, int x, int y) async {
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final i = (y * img.width + x) * 4;
      return [data!.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2), data.getUint8(i + 3)];
    }

    test('passive left BSM paints amber left edge only', () async {
      final s = createMockUIState()..leftBlindspot = true;
      final img = await paint(s);
      final left = await px(img, 1, 400);
      final right = await px(img, 1278, 400);
      final outside = await px(img, 1, 40); // above 22% height
      expect(left[3], greaterThan(0));
      expect(left[0], greaterThan(left[2])); // amber/red > blue
      expect(right[3], 0);
      expect(outside[3], 0);
    });

    test('active conflict escalates to crimson and paints right edge', () async {
      final s = createMockUIState()
        ..rightBlindspot = true
        ..rightBlinker = true;
      final img = await paint(s);
      final right = await px(img, 1278, 400);
      expect(right[3], greaterThan(0));
      expect(right[0], greaterThan(200));
      expect(right[1], lessThan(120)); // crimson core, not amber
      final passive = createMockUIState()..rightBlindspot = true;
      final pimg = await paint(passive);
      final pr = await px(pimg, 1278, 400);
      expect(pr[1], greaterThan(right[1] - 1)); // passive amber has more green
    });

    test('Night Stealth BSM paints dimmer than day', () async {
      final s = createMockUIState()..leftBlindspot = true;
      final day = await px(await paint(s), 1, 400);
      final night = await px(await paint(s, night: true), 1, 400);
      expect(night[3], lessThan(day[3]));
    });

    test('no BSM -> edges clear', () async {
      final img = await paint(createMockUIState());
      expect((await px(img, 1, 400))[3], 0);
      expect((await px(img, 1278, 400))[3], 0);
    });
  });
}
