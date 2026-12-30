// Shared UX state controller for RiViewRC's 5 Tesla-FSD / Rivian-grade upgrades:
// 1. Flag Moment store (local JSON bookmarks for RTX 5090 training)
// 2. 3D Vector View toggle (chase-cam Rivian R1S visualization)
// 3. Quick-Control Dock (Blinker-Confirm <-> Auto, Personality, SLA +5, Chimes)
// 4. Collapsible Jetlink & R1S Telemetry Strip
// 5. Night Stealth Mode (pure OLED black, zero glare)
//
// Strictly local UI/preference controls — never pushes unauthorized car/comma writes.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/auto_stealth.dart';
import 'package:opview/services/stereo_chimes.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Strictly Level 2 nav-guided trigger mode (never "Hands-free").
enum NavTriggerMode { blinkerConfirm, auto }

extension NavTriggerModeLabel on NavTriggerMode {
  String get label => switch (this) {
        NavTriggerMode.blinkerConfirm => 'Blinker-Confirm',
        NavTriggerMode.auto => 'Auto',
      };

  String get shortLabel => switch (this) {
        NavTriggerMode.blinkerConfirm => 'Blinker',
        NavTriggerMode.auto => 'Auto',
      };
}

enum DrivingPersonality { chill, standard, aggressive }

extension DrivingPersonalityLabel on DrivingPersonality {
  String get label => switch (this) {
        DrivingPersonality.chill => 'Chill',
        DrivingPersonality.standard => 'Standard',
        DrivingPersonality.aggressive => 'Aggressive',
      };

  DrivingPersonality get next => switch (this) {
        DrivingPersonality.chill => DrivingPersonality.standard,
        DrivingPersonality.standard => DrivingPersonality.aggressive,
        DrivingPersonality.aggressive => DrivingPersonality.chill,
      };
}

class HudUxController extends ChangeNotifier {
  final FlaggedMomentStore flaggedMoments;
  final bool persistPreferences;

  bool _vectorViewEnabled = false;
  bool _nightStealthEnabled = false;
  bool _quickDockOpen = false;
  bool _telemetryStripOpen = true;
  bool _curbMarginEnabled = false;
  bool _arMinimal = false;

  NavTriggerMode _triggerMode = NavTriggerMode.blinkerConfirm;
  DrivingPersonality _personality = DrivingPersonality.standard;
  bool _speedLimitAssistPlus5 = true;
  ChimeMode _chimeMode = ChimeMode.stereo;
  bool _adaptiveArEnabled = true;
  bool _autoStealthEnabled = true;
  final AutoStealthEvaluator _autoStealth = AutoStealthEvaluator();
  bool _demoParkOverride = false;

  // Silent auto-flagging state (12 s cooldown per event kind).
  final Duration autoFlagCooldown = const Duration(seconds: 12);
  final Map<String, DateTime> _lastAutoFlagByKind = {};
  bool _wasJetlinkBigActive = false;
  DateTime? _standstillSince;

  HudUxController({
    FlaggedMomentStore? flaggedMoments,
    Directory? storageDir,
    Directory? externalMirrorDir,
    this.persistPreferences = true,
  }) : flaggedMoments = flaggedMoments ??
            FlaggedMomentStore(
              storageDir: storageDir,
              externalMirrorDir: externalMirrorDir,
              enablePrefsBackup: persistPreferences,
            ) {
    this.flaggedMoments.addListener(_forwardFlagStore);
  }

  void _forwardFlagStore() => notifyListeners();

  bool get vectorViewEnabled => _vectorViewEnabled;
  bool get nightStealthEnabled => _nightStealthEnabled;
  bool get quickDockOpen => _quickDockOpen;
  bool get telemetryStripOpen => _telemetryStripOpen;

  /// Optional 3D road-edge clearance overlay (off by default).
  bool get curbMarginEnabled => _curbMarginEnabled;

  /// Camera-First AR density: false = Full, true = Minimal.
  bool get arMinimal => _arMinimal;

  NavTriggerMode get triggerMode => _triggerMode;
  DrivingPersonality get personality => _personality;
  bool get speedLimitAssistPlus5 => _speedLimitAssistPlus5;
  ChimeMode get chimeMode => _chimeMode;
  bool get chimesEnabled => _chimeMode != ChimeMode.muted;
  bool get adaptiveArEnabled => _adaptiveArEnabled;
  bool get autoStealthEnabled => _autoStealthEnabled;
  bool get manualStealthOverrideActive => _autoStealth.manualOverrideForDrive;
  bool get demoParkOverride => _demoParkOverride;

