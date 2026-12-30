// data models for webrtc messaging

/// POST body for /stream endpoint
class StreamRequest {
  final String sdp;
  final List<String> cameras;
  final List<String> bridgeServicesIn;
  final List<String> bridgeServicesOut;

  /// openpilotRC webrtcd builds `StreamRequestBody(**json)`, where `enabled`
  /// (video on/off) is required; omitting it raises TypeError -> HTTP 500.
  final bool enabled;

  const StreamRequest({
    required this.sdp,
    this.cameras = const ['road'],
    this.bridgeServicesIn = const [],
    required this.bridgeServicesOut,
    this.enabled = true,
  });

  Map<String, dynamic> toJson() => {
    'sdp': sdp,
    'cameras': cameras,
    'enabled': enabled,
    'bridge_services_in': bridgeServicesIn,
    'bridge_services_out': bridgeServicesOut,
  };
}
