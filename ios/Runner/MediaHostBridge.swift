import AVFoundation
import CoreGraphics
import CoreMedia
import Flutter
import UIKit

/// Hardware-accelerated local video inspection bridge over `ai_chat/media_host`.
///
/// Uses built-in AVFoundation (`AVURLAsset`, `AVAssetImageGenerator`, and
/// `AVAssetReader`) on a dedicated background queue with bounded frame scaling
/// and 16 kHz mono linear PCM extraction.
final class MediaHostBridge {
  private static let channelName = "ai_chat/media_host"
  private static let maxFrameCount = 8
  private static let minDimension = 64
  private static let maxDimension = 2048
  private static let maxAudioDurationMs = 180_000
  private static let targetSampleRate = 16_000
  private static let jpegQuality: CGFloat = 0.85

  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "ai_chat.media_host", qos: .userInitiated)

  init(_ controller: FlutterViewController) {
    channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [queue] call, result in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "probeVideo":
        guard let filePath = Self.validPath(args?["filePath"] as? String) else {
          result(FlutterError(code: "file_not_found", message: "Video file is unavailable.", details: nil))
          return
        }
        queue.async {
          let reply: Any = autoreleasepool {
            Self.probeVideo(filePath: filePath)
          }
          DispatchQueue.main.async { result(reply) }
        }
      case "extractFrames":
        guard let filePath = Self.validPath(args?["filePath"] as? String) else {
          result(FlutterError(code: "file_not_found", message: "Video file is unavailable.", details: nil))
          return
        }
        guard let rawTimestamps = args?["timestampsMs"] as? [NSNumber] else {
          result(FlutterError(code: "invalid_argument", message: "Missing timestampsMs.", details: nil))
          return
        }
        let timestamps = rawTimestamps
          .map { $0.int64Value }
          .filter { $0 >= 0 }
          .prefix(Self.maxFrameCount)
        let rawMaxDim = (args?["maxDimension"] as? NSNumber)?.intValue ?? 1024
        let clampedMaxDim = max(Self.minDimension, min(Self.maxDimension, rawMaxDim))
        queue.async {
          let reply: Any = autoreleasepool {
            Self.extractFrames(
              filePath: filePath,
              timestampsMs: Array(timestamps),
              maxDimension: clampedMaxDim
            )
          }
          DispatchQueue.main.async { result(reply) }
        }
      case "extractAudioPcm16k":
        guard let filePath = Self.validPath(args?["filePath"] as? String) else {
          result(FlutterError(code: "file_not_found", message: "Video file is unavailable.", details: nil))
          return
        }
        let rawDuration = (args?["maxDurationMs"] as? NSNumber)?.intValue ?? Self.maxAudioDurationMs
        let maxDurationMs = max(1_000, min(Self.maxAudioDurationMs, rawDuration))
        queue.async {
          let reply: Any? = autoreleasepool {
            Self.extractAudioPcm16k(filePath: filePath, maxDurationMs: maxDurationMs)
          }
          DispatchQueue.main.async { result(reply) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func dispose() {
    channel.setMethodCallHandler(nil)
  }

  private static func validPath(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else {
      return nil
    }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDir),
          !isDir.boolValue else {
      return nil
    }
    return trimmed
  }

  private static func probeVideo(filePath: String) -> Any {
    let url = URL(fileURLWithPath: filePath)
    let asset = AVURLAsset(url: url)
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
      return FlutterError(
        code: "no_video_track",
        message: "Container does not expose a decodable video track.",
        details: nil
      )
    }

    let rawSeconds = CMTimeGetSeconds(asset.duration)
    let trackSeconds = CMTimeGetSeconds(videoTrack.timeRange.duration)
    let effectiveSeconds: Double
    if rawSeconds.isFinite && rawSeconds > 0 {
      effectiveSeconds = rawSeconds
    } else if trackSeconds.isFinite && trackSeconds > 0 {
      effectiveSeconds = trackSeconds
    } else {
      effectiveSeconds = 0
    }
    let durationMs = max(0, Int((effectiveSeconds * 1000.0).rounded()))

    let transformedSize = videoTrack.naturalSize.applying(videoTrack.preferredTransform)
    let width = max(0, Int(abs(transformedSize.width).rounded()))
    let height = max(0, Int(abs(transformedSize.height).rounded()))
    let hasAudio = !asset.tracks(withMediaType: .audio).isEmpty
    let attributes = try? FileManager.default.attributesOfItem(atPath: filePath)
    let byteSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

    return [
      "durationMs": durationMs,
      "width": width,
      "height": height,
      "hasAudio": hasAudio,
      "mimeType": guessMimeType(url.pathExtension),
      "byteSize": byteSize,
    ]
  }

  private static func extractFrames(
    filePath: String,
    timestampsMs: [Int64],
    maxDimension: Int
  ) -> Any {
    if timestampsMs.isEmpty {
      return [[String: Any]]()
    }
    let url = URL(fileURLWithPath: filePath)
    let asset = AVURLAsset(url: url)
    guard !asset.tracks(withMediaType: .video).isEmpty else {
      return FlutterError(
        code: "no_video_track",
        message: "Container does not expose a decodable video track.",
        details: nil
      )
    }

    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: CGFloat(maxDimension), height: CGFloat(maxDimension))
    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

    var frames: [[String: Any]] = []
    for tsMs in timestampsMs {
      let requestedTime = CMTime(value: tsMs, timescale: 1000)
      do {
        var actualTime = CMTime.zero
        let cgImage = try generator.copyCGImage(at: requestedTime, actualTime: &actualTime)
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpegData = uiImage.jpegData(compressionQuality: jpegQuality),
              !jpegData.isEmpty else {
          continue
        }
        frames.append([
          "timestampMs": tsMs,
          "bytes": FlutterStandardTypedData(bytes: jpegData),
          "mimeType": "image/jpeg",
          "width": cgImage.width,
          "height": cgImage.height,
        ])
      } catch {
        continue
      }
    }
    return frames
  }

  private static func extractAudioPcm16k(filePath: String, maxDurationMs: Int) -> Any? {
    let url = URL(fileURLWithPath: filePath)
    let asset = AVURLAsset(url: url)
    guard let audioTrack = asset.tracks(withMediaType: .audio).first else {
      return nil
    }

    do {
      let reader = try AVAssetReader(asset: asset)
      let outputSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: targetSampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
      let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
      output.alwaysCopiesSampleData = false
      guard reader.canAdd(output) else {
        return FlutterError(
          code: "audio_decode_failed",
          message: "Unable to attach audio track reader output.",
          details: nil
        )
      }
      reader.add(output)
      reader.timeRange = CMTimeRange(
        start: .zero,
        duration: CMTime(value: CMTimeValue(maxDurationMs), timescale: 1000)
      )
      guard reader.startReading() else {
        return FlutterError(
          code: "audio_decode_failed",
          message: reader.error?.localizedDescription ?? "Failed to start audio reader.",
          details: nil
        )
      }

      let maxBytes = maxDurationMs * (targetSampleRate / 1000) * 2
      var pcmData = Data()
      while reader.status == .reading, pcmData.count < maxBytes,
            let sampleBuffer = output.copyNextSampleBuffer() {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
          continue
        }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        if length <= 0 {
          continue
        }
        let toCopy = min(length, maxBytes - pcmData.count)
        if toCopy <= 0 {
          break
        }
        var chunk = Data(count: toCopy)
        let status = chunk.withUnsafeMutableBytes { rawBuffer -> OSStatus in
          guard let baseAddress = rawBuffer.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
          return CMBlockBufferCopyDataBytes(
            blockBuffer,
            atOffset: 0,
            dataLength: toCopy,
            destination: baseAddress
          )
        }
        if status == kCMBlockBufferNoErr {
          pcmData.append(chunk)
        }
      }
      reader.cancelReading()
      return pcmData.isEmpty ? nil : FlutterStandardTypedData(bytes: pcmData)
    } catch {
      return FlutterError(
        code: "audio_decode_failed",
        message: error.localizedDescription,
        details: nil
      )
    }
  }

  private static func guessMimeType(_ ext: String) -> String {
    switch ext.lowercased() {
    case "mp4": return "video/mp4"
    case "mov": return "video/quicktime"
    case "m4v": return "video/x-m4v"
    case "webm": return "video/webm"
    case "mkv": return "video/x-matroska"
    default: return "video/mp4"
    }
  }
}
