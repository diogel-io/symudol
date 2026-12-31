import Flutter
import UIKit
import UserNotifications

/// Permission to show notifications, and the token Diogel's push service needs
/// to reach this phone (#53). It answers `io.diogel.symudol/nip46_push`.
///
/// iOS is asked for permission, and for a token, only when Dart asks. The token
/// is handed to Dart and never logged or stored here.
final class PushRegistration {
  /// Calls waiting for iOS to give a token or refuse one.
  private var waiting: [FlutterResult] = []

  func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/nip46_push",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "permission":
        Self.permission(result)
      case "requestPermission":
        Self.requestPermission(result)
      case "register":
        self?.register(result)
      case "unregister":
        UIApplication.shared.unregisterForRemoteNotifications()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func received(token: Data) {
    answer(token.map { String(format: "%02x", $0) }.joined())
  }

  func failed(_ error: Error) {
    // The code only: the message is iOS's own and isn't needed.
    let code = (error as NSError).code
    answer(FlutterError(code: "failed", message: "no push token (\(code))", details: nil))
  }

  private func register(_ result: @escaping FlutterResult) {
    waiting.append(result)
    // Apple says to ask at each launch and never to keep an old token. iOS
    // answers through the app delegate, and only once it has a connection.
    UIApplication.shared.registerForRemoteNotifications()
  }

  private func answer(_ value: Any) {
    let results = waiting
    waiting = []
    results.forEach { $0(value) }
  }

  /// The Dart `Nip46PushPermission` name for what the user has allowed.
  private static func permission(_ result: @escaping FlutterResult) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let name: String
      switch settings.authorizationStatus {
      case .notDetermined:
        name = "notAsked"
      case .denied:
        name = "denied"
      default:
        name = "allowed"
      }
      DispatchQueue.main.async { result(name) }
    }
  }

  /// Shows iOS's question the first time. Later it answers without asking.
  private static func requestPermission(_ result: @escaping FlutterResult) {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
      allowed, error in
      DispatchQueue.main.async {
        if error != nil {
          result(FlutterError(code: "failed", message: "could not ask", details: nil))
        } else {
          result(allowed)
        }
      }
    }
  }
}

/// What happens with a notification once it's here (#62). It answers
/// `io.diogel.symudol/nip46_notifications`.
///
/// A tap only opens Symudol. The notification carries no request, so all Dart
/// learns is that one was tapped; the request itself comes from the relay, and
/// only after the unlock.
final class NotificationTaps: NSObject, UNUserNotificationCenterDelegate {
  private var opened = false
  private var channel: FlutterMethodChannel?

  func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/nip46_notifications",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "takeOpened":
        let opened = self?.opened ?? false
        self?.opened = false
        result(opened)
      case "clear":
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  /// While Symudol is open the request itself is on the screen.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    opened = true
    channel?.invokeMethod("opened", arguments: nil)
    completionHandler()
  }
}
