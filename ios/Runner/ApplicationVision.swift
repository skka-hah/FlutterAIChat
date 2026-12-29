import Flutter
import ImageIO
import Vision

/// Recognizes one image locally. The host supplies only the selected image bytes.
final class ApplicationVision {
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "ai_chat.application_vision", qos: .userInitiated)

  init(_ controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: "ai_chat/application_vision", binaryMessenger: controller.binaryMessenger)
    channel.setMethodCallHandler { [queue] call, result in
      guard call.method == "ocr.read" || call.method == "scan.code" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let bytes = call.arguments as? FlutterStandardTypedData,
            (1...16_777_216).contains(bytes.data.count) else {
        result(FlutterError(code: "invalid_argument", message: nil, details: nil))
        return
      }
      queue.async {
        let reply: Any = autoreleasepool {
          do {
            return try Self.recognize(bytes.data, method: call.method)
              ?? FlutterError(code: "not_found", message: nil, details: nil)
          } catch {
            return FlutterError(code: "failed", message: nil, details: nil)
          }
        }
        DispatchQueue.main.async { result(reply) }
      }
    }
  }

  private static func recognize(_ data: Data, method: String) throws -> Any? {
    // Downsample while decoding, including the original EXIF orientation.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2560
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    if method == "ocr.read" {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      let supported: [String]
      if #available(iOS 15, *) {
        supported = try request.supportedRecognitionLanguages()
      } else {
        supported = try VNRecognizeTextRequest.supportedRecognitionLanguages(
          for: .accurate, revision: request.revision)
      }
      // Vision expects Chinese before English. iOS 13 only supports English.
      request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"].filter(supported.contains)
      try handler.perform([request])
      let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      return lines.isEmpty ? nil : lines
    }
    let request = VNDetectBarcodesRequest()
    #if targetEnvironment(simulator)
    // The simulator cannot create the inference context for revisions 2–4.
    // Revision 1 still decodes QR and retail codes locally.
    request.revision = VNDetectBarcodesRequestRevision1
    #endif
    try handler.perform([request])
    for code in request.results ?? [] {
      if let value = code.payloadStringValue, !value.isEmpty {
        return ["value": value, "format": format(code.symbology)]
      }
    }
    return nil
  }

  private static func format(_ type: VNBarcodeSymbology) -> String {
    if #available(iOS 15, *) {
      if type == .codabar { return "codabar" }
      if type == .microQR { return "microQr" }
      if type == .microPDF417 { return "microPdf417" }
    }
    switch type {
    case .qr: return "qr"
    case .ean8: return "ean8"
    case .ean13: return "ean13"
    case .upce: return "upce"
    case .code39, .code39Checksum, .code39FullASCII, .code39FullASCIIChecksum: return "code39"
    case .code93, .code93i: return "code93"
    case .code128: return "code128"
    case .i2of5, .i2of5Checksum, .itf14: return "itf"
    case .pdf417: return "pdf417"
    case .aztec: return "aztec"
    case .dataMatrix: return "dataMatrix"
    default: return "unknown"
    }
  }
}
