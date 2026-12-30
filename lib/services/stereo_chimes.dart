// Directional L/R Stereo Micro-Chimes for RiViewRC.
//
// Synthesizes warm, Rivian-grade 16-bit 44.1 kHz stereo PCM WAV chimes in pure
// Dart (zero third-party audio plugins) and plays them over a lightweight
// native platform channel (AudioTrack + AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK on
// Android; AVAudioPlayer + mixWithOthers/duckOthers on iOS).
//
// Hard rules:
// - Never plays automatically when vEgo < 0.5 m/s (Demo preview bypasses).
// - Never stacks two chimes simultaneously.
// - Priority: BSM Conflict > Steering Lag > Blinker-Confirm.
// - Zero toast/popup on chime fire.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

/// 3-state Quick-Dock chime preference.
enum ChimeMode {
  /// All 3 directional stereo micro-chimes active (in Night Stealth, degrades
  /// automatically to Safety Only).
  stereo,

  /// Only safety-critical chimes: BSM Conflict + Steering Lag.
  safetyOnly,

  /// All chimes muted.
  muted,
}

extension ChimeModeLabel on ChimeMode {
  String get label => switch (this) {
        ChimeMode.stereo => 'Stereo',
        ChimeMode.safetyOnly => 'Safety Only',
        ChimeMode.muted => 'Muted',
      };

  ChimeMode get next => switch (this) {
        ChimeMode.stereo => ChimeMode.safetyOnly,
        ChimeMode.safetyOnly => ChimeMode.muted,
        ChimeMode.muted => ChimeMode.stereo,
      };
}

/// The three directional stereo micro-chime cues.
enum StereoChimeCue {
  /// Blinker-confirm armed (Signal <- / ->). Priority 1.
  blinkerConfirm,

  /// Roundabout / tight-turn steering lag >= 15 deg for 350 ms. Priority 2.
  steerLag,

  /// Blinker + occupied BSM conflict. Priority 3 (highest).
  bsmConflict,
}

extension StereoChimeCueMeta on StereoChimeCue {
  int get priority => switch (this) {
        StereoChimeCue.blinkerConfirm => 1,
        StereoChimeCue.steerLag => 2,
        StereoChimeCue.bsmConflict => 3,
      };

  Duration get duration => switch (this) {
        StereoChimeCue.blinkerConfirm => const Duration(milliseconds: 110),
        StereoChimeCue.steerLag => const Duration(milliseconds: 160),
        StereoChimeCue.bsmConflict => const Duration(milliseconds: 175),
      };

  Duration get cooldown => switch (this) {
        StereoChimeCue.blinkerConfirm => const Duration(milliseconds: 8000),
        StereoChimeCue.steerLag => const Duration(milliseconds: 4000),
        StereoChimeCue.bsmConflict => const Duration(milliseconds: 2500),
      };

  bool get isSafetyCue =>
      this == StereoChimeCue.bsmConflict || this == StereoChimeCue.steerLag;
}

/// Spatial L/R pan side.
enum StereoChimeSide { left, right, center }

/// Pure-Dart 16-bit 44.1 kHz stereo PCM WAV synthesizer.
class StereoChimeSynth {
  static const int sampleRate = 44100;
  static const int numChannels = 2;
  static const int bitsPerSample = 16;

  static final Map<(StereoChimeCue, StereoChimeSide), Uint8List> _cache = {};

  /// Return cached or newly synthesized 16-bit stereo WAV bytes for [cue]/[side].
  static Uint8List wavFor(StereoChimeCue cue, StereoChimeSide side) {
    return _cache.putIfAbsent((cue, side), () => synthesizeWav(cue, side));
  }

  /// Synthesize a 16-bit 44.1 kHz stereo PCM RIFF/WAVE payload.
  static Uint8List synthesizeWav(StereoChimeCue cue, StereoChimeSide side) {
    final (mono, peakLinear) = switch (cue) {
      StereoChimeCue.blinkerConfirm => _synthBlinkerConfirm(),
      StereoChimeCue.steerLag => _synthSteerLag(),
      StereoChimeCue.bsmConflict => _synthBsmConflict(),
    };
    final (gainL, gainR) = panGains(cue, side);
    return _encodeStereoWav(mono, gainL: gainL, gainR: gainR, peakLinear: peakLinear);
  }

