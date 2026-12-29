// Tesla-FSD / Rivian-dark standby & connection screen for RiViewRC.
// Shows Royce's Red Canyon 2022 Rivian R1S hero, live 3-step link status pills,
// prominent Interactive Demo CTA, and an expandable Diagnostics log drawer.

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

class ConnectStandbyOverlay extends StatefulWidget {
  final UIState uiState;
  final double scale;
  final VoidCallback? onDemoPressed;

  const ConnectStandbyOverlay({
    super.key,
    required this.uiState,
    required this.scale,
    this.onDemoPressed,
  });

  @override
  State<ConnectStandbyOverlay> createState() => _ConnectStandbyOverlayState();
}

class _ConnectStandbyOverlayState extends State<ConnectStandbyOverlay> {
  bool _showDiagnostics = false;

  _LinkStepState _wifiState(List<String> logs) {
    final joined = logs.join('\n').toLowerCase();
    if (joined.contains('wifi connected') || joined.contains('found comma')) {
      return _LinkStepState.ready;
    }
    return _LinkStepState.searching;
  }

  _LinkStepState _commaState(List<String> logs) {
    final joined = logs.join('\n').toLowerCase();
    if (joined.contains('connection failed') || joined.contains('retry')) {
      return _LinkStepState.retrying;
    }
    if (joined.contains('connecting to') || joined.contains('found comma')) {
      return _LinkStepState.searching;
    }
    return _LinkStepState.waiting;
  }

