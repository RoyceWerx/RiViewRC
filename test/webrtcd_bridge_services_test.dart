import 'package:flutter_test/flutter_test.dart';
import 'package:opview/data/models.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/system/webrtc/webrtcd_api.dart';

// RoyceWerx/openpilotRC dev @ 35f5b024, openpilot/cereal/services.py
const openpilotRcCerealServices = {
  'deviceState', 'controlsState', 'selfdriveState', 'radarState',
  'extrinsicsCalibration', 'carState', 'carControl', 'carOutput',
  'longitudinalPlan', 'gpsLocationExternal', 'gpsLocation', 'navInstruction',
  'navRoute', 'vehicleParameters', 'onroadEvents', 'narrowRoadCameraState',
  'driverMonitoringState', 'modelV2', 'selfdriveStateSP', 'longitudinalPlanSP',
  'carControlSP', 'liveMapDataSP', 'radarTracks', 'livePose',
};

void main() {
  group('bridgeServicesOut (openpilotRC webrtcd)', () {
    test('uses renamed openpilotRC services and nav/SP services', () {
      expect(bridgeServicesOut, containsAll(<String>[
        'extrinsicsCalibration',
        'narrowRoadCameraState',
        'longitudinalPlanSP',
        'navInstruction',
        'navRoute',
      ]));
    });

    test('excludes deprecated and synthetic names that make SubMaster raise', () {
      for (final bad in [
        'liveCalibration',
        'roadCameraState',
        'jetlink',
        'opviewParams',
        'rivianState',
        'powerSplit',
        'navGuided',
      ]) {
        expect(bridgeServicesOut, isNot(contains(bad)), reason: bad);
      }
    });

    test('every entry is a real openpilotRC cereal service, no duplicates', () {
      for (final s in bridgeServicesOut) {
        expect(openpilotRcCerealServices, contains(s), reason: s);
      }
      expect(bridgeServicesOut.toSet().length, bridgeServicesOut.length);
    });

    test('stream request body carries required enabled flag', () {
      const req = StreamRequest(sdp: 'v=0', bridgeServicesOut: bridgeServicesOut);
      final json = req.toJson();
      expect(json['enabled'], isTrue);
      expect(json['cameras'], ['road']);
      expect(json['bridge_services_out'], bridgeServicesOut);
      expect(json.containsKey('raw'), isFalse); // raw defaults to false server-side
    });
  });

  group('CerealAdapter openpilotRC names', () {
    test('extrinsicsCalibration feeds calibration like liveCalibration', () {
      final state = UIState();
      final adapter = CerealAdapter();
      adapter.apply(state,
          '{"type":"extrinsicsCalibration","data":{"rpyCalib":[0.01,0.02,0.03],"calStatus":"calibrated","height":[1.5]}}');
      expect(state.rpyCalib, [0.01, 0.02, 0.03]);
      expect(state.calStatus, 'calibrated');
    });

    test('narrowRoadCameraState feeds camera sensor', () {
      final state = UIState();
      final adapter = CerealAdapter();
      adapter.apply(state, '{"type":"narrowRoadCameraState","data":{"sensor":"ox03c10"}}');
      expect(state.sensor, 'ox03c10');
    });

    test('longitudinalPlanSP carries nested navGuided; synthetic jetlink still parsed', () {
      final state = UIState();
      final adapter = CerealAdapter();
      adapter.apply(state,
          '{"type":"longitudinalPlanSP","data":{"navGuided":{"enabled":true,"active":true,"routeSource":"rivian_google_maps"}}}');
      expect(state.navGuided.enabled, isTrue);
      adapter.apply(state, '{"type":"jetlink","data":{"bigActive":true,"modelName":"Springbock"}}');
      expect(state.jetlink.present, isTrue);
    });

    test('unhandled nav/SP services are ignored without error', () {
      final state = UIState();
      final adapter = CerealAdapter();
      for (final s in ['navInstruction', 'navRoute', 'liveMapDataSP', 'rivianState', 'opviewParams', 'powerSplit']) {
        expect(() => adapter.apply(state, '{"type":"$s","data":{}}'), returnsNormally, reason: s);
      }
    });
  });
}
