// augmented road view — the main onroad screen
// ported from openpilot selfdrive/ui/onroad/augmented_road_view.py
// + dashy augmented_road_view.js for video-scale-aware calibration
//
// layer stack (matches stock render order):
//   0. RTCVideoView (BoxFit.cover)
//   1. ClipRect -> ModelRenderer + HudRenderer + AlertRenderer
//   2. EngagementBorder (on top of everything)

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/selfdrive/ui/onroad/adaptive_ar.dart';
import 'package:opview/selfdrive/ui/onroad/model_renderer.dart';
import 'package:opview/services/stereo_chimes.dart';
import 'package:opview/selfdrive/ui/onroad/hud_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/alert_renderer.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_overlay.dart';
import 'package:opview/selfdrive/ui/onroad/vector_view_painter.dart';
import 'package:opview/selfdrive/ui/onroad/vehicle_sprites.dart';
import 'package:opview/selfdrive/ui/onroad/connect_overlay.dart';

// -- border colors (augmented_road_view.py:23-27) --

const borderColors = {
  UIStatus.disengaged: Color(0xFF122839),
  UIStatus.override_: Color(0xFF89928D),
  UIStatus.engaged: Color(0xFF167F40),
};

class AugmentedRoadView extends StatefulWidget {
  final UIState uiState;
  final RTCVideoRenderer? videoRenderer;

  /// Optional backdrop drawn instead of the camera feed (Demo Mode night road).
  final Widget? background;

  /// When set, the connecting overlay offers "Try Interactive Demo".
  final VoidCallback? onDemoPressed;

  /// Optional UX controller enabling 3D Vector View, Night Stealth, Quick Dock,
  /// Telemetry Strip, and Flag Moment bookmarks.
  final HudUxController? uxController;

  /// Source label for Flag Moment metadata ('live' or 'demo').
  final String uxSource;

  /// Optional scenario label for Flag Moment metadata in Demo Mode.
  final String scenarioLabel;

  /// Optional bottom inset for Quick-Control Dock (e.g. above Demo scenario bar).
  final double uxBottomInset;

  /// Optional animation phase (0..1) for 3D Vector View when externally driven.
  final double? vectorAnimPhase;

  /// Optional external Adaptive AR controller (e.g. driven by Demo Mode or tests).
  final AdaptiveArController? adaptiveArController;

  /// Optional external Stereo Chime engine (e.g. for Demo Mode previews or tests).
  final StereoChimeEngine? stereoChimeEngine;

  const AugmentedRoadView({
    super.key,
    required this.uiState,
    this.videoRenderer,
    this.background,
    this.onDemoPressed,
    this.uxController,
    this.uxSource = 'live',
    this.scenarioLabel = '',
    this.uxBottomInset = 0,
    this.vectorAnimPhase,
    this.adaptiveArController,
    this.stereoChimeEngine,
  });

  @override
  State<AugmentedRoadView> createState() => _AugmentedRoadViewState();
}

