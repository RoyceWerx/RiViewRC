// Compact nav-pill route status for RiViewRC.
//
// Shows a subtle dot + tag for the PR #9 route source (Rivian Maps vs Mapbox
// fallback) and a single-line PR #10 hold tag (e.g. `Waiting · Blind Spot`).
// Rendered inside the existing nav cue pills when one is showing, otherwise as
// its own small status pill so the horizon stays unobstructed.

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/nav_guided.dart';

const Color kRivianMapsDot = Color(0xFF2EC4B6); // teal/green
const Color kMapboxDot = Color(0xFFE8A838); // amber fallback
const Color kBlockTagColor = Color(0xFFFFC46B);
const Color kLanePrepTagColor = Color(0xFF7FE7F2);

/// Inline status row: [dot Rivian Maps] [Waiting · Blind Spot] [Prep right lane].
class NavRouteStatusRow extends StatelessWidget {
  final NavGuidedState navGuided;
  final double scale;
  final bool nightStealth;

  const NavRouteStatusRow({
    super.key,
    required this.navGuided,
    required this.scale,
    this.nightStealth = false,
  });

  @override
  Widget build(BuildContext context) {
    final ng = navGuided;
    final src = ng.routeSourceKind;
    final blockTag = formatNavBlockReasonTag(ng);
    final prepTag = blockTag.isEmpty ? formatLanePrepTag(ng) : '';
    final dim = nightStealth ? 0.62 : 1.0;
    final fontSize = 17.0 * scale;

    final children = <Widget>[];
    if (src != NavRouteSource.unknown) {
      final dot = src == NavRouteSource.rivianMaps ? kRivianMapsDot : kMapboxDot;
      children.add(Row(
        key: Key(src == NavRouteSource.rivianMaps
            ? 'route-source-rivian-maps'
            : 'route-source-mapbox'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 11 * scale,
            height: 11 * scale,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dot.withValues(alpha: 0.95 * dim),
              boxShadow: nightStealth
                  ? null
                  : [
                      BoxShadow(
                        color: dot.withValues(alpha: 0.55),
                        blurRadius: 6 * scale,
                      ),
                    ],
            ),
          ),
          SizedBox(width: 7 * scale),
          Text(
            routeSourceLabel(src),
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.92 * dim),
              fontSize: fontSize,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
              height: 1.1,
            ),
          ),
        ],
      ));
    }
    if (blockTag.isNotEmpty) {
      children.add(Text(
        blockTag,
        key: const Key('nav-block-reason-tag'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: kBlockTagColor.withValues(alpha: dim),
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          height: 1.1,
        ),
      ));
    } else if (prepTag.isNotEmpty) {
      children.add(Text(
        prepTag,
        key: const Key('nav-lane-prep-tag'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: kLanePrepTagColor.withValues(alpha: 0.9 * dim),
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          height: 1.1,
        ),
      ));
    }

    if (children.isEmpty) return const SizedBox.shrink();

    return Row(
      key: const Key('nav-route-status-row'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) ...[
            SizedBox(width: 9 * scale),
            Text(
              '·',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.45 * dim),
                fontSize: fontSize,
                height: 1.1,
              ),
            ),
            SizedBox(width: 9 * scale),
          ],
          children[i],
        ],
      ],
    );
  }
}

/// Standalone compact status pill used when no nav cue pill is on screen.
class NavRouteStatusPill extends StatelessWidget {
  final NavGuidedState navGuided;
  final double scale;
  final bool nightStealth;

  const NavRouteStatusPill({
    super.key,
    required this.navGuided,
    required this.scale,
    this.nightStealth = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!navGuided.hasRouteStatus) return const SizedBox.shrink();
    return Container(
      key: const Key('nav-route-status-pill'),
      padding: EdgeInsets.symmetric(
        horizontal: 16 * scale,
        vertical: 7 * scale,
      ),
      decoration: BoxDecoration(
        color: nightStealth ? const Color(0xFF000000) : const Color(0xD90B1220),
        borderRadius: BorderRadius.circular(18 * scale),
        border: Border.all(
          color: nightStealth ? const Color(0x33FFFFFF) : const Color(0x557AC8FF),
          width: 1.4 * scale,
        ),
      ),
      child: NavRouteStatusRow(
        navGuided: navGuided,
        scale: scale,
        nightStealth: nightStealth,
      ),
    );
  }
}
