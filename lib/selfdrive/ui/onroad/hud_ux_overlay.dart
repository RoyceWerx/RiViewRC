// Interactive Tesla-FSD / Rivian-grade HUD UX overlay for RiViewRC:
// 1. One-tap "Flag Moment" button + quick-tag chips + slide-over JSON drawer
// 2. 3D Vector View toggle pill
// 3. Big thumb-friendly collapsible Quick-Control Dock (48dp+ pills)
// 4. Collapsible Jetlink & R1S Telemetry Strip (latency sparkline, steering, lat-G, Chronos amber)
// 5. Night Stealth Mode (strips extra chrome, subtle exit tap target)

import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';
import 'package:opview/selfdrive/ui/onroad/hud_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/nav_destination_bar.dart';
import 'package:opview/selfdrive/ui/onroad/park_review_sheet.dart';
import 'package:opview/selfdrive/ui/onroad/park_route_card.dart';
import 'package:opview/services/nav_destination.dart';
import 'package:opview/services/tough_spots.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/stereo_chimes.dart';

class HudUxOverlay extends StatefulWidget {
  final UIState uiState;
  final HudUxController uxController;
  final String source; // 'live' | 'demo'
  final String scenarioLabel;
  final double bottomInset;
  final ValueListenable<double>? chromeOpacityNotifier;
  final VoidCallback? onChromeInteraction;
  final Future<void> Function(NavDestination dest)? onSendNavDestination;
  final List<ToughSpot>? toughSpots;

  const HudUxOverlay({
    super.key,
    required this.uiState,
    required this.uxController,
    required this.source,
    this.scenarioLabel = '',
    this.bottomInset = 0,
    this.chromeOpacityNotifier,
    this.onChromeInteraction,
    this.onSendNavDestination,
    this.toughSpots,
  });

  @override
  State<HudUxOverlay> createState() => _HudUxOverlayState();
}

class _HudUxOverlayState extends State<HudUxOverlay> {
  bool _drawerOpen = false;
  bool _parkReviewOpen = false;
  bool _navSearchOpen = false;

  @override
  void initState() {
    super.initState();
    widget.uiState.addListener(_onUiStateChanged);
  }

