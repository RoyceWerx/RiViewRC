// Host selection helpers for comma discovery and webrtcd URLs.
//
// Android's bonsoir plugin reports the resolved service address via
// InetAddress.hostAddress, which can be an IPv6 link-local literal with a
// zone id, e.g. "fe80::20a:f5ff:feed:a48c%wlan0". Interpolating that into
// "http://$host:5001/stream" throws FormatException: Invalid port, and a
// cached copy would keep the tablet retrying the bad address. These helpers
// keep IPv4 (or a .local hostname) as the connect host and build the stream
// URI so IPv6 literals are bracketed instead of throwing.

import 'dart:async';
import 'dart:io';

/// Looks up IPv4 addresses for [hostname]. Injectable for tests.
typedef Ipv4Lookup = Future<List<String>> Function(String hostname);

/// Trim whitespace, surrounding brackets, and a trailing DNS dot.
String normalizeHost(String host) {
  var h = host.trim();
  if (h.startsWith('[')) {
    final end = h.indexOf(']');
    if (end > 0) {
      // "[fe80::1%wlan0]" or "[fe80::1]:5001" -> inner literal
      h = h.substring(1, end);
    }
  }
  if (h.endsWith('.') && !h.contains(':')) {
    h = h.substring(0, h.length - 1);
  }
  return h;
}

bool isIpv4Host(String host) {
  final addr = InternetAddress.tryParse(normalizeHost(host));
  return addr != null && addr.type == InternetAddressType.IPv4;
}

bool isIpv6Literal(String host) {
  final h = normalizeHost(host);
  if (!h.contains(':')) return false;
  final bare = h.split('%').first;
  return InternetAddress.tryParse(bare)?.type == InternetAddressType.IPv6;
}

/// True for fe80::/10 link-local addresses and any zone-scoped IPv6 literal
/// (contains '%', e.g. "%wlan0").
bool isIpv6LinkLocalHost(String host) {
  final h = normalizeHost(host).toLowerCase();
  if (!h.contains(':')) return false;
  if (h.contains('%')) return true;
  final bare = h;
  final addr = InternetAddress.tryParse(bare);
  if (addr == null || addr.type != InternetAddressType.IPv6) return false;
  final first = addr.rawAddress[0];
  final second = addr.rawAddress[1];
  return first == 0xfe && (second & 0xc0) == 0x80;
}

/// Hosts we are willing to connect to or remember. IPv6 link-local is never
/// cacheable; IPv4, hostnames, and non-link-local IPv6 are.
bool isCacheableConnectHost(String? host) {
  if (host == null) return false;
  final h = normalizeHost(host);
  if (h.isEmpty) return false;
  if (isIpv6LinkLocalHost(h)) return false;
  return true;
}

/// Pick the best connect host from [candidates]: IPv4 first, then a hostname
/// (such as comma-xxxx.local), then a non-link-local IPv6 literal. Never
/// returns an IPv6 link-local address.
String? preferIpv4Host(Iterable<String?> candidates) {
  final cleaned = <String>[];
  for (final c in candidates) {
    if (c == null) continue;
    final h = normalizeHost(c);
    if (h.isEmpty) continue;
    cleaned.add(h);
  }
  for (final h in cleaned) {
    if (isIpv4Host(h)) return h;
  }
  for (final h in cleaned) {
    if (!isIpv6Literal(h) && !isIpv6LinkLocalHost(h)) return h;
  }
  for (final h in cleaned) {
    if (isIpv6Literal(h) && !isIpv6LinkLocalHost(h)) return h;
  }
  return null;
}

/// "comma SSH - tici - [comma-da79b770]" -> "comma-da79b770"
String? deviceIdFromServiceName(String serviceName) {
  final match = RegExp(r'\[(.*?)\]').firstMatch(serviceName);
  final id = match?.group(1)?.trim();
  if (id == null || id.isEmpty) return null;
  return id;
}

Future<List<String>> defaultIpv4Lookup(String hostname) async {
  final results = await InternetAddress.lookup(
    hostname,
    type: InternetAddressType.IPv4,
  ).timeout(const Duration(seconds: 2));
  return [
    for (final a in results)
      if (a.type == InternetAddressType.IPv4) a.address,
  ];
}

Future<String?> _firstIpv4(String hostname, Ipv4Lookup lookup) async {
  try {
    final ips = await lookup(hostname);
    for (final ip in ips) {
      if (isIpv4Host(ip) && ip != '0.0.0.0') return normalizeHost(ip);
    }
  } catch (_) {
    // lookup failed or timed out — caller falls back
  }
  return null;
}

/// Choose the host RiViewRC should connect to for a resolved mDNS service.
///
/// - IPv4 resolved host: used as-is.
/// - Hostname resolved host (Darwin returns e.g. "comma-da79b770.local."):
///   prefer its IPv4 lookup, otherwise keep the hostname.
/// - IPv6 link-local resolved host (Android may return
///   "fe80::...%wlan0"): never returned. Resolve the .local hostname to IPv4
///   if possible, otherwise fall back to the .local hostname.
/// - Returns null only when there is no usable host and no hostname to try.
Future<String?> selectConnectHost({
  required String? resolvedHost,
  required String serviceName,
  Ipv4Lookup? lookup,
}) async {
  final lookupFn = lookup ?? defaultIpv4Lookup;
  final host = resolvedHost == null ? '' : normalizeHost(resolvedHost);
  final deviceId = deviceIdFromServiceName(serviceName);
  final localName = deviceId == null ? null : '${deviceId.toLowerCase()}.local';

  if (host.isNotEmpty && isIpv4Host(host)) return host;

  final hostnames = <String>[];
  if (host.isNotEmpty && !isIpv6Literal(host) && !host.contains(':')) {
    hostnames.add(host);
  }
  if (localName != null && !hostnames.contains(localName)) {
    hostnames.add(localName);
  }

  for (final name in hostnames) {
    final ip = await _firstIpv4(name, lookupFn);
    if (ip != null) return ip;
  }

  if (hostnames.isNotEmpty) return hostnames.first;

  // No hostname candidate. A routable IPv6 literal is usable because
  // buildStreamUri brackets it; link-local is not.
  if (host.isNotEmpty && isIpv6Literal(host) && !isIpv6LinkLocalHost(host)) {
    return host;
  }
  return null;
}
