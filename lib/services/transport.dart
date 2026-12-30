// Transport interface — connection to openpilot
// Implementations: WebRTCTransport (real), MockTransport (tests)

import 'dart:async';

enum TransportState {
  disconnected,
  connecting,
  connected,
  failed,
}

abstract class Transport {
  /// Raw data messages from openpilot
  Stream<String> get dataStream;

  /// Connection state changes
  Stream<TransportState> get stateStream;

  /// Video renderer for displaying camera feed (platform-specific)
  dynamic get videoRenderer;

  /// Connect to openpilot at the given host
  Future<void> connect(String host, {String camera = 'road'});

  /// Attempt a silent in-place ICE restart if supported by the transport.
  /// Returns true if restart was initiated, false if a full reconnect is needed.
  Future<bool> restartIce() async => false;

  /// Send a JSON text payload over the active WebRTC data channel (if open).
  Future<bool> sendData(String payload) async => false;

  /// Query decoded video frame count from WebRTC inbound-rtp stats (null if unavailable).
  Future<int?> getDecodedVideoFrames() async => null;

  /// Close current connection
  Future<void> close();

  /// Clean up resources
  Future<void> dispose();
}
