// HUD renderer — speed display + MAX cruise box + nav-guided / Jetlink pills
// ported from openpilot selfdrive/ui/onroad/hud_renderer.py
//
// Upgraded with Tesla FSD v14 glassmorphic surfaces, 1px specular hairline
// borders, smooth ambient shadows, and tabular numerals.

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/nav_status_tag.dart';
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
const _pillPadH = 24.0;
const _pillPadV = 12.0;
const _pillRadius = 22.0;
const _cueTop = 290.0; // below speed unit, clear of MAX box + lead chevrons
const _jetlinkTop = 48.0;
const _jetlinkRight = 40.0;
const _jetlinkFont = 22.0;

// -- colors (hud_renderer.py:37-51 + FSD v14 / Red Canyon accents) --

class HudColors {
  static const white = Color(0xFFFFFFFF);
  static const disengaged = Color(0xFF919B95);
  static const override_ = Color(0xFF919B95);
  static const engaged = Color(0xFF80D8A6);
  static const grey = Color(0xFFA6A6A6);
  static const darkGrey = Color(0xFF727272);
  static const blackTranslucent = Color(0xB8080D16);
  static const glassTop = Color(0xD6121C2B);
  static const glassBottom = Color(0xC8070C14);
  static const whiteTranslucent = Color(0xC8FFFFFF);
  static const borderTranslucent = Color(0x52FFFFFF);
  static const specularTop = Color(0x66FFFFFF);
  static const headerGradientStart = Color(0x8403060B);
  static const headerGradientEnd = Color(0x00000000);

  // Red Canyon R1S signature accent
  static const redCanyon = Color(0xFFD94B27);
  static const redCanyonGlow = Color(0xFFF47C48);

  // FSD-style nav-guided cues
  static const slowdownBlue = Color(0xFF3890FF);
  static const slowdownBlueFill = Color(0xE6143972);
  static const preActionCyan = Color(0xFF3DDCFF);
  static const preActionFill = Color(0xE60F465C);

  // Jetlink / Springbock
  static const jetlinkTeal = Color(0xFF2EC4B6);
  static const jetlinkTealFill = Color(0xE60B3E3B);
  static const jetlinkAmber = Color(0xFFE8A838);
  static const jetlinkAmberFill = Color(0xE852360A);
}

class HudRenderer extends StatelessWidget {
  final UIState uiState;
  final double scale;
  final bool nightStealth;
  final bool hideJetlinkPill;