  /// Exact directional L/R pan gains per Tesla FSD Design Lead spec.
  static (double left, double right) panGains(
    StereoChimeCue cue,
    StereoChimeSide side,
  ) {
    return switch (cue) {
      StereoChimeCue.blinkerConfirm => switch (side) {
          StereoChimeSide.left => (1.0, 0.22),
          StereoChimeSide.right => (0.22, 1.0),
          StereoChimeSide.center => (0.75, 0.75),
        },
      StereoChimeCue.steerLag => switch (side) {
          StereoChimeSide.left => (0.95, 0.30),
          StereoChimeSide.right => (0.30, 0.95),
          StereoChimeSide.center => (0.75, 0.75),
        },
      StereoChimeCue.bsmConflict => switch (side) {
          StereoChimeSide.left => (1.0, 0.12),
          StereoChimeSide.right => (0.12, 1.0),
          StereoChimeSide.center => (0.75, 0.75),
        },
    };
  }

  /// Cue 1: 587.3 Hz (D5) + 880 Hz (A5) at -9 dB, 110 ms, 8 ms attack,
  /// exponential decay, peak -14 dBFS.
  static (Float64List, double) _synthBlinkerConfirm() {
    const durS = 0.110;
    const attackS = 0.008;
    const f1 = 587.3;
    const f2 = 880.0;
    final a2 = pow(10.0, -9.0 / 20.0).toDouble();
    final peak = pow(10.0, -14.0 / 20.0).toDouble();

    final n = (sampleRate * durS).round();
    final samples = Float64List(n);
    var maxAbs = 0.0;
    for (var i = 0; i < n; i++) {
      final t = i / sampleRate;
      final env = t < attackS
          ? 0.5 * (1.0 - cos(pi * t / attackS))
          : exp(-(t - attackS) / 0.032) *
              (t > durS - 0.006 ? (durS - t) / 0.006 : 1.0);
      final v = env * (sin(2 * pi * f1 * t) + a2 * sin(2 * pi * f2 * t));
      samples[i] = v;
      if (v.abs() > maxAbs) maxAbs = v.abs();
    }
    if (maxAbs > 0) {
      for (var i = 0; i < n; i++) {
        samples[i] /= maxAbs;
      }
    }
    return (samples, peak);
  }

  /// Cue 2: Descending 440 Hz (A4) -> 349.2 Hz (F4) sine-triangle blend
  /// (15% 2nd harmonic), 160 ms, 12 ms attack, smooth release, peak -12 dBFS.
  static (Float64List, double) _synthSteerLag() {
    const durS = 0.160;
    const attackS = 0.012;
    const releaseS = 0.045;
    const fStart = 440.0;
    const fEnd = 349.2;
    final peak = pow(10.0, -12.0 / 20.0).toDouble();

    final n = (sampleRate * durS).round();
    final samples = Float64List(n);
    var phase = 0.0;
    var maxAbs = 0.0;
    for (var i = 0; i < n; i++) {
      final t = i / sampleRate;
      final u = t / durS;
      final freq = fStart + (fEnd - fStart) * u;
      phase += 2 * pi * freq / sampleRate;

      // Smooth sine-triangle blend + 15% 2nd harmonic.
      final sine = sin(phase);
      final tri = (2.0 / pi) * asin(sine);
      final body = 0.70 * sine + 0.30 * tri + 0.15 * sin(2.0 * phase);

      double env = 1.0;
      if (t < attackS) {
        env = 0.5 * (1.0 - cos(pi * t / attackS));
      } else if (t > durS - releaseS) {
        final r = ((durS - t) / releaseS).clamp(0.0, 1.0);
        env = 0.5 * (1.0 - cos(pi * r));
      }
      final v = env * body;
      samples[i] = v;
      if (v.abs() > maxAbs) maxAbs = v.abs();
    }
    if (maxAbs > 0) {
      for (var i = 0; i < n; i++) {
        samples[i] /= maxAbs;
      }
    }
    return (samples, peak);
  }

