// connection manager — the orchestrator
// discover -> fast-probe -> connect -> parse -> apply to UIState
//
// Zero-Touch < 1.5 s Auto-Reconnect:
//   1. Persist last-known healthy comma four host under riviewrc_last_host
//   2. On start / resume / WiFi recovery, probe cached host (800 ms timeout)
//      in parallel with mDNS discovery
//   3. Monitor WebRTC PeerConnection & ICE states: on disconnected > 1.5 s or
//      failed, silently attempt ICE restart / background reconnect with bounded
//      exponential backoff (0.5 s -> 1.0 s -> 2.0 s -> 4.0 s cap), zero modals.

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/discovery.dart';
import 'package:opview/services/host_address.dart';
import 'package:opview/services/transport.dart';
import 'package:opview/services/adapter.dart';
import 'package:opview/services/impl/mdns_discovery.dart';
import 'package:opview/services/impl/webrtc_transport.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/services/wake_lock_service.dart' as wake_lock;
import 'package:opview/system/webrtc/webrtcd_api.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for cached healthy comma four host.
const String cachedHostPrefsKey = 'riviewrc_last_host';
const String _legacyCachedHostKey = 'last_known_host';

/// Default bounded exponential backoff schedule: 0.5 s -> 1.0 s -> 2.0 s -> 4.0 s cap.
const List<Duration> kDefaultReconnectBackoff = [
  Duration(milliseconds: 500),
  Duration(seconds: 1),
  Duration(seconds: 2),
  Duration(seconds: 4),
];

/// Fast health probe timeout for cached comma four IP.
const Duration kFastProbeTimeout = Duration(milliseconds: 800);

/// Grace period before a transient WebRTC disconnected state triggers ICE restart.
const Duration kDisconnectedGracePeriod = Duration(milliseconds: 1500);

// camera switching thresholds (augmented_road_view.py:29-30)
const wideCamMaxSpeed = 10.0;  // m/s — switch to wide below this
const roadCamMinSpeed = 15.0;  // m/s — switch to road above this

typedef HostProbeFn = Future<bool> Function(String host, Duration timeout);

class ConnectionManager {
  final UIState _uiState;
  final Discovery _discovery;
  final Transport _transport;
  final TelemetryAdapter _adapter;
  final HostProbeFn _hostProbe;
  final bool _enableConnectivityListener;
  final bool _checkSubnet;
  final Duration _disconnectedGracePeriod;
  final List<Duration> _backoffSchedule;
  final Duration _probeTimeout;

  dynamic get videoRenderer => _transport.videoRenderer;
  String? get currentHost => _host;
  int get retryCount => _retryCount;

  ConnectionManager(
    this._uiState, {
    Discovery? discovery,
    Transport? transport,
    TelemetryAdapter? adapter,
    HostProbeFn? hostProbe,
    bool enableConnectivityListener = true,
    bool checkSubnet = true,
    Duration disconnectedGracePeriod = kDisconnectedGracePeriod,
    List<Duration> backoffSchedule = kDefaultReconnectBackoff,
    Duration probeTimeout = kFastProbeTimeout,
  })  : _discovery = discovery ?? MdnsDiscovery(),
        _transport = transport ?? WebRTCTransport(),
        _adapter = adapter ?? CerealAdapter(),
        _hostProbe = hostProbe ?? _defaultHostProbe,
        _enableConnectivityListener = enableConnectivityListener,
        _checkSubnet = checkSubnet,
        _disconnectedGracePeriod = disconnectedGracePeriod,
        _backoffSchedule = backoffSchedule.isEmpty
            ? kDefaultReconnectBackoff
            : backoffSchedule,
        _probeTimeout = probeTimeout;

  static Future<bool> _defaultHostProbe(String host, Duration timeout) =>
      probeWebrtcdHost(host, timeout: timeout);

  String? _host;
  StreamSubscription? _deviceSub;
  StreamSubscription? _dataSub;
  StreamSubscription? _stateSub;
  Timer? _retryTimer;
  Timer? _disconnectGraceTimer;
  final _connectivity = Connectivity();
  StreamSubscription? _connectivitySub;
  bool _hadWifi = false;
  bool _connecting = false;
  bool _paused = false;
  bool _discovering = false;
  bool _reconnecting = false;
  bool _iceRestartAttempted = false;
  int _connectEpoch = 0;
  int _retryCount = 0;
  String _streamType = 'road';

