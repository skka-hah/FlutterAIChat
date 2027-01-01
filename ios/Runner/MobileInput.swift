import Flutter
import PDFKit
import UIKit

/// User-initiated document selection, paste and system Open In handoff.
final class MobileInput: NSObject, UIDocumentPickerDelegate {
  private weak var controller: FlutterViewController?
  private let channel: FlutterMethodChannel
  private var pickerReply: FlutterResult?
  private var incoming: [URL] = []
  private static let byteLimit = 12 * 1024 * 1024
  private static let characterLimit = 24000
  private static let types = [
    "com.adobe.pdf", "org.openxmlformats.wordprocessingml.document",
    "org.openxmlformats.spreadsheetml.sheet",
    "org.openxmlformats.presentationml.presentation", "public.plain-text",
    "public.comma-separated-values-text", "net.daringfireball.markdown"
  ]

  init(_ controller: FlutterViewController) {
    self.controller = controller
    channel = FlutterMethodChannel(name: "ai_chat/mobile_input", binaryMessenger: controller.binaryMessenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "pick":
        guard self.pickerReply == nil, let root = self.controller else {
          return result(FlutterError(code: "busy", message: nil, details: nil))
        }
        self.pickerReply = result
        let picker = UIDocumentPickerViewController(documentTypes: Self.types, in: .import)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        root.present(picker, animated: true)
      case "paste":
        let pasteboard = UIPasteboard.general
        if let type = pasteboard.types.first(where: { Self.types.contains($0) && $0 != "public.plain-text" }),
           let data = pasteboard.data(forPasteboardType: type) {
          let ext: String
          switch type {
          case "com.adobe.pdf":
            ext = "pdf"
          case "org.openxmlformats.wordprocessingml.document":
            ext = "docx"
          case "org.openxmlformats.spreadsheetml.sheet":
            ext = "xlsx"
          case "org.openxmlformats.presentationml.presentation":
            ext = "pptx"
          case "public.comma-separated-values-text":
            ext = "csv"
          default:
            ext = "md"
          }
          self.reply(result) { [try Self.extract(data, name: "Clipboard." + ext)] }
        } else if let image = pasteboard.image {
          self.reply(result) {
            guard let data = image.jpegData(compressionQuality: 0.94) else { return [] }
            return [try Self.extract(data, name: "Clipboard.jpg")]
          }
        } else if let text = pasteboard.string, !text.isEmpty {
          self.reply(result) { [try Self.extract(Data(text.utf8), name: "Clipboard.txt")] }
        } else {
          result([])
        }
      case "hasShared":
        result(!self.incoming.isEmpty)
      case "takeShared":
        let urls = self.incoming
        self.incoming.removeAll()
        self.reply(result) { urls.map { (try? Self.load($0)) ?? ["skipped": 1] } }
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Only accept system-imported files or explicit security-scoped grants.
  func receive(_ url: URL) -> Bool {
    guard url.isFileURL, incoming.count < 4 else { return false }
    let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Inbox").resolvingSymlinksInPath()
    let scoped = url.startAccessingSecurityScopedResource()
    if scoped { url.stopAccessingSecurityScopedResource() }
    guard scoped || url.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.path else { return false }
    if !incoming.contains(url) { incoming.append(url) }
    channel.invokeMethod("incoming", arguments: nil)
    return true
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickerReply?([])
    pickerReply = nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let reply = pickerReply else { return }
    pickerReply = nil
    self.reply(reply) { try urls.map(Self.load) }
  }

  private func reply(_ result: @escaping FlutterResult, work: @escaping () throws -> [[String: Any]]) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let items = try work()
        DispatchQueue.main.async { result(items) }
      } catch {
        DispatchQueue.main.async { result(FlutterError(code: "unreadable", message: nil, details: nil)) }
      }
    }
  }

  private static func load(_ url: URL) throws -> [String: Any] {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard attributes.isRegularFile == true, let size = attributes.fileSize, size <= byteLimit else {
      throw CocoaError(.fileReadTooLarge)
    }
    return try extract(Data(contentsOf: url, options: .mappedIfSafe), name: url.lastPathComponent)
  }

  private static func extract(_ data: Data, name: String) throws -> [String: Any] {
    guard data.count <= byteLimit else { throw CocoaError(.fileReadTooLarge) }
    let ext = (name as NSString).pathExtension.lowercased()
    if ["jpg", "jpeg", "png", "webp"].contains(ext) {
      guard UIImage(data: data) != nil else { throw CocoaError(.fileReadCorruptFile) }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
      try data.write(to: url, options: .atomic)
      return ["imagePath": url.path]
    }
    if ext == "pdf" {
      guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else { throw CocoaError(.fileReadCorruptFile) }
      var text = ""
      let pages = min(pdf.pageCount, 100)
      var truncated = pages < pdf.pageCount
      for index in 0..<pages {
        let value = pdf.page(at: index)?.string ?? ""
        if !value.isEmpty { text += "[\(index+1)]\n" + value + "\n" }
        if text.utf16.count > characterLimit { truncated = true; break }
      }
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        // Only render PDFs that passed document parsing and copy-permission checks.
        let scan = ScannedPdfText.extract(pdf: pdf, maxText: characterLimit)
        if scan.status == .protectedDocument {
          throw CocoaError(.fileReadCorruptFile)
        }
        return ["name": name, "size": data.count, "pdfText": scan.text, "truncated": scan.truncated]
      }
      return ["name": name, "size": data.count, "pdfText": String(text.prefix(characterLimit)), "truncated": truncated]
    }
    return ["name": name, "bytes": FlutterStandardTypedData(bytes: data)]
  }
}
