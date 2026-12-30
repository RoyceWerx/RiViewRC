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
  bool _chimesEnabled = true;

  HudUxController({
    FlaggedMomentStore? flaggedMoments,
    Directory? storageDir,
    this.persistPreferences = true,
  }) : flaggedMoments = flaggedMoments ??
            FlaggedMomentStore(
              storageDir: storageDir,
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
  bool get chimesEnabled => _chimesEnabled;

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
      _chimesEnabled = prefs.getBool('ux_chimes') ?? _chimesEnabled;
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
    if (_nightStealthEnabled) {
      // Strip extra chrome when entering Night Stealth
      _quickDockOpen = false;
      _curbMarginEnabled = false;
    }
    notifyListeners();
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

  void toggleChimes() {
    _chimesEnabled = !_chimesEnabled;
    notifyListeners();
    _saveBool('ux_chimes', _chimesEnabled);
  }

  /// Convenience helper to flag the current live or demo HUD moment.
  Future<FlaggedMoment> flagCurrentMoment({
    required UIState uiState,
    required String source,
    String scenario = '',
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
