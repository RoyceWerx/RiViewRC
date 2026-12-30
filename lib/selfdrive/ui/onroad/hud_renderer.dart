// HUD renderer — speed display + MAX cruise box + nav-guided / Jetlink pills
// ported from openpilot selfdrive/ui/onroad/hud_renderer.py
//
// Upgraded with Tesla FSD v14 glassmorphic surfaces, 1px specular hairline
// borders, smooth ambient shadows, and tabular numerals.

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

  // Silent 6 dp Jetlink health dot
  static const healthEmerald = Color(0xFF10B981);
  static const healthAmber = Color(0xFFF59E0B);
  static const healthSteelBlue = Color(0xFF60A5FA);

  // 3 px Accel/Regen/Brake micro-bar
  static const microAccelStart = Color(0xFFE2E8F0);
  static const microAccelEnd = Color(0xFF22D3EE);
  static const microRegen = Color(0xFF10B981);
  static const microBrake = Color(0xFFFF453A);
}

Color jetlinkHealthDotColor(JetlinkHealthStatus status) => switch (status) {
      JetlinkHealthStatus.springbockHealthy => HudColors.healthEmerald,
      JetlinkHealthStatus.objdetDegraded => HudColors.healthAmber,
      JetlinkHealthStatus.chronosFallback => HudColors.healthSteelBlue,
    };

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
        if (!hideJetlinkPill &&
            formatJetlinkStatusPill(uiState.jetlink) != null &&
            (!nightStealth ||
                evaluateJetlinkHealth(
                      uiState.jetlink,
                      yoloStatus: uiState.yoloStatus,
                      tempC: uiState.yoloTempC,
                    ) ==
                    JetlinkHealthStatus.chronosFallback))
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
          border: Border.all(color: accentBorder, width: max(1.0, 2.2 * scale)),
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
            // Keep MAX + set speed on one line each and scale the pair down
            // to fit the glass card. Without this, a wide fallback font (or a
            // 3-digit set speed) wraps the number onto a second line and the
            // column overflows the fixed-height card (~44 px at 1920x1080).
            Center(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 8 * scale,
                  vertical: 6 * scale,
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'MAX',
                        maxLines: 1,
                        softWrap: false,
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
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: speedColor,
                          fontSize: _fontSetSpeed * scale,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.08,
                          shadows: nightStealth
                              ? null
                              : [
                                  Shadow(
                                    color: const Color(0xBB000000),
                                    blurRadius: 6 * scale,
                                    offset: Offset(0, 1.5 * scale),
                                  ),
                                ],
                        ),
                      ),
                    ],
                  ),
                ),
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
                        color: const Color(0xCC000000),
                        blurRadius: 4 * scale,
                        offset: Offset(0, 1.5 * scale),
                      ),
                      Shadow(
                        color: const Color(0x99000000),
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
          SizedBox(height: max(3.0, 6.0 * scale)),
          _AccelRegenMicroBar(
            key: const Key('accel-regen-micro-bar'),
            aEgo: uiState.aEgo,
            scale: scale,
            nightStealth: nightStealth,
          ),
        ],
      ),
    );
  }

  Widget _jetlinkPill() {
    final jl = uiState.jetlink;
    final text = formatJetlinkStatusPill(jl)!;
    final health = evaluateJetlinkHealth(
      jl,
      yoloStatus: uiState.yoloStatus,
      tempC: uiState.yoloTempC,
    );
    final fallback = health == JetlinkHealthStatus.chronosFallback;
    final dotColor = jetlinkHealthDotColor(health);
    return Positioned(
      top: _jetlinkTop * scale,
      right: _jetlinkRight * scale,
      child: _HudPill(
        text: text,
        fill: nightStealth
            ? const Color(0x990B1220)
            : (fallback ? HudColors.jetlinkAmberFill : HudColors.jetlinkTealFill),
        border: nightStealth
            ? dotColor.withValues(alpha: 0.45)
            : (fallback ? HudColors.jetlinkAmber : HudColors.jetlinkTeal),
        scale: scale,
        fontSize: _jetlinkFont,
        padH: 18,
        padV: 8,
        radius: 16,
        pulse: false,
        statusDotColor: dotColor,
        nightStealth: nightStealth,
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
  final Color? statusDotColor;
  final bool nightStealth;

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
    this.statusDotColor,
    this.nightStealth = false,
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
        boxShadow: widget.nightStealth
            ? null
            : [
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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.statusDotColor != null) ...[
            Container(
              key: const Key('jetlink-health-dot'),
              width: max(5.0, 6.0 * widget.scale),
              height: max(5.0, 6.0 * widget.scale),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.nightStealth
                    ? widget.statusDotColor!.withValues(alpha: 0.7)
                    : widget.statusDotColor!,
              ),
            ),
            SizedBox(width: max(5.0, 8.0 * widget.scale)),
          ],
          Text(
            widget.text,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: widget.nightStealth
                  ? const Color(0xB8D8E2EC)
                  : HudColors.white,
              fontSize: widget.fontSize * widget.scale,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
              height: 1.15,
              letterSpacing: 0.25,
            ),
          ),
        ],
      ),
    );

    if (_opacity == null) return child;
    return FadeTransition(opacity: _opacity!, child: child);
  }
}

