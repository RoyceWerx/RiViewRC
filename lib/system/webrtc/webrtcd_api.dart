// webrtcd API client
// POST /stream to negotiate WebRTC session
// ported from openpilot system/webrtc/webrtcd.py

import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:opview/data/models.dart';
import 'package:opview/services/host_address.dart';

// Real cereal services on RoyceWerx/openpilotRC dev (openpilot/cereal/services.py).
// openpilotRC renamed liveCalibration -> extrinsicsCalibration and
// roadCameraState -> narrowRoadCameraState; webrtcd passes this list straight to
// messaging.SubMaster, so any unknown name raises KeyError and POST /stream
// returns HTTP 500.
//
// Do NOT add the synthetic opview_slim messages (jetlink, opviewParams,
// rivianState, powerSplit) or navGuided here: they are not cereal services.
// CerealOutgoingMessageProxy sends the synthetic ones automatically when the
// comma has OpviewEnabled, and nav-guided telemetry rides inside
// longitudinalPlanSP.navGuided.
const bridgeServicesOut = [
  'carState',
  'selfdriveState',
  'controlsState',
  'modelV2',
  'extrinsicsCalibration',
  'radarState',
  // Multi-lane radar points (Car.RadarData.points) for Camera-First AR tracks.
  // Real cereal service (cereal/services.py); RiView falls back to leadOne /
  // leadTwo when it is absent or empty. Synthetic `liveTracks` and
  // `jetlinkDetections` messages, if a future opview_slim sends them, are
  // parsed by CerealAdapter and must NOT be requested here.
  'radarTracks',
  'longitudinalPlan',
  'longitudinalPlanSP',
  'liveMapDataSP',
  'deviceState',
  'narrowRoadCameraState',
  'carControl',
  'carOutput',
  'selfdriveStateSP',
  'onroadEvents',
  'driverMonitoringState',
  'carControlSP',
  'vehicleParameters',
  'gpsLocationExternal',
  'gpsLocation',
  'navInstruction',
  'navRoute',
  'livePose',
];

/// exchange SDP with webrtcd, returns answer SDP
Future<Map<String, dynamic>> postStream(String host, String offerSdp, {String camera = 'road'}) async {
  final request = StreamRequest(
    sdp: offerSdp,
    cameras: [camera],
    bridgeServicesOut: bridgeServicesOut,
  );

  final url = buildStreamUri(host);
  final response = await http.post(
    url,
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode(request.toJson()),
  ).timeout(const Duration(seconds: 10));

  if (response.statusCode != 200) {
    throw Exception('webrtcd returned ${response.statusCode}: ${response.body}');
  }

  return jsonDecode(response.body) as Map<String, dynamic>;
}

/// Build the webrtcd stream URL for a host without throwing on IPv6 literals.
///
/// Uri.parse('http://$host:5001/stream') throws FormatException: Invalid port
/// when [host] is an IPv6 literal such as fe80::20a:f5ff:feed:a48c%wlan0 or ::1,
/// because the colons are read as a port separator. Uri(host: ...) brackets
/// IPv6 and percent-encodes a zone id (%wlan0 -> %25wlan0).
Uri buildStreamUri(String host, {int port = 5001, String path = '/stream'}) {
  final h = normalizeHost(host);
  return Uri(scheme: 'http', host: h, port: port, path: path);
}

/// Fast reachability probe against a cached comma four webrtcd endpoint.
///
/// Any HTTP response (200/404/405) proves the device is live on this IP right
/// now, allowing zero-touch reconnect in < 1.5 s without waiting for mDNS.
Future<bool> probeWebrtcdHost(
  String host, {
  Duration timeout = const Duration(milliseconds: 800),
  http.Client? client,
}) async {
  final ownClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final url = buildStreamUri(host, path: '/');
    final resp = await httpClient.get(url).timeout(timeout);
    return resp.statusCode >= 100 && resp.statusCode < 600;
  } catch (_) {
    return false;
  } finally {
    if (ownClient) httpClient.close();
  }
}
