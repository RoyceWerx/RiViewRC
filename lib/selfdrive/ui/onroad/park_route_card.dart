// Park Route Preview Card — shown ONLY in Park when a destination is loaded.
//
// Hard Level 2 safety rules:
//   - Never implies software can shift out of Park: header explicitly states
//     "Route Ready · Shift to Drive to Engage".
//   - Immediately auto-dismisses when vEgo > 0.5 m/s.
//   - Surfaces matched Known Tough Spot badges from assets/r1s_tough_spots.json.

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/nav_destination.dart';
import 'package:opview/services/tough_spots.dart';

/// Pure gating helper: true only when parked/standstill and not moving.
bool shouldShowParkRouteCard(
  UIState state, {
  bool allowStandstillPreview = false,
}) {
  if (state.vEgo > 0.5) return false;
  if (state.activeDestination == null) return false;
  if (state.gearShifter == 'park') return true;
  return allowStandstillPreview && state.gearShifter.isEmpty;
}

class ParkRouteCard extends StatelessWidget {
  final UIState uiState;
  final List<ToughSpot> toughSpots;
  final VoidCallback? onChangeDestination;
  final VoidCallback? onClearDestination;
  final bool allowStandstillPreview;

  const ParkRouteCard({
    super.key,
    required this.uiState,
    this.toughSpots = const [],
    this.onChangeDestination,
    this.onClearDestination,
    this.allowStandstillPreview = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!shouldShowParkRouteCard(
      uiState,
      allowStandstillPreview: allowStandstillPreview,
    )) {
      return const SizedBox.shrink();
    }

    final NavDestination dest = uiState.activeDestination!;
    final matched = findToughSpotsForRoute(
      toughSpots,
      destination: dest,
      currentLat: uiState.hasGpsFix ? uiState.gpsLatitude : null,
      currentLon: uiState.hasGpsFix ? uiState.gpsLongitude : null,
    );

    final metaParts = <String>[];
    if (dest.etaMinutes != null && dest.etaMinutes! > 0) {
      metaParts.add('${dest.etaMinutes} min ETA');
    }
    if (dest.waypoints.isNotEmpty) {
      final n = dest.waypoints.length;
      metaParts.add('$n ${n == 1 ? 'stop' : 'stops'}');
    }

    return Container(
      key: const Key('park-route-card'),
      constraints: const BoxConstraints(maxWidth: 440),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: const Color(0xEB091019),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: const Color(0xFF22D3EE).withValues(alpha: 0.42),
          width: 1.0,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x88000000),
            blurRadius: 22,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: Color(0xFF22D3EE),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Route Ready · Shift to Drive to Engage',
                  style: TextStyle(
                    color: Color(0xFF22D3EE),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.25,
                  ),
                ),
              ),
              if (onChangeDestination != null)
                InkWell(
                  key: const Key('park-route-change'),
                  onTap: onChangeDestination,
                  borderRadius: BorderRadius.circular(10),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    child: Text(
                      'Change',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              if (onClearDestination != null)
                InkWell(
                  key: const Key('park-route-clear'),
                  onTap: onClearDestination,
                  borderRadius: BorderRadius.circular(10),
                  child: const Padding(
                    padding: EdgeInsets.all(3),
                    child: Icon(Icons.close, color: Colors.white54, size: 16),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  dest.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (metaParts.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  metaParts.join(' · '),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
          if (dest.firstManeuver != null &&
              dest.firstManeuver!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(Icons.turn_right_rounded,
                    color: Colors.white60, size: 15),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    dest.firstManeuver!.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (matched.isNotEmpty) ...[
            const SizedBox(height: 9),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final spot in matched.take(3)) _ToughSpotBadge(spot: spot),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ToughSpotBadge extends StatelessWidget {
  final ToughSpot spot;

  const _ToughSpotBadge({required this.spot});

  @override
  Widget build(BuildContext context) {
    final high = spot.isHighSeverity;
    final accent = high ? const Color(0xFFFF6B57) : const Color(0xFFF59E0B);
    final stats = <String>[];
    if (spot.overrides > 0) stats.add('${spot.overrides} ovr');
    if (spot.rackLagEvents > 0) stats.add('${spot.rackLagEvents} lag');
    final suffix = stats.isEmpty ? '' : ' (${stats.join(', ')})';

    return Container(
      key: Key('tough-spot-badge-${spot.label}'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accent.withValues(alpha: 0.55),
          width: 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.warning_amber_rounded, color: accent, size: 13),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              '${spot.label}$suffix',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: accent,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