  /// Compute the bounded exponential backoff delay for retry attempt [attempt] (1-based).
  Duration backoffDelayForAttempt(int attempt) {
    final idx = max(0, min(attempt - 1, _backoffSchedule.length - 1));
    return _backoffSchedule[idx];
  }

  /// Query decoded video frame count from the active WebRTC transport.
  Future<int?> getDecodedVideoFrames() => _transport.getDecodedVideoFrames();

  /// Send the locked opview setNavDestination JSON payload to comma four.
  /// Tries the live WebRTC data channel first, then falls back to local Wi-Fi HTTP.
  Future<bool> sendNavDestination(Map<String, dynamic> payload) async {
    final encoded = jsonEncode(payload);
    try {
      final sentDc = await _transport.sendData(encoded);
      if (sentDc) return true;
    } catch (_) {}
    final host = _host;
    if (host == null || host.trim().isEmpty) return false;
    for (final port in const [8082, 5001]) {
      try {
        final uri = Uri.parse('http://$host:$port/opview/nav');
        final resp = await http
            .post(
              uri,
              headers: const {'Content-Type': 'application/json'},
              body: encoded,
            )
            .timeout(const Duration(milliseconds: 1500));
        if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
      } catch (_) {}
    }
    return false;
  }

  /// update status line shown on the connecting overlay
  void _setStatus(String msg) {
    final now = DateTime.now();
    final ts = '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
    debugPrint('[opview] $msg');
    _uiState.addConnectionStatus('[$ts] $msg');
    if (!_uiState.isConnected) _uiState.notifyNow();
  }

  /// start discovery + zero-touch < 1.5 s fast-probe + network monitoring
  Future<void> start() async {
    if (_enableConnectivityListener) _listenConnectivity();
    final epoch = _connectEpoch;

    var cachedHost = await _loadCachedHost();
    if (_paused || epoch != _connectEpoch) return;

    if (cachedHost != null && !isCacheableConnectHost(cachedHost)) {
      _setStatus('ignoring cached IPv6 link-local host $cachedHost');
      await _clearCachedHost();
      cachedHost = null;
    }

    // Always start mDNS discovery in parallel so IP changes recover immediately.
    _startDiscovery();

    if (cachedHost != null && (!_checkSubnet || await _isOnSameSubnet(cachedHost))) {
      if (_paused || epoch != _connectEpoch) return;
      _setStatus('fast-probing cached host $cachedHost');
      final alive = await _hostProbe(cachedHost, _probeTimeout);
      if (_paused || epoch != _connectEpoch || _uiState.isConnected) return;
      if (alive) {
        _setStatus('cached host $cachedHost reachable, connecting');
        _host = cachedHost;
        unawaited(_connect());
      } else {
        _setStatus('cached host $cachedHost unreachable, waiting on mDNS…');
      }
    } else {
      if (cachedHost != null) {
        _setStatus('cached host $cachedHost on different subnet, skipping');
      }
      _setStatus('searching for comma device…');
    }
  }

  /// monitor WiFi state — immediately re-probe cached host & restart discovery on recovery
  void _listenConnectivity() {
    _connectivitySub?.cancel();
    _connectivitySub = _connectivity.onConnectivityChanged.listen((result) {
      final hasWifi = result.contains(ConnectivityResult.wifi);
      if (hasWifi && !_hadWifi) {
        _setStatus('WiFi connected, fast-reconnecting…');
        _hadWifi = true;
        if (!_uiState.isConnected && !_paused) {
          reconnect();
        }
      } else if (!hasWifi && _hadWifi) {
        _hadWifi = false;
      }
    });
  }

  Future<void> _startDiscovery() async {
    if (_discovering) return;
    _discovering = true;
    _deviceSub?.cancel();
    _deviceSub = _discovery.devices.listen(_onDeviceFound);
    await _discovery.start();
  }

