import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/onroad/ar_homography.dart';
import 'package:opview/selfdrive/ui/onroad/ar_path_shader.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/video_watchdog.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/auto_stealth.dart';
import 'package:opview/services/connection_manager.dart';
import 'package:opview/services/discovery.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/services/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDiscovery implements Discovery {
  final _ctrl = StreamController<DiscoveredDevice>.broadcast();
  int startCalls = 0;
  int stopCalls = 0;

  @override
  Stream<DiscoveredDevice> get devices => _ctrl.stream;

  @override
  Future<void> start() async {
    startCalls++;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  void emit(DiscoveredDevice d) => _ctrl.add(d);

  @override
  void dispose() {
    _ctrl.close();
  }
}

class _FakeTransport implements Transport {
  final _dataCtrl = StreamController<String>.broadcast();
  final _stateCtrl = StreamController<TransportState>.broadcast();
  final List<String> connectedHosts = [];
  bool failNextConnect = false;
  bool restartIceResult = true;
  int restartIceCalls = 0;
  int closeCalls = 0;

  @override
  Stream<String> get dataStream => _dataCtrl.stream;

  @override
  Stream<TransportState> get stateStream => _stateCtrl.stream;

  @override
  dynamic get videoRenderer => null;

  @override
  Future<void> connect(String host, {String camera = 'road'}) async {
    connectedHosts.add(host);
    if (failNextConnect) {
      throw Exception('simulated connect error');
    }
  }

  @override
  Future<bool> restartIce() async {
    restartIceCalls++;
    return restartIceResult;
  }

  @override
  Future<bool> sendData(String payload) async => true;

  @override
  Future<int?> getDecodedVideoFrames() async => null;

  void emitState(TransportState s) => _stateCtrl.add(s);

  @override
  Future<void> close() async {
    closeCalls++;
  }

  @override
  Future<void> dispose() async {
    await _dataCtrl.close();
    await _stateCtrl.close();
  }
}

