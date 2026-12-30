// mDNS discovery implementation
// Finds comma devices via _ssh._tcp service

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:bonsoir/bonsoir.dart';
import 'package:opview/services/discovery.dart';
import 'package:opview/services/host_address.dart';

// bonsoir expects NO trailing dot
const _serviceType = '_ssh._tcp';
const _servicePrefix = 'comma SSH';
final _bracketRegex = RegExp(r'\[(.*?)\]');

class MdnsDiscovery implements Discovery {
  BonsoirDiscovery? _discovery;
  StreamSubscription? _eventSub;
  final _devicesController = StreamController<DiscoveredDevice>.broadcast();

  @override
  Stream<DiscoveredDevice> get devices => _devicesController.stream;

  @override
  Future<void> start() async {
    await stop(); // clean up any previous discovery
    try {
      _discovery = BonsoirDiscovery(type: _serviceType);
      await _discovery!.initialize();

      _eventSub = _discovery!.eventStream?.listen((event) {
        if (event is BonsoirDiscoveryServiceFoundEvent) {
          final service = event.service;
          if (!service.name.startsWith(_servicePrefix)) return;
          debugPrint('[opview] found service: ${service.name}, resolving...');
          service.resolve(_discovery!.serviceResolver);
        } else if (event is BonsoirDiscoveryServiceResolvedEvent) {
          _onResolved(event.service);
        }
      });

      await _discovery!.start();
      debugPrint('[opview] discovery started (type: $_serviceType)');
    } catch (e) {
      debugPrint('[opview] discovery failed to start: $e');
    }
  }


  /// Resolve the connect host, preferring IPv4 over an IPv6 link-local literal.
  Future<void> _onResolved(BonsoirService service) async {
    if (!service.name.startsWith(_servicePrefix)) return;

    final rawHost = service.host;
    if (rawHost == null || rawHost.isEmpty) return;

    final host = await selectConnectHost(
      resolvedHost: rawHost,
      serviceName: service.name,
    );
    if (host == null || host.isEmpty) {
      debugPrint('[opview] resolved ${service.name} → $rawHost, no usable IPv4/.local host, skipping');
      return;
    }
    if (_devicesController.isClosed) return;

    debugPrint('[opview] resolved: ${service.name} → $rawHost:${service.port} (connect host $host)');
    final device = DiscoveredDevice(
      displayName: _extractDisplayName(service.name, host),
      host: host,
      deviceId: _extractDeviceId(service.name),
    );
    _devicesController.add(device);
  }

  @override
  Future<void> stop() async {
    _eventSub?.cancel();
    _eventSub = null;
    try {
      await _discovery?.stop();
    } catch (e) {
      debugPrint('[opview] discovery stop error: $e');
    }
    _discovery = null;
  }

  @override
  void dispose() {
    stop();
    _devicesController.close();
  }
}

/// Extract name from brackets: "comma SSH - tici - [comma-xxx]" → "comma-xxx"
String _extractDisplayName(String serviceName, String fallback) {
  final match = _bracketRegex.firstMatch(serviceName);
  return match?.group(1) ?? fallback;
}

/// Extract device ID from service name
String? _extractDeviceId(String serviceName) {
  final match = _bracketRegex.firstMatch(serviceName);
  return match?.group(1);
}
