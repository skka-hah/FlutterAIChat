import AVFoundation
import Foundation
import Speech
import os

/// Mandarin dictation from the app's existing microphone stream. No audio session
/// or microphone is opened here. Only prepare() can initiate a model download.
@MainActor
final class AppleOfflineRecognizer {
  /// Stable bridge errors. Never expose framework diagnostics or recognized text.
  enum Failure: String, Error {
    case denied, unsupported, downloadable, downloading, cancelled, timeout
    case downloadFailed = "download_failed"
    case noSpeech = "no_speech"
    case audioFormat = "audio_format"
    case recognitionFailed = "recognition_failed"
  }

  private let locale = Locale(identifier: "zh-CN")
  private let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                  channels: 1, interleaved: false)!
  private var generation = 0
  private var installation: Progress?
  private var session: Session?

  /// No permission dialog and no download. A ready legacy engine may still
  /// require the first-use speech recognition permission.
  func availability() async -> String {
    if #available(iOS 26, *), let choice = await model() {
      return choice.status
    }
    return legacyStatus()
  }

  /// Only an explicit user request may install Apple's system-managed assets.
  func prepare() async throws -> String {
    let id = generation
    guard #available(iOS 26, *), let choice = await model() else {
      return legacyStatus()
    }
    guard generation == id else { throw Failure.cancelled }
    if choice.status == "ready" || installation != nil { return choice.status }
    do {
      let request = try await AssetInventory.assetInstallationRequest(supporting: [choice.module])
      guard generation == id else { throw Failure.cancelled }
      if let request {
        installation = request.progress
        defer { if generation == id { installation = nil } }
        try await request.downloadAndInstall()
      }
      guard generation == id else { throw Failure.cancelled }
      return await availability()
    } catch {
      throw generation == id ? Failure.downloadFailed : Failure.cancelled
    }
  }

  /// Starts a new session. Results replace the current partial until a final
  /// segment arrives. The return value identifies the selected local engine.
  func start(onResult: @escaping (String, Bool) -> Void,
             onError: @escaping (String) -> Void) async throws -> String {
    cancel()
    let id = generation
    let current = Session(result: onResult, error: onError)
    session = current
    do {
      if #available(iOS 26, *), let choice = await model() {
        guard id == generation else { throw Failure.cancelled }
        guard choice.status == "ready" else {
          throw Failure(rawValue: choice.status) ?? .unsupported
        }
        try await startAnalyzer(choice.module, current)
        guard id == generation else { throw Failure.cancelled }
        return choice.module is SpeechTranscriber ? "speech" : "dictation"
      }
      guard id == generation else { throw Failure.cancelled }
      try await startLegacy(current)
      return "legacy"
    } catch {
      guard id == generation else { throw Failure.cancelled }
      cancel()
      throw error as? Failure ?? .recognitionFailed
    }
  }

  /// One uncompressed 16 kHz, little-endian, mono PCM16 frame.
  func append(_ data: Data) throws {
    guard let session, !session.closed, session.waiter == nil else { throw Failure.cancelled }
    guard !data.isEmpty else { return }
    guard data.count.isMultiple(of: 2), data.count <= 320_000,
          let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: UInt32(data.count / 2)),
          let samples = buffer.int16ChannelData?[0] else { throw Failure.audioFormat }
    buffer.frameLength = buffer.frameCapacity
    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: data.count))
    try session.push(buffer)
  }

  /// Resolves only after all finalized segments have reached the listener.
  func finish() async throws {
    guard let current = session, current.waiter == nil else { throw Failure.cancelled }
    defer { if session === current { session = nil } }
    if current.closed {
      if let failure = current.failure { throw failure }
      return
    }
    try await withCheckedThrowingContinuation { continuation in
      current.waiter = continuation
      current.deadline = Task { [weak current] in
        do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
        current?.complete(.timeout)
      }
      current.end()
    }
  }

  /// Retire the old sink before asking asynchronous native tasks to stop.
  func cancel() {
    generation += 1
    installation?.cancel()
    installation = nil
    session?.complete(.cancelled)
    session = nil
  }

  private func legacyStatus() -> String {
    let auth = SFSpeechRecognizer.authorizationStatus()
    if auth == .denied || auth == .restricted { return "denied" }
    guard let recognizer = SFSpeechRecognizer(locale: locale),
          recognizer.supportsOnDeviceRecognition else { return "unsupported" }
    return "ready"
  }

  private func startLegacy(_ current: Session) async throws {
    guard let recognizer = SFSpeechRecognizer(locale: locale),
          recognizer.supportsOnDeviceRecognition else { throw Failure.unsupported }
    var auth = SFSpeechRecognizer.authorizationStatus()
    if auth == .notDetermined {
      auth = await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
    }
    guard session === current else { throw Failure.cancelled }
    guard auth == .authorized else { throw Failure.denied }
    recognizer.queue = .main
    try Self.startLegacySegment(current, recognizer)
  }

  private static func startLegacySegment(_ current: Session, _ recognizer: SFSpeechRecognizer) throws {
    guard recognizer.supportsOnDeviceRecognition else { throw Failure.unsupported }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = .dictation
    if #available(iOS 16, *) { request.addsPunctuation = true }
    let segment = UUID()
    current.legacySegment = segment
    let task = recognizer.recognitionTask(with: request) { [weak current, weak recognizer] result, error in
      let text = result?.bestTranscription.formattedString
      let final = result?.isFinal == true
      let code = (error as NSError?)?.code
      Task { @MainActor in
        guard let current, !current.closed, current.legacySegment == segment else { return }
        if let text { current.receive(text, final) }
        if final, current.waiter == nil, let recognizer {
          // An older recognizer can end an utterance before the microphone
          // stops. Only start another local request if more audio arrives.
          current.legacySegment = nil
          current.end = { [weak current] in current?.complete(nil) }
          current.abort = {}
          current.push = { [weak current] buffer in
            guard let current else { throw Failure.cancelled }
            try startLegacySegment(current, recognizer)
            try current.push(buffer)
          }
        } else if final || (code == 1110 && current.waiter != nil) {
          current.complete(nil)
        } else if let code {
          current.complete(code == 1110 ? .noSpeech : .recognitionFailed)
        }
      }
    }
    current.push = { buffer in
      guard recognizer.supportsOnDeviceRecognition else { throw Failure.unsupported }
      request.append(buffer)
    }
    current.end = { request.endAudio() }
    current.abort = { task.cancel() }
  }

  /// Each native task holds a weak reference to its own callbacks. An old task
  /// cannot write into a new recording or complete its pending finish call.
  @MainActor
  private final class Session {
    let result: (String, Bool) -> Void
    let error: (String) -> Void
    var push: (AVAudioPCMBuffer) throws -> Void = { _ in throw Failure.cancelled }
    var end: () -> Void = {}
    var abort: () -> Void = {}
    var waiter: CheckedContinuation<Void, Error>?
    var deadline: Task<Void, Never>?
    var closed = false
    var failure: Failure?
    var legacySegment: UUID?
    private var hasFinal = false

    init(result: @escaping (String, Bool) -> Void, error: @escaping (String) -> Void) {
      self.result = result
      self.error = error
    }

    func receive(_ text: String, _ final: Bool) {
      guard !closed else { return }
      if final && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        hasFinal = true
      }
      result(text, final)
    }

    func complete(_ errorCode: Failure?) {
      guard !closed else { return }
      closed = true
      deadline?.cancel()
      failure = errorCode ?? (hasFinal ? nil : .noSpeech)
      if errorCode != nil { abort() }
      if let waiter {
        self.waiter = nil
        if let failure { waiter.resume(throwing: failure) }
        else { waiter.resume() }
      } else if let failure, failure != .cancelled {
        error(failure.rawValue)
      }
    }
  }
}

