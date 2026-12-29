import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/flagged_moments.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/impl/cereal_adapter.dart';

Future<FlaggedMoment> _flag(FlaggedMomentStore store, {String tag = 'Corner Cut'}) async {
  final m = await store.flagMoment(
    source: 'live',
    route: 'route-a',
    speedMph: 21.0,
    modelRunner: 'Springbock',
    jetlinkLatencyMs: 26.0,
    steeringAngleDeg: -12.5,
    lateralG: 0.21,
    triggerMode: 'Blinker-Confirm',
    maneuverCue: 'Signal to take turn - 40 m',
    now: DateTime.utc(2026, 12, 29, 20, 0, 0),
  );
  await store.updateTag(m.id, tag);
  return m;
}

void main() {
  group('Flagged moments external mirror', () {
    late Directory internal;
    late Directory external;

    setUp(() async {
      internal = await Directory.systemTemp.createTemp('riviewrc_int_');
      external = Directory('${internal.path}/ext_mirror/files');
    });
    tearDown(() async {
      if (await internal.exists()) await internal.delete(recursive: true);
    });

    File extFlags() => File('${external.path}/$kFlaggedMomentsFilename');
    File extManifest() => File('${external.path}/$kLoraManifestFilename');

    test('persist mirrors both files to the external dir',
        () async {
      final store = FlaggedMomentStore(
        storageDir: internal,
        externalMirrorDir: external,
        enablePrefsBackup: false,
      );
      addTearDown(store.dispose);
      await _flag(store);

      expect(extFlags().existsSync(), isTrue);
      expect(extManifest().existsSync(), isTrue);
      final decoded = jsonDecode(extFlags().readAsStringSync()) as Map;
      expect(decoded['count'], 1);
      expect((decoded['moments'] as List).first['tag'], 'Corner Cut');
      final manifest = jsonDecode(extManifest().readAsStringSync()) as Map;
      expect(manifest['device'], kLoraManifestDevice);
      expect((manifest['moments'] as List).length, 1);
      // internal copy still written
      expect(File('${internal.path}/$kFlaggedMomentsFilename').existsSync(), isTrue);
    });

    test('load mirrors saved moments when non-empty', () async {
      final seed = FlaggedMomentStore(storageDir: internal, enablePrefsBackup: false);
      await _flag(seed, tag: 'Wide Exit');
      seed.dispose();
      expect(extFlags().existsSync(), isFalse);

      final store = FlaggedMomentStore(
        storageDir: internal,
        externalMirrorDir: external,
        enablePrefsBackup: false,
      );
      addTearDown(store.dispose);
      await store.load();
      expect(store.count, 1);
      expect(extFlags().existsSync(), isTrue);
      expect(extManifest().existsSync(), isTrue);
      expect(extFlags().readAsStringSync(), contains('Wide Exit'));
    });

    test('load with no saved moments does not create mirror files', () async {
      final store = FlaggedMomentStore(
        storageDir: internal,
        externalMirrorDir: external,
        enablePrefsBackup: false,
      );
      addTearDown(store.dispose);
      await store.load();
      expect(extFlags().existsSync(), isFalse);
    });

    test('exportLoraManifest mirrors both files', () async {
      final store = FlaggedMomentStore(
        storageDir: internal,
        externalMirrorDir: external,
        enablePrefsBackup: false,
      );
      addTearDown(store.dispose);
      await _flag(store);
      extFlags().deleteSync();
      extManifest().deleteSync();
      final path = await store.exportLoraManifest();
      expect(path, isNotEmpty);
      expect(extFlags().existsSync(), isTrue);
      expect(extManifest().existsSync(), isTrue);
    });

    test('mirror failure is swallowed and internal save still works', () async {
      // A file where the mirror directory should be makes createSync fail.
      final blocker = File('${internal.path}/blocked')..writeAsStringSync('x');
      final store = FlaggedMomentStore(
        storageDir: internal,
        externalMirrorDir: Directory('${blocker.path}/files'),
        enablePrefsBackup: false,
      );
      addTearDown(store.dispose);
      await _flag(store);
      expect(store.count, 1);
      final saved = jsonDecode(
          File('${internal.path}/$kFlaggedMomentsFilename').readAsStringSync());
      expect(saved['count'], 1);
    });

    test('no mirror on non-Android hosts without an injected dir', () async {
      expect(Platform.isAndroid, isFalse);
      final store = FlaggedMomentStore(storageDir: internal, enablePrefsBackup: false);
      addTearDown(store.dispose);
      await _flag(store);
      expect(Directory(kAndroidExternalFilesDir).existsSync(), isFalse);
    });
  });

  group('mph default and opviewParams.IsMetric', () {
    test('isMetric defaults to false (mph)', () {
      final s = UIState();
      expect(s.isMetric, isFalse);
      s.vEgo = 29.5; // ~66 mph
      expect(s.displaySpeed, closeTo(66.0, 0.1));
    });

    test('cereal adapter applies opviewParams IsMetric', () {
      final adapter = CerealAdapter();
      final s = UIState();
      adapter.apply(s, jsonEncode({
        'type': 'opviewParams',
        'data': {'IsMetric': true, 'CarBrand': 'rivian'},
      }));
      expect(s.isMetric, isTrue);
      adapter.apply(s, jsonEncode({
        'type': 'opviewParams',
        'data': {'IsMetric': false},
      }));
      expect(s.isMetric, isFalse);
    });

    test('opviewParams without IsMetric leaves the mph default', () {
      final adapter = CerealAdapter();
      final s = UIState();
      adapter.apply(s, jsonEncode({
        'type': 'opviewParams',
        'data': {'CarBrand': 'rivian'},
      }));
      expect(s.isMetric, isFalse);
    });

    test('IsMetric accepts 0/1 encodings', () {
      expect(UIState.parseBoolParam(1), isTrue);
      expect(UIState.parseBoolParam('0'), isFalse);
      expect(UIState.parseBoolParam(null), isNull);
    });
  });
}