  /// Cue 3: Two 55 ms pulses separated by 65 ms gap at 311.1 Hz (Eb4) +
  /// 622.2 Hz (-6 dB), 4 ms attack, peak -9 dBFS.
  static (Float64List, double) _synthBsmConflict() {
    const pulseS = 0.055;
    const gapS = 0.065;
    const durS = pulseS + gapS + pulseS; // 175 ms
    const attackS = 0.004;
    const releaseS = 0.006;
    const f1 = 311.1;
    const f2 = 622.2;
    final a2 = pow(10.0, -6.0 / 20.0).toDouble();
    final peak = pow(10.0, -9.0 / 20.0).toDouble();

    final n = (sampleRate * durS).round();
    final samples = Float64List(n);
    var maxAbs = 0.0;
    for (var i = 0; i < n; i++) {
      final t = i / sampleRate;
      double localT = -1.0;
      if (t < pulseS) {
        localT = t;
      } else if (t >= pulseS + gapS && t < durS) {
        localT = t - (pulseS + gapS);
      }
      if (localT < 0) continue;

      double env = 1.0;
      if (localT < attackS) {
        env = 0.5 * (1.0 - cos(pi * localT / attackS));
      } else if (localT > pulseS - releaseS) {
        final r = ((pulseS - localT) / releaseS).clamp(0.0, 1.0);
        env = 0.5 * (1.0 - cos(pi * r));
      }
      final v = env * (sin(2 * pi * f1 * localT) + a2 * sin(2 * pi * f2 * localT));
      samples[i] = v;
      if (v.abs() > maxAbs) maxAbs = v.abs();
    }
    if (maxAbs > 0) {
      for (var i = 0; i < n; i++) {
        samples[i] /= maxAbs;
      }
    }
    return (samples, peak);
  }

  static Uint8List _encodeStereoWav(
    Float64List mono, {
    required double gainL,
    required double gainR,
    required double peakLinear,
  }) {
    final frames = mono.length;
    final dataBytes = frames * numChannels * (bitsPerSample ~/ 8);
    final totalBytes = 44 + dataBytes;
    final buf = ByteData(totalBytes);

    // RIFF header
    buf.setUint8(0, 0x52); // 'R'
    buf.setUint8(1, 0x49); // 'I'
    buf.setUint8(2, 0x46); // 'F'
    buf.setUint8(3, 0x46); // 'F'
    buf.setUint32(4, 36 + dataBytes, Endian.little);
    buf.setUint8(8, 0x57); // 'W'
    buf.setUint8(9, 0x41); // 'A'
    buf.setUint8(10, 0x56); // 'V'
    buf.setUint8(11, 0x45); // 'E'

    // fmt chunk
    buf.setUint8(12, 0x66); // 'f'
    buf.setUint8(13, 0x6D); // 'm'
    buf.setUint8(14, 0x74); // 't'
    buf.setUint8(15, 0x20); // ' '
    buf.setUint32(16, 16, Endian.little); // PCM chunk size
    buf.setUint16(20, 1, Endian.little); // PCM format
    buf.setUint16(22, numChannels, Endian.little);
    buf.setUint32(24, sampleRate, Endian.little);
    buf.setUint32(28, sampleRate * numChannels * 2, Endian.little);
    buf.setUint16(32, numChannels * 2, Endian.little);
    buf.setUint16(34, bitsPerSample, Endian.little);

    // data chunk
    buf.setUint8(36, 0x64); // 'd'
    buf.setUint8(37, 0x61); // 'a'
    buf.setUint8(38, 0x74); // 't'
    buf.setUint8(39, 0x61); // 'a'
    buf.setUint32(40, dataBytes, Endian.little);

    final scaleL = gainL * peakLinear * 32767.0;
    final scaleR = gainR * peakLinear * 32767.0;
    var offset = 44;
    for (var i = 0; i < frames; i++) {
      final s = mono[i];
      final l = (s * scaleL).round().clamp(-32767, 32767);
      final r = (s * scaleR).round().clamp(-32767, 32767);
      buf.setInt16(offset, l, Endian.little);
      buf.setInt16(offset + 2, r, Endian.little);
      offset += 4;
    }
    return buf.buffer.asUint8List();
  }

