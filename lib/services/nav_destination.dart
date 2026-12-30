// Google Maps share target parser & locked opview setNavDestination sender.
//
// Locked JSON contract sent to comma four over local Wi-Fi:
// {
//   "type": "setNavDestination",
//   "lat": 39.8283,
//   "lon": -86.1581,
//   "name": "Destination Name",
//   "address": "Optional Address",
//   "waypoints": [{"lat": 39.81, "lon": -86.14, "name": "Stop 1"}]
// }

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Single intermediate waypoint along a multi-stop route.
class NavWaypoint {
  final double lat;
  final double lon;
  final String? name;

  const NavWaypoint({
    required this.lat,
    required this.lon,
    this.name,
  });

  Map<String, dynamic> toJson() => {
        'lat': lat,
        'lon': lon,
        if (name != null && name!.trim().isNotEmpty) 'name': name!.trim(),
      };

  factory NavWaypoint.fromJson(Map<String, dynamic> json) => NavWaypoint(
        lat: (json['lat'] as num).toDouble(),
        lon: (json['lon'] as num).toDouble(),
        name: json['name'] as String?,
      );

  @override
  bool operator ==(Object other) =>
      other is NavWaypoint &&
      (other.lat - lat).abs() < 1e-6 &&
      (other.lon - lon).abs() < 1e-6 &&
      other.name == name;

  @override
  int get hashCode => Object.hash(lat.toStringAsFixed(5), lon.toStringAsFixed(5), name);
}

/// Parsed destination ready to send to comma four and preview in Park.
class NavDestination {
  final double lat;
  final double lon;
  final String name;
  final String? address;
  final List<NavWaypoint> waypoints;
  final int? etaMinutes;
  final String? firstManeuver;
  final String? sourceUrl;

  const NavDestination({
    required this.lat,
    required this.lon,
    required this.name,
    this.address,
    this.waypoints = const [],
    this.etaMinutes,
    this.firstManeuver,
    this.sourceUrl,
  });

  /// Exact locked opview JSON contract for comma four.
  Map<String, dynamic> toSetNavDestinationJson() => {
        'type': 'setNavDestination',
        'lat': lat,
        'lon': lon,
        'name': name,
        'address': (address != null && address!.trim().isNotEmpty)
            ? address!.trim()
            : null,
        'waypoints': waypoints.map((w) => w.toJson()).toList(growable: false),
      };

  String toSetNavDestinationString() => jsonEncode(toSetNavDestinationJson());

  NavDestination copyWith({
    double? lat,
    double? lon,
    String? name,
    String? address,
    List<NavWaypoint>? waypoints,
    int? etaMinutes,
    String? firstManeuver,
    String? sourceUrl,
  }) =>
      NavDestination(
        lat: lat ?? this.lat,
        lon: lon ?? this.lon,
        name: name ?? this.name,
        address: address ?? this.address,
        waypoints: waypoints ?? this.waypoints,
        etaMinutes: etaMinutes ?? this.etaMinutes,
        firstManeuver: firstManeuver ?? this.firstManeuver,
        sourceUrl: sourceUrl ?? this.sourceUrl,
      );
}

typedef RedirectResolver = Future<String?> Function(Uri shortUrl);

