import Flutter
import PDFKit
import UIKit

/// Shared iOS PDF host bridge backing `ai_chat/document_host`.
///
/// Uses built-in PDFKit on a dedicated background queue while respecting
/// document lock/copy protections and strict pixel/page ceilings.
final class DocumentHostBridge {
  static let channelName = "ai_chat/document_host"

  private static let maxFileBytes = 12 * 1024 * 1024
  private static let maxRenderPages = 3
  private static let minRenderDimension: CGFloat = 128
  private static let maxRenderDimension: CGFloat = 1536
  private static let maxRenderPixels: CGFloat = 2_400_000
  private static let defaultMaxChars = 16_000
  private static let maxExtractChars = 64_000
  private static let jpegQuality: CGFloat = 0.88

  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "ai_chat.document_host", qos: .userInitiated)

  init(_ controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "detached", message: "Document host bridge detached", details: nil))
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "inspectPdf":
        guard let hostFilePath = args?["hostFilePath"] as? String, !hostFilePath.isEmpty else {
          result(FlutterError(code: "invalid_arguments", message: "Missing hostFilePath", details: nil))
          return
        }
        self.queue.async {
          let outcome = Self.inspectPdf(hostFilePath: hostFilePath)
          DispatchQueue.main.async { result(outcome) }
        }
      case "extractPdfPageText":
        guard let hostFilePath = args?["hostFilePath"] as? String,
              !hostFilePath.isEmpty,
              let startPage = (args?["startPage"] as? NSNumber)?.intValue,
              let endPage = (args?["endPage"] as? NSNumber)?.intValue else {
          result(FlutterError(code: "invalid_arguments", message: "Missing PDF page range arguments", details: nil))
          return
        }
        let rawMaxChars = (args?["maxChars"] as? NSNumber)?.intValue ?? Self.defaultMaxChars
        let maxChars = max(256, min(Self.maxExtractChars, rawMaxChars))
        self.queue.async {
          let outcome = Self.extractPdfPageText(
            hostFilePath: hostFilePath,
            startPage: startPage,
            endPage: endPage,
            maxChars: maxChars
          )
          DispatchQueue.main.async { result(outcome) }
        }
      case "renderPdfPages":
        guard let hostFilePath = args?["hostFilePath"] as? String,
              !hostFilePath.isEmpty,
              let rawPages = args?["pages"] as? [NSNumber] else {
          result(FlutterError(code: "invalid_arguments", message: "Missing PDF pages to render", details: nil))
          return
        }
        var pages: [Int] = []
        for item in rawPages {
          let value = item.intValue
          if value > 0 && !pages.contains(value) {
            pages.append(value)
            if pages.count >= Self.maxRenderPages { break }
          }
        }
        guard !pages.isEmpty else {
          result(FlutterError(code: "invalid_arguments", message: "No valid PDF pages requested", details: nil))
          return
        }
        let rawMaxDimension = (args?["maxDimension"] as? NSNumber)?.doubleValue
          ?? Double(Self.maxRenderDimension)
        let maxDimension = max(
          Self.minRenderDimension,
          min(Self.maxRenderDimension, CGFloat(rawMaxDimension))
        )
        self.queue.async {
          let outcome = Self.renderPdfPages(
            hostFilePath: hostFilePath,
            pages: pages,
            maxDimension: maxDimension
          )
          DispatchQueue.main.async { result(outcome) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private enum PdfLoadOutcome {
    case success(PDFDocument)
    case failure(FlutterError)
  }

  private static func loadValidatedPdf(hostFilePath: String) -> PdfLoadOutcome {
    let url = URL(fileURLWithPath: hostFilePath)
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          values.isRegularFile == true,
          let size = values.fileSize else {
      return .failure(FlutterError(code: "file_not_found", message: "PDF file is not readable", details: nil))
    }
    if size <= 0 {
      return .failure(FlutterError(code: "pdf_unreadable", message: "PDF file is empty", details: nil))
    }
    if size > maxFileBytes {
      return .failure(FlutterError(code: "file_too_large", message: "PDF file exceeds 12 MiB limit", details: nil))
    }
    guard let document = PDFDocument(url: url) else {
      return .failure(FlutterError(code: "pdf_unreadable", message: "Unable to open PDF document", details: nil))
    }
    return .success(document)
  }

  private static func inspectPdf(hostFilePath: String) -> Any {
    switch loadValidatedPdf(hostFilePath: hostFilePath) {
    case .failure(let error):
      return error
    case .success(let pdf):
      let encrypted = pdf.isLocked
      let canExtract = !pdf.isLocked && pdf.allowsCopying
      let rawTitle = canExtract
        ? (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        : nil
      let title: Any = (rawTitle?.isEmpty == false) ? rawTitle! : NSNull()
      return [
        "pageCount": pdf.pageCount,
        "title": title,
        "isEncrypted": encrypted,
        "canExtractText": canExtract,
      ]
    }
  }

  private static func extractPdfPageText(
    hostFilePath: String,
    startPage: Int,
    endPage: Int,
    maxChars: Int
  ) -> Any {
    switch loadValidatedPdf(hostFilePath: hostFilePath) {
    case .failure(let error):
      return error
    case .success(let pdf):
      if pdf.isLocked {
        return FlutterError(code: "pdf_encrypted", message: "PDF document is password-protected", details: nil)
      }
      if !pdf.allowsCopying {
        return FlutterError(code: "pdf_copy_restricted", message: "PDF document restricts text extraction", details: nil)
      }
      let totalPages = pdf.pageCount
      guard totalPages > 0 else { return "" }
      let safeStart = max(1, min(totalPages, startPage))
      let safeEnd = max(safeStart, min(totalPages, endPage))
      var output = ""
      for pageNumber in safeStart...safeEnd {
        if output.utf16.count >= maxChars { break }
        guard let page = pdf.page(at: pageNumber - 1) else { continue }
        let pageText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pageText.isEmpty else { continue }
        if !output.isEmpty {
          output += "\n\n"
        }
        output += "[Page \(pageNumber)]\n"
        output += pageText
      }
      if output.utf16.count > maxChars {
        return String(output.prefix(maxChars))
      }
      return output
    }
  }

  private static func renderPdfPages(
    hostFilePath: String,
    pages: [Int],
    maxDimension: CGFloat
  ) -> Any {
    switch loadValidatedPdf(hostFilePath: hostFilePath) {
    case .failure(let error):
      return error
    case .success(let pdf):
      if pdf.isLocked {
        return FlutterError(code: "pdf_encrypted", message: "PDF document is password-protected", details: nil)
      }
      if !pdf.allowsCopying {
        return FlutterError(code: "pdf_copy_restricted", message: "PDF document restricts page rendering", details: nil)
      }
      let totalPages = pdf.pageCount
      var rendered: [[String: Any]] = []
      for pageNumber in pages {
        guard pageNumber >= 1, pageNumber <= totalPages,
              let page = pdf.page(at: pageNumber - 1) else {
          continue
        }
        autoreleasepool {
          if let item = renderSinglePage(
            page: page,
            pageNumber: pageNumber,
            maxDimension: maxDimension
          ) {
            rendered.append(item)
          }
        }
      }
      return rendered
    }
  }

  private static func renderSinglePage(
    page: PDFPage,
    pageNumber: Int,
    maxDimension: CGFloat
  ) -> [String: Any]? {
    let mediaBounds = page.bounds(for: .mediaBox)
    let rotated = abs(page.rotation) % 180 != 0
    let pageWidth = rotated ? mediaBounds.height : mediaBounds.width
    let pageHeight = rotated ? mediaBounds.width : mediaBounds.height
    guard pageWidth > 0, pageHeight > 0 else { return nil }

    let edgeScale = maxDimension / max(pageWidth, pageHeight)
    let areaScale = sqrt(maxRenderPixels / (pageWidth * pageHeight))
    let scale = min(edgeScale, areaScale)
    let targetWidth = max(1, floor(pageWidth * scale))
    let targetHeight = max(1, floor(pageHeight * scale))
    let targetSize = CGSize(width: targetWidth, height: targetHeight)

    let thumbnail = page.thumbnail(of: targetSize, for: .mediaBox)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
    let opaqueImage = renderer.image { context in
      UIColor.white.setFill()
      context.fill(CGRect(origin: .zero, size: targetSize))
      thumbnail.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    guard let data = opaqueImage.jpegData(compressionQuality: jpegQuality), !data.isEmpty else {
      return nil
    }
    return [
      "pageNumber": pageNumber,
      "bytes": FlutterStandardTypedData(bytes: data),
      "mimeType": "image/jpeg",
      "width": Int(targetWidth),
      "height": Int(targetHeight),
    ]
  }
}
