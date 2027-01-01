import CoreLocation
import EventKit
import Flutter
import ImageIO
import Photos
import UIKit
import UserNotifications
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var taskNotifications: TaskNotifications?
  private var applicationVision: ApplicationVision?
  private var applicationSnapshot: ApplicationSnapshot?
  private var mobileInput: MobileInput?
  private var speechBridge: AppleSpeechBridge?
  private var hostToolsBridge: HostToolsBridge?
  private var documentHostBridge: DocumentHostBridge?
  private var mediaHostBridge: MediaHostBridge?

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
    applicationSnapshot = ApplicationSnapshot(controller)
    speechBridge = AppleSpeechBridge(controller)
    hostToolsBridge = HostToolsBridge(controller)
    documentHostBridge = DocumentHostBridge(controller)
    mediaHostBridge = MediaHostBridge(controller)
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

/// Unified host tools bridge for calendar, reminders, gallery saves, and on-demand location.
private final class HostToolsBridge {
  private let channel: FlutterMethodChannel
  private let store = EKEventStore()
  private let queue = DispatchQueue(label: "ai_chat.host_tools", qos: .userInitiated)
  private let locationBridge = LocationBridge()

  init(_ controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: "ai_chat/host_tools", binaryMessenger: controller.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(["status": "failed", "message": "detached"])
        return
      }
      switch call.method {
      case "listCalendarEvents":
        self.handleListCalendarEvents(call.arguments as? [String: Any], result: result)
      case "launchHostIntent":
        self.handleLaunchHostIntent(call.arguments as? [String: Any], result: result)
      case "getLocationPermissionState":
        self.locationBridge.handleGetPermissionState(result: result)
      case "getCurrentLocation":
        self.locationBridge.handleGetCurrentLocation(
          call.arguments as? [String: Any], result: result)
      case "cancelLocationRequest":
        self.locationBridge.handleCancelLocationRequest(
          call.arguments as? [String: Any], result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handleLaunchHostIntent(
    _ payload: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    let action = payload?["action"] as? String
    let arguments = payload?["arguments"] as? [String: Any] ?? [:]
    switch action {
    case "create_calendar_event":
      handleCreateCalendarEvent(arguments, result: result)
    case "create_reminder":
      handleCreateReminder(arguments, result: result)
    case "save_image_to_gallery":
      handleSaveImageToGallery(arguments, result: result)
    default:
      result([
        "status": "unavailable",
        "message": "unsupported_action",
      ])
    }
  }

  private func handleCreateReminder(
    _ arguments: [String: Any],
    result: @escaping FlutterResult
  ) {
    let rawTitle = (arguments["title"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !rawTitle.isEmpty else {
      result(["status": "failed", "message": "missing_title"])
      return
    }
    guard let dueDate = Self.parseReminderDueDate(arguments) else {
      result(["status": "failed", "message": "invalid_due_at"])
      return
    }
    let rawNote = ((arguments["note"] as? String) ?? (arguments["notes"] as? String))?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let notes = (rawNote?.isEmpty == false) ? rawNote : nil

    let executeSave = { [weak self] in
      guard let self = self else {
        DispatchQueue.main.async { result(["status": "failed", "message": "detached"]) }
        return
      }
      self.queue.async {
        let payload = self.saveReminder(
          title: rawTitle,
          dueDate: dueDate,
          notes: notes
        )
        DispatchQueue.main.async { result(payload) }
      }
    }

    let deniedPayload: [String: Any] = [
      "status": "failed",
      "message": "reminder_permission_denied",
    ]

    let status = EKEventStore.authorizationStatus(for: .reminder)
    if #available(iOS 17.0, *) {
      switch status {
      case .fullAccess, .writeOnly:
        executeSave()
      case .notDetermined:
        store.requestFullAccessToReminders { [weak self] granted, _ in
          guard granted else {
            DispatchQueue.main.async { result(deniedPayload) }
            return
          }
          self?.store.reset()
          executeSave()
        }
      default:
        result(deniedPayload)
      }
    } else {
      switch status {
      case .authorized:
        executeSave()
      case .notDetermined:
        store.requestAccess(to: .reminder) { [weak self] granted, _ in
          guard granted else {
            DispatchQueue.main.async { result(deniedPayload) }
            return
          }
          self?.store.reset()
          executeSave()
        }
      default:
        result(deniedPayload)
      }
    }
  }

  private func saveReminder(
    title: String,
    dueDate: Date?,
    notes: String?
  ) -> [String: Any] {
    guard let targetCalendar =
      store.defaultCalendarForNewReminders()
      ?? store.calendars(for: .reminder).first(where: { $0.allowsContentModifications })
    else {
      return ["status": "failed", "message": "no_writable_reminder_list"]
    }
    let reminder = EKReminder(eventStore: store)
    reminder.calendar = targetCalendar
    reminder.title = title
    if let notes = notes {
      reminder.notes = notes
    }
    if let dueDate = dueDate {
      reminder.dueDateComponents = Calendar.current.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: dueDate
      )
      reminder.addAlarm(EKAlarm(absoluteDate: dueDate))
    }
    do {
      try store.save(reminder, commit: true)
      return [
        "status": "launched",
        "message": "eventkit_reminder_saved",
      ]
    } catch {
      return [
        "status": "failed",
        "message": "eventkit_reminder_save_failed",
      ]
    }
  }

  private static func parseReminderDueDate(_ arguments: [String: Any]) -> Date? {
    if let dueMillis = (arguments["dueTimeMillis"] as? NSNumber)?.int64Value {
      return Date(timeIntervalSince1970: Double(dueMillis) / 1000.0)
    }
    guard let rawDueAt = (arguments["dueAt"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !rawDueAt.isEmpty else {
      return nil
    }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let parsed = fractional.date(from: rawDueAt) {
      return parsed
    }
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    if let parsed = standard.date(from: rawDueAt) {
      return parsed
    }
    let localFormatter = DateFormatter()
    localFormatter.locale = Locale(identifier: "en_US_POSIX")
    localFormatter.timeZone = TimeZone.current
    for pattern in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
      localFormatter.dateFormat = pattern
      if let parsed = localFormatter.date(from: rawDueAt) {
        return parsed
      }
    }
    return nil
  }

  private func handleSaveImageToGallery(
    _ arguments: [String: Any],
    result: @escaping FlutterResult
  ) {
    let rawSourcePath = arguments["sourcePath"] as? String
    let imageBytes = arguments["imageBytes"] as? FlutterStandardTypedData
    let fileName = (arguments["fileName"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let mimeType = (arguments["mimeType"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased() ?? ""

    let hasPath = rawSourcePath != nil
    let hasBytes = imageBytes != nil
    let trimmedPath = rawSourcePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if hasPath == hasBytes ||
        (hasPath && trimmedPath.isEmpty) ||
        (hasBytes && imageBytes?.data.isEmpty == true) ||
        fileName.isEmpty ||
        !mimeType.hasPrefix("image/") {
      result(FlutterError(code: "invalid_image", message: nil, details: nil))
      return
    }

    let executeSave = { [weak self] in
      guard let self = self else {
        DispatchQueue.main.async { result(["status": "failed", "message": "detached"]) }
        return
      }
      self.queue.async {
        let data: Data?
        if let bytes = imageBytes {
          data = bytes.data
        } else {
          data = try? Data(contentsOf: URL(fileURLWithPath: trimmedPath))
        }
        guard let imageData = data,
              !imageData.isEmpty,
              let imageSource = CGImageSourceCreateWithData(imageData as CFData, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
          DispatchQueue.main.async {
            result(["status": "failed", "message": "gallery_save_failed"])
          }
          return
        }
        PHPhotoLibrary.shared().performChanges({
          let request = PHAssetCreationRequest.forAsset()
          let options = PHAssetResourceCreationOptions()
          options.originalFilename = fileName
          request.addResource(with: .photo, data: imageData, options: options)
        }) { success, _ in
          DispatchQueue.main.async {
            if success {
              result(["status": "launched", "message": "image_saved"])
            } else {
              result(["status": "failed", "message": "gallery_save_failed"])
            }
          }
        }
      }
    }

    let deniedPayload: [String: Any] = [
      "status": "failed",
      "message": "photo_add_permission_denied",
    ]

    let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    switch status {
    case .authorized, .limited:
      executeSave()
    case .notDetermined:
      PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
        if newStatus == .authorized || newStatus == .limited {
          executeSave()
        } else {
          DispatchQueue.main.async { result(deniedPayload) }
        }
      }
    default:
      result(deniedPayload)
    }
  }

  private func handleCreateCalendarEvent(
    _ arguments: [String: Any],
    result: @escaping FlutterResult
  ) {
    let rawTitle = (arguments["title"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !rawTitle.isEmpty else {
      result(["status": "failed", "message": "missing_title"])
      return
    }
    guard let beginMillis = (arguments["beginTimeMillis"] as? NSNumber)?.int64Value,
          let endMillis = (arguments["endTimeMillis"] as? NSNumber)?.int64Value,
          endMillis >= beginMillis else {
      result(["status": "failed", "message": "invalid_time_range"])
      return
    }
    let rawLocation = (arguments["location"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let location = (rawLocation?.isEmpty == false) ? rawLocation : nil
    let rawNotes = (arguments["notes"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let notes = (rawNotes?.isEmpty == false) ? rawNotes : nil

    let executeSave = { [weak self] in
      guard let self = self else {
        DispatchQueue.main.async { result(["status": "failed", "message": "detached"]) }
        return
      }
      self.queue.async {
        let payload = self.saveEvent(
          title: rawTitle,
          beginMillis: beginMillis,
          endMillis: endMillis,
          location: location,
          notes: notes
        )
        DispatchQueue.main.async { result(payload) }
      }
    }

    let deniedPayload: [String: Any] = [
      "status": "failed",
      "message": "calendar_permission_denied",
    ]

    let status = EKEventStore.authorizationStatus(for: .event)
    if #available(iOS 17.0, *) {
      switch status {
      case .fullAccess, .writeOnly:
        executeSave()
      case .notDetermined:
        store.requestFullAccessToEvents { [weak self] granted, _ in
          guard granted else {
            DispatchQueue.main.async { result(deniedPayload) }
            return
          }
          self?.store.reset()
          executeSave()
        }
      default:
        result(deniedPayload)
      }
    } else {
      switch status {
      case .authorized:
        executeSave()
      case .notDetermined:
        store.requestAccess(to: .event) { [weak self] granted, _ in
          guard granted else {
            DispatchQueue.main.async { result(deniedPayload) }
            return
          }
          self?.store.reset()
          executeSave()
        }
      default:
        result(deniedPayload)
      }
    }
  }

  private func saveEvent(
    title: String,
    beginMillis: Int64,
    endMillis: Int64,
    location: String?,
    notes: String?
  ) -> [String: Any] {
    guard let targetCalendar =
      store.defaultCalendarForNewEvents
      ?? store.calendars(for: .event).first(where: { $0.allowsContentModifications })
    else {
      return ["status": "failed", "message": "no_writable_calendar"]
    }
    let event = EKEvent(eventStore: store)
    event.calendar = targetCalendar
    event.title = title
    event.startDate = Date(timeIntervalSince1970: Double(beginMillis) / 1000.0)
    event.endDate = Date(timeIntervalSince1970: Double(endMillis) / 1000.0)
    if let location = location {
      event.location = location
    }
    if let notes = notes {
      event.notes = notes
    }
    do {
      try store.save(event, span: .thisEvent, commit: true)
      return [
        "status": "launched",
        "message": "eventkit_saved",
      ]
    } catch {
      return [
        "status": "failed",
        "message": "eventkit_save_failed",
      ]
    }
  }

  private func handleListCalendarEvents(
    _ arguments: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    guard let beginMillis = (arguments?["beginTimeMillis"] as? NSNumber)?.int64Value,
          let endMillis = (arguments?["endTimeMillis"] as? NSNumber)?.int64Value,
          endMillis > beginMillis else {
      result(["status": "failed", "message": "invalid_time_range"])
      return
    }
    let rawLimit = (arguments?["limit"] as? NSNumber)?.intValue ?? 20
    let limit = max(1, min(50, rawLimit))
    let rawQuery = (arguments?["query"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let query = (rawQuery?.isEmpty == false) ? rawQuery : nil

    let executeRead = { [weak self] in
      guard let self = self else {
        DispatchQueue.main.async { result(["status": "failed", "message": "detached"]) }
        return
      }
      self.queue.async {
        let payload = self.fetchEvents(
          beginMillis: beginMillis,
          endMillis: endMillis,
          limit: limit,
          query: query
        )
        DispatchQueue.main.async { result(payload) }
      }
    }

    let deniedPayload: [String: Any] = [
      "status": "permission_denied",
      "message": "read_calendar_permission_denied",
    ]

    let allowPermissionPrompt = (arguments?["allowPermissionPrompt"] as? Bool) ?? true
    let status = EKEventStore.authorizationStatus(for: .event)
    if #available(iOS 17.0, *) {
      switch status {
      case .fullAccess:
        executeRead()
      case .notDetermined:
        guard allowPermissionPrompt else {
          result(deniedPayload)
          return
        }
        store.requestFullAccessToEvents { [weak self] granted, _ in
          guard granted else {
            DispatchQueue.main.async { result(deniedPayload) }
            return
          }
          self?.store.reset()
          executeRead()
        }
      default:
        result(deniedPayload)
      }
    } else {
      switch status {
      case .authorized:
        executeRead()
      case .notDetermined:
        guard allowPermissionPrompt else {
          result(deniedPayload)
          return
        }
        store.requestAccess(to: .event) { [weak self] granted, _ in
          guard granted else {
            DispatchQueue.main.async { result(deniedPayload) }
            return
          }
          self?.store.reset()
          executeRead()
        }
      default:
        result(deniedPayload)
      }
    }
  }

  private func fetchEvents(
    beginMillis: Int64,
    endMillis: Int64,
    limit: Int,
    query: String?
  ) -> [String: Any] {
    let startDate = Date(timeIntervalSince1970: Double(beginMillis) / 1000.0)
    let endDate = Date(timeIntervalSince1970: Double(endMillis) / 1000.0)
    let predicate = store.predicateForEvents(
      withStart: startDate,
      end: endDate,
      calendars: nil
    )
    let matched = store.events(matching: predicate).sorted { lhs, rhs in
      let leftStart = lhs.startDate ?? .distantPast
      let rightStart = rhs.startDate ?? .distantPast
      if leftStart != rightStart { return leftStart < rightStart }
      return (lhs.endDate ?? leftStart) < (rhs.endDate ?? rightStart)
    }

    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone.current
    formatter.formatOptions = [.withInternetDateTime]

    var items: [[String: Any]] = []
    var truncated = false

    for event in matched {
      if event.status == .canceled { continue }
      let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
      let normalizedLocation = (location?.isEmpty == false) ? location : nil
      if let query = query {
        let titleMatches = title.localizedCaseInsensitiveContains(query)
        let locationMatches = normalizedLocation?.localizedCaseInsensitiveContains(query) == true
        if !titleMatches && !locationMatches { continue }
      }

      if items.count >= limit {
        truncated = true
        break
      }

      let start = event.startDate ?? startDate
      let end = event.endDate ?? start
      let calendarName = event.calendar?.title.trimmingCharacters(in: .whitespacesAndNewlines)
      var item: [String: Any] = [
        "id": event.eventIdentifier ?? "\(Int64(start.timeIntervalSince1970 * 1000))",
        "title": title,
        "startAt": formatter.string(from: start),
        "endAt": formatter.string(from: end),
        "allDay": event.isAllDay,
      ]
      if let normalizedLocation = normalizedLocation {
        item["location"] = normalizedLocation
      }
      if let calendarName = calendarName, !calendarName.isEmpty {
        item["calendarName"] = calendarName
      }
      items.append(item)
    }

    return [
      "status": "ok",
      "events": items,
      "truncated": truncated,
    ]
  }
}

/// On-demand single-shot CoreLocation bridge mounted under `ai_chat/host_tools`.
private final class LocationBridge: NSObject, CLLocationManagerDelegate {
  private final class ActiveRequest {
    let requestId: String
    let requestedPrecision: String
    let includeAdminArea: Bool
    var awaitingAuthorization: Bool
    var locationReceived = false
    var timeoutWorkItem: DispatchWorkItem?
    var geocoder: CLGeocoder?
    var geocoderTimeoutWorkItem: DispatchWorkItem?
    private var result: FlutterResult?

    init(
      requestId: String,
      requestedPrecision: String,
      includeAdminArea: Bool,
      awaitingAuthorization: Bool,
      result: @escaping FlutterResult
    ) {
      self.requestId = requestId
      self.requestedPrecision = requestedPrecision
      self.includeAdminArea = includeAdminArea
      self.awaitingAuthorization = awaitingAuthorization
      self.result = result
    }

    func complete(_ payload: [String: Any]) {
      guard let callback = result else { return }
      result = nil
      if Thread.isMainThread {
        callback(payload)
      } else {
        DispatchQueue.main.async { callback(payload) }
      }
    }
  }

  private lazy var manager: CLLocationManager = {
    let locationManager = CLLocationManager()
    locationManager.delegate = self
    return locationManager
  }()

  private var activeRequest: ActiveRequest?

  func handleGetPermissionState(result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let enabled = CLLocationManager.locationServicesEnabled()
      DispatchQueue.main.async {
        guard let self = self else {
          result(["status": "unsupported"])
          return
        }
        guard enabled else {
          result(["status": "service_disabled"])
          return
        }
        switch self.manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
          let precise = self.manager.accuracyAuthorization == .fullAccuracy
          result(["status": precise ? "granted_precise" : "granted_coarse"])
        case .denied, .restricted:
          result(["status": "permanently_denied"])
        case .notDetermined:
          result(["status": "denied"])
        @unknown default:
          result(["status": "denied"])
        }
      }
    }
  }

  func handleGetCurrentLocation(
    _ arguments: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    let rawRequestId = (arguments?["requestId"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let requestId = (rawRequestId?.isEmpty == false) ? rawRequestId! : UUID().uuidString
    let rawPrecision = (arguments?["precision"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    let precision = (rawPrecision == "precise") ? "precise" : "coarse"
    let allowPermissionPrompt = (arguments?["allowPermissionPrompt"] as? Bool) ?? true
    let rawTimeout = (arguments?["timeoutMillis"] as? NSNumber)?.intValue
      ?? (arguments?["timeoutMs"] as? NSNumber)?.intValue
      ?? 10000
    let timeoutMs = max(3000, min(15000, rawTimeout))
    let includeAdminArea = (arguments?["includeAdminArea"] as? Bool) ?? false

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let enabled = CLLocationManager.locationServicesEnabled()
      DispatchQueue.main.async {
        guard let self = self else {
          result(["status": "failed", "message": "detached", "requestId": requestId])
          return
        }
        guard enabled else {
          result([
            "status": "service_disabled",
            "message": "location_services_disabled",
            "requestId": requestId,
          ])
          return
        }
        guard self.activeRequest == nil else {
          result([
            "status": "busy",
            "message": "location_request_in_progress",
            "requestId": requestId,
          ])
          return
        }

        let authStatus = self.manager.authorizationStatus
        switch authStatus {
        case .authorizedWhenInUse, .authorizedAlways:
          let request = ActiveRequest(
            requestId: requestId,
            requestedPrecision: precision,
            includeAdminArea: includeAdminArea,
            awaitingAuthorization: false,
            result: result
          )
          self.begin(request, timeoutMs: timeoutMs)
          self.startSingleShotLocation(for: request)
        case .notDetermined:
          guard allowPermissionPrompt else {
            result([
              "status": "permission_denied",
              "message": "location_permission_denied",
              "requestId": requestId,
            ])
            return
          }
          let request = ActiveRequest(
            requestId: requestId,
            requestedPrecision: precision,
            includeAdminArea: includeAdminArea,
            awaitingAuthorization: true,
            result: result
          )
          self.begin(request, timeoutMs: timeoutMs)
          self.manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
          result([
            "status": "permission_permanently_denied",
            "message": "location_permission_denied",
            "requestId": requestId,
          ])
        @unknown default:
          result([
            "status": "permission_denied",
            "message": "location_permission_denied",
            "requestId": requestId,
          ])
        }
      }
    }
  }

  func handleCancelLocationRequest(
    _ arguments: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    let targetId = (arguments?["requestId"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let performCancel = { [weak self] in
      guard let self = self, let active = self.activeRequest else {
        result(["cancelled": false])
        return
      }
      if let targetId = targetId, !targetId.isEmpty, active.requestId != targetId {
        result(["cancelled": false])
        return
      }
      self.finish(active, payload: [
        "status": "cancelled",
        "message": "location_cancelled",
        "requestId": active.requestId,
      ])
      result(["cancelled": true])
    }
    if Thread.isMainThread {
      performCancel()
    } else {
      DispatchQueue.main.async(execute: performCancel)
    }
  }

  private func begin(_ request: ActiveRequest, timeoutMs: Int) {
    activeRequest = request
    let timeoutItem = DispatchWorkItem { [weak self, weak request] in
      guard let self = self, let request = request, self.activeRequest === request else { return }
      self.finish(request, payload: [
        "status": "timeout",
        "message": "location_timeout",
        "requestId": request.requestId,
      ])
    }
    request.timeoutWorkItem = timeoutItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + .milliseconds(timeoutMs),
      execute: timeoutItem
    )
  }

  private func startSingleShotLocation(for request: ActiveRequest) {
    let fullAccuracy = manager.accuracyAuthorization == .fullAccuracy
    let effectivePrecision =
      (request.requestedPrecision == "precise" && fullAccuracy) ? "precise" : "coarse"
    manager.desiredAccuracy = (effectivePrecision == "precise")
      ? kCLLocationAccuracyNearestTenMeters
      : kCLLocationAccuracyKilometer
    manager.requestLocation()
  }

  private func finish(_ request: ActiveRequest, payload: [String: Any]) {
    request.timeoutWorkItem?.cancel()
    request.timeoutWorkItem = nil
    request.geocoderTimeoutWorkItem?.cancel()
    request.geocoderTimeoutWorkItem = nil
    request.geocoder?.cancelGeocode()
    request.geocoder = nil
    manager.stopUpdatingLocation()
    if activeRequest === request {
      activeRequest = nil
    }
    request.complete(payload)
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self,
            let request = self.activeRequest,
            request.awaitingAuthorization else { return }
      let status = manager.authorizationStatus
      if status == .notDetermined { return }
      request.awaitingAuthorization = false
      switch status {
      case .authorizedWhenInUse, .authorizedAlways:
        self.startSingleShotLocation(for: request)
      default:
        self.finish(request, payload: [
          "status": "permission_denied",
          "message": "location_permission_denied",
          "requestId": request.requestId,
        ])
      }
    }
  }

  func locationManager(
    _ manager: CLLocationManager,
    didUpdateLocations locations: [CLLocation]
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self,
            let request = self.activeRequest,
            !request.awaitingAuthorization,
            !request.locationReceived,
            let location = locations.last else { return }

      request.locationReceived = true
      request.timeoutWorkItem?.cancel()
      request.timeoutWorkItem = nil
      manager.stopUpdatingLocation()

      let fullAccuracy = manager.accuracyAuthorization == .fullAccuracy
      let effectivePrecision =
        (request.requestedPrecision == "precise" && fullAccuracy) ? "precise" : "coarse"

      var latitude = location.coordinate.latitude
      var longitude = location.coordinate.longitude
      var accuracyMeters = location.horizontalAccuracy >= 0
        ? location.horizontalAccuracy
        : 1000.0

      if effectivePrecision == "coarse" {
        latitude = (latitude * 100.0).rounded(.towardZero) / 100.0
        longitude = (longitude * 100.0).rounded(.towardZero) / 100.0
        accuracyMeters = max(accuracyMeters, 1000.0)
      }

      let timestampMs = Int64(location.timestamp.timeIntervalSince1970 * 1000.0)
      let isoFormatter = ISO8601DateFormatter()
      isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      isoFormatter.timeZone = TimeZone(secondsFromGMT: 0)
      let capturedAt = isoFormatter.string(from: location.timestamp)
      let stale = abs(Date().timeIntervalSince(location.timestamp)) > 300.0

      var payload: [String: Any] = [
        "status": "ok",
        "requestId": request.requestId,
        "latitude": latitude,
        "longitude": longitude,
        "coordSystem": "wgs84",
        "accuracyMeters": accuracyMeters,
        "effectivePrecision": effectivePrecision,
        "timestampMs": timestampMs,
        "capturedAt": capturedAt,
        "stale": stale,
      ]

      guard request.includeAdminArea else {
        self.finish(request, payload: payload)
        return
      }

      let geocoder = CLGeocoder()
      request.geocoder = geocoder
      let geocodeTimeout = DispatchWorkItem { [weak self, weak request] in
        guard let self = self, let request = request, self.activeRequest === request else { return }
        self.finish(request, payload: payload)
      }
      request.geocoderTimeoutWorkItem = geocodeTimeout
      DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(3), execute: geocodeTimeout)

      geocoder.reverseGeocodeLocation(location) { [weak self, weak request] placemarks, _ in
        DispatchQueue.main.async {
          guard let self = self, let request = request, self.activeRequest === request else {
            return
          }
          if let placemark = placemarks?.first {
            var adminArea: [String: String] = [:]
            if let countryCode = placemark.isoCountryCode, !countryCode.isEmpty {
              adminArea["countryCode"] = countryCode
            }
            if let country = placemark.country, !country.isEmpty {
              adminArea["country"] = country
            }
            if let province = placemark.administrativeArea, !province.isEmpty {
              adminArea["province"] = province
            }
            let city = placemark.locality ?? placemark.administrativeArea
            if let city = city, !city.isEmpty {
              adminArea["city"] = city
            }
            if let district = placemark.subLocality, !district.isEmpty {
              adminArea["district"] = district
            }
            if !adminArea.isEmpty {
              payload["adminArea"] = adminArea
            }
          }
          self.finish(request, payload: payload)
        }
      }
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self,
            let request = self.activeRequest,
            !request.awaitingAuthorization,
            !request.locationReceived else { return }
      if let clError = error as? CLError, clError.code == .denied {
        self.finish(request, payload: [
          "status": "permission_denied",
          "message": "location_permission_denied",
          "requestId": request.requestId,
        ])
        return
      }
      self.finish(request, payload: [
        "status": "failed",
        "message": "location_failed",
        "requestId": request.requestId,
      ])
    }
  }
}

/// Captures a bounded JPEG snapshot of the topmost visible WKWebView without
/// exposing system chrome or stacking concurrent GPU readbacks.
private final class ApplicationSnapshot {
  private static let maxPixelDimension: CGFloat = 1080
  private static let maxPhysicalWidth: CGFloat = 960
  private static let maxByteCount = 1_048_576
  private static let primaryJpegQuality: CGFloat = 0.82
  private static let fallbackJpegQuality: CGFloat = 0.65

  private let channel: FlutterMethodChannel
  private weak var controller: FlutterViewController?
  private var inFlight = false

  init(_ controller: FlutterViewController) {
    self.controller = controller
    channel = FlutterMethodChannel(
      name: "ai_chat/application_snapshot",
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      guard call.method == "captureCurrentWebView" else {
        result(FlutterMethodNotImplemented)
        return
      }
      if Thread.isMainThread {
        self.captureCurrentWebView(result: result)
      } else {
        DispatchQueue.main.async {
          self.captureCurrentWebView(result: result)
        }
      }
    }
  }

  private func captureCurrentWebView(result: @escaping FlutterResult) {
    guard !inFlight else {
      result(nil)
      return
    }
    guard let rootView = controller?.view.window ?? controller?.view,
          let webView = findTopmostVisibleWebView(in: rootView),
          webView.window != nil,
          webView.bounds.width >= 1,
          webView.bounds.height >= 1 else {
      result(nil)
      return
    }

    inFlight = true
    let bounds = webView.bounds
    let scale = max(1.0, webView.traitCollection.displayScale)
    let maxWidthPt = Self.maxPhysicalWidth / scale
    let longestPt = max(bounds.width, bounds.height)
    let maxLongestPt = Self.maxPixelDimension / scale
    let widthForMaxLongestPt = bounds.width * min(1.0, maxLongestPt / longestPt)
    let snapshotWidthPt = max(1.0, min(bounds.width, min(maxWidthPt, widthForMaxLongestPt)))

    let config = WKSnapshotConfiguration()
    config.rect = bounds
    config.snapshotWidth = NSNumber(value: Double(snapshotWidthPt))

    webView.takeSnapshot(with: config) { [weak self] image, error in
      guard let self = self else {
        DispatchQueue.main.async { result(nil) }
        return
      }
      guard error == nil, let image = image else {
        DispatchQueue.main.async {
          self.inFlight = false
          result(nil)
        }
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let encoded: Data? = autoreleasepool {
          Self.encodeBoundedJpeg(image)
        }
        DispatchQueue.main.async {
          self.inFlight = false
          if let data = encoded, !data.isEmpty, data.count <= Self.maxByteCount {
            result(FlutterStandardTypedData(bytes: data))
          } else {
            result(nil)
          }
        }
      }
    }
  }

  private func findTopmostVisibleWebView(in view: UIView) -> WKWebView? {
    // Reject hidden views and near-transparent offscreen overlays (e.g. 0.001
    // headless inspection hosts) across the entire ancestor chain.
    if view.isHidden || view.alpha < 0.5 || view.bounds.width < 1 || view.bounds.height < 1 {
      return nil
    }
    for subview in view.subviews.reversed() {
      if let found = findTopmostVisibleWebView(in: subview) {
        return found
      }
    }
    if let webView = view as? WKWebView {
      guard let window = webView.window else { return nil }
      let frameInWindow = webView.convert(webView.bounds, to: window)
      let visible = frameInWindow.intersection(window.bounds)
      // Standalone application WebViews occupy the active full-screen page,
      // excluding offscreen hosts and compact inline chat cards behind the route.
      if visible.isNull || visible.width < window.bounds.width * 0.85 ||
          visible.height < window.bounds.height * 0.5 {
        return nil
      }
      return webView
    }
    return nil
  }

  private static func encodeBoundedJpeg(_ image: UIImage) -> Data? {
    let pixelWidth = image.size.width * image.scale
    let pixelHeight = image.size.height * image.scale
    guard pixelWidth >= 1, pixelHeight >= 1 else { return nil }

    let longestEdge = max(pixelWidth, pixelHeight)
    let preparedImage: UIImage
    if longestEdge > maxPixelDimension {
      let ratio = maxPixelDimension / longestEdge
      let targetSize = CGSize(
        width: max(1, floor(pixelWidth * ratio)),
        height: max(1, floor(pixelHeight * ratio))
      )
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      format.opaque = true
      let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
      preparedImage = renderer.image { _ in
        image.draw(in: CGRect(origin: .zero, size: targetSize))
      }
    } else {
      preparedImage = image
    }

    if let primary = preparedImage.jpegData(compressionQuality: primaryJpegQuality),
       primary.count <= maxByteCount {
      return primary
    }
    if let fallback = preparedImage.jpegData(compressionQuality: fallbackJpegQuality),
       fallback.count <= maxByteCount {
      return fallback
    }
    return nil
  }
}
