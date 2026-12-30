// Known R1S tough-spot loader & Haversine route matcher.
//
// Schema for assets/r1s_tough_spots.json:
// [
//   {
//     "lat": 39.8283,
//     "lon": -86.1581,
//     "radius_m": 180.0,
//     "severity": "high",
//     "label": "US-31 Roundabout Apex",
//     "overrides": 4,
//     "rack_lag_events": 3
//   }
// ]

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:opview/services/nav_destination.dart';

class ToughSpot {
  final double lat;
  final double lon;
  final double radiusM;
  final String severity;
  final String label;
  final int overrides;
  final int rackLagEvents;

  const ToughSpot({
    required this.lat,
    required this.lon,
    required this.radiusM,
    required this.severity,
    required this.label,
    required this.overrides,
    required this.rackLagEvents,
  });

  bool get isHighSeverity {
    final s = severity.toLowerCase();
    return s == 'high' || s == 'critical' || overrides >= 3 || rackLagEvents >= 3;
  }

  factory ToughSpot.fromJson(Map<String, dynamic> json) => ToughSpot(
        lat: (json['lat'] as num?)?.toDouble() ?? 0.0,
        lon: (json['lon'] as num?)?.toDouble() ?? 0.0,
        radiusM: (json['radius_m'] as num?)?.toDouble() ?? 150.0,
        severity: (json['severity'] as String?)?.trim() ?? 'medium',
        label: (json['label'] as String?)?.trim() ?? 'Known Tough Spot',
        overrides: (json['overrides'] as num?)?.toInt() ?? 0,
        rackLagEvents: (json['rack_lag_events'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'lat': lat,
        'lon': lon,
        'radius_m': radiusM,
        'severity': severity,
        'label': label,
        'overrides': overrides,
        'rack_lag_events': rackLagEvents,
      };
}

/// Great-circle Haversine distance in meters between two WGS84 points.
double haversineMeters(double lat1, double lon1, double lat2, double lon2) {
  const earthRadiusM = 6371000.0;
  final dLat = _degToRad(lat2 - lat1);
  final dLon = _degToRad(lon2 - lon1);
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(_degToRad(lat1)) *
          math.cos(_degToRad(lat2)) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  return earthRadiusM * c;
}

double _degToRad(double deg) => deg * (math.pi / 180.0);

/// Find all [ToughSpot] entries near the route's destination, waypoints,
/// current GPS position, or along the direct corridor between them.
List<ToughSpot> findToughSpotsForRoute(
  List<ToughSpot> spots, {
  NavDestination? destination,
  double? currentLat,
  double? currentLon,
  double corridorBufferM = 1200.0,
}) {
  if (spots.isEmpty) return const [];

  final routePts = <(double, double)>[];
  if (currentLat != null &&
      currentLon != null &&
      (currentLat != 0.0 || currentLon != 0.0)) {
    routePts.add((currentLat, currentLon));
  }
  if (destination != null) {
    for (final w in destination.waypoints) {
      routePts.add((w.lat, w.lon));
    }
    routePts.add((destination.lat, destination.lon));
  }
  if (routePts.isEmpty) return const [];

  final matched = <ToughSpot>[];
  for (final spot in spots) {
    final threshold = math.max(spot.radiusM, 50.0);
    var hit = false;

    for (final pt in routePts) {
      if (haversineMeters(spot.lat, spot.lon, pt.$1, pt.$2) <= threshold) {
        hit = true;
        break;
      }
    }

    if (!hit && routePts.length >= 2) {
      for (var i = 0; i < routePts.length - 1; i++) {
        final a = routePts[i];
        final b = routePts[i + 1];
        final distM = _pointToSegmentDistanceM(spot.lat, spot.lon, a.$1, a.$2, b.$1, b.$2);
        if (distM <= math.max(threshold, corridorBufferM)) {
          hit = true;
          break;
        }
      }
    }

    if (hit) matched.add(spot);
  }

  matched.sort((a, b) {
    if (a.isHighSeverity != b.isHighSeverity) return a.isHighSeverity ? -1 : 1;
    final ov = b.overrides.compareTo(a.overrides);
    if (ov != 0) return ov;
    return b.rackLagEvents.compareTo(a.rackLagEvents);
  });
  return matched;
}

double _pointToSegmentDistanceM(
  double pLat,
  double pLon,
  double aLat,
  double aLon,
  double bLat,
  double bLon,
) {
  final midLatRad = _degToRad((aLat + bLat) * 0.5);
  const mPerDegLat = 111320.0;
  final mPerDegLon = 111320.0 * math.cos(midLatRad);

  final bx = (bLon - aLon) * mPerDegLon;
  final by = (bLat - aLat) * mPerDegLat;
  final px = (pLon - aLon) * mPerDegLon;
  final py = (pLat - aLat) * mPerDegLat;

  final lenSq = bx * bx + by * by;
  if (lenSq < 1e-3) return math.sqrt(px * px + py * py);
  final t = ((px * bx + py * by) / lenSq).clamp(0.0, 1.0);
  final cx = t * bx;
  final cy = t * by;
  return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
}

/// Loads and caches bundled [ToughSpot] records from assets/r1s_tough_spots.json.
class ToughSpotStore {
  static const String assetPath = 'assets/r1s_tough_spots.json';

  static List<ToughSpot> _cached = const [];
  static bool _loaded = false;

  static List<ToughSpot> get cached => _cached;

  /// Parse JSON string defensively; returns empty list on malformed/empty input.
  static List<ToughSpot> parseJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) return const [];
      final out = <ToughSpot>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          out.add(ToughSpot.fromJson(item));
        } else if (item is Map) {
          out.add(ToughSpot.fromJson(Map<String, dynamic>.from(item)));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Load once from Flutter asset bundle (graceful empty fallback if missing).
  static Future<List<ToughSpot>> loadFromAsset({
    AssetBundle? bundle,
    bool forceReload = false,
  }) async {
    if (_loaded && !forceReload) return _cached;
    try {
      final raw = await (bundle ?? rootBundle).loadString(assetPath);
      _cached = parseJson(raw);
    } catch (_) {
      _cached = const [];
    }
    _loaded = true;
    return _cached;
  }

  /// Allow tests or Demo Mode to inject sample tough spots cleanly.
  static void setForTesting(List<ToughSpot> spots) {
    _cached = List<ToughSpot>.unmodifiable(spots);
    _loaded = true;
  }
}
