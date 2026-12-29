import Flutter
import Foundation

/// Owns a single local session. Closing an old draft cannot cancel the new one.
@MainActor
final class AppleSpeechBridge {
  private let channel: FlutterMethodChannel
  private var current: (id: Int, recognizer: AppleOfflineRecognizer)?

  init(_ controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: "ai_chat/apple_speech", binaryMessenger: controller.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else { reply(FlutterMethodNotImplemented); return }
      self.handle(call, reply)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ reply: @escaping FlutterResult) {
    if call.method == "availability" || call.method == "prepare" {
      Task { @MainActor in
        let probe = AppleOfflineRecognizer()
        do {
          if call.method == "prepare" {
            reply(try await probe.prepare())
          } else {
            reply(await probe.availability())
          }
        } catch { reply(Self.failure(error)) }
      }
      return
    }
    guard let args = call.arguments as? [String: Any], let id = args["id"] as? Int else {
      reply(FlutterError(code: "missing_session", message: nil, details: nil))
      return
    }
    if call.method == "start" {
      guard current == nil else {
        reply(FlutterError(code: "busy", message: nil, details: nil))
        return
      }
      let recognizer = AppleOfflineRecognizer()
      current = (id, recognizer)
      Task { @MainActor in
        do {
          let engine = try await recognizer.start(
            onResult: { [weak self] text, final in
              guard self?.current?.id == id else { return }
              self?.channel.invokeMethod(
                "result", arguments: ["id": id, "text": text, "final": final])
            },
            onError: { [weak self] code in
              guard self?.current?.id == id else { return }
              self?.channel.invokeMethod("failed", arguments: ["id": id, "code": code])
            })
          reply(engine)
        } catch {
          if current?.id == id {
            current = nil
            recognizer.cancel()
          }
          reply(Self.failure(error))
        }
      }
      return
    }
    guard let session = current, session.id == id else {
      reply(FlutterError(code: "cancelled", message: nil, details: nil))
      return
    }
    switch call.method {
    case "append":
      guard let pcm = args["pcm"] as? FlutterStandardTypedData else {
        reply(FlutterError(code: "audio_format", message: nil, details: nil))
        return
      }
      // Preserve MethodChannel FIFO order across the last buffer and finish.
      do {
        try session.recognizer.append(pcm.data)
        reply(nil)
      } catch { reply(Self.failure(error)) }
    case "finish":
      Task { @MainActor in
        defer { if current?.id == id { current = nil } }
        do {
          try await session.recognizer.finish()
          reply(nil)
        } catch {
          session.recognizer.cancel()
          reply(Self.failure(error))
        }
      }
    case "cancel":
      current = nil
      session.recognizer.cancel()
      reply(nil)
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  private static func failure(_ error: Error) -> FlutterError {
    let code = (error as? AppleOfflineRecognizer.Failure)?.rawValue ?? "recognition_failed"
    return FlutterError(code: code, message: nil, details: nil)
  }
}
