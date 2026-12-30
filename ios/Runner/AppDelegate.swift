import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, AVAudioPlayerDelegate {
  private var chimePlayer: AVAudioPlayer?
  private var navShareChannel: FlutterMethodChannel?
  private var pendingSharedNav: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // start with screen on (matches Android FLAG_KEEP_SCREEN_ON in onCreate)
    UIApplication.shared.isIdleTimerDisabled = true

    if let url = launchOptions?[.url] as? URL {
      pendingSharedNav = url.absoluteString
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // wake lock: toggle idle timer via platform channel
    let wakeChannel = FlutterMethodChannel(
      name: "org.dragonpilot.opview/wake_lock",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    wakeChannel.setMethodCallHandler { (call, result) in
      if call.method == "setKeepScreenOn" {
        let enabled = (call.arguments as? Bool) ?? true
        UIApplication.shared.isIdleTimerDisabled = enabled
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    // 1-tap Google Maps share / geo: deep-link bridge
    let shareChannel = FlutterMethodChannel(
      name: "org.dragonpilot.opview/nav_share",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    self.navShareChannel = shareChannel
    shareChannel.setMethodCallHandler { [weak self] (call, result) in
      if call.method == "getInitialSharedNav" {
        let initial = self?.pendingSharedNav
        self?.pendingSharedNav = nil
        result(initial)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    // directional L/R stereo micro-chimes (mixWithOthers + duckOthers)
    let chimesChannel = FlutterMethodChannel(
      name: "org.dragonpilot.opview/stereo_chimes",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    chimesChannel.setMethodCallHandler { [weak self] (call, result) in
      if call.method == "playWav" {
        if let args = call.arguments as? [String: Any],
           let wavTyped = args["wav"] as? FlutterStandardTypedData {
          self?.playStereoWav(wavTyped.data)
        }
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    forwardSharedNav(url.absoluteString)
    return true
  }

  override func application(
    _ application: UIApplication,
    continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
  ) -> Bool {
    if let url = userActivity.webpageURL {
      forwardSharedNav(url.absoluteString)
      return true
    }
    return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
  }

  private func forwardSharedNav(_ text: String) {
    if let ch = navShareChannel {
      ch.invokeMethod("onSharedNav", arguments: text)
    } else {
      pendingSharedNav = text
    }
  }

  private func playStereoWav(_ data: Data) {
    do {
      chimePlayer?.stop()
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, options: [.mixWithOthers, .duckOthers])
      try session.setActive(true)
      let player = try AVAudioPlayer(data: data)
      player.delegate = self
      player.prepareToPlay()
      player.play()
      chimePlayer = player
    } catch {
      chimePlayer = nil
    }
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    if chimePlayer === player {
      chimePlayer = nil
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }
}
