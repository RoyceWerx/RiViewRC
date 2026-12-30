import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, AVAudioPlayerDelegate {
  private var chimePlayer: AVAudioPlayer?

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
