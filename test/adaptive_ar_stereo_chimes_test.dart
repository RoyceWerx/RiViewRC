import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/demo_mode.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/adaptive_ar.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/stereo_chimes.dart';

class _RecordingChimePlayer implements StereoChimePlayer {
  final List<(StereoChimeCue, StereoChimeSide, Uint8List)> played = [];

  @override
  Future<void> playWav(
    Uint8List wavBytes, {
    required StereoChimeCue cue,
    required StereoChimeSide side,
  }) async {
    played.add((cue, side, wavBytes));
  }
}

UIState _calmHighwayState() {
  final s = UIState();
  s.isConnected = true;
  s.started = true;
  s.enabled = true;
  s.status = UIStatus.engaged;
  s.vEgo = 29.0; // ~65 mph (>= 24.5 m/s)
  s.latActive = true;
  s.latActiveSeen = true;
  s.steeringAngleDeg = 1.0;
  s.desiredSteerDeg = 1.5;
  s.desiredSteerDegSeen = true;
  s.leadOne = {
    'status': true,
    'dRel': 55.0,
    'yRel': 0.0,
    'vRel': 0.0,
  };
  return s;
}

void main() {
  group('Adaptive AR state machine', () {
    test('3.0 s calm hysteresis and 900 ms easeInOutCubic ramp to 25% glass', () {
      final ctrl = AdaptiveArController();
      final s = _calmHighwayState();

      // Hold for 2.9 s -> must still be sharp (not yet in calm regime).
      for (var i = 0; i < 29; i++) {
        ctrl.step(s, 0.1);
      }
      expect(ctrl.inCalmRegime, isFalse);
      expect(ctrl.snapshot.arCalmFactor, closeTo(0.0, 1e-6));

      // Cross 3.0 s hysteresis threshold -> enters calm regime.
      ctrl.step(s, 0.15);
      expect(ctrl.inCalmRegime, isTrue);

      // Mid-ramp (~450 ms into 900 ms) -> smoothly between 0 and 1.
      for (var i = 0; i < 4; i++) {
        ctrl.step(s, 0.1);
      }
      expect(ctrl.snapshot.arCalmFactor, greaterThan(0.25));
      expect(ctrl.snapshot.arCalmFactor, lessThan(0.85));

      // Finish 900 ms ramp -> exact Day/Normal calm scaling.
      for (var i = 0; i < 10; i++) {
        ctrl.step(s, 0.1);
      }
      final snap = ctrl.snapshot;
      expect(snap.arCalmFactor, closeTo(1.0, 1e-4));
      expect(snap.pathFillScale, closeTo(0.25, 1e-3));
      expect(snap.pathEdgeRailScale, closeTo(0.45, 1e-3));
      expect(snap.chevronScale, closeTo(0.25, 1e-3));
      expect(snap.adjacentBracketScale, closeTo(0.30, 1e-3));
      expect(snap.leadCradleScale, closeTo(0.55, 1e-3));
      expect(snap.chromeOpacity, closeTo(0.42, 1e-3));
    });

    test('Chrome opacity restores to 1.0 on user tap for 4.0 s then fades back', () {
      final ctrl = AdaptiveArController();
      final s = _calmHighwayState();
      ctrl.forceCalmForDemo();
      expect(ctrl.snapshot.chromeOpacity, closeTo(0.42, 1e-3));

      ctrl.notifyUserInteraction();
      ctrl.step(s, 0.1);
      expect(ctrl.snapshot.chromeOpacity, closeTo(1.0, 1e-4));

      // Still 1.0 at 3.8 s
      for (var i = 0; i < 37; i++) {
        ctrl.step(s, 0.1);
      }
      expect(ctrl.snapshot.chromeOpacity, closeTo(1.0, 1e-4));

      // After 4.0 s -> back to 0.42
      ctrl.step(s, 0.3);
      expect(ctrl.snapshot.chromeOpacity, closeTo(0.42, 1e-3));
    });

    test('Instant 220 ms targeted bloom on maneuver <= 250 m, TTC < 3.0 s, BSM, and steer lag >= 15 deg', () {
      // 1. Maneuver <= 250 m
      {
        final ctrl = AdaptiveArController()..forceCalmForDemo();
        final s = _calmHighwayState();
        s.navGuided.enabled = true;
        s.navGuided.maneuverDistance = 200.0;
        ctrl.step(s, 0.11); // halfway through 220 ms easeOutCubic -> fast bloom
        expect(ctrl.snapshot.arCalmFactor, lessThan(0.25));
        expect(ctrl.snapshot.slowdownBarScale, greaterThan(0.85));
        ctrl.step(s, 0.12); // >= 220 ms -> full 1.0
        expect(ctrl.snapshot.arCalmFactor, closeTo(0.0, 1e-4));
        expect(ctrl.snapshot.pathFillScale, closeTo(1.0, 1e-4));
        expect(ctrl.snapshot.slowdownBarScale, closeTo(1.0, 1e-4));
      }

      // 2. Closing lead TTC < 3.0 s
      {
        final ctrl = AdaptiveArController()..forceCalmForDemo();
        final s = _calmHighwayState();
        s.leadOne = {'status': true, 'dRel': 18.0, 'yRel': 0.0, 'vRel': -8.0}; // TTC = 2.25 s
        ctrl.step(s, 0.23);
        expect(ctrl.snapshot.arCalmFactor, closeTo(0.0, 1e-4));
        expect(ctrl.snapshot.leadCradleScale, closeTo(1.0, 1e-4));
      }

      // 3. Rivian BSM 0x1350 occupied
      {
        final ctrl = AdaptiveArController()..forceCalmForDemo();
        final s = _calmHighwayState()..leftBlindspot = true;
        ctrl.step(s, 0.23);
        expect(ctrl.snapshot.arCalmFactor, closeTo(0.0, 1e-4));
        expect(ctrl.snapshot.bsmArcScale, closeTo(1.0, 1e-4));
      }

      // 4. Steering lag >= 15 deg
      {
        final ctrl = AdaptiveArController()..forceCalmForDemo();
        final s = _calmHighwayState()
          ..steeringAngleDeg = 10.0
          ..desiredSteerDeg = 27.0
          ..desiredSteerDegSeen = true;
        ctrl.step(s, 0.23);
        expect(ctrl.snapshot.arCalmFactor, closeTo(0.0, 1e-4));
        expect(ctrl.snapshot.pathFillScale, closeTo(1.0, 1e-4));
      }
    });

    test('Night Stealth hard alpha ceilings enforced', () {
      expect(
        clampStealthAlpha(0.50, kStealthCapPathFill, nightStealth: true),
        closeTo(0.08, 1e-6),
      );
      expect(
        clampStealthAlpha(0.75, kStealthCapChevrons, nightStealth: true),
        closeTo(0.18, 1e-6),
      );
      expect(
        clampStealthAlpha(0.90, kStealthCapFloorBar, nightStealth: true),
        closeTo(0.45, 1e-6),
      );
      expect(
        clampStealthAlpha(0.95, kStealthCapBsmConflict, nightStealth: true),
        closeTo(0.60, 1e-6),
      );
      // Day mode passes through unclamped up to 1.0
      expect(
        clampStealthAlpha(0.90, kStealthCapFloorBar, nightStealth: false),
        closeTo(0.90, 1e-6),
      );
    });

    test('Adaptive AR disabled returns Full AR (1.0 everywhere)', () {
      final ctrl = AdaptiveArController()..forceCalmForDemo();
      final s = _calmHighwayState();
      final snap = ctrl.step(s, 0.1, enabled: false);
      expect(snap.arCalmFactor, 0.0);
      expect(snap.pathFillScale, 1.0);
      expect(snap.chevronScale, 1.0);
      expect(snap.chromeOpacity, 1.0);
    });
  });

  group('Directional Stereo Micro-Chimes synth & engine', () {
    test('Synthesized WAVs have valid 16-bit 44.1 kHz stereo RIFF/WAVE headers and accurate L/R pan RMS', () {
      for (final cue in StereoChimeCue.values) {
        final wavL = StereoChimeSynth.synthesizeWav(cue, StereoChimeSide.left);
        final wavR = StereoChimeSynth.synthesizeWav(cue, StereoChimeSide.right);
        final wavC = StereoChimeSynth.synthesizeWav(cue, StereoChimeSide.center);

        // RIFF / WAVE header checks
        expect(String.fromCharCodes(wavL.sublist(0, 4)), 'RIFF');
        expect(String.fromCharCodes(wavL.sublist(8, 12)), 'WAVE');
        final bd = ByteData.sublistView(wavL);
        expect(bd.getUint16(20, Endian.little), 1); // PCM
        expect(bd.getUint16(22, Endian.little), 2); // Stereo
        expect(bd.getUint32(24, Endian.little), 44100);
        expect(bd.getUint16(34, Endian.little), 16);

        // Directional pan RMS verification
        final (lOnLeft, rOnLeft) = StereoChimeSynth.measureStereoRms(wavL);
        final (lOnRight, rOnRight) = StereoChimeSynth.measureStereoRms(wavR);
        final (lOnCenter, rOnCenter) = StereoChimeSynth.measureStereoRms(wavC);

        expect(lOnLeft, greaterThan(rOnLeft * 2.5));
        expect(rOnRight, greaterThan(lOnRight * 2.5));
        expect((lOnCenter - rOnCenter).abs(), lessThan(1e-4));

        // Verify exact pan ratio matches spec gains
        final (gainL, gainR) = StereoChimeSynth.panGains(cue, StereoChimeSide.left);
        expect(rOnLeft / lOnLeft, closeTo(gainR / gainL, 0.02));
      }

      // Verify peak dBFS targets (-14, -12, -9 dBFS)
      double peakOf(Uint8List wav) {
        final bd = ByteData.sublistView(wav);
        var maxSample = 0;
        for (var off = 44; off < wav.length; off += 2) {
          final v = bd.getInt16(off, Endian.little).abs();
          if (v > maxSample) maxSample = v;
        }
        return maxSample / 32767.0;
      }

      expect(
        peakOf(StereoChimeSynth.synthesizeWav(StereoChimeCue.blinkerConfirm, StereoChimeSide.left)),
        closeTo(pow(10.0, -14.0 / 20.0), 0.015),
      );
      expect(
        peakOf(StereoChimeSynth.synthesizeWav(StereoChimeCue.steerLag, StereoChimeSide.left)),
        closeTo(pow(10.0, -12.0 / 20.0), 0.015),
      );
      expect(
        peakOf(StereoChimeSynth.synthesizeWav(StereoChimeCue.bsmConflict, StereoChimeSide.left)),
        closeTo(pow(10.0, -9.0 / 20.0), 0.015),
      );
    });

    test('Edge triggers, sustain, cooldowns, priority, vEgo gate, and Night Stealth Safety-Only rule', () {
      final player = _RecordingChimePlayer();
      final engine = StereoChimeEngine(player: player);
      var now = DateTime.utc(2026, 12, 30, 5, 0, 0);

      // 1. Hard rule: vEgo < 0.5 m/s never plays automatically
      final parked = _calmHighwayState()
        ..vEgo = 0.2
        ..leftBlinker = true
        ..leftBlindspot = true;
      expect(
        engine.evaluate(parked, dt: 0.05, mode: ChimeMode.stereo, nightStealth: false, now: now),
        isNull,
      );
      expect(player.played, isEmpty);

      // Explicit Demo preview bypasses vEgo < 0.5 m/s gate
      final prev = engine.preview(
        StereoChimeCue.blinkerConfirm,
        StereoChimeSide.right,
        mode: ChimeMode.stereo,
        nightStealth: false,
        now: now,
      );
      expect(prev?.cue, StereoChimeCue.blinkerConfirm);
      expect(player.played.length, 1);

      // 2. Priority: simultaneous BSM conflict + awaitingConfirm -> BSM wins, no stacking
      engine.reset();
      player.played.clear();
      now = now.add(const Duration(seconds: 10));
      final both = _calmHighwayState()
        ..leftBlinker = true
        ..leftBlindspot = true;
      both.navGuided.awaitingConfirm = true;
      both.navGuided.maneuverDirection = NavManeuverDirection.right;

      final f1 = engine.evaluate(both, dt: 0.05, mode: ChimeMode.stereo, nightStealth: false, now: now);
      expect(f1?.cue, StereoChimeCue.bsmConflict);
      expect(f1?.side, StereoChimeSide.left);
      expect(player.played.length, 1);

      // Cooldown check for BSM conflict (2.5 s)
      both.leftBlinker = false;
      engine.evaluate(both, dt: 0.05, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(milliseconds: 500)));
      both.leftBlinker = true;
      // Only 1.0 s elapsed -> blocked by 2.5 s cooldown
      expect(
        engine.evaluate(both, dt: 0.05, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(seconds: 1))),
        isNull,
      );
      // Reset edge and try after 2.6 s -> fires
      both.leftBlinker = false;
      engine.evaluate(both, dt: 0.05, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(milliseconds: 2550)));
      both.leftBlinker = true;
      final f2 = engine.evaluate(both, dt: 0.05, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(milliseconds: 2600)));
      expect(f2?.cue, StereoChimeCue.bsmConflict);

      // 3. Steer lag >= 15 deg requires 350 ms continuous sustain, cooldown 4.0 s
      engine.reset();
      player.played.clear();
      now = now.add(const Duration(seconds: 10));
      final lag = _calmHighwayState()
        ..steeringAngleDeg = 10.0
        ..desiredSteerDeg = 28.0
        ..desiredSteerDegSeen = true;
      // 300 ms -> not yet
      expect(engine.evaluate(lag, dt: 0.30, mode: ChimeMode.stereo, nightStealth: false, now: now), isNull);
      // +60 ms -> 360 ms >= 350 ms -> fires Left (positive signed lag)
      final fLag = engine.evaluate(lag, dt: 0.06, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(milliseconds: 60)));
      expect(fLag?.cue, StereoChimeCue.steerLag);
      expect(fLag?.side, StereoChimeSide.left);
      // 2.0 s later -> still within 4.0 s cooldown
      expect(engine.evaluate(lag, dt: 0.40, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(seconds: 2))), isNull);
      // 4.2 s later -> fires again
      final fLag2 = engine.evaluate(lag, dt: 0.40, mode: ChimeMode.stereo, nightStealth: false, now: now.add(const Duration(milliseconds: 4200)));
      expect(fLag2?.cue, StereoChimeCue.steerLag);

      // 4. Night Stealth automatically honors Safety Only when mode == Stereo
      engine.reset();
      player.played.clear();
      now = now.add(const Duration(seconds: 10));
      final confirm = _calmHighwayState();
      confirm.navGuided.awaitingConfirm = true;
      confirm.navGuided.maneuverDirection = NavManeuverDirection.right;
      // Suppressed in Night Stealth (Safety Only)
      expect(
        engine.evaluate(confirm, dt: 0.05, mode: ChimeMode.stereo, nightStealth: true, now: now),
        isNull,
      );
      // But BSM conflict still fires in Night Stealth!
      confirm.rightBlinker = true;
      confirm.rightBlindspot = true;
      final fBsmNight = engine.evaluate(confirm, dt: 0.05, mode: ChimeMode.stereo, nightStealth: true, now: now.add(const Duration(milliseconds: 100)));
      expect(fBsmNight?.cue, StereoChimeCue.bsmConflict);
      expect(fBsmNight?.side, StereoChimeSide.right);

      // Muted suppresses everything
      engine.reset();
      final fMuted = engine.evaluate(confirm, dt: 0.05, mode: ChimeMode.muted, nightStealth: false, now: now.add(const Duration(seconds: 5)));
      expect(fMuted, isNull);
    });
  });

  group('Quick-Dock & Demo Mode widgets', () {
    testWidgets('Quick-Dock exposes Adaptive AR toggle and 3-state Chimes cycle, plus Demo Mode triggers', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const MaterialApp(home: DemoModeScreen()));
      await tester.pump();

      // Open Quick-Control Dock and let AnimatedSize finish expanding
      await tester.tap(find.byKey(const Key('toggle-quick-dock')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Adaptive AR pill defaults to On -> toggles to Full AR
      expect(find.byKey(const Key('dock-adaptive-ar')), findsOneWidget);
      expect(find.text('Adaptive AR'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-adaptive-ar')));
      await tester.pump();
      expect(find.text('Full AR'), findsOneWidget);

      // Chimes 3-state cycle: Stereo -> Safety Only -> Muted -> Stereo
      expect(find.text('Stereo'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-chimes')));
      await tester.pump();
      expect(find.text('Safety Only'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-chimes')));
      await tester.pump();
      expect(find.text('Muted'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dock-chimes')));
      await tester.pump();
      expect(find.text('Stereo'), findsOneWidget);

      // Demo Mode triggers exist and respond cleanly
      expect(find.byKey(const Key('demo-calm-ar')), findsOneWidget);
      expect(find.byKey(const Key('demo-steer-lag')), findsOneWidget);
      expect(find.byKey(const Key('demo-chime-signal')), findsOneWidget);
      expect(find.byKey(const Key('demo-chime-steer-lag')), findsOneWidget);
      expect(find.byKey(const Key('demo-chime-bsm')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('demo-calm-ar')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('demo-calm-ar')));
      await tester.pump();
      expect(find.text('Calm 25% ✓'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('demo-chime-bsm')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('demo-chime-bsm')));
      await tester.pump();
    });
  });
}
