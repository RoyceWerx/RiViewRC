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

const String kLoraManifestFilename = '5090_manifest.json';

/// App-specific external files dir on Android. Readable by `adb pull` without
/// root, and writable by the app itself with no storage permission (Android 10+).
const String kAndroidExternalFilesDir =
    '/storage/emulated/0/Android/data/com.roycewerx.riviewrc/files';
const int kLoraManifestVersion = 1;
const String kLoraManifestDevice = 'RiViewRC';

const List<String> kFlagMomentQuickTags = [
  'Corner Cut',
  'Wide Exit',
  'Late Decel',
  'Clean Turn',
  'Hesitation',
  'Great Turn',
];

/// Event source kinds for manual vs silent auto-flagged moments.
const String kFlagEventManual = 'manual';
const String kFlagEventAutoOverride = 'auto_override';
const String kFlagEventAutoDecel = 'auto_decel';
const String kFlagEventAutoFallback = 'auto_fallback';

/// Short trigger badge label for the Park-only 1-tap review sheet.
String flagEventReasonLabel(String eventSource) => switch (eventSource) {
      kFlagEventAutoOverride => 'Turn Override',
      kFlagEventAutoDecel => 'Sharp Decel',
      kFlagEventAutoFallback => 'Chronos Fallback',
      _ => 'Manual',
    };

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

  // Nav-guided context captured at flag time (PR #9 / PR #10 telemetry).
  final String routeSource; // rivian_google_maps | mapbox_fallback | ''
  final String blockReason; // normalized hold reason or ''
  final bool lanePrepActive;
  final String maneuverType; // turn | exit | roundabout | ''
  final double maneuverDistanceM;
  final String activeModel; // Jetlink active model tag, '' when absent
  final String notes;
  final String eventSource; // manual | auto_override | auto_decel | auto_fallback
  final double jetlinkP95Ms;
  final String planSha;
  final bool reviewed;
  final bool discarded;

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
    this.routeSource = '',
    this.blockReason = '',
    this.lanePrepActive = false,
    this.maneuverType = '',
    this.maneuverDistanceM = 0.0,
    this.activeModel = '',
    this.notes = '',
    this.eventSource = kFlagEventManual,
    this.jetlinkP95Ms = 0.0,
    this.planSha = '',
    this.reviewed = false,
    this.discarded = false,
  });

  FlaggedMoment copyWith({
    String? tag,
    bool? reviewed,
    bool? discarded,
  }) {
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
      routeSource: routeSource,
      blockReason: blockReason,
      lanePrepActive: lanePrepActive,
      maneuverType: maneuverType,
      maneuverDistanceM: maneuverDistanceM,
      activeModel: activeModel,
      notes: notes,
      eventSource: eventSource,
      jetlinkP95Ms: jetlinkP95Ms,
      planSha: planSha,
      reviewed: reviewed ?? this.reviewed,
      discarded: discarded ?? this.discarded,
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
        'routeSource': routeSource,
        'blockReason': blockReason,
        'lanePrepActive': lanePrepActive,
        'maneuverType': maneuverType,
        'maneuverDistanceM': double.parse(maneuverDistanceM.toStringAsFixed(1)),
        'activeModel': activeModel,
        'notes': notes,
        'eventSource': eventSource,
        'jetlinkP95Ms': double.parse(jetlinkP95Ms.toStringAsFixed(1)),
        'planSha': planSha,
        'reviewed': reviewed,
        'discarded': discarded,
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
      routeSource: json['routeSource'] as String? ?? '',
      blockReason: json['blockReason'] as String? ?? '',
      lanePrepActive: json['lanePrepActive'] as bool? ?? false,
      maneuverType: json['maneuverType'] as String? ?? '',
      maneuverDistanceM: (json['maneuverDistanceM'] as num?)?.toDouble() ?? 0.0,
      activeModel: json['activeModel'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      eventSource: json['eventSource'] as String? ?? kFlagEventManual,
      jetlinkP95Ms: (json['jetlinkP95Ms'] as num?)?.toDouble() ?? 0.0,
      planSha: json['planSha'] as String? ?? '',
      reviewed: json['reviewed'] as bool? ?? false,
      discarded: json['discarded'] as bool? ?? false,
    );
  }

  /// UTC ISO-8601 timestamp (always `Z`-suffixed) for the 5090 manifest.
  String get timestampUtc {
    if (epochMs > 0) {
      return DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true)
          .toIso8601String();
    }
    final parsed = DateTime.tryParse(timestampIso);
    return parsed == null ? timestampIso : parsed.toUtc().toIso8601String();
  }

  /// One entry of `5090_manifest.json` (exact ingest schema).
  Map<String, dynamic> toManifestJson() {
    final noteParts = <String>[];
    if (notes.isNotEmpty) noteParts.add(notes);
    if (route.isNotEmpty) noteParts.add('route=$route');
    if (scenario.isNotEmpty) noteParts.add('scenario=$scenario');
    noteParts.add('source=$source');
    noteParts.add('event_source=$eventSource');
    if (planSha.isNotEmpty) noteParts.add('plan_sha=$planSha');
    if (jetlinkP95Ms > 0) {
      noteParts.add('jetlink_p95_ms=${jetlinkP95Ms.toStringAsFixed(1)}');
    }
    if (maneuverCue.isNotEmpty) noteParts.add('cue=$maneuverCue');
    if (lanePrepActive) noteParts.add('lane_prep=true');
    noteParts.add('epoch_ms=$epochMs');
    return {
      'timestamp_utc': timestampUtc,
      'tag': tag,
      'route_source': routeSource,
      'active_model': activeModel.isNotEmpty ? activeModel : modelRunner,
      'maneuver_type': maneuverType,
      'maneuver_distance_m': double.parse(maneuverDistanceM.toStringAsFixed(1)),
      'block_reason': blockReason,
      'speed_mph': double.parse(speedMph.toStringAsFixed(1)),
      'notes': noteParts.join('; '),
    };
  }
}

