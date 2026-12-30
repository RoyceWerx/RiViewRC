// Park-only Google Maps Destination Search / Paste Bar.
//
// Hard Level 2 safety rule:
//   - Only accessible when in Park (or >= 3 s standstill / Demo Park).
//   - Immediately auto-dismisses the instant vEgo > 0.5 m/s (zero confirmation).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/nav_destination.dart';

class NavDestinationBar extends StatefulWidget {
  final UIState uiState;
  final Future<void> Function(NavDestination dest) onSubmitDestination;
  final VoidCallback onClose;
  final RedirectResolver? resolveRedirect;

  const NavDestinationBar({
    super.key,
    required this.uiState,
    required this.onSubmitDestination,
    required this.onClose,
    this.resolveRedirect,
  });

  @override
  State<NavDestinationBar> createState() => _NavDestinationBarState();
}

class _NavDestinationBarState extends State<NavDestinationBar> {
  final TextEditingController _controller = TextEditingController();
  bool _submitting = false;
  String? _error;

  static const List<NavDestination> _quickDestinations = [
    NavDestination(
      lat: 39.9784,
      lon: -86.1180,
      name: 'US-31 Roundabout Loop',
      address: 'Carmel, IN',
      etaMinutes: 14,
      firstManeuver: 'Right onto US-31 N in 400 ft',
    ),
    NavDestination(
      lat: 39.7684,
      lon: -86.1581,
      name: 'Downtown Indianapolis',
      address: 'Monument Cir, Indianapolis, IN',
      etaMinutes: 22,
      firstManeuver: 'Merge onto I-65 S in 0.4 mi',
    ),
    NavDestination(
      lat: 39.5248,
      lon: -85.7769,
      name: 'Shelbyville Loop',
      address: 'Shelbyville, IN',
      etaMinutes: 28,
      firstManeuver: 'Left onto IN-44 E in 0.2 mi',
    ),
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submitRaw(String raw) async {
    if (_submitting || widget.uiState.vEgo > 0.5) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final parsed = await parseGoogleMapsInput(
      raw,
      resolveRedirect: widget.resolveRedirect,
    );
    if (!mounted) return;
    if (parsed == null) {
      setState(() {
        _submitting = false;
        _error = 'Paste a Google Maps link, geo: URI, or lat, lon';
      });
      return;
    }
    await widget.onSubmitDestination(parsed);
    if (!mounted) return;
    setState(() => _submitting = false);
    widget.onClose();
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (text.isNotEmpty && mounted) {
        _controller.text = text;
        await _submitRaw(text);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    // Hard Level 2 safety rule: never render once moving.
    if (widget.uiState.vEgo > 0.5) return const SizedBox.shrink();

    return Material(
      key: const Key('nav-destination-bar'),
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xF00A1019),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: const Color(0xFF22D3EE).withValues(alpha: 0.45),
            width: 1.0,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x99000000),
              blurRadius: 24,
              offset: Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.navigation_rounded,
                    color: Color(0xFF22D3EE), size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Send Destination (Park Only)',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
                InkWell(
                  key: const Key('nav-destination-close'),
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(12),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.close, color: Colors.white70, size: 18),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('nav-destination-input'),
                    controller: _controller,
                    style: const TextStyle(color: Colors.white, fontSize: 13.5),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xCC121B28),
                      hintText: 'Paste Google Maps link or lat, lon…',
                      hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: Color(0xFF22D3EE),
                          width: 1.2,
                        ),
                      ),
                    ),
                    onSubmitted: _submitRaw,
                  ),
                ),
                const SizedBox(width: 8),
                _ActionPill(
                  key: const Key('nav-destination-paste'),
                  label: 'Paste',
                  onTap: _submitting ? null : _pasteFromClipboard,
                ),
                const SizedBox(width: 6),
                _ActionPill(
                  key: const Key('nav-destination-send'),
                  label: _submitting ? '…' : 'Go',
                  accent: true,
                  onTap: _submitting ? null : () => _submitRaw(_controller.text),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                style: const TextStyle(
                  color: Color(0xFFF59E0B),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final preset in _quickDestinations)
                  InkWell(
                    key: Key('nav-preset-${preset.name}'),
                    onTap: _submitting
                        ? null
                        : () async {
                            await widget.onSubmitDestination(preset);
                            if (mounted) widget.onClose();
                          },
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC131E2D),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                          width: 1.0,
                        ),
                      ),
                      child: Text(
                        preset.name,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionPill extends StatelessWidget {
  final String label;
  final bool accent;
  final VoidCallback? onTap;

  const _ActionPill({
    super.key,
    required this.label,
    this.accent = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: accent ? const Color(0xFF22D3EE) : const Color(0xCC162233),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: accent
                ? const Color(0xFF22D3EE)
                : Colors.white.withValues(alpha: 0.18),
            width: 1.0,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: accent ? const Color(0xFF041016) : Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