  @override
  void didUpdateWidget(covariant HudUxOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uiState != widget.uiState) {
      oldWidget.uiState.removeListener(_onUiStateChanged);
      widget.uiState.addListener(_onUiStateChanged);
    }
  }

  @override
  void dispose() {
    widget.uiState.removeListener(_onUiStateChanged);
    super.dispose();
  }

  void _onUiStateChanged() {
    widget.uxController.evaluateAutoFlag(
      uiState: widget.uiState,
      source: widget.source,
      scenario: widget.scenarioLabel,
    );
    // Hard safety rule: if vEgo > 0.5 m/s while Park Review sheet is open,
    // immediately auto-dismiss with zero confirmation dialog.
    if ((_parkReviewOpen || _navSearchOpen) && widget.uiState.vEgo > 0.5 && mounted) {
      setState(() {
        _parkReviewOpen = false;
        _navSearchOpen = false;
      });
    }
  }

  void _openDrawer() => setState(() => _drawerOpen = true);
  void _closeDrawer() => setState(() => _drawerOpen = false);

  void _openParkReview() {
    if (widget.uiState.vEgo > 0.5) return;
    if (!widget.uxController.isParkedOrStandstill(widget.uiState)) return;
    setState(() => _parkReviewOpen = true);
  }

  void _closeParkReview() => setState(() => _parkReviewOpen = false);

  void _openNavSearch() {
    if (widget.uiState.vEgo > 0.5) return;
    if (!widget.uxController.isParkedOrStandstill(widget.uiState)) return;
    setState(() => _navSearchOpen = true);
  }

  void _closeNavSearch() => setState(() => _navSearchOpen = false);

  Future<void> _submitDestination(NavDestination dest) async {
    if (widget.onSendNavDestination != null) {
      await widget.onSendNavDestination!(dest);
    } else {
      widget.uiState.setActiveDestination(dest);
    }
  }

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[
      widget.uxController,
      widget.uiState,
      if (widget.chromeOpacityNotifier != null) widget.chromeOpacityNotifier!,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final ux = widget.uxController;
        final chromeAlpha =
            (widget.chromeOpacityNotifier?.value ?? 1.0).clamp(0.0, 1.0);

        // Night Stealth strips all extra chrome, leaving only a subtle exit target.
        if (ux.nightStealthEnabled) {
          return SafeArea(
            child: Stack(
              children: [
                Positioned(
                  top: 12,
                  right: 16,
                  child: _StealthExitPill(
                    onTap: ux.toggleNightStealth,
                  ),
                ),
              ],
            ),
          );
        }

        return SafeArea(
          child: Stack(
            children: [
              // Top-right unified mode controls (glides up when Telemetry Strip replaces top Jetlink pill)
              AnimatedPositioned(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                top: ux.telemetryStripOpen ? 46 : 104,
                right: 18,
                child: Listener(
                  onPointerDown: (_) => widget.onChromeInteraction?.call(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        opacity: chromeAlpha,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        if (widget.uiState.vEgo <= 0.5 &&
                            ux.isParkedOrStandstill(widget.uiState)) ...[
                          _MiniTogglePill(
                            key: const Key('toggle-nav-destination'),
                            icon: Icons.navigation_rounded,
                            label: 'Dest',
                            active: _navSearchOpen ||
                                widget.uiState.activeDestination != null,
                            accent: const Color(0xFF22D3EE),
                            onTap: _openNavSearch,
                          ),
                          const SizedBox(width: 8),
                        ],
                        _MiniTogglePill(
                          key: const Key('toggle-vector-view'),
                          icon: ux.vectorViewEnabled
                              ? Icons.videocam_rounded
                              : Icons.view_in_ar_rounded,
                          label: ux.vectorViewEnabled ? '3D Vector' : 'Camera',
                          active: ux.vectorViewEnabled,
                          accent: const Color(0xFF3DDCFF),
                          onTap: ux.toggleVectorView,
                        ),
                        if (!ux.vectorViewEnabled) ...[
                          const SizedBox(width: 8),
                          _MiniTogglePill(
                            key: const Key('toggle-ar-density'),
                            icon: ux.arMinimal
                                ? Icons.layers_clear_rounded
                                : Icons.layers_rounded,
                            label: ux.arMinimal ? 'AR: Minimal' : 'AR: Full',
                            active: !ux.arMinimal,
                            accent: const Color(0xFF2DD4BF),
                            onTap: ux.toggleArDensity,
                          ),
                        ],
                        const SizedBox(width: 8),
                        _MiniTogglePill(
                          key: const Key('toggle-telemetry-strip'),
                          icon: Icons.monitor_heart_rounded,
                          label: 'Telemetry',
                          active: ux.telemetryStripOpen,
                          accent: const Color(0xFF2EC4B6),
                          onTap: ux.toggleTelemetryStrip,
                        ),
                        const SizedBox(width: 8),
                        _MiniTogglePill(
                          key: const Key('toggle-night-stealth'),
                          icon: Icons.nightlight_round,
                          label: 'Stealth',
                          active: ux.nightStealthEnabled,
                          accent: const Color(0xFF8EA8C3),
                          onTap: ux.toggleNightStealth,
                        ),
                      ],
                    ),
                      ),
                    if (ux.telemetryStripOpen) ...[
                      const SizedBox(height: 8),
                      _JetlinkTelemetryStrip(uiState: widget.uiState),
                    ],
                  ],
                ),
                ),
              ),

              // Right-edge thumb-friendly "Flag Moment" button + quick-tag chips
              Positioned(
                right: 18,
                bottom: widget.bottomInset + 82,
                child: _FlagMomentCluster(
                  uiState: widget.uiState,
                  ux: ux,
                  source: widget.source,
                  scenarioLabel: widget.scenarioLabel,
                  onOpenDrawer: _openDrawer,
                  onOpenParkReview: _openParkReview,
                ),
              ),

              // Bottom collapsible thumb-friendly Quick-Control Dock
              Positioned(
                left: 16,
                right: 16,
                bottom: widget.bottomInset + 12,
                child: Center(
                  child: Listener(
                    onPointerDown: (_) => widget.onChromeInteraction?.call(),
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 180),
                      opacity: ux.quickDockOpen ? 1.0 : chromeAlpha,
                      child: _QuickControlDock(ux: ux),
                    ),
                  ),
                ),
              ),

              // Park-only Route Preview Card (never shown when vEgo > 0.5 m/s)
              if (!_navSearchOpen &&
                  shouldShowParkRouteCard(
                    widget.uiState,
                    allowStandstillPreview:
                        ux.isParkedOrStandstill(widget.uiState),
                  ))
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: widget.bottomInset + 84,
                  child: Center(
                    child: ParkRouteCard(
                      uiState: widget.uiState,
                      toughSpots: widget.toughSpots ?? ToughSpotStore.cached,
                      allowStandstillPreview:
                          ux.isParkedOrStandstill(widget.uiState),
                      onChangeDestination: _openNavSearch,
                      onClearDestination: widget.uiState.clearActiveDestination,
                    ),
                  ),
                ),

              // Park-only Destination Search Bar (auto-dismisses when vEgo > 0.5 m/s)
              if (_navSearchOpen &&
                  widget.uiState.vEgo <= 0.5 &&
                  ux.isParkedOrStandstill(widget.uiState))
                Positioned(
                  left: 24,
                  right: 24,
                  top: 112,
                  child: Center(
                    child: NavDestinationBar(
                      uiState: widget.uiState,
                      onSubmitDestination: _submitDestination,
                      onClose: _closeNavSearch,
                    ),
                  ),
                ),

              // Park-only 1-tap Review Sheet (never shown when vEgo > 0.5 m/s)
              if (_parkReviewOpen &&
                  widget.uiState.vEgo <= 0.5 &&
                  ux.isParkedOrStandstill(widget.uiState))
                ParkReviewSheet(
                  store: ux.flaggedMoments,
                  onClose: _closeParkReview,
                ),

              // Slide-over Flagged Moments drawer
              if (_drawerOpen)
                _FlaggedMomentsDrawer(
                  store: ux.flaggedMoments,
                  onClose: _closeDrawer,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _StealthExitPill extends StatelessWidget {
  final VoidCallback onTap;

  const _StealthExitPill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('exit-night-stealth'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xCC000000),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x38FFFFFF)),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.nightlight_round, color: Color(0x88FFFFFF), size: 16),
              SizedBox(width: 6),
              Text(
                'Exit Stealth',
                style: TextStyle(
                  color: Color(0x99FFFFFF),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniTogglePill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _MiniTogglePill({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: active
                  ? [
                      accent.withValues(alpha: 0.30),
                      accent.withValues(alpha: 0.16),
                    ]
                  : const [Color(0xD8131E2E), Color(0xD8080E17)],
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: active ? accent.withValues(alpha: 0.90) : const Color(0x3DFFFFFF),
              width: 1.0,
            ),
            boxShadow: [
              if (active)
                BoxShadow(
                  color: accent.withValues(alpha: 0.22),
                  blurRadius: 12,
                ),
              const BoxShadow(
                color: Color(0x66000000),
                blurRadius: 10,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: active ? accent : Colors.white70, size: 16),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Feature 4: Collapsible Jetlink & R1S Telemetry Strip.
class _JetlinkTelemetryStrip extends StatelessWidget {
  final UIState uiState;

  const _JetlinkTelemetryStrip({required this.uiState});

  @override
  Widget build(BuildContext context) {
    final jl = uiState.jetlink;
    final isChronosFallback = jl.fallbackActive && !jl.bigActive;
    final accent =
        isChronosFallback ? HudColors.jetlinkAmber : HudColors.jetlinkTeal;
    final bgColor = isChronosFallback
        ? const Color(0xE83D2806)
        : const Color(0xD80A111D);

    final runnerLabel = formatJetlinkStatusPill(jl) ??
        (isChronosFallback
            ? '${jl.modelName.isNotEmpty ? jl.modelName : "Chronos"} · Fallback'
            : '${jl.modelName.isNotEmpty ? jl.modelName : "Springbock"} · USB 3');
    final latencyText =
        jl.frameTimeMs > 0 ? '${jl.frameTimeMs.round()} ms' : '-- ms';
    final steer = uiState.steeringAngleDeg;
    final steerText = '${steer >= 0 ? "+" : ""}${steer.toStringAsFixed(1)}°';
    final latG = uiState.lateralG;
    final latGText = '${latG.abs().toStringAsFixed(2)} g';

    return Container(
      key: const Key('telemetry-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isChronosFallback
              ? [const Color(0xEC4D3208), bgColor]
              : [const Color(0xE0121E2E), bgColor],
        ),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: isChronosFallback ? accent : accent.withValues(alpha: 0.72),
          width: isChronosFallback ? 1.6 : 1.0,
        ),
        boxShadow: [
          if (isChronosFallback)
            BoxShadow(
              color: HudColors.jetlinkAmber.withValues(alpha: 0.35),
              blurRadius: 14,
            ),
          const BoxShadow(
            color: Color(0x70000000),
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Model runner + USB 3 / Chronos amber warning
          Icon(
            isChronosFallback
                ? Icons.warning_amber_rounded
                : Icons.usb_rounded,
            color: accent,
            size: 16,
          ),
          const SizedBox(width: 6),
          Text(
            runnerLabel,
            key: const Key('telemetry-runner-label'),
            style: TextStyle(
              color: isChronosFallback ? const Color(0xFFFFDFA0) : Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          _vDivider(),
          // Latency + sparkline
          Text(
            latencyText,
            key: const Key('telemetry-latency-text'),
            style: TextStyle(
              color: accent,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 48,
            height: 18,
            child: CustomPaint(
              painter: _SparklinePainter(
                samples: uiState.jetlinkLatencyHistory,
                color: accent,
              ),
            ),
          ),
          _vDivider(),
          // Steering angle + mini bar
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'STR $steerText',
                key: const Key('telemetry-steer-text'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
              fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 2),
              _SignedBar(
                value: (steer / 45.0).clamp(-1.0, 1.0),
                color: const Color(0xFF3DDCFF),
                width: 48,
              ),
            ],
          ),
          _vDivider(),
          // Lateral-G meter
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'LAT $latGText',
                key: const Key('telemetry-latg-text'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
              fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 2),
              _SignedBar(
                value: (latG / 0.5).clamp(-1.0, 1.0),
                color: latG.abs() > 0.30
                    ? HudColors.jetlinkAmber
                    : const Color(0xFF2EC4B6),
                width: 48,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _vDivider() => Container(
        margin: const EdgeInsets.symmetric(horizontal: 10),
        width: 1,
        height: 22,
        color: const Color(0x33FFFFFF),
      );
}

class _SignedBar extends StatelessWidget {
  final double value; // -1..1
  final Color color;
  final double width;

  const _SignedBar({
    required this.value,
    required this.color,
    required this.width,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: 4,
      child: CustomPaint(
        painter: _SignedBarPainter(value: value, color: color),
      ),
    );
  }
}

class _SignedBarPainter extends CustomPainter {
  final double value;
  final Color color;

  _SignedBarPainter({required this.value, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final bg = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(2),
    );
    canvas.drawRRect(bg, Paint()..color = const Color(0x33FFFFFF));

    final mid = size.width * 0.5;
    final dx = value.clamp(-1.0, 1.0) * mid;
    final left = dx >= 0 ? mid : mid + dx;
    final rect = Rect.fromLTWH(left, 0, max(2.0, dx.abs()), size.height);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(2)),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_SignedBarPainter old) =>
      old.value != value || old.color != color;
}

class _SparklinePainter extends CustomPainter {
  final List<double> samples;
  final Color color;

  _SparklinePainter({required this.samples, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty) {
      canvas.drawLine(
        Offset(0, size.height * 0.5),
        Offset(size.width, size.height * 0.5),
        Paint()
          ..color = color.withValues(alpha: 0.35)
          ..strokeWidth = 1.2,
      );
      return;
    }

    final minV = samples.reduce(min);
    final maxV = samples.reduce(max);
    final span = max(8.0, maxV - minV);
    final path = Path();
    for (int i = 0; i < samples.length; i++) {
      final x = samples.length == 1
          ? size.width
          : (i / (samples.length - 1)) * size.width;
      final norm = ((samples[i] - minV) / span).clamp(0.0, 1.0);
      final y = size.height - norm * (size.height - 3) - 1.5;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparklinePainter old) =>
      old.samples.length != samples.length ||
      old.color != color ||
      (samples.isNotEmpty &&
          old.samples.isNotEmpty &&
          old.samples.last != samples.last);
}

/// Feature 1: One-tap "Flag Moment" button + instant quick-tag chips + count badge.
class _FlagMomentCluster extends StatelessWidget {
  final UIState uiState;
  final HudUxController ux;
  final String source;
  final String scenarioLabel;
  final VoidCallback onOpenDrawer;
  final VoidCallback onOpenParkReview;

  const _FlagMomentCluster({
    required this.uiState,
    required this.ux,
    required this.source,
    required this.scenarioLabel,
    required this.onOpenDrawer,
    required this.onOpenParkReview,
  });

  @override
  Widget build(BuildContext context) {
    final store = ux.flaggedMoments;
    final activeMoment = store.activeQuickTagMoment;

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (activeMoment != null) ...[
          Container(
            key: const Key('flag-quick-tag-bar'),
            constraints: BoxConstraints(
              maxWidth: max(220.0, MediaQuery.of(context).size.width * 0.62),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xEB0B1220),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0x88FF9F43)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Tag:',
                  style: TextStyle(
                    color: Color(0xFFFFC98B),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                for (final tag in kFlagMomentQuickTags) ...[
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: Key('quick-tag-$tag'),
                        onTap: () => store.updateTag(activeMoment.id, tag),
                        borderRadius: BorderRadius.circular(12),
                        child: Ink(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1D2D44),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFF3DDCFF)),
                          ),
                          child: Text(
                            tag,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
        ],
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // Primary thumb-friendly one-tap Flag Moment button (>=56dp)
            Material(
              color: Colors.transparent,
              child: InkWell(
                key: const Key('flag-moment-button'),
                onTap: () {
                  ux.flagCurrentMoment(
                    uiState: uiState,
                    source: source,
                    scenario: scenarioLabel,
                  );
                },
                borderRadius: BorderRadius.circular(28),
                child: Ink(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFFE4572E), Color(0xFFB33219)],
                    ),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: const Color(0xFFFFB48A),
                      width: 1.2,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x66D94B27),
                        blurRadius: 18,
                      ),
                      BoxShadow(
                        color: Color(0x70000000),
                        blurRadius: 12,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.flag_rounded,
                          color: Colors.white, size: 22),
                      const SizedBox(width: 8),
                      const Text(
                        'Flag Moment',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (store.count > 0) ...[
                        const SizedBox(width: 8),
                        Container(
                          key: const Key('flag-moment-count'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0B101A),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${store.count}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            // Park-only Review (N) chip + compact drawer opener for saved 5090 clips
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (ux.isParkedOrStandstill(uiState) &&
                    uiState.vEgo <= 0.5 &&
                    store.unreviewedCount > 0) ...[
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      key: const Key('open-park-review'),
                      onTap: onOpenParkReview,
                      borderRadius: BorderRadius.circular(14),
                      child: Ink(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xE00B2538),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFF22D3EE)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.rate_review_rounded,
                                color: Color(0xFF22D3EE), size: 14),
                            const SizedBox(width: 5),
                            Text(
                              'Review (${store.unreviewedCount})',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: const Key('open-flagged-drawer'),
                    onTap: onOpenDrawer,
                    borderRadius: BorderRadius.circular(14),
                    child: Ink(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC0B101A),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0x44FFFFFF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.bookmarks_rounded,
                              color: Color(0xFFFFC98B), size: 14),
                          const SizedBox(width: 5),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            child: Text(
                              '5090 Clips (${store.count})',
                              key: ValueKey<int>(store.count),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// Feature 3: Big thumb-friendly collapsible Quick-Control Dock (48dp+ pills).
class _QuickControlDock extends StatelessWidget {
  final HudUxController ux;

  const _QuickControlDock({required this.ux});

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: DecoratedBox(
        key: const Key('quick-control-dock'),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xEB111C2D), Color(0xF0070C15)],
          ),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0x4D7AC8FF), width: 1.0),
          boxShadow: const [
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 22,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                key: const Key('toggle-quick-dock'),
                onTap: ux.toggleQuickDock,
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        ux.quickDockOpen
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.tune_rounded,
                        color: const Color(0xFF3DDCFF),
                        size: 18,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        ux.quickDockOpen
                            ? 'Quick Controls'
                            : 'Controls · ${ux.triggerMode.shortLabel} · ${ux.personality.label}',
                        style: const TextStyle(
                          color: Color(0xFFD6F6FF),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (ux.quickDockOpen) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    _DockPill(
                      key: const Key('dock-trigger-mode'),
                      icon: ux.triggerMode == NavTriggerMode.auto
                          ? Icons.bolt_rounded
                          : Icons.turn_right_rounded,
                      title: 'Nav Trigger',
                      value: ux.triggerMode.label,
                      active: ux.triggerMode == NavTriggerMode.auto,
                      accent: const Color(0xFF3DDCFF),
                      onTap: ux.toggleTriggerMode,
                    ),
                    _DockPill(
                      key: const Key('dock-personality'),
                      icon: Icons.speed_rounded,
                      title: 'Personality',
                      value: ux.personality.label,
                      active: true,
                      accent: switch (ux.personality) {
                        DrivingPersonality.chill => const Color(0xFF2EC4B6),
                        DrivingPersonality.standard => const Color(0xFF3DDCFF),
                        DrivingPersonality.aggressive =>
                          const Color(0xFFE8A838),
                      },
                      onTap: ux.cyclePersonality,
                    ),
                    _DockPill(
                      key: const Key('dock-speed-limit'),
                      icon: Icons.add_road_rounded,
                      title: 'Speed Limit',
                      value: ux.speedLimitAssistPlus5 ? '+5 mph' : 'Off',
                      active: ux.speedLimitAssistPlus5,
                      accent: const Color(0xFF2EC4B6),
                      onTap: ux.toggleSpeedLimitAssistPlus5,
                    ),
                    _DockPill(
                      key: const Key('dock-chimes'),
                      icon: Icons.spatial_audio_rounded,
                      title: 'Chimes',
                      value: ux.chimeMode.label,
                      active: ux.chimeMode != ChimeMode.muted,
                      accent: ux.chimeMode == ChimeMode.safetyOnly
                          ? const Color(0xFFE8A838)
                          : const Color(0xFF80D8A6),
                      onTap: ux.cycleChimeMode,
                    ),
                    _DockPill(
                      key: const Key('dock-adaptive-ar'),
                      icon: Icons.auto_awesome_rounded,
                      title: 'Adaptive AR',
                      value: ux.adaptiveArEnabled ? 'On' : 'Full AR',
                      active: ux.adaptiveArEnabled,
                      accent: const Color(0xFF2DD4BF),
                      onTap: ux.toggleAdaptiveAr,
                    ),
                    _DockPill(
                      key: const Key('dock-auto-stealth'),
                      icon: Icons.brightness_auto_rounded,
                      title: 'Auto Stealth',
                      value: ux.autoStealthEnabled
                          ? (ux.manualStealthOverrideActive ? 'Manual' : 'On')
                          : 'Off',
                      active: ux.autoStealthEnabled && !ux.manualStealthOverrideActive,
                      accent: const Color(0xFF818CF8),
                      onTap: ux.toggleAutoStealth,
                    ),
                    _DockPill(
                      key: const Key('dock-curb-margin'),
                      icon: Icons.border_outer_rounded,
                      title: 'Curb Margin',
                      value: ux.curbMarginEnabled ? 'On' : 'Hidden',
                      active: ux.curbMarginEnabled,
                      accent: const Color(0xFF3DDC97),
                      onTap: ux.toggleCurbMargin,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DockPill extends StatelessWidget {
  final IconData icon;
  final String title;
  final String value;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _DockPill({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.active,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: active
                  ? [
                      accent.withValues(alpha: 0.28),
                      accent.withValues(alpha: 0.14),
                    ]
                  : const [Color(0xFF182233), Color(0xFF101724)],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: active ? accent.withValues(alpha: 0.88) : const Color(0x36FFFFFF),
              width: 1.0,
            ),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: accent.withValues(alpha: 0.18),
                      blurRadius: 10,
                    ),
                  ]
                : null,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36, minWidth: 118),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: active ? accent : Colors.white54, size: 22),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      value,
                      style: TextStyle(
                        color: active ? Colors.white : Colors.white70,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Slide-over drawer for reviewing, re-tagging, and deleting 5090 training clips.
class _FlaggedMomentsDrawer extends StatefulWidget {
  final FlaggedMomentStore store;
  final VoidCallback onClose;

  const _FlaggedMomentsDrawer({
    required this.store,
    required this.onClose,
  });

  @override
  State<_FlaggedMomentsDrawer> createState() => _FlaggedMomentsDrawerState();
}

class _FlaggedMomentsDrawerState extends State<_FlaggedMomentsDrawer> {
  String _exportStatus = '';

  FlaggedMomentStore get store => widget.store;
  VoidCallback get onClose => widget.onClose;

  Future<void> _exportManifest() async {
    final path = await store.exportLoraManifest();
    if (!mounted) return;
    setState(() {
      _exportStatus = path.isEmpty
          ? 'Export failed — could not write $kLoraManifestFilename'
          : 'Exported ${store.count} moment${store.count == 1 ? '' : 's'} → $path';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Stack(
        children: [
          GestureDetector(
            onTap: onClose,
            child: Container(color: const Color(0x88000000)),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              key: const Key('flagged-moments-drawer'),
              width: min(440.0, MediaQuery.of(context).size.width * 0.85),
              height: double.infinity,
              decoration: const BoxDecoration(
                color: Color(0xF50B111C),
                border: Border(
                  left: BorderSide(color: Color(0x553DDCFF), width: 1.5),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 12, 10),
                    child: Row(
                      children: [
                        const Icon(Icons.flag_rounded,
                            color: Color(0xFFFF9F43), size: 22),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '5090 Flagged Moments (${store.count})',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (store.count > 0)
                          TextButton(
                            key: const Key('clear-all-moments'),
                            onPressed: store.clearAll,
                            child: const Text(
                              'Clear All',
                              style: TextStyle(color: Color(0xFFFF7675)),
                            ),
                          ),
                        IconButton(
                          key: const Key('close-flagged-drawer'),
                          onPressed: onClose,
                          icon: const Icon(Icons.close_rounded,
                              color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF101928),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0x33FFFFFF)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Local JSON Bookmark File',
                          style: TextStyle(
                            color: Color(0xFF3DDCFF),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          store.storageFilePath,
                          key: const Key('flagged-json-path'),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11,
                            fontFamily: 'monospace',
              fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            key: const Key('export-5090-manifest'),
                            onPressed: _exportManifest,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF1E4E6B),
                              foregroundColor: Colors.white,
                              padding:
                                  const EdgeInsets.symmetric(vertical: 12),
                            ),
                            icon: const Icon(Icons.ios_share_rounded, size: 18),
                            label: const Text(
                              'Export 5090_manifest.json',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_exportStatus.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 6, 18, 0),
                      child: Text(
                        _exportStatus,
                        key: const Key('export-5090-manifest-status'),
                        style: const TextStyle(
                          color: Color(0xFF80D8A6),
                          fontSize: 11,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: store.moments.isEmpty
                        ? const Center(
                            child: Text(
                              'Tap "Flag Moment" during a drive or demo\nto save timestamps for RTX 5090 LoRA clips.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 13,
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                            itemCount: store.moments.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, idx) {
                              final m = store.moments[idx];
                              return _MomentCard(
                                moment: m,
                                onRetag: (tag) => store.updateTag(m.id, tag),
                                onDelete: () => store.deleteMoment(m.id),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MomentCard extends StatelessWidget {
  final FlaggedMoment moment;
  final ValueChanged<String> onRetag;
  final VoidCallback onDelete;

  const _MomentCard({
    required this.moment,
    required this.onRetag,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final contextLabel = moment.scenario.isNotEmpty
        ? '${moment.source.toUpperCase()} · ${moment.scenario}'
        : moment.route.isNotEmpty
            ? '${moment.source.toUpperCase()} · ${moment.route}'
            : moment.source.toUpperCase();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF121C2D),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x33FFFFFF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: moment.tag == 'Unlabeled'
                      ? const Color(0x33FFFFFF)
                      : const Color(0x33FF9F43),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: moment.tag == 'Unlabeled'
                        ? const Color(0x55FFFFFF)
                        : const Color(0xFFFF9F43),
                  ),
                ),
                child: Text(
                  moment.tag,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  contextLabel,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF8ECAE6),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: Key('delete-moment-${moment.id}'),
                onPressed: onDelete,
                constraints: const BoxConstraints(),
                padding: const EdgeInsets.all(4),
                icon: const Icon(Icons.delete_outline_rounded,
                    color: Colors.white54, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${moment.speedMph.round()} mph · ${moment.modelRunner} (${moment.jetlinkLatencyMs.round()} ms) · STR ${moment.steeringAngleDeg.toStringAsFixed(1)}° · ${moment.lateralG.abs().toStringAsFixed(2)}g',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontFamily: 'monospace',
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          if (moment.maneuverCue.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              moment.maneuverCue,
              style: const TextStyle(
                color: Color(0xFF3DDCFF),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            moment.timestampIso,
            style: const TextStyle(
              color: Colors.white38,
              fontSize: 10,
              fontFamily: 'monospace',
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in kFlagMomentQuickTags)
                GestureDetector(
                  onTap: () => onRetag(tag),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: moment.tag == tag
                          ? const Color(0x443DDCFF)
                          : const Color(0xFF1A2538),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: moment.tag == tag
                            ? const Color(0xFF3DDCFF)
                            : const Color(0x33FFFFFF),
                      ),
                    ),
                    child: Text(
                      tag,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