  /// Compute (rmsLeft, rmsRight) from a 16-bit stereo PCM WAV buffer (for tests).
  static (double rmsL, double rmsR) measureStereoRms(Uint8List wav) {
    if (wav.length < 48) return (0.0, 0.0);
    final bd = ByteData.sublistView(wav);
    final frames = (wav.length - 44) ~/ 4;
    if (frames <= 0) return (0.0, 0.0);
    var sumL = 0.0;
    var sumR = 0.0;
    for (var i = 0; i < frames; i++) {
      final l = bd.getInt16(44 + i * 4, Endian.little) / 32768.0;
      final r = bd.getInt16(46 + i * 4, Endian.little) / 32768.0;
      sumL += l * l;
      sumR += r * r;
    }
    return (sqrt(sumL / frames), sqrt(sumR / frames));
  }
}

/// Abstract audio sink so unit tests can intercept playback cleanly.
abstract class StereoChimePlayer {
  Future<void> playWav(Uint8List wavBytes, {required StereoChimeCue cue, required StereoChimeSide side});
}

/// Native platform-channel player (Android AudioTrack / iOS AVAudioPlayer).
class PlatformStereoChimePlayer implements StereoChimePlayer {
  static const _channel = MethodChannel('org.dragonpilot.opview/stereo_chimes');

  const PlatformStereoChimePlayer();

  @override
  Future<void> playWav(
    Uint8List wavBytes, {
    required StereoChimeCue cue,
    required StereoChimeSide side,
  }) async {
    try {
      await _channel.invokeMethod<void>('playWav', {
        'wav': wavBytes,
        'durationMs': cue.duration.inMilliseconds,
      });
    } catch (_) {
      // Safe no-op on platforms/tests without native audio handler.
    }
  }
}

/// Record of a fired chime (returned by [StereoChimeEngine.evaluate]).
class FiredStereoChime {
  final StereoChimeCue cue;
  final StereoChimeSide side;
  const FiredStereoChime(this.cue, this.side);
}

/// Stateful edge-trigger, hysteresis, priority & cooldown engine for all 3
/// directional stereo micro-chimes.
class StereoChimeEngine {
  final StereoChimePlayer player;

  bool _prevAwaitingConfirm = false;
  bool _prevBsmConflict = false;
  double _steerLagHoldS = 0.0;

  final Map<StereoChimeCue, DateTime> _lastFired = {};
  DateTime? _playingUntil;

  StereoChimeEngine({StereoChimePlayer? player})
      : player = player ?? const PlatformStereoChimePlayer();

  /// Effective chime mode after applying the Night Stealth Safety-Only rule.
  static ChimeMode effectiveMode(
    ChimeMode mode, {
    required bool nightStealth,
  }) {
    if (mode == ChimeMode.muted) return ChimeMode.muted;
    if (nightStealth && mode == ChimeMode.stereo) return ChimeMode.safetyOnly;
    return mode;
  }

