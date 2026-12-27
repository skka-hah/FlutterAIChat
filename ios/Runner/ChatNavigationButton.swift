import Flutter
import UIKit

/// Enables the native controls only when UIKit provides its interactive glass.
final class ChatNavigationButtons {
  static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    let channel = FlutterMethodChannel(name: "ai_chat/navigation", binaryMessenger: messenger)
    var supported = false
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      registrar.register(ChatNavigationButtonFactory(messenger), withId: "ai_chat/navigation/button")
      supported = true
    }
    #endif
    channel.setMethodCallHandler { call, result in
      guard call.method == "supportsGlass" else { result(FlutterMethodNotImplemented); return }
      result(supported)
    }
  }
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
private final class ChatNavigationButtonFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(_ messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    ChatNavigationButton(frame, viewId, messenger, args)
  }
}

/// UIKit owns highlighting, accessibility and taps. No Flutter hit target covers it.
@available(iOS 26.0, *)
private final class ChatNavigationButton: NSObject, FlutterPlatformView {
  private let button: UIButton
  private let channel: FlutterMethodChannel
  private lazy var hold = UILongPressGestureRecognizer(
    target: self, action: #selector(longPressed(_:)))

  init(_ frame: CGRect, _ id: Int64, _ messenger: FlutterBinaryMessenger, _ args: Any?) {
    channel = FlutterMethodChannel(
      name: "ai_chat/navigation/button/\(id)", binaryMessenger: messenger)
    button = UIButton(frame: frame)
    super.init()
    button.addTarget(self, action: #selector(pressed), for: .primaryActionTriggered)
    button.addGestureRecognizer(hold)
    configure(args)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "update" else { result(FlutterMethodNotImplemented); return }
      self?.configure(call.arguments)
      result(nil)
    }
  }

  deinit { channel.setMethodCallHandler(nil) }

  func view() -> UIView { button }

  @objc private func pressed() {
    channel.invokeMethod("tap", arguments: nil)
  }

  @objc private func longPressed(_ gesture: UILongPressGestureRecognizer) {
    if gesture.state == .began { channel.invokeMethod("longPress", arguments: nil) }
  }

  private func configure(_ args: Any?) {
    guard let props = args as? [String: Any] else { return }
    let title = props["title"] as? String
    let dark = props["dark"] as? Bool == true
    button.overrideUserInterfaceStyle = dark ? .dark : .light
    button.accessibilityLabel = props["tooltip"] as? String
    button.accessibilityValue = title
    button.isEnabled = props["enabled"] as? Bool == true
    hold.isEnabled = props["longPress"] as? Bool == true
    var config = UIButton.Configuration.glass()
    config.cornerStyle = .capsule
    config.contentInsets = .zero
    if let rgb = props["color"] as? Int {
      config.baseForegroundColor = UIColor(
        red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    if let symbol = props["symbol"] as? String, let points = props["symbolSize"] as? NSNumber {
      let size = UIImage.SymbolConfiguration(
        pointSize: CGFloat(points.doubleValue), weight: title == nil ? .regular : .medium)
      config.image = UIImage(systemName: symbol, withConfiguration: size)
    }
    if let title {
      let font = UIFont.systemFont(ofSize: props["fontSize"] as? CGFloat ?? 14, weight: .medium)
      config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: font]))
      config.titleLineBreakMode = .byTruncatingTail
      config.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)
      config.imagePlacement = .trailing
      config.imagePadding = 8
    }
    button.configuration = config
  }
}
#endif