  void _stopDiscovery() {
    if (!_discovering) return;
    _discovering = false;
    _discovery.stop();
  }

  /// first device found -> connect
  void _onDeviceFound(DiscoveredDevice device) {
    if (_uiState.isConnected) return;
    if (!isCacheableConnectHost(device.host)) {
      _setStatus('ignoring IPv6 link-local discovery ${device.host}');
      return;
    }
    _host = device.host;
    _setStatus('found ${device.displayName} at ${device.host}');
    _stopDiscovery();
    if (!_connecting) unawaited(_connect());
  }

  Future<void> _connect() async {
    if (_connecting || _host == null || _paused) return;
    _connecting = true;
    _reconnecting = false;
    final epoch = ++_connectEpoch;

    _disconnectGraceTimer?.cancel();
    _stateSub?.cancel();
    _stateSub = null;

    if (!isCacheableConnectHost(_host)) {
      _setStatus('ignoring IPv6 link-local host $_host, re-discovering');
      _connecting = false;
      _host = null;
      unawaited(_startDiscovery());
      return;
    }

    try {
      _setStatus('connecting to $_host (camera: $_streamType)');
      await _transport.connect(_host!, camera: _streamType);
      if (epoch != _connectEpoch) return;
      _retryCount = 0;
      _iceRestartAttempted = false;
      _listenData();
      _listenState();
      _setConnected(true);
      _stopDiscovery();
      _saveCachedHost(_host!);
      _setStatus('connected');
    } catch (e) {
      if (epoch != _connectEpoch) return;
      _setStatus('connection failed: $e');
      _scheduleReconnect();
    } finally {
      if (epoch == _connectEpoch) _connecting = false;
    }
  }

  /// listen to data channel -> adapter -> UIState
  void _listenData() {
    _dataSub?.cancel();
    _dataSub = _transport.dataStream.listen((chunk) {
      _adapter.apply(_uiState, chunk);
      _switchStreamIfNeeded();
    });
  }

  /// switch camera based on experimental mode + speed hysteresis
  void _switchStreamIfNeeded() {
    String target;
    if (_uiState.experimentalMode) {
      final vEgo = _uiState.vEgo;
      if (vEgo < wideCamMaxSpeed) {
        target = 'wideRoad';
      } else if (vEgo > roadCamMinSpeed) {
        target = 'road';
      } else {
        return;
      }
    } else {
      target = 'road';
    }
    if (target == _streamType) return;
    _streamType = target;
    _uiState.streamType = target;
    _setStatus('camera switch -> $_streamType');
    _teardown();
    _retryCount = 0;
    unawaited(_connect());
  }

  /// listen for connection/ICE state -> silent background ICE restart or reconnect
  void _listenState() {
    _stateSub?.cancel();
    _stateSub = _transport.stateStream.listen((state) {
      if (state == TransportState.connected) {
        _disconnectGraceTimer?.cancel();
        _disconnectGraceTimer = null;
        _iceRestartAttempted = false;
        _retryCount = 0;
        _setConnected(true);
        return;
      }

      if (state == TransportState.disconnected) {
        // Wait 1.5 s grace period; if still disconnected, attempt silent ICE restart.
        if (_disconnectGraceTimer != null) return;
        _setStatus('ICE disconnected, monitoring…');
        _disconnectGraceTimer = Timer(_disconnectedGracePeriod, () {
          _disconnectGraceTimer = null;
          if (_paused) return;
          unawaited(_handleSustainedDisconnect());
        });
        return;
      }

      if (state == TransportState.failed) {
        _disconnectGraceTimer?.cancel();
        _disconnectGraceTimer = null;
        _setStatus('connection lost');
        _scheduleReconnect();
      }
    });
  }

  Future<void> _handleSustainedDisconnect() async {
    if (_paused || _reconnecting) return;
    if (!_iceRestartAttempted) {
      _iceRestartAttempted = true;
      _setStatus('attempting silent ICE restart…');
      final restarted = await _transport.restartIce();
      if (restarted && !_paused) {
        // Give ICE restart one grace window before falling back to full reconnect.
        _disconnectGraceTimer = Timer(_disconnectedGracePeriod, () {
          _disconnectGraceTimer = null;
          if (!_paused && !_reconnecting) {
            _setStatus('ICE restart timed out, reconnecting');
            _scheduleReconnect();
          }
        });
        return;
      }
    }
    _scheduleReconnect();
  }