class FlaggedMomentStore extends ChangeNotifier {
  final Directory? _injectedDir;
  final Directory? _externalMirrorDir;
  final Duration quickTagDuration;
  final bool enablePrefsBackup;

  final List<FlaggedMoment> _moments = [];
  String? _activeQuickTagId;
  Timer? _quickTagTimer;
  String _resolvedPath = '';
  int _seq = 0;

  FlaggedMomentStore({
    Directory? storageDir,
    Directory? externalMirrorDir,
    this.quickTagDuration = const Duration(seconds: 6),
    this.enablePrefsBackup = true,
  })  : _injectedDir = storageDir,
        _externalMirrorDir = externalMirrorDir {
    _resolvedPath = _resolveFilePath();
  }

  List<FlaggedMoment> get moments => List.unmodifiable(_moments);
  int get count => _moments.where((m) => !m.discarded).length;
  List<FlaggedMoment> get unreviewedMoments =>
      _moments.where((m) => !m.reviewed && !m.discarded).toList(growable: false);
  int get unreviewedCount =>
      _moments.where((m) => !m.reviewed && !m.discarded).length;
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

    if (_moments.isNotEmpty) {
      _mirrorToExternal();
    }
  }

  /// Directory for the adb-readable mirror, or null when mirroring is off.
  /// On Android this is the app's own external files dir; elsewhere (desktop
  /// tests, iOS) mirroring only happens when a directory is injected.
  Directory? get _mirrorDir {
    if (_externalMirrorDir != null) return _externalMirrorDir;
    if (!kIsWeb && Platform.isAndroid) {
      return Directory(kAndroidExternalFilesDir);
    }
    return null;
  }

  /// Best-effort copy of `riviewrc_flagged_moments.json` and
  /// `5090_manifest.json` into the external files dir so they can be pulled
  /// with `adb pull`. Never throws and never touches the internal store.
  void _mirrorToExternal({DateTime? now}) {
    try {
      final dir = _mirrorDir;
      if (dir == null) return;
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      File('${dir.path}/$kFlaggedMomentsFilename')
          .writeAsStringSync(exportJsonString(), flush: true);
      File('${dir.path}/$kLoraManifestFilename')
          .writeAsStringSync(exportLoraManifestString(now: now), flush: true);
    } catch (e) {
      debugPrint('[riviewrc] flagged moments external mirror failed: $e');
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
    String routeSource = '',
    String blockReason = '',
    bool lanePrepActive = false,
    String maneuverType = '',
    double maneuverDistanceM = 0.0,
    String activeModel = '',
    String notes = '',
    String eventSource = kFlagEventManual,
    double jetlinkP95Ms = 0.0,
    String planSha = '',
    bool silent = false,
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
      routeSource: routeSource,
      blockReason: blockReason,
      lanePrepActive: lanePrepActive,
      maneuverType: maneuverType,
      maneuverDistanceM: maneuverDistanceM,
      activeModel: activeModel,
      notes: notes,
      eventSource: eventSource,
      jetlinkP95Ms: jetlinkP95Ms,
      planSha: planSha,
      reviewed: false,
      discarded: false,
    );

    _moments.insert(0, moment);
    if (!silent) {
      _activeQuickTagId = id;
      _restartQuickTagTimer();
    }
    notifyListeners();
    await _persist();
    return moment;
  }

  /// Update tag on an existing bookmark (e.g. Corner Cut / Hesitation / Great Turn).
  Future<void> updateTag(String id, String tag) async {
    final idx = _moments.indexWhere((m) => m.id == id);
    if (idx < 0) return;
    _moments[idx] = _moments[idx].copyWith(tag: tag, reviewed: true);
    if (_activeQuickTagId == id) {
      _dismissQuickTag(notify: false);
    }
    notifyListeners();
    await _persist();
  }

  /// Apply a 1-tap Park Review tag and remove from the unreviewed queue.
  Future<void> reviewMoment(String id, String tag) => updateTag(id, tag);

  /// Mark a bookmark discarded in Park Review (excluded from unreviewed queue
  /// and 5090 LoRA manifest, while keeping the persisted JSON manifest synced).
  Future<void> discardMoment(String id) async {
    final idx = _moments.indexWhere((m) => m.id == id);
    if (idx < 0) return;
    _moments[idx] = _moments[idx].copyWith(
      tag: 'Discard',
      reviewed: true,
      discarded: true,
    );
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

  String _lastManifestPath = '';

  /// Path of the most recent `5090_manifest.json` export ('' if none).
  String get lastManifestPath => _lastManifestPath;

  /// Directory that holds the bookmark file (manifest is written beside it).
  String get storageDirPath {
    final idx = _resolvedPath.lastIndexOf('/');
    return idx <= 0 ? '.' : _resolvedPath.substring(0, idx);
  }

  /// Build the 5090 LoRA v4 ingest manifest (chronological order).
  Map<String, dynamic> buildLoraManifest({DateTime? now}) {
    final exported = (now ?? DateTime.now()).toUtc();
    final ordered = _moments.where((m) => !m.discarded).toList()
      ..sort((a, b) => a.epochMs.compareTo(b.epochMs));
    return {
      'version': kLoraManifestVersion,
      'exported_at': exported.toIso8601String(),
      'device': kLoraManifestDevice,
      'moments': ordered.map((m) => m.toManifestJson()).toList(),
    };
  }

  String exportLoraManifestString({DateTime? now}) =>
      const JsonEncoder.withIndent('  ')
          .convert(buildLoraManifest(now: now));

  /// Write `5090_manifest.json` next to the bookmark file. Returns the path,
  /// or '' if the write failed.
  Future<String> exportLoraManifest({DateTime? now}) async {
    final path = '$storageDirPath/$kLoraManifestFilename';
    try {
      final file = File(path);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(exportLoraManifestString(now: now), flush: true);
      _lastManifestPath = path;
      _mirrorToExternal(now: now);
      notifyListeners();
      return path;
    } catch (e) {
      debugPrint('[riviewrc] 5090 manifest export failed: $e');
      _mirrorToExternal(now: now);
      return '';
    }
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

    _mirrorToExternal();
  }

  @override
  void dispose() {
    _quickTagTimer?.cancel();
    super.dispose();
  }
}
