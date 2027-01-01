import CoreGraphics
import Flutter
import Foundation
import ImageIO
import PDFKit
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
      let request = try makeTextRecognitionRequest()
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

  /// Configures an accurate Vision OCR request preferring Chinese before English.
  static func makeTextRecognitionRequest() throws -> VNRecognizeTextRequest {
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
    return request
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

/// Extracts a local OCR excerpt from a copy-allowed PDF with no selectable text.
///
/// Mirrors Android's `ScannedPdfText` resource budgets: at most 8 pages,
/// 2200px max edge, 3M pixels per page, 15s total / 5s per-page timeout,
/// 24,000-character excerpt limit, and strict serial mutual exclusion.
enum ScannedPdfText {
  private static let maxPages = 8
  private static let maxEdge: CGFloat = 2200
  private static let maxPixels: Double = 3_000_000
  private static let totalSeconds: TimeInterval = 15.0
  private static let pageSeconds: TimeInterval = 5.0
  private static let defaultMaxText = 24000

  private static let active = DispatchSemaphore(value: 1)
  private static let ocrQueue = DispatchQueue(
    label: "ai_chat.scanned_pdf_ocr",
    qos: .userInitiated
  )

  /// Outcome status for scanned PDF OCR extraction.
  enum Status {
    case ok
    case protectedDocument
    case busy
    case timedOut
    case failed
  }

  /// Text captured in page order and whether any pages or text were omitted.
  struct Excerpt {
    let text: String
    let truncated: Bool
    let status: Status
  }

  /// Runs bounded local OCR on [pdf]. Encrypted or copy-protected documents are
  /// rejected immediately without rasterizing pages.
  static func extract(pdf: PDFDocument, maxText: Int = defaultMaxText) -> Excerpt {
    guard !pdf.isLocked, pdf.allowsCopying else {
      return Excerpt(text: "", truncated: false, status: .protectedDocument)
    }
    let totalPages = pdf.pageCount
    guard totalPages > 0, maxText > 0 else {
      return Excerpt(text: "", truncated: false, status: .ok)
    }
    guard active.wait(timeout: .now()) == .success else {
      return Excerpt(text: "", truncated: true, status: .busy)
    }

    var timedOutTask: DispatchGroup?
    defer {
      // Keep the exclusive lock until any timed-out Vision task completes so
      // two raster/OCR jobs never overlap in memory.
      if let group = timedOutTask {
        group.notify(queue: ocrQueue) {
          active.signal()
        }
      } else {
        active.signal()
      }
    }

    let deadline = Date().addingTimeInterval(totalSeconds)
    let pageLimit = min(totalPages, maxPages)
    var text = ""
    var processed = 0
    var truncated = false
    var status: Status = .ok

    for index in 0..<pageLimit {
      if remaining(until: deadline) <= 0 {
        status = .timedOut
        truncated = true
        break
      }

      let rendered: CGImage? = autoreleasepool {
        guard let page = pdf.page(at: index) else { return nil }
        return renderPage(page)
      }
      guard let cgImage = rendered else {
        status = .failed
        truncated = true
        break
      }

      let budget = min(pageSeconds, remaining(until: deadline))
      if budget <= 0 {
        status = .timedOut
        truncated = true
        break
      }

      let pageDone = DispatchSemaphore(value: 0)
      let pageGroup = DispatchGroup()
      var recognizedLines: [String]?
      var pageError: Error?

      pageGroup.enter()
      ocrQueue.async {
        defer {
          pageDone.signal()
          pageGroup.leave()
        }
        autoreleasepool {
          do {
            recognizedLines = try recognizeImage(cgImage)
          } catch {
            pageError = error
          }
        }
      }

      if pageDone.wait(timeout: .now() + budget) == .timedOut {
        timedOutTask = pageGroup
        status = .timedOut
        truncated = true
        break
      }

      if pageError != nil {
        status = .failed
        truncated = true
        break
      }

      let pageText = (recognizedLines ?? [])
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      processed += 1

      if !pageText.isEmpty {
        let nextPage = text.isEmpty ? pageText : "\n\n" + pageText
        let remainingChars = maxText - text.utf16.count
        if nextPage.utf16.count > remainingChars {
          var used = 0
          for character in nextPage {
            let unitCount = character.utf16.count
            if used + unitCount > remainingChars { break }
            text.append(character)
            used += unitCount
          }
          truncated = true
          break
        }
        text += nextPage
        if text.utf16.count >= maxText {
          if processed < totalPages {
            truncated = true
          }
          break
        }
      }
    }

    return Excerpt(
      text: text,
      truncated: truncated || processed < totalPages,
      status: status
    )
  }

  private static func remaining(until deadline: Date) -> TimeInterval {
    max(0, deadline.timeIntervalSinceNow)
  }

  private static func renderPage(_ page: PDFPage) -> CGImage? {
    let mediaBox = page.bounds(for: .mediaBox)
    guard mediaBox.width > 0, mediaBox.height > 0 else { return nil }
    let normalizedRotation = ((page.rotation % 360) + 360) % 360
    let visualWidth = (normalizedRotation == 90 || normalizedRotation == 270)
      ? mediaBox.height : mediaBox.width
    let visualHeight = (normalizedRotation == 90 || normalizedRotation == 270)
      ? mediaBox.width : mediaBox.height
    guard visualWidth > 0, visualHeight > 0 else { return nil }

    let edgeScale = Double(maxEdge) / Double(max(visualWidth, visualHeight))
    let areaScale = sqrt(maxPixels / (Double(visualWidth) * Double(visualHeight)))
    let scale = min(edgeScale, areaScale)
    guard scale > 0, scale.isFinite else { return nil }

    let pixelWidth = max(1, Int(Double(visualWidth) * scale))
    let pixelHeight = max(1, Int(Double(visualHeight) * scale))

    guard let context = CGContext(
      data: nil,
      width: pixelWidth,
      height: pixelHeight,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
      return nil
    }
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    page.draw(with: .mediaBox, to: context)
    return context.makeImage()
  }

  private static func recognizeImage(_ image: CGImage) throws -> [String] {
    let request = try ApplicationVision.makeTextRecognitionRequest()
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
  }
}