  void setDemoParkOverride(bool enabled) {
    if (_demoParkOverride == enabled) return;
    _demoParkOverride = enabled;
    notifyListeners();
  }

  /// True when the vehicle is safely in Park, in continuous standstill
  /// (vEgo < 0.2 m/s for >= 3.0 s or carState.standstill), or Demo Park mode.
  bool isParkedOrStandstill(UIState uiState, {DateTime? now}) {
    if (_demoParkOverride) return true;
    if (uiState.gearShifter == 'park') return true;
    if (uiState.standstill && uiState.vEgo < 0.2) return true;
    final t = now ?? DateTime.now();
    if (uiState.vEgo < 0.2) {
      _standstillSince ??= t;
      return t.difference(_standstillSince!) >= const Duration(seconds: 3);
    }
    _standstillSince = null;
    return false;
  }

  /// Silently evaluate live telemetry for high-value 5090 LoRA events while
  /// driving. Never triggers popups, toasts, flashes, or sounds.
  /// Returns the auto-flagged moment if one was recorded, else null.
  Future<FlaggedMoment?> evaluateAutoFlag({
    required UIState uiState,
    String source = 'live',
    String scenario = '',
    DateTime? now,
  }) async {
    final t = now ?? DateTime.now();

    // Update standstill tracker continuously.
    if (uiState.vEgo < 0.2) {
      _standstillSince ??= t;
    } else {
      _standstillSince = null;
    }

    final jl = uiState.jetlink;
    final prevBig = _wasJetlinkBigActive;
    final nowBig = jl.present && jl.bigActive && !jl.fallbackActive;
    final nowFallback = jl.present && jl.fallbackActive && !jl.bigActive;
    _wasJetlinkBigActive = nowBig;

    if (!uiState.isConnected || uiState.gearShifter == 'park') {
      return null;
    }

    final ng = uiState.navGuided;
    String? triggerKind;

    // 1. Jetlink -> Chronos local fallback transition while engaged.
    if (prevBig &&
        nowFallback &&
        (uiState.enabled || uiState.status == UIStatus.engaged)) {
      triggerKind = kFlagEventAutoFallback;
    }
    // 2. Steering override during an active turn/roundabout.
    else if ((ng.active ||
            ng.aboutToFire ||
            ng.maneuverKind == NavManeuverKind.roundabout) &&
        (uiState.steeringPressed ||
            ng.blockReasonKey == 'driver_override' ||
            uiState.status == UIStatus.override_)) {
      triggerKind = kFlagEventAutoOverride;
    }
    // 3. Sharp navGuided / longitudinal decel spike (aEgo < -2.6 m/s^2).
    else if (uiState.aEgo < -2.6 &&
        (uiState.longActive || uiState.enabled || ng.active)) {
      triggerKind = kFlagEventAutoDecel;
    }

    if (triggerKind == null) return null;

    final last = _lastAutoFlagByKind[triggerKind];
    if (last != null && t.difference(last) < autoFlagCooldown) {
      return null;
    }
    _lastAutoFlagByKind[triggerKind] = t;

    return flagCurrentMoment(
      uiState: uiState,
      source: source,
      scenario: scenario,
      eventSource: triggerKind,
      silent: true,
      now: t,
    );
  }

