// Photorealistic 3D vehicle sprite atlas for the RiViewRC FSD-style vector view.
//
// Loads the studio-rendered, alpha-matted vehicle PNGs (2022 Rivian R1S Gen 1 in
// Red Canyon + sedan / SUV / pickup / semi traffic) once, caches them statically,
// and notifies listeners when they are ready. When the atlas is not loaded (e.g.
// synchronous headless unit tests) the painter falls back to the procedural
// vector vehicles, so nothing depends on asynchronous decoding.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum VehicleSpriteKind { r1sRedCanyon, sedan, suv, pickup, semi }

class VehicleSpriteAtlas extends ChangeNotifier {
  VehicleSpriteAtlas._();

  /// Process-wide shared atlas.
  static final VehicleSpriteAtlas instance = VehicleSpriteAtlas._();

  static const Map<VehicleSpriteKind, String> assetPaths = {
    VehicleSpriteKind.r1sRedCanyon: 'assets/vehicles/r1s_red_canyon.png',
    VehicleSpriteKind.sedan: 'assets/vehicles/traffic_sedan.png',
    VehicleSpriteKind.suv: 'assets/vehicles/traffic_suv.png',
    VehicleSpriteKind.pickup: 'assets/vehicles/traffic_pickup.png',
    VehicleSpriteKind.semi: 'assets/vehicles/traffic_semi.png',
  };

  final Map<VehicleSpriteKind, ui.Image> _images = {};
  Future<void>? _pending;
  bool _failed = false;

  /// True once every sprite has decoded successfully.
  bool get isReady => _images.length == assetPaths.length;

  /// True if loading failed (painter keeps the procedural fallback).
  bool get failed => _failed;

  ui.Image? operator [](VehicleSpriteKind kind) => _images[kind];

  ui.Image? get r1s => _images[VehicleSpriteKind.r1sRedCanyon];

  /// Loads all sprites once. Safe to call repeatedly.
  Future<void> ensureLoaded() {
    if (isReady) return Future<void>.value();
    return _pending ??= _loadAll();
  }

  Future<void> _loadAll() async {
    try {
      for (final entry in assetPaths.entries) {
        if (_images.containsKey(entry.key)) continue;
        final data = await rootBundle.load(entry.value);
        final codec = await ui.instantiateImageCodec(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        _images[entry.key] = frame.image;
      }
      _failed = false;
      notifyListeners();
    } catch (e) {
      _failed = true;
      _pending = null; // allow a retry later
      debugPrint('VehicleSpriteAtlas: failed to load vehicle sprites: $e');
    }
  }

  /// Test hook: clears cached sprites.
  @visibleForTesting
  void resetForTest() {
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
    _pending = null;
    _failed = false;
  }
}
