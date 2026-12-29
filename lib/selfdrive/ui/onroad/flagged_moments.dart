// Local bookmark store for one-tap "Flag Moment" (RTX 5090 LoRA clip extraction).
//
// Saves structured JSON locally on the tablet (riviewrc_flagged_moments.json)
// without touching the comma four, Jetson, or R1S.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kFlaggedMomentsFilename = 'riviewrc_flagged_moments.json';
const String kFlaggedMomentsPrefsKey = 'riviewrc_flagged_moments_v1';

const List<String> kFlagMomentQuickTags = [
  'Corner Cut',
  'Hesitation',
  'Great Turn',
];

class FlaggedMoment {
  final String id;
  final String timestampIso;
  final int epochMs;
  final String tag;
  final String source; // 'live' | 'demo'
  final String route;
  final String scenario;
  final double speedMph;
  final String modelRunner; // 'Springbock' | 'Chronos'
  final double jetlinkLatencyMs;
  final double steeringAngleDeg;
  final double lateralG;
  final String triggerMode;
  final String maneuverCue;

  const FlaggedMoment({
    required this.id,
    required this.timestampIso,
    required this.epochMs,
    this.tag = 'Unlabeled',
    required this.source,
    this.route = '',
    this.scenario = '',
    required this.speedMph,
    required this.modelRunner,
    required this.jetlinkLatencyMs,
    required this.steeringAngleDeg,
    required this.lateralG,
    required this.triggerMode,
    required this.maneuverCue,
  });

  FlaggedMoment copyWith({String? tag}) {
    return FlaggedMoment(
      id: id,
      timestampIso: timestampIso,
      epochMs: epochMs,
      tag: tag ?? this.tag,
      source: source,
      route: route,
      scenario: scenario,
      speedMph: speedMph,
      modelRunner: modelRunner,
      jetlinkLatencyMs: jetlinkLatencyMs,
      steeringAngleDeg: steeringAngleDeg,
      lateralG: lateralG,
      triggerMode: triggerMode,
      maneuverCue: maneuverCue,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestampIso': timestampIso,
        'epochMs': epochMs,
        'tag': tag,
        'source': source,
        'route': route,
        'scenario': scenario,
        'speedMph': double.parse(speedMph.toStringAsFixed(1)),
        'modelRunner': modelRunner,
        'jetlinkLatencyMs': double.parse(jetlinkLatencyMs.toStringAsFixed(1)),
        'steeringAngleDeg': double.parse(steeringAngleDeg.toStringAsFixed(1)),
        'lateralG': double.parse(lateralG.toStringAsFixed(2)),
        'triggerMode': triggerMode,
        'maneuverCue': maneuverCue,
      };

  static FlaggedMoment fromJson(Map<String, dynamic> json) {
    return FlaggedMoment(
      id: json['id'] as String? ?? '',
      timestampIso: json['timestampIso'] as String? ?? '',
      epochMs: (json['epochMs'] as num?)?.toInt() ?? 0,
      tag: json['tag'] as String? ?? 'Unlabeled',
      source: json['source'] as String? ?? 'live',
      route: json['route'] as String? ?? '',
      scenario: json['scenario'] as String? ?? '',
      speedMph: (json['speedMph'] as num?)?.toDouble() ?? 0.0,
      modelRunner: json['modelRunner'] as String? ?? 'Springbock',
      jetlinkLatencyMs: (json['jetlinkLatencyMs'] as num?)?.toDouble() ?? 0.0,
      steeringAngleDeg: (json['steeringAngleDeg'] as num?)?.toDouble() ?? 0.0,
      lateralG: (json['lateralG'] as num?)?.toDouble() ?? 0.0,
      triggerMode: json['triggerMode'] as String? ?? 'Blinker-Confirm',
      maneuverCue: json['maneuverCue'] as String? ?? '',
    );
  }
}

class FlaggedMomentStore extends ChangeNotifier {
  final Directory? _injectedDir;
  final Duration quickTagDuration;
  final bool enablePrefsBackup;

  final List<FlaggedMoment> _moments = [];
  String? _activeQuickTagId;
  Timer? _quickTagTimer;
  String _resolvedPath = '';
  int _seq = 0;

  FlaggedMomentStore({
    Directory? storageDir,
    this.quickTagDuration = const Duration(seconds: 6),
    this.enablePrefsBackup = true,
  }) : _injectedDir = storageDir {
    _resolvedPath = _resolveFilePath();
  }

  List<FlaggedMoment> get moments => List.unmodifiable(_moments);
  int get count => _moments.length;
  String get storageFilePath => _resolvedPath;

  FlaggedMoment? get activeQuickTagMoment {
    if (_activeQuickTagId == null) return null;
    for (final m in _moments) {
      if (m.id == _activeQuickTagId) return m;
    }
    return null;
  }