class _AugmentedRoadViewState extends State<AugmentedRoadView>
    with SingleTickerProviderStateMixin {
  AnimationController? _vectorClock;
  late final AdaptiveArController _ownAdaptiveAr;
  late final StereoChimeEngine _ownChimeEngine;
  final ValueNotifier<double> _chromeOpacity = ValueNotifier<double>(1.0);

  AdaptiveArController get _adaptiveAr =>
      widget.adaptiveArController ?? _ownAdaptiveAr;
  StereoChimeEngine get _chimeEngine =>
      widget.stereoChimeEngine ?? _ownChimeEngine;

  @override
  void initState() {
    super.initState();
    _ownAdaptiveAr = AdaptiveArController();
    _ownChimeEngine = StereoChimeEngine();
    // Photorealistic vehicle sprites: decode once, repaint when ready.
    VehicleSpriteAtlas.instance.addListener(_onSpritesReady);
    VehicleSpriteAtlas.instance.ensureLoaded();
    if (widget.uxController != null && widget.vectorAnimPhase == null) {
      _vectorClock = AnimationController(
        vsync: this,
        duration: const Duration(seconds: 6),
      )..repeat();
    }
  }

  @override
  void dispose() {
    VehicleSpriteAtlas.instance.removeListener(_onSpritesReady);
    _vectorClock?.dispose();
    _chromeOpacity.dispose();
    super.dispose();
  }

  void _onSpritesReady() {
    if (mounted) setState(() {});
  }
  // cached transform inputs — only recompute when these change
  List<double> _cachedRpyCalib = [];
  List<double> _cachedWideFromDeviceEuler = [];
  String _cachedCalStatus = '';
  String _cachedDeviceType = '';
  String _cachedSensor = '';
  String _cachedStreamType = '';
  double _cachedScreenW = 0;
  double _cachedScreenH = 0;
  List<List<double>> _cachedTransform = [
    [0, 0, 0], [0, 0, 0], [0, 0, 0],
  ];

  @override
  Widget build(BuildContext context) {
    final ux = widget.uxController;
    if (ux != null) {
      return ListenableBuilder(
        listenable: ux,
        builder: (context, _) => _buildBody(context),
      );
    }
    return _buildBody(context);
  }

  Widget _buildBody(BuildContext context) {
    final ux = widget.uxController;
    final vectorMode = ux?.vectorViewEnabled ?? false;
    final nightStealth = ux?.nightStealthEnabled ?? false;

    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(builder: (context, constraints) {
        final screenW = constraints.maxWidth;
        final screenH = constraints.maxHeight;
        final scale = screenH / 1080.0;
        final borderSize = uiBorderSize * scale;

        // recompute transform only when inputs change
        final transform = _getTransform(screenW, screenH);

        // content rect (inside border)
        final contentRect = Rect.fromLTWH(
          borderSize, borderSize,
          screenW - 2 * borderSize, screenH - 2 * borderSize,
        );

        return MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // layer 0 + 1a: video/3D vector view + model overlay
              if (vectorMode)
                _vectorViewLayer(screenW, screenH, nightStealth)
              else ...[
                if (nightStealth)
                  const ColoredBox(
                    key: Key('night-stealth-backdrop'),
                    color: Color(0xFF000000),
                  )
                else
                  _videoLayer(),
                ClipRect(
                  clipper: _ContentClipper(contentRect),
                  child: CameraArModelLayer(
                    state: widget.uiState,
                    carSpaceTransform: transform,
                    contentRect: contentRect,
                    nightStealth: nightStealth,
                    arMinimal: ux?.arMinimal ?? false,
                    adaptiveArEnabled: ux?.adaptiveArEnabled ?? true,
                    chimeMode: ux?.chimeMode ?? ChimeMode.stereo,
                    adaptiveArController: _adaptiveAr,
                    stereoChimeEngine: _chimeEngine,
                    chromeOpacityNotifier: _chromeOpacity,
                    bottomInset: widget.uxBottomInset,
                  ),
                ),
              ],

              // layer 1b: HUD + alerts — always visible
              // RepaintBoundary isolates widget rebuilds from the video/model layer
              Padding(
                padding: EdgeInsets.all(borderSize),
                child: RepaintBoundary(
                  child: ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        HudRenderer(
                          uiState: widget.uiState,
                          scale: scale,
                          nightStealth: nightStealth,
                          hideJetlinkPill: ux != null && ux.telemetryStripOpen,
                        ),
                        AlertRenderer(
                          uiState: widget.uiState,
                          scale: scale,
                          nightStealth: nightStealth,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // layer 2: engagement border — dimmed out in Night Stealth
              if (!nightStealth)
                CustomPaint(
                  size: Size(screenW, screenH),
                  painter: _EngagementBorderPainter(
                    status: widget.uiState.status,
                    borderSize: borderSize,
                  ),
                ),

              // layer 2b: interactive UX overlay (when connected)
              if (ux != null && widget.uiState.isConnected)
                HudUxOverlay(
                  uiState: widget.uiState,
                  uxController: ux,
                  source: widget.uxSource,
                  chromeOpacityNotifier: _chromeOpacity,
                  onChromeInteraction: _adaptiveAr.notifyUserInteraction,
                  scenarioLabel: widget.scenarioLabel,
                  bottomInset: widget.uxBottomInset,
                ),

              // layer 3: Tesla-FSD / Rivian-dark standby & connection screen
              if (!widget.uiState.isConnected)
                ConnectStandbyOverlay(
                  uiState: widget.uiState,
                  scale: scale,
                  onDemoPressed: widget.onDemoPressed,
                ),
            ],
          ),
        );
      }),
    );
  }

  /// FSD-style 3D chase-cam vector layer
  Widget _vectorViewLayer(double screenW, double screenH, bool nightStealth) {
    final ux = widget.uxController;
    final bottomClearance = nightStealth
        ? 0.0
        : widget.uxBottomInset + ((ux?.quickDockOpen ?? true) ? 84.0 : 48.0);
    final externalPhase = widget.vectorAnimPhase;
    if (externalPhase != null) {
      return CustomPaint(
        key: const Key('fsd-vector-view'),
        size: Size(screenW, screenH),
        painter: FsdVectorViewPainter(
          sprites: VehicleSpriteAtlas.instance,
          state: widget.uiState,
          animPhase: externalPhase,
          nightStealth: nightStealth,
          bottomClearance: bottomClearance,
          showCurbMargin: ux?.curbMarginEnabled ?? false,
        ),
      );
    }
    final clock = _vectorClock;
    if (clock == null) {
      return CustomPaint(
        key: const Key('fsd-vector-view'),
        size: Size(screenW, screenH),
        painter: FsdVectorViewPainter(
          sprites: VehicleSpriteAtlas.instance,
          state: widget.uiState,
          animPhase: 0.0,
          nightStealth: nightStealth,
          bottomClearance: bottomClearance,
          showCurbMargin: ux?.curbMarginEnabled ?? false,
        ),
      );
    }
    return AnimatedBuilder(
      animation: clock,
      builder: (context, _) => CustomPaint(
        key: const Key('fsd-vector-view'),
        size: Size(screenW, screenH),
        painter: FsdVectorViewPainter(
          sprites: VehicleSpriteAtlas.instance,
          state: widget.uiState,
          animPhase: clock.value,
          nightStealth: nightStealth,
          bottomClearance: bottomClearance,
          showCurbMargin: ux?.curbMarginEnabled ?? false,
        ),
      ),
    );
  }

  /// video layer: RTCVideoView with BoxFit.cover, or black placeholder
  Widget _videoLayer() {
    if (widget.background != null) {
      return widget.background!;
    }
    if (widget.videoRenderer == null) {
      return Container(color: Colors.black);
    }
    return RTCVideoView(
      widget.videoRenderer!,
      objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
    );
  }

  /// return cached transform, recompute only when inputs changed
  List<List<double>> _getTransform(double screenW, double screenH) {
    final st = widget.uiState;
    if (screenW == _cachedScreenW &&
        screenH == _cachedScreenH &&
        st.calStatus == _cachedCalStatus &&
        st.deviceType == _cachedDeviceType &&
        st.sensor == _cachedSensor &&
        st.streamType == _cachedStreamType &&
        listEquals(st.rpyCalib, _cachedRpyCalib) &&
        listEquals(st.wideFromDeviceEuler, _cachedWideFromDeviceEuler)) {
      return _cachedTransform;
    }

    _cachedScreenW = screenW;
    _cachedScreenH = screenH;
    _cachedCalStatus = st.calStatus;
    _cachedDeviceType = st.deviceType;
    _cachedSensor = st.sensor;
    _cachedStreamType = st.streamType;
    _cachedRpyCalib = List.of(st.rpyCalib);
    _cachedWideFromDeviceEuler = List.of(st.wideFromDeviceEuler);
    _cachedTransform = _calcFrameMatrix(screenW, screenH);
    return _cachedTransform;
  }

  /// compute the 3D->2D projection matrix
  /// ported from augmented_road_view.py:161-218 + dashy augmented_road_view.js
  List<List<double>> _calcFrameMatrix(double screenW, double screenH) {
    final isWideCamera = widget.uiState.streamType == 'wideRoad';

    // camera config — ecam for wide, fcam for road (augmented_road_view.py:174-175)
    final deviceCamera = _lookupCamera();
    final camConfig = isWideCamera ? deviceCamera.ecam : deviceCamera.fcam;
    final intrinsic = camConfig.intrinsics;
    final camW = camConfig.width.toDouble();
    final camH = camConfig.height.toDouble();

    // RiViewRC shows the WebRTC frame with BoxFit.cover and no texture zoom,
    // so the overlay zoom is 1.0 (stock 1.1 / 2.0 zoom the video too).
    // Real Dec 29 R1S fcamera frames: lane lines match the paint at 1.0.
    final zoom = isWideCamera ? kWideOverlayZoom : kRoadOverlayZoom;

    // calibration: wide uses view_from_wide_calib, road uses view_from_calib (augmented_road_view.py:176)
    final calibration = isWideCamera ? _computeWideViewFromCalib() : _computeViewFromCalib();

    // video scale matches BoxFit.cover: use the larger ratio
    final videoScale = max(screenW / camW, screenH / camH);
    final focalScaled = intrinsic[0][0] * videoScale * zoom;

    // scaled intrinsic: positive focal for Flutter Canvas (Y-down)
    // stock openpilot uses -focal for OpenGL (Y-up), dashy uses -focal + canvas transform
    final scaledIntrinsic = [
      [focalScaled, 0.0, screenW / 2],
      [0.0, focalScaled, screenH / 2],
      [0.0, 0.0, 1.0],
    ];

    // final transform: scaledIntrinsic @ calibration
    return matmul3x3(scaledIntrinsic, calibration);
  }

  /// look up camera by device type + sensor, fallback to default
  DeviceCameraConfig _lookupCamera() {
    final st = widget.uiState;
    if (st.deviceType.isNotEmpty && st.sensor.isNotEmpty) {
      return deviceCameras[(st.deviceType, st.sensor)] ?? defaultDeviceCamera;
    }
    return defaultDeviceCamera;
  }

  /// road camera: view_from_calib = VIEW_FRAME_FROM_DEVICE_FRAME @ device_from_calib
  List<List<double>> _computeViewFromCalib() {
    final st = widget.uiState;
    if (st.rpyCalib.length != 3 || st.calStatus != 'calibrated') {
      return viewFrameFromDeviceFrame;
    }
    final deviceFromCalib = rotFromEuler(st.rpyCalib);
    return matmul3x3(viewFrameFromDeviceFrame, deviceFromCalib);
  }

  /// wide camera: view_from_wide_calib = VIEW_FRAME_FROM_DEVICE_FRAME @ wide_from_device @ device_from_calib
  /// (augmented_road_view.py:157-159)
  List<List<double>> _computeWideViewFromCalib() {
    final st = widget.uiState;
    if (st.rpyCalib.length != 3 || st.calStatus != 'calibrated') {
      return viewFrameFromDeviceFrame;
    }
    final deviceFromCalib = rotFromEuler(st.rpyCalib);
    if (st.wideFromDeviceEuler.length == 3) {
      final wideFromDevice = rotFromEuler(st.wideFromDeviceEuler);
      return matmul3x3(viewFrameFromDeviceFrame, matmul3x3(wideFromDevice, deviceFromCalib));
    }
    // fallback: same as road calibration
    return matmul3x3(viewFrameFromDeviceFrame, deviceFromCalib);
  }
}

