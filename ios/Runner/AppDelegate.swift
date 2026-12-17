import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// The NIP-46 background task, while one is held (#54).
  private var nip46BackgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// Receives pairing links (#55). Held here because Flutter keeps scene
  /// delegates weakly.
  private let nip46Links = Nip46LinkReceiver()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerNip46BackgroundTask(engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "Nip46Links") {
      nip46Links.attach(to: registrar)
    }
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

/// Pairing links from other apps (#55): a `nostrconnect:` link, or the
/// Universal Link `https://diogel.io/connect/<client-pubkey>#<params>`.
///
/// It answers the `io.diogel.symudol/nip46_links` channel as Android's
/// `Nip46Links.kt` does (#31): the latest link is kept in memory, handed to
/// Dart once by `takeLink`, and announced by `linkAvailable`. Dart holds it
/// until unlock and opens the connect approval; nothing connects without
/// the user's approval. A link carries the client's secret, so it is never
/// logged or stored.
///
/// It is a Flutter scene delegate rather than an override in
/// `SceneDelegate`, so Flutter's own scene handling is untouched. Flutter
/// replays a cold start's connection options to it once the engine
/// connects.
final class Nip46LinkReceiver: NSObject, FlutterSceneLifeCycleDelegate {
  private var pending: String?
  private var channel: FlutterMethodChannel?

  func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/nip46_links",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "takeLink":
        let link = self?.pending
        self?.pending = nil
        result(link)
      case "setLinksEnabled":
        // NIP-46 is always on for iOS (#49), so the scheme stays registered.
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    registrar.addSceneDelegate(self)
  }

  /// Only a `nostrconnect:` link, or an `https://diogel.io/connect/` one
  /// with no port or user. The same rules as
  /// `Nip46TokenCodec.linkToNostrconnect`, which checks the rest.
  static func accepts(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "nostrconnect":
      return true
    case "https":
      return url.host?.lowercased() == "diogel.io"
        && url.port == nil
        && url.user == nil
        && url.path.hasPrefix("/connect/")
    default:
      return false
    }
  }

  private func receive(_ url: URL?) -> Bool {
    guard let url = url, Self.accepts(url) else {
      return false
    }
    // The latest link wins, as on Android.
    pending = url.absoluteString
    channel?.invokeMethod("linkAvailable", arguments: nil)
    return true
  }

  /// A link Symudol was launched with.
  @objc(scene:willConnectToSession:options:)
  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let options = connectionOptions else {
      return false
    }
    for activity in options.userActivities
    where activity.activityType == NSUserActivityTypeBrowsingWeb {
      if receive(activity.webpageURL) {
        return true
      }
    }
    for context in options.urlContexts {
      if receive(context.url) {
        return true
      }
    }
    return false
  }

  /// A `nostrconnect:` link opened while Symudol is running.
  @objc(scene:openURLContexts:)
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    var handled = false
    for context in URLContexts where receive(context.url) {
      handled = true
    }
    return handled
  }

  /// A Universal Link opened while Symudol is running.
  @objc(scene:continueUserActivity:)
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool {
    guard userActivity.activityType == NSUserActivityTypeBrowsingWeb else {
      return false
    }
    return receive(userActivity.webpageURL)
  }
}
