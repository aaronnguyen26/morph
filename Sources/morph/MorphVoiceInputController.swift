import Foundation
import AVFoundation
import Speech
import Combine

@MainActor
public final class MorphVoiceInputController: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var authorizationDenied: Bool = false
    @Published public var statusError: String?

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechRecognizer: SFSpeechRecognizer?
    private var basePrefixText: String = ""
    private var pendingStartTask: Task<Void, Never>?

    public init() {}

    public func toggleRecording(currentText: String, onTranscriptUpdate: @escaping @MainActor (String) -> Void) {
        if isRecording {
            stopRecording()
        } else {
            startRecording(currentText: currentText, onTranscriptUpdate: onTranscriptUpdate)
        }
    }

    public func startRecording(currentText: String, onTranscriptUpdate: @escaping @MainActor (String) -> Void) {
        guard !isRecording else { return }
        pendingStartTask?.cancel()
        statusError = nil
        authorizationDenied = false
        basePrefixText = currentText

        pendingStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let speechStatus = await Self.requestSpeechAuthorization()
            let micGranted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled else { return }

            guard speechStatus == .authorized, micGranted else {
                self.authorizationDenied = true
                self.statusError = "Enable Microphone & Speech Recognition in System Settings to use voice input."
                return
            }

            let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
            guard let recognizer, recognizer.isAvailable else {
                self.statusError = "Speech recognition is currently unavailable."
                return
            }

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0 && format.sampleRate > 0 else {
                self.statusError = "No active microphone input detected."
                return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            self.speechRecognizer = recognizer
            self.audioEngine = engine
            self.recognitionRequest = request
            self.isRecording = true

            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let transcript = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let hasError = error != nil
                let errorMessage = error?.localizedDescription

                Task { @MainActor [weak self] in
                    guard let self, self.isRecording else { return }
                    if let transcript {
                        let merged = Self.mergedTranscript(prefix: self.basePrefixText, spoken: transcript)
                        onTranscriptUpdate(merged)
                    }
                    if isFinal || hasError {
                        if hasError && !isFinal {
                            self.statusError = errorMessage
                        }
                        self.stopRecording()
                    }
                }
            }

            do {
                engine.prepare()
                try engine.start()
            } catch {
                self.statusError = error.localizedDescription
                self.stopRecording()
            }
        }
    }

    public func stopRecording() {
        pendingStartTask?.cancel()
        pendingStartTask = nil

        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()

        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        speechRecognizer = nil
        isRecording = false
    }

    public static func mergedTranscript(prefix: String, spoken: String) -> String {
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSpoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrefix.isEmpty {
            return trimmedSpoken
        }
        if trimmedSpoken.isEmpty {
            return trimmedPrefix
        }
        return "\(trimmedPrefix) \(trimmedSpoken)"
    }

    private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}