@available(iOS 26, *)
private extension AppleOfflineRecognizer {
  /// Prefer installed assets over a download, even on newer hardware.
  func model() async -> (module: any SpeechModule, status: String)? {
    var candidate: (module: any SpeechModule, status: String)?
    if SpeechTranscriber.isAvailable,
       let language = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
      let speech = SpeechTranscriber(locale: language, preset: .progressiveTranscription)
      candidate = await probe(speech)
      if candidate?.status == "ready" { return candidate }
    }
    if let language = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
      let dictation = DictationTranscriber(locale: language, preset: .progressiveLongDictation)
      if let other = await probe(dictation),
         other.status == "ready" || candidate == nil { return other }
    }
    return candidate
  }

  func probe(_ module: any SpeechModule) async -> (module: any SpeechModule, status: String)? {
    switch await AssetInventory.status(forModules: [module]) {
    case .installed: return (module, "ready")
    case .downloading: return (module, "downloading")
    case .supported: return (module, "downloadable")
    default: return nil
    }
  }

  private func startAnalyzer(_ module: any SpeechModule, _ current: Session) async throws {
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
      compatibleWith: [module], considering: pcm
    ) else { throw Failure.downloadable }
    guard session === current else { throw Failure.cancelled }
    let analyzer = SpeechAnalyzer(modules: [module])
    let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(
      bufferingPolicy: .bufferingOldest(128))
    let listener = Task { [weak current] in
      do {
        if let speech = module as? SpeechTranscriber {
          for try await result in speech.results {
            current?.receive(String(result.text.characters), result.isFinal)
          }
        } else if let dictation = module as? DictationTranscriber {
          for try await result in dictation.results {
            current?.receive(String(result.text.characters), result.isFinal)
          }
        }
        if current?.waiter == nil { current?.complete(.recognitionFailed) }
      } catch {
        current?.complete(.recognitionFailed)
      }
    }
    current.abort = {
      input.finish()
      listener.cancel()
      Task { await analyzer.cancelAndFinishNow() }
    }
    try await analyzer.prepareToAnalyze(in: format)
    guard session === current, !current.closed else { throw Failure.cancelled }
    try await analyzer.start(inputSequence: stream)
    guard session === current, !current.closed else { throw Failure.cancelled }

    // The analyzer does not resample. Keep a converter across frame boundaries
    // when the chosen module's natural format differs from the capture format.
    let converter = pcm == format ? nil : AVAudioConverter(from: pcm, to: format)
    guard pcm == format || converter != nil else { throw Failure.audioFormat }
    converter?.primeMethod = .none
    current.push = { source in
      let output: AVAudioPCMBuffer
      if let converter {
        let frames = ceil(Double(source.frameLength) * format.sampleRate / source.format.sampleRate)
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames))
        else { throw Failure.audioFormat }
        let pending = OSAllocatedUnfairLock<AnalyzerInput?>(initialState: AnalyzerInput(buffer: source))
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, status in
          let next = pending.withLock { frame in
            defer { frame = nil }
            return frame
          }
          status.pointee = next == nil ? .noDataNow : .haveData
          return next?.buffer
        }
        guard status != .error, error == nil else { throw Failure.audioFormat }
        output = converted
      } else {
        output = source
      }
      guard output.frameLength > 0 else { return }
      guard case .enqueued = input.yield(AnalyzerInput(buffer: output)) else {
        throw Failure.recognitionFailed
      }
    }
    current.end = { [weak current] in
      input.finish()
      Task {
        do {
          try await analyzer.finalizeAndFinishThroughEndOfInput()
          await listener.value
          current?.complete(nil)
        } catch {
          current?.complete(.recognitionFailed)
        }
      }
    }
  }
}