/// Default short-link resolver (follows HTTP redirects with a tight timeout).
Future<String?> defaultResolveRedirect(Uri shortUrl) async {
  final client = http.Client();
  try {
    final req = http.Request('GET', shortUrl)..followRedirects = true;
    final streamed =
        await client.send(req).timeout(const Duration(milliseconds: 3500));
    await streamed.stream.drain<void>().timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {},
        );
    final finalUri = streamed.request?.url;
    if (finalUri != null && finalUri.toString() != shortUrl.toString()) {
      return finalUri.toString();
    }
    return streamed.headers['location'];
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

final _urlExtractRe = RegExp(r'https?://[^\s<>"]+');
final _geoExtractRe = RegExp(r'geo:[^\s<>"]+', caseSensitive: false);
final _latLonPairRe = RegExp(r'(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)');
final _atLatLonRe = RegExp(r'@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)');
final _data3d4dRe = RegExp(r'!3d(-?\d{1,2}\.\d+)!4d(-?\d{1,3}\.\d+)');

bool _validLatLon(double lat, double lon) =>
    lat.isFinite &&
    lon.isFinite &&
    lat >= -90.0 &&
    lat <= 90.0 &&
    lon >= -180.0 &&
    lon <= 180.0 &&
    (lat != 0.0 || lon != 0.0);

(double, double)? _parseLatLonPair(String s) {
  final m = _latLonPairRe.firstMatch(s);
  if (m == null) return null;
  final lat = double.tryParse(m.group(1)!);
  final lon = double.tryParse(m.group(2)!);
  if (lat == null || lon == null || !_validLatLon(lat, lon)) return null;
  return (lat, lon);
}

String _cleanSegmentName(String raw) {
  var s = raw.replaceAll('+', ' ').trim();
  try {
    s = Uri.decodeComponent(s);
  } catch (_) {}
  s = s.replaceAll('+', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

bool _isShortMapsHost(String host) {
  final h = host.toLowerCase();
  return h == 'maps.app.goo.gl' || h == 'goo.gl' || h == 'g.co';
}

/// Parse a shared Google Maps URL, geo: URI, or raw "lat, lon" text into a
/// [NavDestination]. Returns null if no valid coordinates can be extracted.
Future<NavDestination?> parseGoogleMapsInput(
  String rawInput, {
  RedirectResolver? resolveRedirect,
}) async {
  final trimmed = rawInput.trim();
  if (trimmed.isEmpty) return null;

  // 1. Check for geo: URI (standalone or embedded in shared text).
  final geoMatch = _geoExtractRe.firstMatch(trimmed);
  if (geoMatch != null) {
    final geoStr = geoMatch.group(0)!;
    final parsed = _parseGeoUri(geoStr);
    if (parsed != null) return parsed;
  }

  // 2. Check for http(s) URL (standalone or embedded in shared text).
  final urlMatch = _urlExtractRe.firstMatch(trimmed);
  if (urlMatch != null) {
    var urlStr = urlMatch.group(0)!;
    urlStr = urlStr.replaceFirst(RegExp(r'[.,;\]]+$'), '');
    if (urlStr.endsWith(')') && '('.allMatches(urlStr).length < ')'.allMatches(urlStr).length) {
      urlStr = urlStr.substring(0, urlStr.length - 1);
    }
    final uri = Uri.tryParse(urlStr);
    if (uri != null) {
      var targetUri = uri;
      if (_isShortMapsHost(uri.host)) {
        final resolver = resolveRedirect ?? defaultResolveRedirect;
        final resolved = await resolver(uri);
        if (resolved != null && resolved.isNotEmpty) {
          final next = Uri.tryParse(resolved);
          if (next != null) targetUri = next;
        }
      }
      final parsed = _parseGoogleMapsUri(targetUri, rawText: trimmed, sourceUrl: urlStr);
      if (parsed != null) return parsed;
    }
  }

  // 3. Raw "Name @ lat, lon" or "lat, lon" text.
  final pair = _parseLatLonPair(trimmed);
  if (pair != null) {
    var name = trimmed
        .replaceFirst(_latLonPairRe, '')
        .replaceAll('@', '')
        .replaceAll(RegExp(r'[\(\)\[\]]'), '')
        .trim();
    if (name.isEmpty) {
      name = '${pair.$1.toStringAsFixed(4)}, ${pair.$2.toStringAsFixed(4)}';
    }
    return NavDestination(
      lat: pair.$1,
      lon: pair.$2,
      name: name,
    );
  }

  return null;
}

NavDestination? _parseGeoUri(String geoStr) {
  final uri = Uri.tryParse(geoStr);
  if (uri == null || uri.scheme.toLowerCase() != 'geo') return null;

  String? name;
  String? address;
  double? lat;
  double? lon;

  final qParam = uri.queryParameters['q'];
  if (qParam != null && qParam.isNotEmpty) {
    final qPair = _parseLatLonPair(qParam);
    if (qPair != null) {
      lat = qPair.$1;
      lon = qPair.$2;
      final paren = RegExp(r'\(([^)]+)\)').firstMatch(qParam);
      if (paren != null) {
        name = _cleanSegmentName(paren.group(1)!);
      }
    } else {
      name = _cleanSegmentName(qParam);
      address = name;
    }
  }

  if (lat == null || lon == null) {
    final pathPair = _parseLatLonPair(uri.path);
    if (pathPair != null) {
      lat = pathPair.$1;
      lon = pathPair.$2;
    }
  }

  if (lat == null || lon == null || !_validLatLon(lat, lon)) return null;
  final displayName = (name != null && name.isNotEmpty)
      ? name
      : '${lat.toStringAsFixed(4)}, ${lon.toStringAsFixed(4)}';
  return NavDestination(
    lat: lat,
    lon: lon,
    name: displayName,
    address: address,
    sourceUrl: geoStr,
  );
}

NavDestination? _parseGoogleMapsUri(
  Uri uri, {
  required String rawText,
  required String sourceUrl,
}) {
  final full = uri.toString();
  final segments = uri.pathSegments;
  final params = uri.queryParameters;

  final waypoints = <NavWaypoint>[];
  double? destLat;
  double? destLon;
  String? name;
  String? address;

  // A. Multi-stop /maps/dir/<origin>/<stop1>/.../<dest>/@lat,lon
  final dirIdx = segments.indexOf('dir');
  if (dirIdx >= 0 && dirIdx + 1 < segments.length) {
    final stops = <(double, double, String?)>[];
    for (var i = dirIdx + 1; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isEmpty || seg.startsWith('@') || seg.startsWith('data=')) {
        break;
      }
      final pair = _parseLatLonPair(seg);
      if (pair != null) {
        stops.add((pair.$1, pair.$2, null));
      } else {
        final cleaned = _cleanSegmentName(seg);
        if (cleaned.isNotEmpty && cleaned.toLowerCase() != 'current location') {
          name = cleaned;
          address = cleaned;
        }
      }
    }
    if (stops.length >= 2) {
      final last = stops.last;
      destLat = last.$1;
      destLon = last.$2;
      if (stops.length >= 3) {
        for (var i = 1; i < stops.length - 1; i++) {
          waypoints.add(NavWaypoint(
            lat: stops[i].$1,
            lon: stops[i].$2,
            name: stops[i].$3 ?? 'Stop $i',
          ));
        }
      }
    } else if (stops.length == 1) {
      destLat = stops.first.$1;
      destLon = stops.first.$2;
    }
  }

  // B. Query param ?destination=lat,lon & ?waypoints=lat1,lon1|lat2,lon2
  if (params.containsKey('destination')) {
    final d = params['destination']!;
    final p = _parseLatLonPair(d);
    if (p != null) {
      destLat = p.$1;
      destLon = p.$2;
    } else {
      name ??= _cleanSegmentName(d);
    }
  }
  if (params.containsKey('waypoints')) {
    final wpRaw = params['waypoints']!.split('|');
    var idx = 1;
    for (final w in wpRaw) {
      final p = _parseLatLonPair(w);
      if (p != null) {
        waypoints.add(NavWaypoint(lat: p.$1, lon: p.$2, name: 'Stop $idx'));
        idx++;
      }
    }
  }

  // C. /maps/place/<Place+Name>/@lat,lon
  final placeIdx = segments.indexOf('place');
  if (placeIdx >= 0 && placeIdx + 1 < segments.length) {
    final seg = segments[placeIdx + 1];
    if (!seg.startsWith('@') && _parseLatLonPair(seg) == null) {
      final cleaned = _cleanSegmentName(seg);
      if (cleaned.isNotEmpty) {
        name = cleaned;
        address ??= cleaned;
      }
    }
  }

  // D. Query param ?q= or ?query= or ?ll=
  for (final key in const ['q', 'query', 'daddr', 'll']) {
    final val = params[key];
    if (val == null || val.isEmpty) continue;
    final p = _parseLatLonPair(val);
    if (p != null) {
      destLat ??= p.$1;
      destLon ??= p.$2;
      final paren = RegExp(r'\(([^)]+)\)').firstMatch(val);
      if (paren != null) {
        name ??= _cleanSegmentName(paren.group(1)!);
      }
    } else {
      name ??= _cleanSegmentName(val);
      address ??= _cleanSegmentName(val);
    }
  }

  // E. !3d<lat>!4d<lon> (exact pin coords in Google Maps data= payload)
  if (destLat == null || destLon == null) {
    final all3d4d = _data3d4dRe.allMatches(full).toList();
    if (all3d4d.isNotEmpty) {
      final last = all3d4d.last;
      final lat = double.tryParse(last.group(1)!);
      final lon = double.tryParse(last.group(2)!);
      if (lat != null && lon != null && _validLatLon(lat, lon)) {
        destLat = lat;
        destLon = lon;
      }
    }
  }

  // F. @lat,lon camera center fallback
  if (destLat == null || destLon == null) {
    final atMatch = _atLatLonRe.firstMatch(full);
    if (atMatch != null) {
      final lat = double.tryParse(atMatch.group(1)!);
      final lon = double.tryParse(atMatch.group(2)!);
      if (lat != null && lon != null && _validLatLon(lat, lon)) {
        destLat = lat;
        destLon = lon;
      }
    }
  }

  if (destLat == null || destLon == null || !_validLatLon(destLat, destLon)) {
    return null;
  }

  // If the shared text had a human title before the URL, use it as fallback name.
  if (name == null || name.isEmpty) {
    final beforeUrl = rawText.replaceFirst(sourceUrl, '').trim();
    final firstLine = beforeUrl
        .split('\n')
        .map((s) => s.trim())
        .firstWhere((s) => s.isNotEmpty && !s.startsWith('http'), orElse: () => '');
    if (firstLine.isNotEmpty && firstLine.length <= 64) {
      name = firstLine;
    }
  }

  final finalName = (name != null && name.isNotEmpty)
      ? name
      : '${destLat.toStringAsFixed(4)}, ${destLon.toStringAsFixed(4)}';

  return NavDestination(
    lat: destLat,
    lon: destLon,
    name: finalName,
    address: address,
    waypoints: waypoints,
    sourceUrl: sourceUrl,
  );
}

/// Platform channel bridge receiving 1-tap shared Google Maps URLs / geo: URIs
/// from Android (ACTION_SEND / ACTION_VIEW) and iPadOS (openURL / NSUserActivity).
class NavShareBridge {
  static const MethodChannel _channel =
      MethodChannel('org.dragonpilot.opview/nav_share');

  void Function(String sharedText)? _onShared;
  bool _started = false;

  Future<void> start({required void Function(String sharedText) onShared}) async {
    _onShared = onShared;
    if (!_started) {
      _started = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onSharedNav') {
          final text = call.arguments as String?;
          if (text != null && text.trim().isNotEmpty) {
            _onShared?.call(text.trim());
          }
        }
      });
    }
    try {
      final initial = await _channel.invokeMethod<String>('getInitialSharedNav');
      if (initial != null && initial.trim().isNotEmpty) {
        _onShared?.call(initial.trim());
      }
    } catch (_) {
      // Headless tests or platform without handler: safe no-op.
    }
  }

  void dispose() {
    _onShared = null;
  }
}
