// HUD renderer — speed display + MAX cruise box + nav-guided / Jetlink pills
// ported from openpilot selfdrive/ui/onroad/hud_renderer.py
//
// all layout at 1080p reference, scaled by screenHeight/1080.
// one widget, draw sections: set speed box + current speed + optional cues.

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

// -- constants (hud_renderer.py) --

const _headerHeight = 300.0;
const _setSpeedWidthMetric = 200.0;
const _setSpeedWidthImperial = 172.0;
const _setSpeedHeight = 204.0;
const _fontCurrentSpeed = 176.0;
const _fontSpeedUnit = 66.0;
const _fontMaxSpeed = 40.0;
const _fontSetSpeed = 90.0;

// nav / jetlink pill layout (1080p reference)
const _pillFont = 28.0;
const _pillPadH = 22.0;
const _pillPadV = 12.0;
const _pillRadius = 22.0;
const _cueTop = 290.0; // below speed unit, clear of MAX box + lead chevrons
const _jetlinkTop = 48.0;
const _jetlinkRight = 40.0;
const _jetlinkFont = 22.0;

// -- colors (hud_renderer.py:37-51) --

class HudColors {
  static const white = Color(0xFFFFFFFF);
  static const disengaged = Color(0xFF919B95);
  static const override_ = Color(0xFF919B95);
  static const engaged = Color(0xFF80D8A6);
  static const grey = Color(0xFFA6A6A6);
  static const darkGrey = Color(0xFF727272);
  static const blackTranslucent = Color(0xA6000000);
  static const whiteTranslucent = Color(0xC8FFFFFF);
  static const borderTranslucent = Color(0x4BFFFFFF);
  static const headerGradientStart = Color(0x72000000);
  static const headerGradientEnd = Color(0x00000000);

  // FSD-style nav-guided cues
  static const slowdownBlue = Color(0xFF2F80ED);
  static const slowdownBlueFill = Color(0xE01B4F9C);
  static const preActionCyan = Color(0xFF3DDCFF);
  static const preActionFill = Color(0xE0145A72);

  // Jetlink / Springbock
  static const jetlinkTeal = Color(0xFF2EC4B6);
  static const jetlinkTealFill = Color(0xE00F4F4A);
  static const jetlinkAmber = Color(0xFFE8A838);
  static const jetlinkAmberFill = Color(0xE05A3D0E);
}

class HudRenderer extends StatelessWidget {
  final UIState uiState;
  final double scale;
  final bool nightStealth;