  String _resolveFilePath() {
    if (_injectedDir != null) {
      return '${_injectedDir.path}/$kFlaggedMomentsFilename';
    }
    if (!kIsWeb && Platform.isAndroid) {
      // Standard app internal files directory for com.roycewerx.riviewrc
      const androidAppFiles = '/data/user/0/com.roycewerx.riviewrc/files';
      final dir = Directory(androidAppFiles);
      try {
        if (dir.existsSync()) {
          return '$androidAppFiles/$kFlaggedMomentsFilename';
        }
      } catch (_) {}
    }
    return '${Directory.systemTemp.path}/$kFlaggedMomentsFilename';
  }

  /// Load saved moments from JSON file (falling back to SharedPreferences).
  Future<void> load() async {
    String? raw;
    try {
      final file = File(_resolvedPath);
      if (file.existsSync()) {
        raw = file.readAsStringSync();
      }
    } catch (_) {
      raw = null;
    }

    if ((raw == null || raw.isEmpty) && enablePrefsBackup) {
      try {
        final prefs = await SharedPreferences.getInstance();
        raw = prefs.getString(kFlaggedMomentsPrefsKey);
      } catch (_) {}
    }

    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        final list = decoded is Map<String, dynamic>
            ? decoded['moments'] as List?
            : decoded is List
                ? decoded
                : null;
        if (list != null) {
          _moments
            ..clear()
            ..addAll(
              list
                  .whereType<Map>()
                  .map((e) => FlaggedMoment.fromJson(Map<String, dynamic>.from(e))),
            );
          notifyListeners();
        }
      } catch (e) {
        debugPrint('[riviewrc] failed to parse flagged moments: $e');
      }
    }
  }

  /// Immediately record a flagged moment and show quick-tag chips briefly.
  Future<FlaggedMoment> flagMoment({
    required String source,
    String route = '',
    String scenario = '',
    required double speedMph,
    required String modelRunner,
    required double jetlinkLatencyMs,
    required double steeringAngleDeg,
    required double lateralG,
    required String triggerMode,
    required String maneuverCue,
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now()).toUtc();
    _seq++;
    final id = 'fm_${ts.millisecondsSinceEpoch}_$_seq';
    final moment = FlaggedMoment(
      id: id,
      timestampIso: ts.toIso8601String(),
      epochMs: ts.millisecondsSinceEpoch,
      tag: 'Unlabeled',
      source: source,
      route: route,
      scenario: scenario,
      speedMph: speedMph,
      modelRunner: modelRunner,
      jetlinkLatencyMs: jetlinkLatencyMs,
      steeringAngleDeg: steeringAngleDeg,
      lateralG: lateralG,
      triggerMode: triggerMode,
      maneuverCue: maneuverCue,
    );

    _moments.insert(0, moment);
    _activeQuickTagId = id;
    _restartQuickTagTimer();
    notifyListeners();
    await _persist();
    return moment;
  }

  /// Update tag on an existing bookmark (e.g. Corner Cut / Hesitation / Great Turn).
  Future<void> updateTag(String id, String tag) async {
    final idx = _moments.indexWhere((m) => m.id == id);
    if (idx < 0) return;
    _moments[idx] = _moments[idx].copyWith(tag: tag);
    if (_activeQuickTagId == id) {
      _dismissQuickTag(notify: false);
    }
    notifyListeners();
    await _persist();
  }

  /// Delete a single bookmark.
  Future<void> deleteMoment(String id) async {
    _moments.removeWhere((m) => m.id == id);
    if (_activeQuickTagId == id) {
      _dismissQuickTag(notify: false);
    }
    notifyListeners();
    await _persist();
  }

  /// Clear all saved bookmarks.
  Future<void> clearAll() async {
    _moments.clear();
    _dismissQuickTag(notify: false);
    notifyListeners();
    await _persist();
  }

  void dismissQuickTag() => _dismissQuickTag(notify: true);

  void _dismissQuickTag({required bool notify}) {
    _quickTagTimer?.cancel();
    _quickTagTimer = null;
    if (_activeQuickTagId != null) {
      _activeQuickTagId = null;
      if (notify) notifyListeners();
    }
  }

  void _restartQuickTagTimer() {
    _quickTagTimer?.cancel();
    _quickTagTimer = Timer(quickTagDuration, () {
      _activeQuickTagId = null;
      notifyListeners();
    });
  }

  String exportJsonString() {
    final payload = {
      'version': 1,
      'app': 'RiViewRC',
      'count': _moments.length,
      'moments': _moments.map((m) => m.toJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<void> _persist() async {
    final encoded = exportJsonString();
    try {
      final file = File(_resolvedPath);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(encoded, flush: true);
    } catch (e) {
      debugPrint('[riviewrc] flagged moments file write failed: $e');
    }

    if (enablePrefsBackup) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(kFlaggedMomentsPrefsKey, encoded);
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _quickTagTimer?.cancel();
    super.dispose();
  }
}
