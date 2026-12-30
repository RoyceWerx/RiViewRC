// opview app shell
// dark theme, single screen, no navigation needed

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/selfdrive/ui/onroad/ar_path_shader.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/services/connection_manager.dart';
import 'package:opview/selfdrive/ui/demo_mode.dart';
import 'package:opview/selfdrive/ui/onroad/hud_ux_controller.dart';
import 'package:opview/services/nav_destination.dart';
import 'package:opview/services/tough_spots.dart';

class OpviewApp extends StatefulWidget {
  const OpviewApp({super.key});

  @override
  State<OpviewApp> createState() => _OpviewAppState();
}

class _OpviewAppState extends State<OpviewApp> with WidgetsBindingObserver {
  late final UIState _uiState;
  late final HudUxController _uxController;
  late final ConnectionManager _connectionManager;
  final NavShareBridge _navShareBridge = NavShareBridge();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _uiState = UIState();
    _uxController = HudUxController()..init();
    _connectionManager = ConnectionManager(_uiState);
    _connectionManager.start();
    ArPathShaderCache.preload();
    ToughSpotStore.loadFromAsset();
    _navShareBridge.start(onShared: _handleSharedNav);
  }

  Future<void> _handleSharedNav(String raw) async {
    final dest = await parseGoogleMapsInput(raw);
    if (dest == null) return;
    await _submitNavDestination(dest);
  }

  Future<void> _submitNavDestination(NavDestination dest) async {
    _uiState.setActiveDestination(dest);
    await _connectionManager.sendNavDestination(dest.toSetNavDestinationJson());
  }

  @override
  void dispose() {
    _navShareBridge.dispose();
    WidgetsBinding.instance.removeObserver(this);
    // async cleanup — best-effort, State.dispose() is sync
    _connectionManager.dispose();
    _uxController.dispose();
    _uiState.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint('[opview] app resumed, reconnecting');
      _connectionManager.reconnect();
    } else if (state == AppLifecycleState.paused) {
      debugPrint('[opview] app paused, stopping');
      _connectionManager.pause();
    }
  }


  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RiViewRC',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: Colors.black,
      ),
      home: ListenableBuilder(
        listenable: _uiState,
        builder: (context, _) => Builder(
          builder: (context) => AugmentedRoadView(
            uiState: _uiState,
            videoRenderer: _connectionManager.videoRenderer,
            uxController: _uxController,
            uxSource: 'live',
            decodedFramesProvider: _connectionManager.getDecodedVideoFrames,
            onSendNavDestination: _submitNavDestination,
            onDemoPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const DemoModeScreen(),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