// -- content area clipper (replaces scissor mode from stock) --

class _ContentClipper extends CustomClipper<Rect> {
  final Rect contentRect;
  _ContentClipper(this.contentRect);

  @override
  Rect getClip(Size size) => contentRect;

  @override
  bool shouldReclip(_ContentClipper oldClipper) => oldClipper.contentRect != contentRect;
}

// -- engagement border painter --

class _EngagementBorderPainter extends CustomPainter {
  final UIStatus status;
  final double borderSize;

  _EngagementBorderPainter({required this.status, required this.borderSize});

  @override
  void paint(Canvas canvas, Size size) {
    // outer black border
    final outerRect = Offset.zero & size;
    canvas.drawRect(outerRect, Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderSize);

    // inner colored rounded rect
    final innerRect = Rect.fromLTWH(
      borderSize / 2, borderSize / 2,
      size.width - borderSize, size.height - borderSize,
    );
    final borderColor = borderColors[status] ?? borderColors[UIStatus.disengaged]!;
    final rrect = RRect.fromRectAndRadius(innerRect, Radius.circular(borderSize * 1.2));
    canvas.drawRRect(rrect, Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderSize);
  }

  @override
  bool shouldRepaint(_EngagementBorderPainter old) =>
    old.status != status || old.borderSize != borderSize;
}