  /// Evaluate live [UIState] on each frame tick.
  /// Returns the fired chime if one triggered, else null.
  FiredStereoChime? evaluate(
    UIState state, {
    required double dt,
    required ChimeMode mode,
    required bool nightStealth,
    DateTime? now,
  }) {
    final t = now ?? DateTime.now();
    final stepDt = dt.isFinite && dt > 0 ? dt : 0.0;

    final ng = state.navGuided;
    final bsmConflictNow = (state.leftBlinker && state.leftBlindspot) ||
        (state.rightBlinker && state.rightBlindspot) ||
        ng.blockReasonKey == 'blindspot';
    final awaitingNow = ng.awaitingConfirm;
    final steerLagActive = state.isLatActive && state.steerLagDeg >= 15.0;

    final bsmRising = bsmConflictNow && !_prevBsmConflict;
    final confirmRising = awaitingNow && !_prevAwaitingConfirm;

    _prevBsmConflict = bsmConflictNow;
    _prevAwaitingConfirm = awaitingNow;

    if (steerLagActive) {
      _steerLagHoldS += stepDt;
    } else {
      _steerLagHoldS = 0.0;
    }

    // Hard rule: never play automatically when vEgo < 0.5 m/s.
    if (state.vEgo < 0.5) return null;

    final effMode = effectiveMode(mode, nightStealth: nightStealth);
    if (effMode == ChimeMode.muted) return null;

    // Never stack two chimes simultaneously.
    if (_playingUntil != null && t.isBefore(_playingUntil!)) {
      return null;
    }

    // Collect eligible cues and pick highest priority:
    // BSM Conflict (3) > Steering Lag (2) > Blinker-Confirm (1).
    StereoChimeCue? chosenCue;
    StereoChimeSide chosenSide = StereoChimeSide.center;

    if (bsmRising && _cooldownReady(StereoChimeCue.bsmConflict, t)) {
      chosenCue = StereoChimeCue.bsmConflict;
      chosenSide = _bsmSide(state);
    } else if (_steerLagHoldS >= 0.350 &&
        _cooldownReady(StereoChimeCue.steerLag, t)) {
      chosenCue = StereoChimeCue.steerLag;
      chosenSide = _steerLagSide(state);
    } else if (effMode == ChimeMode.stereo &&
        confirmRising &&
        _cooldownReady(StereoChimeCue.blinkerConfirm, t)) {
      chosenCue = StereoChimeCue.blinkerConfirm;
      chosenSide = _maneuverSide(ng.maneuverDirection);
    }

    if (chosenCue == null) return null;

    _fire(chosenCue, chosenSide, t);
    return FiredStereoChime(chosenCue, chosenSide);
  }

  /// Explicit Demo Mode preview trigger (bypasses vEgo < 0.5 m/s gate,
  /// still respects Muted and never stacks).
  FiredStereoChime? preview(
    StereoChimeCue cue,
    StereoChimeSide side, {
    required ChimeMode mode,
    required bool nightStealth,
    DateTime? now,
  }) {
    final t = now ?? DateTime.now();
    if (mode == ChimeMode.muted) return null;
    if (_playingUntil != null && t.isBefore(_playingUntil!)) return null;
    _fire(cue, side, t);
    return FiredStereoChime(cue, side);
  }

  void _fire(StereoChimeCue cue, StereoChimeSide side, DateTime now) {
    _lastFired[cue] = now;
    _playingUntil = now.add(cue.duration);
    final wav = StereoChimeSynth.wavFor(cue, side);
    player.playWav(wav, cue: cue, side: side);
  }

  bool _cooldownReady(StereoChimeCue cue, DateTime now) {
    final prev = _lastFired[cue];
    if (prev == null) return true;
    return now.difference(prev) >= cue.cooldown;
  }

  static StereoChimeSide _maneuverSide(NavManeuverDirection dir) {
    return switch (dir) {
      NavManeuverDirection.left => StereoChimeSide.left,
      NavManeuverDirection.right => StereoChimeSide.right,
      NavManeuverDirection.none => StereoChimeSide.center,
    };
  }

  static StereoChimeSide _bsmSide(UIState state) {
    if (state.leftBlinker && state.leftBlindspot) return StereoChimeSide.left;
    if (state.rightBlinker && state.rightBlindspot) {
      return StereoChimeSide.right;
    }
    if (state.leftBlindspot && !state.rightBlindspot) {
      return StereoChimeSide.left;
    }
    if (state.rightBlindspot && !state.leftBlindspot) {
      return StereoChimeSide.right;
    }
    return _maneuverSide(state.navGuided.maneuverDirection);
  }

  static StereoChimeSide _steerLagSide(UIState state) {
    final navSide = _maneuverSide(state.navGuided.maneuverDirection);
    if (navSide != StereoChimeSide.center) return navSide;
    final signed = state.steerLagSignedDeg;
    if (signed > 2.0) return StereoChimeSide.left;
    if (signed < -2.0) return StereoChimeSide.right;
    return StereoChimeSide.center;
  }

  void reset() {
    _prevAwaitingConfirm = false;
    _prevBsmConflict = false;
    _steerLagHoldS = 0.0;
    _lastFired.clear();
    _playingUntil = null;
  }
}
