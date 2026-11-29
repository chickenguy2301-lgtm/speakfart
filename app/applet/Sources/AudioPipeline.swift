import Accelerate
@preconcurrency import AVFoundation
import CoreML
import Foundation
import Observation
import os
import WhisperKit

@MainActor
@Observable
final class AudioPipeline {
    enum PipelineError: LocalizedError {
        case microphoneDenied
        case modelNotLoaded
        case converterUnavailable
        case audioTooShort

        var errorDescription: String? {
            switch self {
            case .microphoneDenied: return "Microphone permission is not granted."
            case .modelNotLoaded: return "WhisperKit model is still loading."
            case .converterUnavailable: return "Unable to initialize 16 kHz audio converter."
            case .audioTooShort: return "Recording was too short to transcribe."
            }
        }
    }

    private(set) var isModelReady = false
    private(set) var isRecording = false
    private(set) var currentRMSLevel: Float = 0

    private var whisperKit: WhisperKit?
    private let audioEngine = AVAudioEngine()
    private let sampleLock = OSAllocatedUnfairLock<[Float]>(initialState: [])

    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    func loadModel() async throws {
        guard whisperKit == nil else { return }

        let compute = ModelComputeOptions(
            audioEncoderCompute: .cpuAndNeuralEngine,
            textDecoderCompute: .cpuAndNeuralEngine
        )
        let config = WhisperKitConfig(
            model: "large-v3-v20240930_turbo",
            computeOptions: compute
        )
        let pipe = try await WhisperKit(config)
        self.whisperKit = pipe
        self.isModelReady = true
    }

    func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    func startRecording() async throws {
        guard await requestMicrophonePermission() else {
            throw PipelineError.microphoneDenied
        }
        guard !isRecording else { return }

        sampleLock.withLock { $0.removeAll(keepingCapacity: true) }
        currentRMSLevel = 0

        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw PipelineError.converterUnavailable
        }

        let targetFormat = self.targetFormat
        let sampleLock = self.sampleLock

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            let rms = Self.computeNormalizedRMS(buffer: buffer)
            Task { @MainActor [weak self] in
                self?.currentRMSLevel = rms
            }

            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return
            }

            var error: NSError?
            var consumed = false
            converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            if error == nil,
               let channelData = convertedBuffer.floatChannelData?[0],
               convertedBuffer.frameLength > 0 {
                let count = Int(convertedBuffer.frameLength)
                let chunk = Array(UnsafeBufferPointer(start: channelData, count: count))
                sampleLock.withLock { $0.append(contentsOf: chunk) }
            }
        }

        audioEngine.prepare()
        try audioEngine.start()
        isRecording = true
    }

    func stopRecordingAndTranscribe() async throws -> String {
        if isRecording {
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            isRecording = false
            currentRMSLevel = 0
        }

        let samples = sampleLock.withLock { buffer in
            let copy = buffer
            buffer.removeAll(keepingCapacity: false)
            return copy
        }

        guard samples.count >= 4_000 else {
            throw PipelineError.audioTooShort
        }
        guard let whisperKit else {
            throw PipelineError.modelNotLoaded
        }

        let options = DecodingOptions(
            task: .transcribe,
            language: "en",
            temperature: 0.0,
            skipSpecialTokens: true,
            withoutTimestamps: true
        )

        let results = try await whisperKit.transcribe(audioArray: samples, decodeOptions: options)
        return results
            .map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            return 0
        }
        var rms: Float = 0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(buffer.frameLength))
        let db = 20 * log10(max(rms, 1e-6))
        return min(max((db + 55) / 55, 0), 1)
    }
}