  /// update connection state + toggle screen wake lock
  void _setConnected(bool connected) {
    if (_uiState.isConnected == connected) return;
    _uiState.isConnected = connected;
    _uiState.notifyNow();
    wake_lock.setKeepScreenOn(connected);
  }

  /// cancel all timers and subscriptions (but keep _host and _deviceSub)
  void _teardown() {
    _connectEpoch++;
    _retryTimer?.cancel();
    _retryTimer = null;
    _disconnectGraceTimer?.cancel();
    _disconnectGraceTimer = null;
    _dataSub?.cancel();
    _stateSub?.cancel();
    _stateSub = null;
    _adapter.reset();
    _connecting = false;
    _reconnecting = false;
    _transport.close();
  }

  /// Bounded exponential backoff reconnect (0.5 s -> 1.0 s -> 2.0 s -> 4.0 s cap),
  /// running mDNS in parallel so IP changes recover silently without modals.
  void _scheduleReconnect() {
    if (_reconnecting || _paused) return;
    _reconnecting = true;

    _retryTimer?.cancel();
    _disconnectGraceTimer?.cancel();
    _disconnectGraceTimer = null;
    _dataSub?.cancel();
    _stateSub?.cancel();
    _stateSub = null;
    _adapter.reset();
    _transport.close();
    _setConnected(false);

    _retryCount++;
    final delay = backoffDelayForAttempt(_retryCount);

    // After 2 failed attempts on the current host, run mDNS in parallel too.
    if (_retryCount >= 2) {
      unawaited(_startDiscovery());
    }

    _setStatus('silent retry #$_retryCount in ${delay.inMilliseconds}ms');
    _retryTimer = Timer(delay, () {
      _reconnecting = false;
      if (_paused) return;
      if (_host != null) {
        unawaited(_connect());
      } else {
        unawaited(_startDiscovery());
      }
    });
  }

  /// stop all activity — call when app goes to background
  void pause() {
    if (_paused) return;
    _paused = true;
    _setStatus('paused');
    _teardown();
  }

  /// tear down current connection and immediately fast-probe cached host + mDNS
  void reconnect() {
    _paused = false;
    _setStatus('reconnecting…');
    _teardown();
    _retryCount = 0;
    _iceRestartAttempted = false;
    _host = null;
    unawaited(start());
  }

  Future<String?> _loadCachedHost() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(cachedHostPrefsKey) ??
        prefs.getString(_legacyCachedHostKey);
  }

  void _saveCachedHost(String host) async {
    if (!isCacheableConnectHost(host)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(cachedHostPrefsKey, host);
  }

  Future<void> _clearCachedHost() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(cachedHostPrefsKey);
    await prefs.remove(_legacyCachedHostKey);
  }

  /// check if a host IP is on the same /24 subnet as any local interface
  Future<bool> _isOnSameSubnet(String host) async {
    try {
      final hostAddr = InternetAddress.tryParse(host);
      if (hostAddr == null) return true;

      final hostBytes = hostAddr.rawAddress;
      if (hostBytes.length != 4) return true;

      final interfaces = await NetworkInterface.list();
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (addr.type != InternetAddressType.IPv4) continue;
          final localBytes = addr.rawAddress;
          if (localBytes[0] == hostBytes[0] &&
              localBytes[1] == hostBytes[1] &&
              localBytes[2] == hostBytes[2]) {
            return true;
          }
        }
      }
      return false;
    } catch (e) {
      debugPrint('[opview] subnet check failed: $e');
      return true;
    }
  }

  Future<void> dispose() async {
    _retryTimer?.cancel();
    _disconnectGraceTimer?.cancel();
    _connectivitySub?.cancel();
    _teardown();
    _deviceSub?.cancel();
    _discovery.dispose();
    await _transport.dispose();
  }
}