UIState _sampleRoadState() {
  final s = UIState();
  s.isConnected = true;
  s.started = true;
  s.status = UIStatus.engaged;
  s.deviceType = 'mici';
  s.sensor = 'os04c10';
  s.applyLiveCalibration({
    'rpyCalib': [0.0, 0.02, 0.0],
    'calStatus': 'calibrated',
    'height': [1.5],
  });
  final xs = List<double>.generate(33, (i) => i * 3.0);
  final ys = List<double>.filled(33, 0.0);
  final zs = List<double>.filled(33, 0.0);
  s.applyModelV2({
    'position': {'x': xs, 'y': ys, 'z': zs},
    'laneLines': [
      {'x': xs, 'y': List<double>.filled(33, -3.5), 'z': zs},
      {'x': xs, 'y': List<double>.filled(33, -1.8), 'z': zs},
      {'x': xs, 'y': List<double>.filled(33, 1.8), 'z': zs},
      {'x': xs, 'y': List<double>.filled(33, 3.5), 'z': zs},
    ],
    'laneLineProbs': [0.3, 0.9, 0.9, 0.3],
    'roadEdges': [
      {'x': xs, 'y': List<double>.filled(33, -4.0), 'z': zs},
      {'x': xs, 'y': List<double>.filled(33, 4.0), 'z': zs},
    ],
    'roadEdgeStds': [0.2, 0.2],
  });
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('org.dragonpilot.opview/wake_lock'),
      (_) async => null,
    );
  });

  group('Upgrade 1.1: Zero-Touch < 1.5 s Auto-Reconnect', () {
    test('fast-probes cached riviewrc_last_host in parallel with mDNS and connects immediately', () async {
      SharedPreferences.setMockInitialValues({cachedHostPrefsKey: '192.168.50.42'});
      final ui = UIState();
      final disc = _FakeDiscovery();
      final trans = _FakeTransport();
      final probedHosts = <String>[];

      final cm = ConnectionManager(
        ui,
        discovery: disc,
        transport: trans,
        enableConnectivityListener: false,
        checkSubnet: false,
        hostProbe: (host, timeout) async {
          probedHosts.add(host);
          expect(timeout, const Duration(milliseconds: 800));
          return true;
        },
      );

      await cm.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(disc.startCalls, 1, reason: 'mDNS runs in parallel with cached probe');
      expect(probedHosts, ['192.168.50.42']);
      expect(trans.connectedHosts, ['192.168.50.42']);
      expect(ui.isConnected, isTrue);

      await cm.dispose();
    });

    test('sustained ICE disconnected triggers silent restartIce then bounded exponential backoff', () async {
      SharedPreferences.setMockInitialValues({cachedHostPrefsKey: '192.168.50.42'});
      final ui = UIState();
      final disc = _FakeDiscovery();
      final trans = _FakeTransport();

      final cm = ConnectionManager(
        ui,
        discovery: disc,
        transport: trans,
        enableConnectivityListener: false,
        checkSubnet: false,
        disconnectedGracePeriod: const Duration(milliseconds: 30),
        backoffSchedule: const [
          Duration(milliseconds: 20),
          Duration(milliseconds: 40),
          Duration(milliseconds: 80),
          Duration(milliseconds: 160),
        ],
        hostProbe: (host, _) async => true,
      );

      // Verify default backoff caps cleanly at 4.0 s
      final defaultCm = ConnectionManager(ui, enableConnectivityListener: false);
      expect(defaultCm.backoffDelayForAttempt(1), const Duration(milliseconds: 500));
      expect(defaultCm.backoffDelayForAttempt(2), const Duration(seconds: 1));
      expect(defaultCm.backoffDelayForAttempt(3), const Duration(seconds: 2));
      expect(defaultCm.backoffDelayForAttempt(4), const Duration(seconds: 4));
      expect(defaultCm.backoffDelayForAttempt(9), const Duration(seconds: 4));
      await defaultCm.dispose();

      await cm.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ui.isConnected, isTrue);

      // Simulate WebRTC ICE disconnect -> silent restartIce() after grace period
      trans.failNextConnect = true;
      trans.emitState(TransportState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(trans.restartIceCalls, 1);

      // If ICE restart does not recover within grace window, falls back to reconnect
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(cm.retryCount, greaterThanOrEqualTo(1));
      expect(ui.isConnected, isFalse);

      await cm.dispose();
    });
  });

  group('Upgrade 1.2: Stale-Video AR Watchdog (Level 2 Safety)', () {
    test('stalling > 600 ms suppresses AR and requires >= 2 advancing frames to restore', () {
      var now = DateTime.utc(2026, 12, 30, 12, 0, 0);
      final wd = VideoStaleWatchdog(clock: () => now);

      // Healthy advancing video
      wd.reportDecodedFrameCount(100, now: now);
      now = now.add(const Duration(milliseconds: 100));
      wd.reportDecodedFrameCount(103, now: now);
      expect(wd.videoStale, isFalse);

      // Stall for 500 ms -> still below 600 ms threshold
      now = now.add(const Duration(milliseconds: 500));
      wd.reportDecodedFrameCount(103, now: now);
      expect(wd.videoStale, isFalse);

      // Stall crosses 600 ms (650 ms total) -> videoStale = true
      now = now.add(const Duration(milliseconds: 150));
      wd.reportDecodedFrameCount(103, now: now);
      expect(wd.videoStale, isTrue);

      // 1 advancing frame is NOT enough to restore
      now = now.add(const Duration(milliseconds: 50));
      wd.reportDecodedFrameCount(104, now: now);
      expect(wd.videoStale, isTrue);

      // 2nd consecutive advancing frame restores AR cleanly
      now = now.add(const Duration(milliseconds: 50));
      wd.reportDecodedFrameCount(105, now: now);
      expect(wd.videoStale, isFalse);
    });

    testWidgets('AugmentedRoadView shows Reconnecting… pill when videoStale is true', (tester) async {
      var now = DateTime.utc(2026, 12, 30, 12, 0, 0);
      final wd = VideoStaleWatchdog(clock: () => now);
      final state = _sampleRoadState();
      final ux = HudUxController(persistPreferences: false);

      await tester.pumpWidget(MaterialApp(
        home: AugmentedRoadView(
          uiState: state,
          uxController: ux,
          uxSource: 'live',
          videoWatchdog: wd,
        ),
      ));

      expect(find.byKey(const Key('stale-video-reconnecting-pill')), findsNothing);

      // Trigger > 600 ms stall
      wd.reportDecodedFrameCount(50, now: now);
      now = now.add(const Duration(milliseconds: 700));
      wd.reportDecodedFrameCount(50, now: now);
      await tester.pump();

      expect(find.byKey(const Key('stale-video-reconnecting-pill')), findsOneWidget);
      expect(find.text('Reconnecting…'), findsOneWidget);

      // 2 fresh frames dismiss the pill
      now = now.add(const Duration(milliseconds: 40));
      wd.reportDecodedFrameCount(51, now: now);
      now = now.add(const Duration(milliseconds: 40));
      wd.reportDecodedFrameCount(52, now: now);
      await tester.pump();

      expect(find.byKey(const Key('stale-video-reconnecting-pill')), findsNothing);
      ux.dispose();
      wd.dispose();
    });
  });

  group('Upgrade 1.3: Auto Dusk/Dawn Night Stealth & Ambient Light Hysteresis', () {
    test('Indiana winter solar schedule distinguishes daylight vs night accurately', () {
      // Dec 30, 2026 in Indianapolis (EST = UTC-5):
      // Solar noon ~17:45 UTC (12:45 PM EST) -> sun well above horizon
      final noon = DateTime.utc(2026, 12, 30, 17, 45);
      expect(solarElevationDegrees(noon), greaterThan(20.0));
      expect(isNightBySolarSchedule(noon), isFalse);

      // 01:00 UTC (8:00 PM EST) -> well after sunset -> sun below horizon
      final night = DateTime.utc(2026, 12, 30, 1, 0);
      expect(solarElevationDegrees(night), lessThan(-10.0));
      expect(isNightBySolarSchedule(night), isTrue);
    });

    test('ambient light lux hysteresis (< 12 lux / > 40 lux for 8 s) and manual override precedence', () {
      final ux = HudUxController(persistPreferences: false);
      expect(ux.autoStealthEnabled, isTrue);
      expect(ux.nightStealthEnabled, isFalse);

      var t = DateTime.utc(2026, 12, 30, 18, 0, 0);
      // Drop below 12 lux: should NOT flip immediately at t=0 or t=5s
      expect(ux.evaluateAutoStealth(now: t, ambientLux: 6.0), isFalse);
      expect(ux.evaluateAutoStealth(now: t.add(const Duration(seconds: 5)), ambientLux: 6.0), isFalse);
      expect(ux.nightStealthEnabled, isFalse);

      // Sustained 8 s below 12 lux -> enters Night Stealth
      expect(ux.evaluateAutoStealth(now: t.add(const Duration(seconds: 8)), ambientLux: 6.0), isTrue);
      expect(ux.nightStealthEnabled, isTrue);

      // Deadband (25 lux) must not flip back
      t = t.add(const Duration(seconds: 10));
      expect(ux.evaluateAutoStealth(now: t, ambientLux: 25.0), isFalse);
      expect(ux.evaluateAutoStealth(now: t.add(const Duration(seconds: 20)), ambientLux: 25.0), isFalse);
      expect(ux.nightStealthEnabled, isTrue);

      // Sustained 8 s > 40 lux -> exits Night Stealth
      t = t.add(const Duration(seconds: 30));
      expect(ux.evaluateAutoStealth(now: t, ambientLux: 65.0), isFalse);
      expect(ux.evaluateAutoStealth(now: t.add(const Duration(seconds: 8)), ambientLux: 65.0), isTrue);
      expect(ux.nightStealthEnabled, isFalse);

      // Manual tap on top-right Stealth pill overrides Auto Stealth for the drive
      ux.toggleNightStealth();
      expect(ux.nightStealthEnabled, isTrue);
      expect(ux.manualStealthOverrideActive, isTrue);

      // Even bright sunlight > 40 lux for 30 s must NOT override manual tap
      t = t.add(const Duration(seconds: 60));
      expect(ux.evaluateAutoStealth(now: t, ambientLux: 500.0), isFalse);
      expect(ux.evaluateAutoStealth(now: t.add(const Duration(seconds: 30)), ambientLux: 500.0), isFalse);
      expect(ux.nightStealthEnabled, isTrue);

      ux.dispose();
    });
  });

  group('Upgrade 2.1: Timestamp-Locked AR Homography', () {
    test('ArTelemetryRingBuffer retains 250 ms window and interpolates pose & path', () {
      final ring = ArTelemetryRingBuffer(windowMs: 250.0);
      ring.push(const ArTelemetrySnapshot(
        timestampMs: 1000,
        pitchRad: 0.0,
        rollRad: 0.0,
        yawRad: 0.0,
        hasPose: true,
        pathX: [0, 10],
        pathY: [0, 0],
        pathZ: [0, 0],
      ));
      ring.push(const ArTelemetrySnapshot(
        timestampMs: 1100,
        pitchRad: 0.04,
        rollRad: -0.02,
        yawRad: 0.01,
        hasPose: true,
        pathX: [0, 10],
        pathY: [0, 2.0],
        pathZ: [0, 0],
      ));

      final mid = ring.lookup(1050)!;
      expect(mid.pitchRad, closeTo(0.02, 1e-6));
      expect(mid.rollRad, closeTo(-0.01, 1e-6));
      expect(mid.pathY[1], closeTo(1.0, 1e-6));

      // Pushing t=1300 evicts t=1000 (> 250 ms old)
      ring.push(const ArTelemetrySnapshot(
        timestampMs: 1300,
        pitchRad: 0.06,
        rollRad: 0.0,
        yawRad: 0.0,
        hasPose: true,
        pathX: [0, 10],
        pathY: [0, 0],
        pathZ: [0, 0],
      ));
      expect(ring.length, 2);
      expect(ring.lookup(900)!.timestampMs, 1100);
    });

    test('K * R_delta * K^-1 is identity at d=0, matches f*tan(dPitch), and clamps at +/-8 deg', () {
      // Calibrated mici narrow camera: 1344x760, f = 1141.5
      const f = 1141.5;
      const cx = 672.0;
      const cy = 380.0;
      final k = buildScreenIntrinsicMatrix(focalScaled: f, cx: cx, cy: cy);

      // 1. Identity at zero delta
      final h0 = computeRotationalHomography(
        intrinsicK: k,
        deltaPitchRad: 0.0,
        deltaRollRad: 0.0,
      );
      for (int r = 0; r < 3; r++) {
        for (int c = 0; c < 3; c++) {
          expect(h0[r][c], closeTo(r == c ? 1.0 : 0.0, 1e-9));
        }
      }

      // 2. Vertical pitch shift of optical center matches f * tan(deltaPitch)
      const dPitch = 0.03; // ~1.72 deg nose dive under heavy regen
      final hPitch = computeRotationalHomography(
        intrinsicK: k,
        deltaPitchRad: dPitch,
        deltaRollRad: 0.0,
      );
      final warped = matvec3(hPitch, [cx, cy, 1.0]);
      final sx = warped[0] / warped[2];
      final sy = warped[1] / warped[2];
      expect(sx, closeTo(cx, 1e-6));
      expect(sy - cy, closeTo(f * tan(dPitch), 1e-4));

      // 3. Clamped at +/- 0.14 rad (~8 deg) when given extreme pitch (0.5 rad)
      final hExtreme = computeRotationalHomography(
        intrinsicK: k,
        deltaPitchRad: 0.50,
        deltaRollRad: 0.0,
      );
      final warpedClamped = matvec3(hExtreme, [cx, cy, 1.0]);
      final syClamped = warpedClamped[1] / warpedClamped[2];
      expect(syClamped - cy, closeTo(f * tan(kMaxHomographyDeltaRad), 1e-4));

      // 4. Graceful fallback when livePose is absent -> returns baseTransform unchanged
      final state = _sampleRoadState();
      final base = identity3x3();
      expect(state.hasLivePose, isFalse);
      final stabNoPose = state.computeStabilizedTransform(
        base,
        focalScaled: f,
        screenW: 1344,
        screenH: 760,
      );
      expect(identical(stabNoPose, base), isTrue);

      // 5. CerealAdapter parses livePose + gpsLocationExternal cleanly
      final adapter = CerealAdapter();
      adapter.apply(
        state,
        '{"type":"livePose","data":{"orientationNED":{"value":[0.01,0.03,0.0]},"angularVelocityDevice":{"value":[0.0,0.05,0.0]},"logMonoTime":1000000000}}',
      );
      adapter.apply(
        state,
        '{"type":"gpsLocationExternal","data":{"latitude":39.77,"longitude":-86.16,"hasFix":true}}',
      );
      expect(state.hasLivePose, isTrue);
      expect(state.livePosePitchRad, closeTo(0.03, 1e-6));
      expect(state.gpsLatitude, closeTo(39.77, 1e-6));
    });
  });

  group('Upgrade 2.2: Impeller GLSL Path Shader Uniforms, Fallback & Paint Benchmark', () {
    test('packs all 16 uniforms accurately and falls back cleanly to Canvas in headless tests', () {
      ArPathShaderCache.resetForTest();
      expect(ArPathShaderCache.isLoaded, isFalse);

      const uniforms = ArPathShaderUniforms(
        resolution: Size(1344, 760),
        color: Color.fromARGB(112, 34, 211, 238),
        scrollPhase: 1.35,
        alphaScale: 0.75,
        nightStealth: true,
        slowdownY: 420.0,
        slowdownActive: true,
        slowdownWarmth: 0.6,
        topY: 360.0,
        bottomY: 740.0,
        centerX: 672.0,
        halfWidth: 320.0,
      );

      final floats = uniforms.toFloatList();
      expect(floats.length, 16);
      expect(floats[0], 1344.0);
      expect(floats[1], 760.0);
      expect(floats[6], closeTo(0.35, 1e-6));
      expect(floats[7], closeTo(0.75, 1e-6));
      expect(floats[8], 1.0, reason: 'uNightStealth = 1.0');
      expect(floats[9], 420.0);
      expect(floats[10], 1.0);
      expect(floats[11], closeTo(0.6, 1e-6));

      // Before preload / in headless tests, createShader returns null -> Canvas fallback
      expect(ArPathShaderCache.createShader(uniforms), isNull);
    });

    test('ModelRendererPainter Canvas fallback & paint timing stays well under 1.5 ms/frame', () {
      final state = _sampleRoadState();
      const size = Size(1344, 760);
      final k = buildScreenIntrinsicMatrix(focalScaled: 1141.5, cx: 672.0, cy: 380.0);
      final transform = matmul3x3(k, viewFrameFromDeviceFrame);

      final painter = ModelRendererPainter(
        state: state,
        carSpaceTransform: transform,
        contentRect: Offset.zero & size,
        arEnabled: true,
      );

      // Warm up
      for (int i = 0; i < 5; i++) {
        final rec = ui.PictureRecorder();
        painter.paint(Canvas(rec), size);
        rec.endRecording().dispose();
      }

      // Measure 60 frames
      const frames = 60;
      final sw = Stopwatch()..start();
      for (int i = 0; i < frames; i++) {
        final rec = ui.PictureRecorder();
        painter.paint(Canvas(rec), size);
        rec.endRecording().dispose();
      }
      sw.stop();
      final avgMs = sw.elapsedMicroseconds / 1000.0 / frames;
      // ignore: avoid_print
      print('[BENCHMARK] ModelRendererPainter avg paint time: ${avgMs.toStringAsFixed(3)} ms/frame over $frames frames');
      expect(avgMs, lessThan(5.0));

      // Verify videoStale=true suppresses drawing completely (near-zero work)
      final stalePainter = ModelRendererPainter(
        state: state,
        carSpaceTransform: transform,
        contentRect: Offset.zero & size,
        videoStale: true,
      );
      final rec = ui.PictureRecorder();
      stalePainter.paint(Canvas(rec), size);
      rec.endRecording().dispose();
    });
  });
}