  const HudRenderer({
    super.key,
    required this.uiState,
    required this.scale,
    this.nightStealth = false,
    this.hideJetlinkPill = false,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        if (!nightStealth) _headerGradient(),
        if (!nightStealth && uiState.isCruiseAvailable) _setSpeedBox(),
        _currentSpeed(),
        ..._navGuidedCues(),
        ..._routeStatusPill(),
        if (!nightStealth && !hideJetlinkPill && formatJetlinkStatusPill(uiState.jetlink) != null)
          _jetlinkPill(),
      ],
    );
  }

  /// top gradient bar: deep slate-black -> transparent
  Widget _headerGradient() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: _headerHeight * scale,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [HudColors.headerGradientStart, HudColors.headerGradientEnd],
          ),
        ),
      ),
    );
  }

  /// MAX speed box: FSD v14 frosted dark glass card with top specular hairline
  Widget _setSpeedBox() {
    final setSpeedWidth =
        uiState.isMetric ? _setSpeedWidthMetric : _setSpeedWidthImperial;
    final xOffset =
        60.0 * scale + (_setSpeedWidthImperial - setSpeedWidth) / 2 * scale;

    Color maxColor = HudColors.grey;
    Color speedColor = HudColors.darkGrey;
    Color accentBorder = HudColors.borderTranslucent;
    if (uiState.isCruiseSet) {
      speedColor = HudColors.white;
      switch (uiState.status) {
        case UIStatus.engaged:
          maxColor = HudColors.engaged;
          accentBorder = HudColors.engaged.withValues(alpha: 0.48);
        case UIStatus.disengaged:
          maxColor = HudColors.disengaged;
        case UIStatus.override_:
          maxColor = HudColors.override_;
      }
    }

    final speedText = uiState.isCruiseSet ? '${uiState.setSpeed.round()}' : '\u2013';
    final radius = 0.35 * _setSpeedHeight * scale / 2;

    return Positioned(
      left: xOffset,
      top: 45 * scale,
      child: Container(
        width: setSpeedWidth * scale,
        height: _setSpeedHeight * scale,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [HudColors.glassTop, HudColors.glassBottom],
          ),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: accentBorder, width: 3.2 * scale),
          boxShadow: [
            BoxShadow(
              color: const Color(0x88000000),
              blurRadius: 24 * scale,
              offset: Offset(0, 10 * scale),
            ),
          ],
        ),
        child: Stack(
          children: [
            // Subtle 1px luminous top-edge specular hairline
            Positioned(
              top: 0,
              left: radius * 0.5,
              right: radius * 0.5,
              height: max(1.0, 1.8 * scale),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      HudColors.specularTop,
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'MAX',
                    style: TextStyle(
                      color: maxColor,
                      fontSize: _fontMaxSpeed * scale,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.4 * scale,
                      height: 1.2,
                    ),
                  ),
                  Text(
                    speedText,
                    style: TextStyle(
                      color: speedColor,
                      fontSize: _fontSetSpeed * scale,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      height: 1.08,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// current speed: big crisp tabular number, centered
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
          Text(
            speedText,
            style: TextStyle(
              color: nightStealth ? const Color(0xFFD8E2EC) : HudColors.white,
              fontSize: _fontCurrentSpeed * scale,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
              letterSpacing: -2.0 * scale,
              height: 1.0,
              shadows: nightStealth
                  ? null
                  : [
                      Shadow(
                        color: const Color(0x88000000),
                        blurRadius: 18 * scale,
                        offset: Offset(0, 4 * scale),
                      ),
                    ],
            ),
          ),
          Text(
            unitText,
            style: TextStyle(
              color: nightStealth
                  ? const Color(0x88B0C0D0)
                  : HudColors.whiteTranslucent,
              fontSize: _fontSpeedUnit * scale,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.8 * scale,
              height: 1.18,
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
            text: formatNavGuidedSlowdownCue(uiState.navGuided,
                isMetric: uiState.isMetric),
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

  /// Compact route-status pill (Rivian Maps / Mapbox dot, hold reason, lane
  /// prep) shown only when no nav cue pill is on screen. The blinker-confirm
  /// pill (AlertRenderer) and the slowdown / pre-action pills carry it inline.
  List<Widget> _routeStatusPill() {
    final ng = uiState.navGuided;
    if (!ng.hasRouteStatus) return const [];
    if (navGuidedHudMode(ng) != NavGuidedHudMode.none) return const [];
    // Full-screen stock alerts own the surface.
    if (uiState.alertSize == 3) return const [];
    return [
      Positioned(
        top: _cueTop * scale,
        left: 80 * scale,
        right: 80 * scale,
        child: Align(
          alignment: Alignment.topCenter,
          child: NavRouteStatusPill(
            navGuided: ng,
            scale: scale,
            nightStealth: nightStealth,
          ),
        ),
      ),
    ];
  }

  Widget _centeredPill({
    required String text,
    required Color fill,
    required Color border,
    required bool pulse,
  }) {
    final ng = uiState.navGuided;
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
          footer: ng.hasRouteStatus
              ? NavRouteStatusRow(
                  navGuided: ng,
                  scale: scale,
                  nightStealth: nightStealth,
                )
              : null,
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
        padH: 18,
        padV: 8,
        radius: 16,
        pulse: false,
      ),
    );
  }
}

/// FSD v14 frosted glassmorphic pill with luminous border & subtle drop shadow.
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

  /// Optional compact status row drawn under [text] inside the same pill.
  final Widget? footer;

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
    this.footer,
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
    _opacity = Tween<double>(begin: 0.76, end: 1.0).animate(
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
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.lerp(widget.fill, Colors.white, 0.08)!,
            widget.fill,
          ],
        ),
        borderRadius: BorderRadius.circular(widget.radius * widget.scale),
        border: Border.all(
          color: widget.border.withValues(alpha: 0.88),
          width: 2.0 * widget.scale,
        ),
        boxShadow: [
          BoxShadow(
            color: widget.border.withValues(alpha: 0.24),
            blurRadius: 16 * widget.scale,
          ),
          BoxShadow(
            color: const Color(0x70000000),
            blurRadius: 12 * widget.scale,
            offset: Offset(0, 6 * widget.scale),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.text,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: HudColors.white,
              fontSize: widget.fontSize * widget.scale,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
              height: 1.15,
              letterSpacing: 0.25,
            ),
          ),
          if (widget.footer != null) ...[
            SizedBox(height: 5 * widget.scale),
            widget.footer!,
          ],
        ],
      ),
    );

    if (_opacity == null) return child;
    return FadeTransition(opacity: _opacity!, child: child);
  }
}

double max(double a, double b) => a > b ? a : b;