  const HudRenderer({
    super.key,
    required this.uiState,
    required this.scale,
    this.nightStealth = false,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        if (!nightStealth) _headerGradient(),
        if (!nightStealth && uiState.isCruiseAvailable) _setSpeedBox(),
        _currentSpeed(),
        ..._navGuidedCues(),
        if (!nightStealth && formatJetlinkStatusPill(uiState.jetlink) != null)
          _jetlinkPill(),
      ],
    );
  }

  /// top gradient bar: black → transparent
  Widget _headerGradient() {
    return Positioned(
      top: 0, left: 0, right: 0,
      height: _headerHeight * scale,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [HudColors.headerGradientStart, HudColors.headerGradientEnd],
          ),
        ),
      ),
    );
  }

  /// MAX speed box: rounded rect with border, "MAX" + speed value
  Widget _setSpeedBox() {
    final setSpeedWidth = uiState.isMetric ? _setSpeedWidthMetric : _setSpeedWidthImperial;
    final xOffset = 60.0 * scale + (_setSpeedWidthImperial - setSpeedWidth) / 2 * scale;

    // colors depend on engagement status
    Color maxColor = HudColors.grey;
    Color speedColor = HudColors.darkGrey;
    if (uiState.isCruiseSet) {
      speedColor = HudColors.white;
      switch (uiState.status) {
        case UIStatus.engaged: maxColor = HudColors.engaged;
        case UIStatus.disengaged: maxColor = HudColors.disengaged;
        case UIStatus.override_: maxColor = HudColors.override_;
      }
    }

    final speedText = uiState.isCruiseSet ? '${uiState.setSpeed.round()}' : '\u2013';

    return Positioned(
      left: xOffset,
      top: 45 * scale,
      child: Container(
        width: setSpeedWidth * scale,
        height: _setSpeedHeight * scale,
        decoration: BoxDecoration(
          color: HudColors.blackTranslucent,
          borderRadius: BorderRadius.circular(0.35 * _setSpeedHeight * scale / 2),
          border: Border.all(color: HudColors.borderTranslucent, width: 6 * scale),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('MAX',
              style: TextStyle(
                color: maxColor,
                fontSize: _fontMaxSpeed * scale,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
            Text(speedText,
              style: TextStyle(
                color: speedColor,
                fontSize: _fontSetSpeed * scale,
                fontWeight: FontWeight.bold,
                height: 1.1,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// current speed: big bold number, centered
  Widget _currentSpeed() {
    final speedText = '${uiState.displaySpeed.round()}';
    final unitText = uiState.isMetric ? 'km/h' : 'mph';

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: _headerHeight * scale,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(speedText,
            style: TextStyle(
              color: nightStealth ? const Color(0xFFD8E2EC) : HudColors.white,
              fontSize: _fontCurrentSpeed * scale,
              fontWeight: FontWeight.bold,
              height: 1.0,
            ),
          ),
          Text(unitText,
            style: TextStyle(
              color: nightStealth
                  ? const Color(0x88B0C0D0)
                  : HudColors.whiteTranslucent,
              fontSize: _fontSpeedUnit * scale,
              fontWeight: FontWeight.w500,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }

  /// nav-guided: at most one primary cue (blinker lives in AlertRenderer)
  List<Widget> _navGuidedCues() {
    final mode = navGuidedHudMode(uiState.navGuided);
    switch (mode) {
      case NavGuidedHudMode.slowdown:
        return [
          _centeredPill(
            text: formatNavGuidedSlowdownCue(uiState.navGuided, isMetric: uiState.isMetric),
            fill: HudColors.slowdownBlueFill,
            border: HudColors.slowdownBlue,
            pulse: false,
          ),
        ];
      case NavGuidedHudMode.preAction:
        return [
          _centeredPill(
            text: formatNavGuidedPreActionCue(uiState.navGuided),
            fill: HudColors.preActionFill,
            border: HudColors.preActionCyan,
            pulse: true,
          ),
        ];
      case NavGuidedHudMode.blinkerConfirm:
      case NavGuidedHudMode.none:
        return const [];
    }
  }

  Widget _centeredPill({
    required String text,
    required Color fill,
    required Color border,
    required bool pulse,
  }) {
    return Positioned(
      top: _cueTop * scale,
      left: 80 * scale,
      right: 80 * scale,
      child: Align(
        alignment: Alignment.topCenter,
        child: _HudPill(
          text: text,
          fill: fill,
          border: border,
          scale: scale,
          fontSize: _pillFont,
          padH: _pillPadH,
          padV: _pillPadV,
          radius: _pillRadius,
          pulse: pulse,
        ),
      ),
    );
  }

  Widget _jetlinkPill() {
    final jl = uiState.jetlink;
    final text = formatJetlinkStatusPill(jl)!;
    final fallback = jl.fallbackActive && !jl.bigActive;
    return Positioned(
      top: _jetlinkTop * scale,
      right: _jetlinkRight * scale,
      child: _HudPill(
        text: text,
        fill: fallback ? HudColors.jetlinkAmberFill : HudColors.jetlinkTealFill,
        border: fallback ? HudColors.jetlinkAmber : HudColors.jetlinkTeal,
        scale: scale,
        fontSize: _jetlinkFont,
        padH: 16,
        padV: 8,
        radius: 16,
        pulse: false,
      ),
    );
  }
}

/// Compact translucent pill; optional subtle pulse for Auto pre-action.
class _HudPill extends StatefulWidget {
  final String text;
  final Color fill;
  final Color border;
  final double scale;
  final double fontSize;
  final double padH;
  final double padV;
  final double radius;
  final bool pulse;

  const _HudPill({
    required this.text,
    required this.fill,
    required this.border,
    required this.scale,
    required this.fontSize,
    required this.padH,
    required this.padV,
    required this.radius,
    required this.pulse,
  });

  @override
  State<_HudPill> createState() => _HudPillState();
}

class _HudPillState extends State<_HudPill> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _opacity;

  @override
  void initState() {
    super.initState();
    _maybeStartPulse();
  }

  @override
  void didUpdateWidget(covariant _HudPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulse != widget.pulse) {
      _controller?.dispose();
      _controller = null;
      _opacity = null;
      _maybeStartPulse();
    }
  }

  void _maybeStartPulse() {
    if (!widget.pulse) return;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _opacity = Tween<double>(begin: 0.72, end: 1.0).animate(
      CurvedAnimation(parent: _controller!, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = Container(
      padding: EdgeInsets.symmetric(
        horizontal: widget.padH * widget.scale,
        vertical: widget.padV * widget.scale,
      ),
      decoration: BoxDecoration(
        color: widget.fill,
        borderRadius: BorderRadius.circular(widget.radius * widget.scale),
        border: Border.all(color: widget.border, width: 2.5 * widget.scale),
      ),
      child: Text(
        widget.text,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: HudColors.white,
          fontSize: widget.fontSize * widget.scale,
          fontWeight: FontWeight.w600,
          height: 1.15,
          letterSpacing: 0.2,
        ),
      ),
    );

    if (_opacity == null) return child;
    return FadeTransition(opacity: _opacity!, child: child);
  }
}
