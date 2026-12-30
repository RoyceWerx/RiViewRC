import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // start with screen on (matches Android FLAG_KEEP_SCREEN_ON in onCreate)
    UIApplication.shared.isIdleTimerDisabled = true

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // wake lock: toggle idle timer via platform channel
    let channel = FlutterMethodChannel(
      name: "org.dragonpilot.opview/wake_lock",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { (call, result) in
      if call.method == "setKeepScreenOn" {
        let enabled = (call.arguments as? Bool) ?? true
        UIApplication.shared.isIdleTimerDisabled = enabled
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
