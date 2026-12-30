@preconcurrency import AVFoundation
import Foundation

final class MicrophoneGate: @unchecked Sendable {
    private let lock = NSLock()
    private var muted = false
    private var paused = false

    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }

    var isMuted: Bool {
        get { self.lock.withLock { self.muted } }
        set { self.lock.withLock { self.muted = newValue } }
    }
}

enum AudioBufferSilencer {
    static func silence(_ buffer: AVAudioPCMBuffer) {
        for audioBuffer in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            guard let data = audioBuffer.mData else { continue }
            memset(data, 0, Int(audioBuffer.mDataByteSize))
        }
    }
}

final class AudioFormatAdapter {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    init(outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
    }

    func adapt(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard !buffer.format.isEqual(self.outputFormat) else { return buffer }

        if self.inputFormat?.isEqual(buffer.format) != true {
            self.converter = AVAudioConverter(from: buffer.format, to: self.outputFormat)
            self.inputFormat = buffer.format
        }
        let ratio = self.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
        guard let converter = self.converter,
              let output = AVAudioPCMBuffer(pcmFormat: self.outputFormat, frameCapacity: capacity)
        else {
            throw MeetingRecordingError.unsupportedAudioFormat
        }

        let input = SingleBufferAudioInput(buffer: buffer)
        var conversionError: NSError?
        converter.convert(to: output, error: &conversionError) { _, status in
            input.next(status: status)
        }
        if let conversionError { throw conversionError }
        return output
    }
}

final class LiveMicrophoneFeed: @unchecked Sendable {
    enum Source: Sendable {
        case screenCapture
        case fallback
    }

    static let handoverDelay: TimeInterval = 3

    private let lock = NSLock()
    private var startedAt = Date()
    private var activeSource: Source?
    private var lastActiveDelivery: Date?

    func reset(at startedAt: Date = Date(), initialSource: Source? = nil) {
        self.lock.withLock {
            self.startedAt = startedAt
            self.activeSource = initialSource
            self.lastActiveDelivery = nil
        }
    }

    func accepts(_ source: Source, at now: Date = Date()) -> Bool {
        self.lock.withLock {
            if self.activeSource == source {
                self.lastActiveDelivery = now
                return true
            }
            let isFirstScreenCaptureDelivery = source == .screenCapture && self.activeSource == nil
            let activeSourceWentQuiet = now.timeIntervalSince(self.lastActiveDelivery ?? self.startedAt)
                >= Self.handoverDelay
            guard isFirstScreenCaptureDelivery || activeSourceWentQuiet else { return false }
            self.activeSource = source
            self.lastActiveDelivery = now
            return true
        }
    }
}
