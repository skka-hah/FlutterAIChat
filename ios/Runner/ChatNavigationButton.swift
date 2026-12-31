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

/// Transparent container that reserves unclipped bleed space around the glass
/// button so iOS 26+ Liquid Glass shadows and press-expansion animations are
/// never clipped to a square boundary by Flutter's platform view wrapper.
@available(iOS 26.0, *)
private final class GlassButtonContainerView: UIView {
  let button: UIButton
  var bleed: CGFloat = 0 {
    didSet {
      if oldValue != bleed { setNeedsLayout() }
    }
  }

  init(frame: CGRect, button: UIButton) {
    self.button = button
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    clipsToBounds = false
    addSubview(button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var buttonRect: CGRect {
    let dx = min(max(bleed, 0), bounds.width / 2)
    let dy = min(max(bleed, 0), bounds.height / 2)
    return bounds.insetBy(dx: dx, dy: dy)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let rect = buttonRect
    button.bounds = CGRect(origin: .zero, size: rect.size)
    button.center = CGPoint(x: rect.midX, y: rect.midY)
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    buttonRect.contains(point)
  }
}

/// UIKit owns highlighting, accessibility and taps. No Flutter hit target covers it.
@available(iOS 26.0, *)
private final class ChatNavigationButton: NSObject, FlutterPlatformView {
  private let container: GlassButtonContainerView
  private let button: UIButton
  private let channel: FlutterMethodChannel
  private lazy var hold = UILongPressGestureRecognizer(
    target: self, action: #selector(longPressed(_:)))

  init(_ frame: CGRect, _ id: Int64, _ messenger: FlutterBinaryMessenger, _ args: Any?) {
    channel = FlutterMethodChannel(
      name: "ai_chat/navigation/button/\(id)", binaryMessenger: messenger)
    button = UIButton(type: .system)
    button.backgroundColor = .clear
    button.isOpaque = false
    button.clipsToBounds = false
    container = GlassButtonContainerView(frame: frame, button: button)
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

  func view() -> UIView { container }

  @objc private func pressed() {
    channel.invokeMethod("tap", arguments: nil)
  }

  @objc private func longPressed(_ gesture: UILongPressGestureRecognizer) {
    if gesture.state == .began { channel.invokeMethod("longPress", arguments: nil) }
  }

  private func configure(_ args: Any?) {
    guard let props = args as? [String: Any] else { return }
    if let bleed = props["bleed"] as? NSNumber {
      container.bleed = CGFloat(bleed.doubleValue)
    }
    let title = props["title"] as? String
    let dark = props["dark"] as? Bool == true
    container.overrideUserInterfaceStyle = dark ? .dark : .light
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
