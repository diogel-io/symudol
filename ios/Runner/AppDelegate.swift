import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// The NIP-46 background task, while one is held (#54).
  private var nip46BackgroundTask: UIBackgroundTaskIdentifier = .invalid

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerNip46BackgroundTask(engineBridge.pluginRegistry)
  }

  /// Lets a NIP-46 response being answered when Symudol leaves the foreground
  /// reach its relay before iOS freezes the app (#54). The Dart side ends the
  /// task once the relay acknowledges it, or after 10 seconds. It runs no
  /// work of its own and declares no background mode.
  private func registerNip46BackgroundTask(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "Nip46BackgroundTask") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/nip46_background_task",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "begin":
        result(self.beginNip46BackgroundTask())
      case "end":
        self.endNip46BackgroundTask()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func beginNip46BackgroundTask() -> Bool {
    if nip46BackgroundTask != .invalid {
      return true
    }
    nip46BackgroundTask = UIApplication.shared.beginBackgroundTask(
      withName: "NIP-46 response"
    ) { [weak self] in
      // Out of time: hand it back, or iOS ends the app.
      self?.endNip46BackgroundTask()
    }
    return nip46BackgroundTask != .invalid
  }

  private func endNip46BackgroundTask() {
    guard nip46BackgroundTask != .invalid else {
      return
    }
    UIApplication.shared.endBackgroundTask(nip46BackgroundTask)
    nip46BackgroundTask = .invalid
  }
}