  Future<void> init() async {
    await flaggedMoments.load();
    if (!persistPreferences) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _vectorViewEnabled = prefs.getBool('ux_vector_view') ?? _vectorViewEnabled;
      _telemetryStripOpen =
          prefs.getBool('ux_telemetry_strip') ?? _telemetryStripOpen;
      _arMinimal = prefs.getBool('ux_ar_minimal') ?? _arMinimal;
      final tmIdx = prefs.getInt('ux_trigger_mode');
      if (tmIdx != null && tmIdx >= 0 && tmIdx < NavTriggerMode.values.length) {
        _triggerMode = NavTriggerMode.values[tmIdx];
      }
      final pIdx = prefs.getInt('ux_personality');
      if (pIdx != null &&
          pIdx >= 0 &&
          pIdx < DrivingPersonality.values.length) {
        _personality = DrivingPersonality.values[pIdx];
      }
      _speedLimitAssistPlus5 =
          prefs.getBool('ux_sla_plus5') ?? _speedLimitAssistPlus5;
      final cmIdx = prefs.getInt('ux_chime_mode');
      if (cmIdx != null && cmIdx >= 0 && cmIdx < ChimeMode.values.length) {
        _chimeMode = ChimeMode.values[cmIdx];
      } else {
        final legacyChimes = prefs.getBool('ux_chimes');
        if (legacyChimes != null) {
          _chimeMode = legacyChimes ? ChimeMode.stereo : ChimeMode.muted;
        }
      }
      _adaptiveArEnabled =
          prefs.getBool('ux_adaptive_ar') ?? _adaptiveArEnabled;
      notifyListeners();
    } catch (_) {}
  }

  void toggleVectorView() {
    _vectorViewEnabled = !_vectorViewEnabled;
    notifyListeners();
    _saveBool('ux_vector_view', _vectorViewEnabled);
  }

  void setVectorView(bool enabled) {
    if (_vectorViewEnabled == enabled) return;
    _vectorViewEnabled = enabled;
    notifyListeners();
    _saveBool('ux_vector_view', _vectorViewEnabled);
  }

  void toggleNightStealth() {
    _nightStealthEnabled = !_nightStealthEnabled;
    // Manual tap on top-right Stealth pill overrides Auto Stealth for the current drive.
    _autoStealth.setManualOverride();
    if (_nightStealthEnabled) {
      // Strip extra chrome when entering Night Stealth
      _quickDockOpen = false;
      _curbMarginEnabled = false;
    }
    notifyListeners();
  }

  void toggleAutoStealth() {
    _autoStealthEnabled = !_autoStealthEnabled;
    if (_autoStealthEnabled) {
      // Re-enabling Auto Stealth clears any prior manual drive override.
      _autoStealth.clearManualOverride();
    }
    notifyListeners();
    _saveBool('riviewrc_auto_stealth', _autoStealthEnabled);
  }

  void setAutoStealth(bool enabled) {
    if (_autoStealthEnabled == enabled) return;
    _autoStealthEnabled = enabled;
    if (enabled) _autoStealth.clearManualOverride();
    notifyListeners();
    _saveBool('riviewrc_auto_stealth', _autoStealthEnabled);
  }

  /// Evaluate Auto Dusk/Dawn (or Android ambient light lux) Night Stealth.
  /// Respects manual override from tapping the top-right Stealth pill.
  bool evaluateAutoStealth({
    DateTime? now,
    double? lat,
    double? lon,
    double? ambientLux,
  }) {
    final target = _autoStealth.evaluate(
      autoEnabled: _autoStealthEnabled,
      currentStealth: _nightStealthEnabled,
      now: now ?? DateTime.now(),
      lat: lat,
      lon: lon,
      ambientLux: ambientLux,
    );
    if (target != null && target != _nightStealthEnabled) {
      setNightStealth(target);
      return true;
    }
    return false;
  }

  void setNightStealth(bool enabled) {
    if (_nightStealthEnabled == enabled) return;
    _nightStealthEnabled = enabled;
    if (_nightStealthEnabled) {
      _quickDockOpen = false;
      _curbMarginEnabled = false;
    }
    notifyListeners();
  }

  void toggleQuickDock() {
    _quickDockOpen = !_quickDockOpen;
    notifyListeners();
  }

  void setQuickDockOpen(bool open) {
    if (_quickDockOpen == open) return;
    _quickDockOpen = open;
    notifyListeners();
  }

  void toggleArDensity() {
    _arMinimal = !_arMinimal;
    notifyListeners();
    _saveBool('ux_ar_minimal', _arMinimal);
  }

  void toggleCurbMargin() {
    _curbMarginEnabled = !_curbMarginEnabled;
    notifyListeners();
  }

  void setCurbMargin(bool enabled) {
    if (_curbMarginEnabled == enabled) return;
    _curbMarginEnabled = enabled;
    notifyListeners();
  }

  void toggleTelemetryStrip() {
    _telemetryStripOpen = !_telemetryStripOpen;
    notifyListeners();
    _saveBool('ux_telemetry_strip', _telemetryStripOpen);
  }

  void toggleTriggerMode() {
    _triggerMode = _triggerMode == NavTriggerMode.blinkerConfirm
        ? NavTriggerMode.auto
        : NavTriggerMode.blinkerConfirm;
    notifyListeners();
    _saveInt('ux_trigger_mode', _triggerMode.index);
  }

  void setTriggerMode(NavTriggerMode mode) {
    if (_triggerMode == mode) return;
    _triggerMode = mode;
    notifyListeners();
    _saveInt('ux_trigger_mode', _triggerMode.index);
  }

  void cyclePersonality() {
    _personality = _personality.next;
    notifyListeners();
    _saveInt('ux_personality', _personality.index);
  }

  void toggleSpeedLimitAssistPlus5() {
    _speedLimitAssistPlus5 = !_speedLimitAssistPlus5;
    notifyListeners();
    _saveBool('ux_sla_plus5', _speedLimitAssistPlus5);
  }

  void cycleChimeMode() {
    _chimeMode = _chimeMode.next;
    notifyListeners();
    _saveInt('ux_chime_mode', _chimeMode.index);
    _saveBool('ux_chimes', _chimeMode != ChimeMode.muted);
  }

  void setChimeMode(ChimeMode mode) {
    if (_chimeMode == mode) return;
    _chimeMode = mode;
    notifyListeners();
    _saveInt('ux_chime_mode', _chimeMode.index);
    _saveBool('ux_chimes', _chimeMode != ChimeMode.muted);
  }

  void toggleChimes() => cycleChimeMode();

  void toggleAdaptiveAr() {
    _adaptiveArEnabled = !_adaptiveArEnabled;
    notifyListeners();
    _saveBool('ux_adaptive_ar', _adaptiveArEnabled);
  }

  void setAdaptiveAr(bool enabled) {
    if (_adaptiveArEnabled == enabled) return;
    _adaptiveArEnabled = enabled;
    notifyListeners();
    _saveBool('ux_adaptive_ar', _adaptiveArEnabled);
  }

  /// Convenience helper to flag the current live or demo HUD moment.
  Future<FlaggedMoment> flagCurrentMoment({
    required UIState uiState,
    required String source,
    String scenario = '',
    String eventSource = kFlagEventManual,
    bool silent = false,
    DateTime? now,
  }) {
    final speedMph = uiState.isMetric
        ? uiState.displaySpeed * kmToMile
        : uiState.displaySpeed;
    final runner = (uiState.jetlink.fallbackActive && !uiState.jetlink.bigActive)
        ? (uiState.jetlink.modelName.isNotEmpty
            ? uiState.jetlink.modelName
            : 'Chronos')
        : (uiState.jetlink.modelName.isNotEmpty
            ? uiState.jetlink.modelName
            : 'Springbock');
    final cue = _currentManeuverCue(uiState);
    final ng = uiState.navGuided;
    return flaggedMoments.flagMoment(
      source: source,
      route: uiState.routeName,
      scenario: scenario,
      speedMph: speedMph,
      modelRunner: runner,
      jetlinkLatencyMs: uiState.jetlink.frameTimeMs,
      steeringAngleDeg: uiState.steeringAngleDeg,
      lateralG: uiState.lateralG,
      triggerMode: _triggerMode.label,
      maneuverCue: cue,
      routeSource: ng.routeSource,
      blockReason: ng.blockReasonKey,
      lanePrepActive: ng.lanePrepActive,
      maneuverType: maneuverKindExportName(ng.maneuverKind),
      maneuverDistanceM: ng.maneuverDistance,
      activeModel: uiState.jetlink.activeModelLabel,
      notes: scenario.isNotEmpty ? 'scenario=$scenario' : '',
      eventSource: eventSource,
      jetlinkP95Ms: uiState.jetlinkP95Ms,
      planSha: uiState.jetlink.shortPlanSha,
      silent: silent,
      now: now,
    );
  }

  String _currentManeuverCue(UIState uiState) {
    final mode = navGuidedHudMode(uiState.navGuided);
    switch (mode) {
      case NavGuidedHudMode.blinkerConfirm:
        return formatNavGuidedBlinkerConfirmCue(
          uiState.navGuided,
          isMetric: uiState.isMetric,
        );
      case NavGuidedHudMode.preAction:
        return formatNavGuidedPreActionCue(uiState.navGuided);
      case NavGuidedHudMode.slowdown:
        return formatNavGuidedSlowdownCue(
          uiState.navGuided,
          isMetric: uiState.isMetric,
        );
      case NavGuidedHudMode.none:
        return '';
    }
  }

  void _saveBool(String key, bool value) {
    if (!persistPreferences) return;
    SharedPreferences.getInstance()
        .then((p) => p.setBool(key, value))
        .catchError((_) => false);
  }

  void _saveInt(String key, int value) {
    if (!persistPreferences) return;
    SharedPreferences.getInstance()
        .then((p) => p.setInt(key, value))
        .catchError((_) => false);
  }

  @override
  void dispose() {
    flaggedMoments.removeListener(_forwardFlagStore);
    flaggedMoments.dispose();
    super.dispose();
  }
}
