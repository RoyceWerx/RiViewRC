// Impeller GLSL Fragment Shader loader & uniform packer for the AR Path Ribbon.
//
// Preloads shaders/ar_path_ribbon.frag once at startup via FragmentProgram.
// Falls back cleanly to null (so ModelRendererPainter uses the existing Canvas
// path/chevron/floor-bar painter) whenever the shader hasn't finished loading
// or in headless widget tests where FragmentProgram assets aren't available.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Immutable uniform payload matching shaders/ar_path_ribbon.frag layout.
class ArPathShaderUniforms {
  final Size resolution;
  final Color color;
  final double scrollPhase;
  final double alphaScale;
  final bool nightStealth;
  final double slowdownY;
  final bool slowdownActive;
  final double slowdownWarmth;
  final double topY;
  final double bottomY;
  final double centerX;
  final double halfWidth;

  const ArPathShaderUniforms({
    required this.resolution,
    required this.color,
    required this.scrollPhase,
    required this.alphaScale,
    required this.nightStealth,
    required this.slowdownY,
    required this.slowdownActive,
    required this.slowdownWarmth,
    required this.topY,
    required this.bottomY,
    required this.centerX,
    required this.halfWidth,
  });

  /// Pack uniforms into the exact 16-float order declared in
  /// shaders/ar_path_ribbon.frag.
  List<double> toFloatList() {
    final safeW = resolution.width.isFinite && resolution.width > 0
        ? resolution.width
        : 1.0;
    final safeH = resolution.height.isFinite && resolution.height > 0
        ? resolution.height
        : 1.0;
    final clampedAlpha = alphaScale.clamp(0.0, 1.0);
    final clampedWarmth = slowdownWarmth.clamp(0.0, 1.0);

    return <double>[
      safeW,                                    // 0: uResolution.x
      safeH,                                    // 1: uResolution.y
      color.r,                                  // 2: uColor.r
      color.g,                                  // 3: uColor.g
      color.b,                                  // 4: uColor.b
      color.a,                                  // 5: uColor.a
      scrollPhase % 1.0,                        // 6: uScrollPhase
      clampedAlpha,                             // 7: uAlphaScale
      nightStealth ? 1.0 : 0.0,                 // 8: uNightStealth
      slowdownY.isFinite ? slowdownY : 0.0,     // 9: uSlowdownY
      slowdownActive ? 1.0 : 0.0,               // 10: uSlowdownActive
      clampedWarmth,                            // 11: uSlowdownWarmth
      topY.isFinite ? topY : 0.0,               // 12: uTopY
      bottomY.isFinite ? bottomY : safeH,       // 13: uBottomY
      centerX.isFinite ? centerX : safeW * 0.5, // 14: uCenterX
      halfWidth.isFinite && halfWidth > 1.0 ? halfWidth : safeW * 0.25, // 15: uHalfWidth
    ];
  }

  /// Apply all 16 float uniforms to a live Impeller [ui.FragmentShader].
  void applyTo(ui.FragmentShader shader) {
    final values = toFloatList();
    for (int i = 0; i < values.length; i++) {
      shader.setFloat(i, values[i]);
    }
  }
}

/// Process-wide cache for the compiled AR path ribbon FragmentProgram.
class ArPathShaderCache {
  static const String assetPath = 'shaders/ar_path_ribbon.frag';

  static ui.FragmentProgram? _program;
  static Future<bool>? _loading;
  static bool _failed = false;

  static bool get isLoaded => _program != null;
  static bool get loadFailed => _failed;

  /// Asynchronously compile & cache the fragment program once.
  /// Safe to call multiple times and safe in headless tests (never throws).
  static Future<bool> preload() {
    if (_program != null) return Future.value(true);
    if (_failed) return Future.value(false);
    return _loading ??= _loadInternal();
  }

  static Future<bool> _loadInternal() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(assetPath);
      return true;
    } catch (e) {
      _failed = true;
      debugPrint('[opview] ArPathShader unavailable, using Canvas fallback: $e');
      return false;
    }
  }

  /// Create a configured [ui.FragmentShader], or return null to trigger the
  /// seamless Canvas fallback painter.
  static ui.FragmentShader? createShader(ArPathShaderUniforms uniforms) {
    final prog = _program;
    if (prog == null) return null;
    try {
      final shader = prog.fragmentShader();
      uniforms.applyTo(shader);
      return shader;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _program = null;
    _loading = null;
    _failed = false;
  }
}
