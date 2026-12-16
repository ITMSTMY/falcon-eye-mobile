import AVFoundation
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var channel: FlutterMethodChannel?
  private var pendingRegistration: FlutterResult?
  private var player: AVAudioPlayer?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    UNUserNotificationCenter.current().delegate = self
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "com.falconeye/native", binaryMessenger: controller.binaryMessenger)
      self.channel = channel
      channel.setMethodCallHandler { [weak self, weak controller] call, result in
        guard let self, let controller else {
          result(FlutterError(code: "unavailable", message: nil, details: nil))
          return
        }
        switch call.method {
        case "configurePush":
          self.configurePush(call.arguments as? Bool == true, result: result)
        case "playSound":
          self.playSound(result)
        case "shareReport", "printReport":
          self.presentReport(call, from: controller, result: result)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    return launched
  }

  private func configurePush(_ enabled: Bool, result: @escaping FlutterResult) {
    let defaults = UserDefaults.standard
    guard enabled else {
      defaults.set(false, forKey: "falconEyePushEnabled")
      UIApplication.shared.unregisterForRemoteNotifications()
      UNUserNotificationCenter.current().removeAllDeliveredNotifications()
      completeRegistration("disabled")
      result("disabled")
      return
    }
    guard pendingRegistration == nil else {
      result("busy")
      return
    }
    pendingRegistration = result
    let timeout = DispatchWorkItem { [weak self] in self?.completeRegistration("error") }
    registrationTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
      DispatchQueue.main.async {
        guard let self, self.registrationTimeout === timeout else { return }
        guard granted, error == nil else {
          defaults.set(false, forKey: "falconEyePushEnabled")
          self.completeRegistration(error == nil ? "denied" : "error")
          return
        }
        UIApplication.shared.registerForRemoteNotifications()
      }
    }
  }

  private var registrationTimeout: DispatchWorkItem?

  private func completeRegistration(_ status: String) {
    registrationTimeout?.cancel()
    registrationTimeout = nil
    let result = pendingRegistration
    pendingRegistration = nil
    result?(status)
  }

  override func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
    // The production Web Push API does not accept APNs tokens.
    if pendingRegistration != nil {
      UserDefaults.standard.set(true, forKey: "falconEyePushEnabled")
      completeRegistration("registered")
    }
  }

  override func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
    completeRegistration("error")
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    guard notification.request.trigger is UNPushNotificationTrigger,
          UserDefaults.standard.bool(forKey: "falconEyePushEnabled") else {
      completionHandler([])
      return
    }
    channel?.invokeMethod("refreshAlerts", arguments: nil)
    let audible = UserDefaults.standard.bool(forKey: "flutter.sound")
    if #available(iOS 14.0, *) {
      completionHandler(audible ? [.banner, .list, .sound] : [.banner, .list])
    } else {
      completionHandler(audible ? [.alert, .sound] : [.alert])
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    channel?.invokeMethod("refreshAlerts", arguments: nil)
    completionHandler()
  }

  private func playSound(_ result: FlutterResult) {
    guard let url = Bundle.main.url(forResource: "FalconAlert", withExtension: "wav") else {
      result(FlutterError(code: "missing_sound", message: nil, details: nil))
      return
    }
    do {
      try AVAudioSession.sharedInstance().setCategory(.ambient)
      player = try AVAudioPlayer(contentsOf: url)
      guard player?.play() == true else {
        result(FlutterError(code: "audio_failed", message: nil, details: nil))
        return
      }
      result(nil)
    } catch {
      result(FlutterError(code: "audio_failed", message: nil, details: nil))
    }
  }

  private func presentReport(
    _ call: FlutterMethodCall, from controller: UIViewController, result: FlutterResult
  ) {
    guard let args = call.arguments as? [String: String], let contents = args["contents"] else {
      result(FlutterError(code: "invalid_report", message: nil, details: nil))
      return
    }
    if call.method == "printReport" {
      let printer = UIPrintInteractionController.shared
      let info = UIPrintInfo(dictionary: nil)
      info.jobName = "Falcon Eye"
      info.orientation = .landscape
      printer.printInfo = info
      printer.printFormatter = UIMarkupTextPrintFormatter(markupText: contents)
      printer.present(animated: true) { _, _, error in
        result(error == nil ? nil : FlutterError(code: "print_failed", message: nil, details: nil))
      }
      return
    }
    guard let name = args["name"], name == URL(fileURLWithPath: name).lastPathComponent else {
      result(FlutterError(code: "invalid_filename", message: nil, details: nil))
      return
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = directory.appendingPathComponent(name)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try contents.write(to: file, atomically: true, encoding: .utf8)
    } catch {
      try? FileManager.default.removeItem(at: directory)
      result(FlutterError(code: "write_failed", message: nil, details: nil))
      return
    }
    let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
    share.completionWithItemsHandler = { _, _, _, error in
      try? FileManager.default.removeItem(at: directory)
      result(error == nil ? nil : FlutterError(code: "share_failed", message: nil, details: nil))
    }
    controller.present(share, animated: true)
  }
}