double max(double a, double b) => a > b ? a : b;

/// Tesla-style 3 px center-zero Accel / Regen / Brake micro-hairline tucked
/// directly beneath the mph readout (140 dp x 3 dp scaled, Night Stealth <= 0.40).
class _AccelRegenMicroBar extends StatelessWidget {
  final double aEgo;
  final double scale;
  final bool nightStealth;

  const _AccelRegenMicroBar({
    super.key,
    required this.aEgo,
    required this.scale,
    required this.nightStealth,
  });

  @override
  Widget build(BuildContext context) {
    final width = 140.0 * scale;
    final height = max(2.0, 3.0 * scale);
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _AccelRegenMicroBarPainter(
          aEgo: aEgo,
          nightStealth: nightStealth,
        ),
      ),
    );
  }
}

class _AccelRegenMicroBarPainter extends CustomPainter {
  final double aEgo;
  final bool nightStealth;

  const _AccelRegenMicroBarPainter({
    required this.aEgo,
    required this.nightStealth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    final trackAlpha = nightStealth ? 0.14 : 0.18;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, r),
      Paint()..color = Colors.white.withValues(alpha: trackAlpha),
    );

    final cx = size.width / 2;
    final maxHalf = size.width / 2;
    final alphaCap = nightStealth ? 0.38 : 0.92;

    if (aEgo > 0.15) {
      final frac = ((aEgo - 0.15) / 2.85).clamp(0.0, 1.0);
      final w = maxHalf * frac;
      final color = Color.lerp(
        HudColors.microAccelStart,
        HudColors.microAccelEnd,
        frac,
      )!
          .withValues(alpha: alphaCap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(cx, 0, w, size.height), r),
        Paint()..color = color,
      );
    } else if (aEgo < -0.15) {
      final heavy = aEgo < -1.4;
      final frac = ((-aEgo - 0.15) / 3.35).clamp(0.0, 1.0);
      final w = maxHalf * frac;
      final baseColor = heavy ? HudColors.microBrake : HudColors.microRegen;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(cx - w, 0, w, size.height), r),
        Paint()..color = baseColor.withValues(alpha: alphaCap),
      );
    }

    // Center-zero hairline tick
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(cx, size.height / 2),
        width: 1.0,
        height: size.height,
      ),
      Paint()..color = Colors.white.withValues(alpha: nightStealth ? 0.25 : 0.45),
    );
  }

  @override
  bool shouldRepaint(_AccelRegenMicroBarPainter old) =>
      old.aEgo != aEgo || old.nightStealth != nightStealth;
}
