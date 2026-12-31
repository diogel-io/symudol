import Flutter
import LocalAuthentication
import Security
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// The NIP-46 background task, while one is held (#54).
  private var nip46BackgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// Receives pairing links (#55). Held here because Flutter keeps scene
  /// delegates weakly.
  private let nip46Links = Nip46LinkReceiver()

  /// Face ID or Touch ID unlock (#58).
  private let biometricVault = BiometricKeychainVault()

  /// Covers Symudol in the app switcher (#58). Held here because Flutter
  /// keeps scene delegates weakly.
  private let privacyCover = PrivacyCover()

  /// Notification permission and the push token (#53).
  private let pushRegistration = PushRegistration()

  /// Taps on notifications (#62). Held here because iOS keeps its delegate
  /// weakly.
  private let notificationTaps = NotificationTaps()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Set before launch ends, or iOS drops the tap that started Symudol.
    UNUserNotificationCenter.current().delegate = notificationTaps
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    pushRegistration.received(token: deviceToken)
    super.application(
      application,
      didRegisterForRemoteNotificationsWithDeviceToken: deviceToken
    )
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    pushRegistration.failed(error)
    super.application(
      application,
      didFailToRegisterForRemoteNotificationsWithError: error
    )
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerNip46BackgroundTask(engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "Nip46Links") {
      nip46Links.attach(to: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BootClock") {
      BootClock.attach(to: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BiometricVault") {
      biometricVault.attach(to: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PrivacyCover") {
      registrar.addSceneDelegate(privacyCover)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SensitiveClipboard") {
      SensitiveClipboard.attach(to: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "Nip46Push") {
      pushRegistration.attach(to: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "Nip46Notifications") {
      notificationTaps.attach(to: registrar)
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

/// Pairing links from other apps (#55): a `nostrconnect:` link, the
/// Universal Link `https://diogel.io/connect/<client-pubkey>#<params>`, or
/// `symudol://connect?uri=<nostrconnect URI>` (#190). The `symudol` scheme
/// is also how a client detects Symudol, with `canOpenURL`.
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

  /// Only a `nostrconnect:` link, an `https://diogel.io/connect/` one with
  /// no port or user, or `symudol://connect` with a query, no port or user
  /// and no path (#190). Any other `symudol://` URL only opens Symudol. The
  /// same rules as `Nip46TokenCodec.linkToNostrconnect`, which checks the
  /// rest.
  static func accepts(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "nostrconnect":
      return true
    case "symudol":
      return url.host?.lowercased() == "connect"
        && url.port == nil
        && url.user == nil
        && (url.path.isEmpty || url.path == "/")
        && url.query != nil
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

  /// A `nostrconnect:` or `symudol:` link opened while Symudol is running.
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

/// A clock the user can't change, for PIN lockouts and the "PIN again after a
/// restart or 72 hours" rule (#58). It answers `io.diogel.symudol/clock` as
/// Android's `MainActivity` does (#16), with the same `elapsedRealtimeMs`
/// key.
///
/// `CLOCK_MONOTONIC` counts from boot and keeps counting while the phone
/// sleeps; setting the date or time in Settings doesn't move it. iOS has no
/// boot count, so `bootCount` is 0 and `bootId` names the boot instead.
enum BootClock {
  static func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/clock",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "now":
        let reading: [String: Any] = [
          "elapsedRealtimeMs": Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000),
          "bootCount": 0,
          "bootId": bootId,
        ]
        result(reading)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Names this boot, read once per launch. The kernel's boot session UUID
  /// where iOS gives it; otherwise the boot time, which moves when the
  /// date is changed. Failing both, a value for this launch only. Each
  /// fallback can make Symudol see a restart that didn't happen, which asks
  /// for the PIN again and starts a lockout over; none can shorten one.
  static let bootId: String = {
    if let id = bootSessionId() ?? bootTimeId() {
      return id
    }
    NSLog("BootClock: no boot identifier; using one per launch")
    return "launch:\(UUID().uuidString)"
  }()

  private static func bootSessionId() -> String? {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else {
      return nil
    }
    // One more than asked for, so the string always ends in a NUL.
    var buffer = [CChar](repeating: 0, count: size + 1)
    guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
      return nil
    }
    let uuid = String(cString: buffer)
    return uuid.isEmpty ? nil : "session:\(uuid)"
  }

  private static func bootTimeId() -> String? {
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    var bootTime = timeval()
    var size = MemoryLayout<timeval>.stride
    guard sysctl(&mib, u_int(mib.count), &bootTime, &size, nil, 0) == 0, bootTime.tv_sec > 0 else {
      return nil
    }
    return "boottime:\(bootTime.tv_sec).\(bootTime.tv_usec)"
  }
}

/// Face ID or Touch ID unlock (#58). It answers `io.diogel.symudol/biometric`
/// with the methods of Android's `BiometricVault.kt` (#23).
///
/// The vault's data key is kept in a Keychain item that needs the currently
/// enrolled Face ID or Touch ID for every read, so the Keychain, not a yes
/// from a dialog, guards it. The item is on this device only, never synced
/// or backed up, and exists only while the phone has a passcode. Enrolling
/// a new face or finger, or removing the passcode, makes it unreadable; Dart
/// then turns biometric unlock off and the PIN still works.
///
/// Each wrap writes a new item, named by `alias`, beside the old one. The old
/// ones are deleted only once the new one has been read back. The data key
/// is never logged (SR-21).
final class BiometricKeychainVault {
  private static let service = "io.diogel.symudol.biometric"
  private static let aliasPrefix = "symudol_biometric_dek"

  /// Keychain reads with Face ID wait for the user, so they run here and
  /// answer on the main thread.
  private let queue = DispatchQueue(label: "io.diogel.symudol.biometric")

  func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/biometric",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "unavailable", message: "no biometric vault", details: nil))
        return
      }
      self.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "availability":
      result(Self.availability())
    case "kind":
      result(Self.kind())
    case "wrap":
      guard let dek = (args?["dek"] as? FlutterStandardTypedData)?.data, !dek.isEmpty else {
        result(FlutterError(code: "INVALID_ARGS", message: "dek required", details: nil))
        return
      }
      queue.async {
        let answer = self.wrap(dek)
        DispatchQueue.main.async { result(answer) }
      }
    case "unwrap":
      guard let alias = args?["alias"] as? String, Self.isBiometricAlias(alias) else {
        result(FlutterError(code: "INVALID_ARGS", message: "alias required", details: nil))
        return
      }
      queue.async {
        let answer = self.unwrap(alias)
        DispatchQueue.main.async { result(answer) }
      }
    case "deleteKey":
      queue.async {
        let status = SecItemDelete(Self.baseQuery() as CFDictionary)
        let answer: Any? = status == errSecSuccess || status == errSecItemNotFound
          ? nil
          : FlutterError(code: "failed", message: "could not delete the key", details: nil)
        DispatchQueue.main.async { result(answer) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func isBiometricAlias(_ alias: String) -> Bool {
    alias.hasPrefix("\(aliasPrefix).")
  }

  /// The Dart name for whether Face ID or Touch ID can be used now.
  static func availability() -> String {
    let context = LAContext()
    var error: NSError?
    if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
      return "available"
    }
    switch error.flatMap({ LAError.Code(rawValue: $0.code) }) {
    case .biometryNotEnrolled:
      return "noneEnrolled"
    case .biometryLockout:
      // Enrolled, but locked until the passcode is entered: the unlock
      // screen says so when it is tried.
      return "available"
    case .biometryNotAvailable where context.biometryType == .none:
      return "noHardware"
    default:
      return "unavailable"
    }
  }

  /// The Dart `BiometricKind` name for what the phone has.
  static func kind() -> String {
    let context = LAContext()
    var error: NSError?
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    switch context.biometryType {
    case .faceID:
      return "faceId"
    case .touchID:
      return "touchId"
    default:
      return "fingerprintOrFace"
    }
  }

  private static func baseQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
    ]
  }

  private static func context(reason: String) -> LAContext {
    let context = LAContext()
    context.localizedReason = reason
    context.localizedCancelTitle = "Use PIN"
    // Biometrics only: no passcode fallback, which the item would refuse.
    context.localizedFallbackTitle = ""
    return context
  }

  private func wrap(_ dek: Data) -> Any {
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(
      kCFAllocatorDefault,
      kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      .biometryCurrentSet,
      &error
    ) else {
      return FlutterError(code: "failed", message: "could not create the biometric key", details: nil)
    }
    let alias = "\(Self.aliasPrefix).\(Int64(Date().timeIntervalSince1970 * 1000))"
    var add = Self.baseQuery()
    add[kSecAttrAccount as String] = alias
    add[kSecAttrAccessControl as String] = access
    add[kSecValueData as String] = dek
    let added = SecItemAdd(add as CFDictionary, nil)
    if added == errSecInteractionNotAllowed {
      return FlutterError(code: "unavailable", message: "the phone has no passcode", details: nil)
    }
    guard added == errSecSuccess else {
      return FlutterError(code: "failed", message: "could not save the biometric key", details: nil)
    }
    // Read it back, so turning on shows the Face ID prompt as Android's does,
    // and nothing is switched on that can't be read.
    let readBack = self.read(alias, reason: "Turn on biometric unlock")
    guard let stored = readBack as? Data, stored == dek else {
      deleteItem(alias)
      if readBack is FlutterError {
        return readBack
      }
      return FlutterError(code: "failed", message: "the biometric key did not match", details: nil)
    }
    deleteItems(except: alias)
    return [
      "alias": alias,
      "iv": FlutterStandardTypedData(bytes: Data()),
      "ciphertext": FlutterStandardTypedData(bytes: Data()),
    ] as [String: Any]
  }

  private func unwrap(_ alias: String) -> Any {
    let outcome = self.read(alias, reason: "Unlock Symudol")
    if let dek = outcome as? Data {
      return FlutterStandardTypedData(bytes: dek)
    }
    return outcome
  }

  /// The item's data, or the `FlutterError` Dart acts on. Shows the system
  /// prompt.
  private func read(_ alias: String, reason: String) -> Any {
    var query = Self.baseQuery()
    query[kSecAttrAccount as String] = alias
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecUseAuthenticationContext as String] = Self.context(reason: reason)
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data else {
        return FlutterError(code: "failed", message: "the biometric key is unreadable", details: nil)
      }
      return data
    case errSecUserCanceled:
      return FlutterError(code: "cancelled", message: "cancelled", details: nil)
    case errSecItemNotFound:
      // Also what a new face or finger leaves: the item can't be read again.
      return FlutterError(code: "keyInvalidated", message: "the biometric key is gone", details: nil)
    case errSecAuthFailed:
      if Self.isLockedOut() {
        return FlutterError(code: "lockedOut", message: "too many attempts", details: nil)
      }
      return FlutterError(code: "failed", message: "the biometric check failed", details: nil)
    case errSecInteractionNotAllowed:
      return FlutterError(code: "unavailable", message: "the prompt can't be shown now", details: nil)
    default:
      return FlutterError(code: "failed", message: "Keychain error \(status)", details: nil)
    }
  }

  private static func isLockedOut() -> Bool {
    var error: NSError?
    _ = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    return error.flatMap({ LAError.Code(rawValue: $0.code) }) == .biometryLockout
  }

  @discardableResult
  private func deleteItem(_ alias: String) -> OSStatus {
    var query = Self.baseQuery()
    query[kSecAttrAccount as String] = alias
    return SecItemDelete(query as CFDictionary)
  }

  /// Deletes every biometric item but `keep`. Listing names needs no
  /// biometric, and nothing here prompts.
  private func deleteItems(except keep: String) {
    let context = LAContext()
    context.interactionNotAllowed = true
    var query = Self.baseQuery()
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitAll
    query[kSecUseAuthenticationContext as String] = context
    var items: CFTypeRef?
    let listed = SecItemCopyMatching(query as CFDictionary, &items)
    guard listed == errSecSuccess, let found = items as? [[String: Any]] else {
      // The wrap no longer names an old item, so one left behind is only
      // logged, as on Android. The status only, never the data.
      if listed != errSecItemNotFound {
        NSLog("BiometricKeychainVault: could not list old items: \(listed)")
      }
      return
    }
    for attributes in found {
      if let alias = attributes[kSecAttrAccount as String] as? String, alias != keep {
        let deleted = deleteItem(alias)
        if deleted != errSecSuccess && deleted != errSecItemNotFound {
          NSLog("BiometricKeychainVault: could not delete an old item: \(deleted)")
        }
      }
    }
  }
}

/// Covers Symudol with an opaque view when it leaves the foreground, so the
/// app switcher's snapshot shows no keys, pairing links or requests (#58).
/// Android does this with `FLAG_SECURE`.
///
/// The cover is native, added as the scene resigns active, so it is in place
/// before iOS takes the snapshot without waiting for a Flutter frame. iOS has
/// no way for an app to block screenshots or screen recording, so this
/// covers the app switcher only (threat model T13).
final class PrivacyCover: NSObject, FlutterSceneLifeCycleDelegate {
  private var cover: UIView?

  @objc(sceneWillResignActive:)
  func sceneWillResignActive(_ scene: UIScene) {
    show(in: scene)
  }

  @objc(sceneDidEnterBackground:)
  func sceneDidEnterBackground(_ scene: UIScene) {
    show(in: scene)
  }

  @objc(sceneDidBecomeActive:)
  func sceneDidBecomeActive(_ scene: UIScene) {
    cover?.removeFromSuperview()
    cover = nil
  }

  private func show(in scene: UIScene) {
    guard cover == nil,
      let windowScene = scene as? UIWindowScene,
      let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first
    else {
      return
    }
    let view = UIView(frame: window.bounds)
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    // The app's surface background, 0x0F1115.
    view.backgroundColor = UIColor(red: 15 / 255, green: 17 / 255, blue: 21 / 255, alpha: 1)
    if let icon = Self.appIcon() {
      let image = UIImageView(image: icon)
      image.frame = CGRect(x: 0, y: 0, width: 96, height: 96)
      image.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      image.autoresizingMask = [
        .flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin,
      ]
      image.layer.cornerRadius = 22
      image.clipsToBounds = true
      view.addSubview(image)
    }
    window.addSubview(view)
    cover = view
  }

  /// The home-screen icon, as built into the app.
  private static func appIcon() -> UIImage? {
    guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
      let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
      let files = primary["CFBundleIconFiles"] as? [String],
      let name = files.last
    else {
      return nil
    }
    return UIImage(named: name)
  }
}

/// Sensitive copies on iOS (#58). It answers `io.diogel.symudol/clipboard`
/// as Android's `MainActivity` does (#94).
///
/// The text is copied local-only, so Universal Clipboard never sends it to
/// the user's other devices. With `clearAfterMs`, it is copied with an
/// expiry date and iOS removes it then. Symudol never reads the clipboard
/// back to check, so iOS shows no paste prompt.
enum SensitiveClipboard {
  static func attach(to registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "io.diogel.symudol/clipboard",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "copySensitiveText" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      guard let text = args?["text"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "text required", details: nil))
        return
      }
      var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
      if let clearAfterMs = args?["clearAfterMs"] as? Int {
        options[.expirationDate] = Date().addingTimeInterval(Double(clearAfterMs) / 1000)
      }
      UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
      result(nil)
    }
  }
}
