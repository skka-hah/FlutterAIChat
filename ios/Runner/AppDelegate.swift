import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var taskNotifications: TaskNotifications?
  private var applicationVision: ApplicationVision?
  private var mobileInput: MobileInput?
  private var speechBridge: AppleSpeechBridge?

  override func application(_ app: UIApplication, open url: URL,
      options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
    if receiveFile(url) { return true }
    return super.application(app, open: url, options: options)
  }

  /// Install channels after the scene has created its Flutter view controller.
  func configureFlutter(_ controller: FlutterViewController) {
    GeneratedPluginRegistrant.register(with: controller)
    if let registrar = controller.registrar(forPlugin: "ChatNavigationButtons") {
      ChatNavigationButtons.register(with: registrar)
    }
    taskNotifications = TaskNotifications(controller)
    mobileInput = MobileInput(controller)
    applicationVision = ApplicationVision(controller)
    speechBridge = AppleSpeechBridge(controller)
  }

  /// Accept system document handoffs through either application or scene callbacks.
  func receiveFile(_ url: URL) -> Bool {
    mobileInput?.receive(url) == true
  }
}

/// Own the Flutter window and forward scene lifecycle events to Flutter.
@objc class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    guard let app = UIApplication.shared.delegate as? AppDelegate,
          let controller = window?.rootViewController as? FlutterViewController else { return }
    app.configureFlutter(controller)
    for context in connectionOptions.urlContexts {
      _ = app.receiveFile(context.url)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let app = UIApplication.shared.delegate as? AppDelegate
    let remaining = URLContexts.filter { app?.receiveFile($0.url) != true }
    if !remaining.isEmpty {
      super.scene(scene, openURLContexts: Set(remaining))
    }
  }
}

/// Local alerts never include a conversation title, user text or model output.
private final class TaskNotifications: NSObject, UNUserNotificationCenterDelegate {
  private let channel: FlutterMethodChannel
  private let center = UNUserNotificationCenter.current()
  private let prefix = "chat-task-"
  private var pending: Int?

  init(_ controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: "ai_chat/task_notifications", binaryMessenger: controller.binaryMessenger)
    super.init()
    center.delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "authorize":
        self.center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
          DispatchQueue.main.async { result(granted) }
        }
      case "takeOpen":
        result(self.pending)
        self.pending = nil
      case "show":
        guard UIApplication.shared.applicationState == .background,
              let args = call.arguments as? [String: Any],
              let id = args["groupId"] as? Int, id > 0,
              let kind = args["kind"] as? String else { result(nil); return }
        let content = UNMutableNotificationContent()
        content.title = "任务提醒"
        switch kind {
        case "confirmation": content.body = "有一项操作等待确认"
        case "question": content.body = "有一项任务需要你补充信息"
        case "completed": content.body = "有一项任务已完成"
        default: result(nil); return
        }
        content.sound = .default
        content.userInfo = ["groupId": id]
        let request = UNNotificationRequest(
          identifier: self.prefix + String(id), content: content, trigger: nil)
        self.center.add(request) { error in
          DispatchQueue.main.async {
            if error != nil {
              result(FlutterError(code: "alert_failed", message: nil, details: nil))
            } else {
              result(nil)
            }
          }
        }
      case "clear":
        self.pending = nil
        self.center.getDeliveredNotifications { alerts in
          let ids = alerts.map { $0.request.identifier }.filter { $0.hasPrefix(self.prefix) }
          self.center.removeDeliveredNotifications(withIdentifiers: ids)
          DispatchQueue.main.async { result(nil) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let request = response.notification.request
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          request.identifier.hasPrefix(prefix),
          let id = request.content.userInfo["groupId"] as? Int else {
      completionHandler()
      return
    }
    DispatchQueue.main.async {
      self.pending = id
      self.channel.invokeMethod("open", arguments: nil)
      completionHandler()
    }
  }
}
