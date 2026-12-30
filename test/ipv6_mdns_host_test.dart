import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/host_address.dart';
import 'package:opview/system/webrtc/webrtcd_api.dart';

void main() {
  const linkLocal = 'fe80::20a:f5ff:feed:a48c%wlan0';
  const service = 'comma SSH - tici - [comma-da79b770]';

  group('IPv6 link-local detection', () {
    test('rejects the observed fe80::…%wlan0 address as a connect/cache host', () {
      expect(isIpv6LinkLocalHost(linkLocal), isTrue);
      expect(isCacheableConnectHost(linkLocal), isFalse);
      expect(isIpv6LinkLocalHost('fe80::1'), isTrue);
      expect(isIpv6LinkLocalHost('[fe80::20a:f5ff:feed:a48c%wlan0]'), isTrue);
    });

    test('accepts IPv4 and .local hostnames', () {
      expect(isCacheableConnectHost('192.168.14.28'), isTrue);
      expect(isCacheableConnectHost('comma-da79b770.local'), isTrue);
      expect(isIpv4Host('192.168.14.28'), isTrue);
      expect(isIpv6LinkLocalHost('192.168.14.28'), isFalse);
      expect(isIpv6LinkLocalHost('comma-da79b770.local'), isFalse);
    });
  });

  group('preferIpv4Host', () {
    test('prefers IPv4 over link-local IPv6 and hostnames', () {
      expect(
        preferIpv4Host([linkLocal, 'comma-da79b770.local', '192.168.14.28']),
        '192.168.14.28',
      );
    });

    test('falls back to .local hostname, never link-local IPv6', () {
      expect(
        preferIpv4Host([linkLocal, 'comma-da79b770.local.']),
        'comma-da79b770.local',
      );
      expect(preferIpv4Host([linkLocal]), isNull);
    });
  });

  group('selectConnectHost', () {
    test('Android link-local resolve uses IPv4 lookup of comma hostname', () async {
      final lookedUp = <String>[];
      final host = await selectConnectHost(
        resolvedHost: linkLocal,
        serviceName: service,
        lookup: (name) async {
          lookedUp.add(name);
          return ['192.168.134.28'];
        },
      );
      expect(host, '192.168.134.28');
      expect(lookedUp, contains('comma-da79b770.local'));
      expect(isIpv6LinkLocalHost(host!), isFalse);
    });

    test('falls back to .local hostname when IPv4 lookup fails', () async {
      final host = await selectConnectHost(
        resolvedHost: linkLocal,
        serviceName: service,
        lookup: (name) async => throw Exception('no mdns'),
      );
      expect(host, 'comma-da79b770.local');
    });

    test('keeps an IPv4 resolved host without lookup', () async {
      var lookups = 0;
      final host = await selectConnectHost(
        resolvedHost: '192.168.14.28',
        serviceName: service,
        lookup: (name) async {
          lookups++;
          return ['10.0.0.1'];
        },
      );
      expect(host, '192.168.14.28');
      expect(lookups, 0);
    });

    test('Darwin .local hostname prefers IPv4 when lookup succeeds', () async {
      final host = await selectConnectHost(
        resolvedHost: 'comma-da79b770.local.',
        serviceName: service,
        lookup: (name) async => ['192.168.14.28'],
      );
      expect(host, '192.168.14.28');
    });

    test('Darwin .local hostname is kept when lookup fails', () async {
      final host = await selectConnectHost(
        resolvedHost: 'comma-da79b770.local.',
        serviceName: service,
        lookup: (name) async => <String>[],
      );
      expect(host, 'comma-da79b770.local');
    });

    test('link-local with no device id is not emitted', () async {
      final host = await selectConnectHost(
        resolvedHost: linkLocal,
        serviceName: 'comma SSH',
        lookup: (name) async => ['192.168.14.28'],
      );
      expect(host, isNull);
    });
  });

  group('buildStreamUri', () {
    test('IPv4', () {
      final uri = buildStreamUri('192.168.14.28');
      expect(uri.toString(), 'http://192.168.14.28:5001/stream');
      expect(uri.port, 5001);
    });

    test('.local hostname', () {
      final uri = buildStreamUri('comma-da79b770.local');
      expect(uri.toString(), 'http://comma-da79b770.local:5001/stream');
    });

    test('link-local IPv6 with zone id never throws FormatException', () {
      late Uri uri;
      expect(() => uri = buildStreamUri(linkLocal), returnsNormally);
      expect(uri.toString(), 'http://[fe80::20a:f5ff:feed:a48c%25wlan0]:5001/stream');
      expect(uri.port, 5001);
      expect(uri.path, '/stream');
    });

    test('::1 never throws FormatException', () {
      late Uri uri;
      expect(() => uri = buildStreamUri('::1'), returnsNormally);
      expect(uri.toString(), 'http://[::1]:5001/stream');
      expect(uri.port, 5001);
    });

    test('bracketed IPv6 never throws', () {
      expect(() => buildStreamUri('[::1]'), returnsNormally);
      expect(buildStreamUri('[::1]').toString(), 'http://[::1]:5001/stream');
    });
  });
}