  String _statusHeadline(List<String> logs) {
    final joined = logs.join('\n').toLowerCase();
    if (joined.contains('found comma') && joined.contains('retry')) {
      return 'comma four found · waiting for stream…';
    }
    if (joined.contains('connecting to')) {
      return 'Connecting to comma four…';
    }
    if (joined.contains('wifi connected')) {
      return 'Searching local Wi-Fi for comma four…';
    }
    return 'Waiting for R1S Wi-Fi link…';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.scale.clamp(0.55, 1.35);
    final logs = widget.uiState.connectionLog;
    final wifi = _wifiState(logs);
    final comma = _commaState(logs);

    return Container(
      key: const Key('connect-standby-overlay'),
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.18),
          radius: 1.05,
          colors: [
            Color(0xFF101C2C),
            Color(0xFF070B13),
            Color(0xFF020408),
          ],
          stops: [0.0, 0.55, 1.0],
        ),
      ),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: 40 * s, vertical: 20 * s),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Brand + vehicle badge
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10 * s,
                      height: 10 * s,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFFD94B27),
                        boxShadow: [
                          BoxShadow(color: Color(0xAAFF6A3D), blurRadius: 10),
                        ],
                      ),
                    ),
                    SizedBox(width: 10 * s),
                    Text(
                      'RiViewRC',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 34 * s,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                      ),
                    ),
                    SizedBox(width: 12 * s),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12 * s,
                        vertical: 4 * s,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: const Color(0x28D94B27),
                        border: Border.all(
                          color: const Color(0x77F47C48),
                          width: 1.1,
                        ),
                      ),
                      child: Text(
                        '2022 R1S · RED CANYON',
                        style: TextStyle(
                          color: const Color(0xFFFFB48A),
                          fontSize: 13 * s,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.1,
                        ),
                      ),
                    ),
                  ],
                ),

                SizedBox(height: 16 * s),

                // Photorealistic Red Canyon R1S hero with soft studio halo
                SizedBox(
                  height: 210 * s,
                  width: 340 * s,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 270 * s,
                        height: 120 * s,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0x44D94B27),
                              blurRadius: 72 * s,
                              spreadRadius: 10 * s,
                            ),
                            BoxShadow(
                              color: const Color(0x282EC4B6),
                              blurRadius: 96 * s,
                              spreadRadius: 6 * s,
                            ),
                          ],
                        ),
                      ),
                      Image.asset(
                        'assets/vehicles/r1s_red_canyon.png',
                        height: 196 * s,
                        fit: BoxFit.contain,
                        errorBuilder: (context, error, stackTrace) => Icon(
                          Icons.directions_car_filled_rounded,
                          size: 92 * s,
                          color: const Color(0xFFD94B27),
                        ),
                      ),
                    ],
                  ),
                ),

                SizedBox(height: 12 * s),

                // Live status headline
                Text(
                  _statusHeadline(logs),
                  style: TextStyle(
                    color: const Color(0xDDE8F1FA),
                    fontSize: 22 * s,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.2,
                  ),
                ),

                SizedBox(height: 16 * s),

                // 3-step link pills: Wi-Fi -> comma four -> Jetlink
                Wrap(
                  spacing: 10 * s,
                  runSpacing: 8 * s,
                  alignment: WrapAlignment.center,
                  children: [
                    _StepPill(
                      icon: Icons.wifi_rounded,
                      label: 'Wi-Fi',
                      state: wifi,
                      scale: s,
                    ),
                    _StepPill(
                      icon: Icons.videocam_rounded,
                      label: 'comma four',
                      state: comma,
                      scale: s,
                    ),
                    _StepPill(
                      icon: Icons.usb_rounded,
                      label: 'Jetlink · Springbock',
                      state: _LinkStepState.waiting,
                      scale: s,
                    ),
                  ],
                ),

                if (widget.onDemoPressed != null) ...[
                  SizedBox(height: 28 * s),
                  _StandbyDemoButton(
                    scale: s,
                    onPressed: widget.onDemoPressed!,
                  ),
                ],

                SizedBox(height: 18 * s),

                // Collapsible diagnostics toggle
                GestureDetector(
                  key: const Key('toggle-connect-diagnostics'),
                  onTap: () =>
                      setState(() => _showDiagnostics = !_showDiagnostics),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 14 * s,
                      vertical: 7 * s,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: const Color(0x990D1623),
                      border: Border.all(
                        color: const Color(0x4488A4BE),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _showDiagnostics
                              ? Icons.expand_less_rounded
                              : Icons.terminal_rounded,
                          size: 16 * s,
                          color: const Color(0xAA9FB5C9),
                        ),
                        SizedBox(width: 6 * s),
                        Text(
                          _showDiagnostics
                              ? 'Hide Diagnostics'
                              : 'Diagnostics (${logs.length})',
                          style: TextStyle(
                            color: const Color(0xBB9FB5C9),
                            fontSize: 13.5 * s,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: _showDiagnostics
                      ? Container(
                          key: const Key('connect-diagnostics-panel'),
                          margin: EdgeInsets.only(top: 12 * s),
                          constraints: BoxConstraints(
                            maxWidth: 680 * s,
                            maxHeight: 150 * s,
                          ),
                          padding: EdgeInsets.all(12 * s),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14 * s),
                            color: const Color(0xCC070C14),
                            border: Border.all(
                              color: const Color(0x337A96B0),
                              width: 1,
                            ),
                          ),
                          child: logs.isEmpty
                              ? Text(
                                  'No connection events yet.',
                                  style: TextStyle(
                                    color: const Color(0x77FFFFFF),
                                    fontSize: 13 * s,
                                    fontFamily: 'monospace',
                                  ),
                                )
                              : ListView(
                                  shrinkWrap: true,
                                  children: logs
                                      .map(
                                        (line) => Text(
                                          line,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: const Color(0x99C7D8E8),
                                            fontSize: 13 * s,
                                            fontFamily: 'monospace',
                                            height: 1.35,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _LinkStepState { ready, searching, retrying, waiting }

class _StepPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final _LinkStepState state;
  final double scale;

  const _StepPill({
    required this.icon,
    required this.label,
    required this.state,
    required this.scale,
  });

  @override
  Widget build(BuildContext context) {
    final (accent, fill) = switch (state) {
      _LinkStepState.ready => (
          const Color(0xFF2EC4B6),
          const Color(0xCC0D2E2C),
        ),
      _LinkStepState.searching => (
          const Color(0xFF3DDCFF),
          const Color(0xCC0E2538),
        ),
      _LinkStepState.retrying => (
          const Color(0xFFE8A838),
          const Color(0xCC33240C),
        ),
      _LinkStepState.waiting => (
          const Color(0xFF7B8FA3),
          const Color(0xAA0C131D),
        ),
    };

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 14 * scale, vertical: 8 * scale),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: fill,
        border: Border.all(color: accent.withValues(alpha: 0.72), width: 1.2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17 * scale, color: accent),
          SizedBox(width: 7 * scale),
          Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: state == _LinkStepState.waiting ? 0.65 : 0.95),
              fontSize: 15 * scale,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _StandbyDemoButton extends StatelessWidget {
  final double scale;
  final VoidCallback onPressed;

  const _StandbyDemoButton({required this.scale, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('try-interactive-demo'),
        onTap: onPressed,
        borderRadius: BorderRadius.circular(28 * scale),
        child: Ink(
          padding: EdgeInsets.symmetric(
            horizontal: 34 * scale,
            vertical: 15 * scale,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28 * scale),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF143854), Color(0xFF0A1B2B)],
            ),
            border: Border.all(color: const Color(0xFF3DDCFF), width: 1.8 * scale),
            boxShadow: [
              BoxShadow(
                color: const Color(0x553DDCFF),
                blurRadius: 24 * scale,
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.play_circle_fill_rounded,
                color: const Color(0xFF3DDCFF),
                size: 30 * scale,
              ),
              SizedBox(width: 10 * scale),
              Text(
                'Try Interactive Demo',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 24 * scale,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
